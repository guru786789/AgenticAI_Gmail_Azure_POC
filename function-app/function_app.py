"""Azure Functions entry points (Python v2 programming model).

  gmail-nlp-requests    -> nlp_agent           -> orchestrator-requests
  orchestrator-requests -> orchestrator_agent  -> ValidationResults
  daily timer           -> purge_expired_data

Errors are raised again so that the Functions host retries the message. After
MAX_ATTEMPTS the host moves it to the matching "-poison" queue.
"""

import logging
import time
from collections.abc import Callable
from functools import lru_cache

import azure.functions as func
import httpx
from azure.identity import DefaultAzureCredential, ManagedIdentityCredential, get_bearer_token_provider
from openai import OpenAI

from agents.auth_agent import AuthorizationAgent
from agents.config import get_settings
from agents.models import EmailRequest, Intent, OrchestratorRequest
from agents.nlp_agent import NlpAgent, normalize_sender
from agents.orchestrator import Orchestrator
from agents.storage import OrchestratorQueue, WorkflowStore
from agents.telemetry import log_event
from agents.validation_agent import ResourceValidationAgent

MAX_ATTEMPTS = 5  # maxDequeueCount in host.json

app = func.FunctionApp()


@lru_cache(maxsize=1)
def credential() -> ManagedIdentityCredential | DefaultAzureCredential:
    client_id = get_settings().client_id
    # In Azure: exactly this managed identity. Locally: your `az login` session.
    return ManagedIdentityCredential(client_id=client_id) if client_id else DefaultAzureCredential()


@lru_cache(maxsize=1)
def store() -> WorkflowStore:
    return WorkflowStore.from_settings(get_settings(), credential())


@lru_cache(maxsize=1)
def orchestrator_queue() -> OrchestratorQueue:
    return OrchestratorQueue.from_settings(get_settings(), credential())


@lru_cache(maxsize=1)
def nlp() -> NlpAgent:
    settings = get_settings()
    client = OpenAI(
        base_url=f"{settings.openai_endpoint}/openai/v1/",
        # A function, not a key: it returns a fresh Entra ID token for each call.
        api_key=get_bearer_token_provider(credential(), "https://cognitiveservices.azure.com/.default"),
        timeout=60,
        max_retries=3,
    )
    return NlpAgent(client, settings.openai_deployment)


@lru_cache(maxsize=1)
def orchestrator() -> Orchestrator:
    validator = ResourceValidationAgent(
        httpx.Client(timeout=30),
        get_bearer_token_provider(credential(), "https://graph.microsoft.com/.default"),
    )
    return Orchestrator(store(), AuthorizationAgent(get_settings().requesters), validator)


def _run_agent(
    agent: str,
    correlation_id: str,
    attempt: int,
    work: Callable[[], None],
    on_final_failure: Callable[[], None],
) -> None:
    """Run one agent step with timing, safe error logs and a last-attempt handler."""
    started = time.monotonic()
    log_event("agent_started", correlation_id, agent=agent, attempt=attempt)
    try:
        work()
    except Exception as error:
        error_type = type(error).__name__
        log_event(
            "api_error",
            correlation_id,
            level=logging.ERROR,
            agent=agent,
            attempt=attempt,
            error_type=error_type,
            status_code=getattr(error, "status_code", None),
        )
        if attempt >= MAX_ATTEMPTS:
            log_event("workflow_failed", correlation_id, level=logging.ERROR, agent=agent, error_type=error_type)
            on_final_failure()
        # "from None" and no message: library errors can quote request content.
        raise RuntimeError(f"{agent} failed: {error_type} (correlation_id={correlation_id})") from None
    log_event(
        "agent_finished", correlation_id, agent=agent, duration_ms=round((time.monotonic() - started) * 1000)
    )


@app.function_name("nlp_agent")
@app.queue_trigger(arg_name="msg", queue_name="%GMAIL_QUEUE_NAME%", connection="AzureWebJobsStorage")
def nlp_agent(msg: func.QueueMessage) -> None:
    email = EmailRequest.model_validate_json(msg.get_body())
    correlation_id = email.message_id

    def work() -> None:
        # Dedupe: the same Gmail message can arrive twice (trigger or HTTP retries).
        if store().begin(correlation_id) != "received":
            log_event("duplicate_skipped", correlation_id, agent="nlp")
            return
        request = nlp().process(email)
        orchestrator_queue().send(request)
        # Only now. A crash before this line repeats the step, and the orchestrator
        # ignores the second copy.
        store().mark_queued(correlation_id)
        log_event("intent_extracted", correlation_id, agent="nlp", intent=request.intent)

    def on_final_failure() -> None:
        # Nothing was extracted. Look the sender up, so that a known requester is told.
        sender = normalize_sender(email.sender)
        orchestrator().fail(
            OrchestratorRequest(correlation_id=correlation_id, sender=sender, intent=Intent.UNSUPPORTED)
        )

    _run_agent("nlp", correlation_id, msg.dequeue_count or 1, work, on_final_failure)


@app.function_name("orchestrator_agent")
@app.queue_trigger(arg_name="msg", queue_name="%ORCHESTRATOR_QUEUE_NAME%", connection="AzureWebJobsStorage")
def orchestrator_agent(msg: func.QueueMessage) -> None:
    request = OrchestratorRequest.model_validate_json(msg.get_body())
    _run_agent(
        "orchestrator",
        request.correlation_id,
        msg.dequeue_count or 1,
        lambda: orchestrator().run(request),
        lambda: orchestrator().fail(request),
    )


@app.function_name("purge_expired_data")
@app.timer_trigger(arg_name="timer", schedule="0 0 3 * * *", run_on_startup=False)
def purge_expired_data(timer: func.TimerRequest) -> None:
    deleted = store().delete_older_than(get_settings().retention_days)
    log_event("expired_data_purged", "maintenance", agent="retention", count=deleted)
