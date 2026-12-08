"""The client for Ollama's chat API, with Ollama mocked by respx."""

import json
from collections.abc import AsyncIterator

import httpx
import pytest
import respx

from librarian.config import Settings
from librarian.llm import CONTEXT_TOKENS, MAX_ANSWER_TOKENS, LanguageModel, ModelError

CHAT = "http://ollama:11434/api/chat"
SCHEMA = {"type": "object", "properties": {"answer": {"type": "string"}}}


def reply(content: str, model: str = "qwen2.5:1.5b") -> httpx.Response:
    # The fields of Ollama's answer that matter here, plus a few others.
    return httpx.Response(
        200,
        json={
            "model": model,
            "created_at": "2026-12-04T21:23:43.825608345Z",
            "message": {"role": "assistant", "content": content},
            "done": True,
            "done_reason": "stop",
            "prompt_eval_count": 346,
            "eval_count": 27,
        },
    )


@pytest.fixture
async def llm(settings: Settings) -> AsyncIterator[LanguageModel]:
    model = LanguageModel.from_settings(settings)
    yield model
    await model.aclose()


@respx.mock
async def test_sends_both_messages_and_the_schema(llm: LanguageModel) -> None:
    route = respx.post(CHAT).mock(return_value=reply('{"answer": "Three years."}'))

    answer = await llm.chat("The rules.", "The passages and the question.", SCHEMA)

    assert answer.content == '{"answer": "Three years."}'
    assert answer.model == "qwen2.5:1.5b"
    assert json.loads(route.calls.last.request.content) == {
        "model": "qwen2.5:1.5b",
        "messages": [
            {"role": "system", "content": "The rules."},
            {"role": "user", "content": "The passages and the question."},
        ],
        "stream": False,
        "format": SCHEMA,
        # No num_thread unless OLLAMA_NUM_THREAD is set: Ollama decides.
        "options": {"temperature": 0, "num_ctx": CONTEXT_TOKENS, "num_predict": MAX_ANSWER_TOKENS},
    }


@respx.mock
async def test_the_number_of_threads_is_sent_when_set(settings: Settings) -> None:
    route = respx.post(CHAT).mock(return_value=reply("{}"))
    llm = LanguageModel.from_settings(settings.model_copy(update={"ollama_num_thread": 2}))
    try:
        await llm.chat("s", "u", SCHEMA)
    finally:
        await llm.aclose()

    assert json.loads(route.calls.last.request.content)["options"] == {
        "temperature": 0,
        "num_ctx": CONTEXT_TOKENS,
        "num_predict": MAX_ANSWER_TOKENS,
        "num_thread": 2,
    }


@respx.mock
async def test_the_model_name_comes_from_the_reply(llm: LanguageModel) -> None:
    respx.post(CHAT).mock(return_value=reply("{}", model="qwen2.5:0.5b"))

    assert (await llm.chat("s", "u", SCHEMA)).model == "qwen2.5:0.5b"


@respx.mock
async def test_the_model_name_from_the_settings_is_used(settings: Settings) -> None:
    route = respx.post("http://llm.test/api/chat").mock(return_value=reply("{}"))
    custom = settings.model_copy(update={"ollama_url": "http://llm.test", "ollama_model": "x:1b"})
    llm = LanguageModel.from_settings(custom)
    try:
        await llm.chat("s", "u", SCHEMA)
    finally:
        await llm.aclose()

    assert json.loads(route.calls.last.request.content)["model"] == "x:1b"


async def test_an_answer_may_take_minutes_but_a_connection_only_seconds(
    llm: LanguageModel,
) -> None:
    timeout = llm._client.timeout

    assert (timeout.read, timeout.write, timeout.pool) == (300, 300, 300)
    assert timeout.connect == 5


@pytest.mark.parametrize(
    ("error", "message"),
    [
        (
            httpx.ConnectError("[Errno -3] Temporary failure in name resolution"),
            "The language model is not available: [Errno -3] Temporary failure in name resolution",
        ),
        (httpx.ConnectTimeout("timed out"), "The language model is not available: timed out"),
        (httpx.ReadTimeout("timed out"), "The language model did not answer within 300 s"),
        (
            httpx.RemoteProtocolError("Server disconnected"),
            "The language model is not available: Server disconnected",
        ),
    ],
)
@respx.mock
async def test_no_answer_is_a_model_error(
    llm: LanguageModel, error: Exception, message: str
) -> None:
    respx.post(CHAT).mock(side_effect=error)

    with pytest.raises(ModelError) as raised:
        await llm.chat("s", "u", SCHEMA)
    assert str(raised.value) == message


@respx.mock
async def test_an_error_from_ollama_is_a_model_error(llm: LanguageModel) -> None:
    # What Ollama answers when OLLAMA_MODEL was never downloaded.
    respx.post(CHAT).mock(
        return_value=httpx.Response(404, json={"error": "model 'qwen2.5:1.5b' not found"})
    )

    with pytest.raises(ModelError) as raised:
        await llm.chat("s", "u", SCHEMA)
    assert str(raised.value) == "The language model answered 404: model 'qwen2.5:1.5b' not found"


@respx.mock
async def test_an_error_without_json_shows_the_body(llm: LanguageModel) -> None:
    respx.post(CHAT).mock(return_value=httpx.Response(502, text="Bad gateway"))

    with pytest.raises(ModelError) as raised:
        await llm.chat("s", "u", SCHEMA)
    assert str(raised.value) == "The language model answered 502: Bad gateway"


@pytest.mark.parametrize(
    "response",
    [
        httpx.Response(200, text="not json"),
        httpx.Response(200, json={"model": "qwen2.5:1.5b", "done": True}),
        httpx.Response(200, json={"message": "no content"}),
        httpx.Response(200, json=["a list"]),
    ],
)
@respx.mock
async def test_a_reply_that_cannot_be_read_is_a_model_error(
    llm: LanguageModel, response: httpx.Response
) -> None:
    respx.post(CHAT).mock(return_value=response)

    with pytest.raises(ModelError) as raised:
        await llm.chat("s", "u", SCHEMA)
    assert str(raised.value) == "The reply of the language model cannot be read"
