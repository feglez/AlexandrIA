import pytest

from librarian.config import Settings


def test_reads_environment_variables(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("DATABASE_URL", "postgresql+asyncpg://u:p@db/librarian")
    monkeypatch.setenv("REDIS_URL", "redis://redis:6379/1")
    monkeypatch.setenv("PUBLIC_PORT", "9000")
    monkeypatch.setenv("NEXTCLOUD_SERVICE_PASSWORD", "service-password")

    settings = Settings()

    assert settings.database_url == "postgresql+asyncpg://u:p@db/librarian"
    assert settings.public_port == 9000
    assert settings.embedding_model.endswith("paraphrase-multilingual-MiniLM-L12-v2")
    assert settings.curators_group == "curators"
    assert settings.events_stream == "alexandria.events"
    assert settings.events_group == "librarian"
    assert settings.nextcloud_service_user == "alexandria"
    assert settings.library_folder == "Library"
    # The compose service of the language model, and the model it downloads.
    assert settings.ollama_url == "http://ollama:11434"
    assert settings.ollama_model == "qwen2.5:1.5b"
    assert settings.ollama_timeout_seconds == 300


@pytest.mark.parametrize(
    ("variable", "field"),
    [("EMBEDDING_THREADS", "embedding_threads"), ("OLLAMA_NUM_THREAD", "ollama_num_thread")],
)
def test_the_threads_of_the_models_are_optional(
    monkeypatch: pytest.MonkeyPatch, variable: str, field: str
) -> None:
    monkeypatch.setenv("DATABASE_URL", "postgresql+asyncpg://u:p@db/librarian")
    monkeypatch.setenv("REDIS_URL", "redis://redis:6379/1")
    monkeypatch.setenv("NEXTCLOUD_SERVICE_PASSWORD", "service-password")
    monkeypatch.delenv(variable, raising=False)

    # Unset, the model uses one thread per CPU core.
    assert getattr(Settings(), field) is None

    monkeypatch.setenv(variable, "2")

    assert getattr(Settings(), field) == 2


def test_database_and_redis_are_required(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.delenv("REDIS_URL", raising=False)

    with pytest.raises(ValueError, match="database_url"):
        Settings()


def test_the_service_password_is_required(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("DATABASE_URL", "postgresql+asyncpg://u:p@db/librarian")
    monkeypatch.setenv("REDIS_URL", "redis://redis:6379/1")
    monkeypatch.delenv("NEXTCLOUD_SERVICE_PASSWORD", raising=False)

    with pytest.raises(ValueError, match="nextcloud_service_password"):
        Settings()
