"""The answerer, with the fake embedder and a stubbed Ollama (tests.ollama)."""

import asyncio
import contextlib
import json
from collections.abc import AsyncIterator, Awaitable, Callable
from datetime import UTC, datetime, timedelta
from typing import Any

import httpx
import pytest
import respx
from redis.exceptions import ConnectionError as RedisConnectionError
from sqlalchemy import func, select, update
from ulid import ULID

from librarian import prompt
from librarian.answerer import LOCK_ID, Answerer
from librarian.consumer import EventConsumer
from librarian.db.models import Document, Question
from librarian.resources import Resources
from tests.integration.conftest import ALICE, BOB, PUBLIC_BASE_URL, drain, emit, events, index
from tests.ollama import FakeOllama

WARRANTY = "The washing machine warranty lasts three years from the date of purchase."
FILTER = "Clean the filter of the washing machine every month."
POWER = "Invoice for power supply, March: 52.80 EUR."
QUESTION = "When does the washing machine warranty expire?"


@pytest.fixture
def ollama(mocked: respx.MockRouter, resources: Resources) -> FakeOllama:
    fake = FakeOllama()
    mocked.post(f"{resources.settings.ollama_url}/api/chat", name="chat").mock(
        side_effect=fake.chat
    )
    return fake


@pytest.fixture
def answerer(resources: Resources) -> Answerer:
    return Answerer(resources, poll_seconds=0.05)


async def ask(
    client: httpx.AsyncClient,
    question: str = QUESTION,
    credentials: tuple[str, str] = ALICE,
    collection: str | None = None,
) -> str:
    body: dict[str, Any] = {"question": question}
    if collection is not None:
        body["collection"] = collection
    response = await client.post("/api/v1/questions", json=body, auth=credentials)
    assert response.status_code == 202
    return response.json()["id"]


async def get(
    client: httpx.AsyncClient, question_id: str, credentials: tuple[str, str] = ALICE
) -> dict[str, Any]:
    response = await client.get(f"/api/v1/questions/{question_id}", auth=credentials)
    assert response.status_code == 200
    return response.json()


async def stored(resources: Resources, question_id: str) -> Question:
    async with resources.sessions() as session:
        question = await session.get(Question, question_id)
    assert question is not None
    return question


async def answered_events(resources: Resources) -> list[dict[str, Any]]:
    return [event for event in await events(resources) if event["type"] == "question.answered"]


async def eventually(check: Callable[[], Awaitable[bool]], message: str) -> None:
    """Wait up to 10 s for the check to pass."""
    for _ in range(200):
        if await check():
            return
        await asyncio.sleep(0.05)
    pytest.fail(message)


@contextlib.asynccontextmanager
async def writing_an_answer(
    answerer: Answerer, ollama: FakeOllama
) -> AsyncIterator[asyncio.Task[bool]]:
    """answer_next(), waiting at the model until the test opens the gate.

    The gate opens at the end anyway, so a test that fails leaves no answerer
    holding the lock.
    """
    ollama.gate = asyncio.Event()
    arrived = len(ollama.requests) + 1
    task = asyncio.create_task(answerer.answer_next())
    try:
        await ollama.received(arrived)
        yield task
    finally:
        ollama.gate.set()
        await asyncio.gather(task, return_exceptions=True)


@pytest.fixture
async def library(resources: Resources) -> AsyncIterator[list[Document]]:
    yield [
        await index(resources, "Library/Manuals/washing-machine.pdf", WARRANTY, FILTER),
        await index(resources, "Library/Invoices/power.pdf", POWER),
    ]


async def test_a_question_is_answered_from_the_closest_passages(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    manual = library[0]
    question_id = await ask(client)
    ollama.reply = {"found": True, "answer": " Three years after you bought it. ", "passages": [1]}

    assert await answerer.answer_next()

    answer = await get(client, question_id)
    assert answer["status"] == "answered"
    assert answer["answer"] == "Three years after you bought it."
    assert answer["sources"] == [
        {
            "document_id": manual.id,
            "path": "Library/Manuals/washing-machine.pdf",
            "snippet": WARRANTY,
            "url": f"{PUBLIC_BASE_URL}/f/{manual.file_id}",
        }
    ]
    assert answer["model"] == "qwen2.5:1.5b"
    assert answer["error"] is None
    assert datetime.fromisoformat(answer["answered_at"]) >= datetime.fromisoformat(
        answer["asked_at"]
    )
    # The model got the rules, the passages closest to the question (the
    # whole library here: 3 passages) and the question.
    [request] = ollama.requests
    assert request["messages"][0] == {"role": "system", "content": prompt.SYSTEM}
    assert request["format"] == prompt.SCHEMA
    user = request["messages"][1]["content"]
    assert user.startswith(f"Passages:\n\n[1] Library/Manuals/washing-machine.pdf\n{WARRANTY}\n\n")
    assert "[2] Library/Manuals/washing-machine.pdf\n" in user
    assert f"[3] Library/Invoices/power.pdf\n{POWER}" in user
    assert user.endswith(f"\n\nQuestion: {QUESTION}")
    assert resources.embedder.queries == [QUESTION]
    # Nothing else waits.
    assert not await answerer.answer_next()


async def test_the_five_closest_passages_are_given_to_the_model(
    client: httpx.AsyncClient, resources: Resources, answerer: Answerer, ollama: FakeOllama
) -> None:
    for number in range(8):
        await index(resources, f"Library/Manuals/manual-{number}.pdf", f"Manual number {number}")
    await index(resources, "Library/Manuals/warranty.pdf", WARRANTY)
    await ask(client)

    await answerer.answer_next()

    user = ollama.requests[0]["messages"][1]["content"]
    assert user.startswith(f"Passages:\n\n[1] Library/Manuals/warranty.pdf\n{WARRANTY}\n\n")
    assert "[5] " in user
    assert "[6] " not in user


async def test_the_sources_are_the_passages_the_answer_comes_from(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    question_id = await ask(client)
    ollama.reply = {"found": True, "answer": "Three years.", "passages": [3, 1, 3]}

    await answerer.answer_next()

    sources = (await get(client, question_id))["sources"]
    assert [source["snippet"] for source in sources] == [POWER, WARRANTY]


async def test_questions_are_answered_one_at_a_time_in_arrival_order(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    first = await ask(client, "Who pays the power supply?")
    second = await ask(client, "How often must the filter be cleaned?", BOB)
    third = await ask(client, QUESTION)

    while await answerer.answer_next():
        pass

    assert ollama.questions == [
        "Who pays the power supply?",
        "How often must the filter be cleaned?",
        QUESTION,
    ]
    times = [(await stored(resources, id)).answered_at for id in (first, second, third)]
    assert times == sorted(times)
    assert {(await stored(resources, id)).status for id in (first, second, third)} == {"answered"}


async def test_only_one_answer_is_written_at_a_time_and_the_platform_keeps_responding(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    first = await ask(client)
    second = await ask(client, "Who pays the power supply?", BOB)
    async with writing_an_answer(answerer, ollama) as writing:
        # Another replica's answerer finds the lock taken and leaves the queue
        # alone (if it asked the model too, it would wait at the gate).
        assert not await asyncio.wait_for(Answerer(resources).answer_next(), 5)
        assert len(ollama.requests) == 1
        assert (await stored(resources, second)).status == "queued"
        # Searches and the other endpoints answer while the model is writing.
        search = await client.get("/api/v1/search", params={"q": "power supply"}, auth=BOB)
        assert search.status_code == 200
        assert (await get(client, first))["status"] == "answering"
        assert (await get(client, second, BOB))["status"] == "queued"

        ollama.gate.set()
        assert await writing
    assert (await get(client, first))["status"] == "answered"
    assert await Answerer(resources).answer_next()
    assert (await get(client, second, BOB))["status"] == "answered"
    assert ollama.most_in_flight == 1


async def test_several_answerers_answer_every_question_once_in_order(
    client: httpx.AsyncClient,
    resources: Resources,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    ollama.delay = 0.02
    questions = [f"Question number {number} about the filter" for number in range(6)]
    ids = [await ask(client, question) for question in questions]
    replicas = [asyncio.create_task(Answerer(resources, poll_seconds=0.01).run()) for _ in range(3)]
    try:

        async def all_answered() -> bool:
            async with resources.sessions() as session:
                done = await session.scalar(
                    select(func.count())
                    .select_from(Question)
                    .where(Question.id.in_(ids), Question.status == "answered")
                )
            return done == len(ids)

        await eventually(all_answered, "the questions were not all answered")
    finally:
        for replica in replicas:
            replica.cancel()
        await asyncio.gather(*replicas, return_exceptions=True)

    assert ollama.questions == questions
    assert ollama.most_in_flight == 1


async def test_the_lock_is_released_after_each_answer(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    await ask(client)
    await answerer.answer_next()

    async with resources.engine.connect() as connection:
        assert await connection.scalar(select(func.pg_try_advisory_lock(LOCK_ID)))
        await connection.scalar(select(func.pg_advisory_unlock(LOCK_ID)))


async def test_a_question_the_passages_do_not_answer_says_so(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    question_id = await ask(client, "What is the name of our dog?")
    # A reply of qwen2.5:1.5b to this question.
    ollama.reply = {"found": False, "answer": "false", "passages": []}

    await answerer.answer_next()

    answer = await get(client, question_id)
    assert answer["status"] == "answered"
    assert answer["answer"] == "The library's documents do not have this information."
    assert answer["sources"] == []
    assert answer["model"] == "qwen2.5:1.5b"
    [event] = await answered_events(resources)
    assert event["data"]["sources"] == 0


@pytest.mark.parametrize("collection", [None, "Taxes"], ids=["empty library", "empty collection"])
async def test_without_passages_the_model_is_not_asked(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    collection: str | None,
) -> None:
    if collection is not None:
        await index(resources, "Library/Manuals/washing-machine.pdf", WARRANTY)
    question_id = await ask(client, collection=collection)

    assert await answerer.answer_next()

    answer = await get(client, question_id)
    assert answer["status"] == "answered"
    assert answer["answer"] == prompt.NOT_FOUND
    assert answer["sources"] == []
    # Written by librarian: the model was not asked.
    assert answer["model"] is None
    assert ollama.requests == []
    assert len(await answered_events(resources)) == 1


async def test_only_passages_of_the_collection_are_used(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    question_id = await ask(client, collection="Invoices")
    ollama.reply = {"found": True, "answer": "52.80 EUR.", "passages": [1, 2]}

    await answerer.answer_next()

    user = ollama.requests[0]["messages"][1]["content"]
    assert "[1] Library/Invoices/power.pdf\n" in user
    assert "[2] " not in user
    assert "Manuals" not in user
    assert [source["path"] for source in (await get(client, question_id))["sources"]] == [
        "Library/Invoices/power.pdf"
    ]


async def test_files_in_quarantine_or_rejected_are_never_sources(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
) -> None:
    seagulls = "The lighthouse keeper feeds the seagulls every morning."
    published = await index(resources, "Library/Manuals/lighthouse.md", seagulls)
    # Waiting for the indexer, or failed: not in the index yet.
    await index(resources, "Library/Manuals/waiting.md", f"{seagulls} Waiting.", status="pending")
    await index(resources, "Library/Manuals/broken.md", f"{seagulls} Broken.", status="failed")
    # Submitted, and rejected: librarian only hears about them, it never reads them.
    consumer = EventConsumer(resources, name="test")
    for status in ("pending_review", "rejected"):
        await emit(
            resources,
            "submission.created",
            {
                "submission_id": f"sub_{ULID()}",
                "filename": f"seagulls-{status}.md",
                "collection": "Manuals",
                "size_bytes": 60,
                "mime_type": "text/markdown",
                "sha256": "9f2c1e",
                "submitted_by": "bob",
                "status": status,
            },
            actor="bob",
        )
    await drain(consumer)
    question_id = await ask(client, "Who feeds the seagulls?")
    ollama.reply = {"found": True, "answer": "The lighthouse keeper.", "passages": [1, 2, 3, 4, 5]}

    await answerer.answer_next()

    user = ollama.requests[0]["messages"][1]["content"]
    assert "[1] Library/Manuals/lighthouse.md\n" in user
    assert "[2] " not in user
    assert "Waiting" not in user
    assert "Broken" not in user
    assert [source["document_id"] for source in (await get(client, question_id))["sources"]] == [
        published.id
    ]
    async with resources.sessions() as session:
        paths = set(await session.scalars(select(Document.path)))
    assert paths == {
        "Library/Manuals/lighthouse.md",
        "Library/Manuals/waiting.md",
        "Library/Manuals/broken.md",
    }


async def test_each_answered_question_is_recorded_for_the_member(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    question_id = await ask(client, credentials=BOB, collection="Manuals")

    await answerer.answer_next()

    [event] = await answered_events(resources)
    # The member who asked, also when the answer comes later.
    assert event["actor"] == "bob"
    assert event["data"] == {"question_id": question_id, "collection": "Manuals", "sources": 1}
    # The question itself is not sent.
    assert "warranty" not in json.dumps(event)


async def test_the_answer_is_kept_when_the_event_cannot_be_published(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    async def redis_down(*args: Any) -> str:
        raise RedisConnectionError("Connection refused")

    monkeypatch.setattr(resources.events, "publish", redis_down)
    question_id = await ask(client)

    assert await answerer.answer_next()

    assert (await get(client, question_id))["status"] == "answered"
    assert "Cannot publish question.answered for alice: Connection refused" in caplog.text


@pytest.mark.parametrize(
    ("side_effect", "error"),
    [
        (
            httpx.ConnectError("[Errno -3] Temporary failure in name resolution"),
            "The language model is not available: [Errno -3] Temporary failure in name resolution",
        ),
        (httpx.ReadTimeout("timed out"), "The language model did not answer within 300 s"),
        (
            httpx.Response(404, json={"error": "model 'qwen2.5:1.5b' not found"}),
            "The language model answered 404: model 'qwen2.5:1.5b' not found",
        ),
        (
            httpx.Response(200, json={"model": "qwen2.5:1.5b", "message": {"content": "Yes."}}),
            "The reply of the language model cannot be read",
        ),
    ],
    ids=["not available", "too slow", "no such model", "not json"],
)
async def test_a_question_fails_when_the_model_gives_no_answer(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    mocked: respx.MockRouter,
    library: list[Document],
    side_effect: Exception | httpx.Response,
    error: str,
) -> None:
    route = mocked.post(f"{resources.settings.ollama_url}/api/chat")
    if isinstance(side_effect, httpx.Response):
        route.mock(return_value=side_effect)
    else:
        route.mock(side_effect=side_effect)
    question_id = await ask(client)

    assert await answerer.answer_next()

    answer = await get(client, question_id)
    assert answer["status"] == "failed"
    assert answer["error"] == error
    assert answer["answer"] is None
    assert answer["answered_at"] is None
    # A failed question is not counted.
    assert await answered_events(resources) == []


async def test_the_next_question_is_answered_after_a_failed_one(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    mocked: respx.MockRouter,
    library: list[Document],
) -> None:
    ollama = FakeOllama()
    refused = [httpx.ConnectError("Connection refused")]

    async def back_after_one_call(request: httpx.Request) -> httpx.Response:
        if refused:
            raise refused.pop()
        return await ollama.chat(request)

    mocked.post(f"{resources.settings.ollama_url}/api/chat").mock(side_effect=back_after_one_call)
    first = await ask(client)
    second = await ask(client, "Who pays the power supply?")

    while await answerer.answer_next():
        pass

    assert (await stored(resources, first)).status == "failed"
    assert (await stored(resources, second)).status == "answered"


async def test_an_unexpected_error_fails_the_question_without_details(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    async def broken(text: str) -> list[float]:
        raise RuntimeError("the embedder is broken")

    monkeypatch.setattr(resources.embedder, "query", broken)
    question_id = await ask(client)

    assert await answerer.answer_next()

    answer = await get(client, question_id)
    assert answer["status"] == "failed"
    assert answer["error"] == "librarian could not answer the question"
    assert f"Cannot answer question {question_id}" in caplog.text
    assert "the embedder is broken" in caplog.text


async def test_a_question_left_unanswered_by_a_stopped_process_is_answered_first(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
    caplog: pytest.LogCaptureFixture,
) -> None:
    left = await ask(client, "Asked first, left half answered")
    later = await ask(client, "Asked later")
    async with resources.sessions.begin() as session:
        await session.execute(
            update(Question)
            .where(Question.id == left)
            .values(status="answering", started_at=datetime.now(UTC) - timedelta(minutes=1))
        )

    assert await answerer.answer_next()
    assert await answerer.answer_next()

    assert ollama.questions == ["Asked first, left half answered", "Asked later"]
    assert (await stored(resources, left)).status == "answered"
    assert (await stored(resources, later)).status == "answered"
    assert "1 questions left unanswered are queued again" in caplog.text


async def test_an_answer_is_not_stored_for_a_question_another_answerer_took(
    client: httpx.AsyncClient,
    resources: Resources,
    answerer: Answerer,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    question_id = await ask(client)
    async with writing_an_answer(answerer, ollama):
        # This answerer lost its lock meanwhile, and another one took the question.
        taken_at = datetime.now(UTC) + timedelta(seconds=1)
        async with resources.sessions.begin() as session:
            await session.execute(
                update(Question).where(Question.id == question_id).values(started_at=taken_at)
            )

    question = await stored(resources, question_id)
    assert question.status == "answering"
    assert question.started_at == taken_at
    assert question.answer is None
    assert await answered_events(resources) == []


async def test_the_answerer_runs_until_cancelled(
    client: httpx.AsyncClient,
    resources: Resources,
    ollama: FakeOllama,
    library: list[Document],
) -> None:
    running = asyncio.create_task(Answerer(resources, poll_seconds=60).run())
    try:
        # Asking wakes it up: it does not wait for its next poll.
        question_id = await ask(client)

        async def answered() -> bool:
            return (await stored(resources, question_id)).status == "answered"

        await eventually(answered, "the question was not answered")
    finally:
        running.cancel()
        await asyncio.gather(running, return_exceptions=True)
    assert running.cancelled()
