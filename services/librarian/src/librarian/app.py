"""FastAPI application. The API is served under /api/v1."""

from importlib.metadata import version

from fastapi import FastAPI

from librarian.api import documents, health, questions, reindex, search
from librarian.problems import install_problem_handlers
from librarian.resources import Resources


def create_public_app(resources: Resources) -> FastAPI:
    app = FastAPI(title="librarian", version=version("librarian"))
    app.state.resources = resources
    install_problem_handlers(app)
    app.include_router(health.router)
    app.include_router(search.router)
    app.include_router(questions.router)
    app.include_router(documents.router)
    app.include_router(reindex.router)
    return app
