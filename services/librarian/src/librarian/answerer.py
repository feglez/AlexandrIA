"""Answerer: answers the members' questions with the language model.

Every librarian process runs one answerer as an asyncio task, but only one
question is answered at a time across all the replicas, in the order they
were asked: the language model writes one answer at a time. The answerer
that writes an answer holds a PostgreSQL advisory lock while it does, on a
connection of its own and without a transaction open; the others wait for
their next turn. If its process dies, PostgreSQL closes the connection and
releases the lock, and the question it was answering goes back to the queue.

For each question it embeds the question, takes the passages of the indexed
documents closest to it (librarian.search, so files in quarantine or
rejected are never used), asks the model for an answer based only on them
(librarian.prompt), and stores the answer with its sources. Then it
publishes question.answered, which observer counts for the member.
"""

import asyncio
import contextlib
import logging
import zlib
from collections.abc import AsyncIterator
from dataclasses import dataclass
from datetime import UTC, datetime

from redis.exceptions import RedisError
from sqlalchemy import func, select, update
from sqlalchemy.ext.asyncio import AsyncSession

from librarian import prompt
from librarian.db.models import Question
from librarian.llm import ModelError
from librarian.resources import Resources
from librarian.search import nearest, snippet

logger = logging.getLogger(__name__)

# Not the lock of the migrations (librarian.db.migrate).
LOCK_ID = zlib.crc32(b"librarian.answerer")
# Passages given to the model with each question.
PASSAGES = 5
POLL_SECONDS = 2.0


@dataclass(frozen=True)
class Claim:
    id: str
    asked_by: str
    question: str
    collection: str | None
    started_at: datetime


class Answerer:
    def __init__(self, resources: Resources, *, poll_seconds: float = POLL_SECONDS) -> None:
        self._resources = resources
        self._poll_seconds = poll_seconds

    async def run(self) -> None:
        """Answer queued questions until cancelled.

        It looks again every few seconds, or at once when a member asks a
        question (`resources.answerer_wakeup`).
        """
        wakeup = self._resources.answerer_wakeup
        while True:
            wakeup.clear()
            try:
                while await self.answer_next():
                    pass
            except Exception:
                logger.exception("The answerer failed, it tries again shortly")
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(wakeup.wait(), self._poll_seconds)

    async def answer_next(self) -> bool:
        """Answer the oldest queued question.

        False if there is none, or if another answerer is writing an answer.
        """
        async with self._turn() as mine:
            if not mine:
                return False
            claim = await self._claim()
            if claim is None:
                return False
            await self._answer(claim)
            return True

    @contextlib.asynccontextmanager
    async def _turn(self) -> AsyncIterator[bool]:
        """Hold the answerers' lock, if no other answerer holds it."""
        async with self._resources.engine.connect() as connection:
            mine = await connection.scalar(select(func.pg_try_advisory_lock(LOCK_ID)))
            # A session lock outlives the transaction: none stays open.
            await connection.commit()
            if not mine:
                yield False
                return
            try:
                yield True
            finally:
                try:
                    await connection.scalar(select(func.pg_advisory_unlock(LOCK_ID)))
                    await connection.commit()
                except BaseException:
                    # Back in the pool, the connection would keep the lock.
                    await connection.invalidate()
                    raise

    async def _claim(self) -> Claim | None:
        now = datetime.now(UTC)
        async with self._resources.sessions.begin() as session:
            # Only the holder of the lock answers, so a question still being
            # answered was left by a process that stopped. It goes back to the
            # queue, where it keeps its place.
            left = await session.execute(
                update(Question)
                .where(Question.status == "answering")
                .values(status="queued", started_at=None)
            )
            if left.rowcount:
                logger.warning("%s questions left unanswered are queued again", left.rowcount)
            question = await session.scalar(
                select(Question)
                .where(Question.status == "queued")
                .order_by(Question.asked_at, Question.id)
                .limit(1)
            )
            if question is None:
                return None
            question.status = "answering"
            question.started_at = now
            return Claim(
                id=question.id,
                asked_by=question.asked_by,
                question=question.question,
                collection=question.collection,
                started_at=now,
            )

    async def _answer(self, claim: Claim) -> None:
        resources = self._resources
        try:
            embedding = await resources.embedder.query(claim.question)
            async with resources.sessions() as session:
                hits = await nearest(session, embedding, PASSAGES, claim.collection)
            if not hits:
                # Nothing to answer from (an empty library or collection).
                answer, model = prompt.not_found(), None
            else:
                reply = await resources.llm.chat(
                    prompt.SYSTEM, prompt.user_message(claim.question, hits), prompt.SCHEMA
                )
                answer, model = prompt.read(reply.content, hits), reply.model
        except ModelError as exc:
            await self._failed(claim, str(exc))
            return
        except Exception:
            logger.exception("Cannot answer question %s", claim.id)
            await self._failed(claim, "librarian could not answer the question")
            return
        if await self._store(claim, answer, model):
            await self._publish(claim, len(answer.sources))

    async def _store(self, claim: Claim, answer: prompt.Answer, model: str | None) -> bool:
        now = datetime.now(UTC)
        async with self._resources.sessions.begin() as session:
            question = await self._still_mine(session, claim)
            if question is None:
                return False
            question.status = "answered"
            question.answer = answer.text
            question.sources = [
                {
                    "document_id": hit.document_id,
                    "path": hit.path,
                    "file_id": hit.file_id,
                    "snippet": snippet(hit.text),
                }
                for hit in answer.sources
            ]
            question.model = model
            question.error = None
            question.answered_at = now
        seconds = (now - claim.started_at).total_seconds()
        logger.info(
            "Answered question %s in %.1f s (sources: %s)", claim.id, seconds, len(answer.sources)
        )
        return True

    async def _failed(self, claim: Claim, error: str) -> None:
        async with self._resources.sessions.begin() as session:
            question = await self._still_mine(session, claim)
            if question is None:
                return
            question.status = "failed"
            question.error = error
        logger.warning("Cannot answer question %s: %s", claim.id, error)

    async def _still_mine(self, session: AsyncSession, claim: Claim) -> Question | None:
        """The question, unless another answerer took it meanwhile (this one
        lost its lock, for example because its database connection broke)."""
        question = await session.get(Question, claim.id, with_for_update=True)
        if question is None or question.status != "answering":
            return None
        if question.started_at != claim.started_at:
            return None
        return question

    async def _publish(self, claim: Claim, sources: int) -> None:
        # observer counts one question for the member who asked it. The
        # question itself is not sent.
        data = {"question_id": claim.id, "collection": claim.collection, "sources": sources}
        try:
            await self._resources.events.publish("question.answered", claim.asked_by, data)
        except RedisError as exc:
            # The question is answered: the member can read the answer anyway.
            logger.error("Cannot publish question.answered for %s: %s", claim.asked_by, exc)
