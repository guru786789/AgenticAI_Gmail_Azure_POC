"""Workflow state, validation reports and the orchestrator queue."""

from datetime import UTC, datetime, timedelta
from typing import Any

from azure.core import MatchConditions
from azure.core.exceptions import ResourceExistsError, ResourceModifiedError, ResourceNotFoundError
from azure.data.tables import TableClient, UpdateMode
from azure.storage.queue import QueueClient, TextBase64EncodePolicy

from agents.config import Settings
from agents.models import OrchestratorRequest

STATE_PARTITION = "workflow"
REPORT_PARTITION = "report"
TERMINAL_STATUSES = frozenset({"completed", "denied", "unsupported", "failed"})


class WorkflowStore:
    """Tracks each Gmail message once, so that repeated deliveries are harmless."""

    def __init__(self, state_table: TableClient, report_table: TableClient):
        self._state = state_table
        self._reports = report_table

    @classmethod
    def from_settings(cls, settings: Settings, credential: Any) -> "WorkflowStore":
        endpoint = f"https://{settings.storage_account_name}.table.core.windows.net"
        return cls(
            TableClient(endpoint, settings.workflow_table, credential=credential),
            TableClient(endpoint, settings.validation_table, credential=credential),
        )

    def begin(self, correlation_id: str) -> str:
        """Record a new request and return its status. An existing row is left as it is."""
        try:
            self._state.create_entity(
                {
                    "PartitionKey": STATE_PARTITION,
                    "RowKey": correlation_id,
                    "status": "received",
                    "created_at": datetime.now(UTC),
                }
            )
            return "received"
        except ResourceExistsError:
            return self.status(correlation_id) or "received"

    def status(self, correlation_id: str) -> str | None:
        try:
            return self._state.get_entity(STATE_PARTITION, correlation_id)["status"]
        except ResourceNotFoundError:
            return None

    def mark_queued(self, correlation_id: str) -> None:
        """Move received to queued, unless the orchestrator has already finished the request."""
        row = self._state.get_entity(STATE_PARTITION, correlation_id)
        if row["status"] != "received":
            return
        row["status"] = "queued"
        row["updated_at"] = datetime.now(UTC)
        try:
            self._state.update_entity(
                row,
                mode=UpdateMode.MERGE,
                etag=row.metadata["etag"],
                match_condition=MatchConditions.IfNotModified,
            )
        except ResourceModifiedError:
            return  # The orchestrator was faster, and its status is the newer one.

    def set_status(self, correlation_id: str, status: str) -> None:
        self._state.upsert_entity(
            {
                "PartitionKey": STATE_PARTITION,
                "RowKey": correlation_id,
                "status": status,
                "updated_at": datetime.now(UTC),
            },
            mode=UpdateMode.MERGE,
        )

    def save_report(self, correlation_id: str, report: dict[str, Any]) -> None:
        self._reports.upsert_entity(
            {
                "PartitionKey": REPORT_PARTITION,
                "RowKey": correlation_id,
                "created_at": datetime.now(UTC),
                **report,
            },
            mode=UpdateMode.REPLACE,
        )

    def delete_older_than(self, days: int) -> int:
        cutoff = datetime.now(UTC) - timedelta(days=days)
        deleted = 0
        for table in (self._state, self._reports):
            old_rows = table.query_entities(
                "Timestamp lt @cutoff", parameters={"cutoff": cutoff}, select=["PartitionKey", "RowKey"]
            )
            for row in old_rows:
                table.delete_entity(row["PartitionKey"], row["RowKey"])
                deleted += 1
        return deleted


class OrchestratorQueue:
    def __init__(self, client: QueueClient):
        self._client = client

    @classmethod
    def from_settings(cls, settings: Settings, credential: Any) -> "OrchestratorQueue":
        return cls(
            QueueClient(
                f"https://{settings.storage_account_name}.queue.core.windows.net",
                settings.orchestrator_queue,
                credential=credential,
                # Matches messageEncoding in host.json.
                message_encode_policy=TextBase64EncodePolicy(),
            )
        )

    def send(self, request: OrchestratorRequest) -> None:
        self._client.send_message(request.model_dump_json(), time_to_live=86400)
