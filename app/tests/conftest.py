from __future__ import annotations

from collections.abc import Iterator
from typing import Any

import boto3
import pytest
from fastapi.testclient import TestClient
from moto import mock_aws

from aegis_api import main
from aegis_api.config import get_settings

TABLE_NAME = "aegis-test-tasks"
REGION = "us-east-1"

# Header used ONLY by the test wrapper below to simulate API Gateway's authorizer.
# The production app never reads identity from headers.
TEST_SUB_HEADER = "x-test-cognito-sub"


class FakeApiGateway:
    """Wraps the ASGI app the way API Gateway + Mangum would: if the test sends
    TEST_SUB_HEADER, inject an ``aws.event`` whose authorizer claims carry that sub.
    The real ``get_current_user`` dependency then runs unchanged."""

    def __init__(self, app: Any) -> None:
        self.app = app

    async def __call__(self, scope: dict[str, Any], receive: Any, send: Any) -> None:
        if scope["type"] == "http":
            headers = dict(scope.get("headers", []))
            sub = headers.get(TEST_SUB_HEADER.encode())
            if sub is not None:
                claims = {"sub": sub.decode(), "token_use": "id"}
                scope = {
                    **scope,
                    "aws.event": {"requestContext": {"authorizer": {"claims": claims}}},
                }
        await self.app(scope, receive, send)


def as_user(sub: str) -> dict[str, str]:
    return {TEST_SUB_HEADER: sub}


def _clear_caches() -> None:
    get_settings.cache_clear()
    main._table.cache_clear()


@pytest.fixture
def aws_env(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    monkeypatch.setenv("TABLE_NAME", TABLE_NAME)
    monkeypatch.setenv("AWS_REGION", REGION)
    monkeypatch.setenv("AWS_DEFAULT_REGION", REGION)
    # moto never contacts AWS; dummy values stop boto3 from looking for real credentials.
    for var in ("AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN"):
        monkeypatch.setenv(var, "testing")
    _clear_caches()
    yield
    _clear_caches()
    main.app.dependency_overrides.clear()


@pytest.fixture
def table(aws_env: None) -> Iterator[Any]:
    with mock_aws():
        dynamodb = boto3.resource("dynamodb", region_name=REGION)
        yield dynamodb.create_table(
            TableName=TABLE_NAME,
            KeySchema=[
                {"AttributeName": "pk", "KeyType": "HASH"},
                {"AttributeName": "sk", "KeyType": "RANGE"},
            ],
            AttributeDefinitions=[
                {"AttributeName": "pk", "AttributeType": "S"},
                {"AttributeName": "sk", "AttributeType": "S"},
            ],
            BillingMode="PAY_PER_REQUEST",
        )


@pytest.fixture
def client(table: Any) -> Iterator[TestClient]:
    with TestClient(FakeApiGateway(main.app)) as test_client:
        yield test_client
