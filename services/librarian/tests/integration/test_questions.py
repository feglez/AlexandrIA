"""POST /api/v1/questions and GET /api/v1/questions/{id}."""

from datetime import UTC, datetime
from typing import Any

import httpx
import pytest
from sqlalchemy import update

from librarian.db.models import Question
from librarian.resources import Resources
from tests.integration.conftest import ALICE, BOB, CAROL, PUBLIC_BASE_URL

pytestmark = pytest.mark.usefixtures("mocked")

QUESTION = "When does the washing machine warranty expire?"


async def ask(
    client: httpx.AsyncClient, body: Any, credentials: tuple[str, str] | None = ALICE
) -> httpx.Response:
    return await client.post("/api/v1/questions", json=body, auth=credentials)


async def get(
    client: httpx.AsyncClient, question_id: str, credentials: tuple[str, str] | None = ALICE
) -> httpx.Response:
    return await client.get(f"/api/v1/questions/{question_id}", auth=credentials)


async def test_a_question_is_queued_and_answered_later(
    client: httpx.AsyncClient, resources: Resources
) -> None:
    resources.answerer_wakeup.clear()

    response = await ask(client, {"question": f"  {QUESTION} ", "collection": " Manuals "})

    assert response.status_code == 202
    queued = response.json()
    assert queued["id"].startswith("q_")
    assert response.headers["Location"] == f"/api/v1/questions/{queued['id']}"
    assert queued["status"] == "queued"
    assert queued["question"] == QUESTION
    assert queued["collection"] == "Manuals"
    assert queued["answer"] is None
    assert queued["sources"] == []
    assert queued["model"] is None
    assert queued["error"] is None
    assert queued["answered_at"] is None
    asked_at = datetime.fromisoformat(queued["asked_at"])
    assert abs((datetime.now(UTC) - asked_at).total_seconds()) < 60
    # The answerer of this process starts at once.
    assert resources.answerer_wakeup.is_set()

    async with resources.sessions() as session:
        stored = await session.get(Question, queued["id"])
    assert stored is not None
    assert stored.asked_by == "alice"
    assert stored.status == "queued"


async def test_the_collection_is_optional(client: httpx.AsyncClient) -> None:
    response = await ask(client, {"question": QUESTION})

    assert response.status_code == 202
    assert response.json()["collection"] is None


async def test_the_member_who_asked_follows_the_question(client: httpx.AsyncClient) -> None:
    queued = (await ask(client, {"question": QUESTION})).json()

    response = await get(client, queued["id"])

    assert response.status_code == 200
    assert response.json() == queued


async def test_an_answered_question_has_its_answer_and_sources(
    client: httpx.AsyncClient, resources: Resources
) -> None:
    queued = (await ask(client, {"question": QUESTION})).json()
    answered_at = datetime(2026, 12, 4, 18, 3, 5, tzinfo=UTC)
    async with resources.sessions.begin() as session:
        await session.execute(
            update(Question)
            .where(Question.id == queued["id"])
            .values(
                status="answered",
                answer="The warranty lasts three years from the date of purchase.",
                sources=[
                    {
                        "document_id": "doc_01JB9A0C2D",
                        "path": "Library/Manuals/washing-machine-warranty.pdf",
                        "file_id": 4182,
                        "snippet": "Warranty: three years from the date of purchase.",
                    }
                ],
                model="qwen2.5:1.5b",
                answered_at=answered_at,
            )
        )

    answer = (await get(client, queued["id"])).json()

    assert answer["status"] == "answered"
    assert answer["answer"] == "The warranty lasts three years from the date of purchase."
    assert answer["sources"] == [
        {
            "document_id": "doc_01JB9A0C2D",
            "path": "Library/Manuals/washing-machine-warranty.pdf",
            "snippet": "Warranty: three years from the date of purchase.",
            "url": f"{PUBLIC_BASE_URL}/f/4182",
        }
    ]
    assert answer["model"] == "qwen2.5:1.5b"
    assert datetime.fromisoformat(answer["answered_at"]) == answered_at


@pytest.mark.parametrize("credentials", [BOB, CAROL], ids=["member", "curator"])
async def test_nobody_else_can_see_a_question(
    client: httpx.AsyncClient, credentials: tuple[str, str]
) -> None:
    queued = (await ask(client, {"question": QUESTION})).json()

    response = await get(client, queued["id"], credentials)

    assert response.status_code == 404
    assert response.headers["Content-Type"] == "application/problem+json"
    assert response.json()["detail"] == "There is no such question."


async def test_an_unknown_question_is_not_found(client: httpx.AsyncClient) -> None:
    response = await get(client, "q_01JB9C4N2MXXXXXXXXXXXXXXXX")

    assert response.status_code == 404
    assert response.json()["detail"] == "There is no such question."


async def test_credentials_are_required(client: httpx.AsyncClient) -> None:
    queued = (await ask(client, {"question": QUESTION})).json()

    assert (await ask(client, {"question": QUESTION}, None)).status_code == 401
    assert (await get(client, queued["id"], None)).status_code == 401
    assert (await ask(client, {"question": QUESTION}, ("alice", "wrong"))).status_code == 401


@pytest.mark.parametrize(
    ("body", "location"),
    [
        ({"question": "ab"}, ["body", "question"]),
        ({"question": "   ab   "}, ["body", "question"]),
        ({"question": "a" * 501}, ["body", "question"]),
        ({"question": 42}, ["body", "question"]),
        ({}, ["body", "question"]),
        ({"question": QUESTION, "collection": "  "}, ["body", "collection"]),
        ({"question": QUESTION, "collection": "a" * 256}, ["body", "collection"]),
        ({"question": QUESTION, "k": 3}, ["body", "k"]),
        (None, ["body"]),
    ],
)
async def test_invalid_questions_get_422(
    client: httpx.AsyncClient, resources: Resources, body: Any, location: list[str]
) -> None:
    response = await ask(client, body)

    assert response.status_code == 422
    problem = response.json()
    assert problem["type"] == f"{PUBLIC_BASE_URL}/problems/validation-error"
    assert problem["errors"][0]["loc"] == location


async def test_500_characters_are_enough(client: httpx.AsyncClient) -> None:
    response = await ask(client, {"question": "a" * 500})

    assert response.status_code == 202
