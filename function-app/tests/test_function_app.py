import json
import logging
from pathlib import Path

import azure.functions as func
import pytest

import function_app
from agents.auth_agent import AuthorizationAgent
from agents.config import parse_requesters
from agents.models import Outcome
from agents.orchestrator import Orchestrator
from agents.telemetry import log_event

# get_functions() may be called only once per app object.
FUNCTIONS = {f.get_function_name(): f.get_user_function() for f in function_app.app.get_functions()}

EMAIL = {
    "message_id": "18c2f0a1b2",
    "sender": "Ann <ann@example.com>",
    "subject": "ENTRA-VALIDATE",
    "body": "Is alice@contoso.com in SG-Finance?",
    "received_time": "2027-01-01T00:00:00Z",
}


class Message(func.QueueMessage):
    def __init__(self, body, dequeue_count=1):
        super().__init__(body=json.dumps(body).encode())
        self._count = dequeue_count

    @property
    def dequeue_count(self):
        return self._count


class FakeNlp:
    def __init__(self, result):
        self.result, self.calls = result, 0

    def process(self, email):
        self.calls += 1
        if isinstance(self.result, Exception):
            raise self.result
        return self.result


class FakeQueue:
    def __init__(self):
        self.sent = []

    def send(self, request):
        self.sent.append(request)


class FakeValidator:
    def validate(self, request, decision):
        return Outcome.MEMBER


@pytest.fixture
def wire(monkeypatch, store, make_request):
    def build(nlp_result=None):
        nlp, queue = FakeNlp(nlp_result or make_request()), FakeQueue()
        authorizer = AuthorizationAgent(parse_requesters('{"ann@example.com": {"allowed_groups": ["*"]}}'))
        orchestrator = Orchestrator(store, authorizer, FakeValidator())
        monkeypatch.setattr(function_app, "store", lambda: store)
        monkeypatch.setattr(function_app, "nlp", lambda: nlp)
        monkeypatch.setattr(function_app, "orchestrator_queue", lambda: queue)
        monkeypatch.setattr(function_app, "orchestrator", lambda: orchestrator)
        return nlp, queue

    return build


def call(name, message):
    return FUNCTIONS[name](message)


def test_registers_the_expected_functions():
    assert FUNCTIONS.keys() == {"nlp_agent", "orchestrator_agent", "purge_expired_data"}


def test_end_to_end_with_a_duplicate_delivery(wire, store):
    nlp, queue = wire()
    call("nlp_agent", Message(EMAIL))
    call("nlp_agent", Message(EMAIL))
    assert nlp.calls == 1
    assert len(queue.sent) == 1
    call("orchestrator_agent", Message(queue.sent[0].model_dump(mode="json")))
    assert store.reports["18c2f0a1b2"]["outcome"] == "member"
    assert store.statuses["18c2f0a1b2"] == "completed"


def test_errors_retry_and_the_last_attempt_reports_failure(wire, store, caplog):
    wire(nlp_result=ValueError("alice@contoso.com"))
    with pytest.raises(RuntimeError) as error:
        call("nlp_agent", Message(EMAIL, dequeue_count=1))
    assert "alice" not in str(error.value)
    assert store.reports == {}

    with pytest.raises(RuntimeError):
        call("nlp_agent", Message(EMAIL, dequeue_count=5))
    assert store.reports["18c2f0a1b2"]["outcome"] == "failed"
    assert store.reports["18c2f0a1b2"]["notify"] is True
    assert "workflow_failed" in caplog.text


def test_logs_hold_no_email_content_or_names(wire, caplog):
    caplog.set_level(logging.DEBUG)
    _, queue = wire()
    call("nlp_agent", Message(EMAIL))
    call("orchestrator_agent", Message(queue.sent[0].model_dump(mode="json")))
    assert "18c2f0a1b2" in caplog.text
    for private in ("alice", "ann@", "SG-Finance", "contoso", 'member"'):
        assert private not in caplog.text


def test_log_event_refuses_unknown_fields():
    with pytest.raises(ValueError, match="group"):
        log_event("x", "id", group="SG-Finance")


def test_retry_limit_matches_host_json():
    host = json.loads((Path(function_app.__file__).parent / "host.json").read_text())
    assert host["extensions"]["queues"]["maxDequeueCount"] == function_app.MAX_ATTEMPTS
    assert host["extensions"]["queues"]["messageEncoding"] == "base64"
