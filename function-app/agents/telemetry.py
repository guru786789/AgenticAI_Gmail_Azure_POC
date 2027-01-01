"""Structured logging that cannot leak email content, tokens or directory data.

Each event is one JSON line with a correlation ID. Only the fields in
ALLOWED_FIELDS are accepted, so a new log call cannot add a subject, a body, an
address or a group name by accident.
"""

import json
import logging

logger = logging.getLogger("entra_agentic")

ALLOWED_FIELDS = frozenset(
    {"agent", "attempt", "count", "duration_ms", "error_type", "intent", "outcome", "reason", "status_code"}
)

# These libraries log request URLs at INFO level, and Graph URLs contain user names.
for _name in ("azure", "httpx", "httpcore", "openai"):
    logging.getLogger(_name).setLevel(logging.WARNING)


def log_event(event: str, correlation_id: str, *, level: int = logging.INFO, **fields: object) -> None:
    unexpected = fields.keys() - ALLOWED_FIELDS
    if unexpected:
        raise ValueError(f"Fields not allowed in telemetry: {sorted(unexpected)}")
    # "event" comes first: the alert queries in monitoring.tf match on it.
    logger.log(level, json.dumps({"event": event, "correlation_id": correlation_id, **fields}))
