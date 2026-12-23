from __future__ import annotations

from typing import Any

import pytest
from botocore.exceptions import ClientError
from fastapi.testclient import TestClient

from aegis_api import main
from aegis_api.main import SECURITY_HEADERS
from aegis_api.models import TaskCreate, TaskUpdate
from aegis_api.repository import TaskRepository

from .conftest import as_user

ALICE = as_user("alice-sub")
BOB = as_user("bob-sub")
MISSING_ID = "0" * 32


def create(client: TestClient, headers: dict[str, str], **body: Any) -> dict[str, Any]:
    response = client.post("/tasks", json={"title": "Write tests", **body}, headers=headers)
    assert response.status_code == 201, response.text
    return response.json()


# ---------- Happy path ----------


def test_create_and_get_task(client: TestClient) -> None:
    task = create(client, ALICE, description="cover the edge cases")
    assert len(task["id"]) == 32
    assert task["title"] == "Write tests"
    assert task["description"] == "cover the edge cases"
    assert task["done"] is False
    assert task["created_at"] == task["updated_at"]

    response = client.get(f"/tasks/{task['id']}", headers=ALICE)
    assert response.status_code == 200
    assert response.json() == task


def test_list_returns_own_tasks(client: TestClient) -> None:
    first = create(client, ALICE, title="one")
    second = create(client, ALICE, title="two")
    response = client.get("/tasks", headers=ALICE)
    assert response.status_code == 200
    assert {t["id"] for t in response.json()} == {first["id"], second["id"]}


def test_title_whitespace_is_stripped(client: TestClient) -> None:
    assert create(client, ALICE, title="  padded  ")["title"] == "padded"


def test_patch_updates_fields(client: TestClient) -> None:
    task = create(client, ALICE)
    response = client.patch(
        f"/tasks/{task['id']}", json={"done": True, "title": "Renamed"}, headers=ALICE
    )
    assert response.status_code == 200
    updated = response.json()
    assert updated["done"] is True
    assert updated["title"] == "Renamed"
    assert updated["created_at"] == task["created_at"]
    assert updated["updated_at"] >= task["updated_at"]


def test_patch_null_description_clears_it(client: TestClient) -> None:
    task = create(client, ALICE, description="temporary")
    response = client.patch(f"/tasks/{task['id']}", json={"description": None}, headers=ALICE)
    assert response.status_code == 200
    assert response.json()["description"] is None


def test_delete_task(client: TestClient) -> None:
    task = create(client, ALICE)
    response = client.delete(f"/tasks/{task['id']}", headers=ALICE)
    assert response.status_code == 204
    assert response.content == b""
    assert client.get(f"/tasks/{task['id']}", headers=ALICE).status_code == 404
    assert client.delete(f"/tasks/{task['id']}", headers=ALICE).status_code == 404


# ---------- Tenant isolation ----------


def test_users_cannot_see_each_others_tasks(client: TestClient) -> None:
    alice_task = create(client, ALICE)
    assert client.get("/tasks", headers=BOB).json() == []
    assert client.get(f"/tasks/{alice_task['id']}", headers=BOB).status_code == 404


def test_users_cannot_change_or_delete_each_others_tasks(client: TestClient) -> None:
    alice_task = create(client, ALICE)
    path = f"/tasks/{alice_task['id']}"
    assert client.patch(path, json={"done": True}, headers=BOB).status_code == 404
    assert client.delete(path, headers=BOB).status_code == 404
    # Alice's task is untouched.
    assert client.get(path, headers=ALICE).json() == alice_task


def test_unknown_task_is_404(client: TestClient) -> None:
    path = f"/tasks/{MISSING_ID}"
    assert client.get(path, headers=ALICE).status_code == 404
    assert client.patch(path, json={"done": True}, headers=ALICE).status_code == 404


# ---------- Authentication ----------


@pytest.mark.parametrize(
    ("method", "path"),
    [
        ("GET", "/tasks"),
        ("POST", "/tasks"),
        ("GET", f"/tasks/{MISSING_ID}"),
        ("PATCH", f"/tasks/{MISSING_ID}"),
        ("DELETE", f"/tasks/{MISSING_ID}"),
    ],
)
def test_requests_without_claims_are_rejected(client: TestClient, method: str, path: str) -> None:
    response = client.request(method, path, json={"title": "x"})
    assert response.status_code == 401
    assert response.headers["WWW-Authenticate"] == "Bearer"


def test_identity_headers_from_client_are_ignored(client: TestClient) -> None:
    # Headers a client might try in order to impersonate someone. Only the authorizer counts.
    spoofed = {"x-user-id": "alice-sub", "x-amzn-oidc-identity": "alice-sub"}
    assert client.get("/tasks", headers=spoofed).status_code == 401


# ---------- Validation ----------


@pytest.mark.parametrize(
    "body",
    [
        {},
        {"title": ""},
        {"title": "   "},
        {"title": "x" * 201},
        {"title": "ok", "description": "x" * 2001},
        {"title": "ok", "is_admin": True},
        {"title": 123},
    ],
)
def test_invalid_create_body_is_422(client: TestClient, body: dict[str, Any]) -> None:
    assert client.post("/tasks", json=body, headers=ALICE).status_code == 422


@pytest.mark.parametrize(
    "body",
    [{}, {"title": None}, {"done": None}, {"done": "maybe"}, {"owner": "bob-sub"}],
)
def test_invalid_patch_body_is_422(client: TestClient, body: dict[str, Any]) -> None:
    task = create(client, ALICE)
    assert client.patch(f"/tasks/{task['id']}", json=body, headers=ALICE).status_code == 422


@pytest.mark.parametrize("bad_id", ["abc", "../../etc/passwd", "Z" * 32, "0" * 33])
def test_malformed_task_id_is_rejected(client: TestClient, bad_id: str) -> None:
    assert client.get(f"/tasks/{bad_id}", headers=ALICE).status_code in (404, 422)


# ---------- Error handling ----------


class _FailingRepository:
    def list_tasks(self, user_id: str) -> list[Any]:
        raise RuntimeError("database credentials are /secret/path")


def test_unhandled_errors_are_generic_500(client: TestClient) -> None:
    main.app.dependency_overrides[main.get_repository] = _FailingRepository
    response = client.get("/tasks", headers=ALICE)
    assert response.status_code == 500
    assert response.json() == {"detail": "Internal Server Error"}
    assert "secret" not in response.text
    for name, value in SECURITY_HEADERS.items():
        assert response.headers[name] == value


class _ThrottledTable:
    """A table whose writes fail with an error that is not a condition failure."""

    @staticmethod
    def _error() -> ClientError:
        return ClientError(
            {"Error": {"Code": "ProvisionedThroughputExceededException", "Message": "slow down"}},
            "UpdateItem",
        )

    def update_item(self, **_: Any) -> None:
        raise self._error()

    def delete_item(self, **_: Any) -> None:
        raise self._error()


def test_repository_reraises_unexpected_dynamodb_errors() -> None:
    repo = TaskRepository(_ThrottledTable())
    with pytest.raises(ClientError):
        repo.update_task("alice-sub", MISSING_ID, TaskUpdate(done=True))
    with pytest.raises(ClientError):
        repo.delete_task("alice-sub", MISSING_ID)


def test_repository_keys_are_scoped_to_user(table: Any) -> None:
    repo = TaskRepository(table)
    task = repo.create_task("alice-sub", TaskCreate(title="scoped"))
    item = table.get_item(Key={"pk": "USER#alice-sub", "sk": f"TASK#{task.id}"})["Item"]
    assert item["title"] == "scoped"
