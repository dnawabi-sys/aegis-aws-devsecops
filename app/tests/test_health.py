from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from aegis_api import __version__
from aegis_api.config import get_settings
from aegis_api.main import SECURITY_HEADERS


def test_health_is_public(client: TestClient) -> None:
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "version": __version__}


@pytest.mark.parametrize("path", ["/health", "/tasks", "/does-not-exist"])
def test_security_headers_on_every_response(client: TestClient, path: str) -> None:
    response = client.get(path)
    for name, value in SECURITY_HEADERS.items():
        assert response.headers[name] == value


@pytest.mark.parametrize("path", ["/docs", "/redoc", "/openapi.json"])
def test_docs_and_schema_are_not_served(client: TestClient, path: str) -> None:
    assert client.get(path).status_code == 404


def test_missing_table_name_is_a_config_error(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.delenv("TABLE_NAME", raising=False)
    get_settings.cache_clear()
    with pytest.raises(RuntimeError, match="TABLE_NAME"):
        get_settings()
    get_settings.cache_clear()
