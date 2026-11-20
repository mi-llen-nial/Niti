"""External email adapter contracts; no real mailbox or provider is contacted."""

import json
from uuid import UUID

import httpx
import pytest

from app.core.config import settings
from app.integrations import email


@pytest.mark.parametrize("purpose", ["login", "delete_account", "change_password"])
@pytest.mark.parametrize("sender", ["Findudu <verified@example.com>", "Niti <verified@example.com>"])
def test_niti_message_keeps_verified_address_and_uses_new_brand(monkeypatch, purpose, sender):
    monkeypatch.setattr(settings, "email_from", sender)
    message = email.build_otp_message("recipient@example.com", "123456", purpose)
    assert message["from"] == "Niti <verified@example.com>"
    assert message["to"] == ["recipient@example.com"]
    assert "Niti" in message["subject"] and "findudu" not in message["subject"].lower()
    assert "123456" in message["text"]


def brevo_client(monkeypatch, handler):
    monkeypatch.setattr(settings, "email_provider", "brevo")
    monkeypatch.setattr(settings, "brevo_api_key", "provider-test-key")
    client_type = httpx.AsyncClient
    monkeypatch.setattr(
        email.httpx,
        "AsyncClient",
        lambda **kwargs: client_type(transport=httpx.MockTransport(handler), **kwargs),
    )


@pytest.mark.asyncio
async def test_brevo_retries_preserve_immutable_message_and_uuid(monkeypatch):
    requests = []

    def handler(request):
        assert str(request.url) == "https://api.brevo.com/v3/smtp/email"
        assert request.headers["api-key"] == "provider-test-key"
        requests.append(json.loads(request.content))
        if len(requests) == 1:
            return httpx.Response(201, json={"messageId": "accepted"})
        return httpx.Response(400, json={"code": "duplicate_parameter", "message": "Already sent"})

    brevo_client(monkeypatch, handler)
    # Messages persisted before the rename must retain the exact payload on retries.
    saved = {
        "from": "Findudu <verified@example.com>",
        "to": ["recipient@example.com"],
        "subject": "Saved subject",
        "text": "Saved OTP payload",
    }
    for _ in range(2):
        await email.send_otp("ignored@example.com", "different-code", "otp/job-uuid", message=saved)
    assert requests[0] == requests[1]
    assert requests[0]["sender"] == {"email": "verified@example.com", "name": "Findudu"}
    assert requests[0]["to"] == [{"email": "recipient@example.com", "removeTrackingPixel": True}]
    assert requests[0]["textContent"] == saved["text"]
    assert UUID(requests[0]["headers"]["idempotencyKey"]).version == 5


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "status,retryable",
    [(302, False), (400, False), (401, False), (403, False), (408, True), (429, True), (500, True)],
)
async def test_brevo_errors_are_redacted_and_classified(monkeypatch, status, retryable):
    brevo_client(
        monkeypatch,
        lambda request: httpx.Response(
            status,
            json={
                "code": "provider_error",
                "message": "Private recipient@example.com and code 123456",
            },
        ),
    )
    with pytest.raises(email.DeliveryError) as caught:
        await email.send_otp("recipient@example.com", "123456", "otp/job-uuid")
    assert caught.value.code == f"brevo_{status}"
    assert caught.value.retryable is retryable
    assert "123456" not in str(caught.value)
    assert "@" not in str(caught.value)


@pytest.mark.asyncio
async def test_brevo_non_json_error_is_not_mistaken_for_duplicate(monkeypatch):
    brevo_client(monkeypatch, lambda request: httpx.Response(400, text="Bad request"))
    with pytest.raises(email.DeliveryError, match="brevo_400"):
        await email.send_otp("recipient@example.com", "123456", "otp/job-uuid")
