"""Authentication and Authorization Agent.

A Gmail sender is NOT an authenticated Microsoft Entra identity: a From address
can be forged. It is used only to look up an entry in the allow-list that
operators maintain. Two rules limit what a forged address can gain:
  - Everything is denied unless the allow-list permits it.
  - Reports go to the address in the allow-list, never to an address in the email,
    so a forger triggers a read but does not receive the answer.

This agent is plain code. No model takes part in the decision.
"""

from agents.config import Requester
from agents.models import AuthorizationDecision, Intent, OrchestratorRequest

ALL_GROUPS = "*"


class AuthorizationAgent:
    def __init__(self, requesters: dict[str, Requester]):
        self._requesters = requesters

    def decide(self, request: OrchestratorRequest) -> AuthorizationDecision:
        requester = self._requesters.get(request.sender) if request.sender else None

        if requester is None:
            reason = "unknown_sender"
        elif request.intent is Intent.UNSUPPORTED or request.intent not in requester.allowed_intents:
            reason = "intent_not_allowed"
        elif not self._group_allowed(requester, request.group):
            reason = "group_not_allowed"
        else:
            reason = "allowed"

        return AuthorizationDecision(
            correlation_id=request.correlation_id,
            allowed=reason == "allowed",
            reason=reason,
            intent=request.intent,
            group=request.group,
            notify_address=request.sender if requester else None,
        )

    @staticmethod
    def _group_allowed(requester: Requester, group: str | None) -> bool:
        if not group:
            return False
        allowed = {entry.strip().casefold() for entry in requester.allowed_groups}
        return ALL_GROUPS in allowed or group.casefold() in allowed
