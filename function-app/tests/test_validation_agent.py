import json

import httpx
import pytest

from agents.auth_agent import AuthorizationAgent
from agents.config import parse_requesters
from agents.models import Intent, Outcome
from agents.validation_agent import AuthorizationRequiredError, GraphError, ResourceValidationAgent

GROUP_ID = "11111111-1111-1111-1111-111111111111"
AUTHORIZER = AuthorizationAgent(parse_requesters('{"ann@example.com": {"allowed_groups": ["*"]}}'))


class FakeGraph:
    def __init__(self, groups=1, user=True, member=True, status=200):
        self.groups, self.user, self.member, self.status = groups, user, member, status
        self.seen: list[httpx.Request] = []

    def __call__(self, request):
        self.seen.append(request)
        path = request.url.path
        if self.status != 200:
            return httpx.Response(self.status, json={"error": "secret detail"})
        if path == "/v1.0/groups":
            return httpx.Response(200, json={"value": [{"id": GROUP_ID}] * self.groups})
        if path == f"/v1.0/groups/{GROUP_ID}":
            return httpx.Response(200, json={"id": GROUP_ID})
        if path.endswith("/checkMemberGroups"):
            assert json.loads(request.content) == {"groupIds": [GROUP_ID]}
            return httpx.Response(200, json={"value": [GROUP_ID] if self.member else []})
        return httpx.Response(200, json={"id": "user-1"}) if self.user else httpx.Response(404)


def validate(graph, request, decision=None):
    agent = ResourceValidationAgent(httpx.Client(transport=httpx.MockTransport(graph)), lambda: "token")
    return agent.validate(request, decision or AUTHORIZER.decide(request))


@pytest.mark.parametrize(
    ("graph", "outcome"),
    [
        (FakeGraph(), Outcome.MEMBER),
        (FakeGraph(member=False), Outcome.NOT_MEMBER),
        (FakeGraph(user=False), Outcome.USER_NOT_FOUND),
        (FakeGraph(groups=0), Outcome.GROUP_NOT_FOUND),
        (FakeGraph(groups=2), Outcome.GROUP_AMBIGUOUS),
    ],
)
def test_membership_outcomes(graph, outcome, make_request):
    assert validate(graph, make_request()) is outcome
    assert all(request.headers["Authorization"] == "Bearer token" for request in graph.seen)


def test_group_lookup_by_id(make_request):
    graph = FakeGraph()
    request = make_request(intent=Intent.CHECK_GROUP_EXISTS, group=GROUP_ID)
    assert validate(graph, request) is Outcome.GROUP_EXISTS
    assert graph.seen[0].url.path == f"/v1.0/groups/{GROUP_ID}"


def test_group_name_cannot_change_the_filter(make_request):
    graph = FakeGraph(groups=0)
    validate(graph, make_request(group="x' or displayName ne 'y&$top=999"))
    params = graph.seen[0].url.params
    assert params["$filter"] == "displayName eq 'x'' or displayName ne ''y&$top=999'"
    assert params["$top"] == "2"


def test_requires_a_matching_positive_decision(make_request):
    graph = FakeGraph()
    request = make_request()
    denied = AUTHORIZER.decide(make_request(sender="eve@example.com"))
    other_group = AUTHORIZER.decide(make_request(group="Other"))
    other_request = AUTHORIZER.decide(make_request(correlation_id="different"))
    for decision in (denied, other_group, other_request):
        with pytest.raises(AuthorizationRequiredError):
            validate(graph, request, decision)
    assert graph.seen == []


def test_graph_errors_are_raised_without_details(make_request):
    with pytest.raises(GraphError) as error:
        validate(FakeGraph(status=403), make_request())
    assert error.value.status_code == 403
    assert "secret" not in str(error.value)
