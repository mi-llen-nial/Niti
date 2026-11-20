from email.message import EmailMessage
from email.utils import formataddr, parseaddr
from uuid import NAMESPACE_URL, uuid5
import aiosmtplib
import httpx
from app.core.config import settings


class DeliveryError(Exception):
    def __init__(self, code: str, retryable: bool = True):
        self.code = code
        self.retryable = retryable
        super().__init__(code)


def build_otp_message(email: str, code: str, purpose: str = "login") -> dict:
    deleting = purpose == "delete_account"
    subject = "Удаление аккаунта Niti" if deleting else "Код входа в Niti"
    action = "Код подтверждения удаления аккаунта" if deleting else "Код входа"
    if purpose == "change_password":
        subject = "Изменение пароля Niti"
        action = "Код подтверждения изменения пароля"
    body = f"{action}: {code}\n\nКод действует 10 минут. Если вы не запрашивали это действие, проигнорируйте письмо."
    name, address = parseaddr(settings.email_from)
    sender = formataddr(("Niti", address)) if name.casefold() in {"", "findudu", "niti"} else settings.email_from
    return {"from": sender, "to": [email], "subject": subject, "text": body}


async def send_otp(
    email: str, code: str, dedupe_key: str, purpose: str = "login", message: dict | None = None
) -> None:
    payload = message or build_otp_message(email, code, purpose)
    if settings.email_provider == "smtp":
        if settings.app_env not in {"development", "test"}:
            raise DeliveryError("smtp_not_allowed", retryable=False)
        mail = EmailMessage()
        mail["From"] = payload["from"]
        mail["To"] = ", ".join(payload["to"])
        mail["Subject"] = payload["subject"]
        mail["Message-ID"] = f"<{dedupe_key.replace('/', '.')}@findudu.local>"
        mail.set_content(payload["text"])
        await aiosmtplib.send(
            mail, hostname=settings.smtp_host, port=settings.smtp_port, start_tls=False, timeout=10
        )
        return
    if settings.email_provider == "brevo":
        name, address = parseaddr(payload["from"])
        # The key is stable across outbox retries; OTP expiry (10 min) is shorter
        # than Brevo's idempotency window. Do not rebuild the persisted message.
        request_body = {
            "sender": {"email": address, "name": name or "Niti"},
            "to": [{"email": recipient, "removeTrackingPixel": True} for recipient in payload["to"]],
            "subject": payload["subject"],
            "textContent": payload["text"],
            "headers": {"idempotencyKey": str(uuid5(NAMESPACE_URL, "findudu/email/" + dedupe_key))},
        }
        async with httpx.AsyncClient(timeout=10) as client:
            response = await client.post(
                "https://api.brevo.com/v3/smtp/email",
                headers={"api-key": settings.brevo_api_key, "accept": "application/json"},
                json=request_body,
            )
        if response.status_code == 400:
            try:
                duplicate = response.json().get("code") == "duplicate_parameter"
            except (ValueError, AttributeError):
                duplicate = False
            if duplicate:
                return  # The same immutable email was already accepted.
        if not 200 <= response.status_code < 300:
            raise DeliveryError(
                f"brevo_{response.status_code}",
                response.status_code in {408, 429} or response.status_code >= 500,
            )
        return
    async with httpx.AsyncClient(timeout=10) as client:
        response = await client.post(
            "https://api.resend.com/emails",
            headers={"Authorization": f"Bearer {settings.resend_api_key}", "Idempotency-Key": dedupe_key},
            json=payload,
        )
    if not 200 <= response.status_code < 300:
        raise DeliveryError(
            f"resend_{response.status_code}", response.status_code == 429 or response.status_code >= 500
        )
