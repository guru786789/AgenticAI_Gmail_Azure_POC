import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest
from openai import OpenAI
from pydantic import ValidationError

from agents.models import EmailRequest, Intent
from agents.nlp_agent import NlpAgent, html_to_text, normalize_sender


@pytest.fixture
def openai_server():
    """A local stand-in for the Azure OpenAI v1 endpoint. It tests the real client and wire format."""

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            self.server.path_seen = self.path
            self.server.auth_seen = self.headers["Authorization"]
            self.server.body_seen = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            message = {"role": "assistant", "content": self.server.answer, "refusal": None}
            payload = json.dumps(
                {
                    "id": "1",
                    "object": "chat.completion",
                    "created": 1,
                    "model": "m",
                    "choices": [{"index": 0, "message": message, "finish_reason": self.server.finish}],
                }
            ).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, *args):
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)
    server.finish = "stop"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    yield server
    server.shutdown()
    server.server_close()


def run(server, body, answer, subject="ENTRA-VALIDATE"):
    server.answer = json.dumps(answer) if isinstance(answer, dict) else answer
    client = OpenAI(
        base_url=f"http://127.0.0.1:{server.server_port}/openai/v1/",
        api_key=lambda: "entra-token",
        max_retries=0,
    )
    email = EmailRequest(
        message_id="abc123", sender="Ann <Ann@Example.com>", subject=subject, body=body, received_time="now"
    )
    return NlpAgent(client, "nlp-intent").process(email)


def test_extracts_membership_question(openai_server):
    result = run(
        openai_server,
        "<p>Is <b>Alice@contoso.com</b> in SG-Finance?</p>",
        {
            "intent": "check_group_membership",
            "user_principal_name": "Alice@contoso.com",
            "group": "SG-Finance",
        },
    )
    assert result.intent is Intent.CHECK_GROUP_MEMBERSHIP
    assert (result.user_principal_name, result.group) == ("Alice@contoso.com", "SG-Finance")
    assert (result.sender, result.correlation_id) == ("ann@example.com", "abc123")
    assert openai_server.path_seen == "/openai/v1/chat/completions"
    assert openai_server.auth_seen == "Bearer entra-token"
    assert openai_server.body_seen["model"] == "nlp-intent"
    assert openai_server.body_seen["response_format"]["json_schema"]["strict"] is True


@pytest.mark.parametrize(
    "answer",
    [
        {"intent": "check_group_exists", "user_principal_name": None, "group": "Global-Admins"},
        {"intent": "check_group_membership", "user_principal_name": "eve@contoso.com", "group": "SG-Finance"},
        {"intent": "check_group_membership", "user_principal_name": None, "group": "SG-Finance"},
        {"intent": "check_group_exists", "user_principal_name": None, "group": None},
        {"intent": "unsupported", "user_principal_name": None, "group": None},
        "",
    ],
)
def test_rejects_values_that_are_missing_or_not_in_the_email(openai_server, answer):
    assert run(openai_server, "Is alice@contoso.com in SG-Finance?", answer).intent is Intent.UNSUPPORTED


def test_truncated_answer_is_retried(openai_server):
    openai_server.finish = "length"
    with pytest.raises(RuntimeError):
        run(openai_server, "x", '{"intent": "che')


def test_helpers():
    assert normalize_sender('"Ann, B" <Ann@Example.com>') == "ann@example.com"
    assert normalize_sender("not an address") == ""
    assert html_to_text("<style>x{}</style><p>A&amp;B</p>\n ok") == "A&B ok"
    assert html_to_text("Is Alice <alice@contoso.com> in it?") == "Is Alice <alice@contoso.com> in it?"


def test_validation_errors_do_not_quote_the_email():
    with pytest.raises(ValidationError) as error:
        EmailRequest.model_validate_json('{"message_id": "a b", "sender": "secret@example.com"}')
    assert "secret@example.com" not in str(error.value)
