import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from agents.models import Intent, OrchestratorRequest  # noqa: E402


class FakeStore:
    def __init__(self):
        self.statuses: dict[str, str] = {}
        self.reports: dict[str, dict] = {}

    def begin(self, correlation_id):
        return self.statuses.setdefault(correlation_id, "received")

    def status(self, correlation_id):
        return self.statuses.get(correlation_id)

    def mark_queued(self, correlation_id):
        if self.statuses[correlation_id] == "received":
            self.statuses[correlation_id] = "queued"

    def set_status(self, correlation_id, status):
        self.statuses[correlation_id] = status

    def save_report(self, correlation_id, report):
        self.reports[correlation_id] = report


@pytest.fixture
def store():
    return FakeStore()


@pytest.fixture
def make_request():
    def build(**overrides):
        values = {
            "correlation_id": "18c2f0a1b2",
            "sender": "ann@example.com",
            "intent": Intent.CHECK_GROUP_MEMBERSHIP,
            "user_principal_name": "alice@contoso.com",
            "group": "SG-Finance",
        }
        return OrchestratorRequest(**(values | overrides))

    return build
