import pytest

from agents.auth_agent import AuthorizationAgent
from agents.config import parse_requesters
from agents.models import Intent, Outcome
from agents.orchestrator import Orchestrator

REQUESTERS = parse_requesters(
    '{"Ann@Example.com": {"allowed_groups": ["sg-finance"]},'
    ' "root@example.com": {"allowed_groups": ["*"], "allowed_intents": ["check_group_exists"]}}'
)


class SpyValidator:
    def __init__(self):
        self.calls = 0

    def validate(self, request, decision):
        self.calls += 1
        return Outcome.MEMBER


@pytest.fixture
def validator():
    return SpyValidator()


@pytest.fixture
def orchestrator(store, validator):
    return Orchestrator(store, AuthorizationAgent(REQUESTERS), validator)


@pytest.mark.parametrize(
    ("overrides", "reason"),
    [
        ({}, "allowed"),
        ({"sender": "eve@example.com"}, "unknown_sender"),
        ({"sender": ""}, "unknown_sender"),
        ({"group": "SG-HR"}, "group_not_allowed"),
        ({"group": None}, "group_not_allowed"),
        ({"intent": Intent.UNSUPPORTED}, "intent_not_allowed"),
        ({"sender": "root@example.com"}, "intent_not_allowed"),
        ({"sender": "root@example.com", "intent": Intent.CHECK_GROUP_EXISTS, "group": "Any"}, "allowed"),
    ],
)
def test_decisions(make_request, overrides, reason):
    decision = AuthorizationAgent(REQUESTERS).decide(make_request(**overrides))
    assert decision.reason == reason
    assert decision.allowed is (reason == "allowed")


def test_empty_allow_list_denies_everyone(make_request):
    assert not AuthorizationAgent(parse_requesters("")).decide(make_request()).allowed


def test_allowed_request_is_validated_and_reported(orchestrator, validator, store, make_request):
    orchestrator.run(make_request())
    report = store.reports["18c2f0a1b2"]
    assert validator.calls == 1
    assert store.statuses["18c2f0a1b2"] == "completed"
    assert report["notify"] is True
    assert report["recipient"] == "ann@example.com"


@pytest.mark.parametrize(
    ("overrides", "status", "notify"),
    [
        ({"sender": "eve@example.com"}, "denied", False),
        ({"sender": "eve@example.com", "intent": Intent.UNSUPPORTED}, "denied", False),
        ({"group": "SG-HR"}, "denied", True),
        ({"intent": Intent.UNSUPPORTED, "group": None}, "unsupported", True),
    ],
)
def test_refused_requests_never_reach_the_validator(
    orchestrator, validator, store, make_request, overrides, status, notify
):
    orchestrator.run(make_request(**overrides))
    assert validator.calls == 0
    assert store.statuses["18c2f0a1b2"] == status
    assert store.reports["18c2f0a1b2"]["notify"] is notify


def test_finished_request_is_not_processed_again(orchestrator, validator, make_request):
    orchestrator.run(make_request())
    orchestrator.run(make_request())
    assert validator.calls == 1


def test_report_escapes_html(orchestrator, store, make_request):
    orchestrator.run(make_request(group="<img src=x>"))
    assert "<img" not in store.reports["18c2f0a1b2"]["report_html"]
