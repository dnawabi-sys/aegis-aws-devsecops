"""Caller identity.

API Gateway's Cognito authorizer validates the JWT before Lambda is invoked, then passes the
token's claims in the event. Mangum exposes that event as ``request.scope["aws.event"]``.

Identity is read ONLY from there, never from headers, query strings or the body, which the
client controls. If the claims are missing (for example, if a route was misconfigured without
an authorizer), the request is rejected: defense in depth.
"""

from __future__ import annotations

from typing import Any

from fastapi import HTTPException, Request, status


def _claims(request: Request) -> dict[str, Any]:
    event = request.scope.get("aws.event")
    if not isinstance(event, dict):
        return {}
    claims = event.get("requestContext", {}).get("authorizer", {}).get("claims")
    return claims if isinstance(claims, dict) else {}


def get_current_user(request: Request) -> str:
    """Return the caller's Cognito user id (the ``sub`` claim), or raise 401."""
    sub = _claims(request).get("sub")
    if not isinstance(sub, str) or not sub:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Unauthorized",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return sub
