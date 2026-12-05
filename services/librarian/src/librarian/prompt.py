"""The prompt that asks the language model to answer from the library, and
how its reply is read (README section 5.3).

The model gets the passages closest to the question, numbered, and must
reply with JSON: whether the passages answer the question, the answer, and
the numbers of the passages it comes from. Those passages are the sources of
the answer. When the passages do not answer the question, librarian writes
the answer itself: a small model does not say so reliably in its own words.
"""

from collections.abc import Sequence
from dataclasses import dataclass

from pydantic import BaseModel, ValidationError

from librarian.llm import ModelError
from librarian.search import Hit

NOT_FOUND = "The library's documents do not have this information."

SYSTEM = """\
You answer questions about the documents of a household library.
The user's message has numbered passages from the library, and then the question.
Use only these passages, never your own knowledge.
Reply in JSON with these fields:
- found: true if the passages answer the question, false if they do not.
- answer: the answer in a few sentences, written in the same language as the question,
  even when the passages are in another language.
- passages: the numbers of the passages the answer comes from."""

# The reply's JSON schema, which Ollama makes the model follow.
SCHEMA = {
    "type": "object",
    "properties": {
        "found": {"type": "boolean"},
        "answer": {"type": "string"},
        "passages": {"type": "array", "items": {"type": "integer"}},
    },
    "required": ["found", "answer", "passages"],
}


class _Reply(BaseModel):
    found: bool
    answer: str
    passages: list[int] = []


@dataclass(frozen=True)
class Answer:
    text: str
    # The passages the answer comes from; none when it was not found.
    sources: list[Hit]


def not_found() -> Answer:
    return Answer(NOT_FOUND, [])


def user_message(question: str, hits: Sequence[Hit]) -> str:
    """The passages, numbered from 1 and with their path, then the question."""
    passages = "\n\n".join(
        f"[{number}] {hit.path}\n{hit.text}" for number, hit in enumerate(hits, start=1)
    )
    return f"Passages:\n\n{passages}\n\nQuestion: {question}"


def read(content: str, hits: Sequence[Hit]) -> Answer:
    """The answer in the model's reply to user_message(question, hits).

    Raises ModelError if the reply does not follow the schema.
    """
    try:
        reply = _Reply.model_validate_json(content)
    except ValidationError as exc:
        raise ModelError("The reply of the language model cannot be read") from exc
    text = reply.answer.strip()
    if not reply.found or not text:
        return not_found()
    # Each passage once, in the model's order; numbers out of range are ignored.
    numbers = dict.fromkeys(number for number in reply.passages if 1 <= number <= len(hits))
    # The answer can only come from the passages the model was given.
    sources = [hits[number - 1] for number in numbers] or list(hits)
    return Answer(text, sources)
