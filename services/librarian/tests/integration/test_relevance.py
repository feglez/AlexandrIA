"""Relevance of the search with the real embedding model, also for the
passages that the language model gets with a question (stubbed here).

The model is the one baked into the image. fastembed loads it from
FASTEMBED_CACHE_PATH, or from a folder in the system's temporary directory,
and downloads it there the first time (about 240 MB). If it cannot be
downloaded these tests are skipped, except in CI, where they fail.

The checks compare ranks, not scores: the quantised model can give slightly
different scores on another CPU.
"""

import os
from collections.abc import Iterator

import httpx
import pytest
import respx
from fastembed import TextEmbedding

from librarian.answerer import Answerer
from librarian.config import Settings
from librarian.embeddings import Embedder, FastEmbedEmbedder
from librarian.resources import Resources
from tests.corpus import DOCUMENTS, QUERIES
from tests.integration.conftest import ALICE, index
from tests.ollama import FakeOllama, question_of

pytestmark = pytest.mark.usefixtures("mocked")


@pytest.fixture(scope="module")
def model() -> Iterator[FastEmbedEmbedder]:
    name = Settings.model_fields["embedding_model"].default
    try:
        # Only downloads the model files that are missing.
        TextEmbedding(name, lazy_load=True)
    except Exception as exc:
        if os.environ.get("CI"):
            pytest.fail(f"The embedding model cannot be downloaded: {exc}")
        pytest.skip(f"The embedding model cannot be downloaded: {exc}")
    embedder = FastEmbedEmbedder(name)
    yield embedder
    embedder.close()


@pytest.fixture
def embedder(model: FastEmbedEmbedder) -> Embedder:
    return model


@pytest.fixture
async def library(resources: Resources) -> None:
    for path, passages in DOCUMENTS.items():
        await index(resources, path, *passages)


async def search(client: httpx.AsyncClient, **params: str) -> list[str]:
    response = await client.get("/api/v1/search", params=params, auth=ALICE)
    assert response.status_code == 200
    return [result["path"] for result in response.json()["results"]]


@pytest.mark.usefixtures("library")
@pytest.mark.parametrize(("query", "expected"), QUERIES.items())
async def test_finds_the_document_with_the_same_meaning(
    client: httpx.AsyncClient, query: str, expected: str
) -> None:
    collection = expected.split("/")[1]

    everywhere = await search(client, q=query, k="3")
    in_collection = await search(client, q=query, k="3", collection=collection)

    assert everywhere[0] == expected
    assert in_collection[0] == expected
    assert all(path.split("/")[1] == collection for path in in_collection)


@pytest.mark.usefixtures("library")
async def test_questions_get_the_document_with_the_same_meaning_first(
    client: httpx.AsyncClient, resources: Resources, mocked: respx.MockRouter
) -> None:
    ollama = FakeOllama()
    mocked.post(f"{resources.settings.ollama_url}/api/chat").mock(side_effect=ollama.chat)
    asked = {}
    for question, expected in QUERIES.items():
        response = await client.post("/api/v1/questions", json={"question": question}, auth=ALICE)
        asked[response.json()["id"]] = expected

    answerer = Answerer(resources)
    while await answerer.answer_next():
        pass

    assert [question_of(body) for body in ollama.requests] == list(QUERIES)
    for body, expected in zip(ollama.requests, QUERIES.values(), strict=True):
        assert body["messages"][1]["content"].startswith(f"Passages:\n\n[1] {expected}\n")
    # The fake model answers from passage 1, the closest one.
    for question_id, expected in asked.items():
        response = await client.get(f"/api/v1/questions/{question_id}", auth=ALICE)
        assert [source["path"] for source in response.json()["sources"]] == [expected]
