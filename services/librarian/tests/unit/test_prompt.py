"""The prompt and the reading of the model's reply."""

import json

import pytest

from librarian import prompt
from librarian.llm import ModelError
from librarian.search import Hit


def hit(number: int, text: str = "") -> Hit:
    return Hit(
        document_id=f"doc_{number}",
        path=f"Library/Manuals/manual-{number}.pdf",
        collection="Manuals",
        file_id=4180 + number,
        text=text or f"Passage number {number}.",
        distance=0.1 * number,
    )


HITS = [hit(1), hit(2), hit(3)]


def reply(
    found: bool = True, answer: str = "Three years.", passages: list[int] | None = None
) -> str:
    return json.dumps({"found": found, "answer": answer, "passages": passages or []})


def test_the_rules_restrict_the_answer_to_the_passages() -> None:
    assert "Use only these passages, never your own knowledge." in prompt.SYSTEM
    assert "in the same language as the question" in prompt.SYSTEM
    assert "the numbers of the passages the answer comes from" in prompt.SYSTEM
    assert prompt.SCHEMA["required"] == ["found", "answer", "passages"]


def test_the_passages_are_numbered_with_their_path_before_the_question() -> None:
    hits = [
        hit(1, "Warranty: three years from the date of purchase."),
        hit(2, "Invoice date: 12/03/2026.\nWashing machine WM-800."),
    ]

    message = prompt.user_message("When does the warranty expire?", hits)

    assert message == (
        "Passages:\n\n"
        "[1] Library/Manuals/manual-1.pdf\nWarranty: three years from the date of purchase.\n\n"
        "[2] Library/Manuals/manual-2.pdf\nInvoice date: 12/03/2026.\nWashing machine WM-800.\n\n"
        "Question: When does the warranty expire?"
    )


def test_the_sources_are_the_passages_the_model_names() -> None:
    answer = prompt.read(reply(answer="  Three years. ", passages=[3, 1]), HITS)

    assert answer.text == "Three years."
    assert answer.sources == [HITS[2], HITS[0]]


def test_each_passage_is_a_source_once_and_unknown_numbers_are_ignored() -> None:
    answer = prompt.read(reply(passages=[2, 0, 2, 4, -1, 1]), HITS)

    assert answer.sources == [HITS[1], HITS[0]]


@pytest.mark.parametrize("passages", [[], [7], [0, 4]])
def test_without_valid_numbers_every_passage_is_a_source(passages: list[int]) -> None:
    # The answer can only come from the passages the model was given.
    assert prompt.read(reply(passages=passages), HITS).sources == HITS


@pytest.mark.parametrize(
    "content",
    [
        reply(found=False, answer="", passages=[]),
        # Replies of qwen2.5:1.5b to a question the passages do not answer.
        '{ "found": false, "answer": "false", "passages": [] }',
        '{"found": false, "answer": "No se proporcionó una cita para el dentista.", '
        '"passages": []}',
        # Found, but with nothing to say.
        reply(found=True, answer="  ", passages=[1]),
    ],
)
def test_an_answer_that_was_not_found_is_written_by_librarian(content: str) -> None:
    answer = prompt.read(content, HITS)

    assert (
        answer.text == prompt.NOT_FOUND == "The library's documents do not have this information."
    )
    assert answer.sources == []


def test_the_not_found_answer_has_no_sources() -> None:
    assert prompt.not_found() == prompt.Answer(prompt.NOT_FOUND, [])


@pytest.mark.parametrize(
    "content",
    [
        "The warranty lasts three years [1].",
        '{"answer": "Three years.", "passages": [1]}',
        '{"found": "maybe", "answer": "Three years.", "passages": [1]}',
        '{"found": true, "answer": "Three years.", "passages": [1',
        "",
    ],
)
def test_a_reply_that_does_not_follow_the_schema_cannot_be_read(content: str) -> None:
    with pytest.raises(ModelError) as raised:
        prompt.read(content, HITS)
    assert str(raised.value) == "The reply of the language model cannot be read"
