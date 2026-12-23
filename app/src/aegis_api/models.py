"""Request and response models. Strict validation: unknown fields are rejected."""

from __future__ import annotations

from datetime import datetime
from typing import Self

from pydantic import BaseModel, ConfigDict, Field, model_validator

TITLE_MAX = 200
DESCRIPTION_MAX = 2000

_STRICT = ConfigDict(extra="forbid", str_strip_whitespace=True)


class TaskCreate(BaseModel):
    model_config = _STRICT

    title: str = Field(min_length=1, max_length=TITLE_MAX)
    description: str | None = Field(default=None, max_length=DESCRIPTION_MAX)


class TaskUpdate(BaseModel):
    """Partial update. Send only the fields to change; ``description: null`` clears it."""

    model_config = _STRICT

    title: str | None = Field(default=None, min_length=1, max_length=TITLE_MAX)
    description: str | None = Field(default=None, max_length=DESCRIPTION_MAX)
    done: bool | None = None

    @model_validator(mode="after")
    def _check_fields(self) -> Self:
        if not self.model_fields_set:
            raise ValueError("at least one field must be provided")
        for field in ("title", "done"):
            if field in self.model_fields_set and getattr(self, field) is None:
                raise ValueError(f"{field} cannot be null")
        return self


class Task(BaseModel):
    id: str
    title: str
    description: str | None = None
    done: bool = False
    created_at: datetime
    updated_at: datetime
