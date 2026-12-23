"""End-to-end through the real Lambda entry point with API Gateway REST proxy events."""

from __future__ import annotations

import json
from types import SimpleNamespace
from typing import Any

from aegis_api.main import handler

CONTEXT = SimpleNamespace(aws_request_id="test-request-id", function_name="aegis-test-api")


def rest_event(method: str, path: str, body: Any = None, sub: str | None = None) -> dict[str, Any]:
    """A trimmed API Gateway REST (v1) proxy event, the shape Lambda really receives."""
    request_context: dict[str, Any] = {
        "resourcePath": path,
        "httpMethod": method,
        "path": f"/v1{path}",
        "stage": "v1",
        "requestId": "req-123",
        "identity": {"sourceIp": "203.0.113.10", "userAgent": "pytest"},
    }
    if sub is not None:
        request_context["authorizer"] = {"claims": {"sub": sub, "token_use": "id"}}
    return {
        "resource": path,
        "path": path,
        "httpMethod": method,
        "headers": {"Host": "api.example.com", "Content-Type": "application/json"},
        "multiValueHeaders": {
            "Host": ["api.example.com"],
            "Content-Type": ["application/json"],
        },
        "queryStringParameters": None,
        "multiValueQueryStringParameters": None,
        "pathParameters": None,
        "stageVariables": None,
        "requestContext": request_context,
        "body": json.dumps(body) if body is not None else None,
        "isBase64Encoded": False,
    }


def test_handler_create_then_list(table: Any) -> None:
    created = handler(rest_event("POST", "/tasks", {"title": "via lambda"}, sub="carol"), CONTEXT)
    assert created["statusCode"] == 201
    task = json.loads(created["body"])
    assert task["title"] == "via lambda"

    listed = handler(rest_event("GET", "/tasks", sub="carol"), CONTEXT)
    assert listed["statusCode"] == 200
    assert [t["id"] for t in json.loads(listed["body"])] == [task["id"]]
    assert listed["headers"]["x-content-type-options"] == "nosniff"


def test_handler_without_authorizer_claims_is_401(table: Any) -> None:
    response = handler(rest_event("GET", "/tasks"), CONTEXT)
    assert response["statusCode"] == 401


def test_handler_health(table: Any) -> None:
    response = handler(rest_event("GET", "/health"), CONTEXT)
    assert response["statusCode"] == 200
    assert json.loads(response["body"])["status"] == "ok"
