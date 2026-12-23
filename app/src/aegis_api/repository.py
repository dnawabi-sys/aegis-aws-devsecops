"""DynamoDB access for tasks.

Single-table layout: ``pk = USER#<cognito sub>``, ``sk = TASK#<task id>``. Every operation is
keyed by the caller's own partition key, so one user can never read or change another user's
items, even with a guessed task id.
"""

from __future__ import annotations

import uuid
from datetime import UTC, datetime
from typing import Any

from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError

from .models import Task, TaskCreate, TaskUpdate

MAX_LIST_ITEMS = 100
_CONDITION_FAILED = "ConditionalCheckFailedException"


def _now() -> str:
    return datetime.now(UTC).isoformat()


def _is_condition_failure(error: ClientError) -> bool:
    return error.response.get("Error", {}).get("Code") == _CONDITION_FAILED


class TaskRepository:
    def __init__(self, table: Any) -> None:
        self._table = table

    @staticmethod
    def _key(user_id: str, task_id: str) -> dict[str, str]:
        return {"pk": f"USER#{user_id}", "sk": f"TASK#{task_id}"}

    @staticmethod
    def _to_task(item: dict[str, Any]) -> Task:
        return Task(
            id=item["id"],
            title=item["title"],
            description=item.get("description"),
            done=bool(item.get("done", False)),
            created_at=item["created_at"],
            updated_at=item["updated_at"],
        )

    def list_tasks(self, user_id: str) -> list[Task]:
        response = self._table.query(
            KeyConditionExpression=Key("pk").eq(f"USER#{user_id}") & Key("sk").begins_with("TASK#"),
            Limit=MAX_LIST_ITEMS,
        )
        return [self._to_task(item) for item in response.get("Items", [])]

    def get_task(self, user_id: str, task_id: str) -> Task | None:
        item = self._table.get_item(Key=self._key(user_id, task_id)).get("Item")
        return self._to_task(item) if item else None

    def create_task(self, user_id: str, data: TaskCreate) -> Task:
        task_id = uuid.uuid4().hex
        now = _now()
        item: dict[str, Any] = {
            **self._key(user_id, task_id),
            "id": task_id,
            "title": data.title,
            "done": False,
            "created_at": now,
            "updated_at": now,
        }
        if data.description is not None:
            item["description"] = data.description
        self._table.put_item(Item=item, ConditionExpression="attribute_not_exists(pk)")
        return self._to_task(item)

    def update_task(self, user_id: str, task_id: str, data: TaskUpdate) -> Task | None:
        changes = data.model_dump(exclude_unset=True)
        names = {"#updated_at": "updated_at"}
        values: dict[str, Any] = {":updated_at": _now()}
        set_parts = ["#updated_at = :updated_at"]
        remove_parts: list[str] = []

        for field, value in changes.items():
            names[f"#{field}"] = field
            if value is None:  # only description may be null; the model rejects the rest
                remove_parts.append(f"#{field}")
            else:
                values[f":{field}"] = value
                set_parts.append(f"#{field} = :{field}")

        expression = "SET " + ", ".join(set_parts)
        if remove_parts:
            expression += " REMOVE " + ", ".join(remove_parts)

        try:
            response = self._table.update_item(
                Key=self._key(user_id, task_id),
                UpdateExpression=expression,
                ExpressionAttributeNames=names,
                ExpressionAttributeValues=values,
                ConditionExpression="attribute_exists(pk)",
                ReturnValues="ALL_NEW",
            )
        except ClientError as error:
            if _is_condition_failure(error):
                return None
            raise
        return self._to_task(response["Attributes"])

    def delete_task(self, user_id: str, task_id: str) -> bool:
        try:
            self._table.delete_item(
                Key=self._key(user_id, task_id),
                ConditionExpression="attribute_exists(pk)",
            )
        except ClientError as error:
            if _is_condition_failure(error):
                return False
            raise
        return True
