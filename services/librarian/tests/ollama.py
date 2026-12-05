"""Ollama's chat API for tests that need no language model.

Mount `FakeOllama.chat` as the side effect of a respx route. It records each
request and replies, as Ollama does with "stream": false, with the JSON the
test sets in `reply`.
"""

import asyncio
import json
from typing import Any

import httpx


def question_of(body: dict[str, Any]) -> str:
    """The question in a request built by librarian.prompt."""
    return body["messages"][1]["content"].rsplit("\nQuestion: ", 1)[1]


class FakeOllama:
    def __init__(self) -> None:
        self.requests: list[dict[str, Any]] = []
        # What the model replies: an answer from the first passage.
        self.reply: dict[str, Any] = {"found": True, "answer": "From the library.", "passages": [1]}
        self.model = "qwen2.5:1.5b"
        # When set, each request waits until the test opens the gate.
        self.gate: asyncio.Event | None = None
        # Seconds each reply takes, to give overlapping requests a chance.
        self.delay = 0.0
        self.in_flight = 0
        self.most_in_flight = 0
        self._received = asyncio.Event()

    @property
    def questions(self) -> list[str]:
        return [question_of(body) for body in self.requests]

    async def chat(self, request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content)
        self.requests.append(body)
        self._received.set()
        self.in_flight += 1
        self.most_in_flight = max(self.most_in_flight, self.in_flight)
        try:
            if self.gate is not None:
                await self.gate.wait()
            if self.delay:
                await asyncio.sleep(self.delay)
        finally:
            self.in_flight -= 1
        message = {"role": "assistant", "content": json.dumps(self.reply)}
        return httpx.Response(200, json={"model": self.model, "message": message, "done": True})

    async def received(self, count: int) -> None:
        """Wait until `count` requests have arrived (at most 10 s)."""
        async with asyncio.timeout(10):
            while len(self.requests) < count:
                self._received.clear()
                await self._received.wait()
