"""Report Generator: the record that the Logic App reads and emails."""

from html import escape
from typing import Any

from agents.models import AuthorizationDecision, OrchestratorRequest, Outcome

MESSAGES = {
    Outcome.MEMBER: "Yes. The user is a member of the group, directly or through a nested group.",
    Outcome.NOT_MEMBER: "No. The user is not a member of the group.",
    Outcome.GROUP_EXISTS: "Yes. The group exists.",
    Outcome.GROUP_NOT_FOUND: "No group with that name or ID was found.",
    Outcome.GROUP_AMBIGUOUS: "Several groups have that name. Ask again with the group's object ID.",
    Outcome.USER_NOT_FOUND: "No user with that user principal name was found.",
    Outcome.DENIED: "You are not authorized for this request. No directory data was read.",
    Outcome.UNSUPPORTED: (
        "The request was not understood or is not supported. Ask one question about one group, for example: "
        "Is alice@contoso.com a member of SG-Finance-Readers?"
    ),
    Outcome.FAILED: "The request could not be completed because of a technical error. Please try again later.",
}


def build_report(
    correlation_id: str,
    outcome: Outcome,
    request: OrchestratorRequest | None = None,
    decision: AuthorizationDecision | None = None,
) -> dict[str, Any]:
    """Build the table row. notify is true only for a requester on the allow-list."""
    recipient = decision.notify_address if decision else None

    rows = [("Result", MESSAGES[outcome])]
    if request and request.group:
        rows.append(("Group", request.group))
    if request and request.user_principal_name:
        rows.append(("User", request.user_principal_name))
    rows.append(("Reference", correlation_id))

    # Names came from an email, so every value is escaped.
    cells = "".join(f"<tr><th align='left'>{escape(k)}</th><td>{escape(v)}</td></tr>" for k, v in rows)
    return {
        "outcome": outcome.value,
        "reason": decision.reason if decision else "",
        "notify": recipient is not None,
        "recipient": recipient or "",
        "report_html": f"<h3>Entra ID validation report</h3><table cellpadding='6'>{cells}</table>",
    }
