"""Messages and results that the agents pass to each other."""

from enum import StrEnum
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, StringConstraints

# The Gmail message ID doubles as the correlation ID and as a table key, so it is
# limited to characters that are safe in both.
MessageId = Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9_-]{1,128}$")]


class StrictModel(BaseModel):
    # hide_input_in_errors keeps email content out of exception messages.
    model_config = ConfigDict(extra="forbid", frozen=True, hide_input_in_errors=True)


class EmailRequest(StrictModel):
    """The JSON that the Logic App puts on gmail-nlp-requests."""

    message_id: MessageId
    sender: str
    subject: str
    body: str
    received_time: str


class Intent(StrEnum):
    CHECK_GROUP_MEMBERSHIP = "check_group_membership"
    CHECK_GROUP_EXISTS = "check_group_exists"
    UNSUPPORTED = "unsupported"


class ExtractedIntent(StrictModel):
    """What the model returns. It is untrusted until nlp_agent has checked it."""

    intent: Intent
    user_principal_name: str | None
    group: str | None


class OrchestratorRequest(StrictModel):
    """The JSON on orchestrator-requests. It carries no subject or body."""

    correlation_id: MessageId
    sender: str
    intent: Intent
    user_principal_name: str | None = None
    group: str | None = None


class AuthorizationDecision(StrictModel):
    correlation_id: MessageId
    allowed: bool
    reason: Literal["allowed", "unknown_sender", "intent_not_allowed", "group_not_allowed"]
    intent: Intent
    group: str | None
    # Set only for a known requester. It comes from the allow-list, never from the email.
    notify_address: str | None = None


class Outcome(StrEnum):
    MEMBER = "member"
    NOT_MEMBER = "not_member"
    GROUP_EXISTS = "group_exists"
    GROUP_NOT_FOUND = "group_not_found"
    GROUP_AMBIGUOUS = "group_ambiguous"
    USER_NOT_FOUND = "user_not_found"
    DENIED = "denied"
    UNSUPPORTED = "unsupported"
    FAILED = "failed"
