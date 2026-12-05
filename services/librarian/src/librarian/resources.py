"""Clients shared by the whole process."""

import asyncio
from dataclasses import dataclass, field
from http.cookiejar import CookieJar, DefaultCookiePolicy

import httpx
from redis.asyncio import Redis
from sqlalchemy.ext.asyncio import (
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)

from librarian.auth import NextcloudAuthenticator
from librarian.config import Settings
from librarian.embeddings import Embedder
from librarian.events import EventPublisher
from librarian.library import LibraryFiles
from librarian.llm import LanguageModel


def nextcloud_client(settings: Settings) -> httpx.AsyncClient:
    """HTTP client for Nextcloud that never keeps cookies.

    The same client sends the credentials of many users. Nextcloud answers
    with session cookies, and a request that carried them back would be
    authenticated as that session's user, whatever credentials it sent.
    """
    no_cookies = CookieJar(policy=DefaultCookiePolicy(allowed_domains=[]))
    return httpx.AsyncClient(base_url=settings.nextcloud_url, timeout=10.0, cookies=no_cookies)


@dataclass
class Resources:
    settings: Settings
    engine: AsyncEngine
    sessions: async_sessionmaker[AsyncSession]
    redis: Redis
    nextcloud: httpx.AsyncClient
    authenticator: NextcloudAuthenticator
    embedder: Embedder
    events: EventPublisher
    library: LibraryFiles
    llm: LanguageModel
    # Set when documents are queued, so the indexer does not wait for its
    # next poll.
    indexer_wakeup: asyncio.Event = field(default_factory=asyncio.Event)
    # Set when a member asks a question, for the same reason.
    answerer_wakeup: asyncio.Event = field(default_factory=asyncio.Event)

    @classmethod
    def from_settings(cls, settings: Settings, embedder: Embedder) -> "Resources":
        """The caller loads the embedder (the real model is slow to load) and closes it."""
        engine = create_async_engine(settings.database_url, pool_pre_ping=True)
        redis = Redis.from_url(settings.redis_url)
        nextcloud = nextcloud_client(settings)
        return cls(
            settings=settings,
            engine=engine,
            sessions=async_sessionmaker(engine, expire_on_commit=False),
            redis=redis,
            nextcloud=nextcloud,
            authenticator=NextcloudAuthenticator(nextcloud, redis, settings.auth_cache_seconds),
            embedder=embedder,
            events=EventPublisher(redis, settings.events_stream),
            library=LibraryFiles(
                nextcloud,
                settings.nextcloud_service_user,
                settings.nextcloud_service_password,
                settings.library_folder,
            ),
            llm=LanguageModel.from_settings(settings),
        )

    async def aclose(self) -> None:
        await self.llm.aclose()
        await self.nextcloud.aclose()
        await self.redis.aclose()
        await self.engine.dispose()
