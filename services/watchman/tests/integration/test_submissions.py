"""POST /api/v1/submissions and GET /api/v1/collections with a real PostgreSQL
and Redis. Nextcloud and observer are mocked with respx."""

import hashlib
import json
import unicodedata

import httpx
import pytest
import respx
from sqlalchemy import func, select

from tests import samples
from tests.conftest import basic_auth
from tests.integration.conftest import (
    ALICE,
    ALLOWED,
    DAV_PATH,
    events,
    stored,
    submit,
    use_policy,
)
from watchman.db.models import LibraryFile, StatusChange, Submission
from watchman.resources import Resources

# A policy with a size limit of 50 bytes.
TINY_LIMIT = {"max_size_bytes": 50, "auto_approve": {"groups": ["trusted"], "max_size_bytes": 50}}


async def test_accepted_submission(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    response = await submit(client, note="Warranty for the new washing machine")

    assert response.status_code == 202
    body = response.json()
    assert body["id"].startswith("sub_")
    assert body["status"] == "pending_review"
    assert body["filename"] == "warranty.pdf"
    assert body["collection"] == "Manuals"
    assert body["size_bytes"] == len(samples.PDF)
    assert body["mime_type"] == "application/pdf"
    assert body["sha256"] == hashlib.sha256(samples.PDF).hexdigest()
    assert body["submitted_by"] == "alice"
    assert body["note"] == "Warranty for the new washing machine"
    assert body["created_at"].endswith("Z")
    assert [(c["name"], c["result"]) for c in body["checks"]] == [
        ("size_limit", "pass"),
        ("mime_consistency", "pass"),
        ("blocked_type", "pass"),
        ("duplicate", "pass"),
        ("quota", "pass"),
    ]

    # In the quarantine folder of the service account, not in the library.
    assert mocked["mkcol"].calls.last.request.url.path == f"{DAV_PATH}/Quarantine/{body['id']}"
    put = mocked["put"].calls.last.request
    assert put.url.path == f"{DAV_PATH}/Quarantine/{body['id']}/warranty.pdf"
    assert put.headers["Authorization"] == basic_auth("alexandria", "service-password")
    assert put.content == samples.PDF
    quota_request = json.loads(mocked["quota"].calls.last.request.content)
    assert quota_request == {"user": "alice", "size_bytes": len(samples.PDF)}

    [submission] = await stored(resources)
    assert submission.status == "pending_review"
    assert submission.quarantine_path == f"Quarantine/{body['id']}/warranty.pdf"
    assert submission.policy_version == 1
    async with resources.sessions() as session:
        [change] = await session.scalars(select(StatusChange))
    assert (change.from_status, change.to_status, change.actor) == (
        "checking",
        "pending_review",
        "alice",
    )

    [event] = await events(resources)
    assert event["type"] == "submission.created"
    assert event["actor"] == "alice"
    assert event["data"]["submission_id"] == body["id"]
    assert event["data"]["status"] == "pending_review"
    assert event["data"]["size_bytes"] == len(samples.PDF)


async def test_docx_and_text_files(client: httpx.AsyncClient, mocked: respx.MockRouter) -> None:
    for content, filename in [(samples.DOCX, "letter.docx"), (samples.MARKDOWN, "notes.md")]:
        response = await submit(client, content=content, filename=filename)
        assert response.status_code == 202, response.json()


@pytest.mark.parametrize("auth", [None, ("alice", "wrong-password")], ids=["none", "wrong"])
async def test_invalid_credentials(
    client: httpx.AsyncClient,
    resources: Resources,
    mocked: respx.MockRouter,
    auth: tuple[str, str] | None,
) -> None:
    response = await submit(client, auth=auth)

    assert response.status_code == 401
    assert response.headers["WWW-Authenticate"].startswith("Basic")
    assert not mocked["collections"].called
    assert not mocked["put"].called
    assert await stored(resources) == []


async def rejected(
    response: httpx.Response, resources: Resources, mocked: respx.MockRouter, reason: str
) -> dict:
    """Common assertions for a submission rejected by a check."""
    assert response.status_code == 422
    assert response.headers["Content-Type"] == "application/problem+json"
    body = response.json()
    assert body["reason"] == reason
    assert body["submission_id"].startswith("sub_")
    assert not mocked["put"].called

    [submission] = await stored(resources)
    assert submission.id == body["submission_id"]
    assert submission.status == "rejected"
    assert submission.quarantine_path is None
    [event] = await events(resources)
    assert event["data"]["status"] == "rejected"
    return body


async def test_file_over_the_size_limit(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    version = await use_policy(resources, **TINY_LIMIT)

    body = await rejected(await submit(client), resources, mocked, "file_too_large")

    assert body["type"] == "https://alexandria.test/problems/file-too-large"
    assert body["detail"] == f"The file is {len(samples.PDF)} bytes, over the limit of 50 bytes."
    checks = {check["name"]: check["result"] for check in body["checks"]}
    assert checks["size_limit"] == "fail"
    assert checks["quota"] == "skipped"
    assert not mocked["quota"].called
    [submission] = await stored(resources)
    assert submission.policy_version == version


async def test_request_far_over_the_size_limit(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    await use_policy(resources, **TINY_LIMIT)

    response = await submit(client, content=samples.PDF * 2000)

    assert response.status_code == 413
    assert response.json()["reason"] == "file_too_large"
    assert not mocked["collections"].called
    assert await stored(resources) == []


async def test_content_does_not_match_the_extension(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    response = await submit(client, content=samples.TEXT, filename="warranty.pdf")

    body = await rejected(response, resources, mocked, "mime_mismatch")
    assert body["type"] == "https://alexandria.test/problems/mime-mismatch"


async def test_blocked_type(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    response = await submit(client, content=samples.EXE, filename="setup.exe")

    await rejected(response, resources, mocked, "blocked_type")


async def test_duplicate_of_a_library_file(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    async with resources.sessions() as session:
        session.add(
            LibraryFile(
                file_id=4182,
                path="Library/Manuals/washing-machine-warranty.pdf",
                collection="Manuals",
                sha256=hashlib.sha256(samples.PDF).hexdigest(),
                size_bytes=len(samples.PDF),
                submitted_by="bob",
            )
        )
        await session.commit()

    body = await rejected(await submit(client), resources, mocked, "duplicate")

    assert body["type"] == "https://alexandria.test/problems/duplicate-file"
    assert body["title"] == "Duplicate file"
    assert body["existing_path"] == "Library/Manuals/washing-machine-warranty.pdf"


async def test_quota_exceeded(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    mocked["quota"].respond(json=ALLOWED | {"allowed": False, "remaining_bytes": 10})

    body = await rejected(await submit(client), resources, mocked, "quota_exceeded")

    assert body["type"] == "https://alexandria.test/problems/quota-exceeded"


@pytest.mark.parametrize(
    "failure",
    [httpx.ConnectError("refused"), httpx.ReadTimeout("slow"), httpx.Response(404)],
    ids=["down", "timeout", "no-route"],
)
async def test_observer_unavailable_means_pending_review(
    client: httpx.AsyncClient,
    resources: Resources,
    mocked: respx.MockRouter,
    failure: Exception | httpx.Response,
) -> None:
    if isinstance(failure, Exception):
        mocked["quota"].mock(side_effect=failure)
    else:
        mocked["quota"].mock(return_value=failure)

    response = await submit(client)

    assert response.status_code == 202
    assert response.json()["status"] == "pending_review"
    assert response.json()["checks"][-1]["result"] == "unavailable"
    assert mocked["put"].called


async def test_path_in_the_file_name_is_dropped(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    response = await submit(client, filename="../../Library/Manuals/warranty.pdf")

    assert response.status_code == 202
    submission_id = response.json()["id"]
    put = mocked["put"].calls.last.request
    assert put.url.path == f"{DAV_PATH}/Quarantine/{submission_id}/warranty.pdf"


# Nextcloud's limit is 250 bytes: "é" takes 2 of them.
LONGEST_NAME = "é" * 123 + ".pdf"


@pytest.mark.parametrize(
    "filename",
    [LONGEST_NAME, unicodedata.normalize("NFD", LONGEST_NAME)],
    ids=["composed", "decomposed"],
)
async def test_file_name_of_250_bytes(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter, filename: str
) -> None:
    response = await submit(client, filename=filename)

    assert response.status_code == 202
    body = response.json()
    assert body["filename"] == LONGEST_NAME
    put = mocked["put"].calls.last.request
    assert put.url.path == f"{DAV_PATH}/Quarantine/{body['id']}/{LONGEST_NAME}"


async def test_file_name_over_250_bytes(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    # 128 characters, but 252 bytes.
    response = await submit(client, filename="é" * 124 + ".pdf")

    assert response.status_code == 422
    error = response.json()["errors"][0]
    assert error["loc"] == ["body", "file"]
    assert error["msg"] == (
        "The file name takes 252 bytes in UTF-8, over the limit of 250"
        " (a letter with an accent takes 2 bytes)."
    )
    assert await stored(resources) == []
    assert not mocked["put"].called


@pytest.mark.parametrize(
    ("fields", "location"),
    [
        ({"collection": "Recipes"}, "collection"),
        ({"collection": ""}, "collection"),
        ({"filename": "..", "collection": "Manuals"}, "file"),
        ({"filename": "bad\u202egpj.pdf", "collection": "Manuals"}, "file"),
        ({"filename": "a" * 247 + ".pdf", "collection": "Manuals"}, "file"),
        ({"content": b"", "collection": "Manuals"}, "file"),
    ],
    ids=[
        "unknown-collection",
        "no-collection",
        "dot-dot",
        "control-character",
        "name-over-250-bytes",
        "empty",
    ],
)
async def test_invalid_form(
    client: httpx.AsyncClient,
    resources: Resources,
    mocked: respx.MockRouter,
    fields: dict,
    location: str,
) -> None:
    response = await submit(client, **fields)

    assert response.status_code == 422
    body = response.json()
    assert body["type"] == "https://alexandria.test/problems/validation-error"
    assert body["errors"][0]["loc"] == ["body", location]
    assert await stored(resources) == []
    assert not mocked["put"].called


async def test_missing_file(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    response = await client.post("/api/v1/submissions", data={"collection": "Manuals"}, auth=ALICE)

    assert response.status_code == 422
    assert response.json()["errors"][0]["loc"] == ["body", "file"]


async def test_upload_failure_leaves_nothing_behind(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    mocked["put"].respond(507)

    response = await submit(client)

    assert response.status_code == 503
    assert await stored(resources) == []
    assert await events(resources) == []
    assert mocked["delete"].called


async def test_each_submission_gets_its_own_folder(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    first = await submit(client, content=samples.TEXT, filename="notes.txt")
    second = await submit(client, content=samples.TEXT, filename="notes.txt")

    assert first.status_code == second.status_code == 202
    async with resources.sessions() as session:
        paths = set(await session.scalars(select(Submission.quarantine_path)))
        changes = await session.scalar(select(func.count()).select_from(StatusChange))
    assert len(paths) == 2
    assert changes == 2


async def test_list_collections(client: httpx.AsyncClient, mocked: respx.MockRouter) -> None:
    response = await client.get("/api/v1/collections", auth=ALICE)

    assert response.status_code == 200
    assert response.json() == {
        "items": [
            {"name": "Manuals", "path": "Library/Manuals"},
            {"name": "Taxes", "path": "Library/Taxes"},
        ],
        "total": 2,
    }


async def test_collections_need_credentials(
    client: httpx.AsyncClient, mocked: respx.MockRouter
) -> None:
    response = await client.get("/api/v1/collections")

    assert response.status_code == 401


async def test_collections_when_nextcloud_is_down(
    client: httpx.AsyncClient, mocked: respx.MockRouter
) -> None:
    mocked["collections"].mock(side_effect=httpx.ConnectError("refused"))

    response = await client.get("/api/v1/collections", auth=ALICE)

    assert response.status_code == 503
