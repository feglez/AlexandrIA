"""Client for the language model: Ollama's chat API.

The model gets a system message with the rules and a user message, and must
reply with JSON that follows a schema (Ollama's structured outputs). One
request writes one whole answer (no streaming).
"""

from dataclasses import dataclass
from typing import Any

import httpx

from librarian.config import Settings

# How long to wait for a connection, apart from the time an answer takes.
CONNECT_SECONDS = 5.0
# Tokens of the prompt and the answer together. Five passages of 800
# characters and a question take about 1,200.
CONTEXT_TOKENS = 4096
# Longest answer, in tokens: a few sentences take far fewer.
MAX_ANSWER_TOKENS = 512


class ModelError(Exception):
    """The model gave no answer. The message says why, for the member."""


@dataclass(frozen=True)
class Reply:
    # The model that wrote the reply, as Ollama names it.
    model: str
    content: str


class LanguageModel:
    def __init__(
        self,
        client: httpx.AsyncClient,
        model: str,
        timeout_seconds: float,
        num_thread: int | None = None,
    ) -> None:
        self._client = client
        self._model = model
        self._timeout_seconds = timeout_seconds
        self._num_thread = num_thread

    @classmethod
    def from_settings(cls, settings: Settings) -> "LanguageModel":
        timeout = httpx.Timeout(settings.ollama_timeout_seconds, connect=CONNECT_SECONDS)
        client = httpx.AsyncClient(base_url=settings.ollama_url, timeout=timeout)
        return cls(
            client,
            settings.ollama_model,
            settings.ollama_timeout_seconds,
            num_thread=settings.ollama_num_thread,
        )

    async def chat(self, system: str, user: str, schema: dict[str, Any]) -> Reply:
        """The model's reply to the two messages, as JSON that follows `schema`."""
        # Temperature 0: the same passages and question give the same answer.
        options: dict[str, Any] = {
            "temperature": 0,
            "num_ctx": CONTEXT_TOKENS,
            "num_predict": MAX_ANSWER_TOKENS,
        }
        # Without num_thread, Ollama uses one thread per CPU core.
        if self._num_thread is not None:
            options["num_thread"] = self._num_thread
        body = {
            "model": self._model,
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": user},
            ],
            "stream": False,
            "format": schema,
            "options": options,
        }
        try:
            response = await self._client.post("/api/chat", json=body)
        except (httpx.ConnectError, httpx.ConnectTimeout) as exc:
            raise ModelError(f"The language model is not available: {exc}") from exc
        except httpx.TimeoutException as exc:
            raise ModelError(
                f"The language model did not answer within {self._timeout_seconds:g} s"
            ) from exc
        except httpx.HTTPError as exc:
            raise ModelError(f"The language model is not available: {exc}") from exc
        if response.is_error:
            raise ModelError(
                f"The language model answered {response.status_code}: {_error_of(response)}"
            )
        try:
            answer = response.json()
            return Reply(
                model=answer.get("model") or self._model, content=answer["message"]["content"]
            )
        except (ValueError, KeyError, TypeError, AttributeError) as exc:
            raise ModelError("The reply of the language model cannot be read") from exc

    async def aclose(self) -> None:
        await self._client.aclose()


def _error_of(response: httpx.Response) -> str:
    """Ollama's error message, {"error": "..."}, or the start of the body."""
    try:
        return str(response.json()["error"])
    except (ValueError, KeyError, TypeError):
        return response.text[:200] or response.reason_phrase
