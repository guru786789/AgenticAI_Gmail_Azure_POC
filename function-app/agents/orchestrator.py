"""Orchestrator Agent: authorization first, then validation, then the report."""

from agents.auth_agent import AuthorizationAgent
from agents.models import Intent, OrchestratorRequest, Outcome
from agents.report_generator import build_report
from agents.storage import TERMINAL_STATUSES, WorkflowStore
from agents.telemetry import log_event
from agents.validation_agent import ResourceValidationAgent


class Orchestrator:
    def __init__(self, store: WorkflowStore, authorizer: AuthorizationAgent, validator: ResourceValidationAgent):
        self._store = store
        self._authorizer = authorizer
        self._validator = validator

    def run(self, request: OrchestratorRequest) -> None:
        correlation_id = request.correlation_id
        if self._store.status(correlation_id) in TERMINAL_STATUSES:
            log_event("duplicate_skipped", correlation_id, agent="orchestrator")
            return

        decision = self._authorizer.decide(request)

        if decision.reason != "unknown_sender" and request.intent is Intent.UNSUPPORTED:
            outcome, status = Outcome.UNSUPPORTED, "unsupported"
            log_event("request_unsupported", correlation_id, agent="orchestrator")
        elif not decision.allowed:
            outcome, status = Outcome.DENIED, "denied"
            log_event("authorization_denied", correlation_id, agent="authorization", reason=decision.reason)
        else:
            log_event("authorization_granted", correlation_id, agent="authorization", intent=request.intent)
            # The only path to Microsoft Graph.
            outcome, status = self._validator.validate(request, decision), "completed"
            # The answer itself is confidential, so the log says only that there is one.
            log_event("validation_completed", correlation_id, agent="validation")

        # Report first, status second: a crash in between leads to a harmless repeat.
        self._store.save_report(correlation_id, build_report(correlation_id, outcome, request, decision))
        self._store.set_status(correlation_id, status)

    def fail(self, request: OrchestratorRequest) -> None:
        """Called after the last retry, so that the requester hears about the failure."""
        decision = self._authorizer.decide(request)
        report = build_report(request.correlation_id, Outcome.FAILED, request, decision)
        self._store.save_report(request.correlation_id, report)
        self._store.set_status(request.correlation_id, "failed")
