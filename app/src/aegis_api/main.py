"""FastAPI app and the Lambda entry point (``aegis_api.main.handler``)."""

from __future__ import annotations

import logging
from functools import lru_cache
from typing import Annotated, Any

import boto3
from fastapi import Depends, FastAPI, HTTPException, Path, Response, status
from fastapi.responses import JSONResponse
from mangum import Mangum
from starlette.datastructures import MutableHeaders
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from . import __version__
from .auth import get_current_user
from .config import get_settings
from .models import Task, TaskCreate, TaskUpdate
from .repository import TaskRepository

logger = logging.getLogger("aegis_api")

SECURITY_HEADERS = {
    "Strict-Transport-Security": "max-age=63072000; includeSubDomains",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
    "Referrer-Policy": "no-referrer",
    "Cross-Origin-Resource-Policy": "same-origin",
    "Cache-Control": "no-store",
}

TASK_ID_PATTERN = r"^[0-9a-f]{32}$"


class SecurityMiddleware:
    """Adds security headers to every response, and turns unhandled errors into a plain
    JSON 500 (still with headers) so no stack trace or internal detail reaches the client."""

    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        response_started = False

        async def send_with_headers(message: Message) -> None:
            nonlocal response_started
            if message["type"] == "http.response.start":
                response_started = True
                headers = MutableHeaders(scope=message)
                for name, value in SECURITY_HEADERS.items():
                    headers.setdefault(name, value)
            await send(message)

        try:
            await self.app(scope, receive, send_with_headers)
        except Exception:
            logger.exception("Unhandled error")  # full detail goes to logs only
            if response_started:
                raise
            error = JSONResponse({"detail": "Internal Server Error"}, status_code=500)
            await error(scope, receive, send_with_headers)


# Interactive docs and the schema endpoint are off in the deployed API to reduce attack
# surface. scripts/export_openapi.py writes the schema at build time for the ZAP scan.
app = FastAPI(
    title="Aegis Tasks API",
    version=__version__,
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
)
app.add_middleware(SecurityMiddleware)


@lru_cache(maxsize=1)
def _table() -> Any:
    settings = get_settings()
    return boto3.resource("dynamodb", region_name=settings.aws_region).Table(settings.table_name)


def get_repository() -> TaskRepository:
    return TaskRepository(_table())


# Auth is declared first in every route so a request without identity is rejected
# before any configuration or database work happens.
UserId = Annotated[str, Depends(get_current_user)]
Repo = Annotated[TaskRepository, Depends(get_repository)]
TaskId = Annotated[str, Path(pattern=TASK_ID_PATTERN, description="32-char hex task id")]


def _not_found() -> HTTPException:
    # Another user's task also returns 404, so ids can't be probed for existence.
    return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found")


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok", "version": __version__}


@app.get("/tasks")
def list_tasks(user: UserId, repo: Repo) -> list[Task]:
    return repo.list_tasks(user)


@app.post("/tasks", status_code=status.HTTP_201_CREATED)
def create_task(body: TaskCreate, user: UserId, repo: Repo) -> Task:
    return repo.create_task(user, body)


@app.get("/tasks/{task_id}")
def get_task(task_id: TaskId, user: UserId, repo: Repo) -> Task:
    task = repo.get_task(user, task_id)
    if task is None:
        raise _not_found()
    return task


@app.patch("/tasks/{task_id}")
def update_task(task_id: TaskId, body: TaskUpdate, user: UserId, repo: Repo) -> Task:
    task = repo.update_task(user, task_id, body)
    if task is None:
        raise _not_found()
    return task


@app.delete("/tasks/{task_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_task(task_id: TaskId, user: UserId, repo: Repo) -> Response:
    if not repo.delete_task(user, task_id):
        raise _not_found()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


handler = Mangum(app, lifespan="off")
