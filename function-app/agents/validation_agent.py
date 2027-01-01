"""Resource Validation Agent: read-only questions to Microsoft Graph.

It makes three calls. Two are GET requests. The third, checkMemberGroups, is a POST
only because Graph takes its input in a body; it changes nothing. The application
permissions (User.Read.All, GroupMember.Read.All) do not allow writes either.
"""

import re
from collections.abc import Callable
from typing import Any
from urllib.parse import quote

import httpx

from agents.models import AuthorizationDecision, Intent, OrchestratorRequest, Outcome

GRAPH_URL = "https://graph.microsoft.com/v1.0"
GUID_PATTERN = re.compile(r"^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$")


class AuthorizationRequiredError(Exception):
    """The agent was called without a matching positive decision."""


class GraphError(Exception):
    """Graph answered with an unexpected status. Holds no response content."""

    def __init__(self, status_code: int):
        super().__init__(f"Microsoft Graph returned HTTP {status_code}")
        self.status_code = status_code


class ResourceValidationAgent:
    def __init__(self, http: httpx.Client, get_token: Callable[[], str]):
        self._http = http
        self._get_token = get_token

    def validate(self, request: OrchestratorRequest, decision: AuthorizationDecision) -> Outcome:
        # A second guard behind the orchestrator: the decision must be positive and
        # must belong to exactly this request.
        if not (
            decision.allowed
            and decision.correlation_id == request.correlation_id
            and decision.intent is request.intent
            and decision.group == request.group
        ):
            raise AuthorizationRequiredError("Validation needs a matching positive authorization decision")

        group_ids = self._find_groups(request.group or "")
        if not group_ids:
            return Outcome.GROUP_NOT_FOUND
        if len(group_ids) > 1:
            # Display names are not unique in Entra ID. Do not guess.
            return Outcome.GROUP_AMBIGUOUS
        if request.intent is Intent.CHECK_GROUP_EXISTS:
            return Outcome.GROUP_EXISTS

        user = self._call("GET", f"/users/{quote(request.user_principal_name or '', safe='@')}?$select=id")
        if user is None:
            return Outcome.USER_NOT_FOUND

        # Covers nested (transitive) membership.
        matches = self._call("POST", f"/users/{user['id']}/checkMemberGroups", json={"groupIds": group_ids})
        if matches is None:
            return Outcome.USER_NOT_FOUND
        return Outcome.MEMBER if group_ids[0] in matches["value"] else Outcome.NOT_MEMBER

    def _find_groups(self, group: str) -> list[str]:
        if GUID_PATTERN.fullmatch(group):
            found = self._call("GET", f"/groups/{group}?$select=id")
            return [found["id"]] if found else []
        # Doubling the quote is the OData escape, so a name cannot change the filter.
        name = quote(group.replace("'", "''"), safe="")
        found = self._call("GET", f"/groups?$filter=displayName eq '{name}'&$select=id&$top=2")
        return [item["id"] for item in found["value"]] if found else []

    def _call(self, method: str, path: str, **kwargs: Any) -> dict[str, Any] | None:
        """Return the JSON body, or None for 404. Other errors raise, and the queue retries."""
        response = self._http.request(
            method,
            f"{GRAPH_URL}{path}",
            headers={"Authorization": f"Bearer {self._get_token()}"},
            **kwargs,
        )
        if response.status_code == 404:
            return None
        if response.status_code != 200:
            raise GraphError(response.status_code)
        return response.json()
