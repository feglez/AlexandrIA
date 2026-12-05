"""Questions about the library (README section 5.3).

A member asks a question and gets 202 at once: the question waits in the
database until the answerer (librarian.answerer) takes it, one at a time and
in the order they were asked. The member follows it with its id. Nobody else
can see it, curators included.
"""

from datetime import datetime
from typing import Annotated

from fastapi import APIRouter, Request, Response
from pydantic import BaseModel, ConfigDict, StringConstraints
from ulid import ULID

from librarian.api.documents import CollectionName
from librarian.auth import CurrentUser
from librarian.db.models import Question
from librarian.db.session import DbSession
from librarian.problems import Problem
from librarian.resources import Resources

router = APIRouter(prefix="/api/v1", tags=["questions"])

NOT_FOUND = "There is no such question."

# Spaces at either end do not count.
QuestionText = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=3, max_length=500)
]


class QuestionRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    question: QuestionText
    # Only answer from the documents of this collection.
    collection: CollectionName | None = None


class Source(BaseModel):
    document_id: str
    path: str
    snippet: str
    # The file in Nextcloud.
    url: str


class QuestionOut(BaseModel):
    id: str
    status: str
    question: str
    collection: str | None
    # Once answered: the answer and the passages it comes from.
    answer: str | None
    sources: list[Source]
    model: str | None
    # Why the question could not be answered.
    error: str | None
    asked_at: datetime
    answered_at: datetime | None


def question_out(resources: Resources, question: Question) -> QuestionOut:
    base_url = resources.settings.public_base_url.rstrip("/")
    return QuestionOut(
        id=question.id,
        status=question.status,
        question=question.question,
        collection=question.collection,
        answer=question.answer,
        sources=[
            Source(
                document_id=source["document_id"],
                path=source["path"],
                snippet=source["snippet"],
                url=f"{base_url}/f/{source['file_id']}",
            )
            for source in question.sources or []
        ],
        model=question.model,
        error=question.error,
        asked_at=question.asked_at,
        answered_at=question.answered_at,
    )


@router.post("/questions", status_code=202)
async def ask(
    request: Request,
    response: Response,
    member: CurrentUser,
    session: DbSession,
    body: QuestionRequest,
) -> QuestionOut:
    """Queue a question about the library; it is answered in the background."""
    resources: Resources = request.app.state.resources
    question = Question(
        id=f"q_{ULID()}",
        asked_by=member.id,
        question=body.question,
        collection=body.collection,
        status="queued",
    )
    session.add(question)
    await session.commit()
    await session.refresh(question)
    resources.answerer_wakeup.set()
    response.headers["Location"] = f"/api/v1/questions/{question.id}"
    return question_out(resources, question)


@router.get("/questions/{question_id}", responses={404: {"description": "No such question"}})
async def get_question(
    question_id: str, request: Request, member: CurrentUser, session: DbSession
) -> QuestionOut:
    """The question, and its answer once it has one. Only for the member who asked it."""
    question = await session.get(Question, question_id)
    if question is None or question.asked_by != member.id:
        raise Problem(404, NOT_FOUND)
    return question_out(request.app.state.resources, question)
