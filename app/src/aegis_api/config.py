"""Runtime configuration, read from environment variables set by Terraform."""

from __future__ import annotations

import os
from dataclasses import dataclass
from functools import lru_cache


@dataclass(frozen=True)
class Settings:
    table_name: str
    aws_region: str


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    table_name = os.environ.get("TABLE_NAME")
    if not table_name:
        raise RuntimeError("TABLE_NAME environment variable is required")
    return Settings(
        table_name=table_name,
        aws_region=os.environ.get("AWS_REGION", "us-east-1"),
    )
