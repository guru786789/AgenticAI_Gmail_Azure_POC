"""Settings from the environment variables that Terraform sets."""

import json
import os
from dataclasses import dataclass
from functools import lru_cache

from pydantic import Field

from agents.models import Intent, StrictModel


class Requester(StrictModel):
    allowed_groups: list[str]
    allowed_intents: list[Intent] = Field(
        default_factory=lambda: [Intent.CHECK_GROUP_MEMBERSHIP, Intent.CHECK_GROUP_EXISTS]
    )


@dataclass(frozen=True)
class Settings:
    openai_endpoint: str
    openai_deployment: str
    client_id: str | None
    storage_account_name: str
    orchestrator_queue: str
    workflow_table: str
    validation_table: str
    retention_days: int
    requesters: dict[str, Requester]


def parse_requesters(raw: str) -> dict[str, Requester]:
    """Addresses are compared in lower case. An empty map denies everyone."""
    return {
        address.strip().lower(): Requester.model_validate(entry)
        for address, entry in json.loads(raw or "{}").items()
    }


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    env = os.environ
    return Settings(
        openai_endpoint=env["AZURE_OPENAI_ENDPOINT"].rstrip("/"),
        openai_deployment=env["AZURE_OPENAI_DEPLOYMENT"],
        client_id=env.get("AZURE_CLIENT_ID") or None,
        storage_account_name=env["STORAGE_ACCOUNT_NAME"],
        orchestrator_queue=env["ORCHESTRATOR_QUEUE_NAME"],
        workflow_table=env["WORKFLOW_TABLE_NAME"],
        validation_table=env["VALIDATION_TABLE_NAME"],
        retention_days=int(env.get("RESULT_RETENTION_DAYS", "30")),
        requesters=parse_requesters(env.get("AUTHORIZED_REQUESTERS", "{}")),
    )
