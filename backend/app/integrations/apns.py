"""Optional APNs transport. Domain notifications remain authoritative without push."""

import time
from pathlib import Path
from uuid import UUID, NAMESPACE_URL, uuid5
import httpx
import jwt
from sqlalchemy import select, update
from sqlalchemy.dialects.postgresql import insert
from app.core.config import settings
from app.core.security import decrypt_payload, encrypt_payload
from app.db.session import SessionLocal
from app.integrations.email import DeliveryError
from app.modules.auth.deps import valid_session
from app.modules.auth.models import AuthSession, DeviceToken, OutboxJob, User
from app.modules.product.notification_targets import route_payload

_provider_token: str | None = None
_provider_token_time = 0.0


def provider_token() -> str:
    global _provider_token, _provider_token_time
    now = time.time()
    if _provider_token is None or now - _provider_token_time > 3000:
        key = Path(settings.apns_private_key_path).read_text()
        _provider_token = jwt.encode(
            {"iss": settings.apns_team_id, "iat": int(now)},
            key,
            algorithm="ES256",
            headers={"kid": settings.apns_key_id},
        )
        _provider_token_time = now
    return _provider_token


PREFERENCE_PREFIXES = [
    ("hint", "hints"),
    ("comment", "comments"),
    ("claim", "claims"),
    ("chat", "chats"),
    ("message", "chats"),
    ("reward", "rewards"),
    ("points", "rewards"),
    ("rank", "rewards"),
    ("badge", "rewards"),
    ("moderation", "moderation"),
    ("thanks", "thanks"),
    ("district", "district_cases"),
    ("announcement", "announcements"),
]


def provider_available(environment: str) -> bool:
    if not settings.apns_enabled or environment not in settings.apns_environments:
        return False
    try:
        provider_token()
    except (OSError, ValueError, TypeError, jwt.PyJWTError):
        return False
    return True


def preference_key(kind: str) -> str:
    for prefix, category in PREFERENCE_PREFIXES:
        if kind.startswith(prefix):
            return category
    return "follows"


PREFERENCE_DEFAULTS = {"district_cases": False, "announcements": False}


def push_allowed(preferences: dict, kind: str) -> bool:
    key = preference_key(kind)
    return preferences.get(key, PREFERENCE_DEFAULTS.get(key, True))


def alert_text(kind: str, title: str) -> str:
    # Only the admin broadcast is expressly written for the lock screen.
    if kind == "announcement":
        return title
    return {
        "chat_message": "Новое сообщение",
        "comment": "Новый ответ в обсуждении",
        "claim": "Новый отклик на ваше объявление",
        "hint": "Новая подсказка по вашему объявлению",
    }.get(kind, "Новое уведомление")


async def queue_push(db, user_id: UUID, notification_id: UUID) -> None:
    if not settings.apns_enabled:
        return
    from app.modules.product.models import Notification

    user = await db.get(User, user_id)
    notification = await db.get(Notification, notification_id)
    if not user or user.status != "active" or not notification or notification.recipient_id != user_id:
        return
    if not push_allowed((user.settings or {}).get("notification_preferences", {}), notification.type):
        return
    devices = (
        await db.scalars(
            select(DeviceToken).where(
                DeviceToken.user_id == user_id,
                DeviceToken.enabled.is_(True),
                DeviceToken.topic == settings.apns_topic,
                DeviceToken.environment.in_(settings.apns_environments),
            )
        )
    ).all()
    for device in devices:
        stmt = insert(OutboxJob).values(
            kind="push",
            dedupe_key=f"push/{notification_id}/{device.id}",
            reference_id=notification_id,
            user_id=user_id,
            payload_cipher=encrypt_payload(
                {
                    "device_id": str(device.id),
                    "session_id": str(device.session_id),
                    "notification_id": str(notification_id),
                }
            ),
        )
        await db.execute(stmt.on_conflict_do_nothing(index_elements=["dedupe_key"]))


async def process_push(job) -> None:
    if not settings.apns_enabled or not job.payload_cipher:
        return
    from app.modules.product.models import Notification

    payload = decrypt_payload(job.payload_cipher)
    async with SessionLocal() as db:
        notification = await db.get(Notification, UUID(payload["notification_id"]))
        device = await db.get(DeviceToken, UUID(payload["device_id"]))
        if (
            not device
            or not device.enabled
            or device.user_id != job.user_id
            or str(device.session_id) != payload["session_id"]
            or not notification
            or notification.recipient_id != job.user_id
            or notification.read_at
        ):
            return
        session = await db.get(AuthSession, device.session_id)
        user = await db.get(User, device.user_id)
        if not valid_session(session, user) or user.status != "active":
            return
        from app.modules.product.activity import visible_notifications

        visible = (await visible_notifications(db, user)).where(Notification.id == notification.id)
        if await db.scalar(visible) is None:
            return
        if not push_allowed((user.settings or {}).get("notification_preferences", {}), notification.type):
            return
        if device.topic != settings.apns_topic or device.environment not in settings.apns_environments:
            return
        body = alert_text(notification.type, notification.title)
        token, device_id, environment, topic = device.token, device.id, device.environment, device.topic
    host = "https://api.sandbox.push.apple.com" if environment == "sandbox" else "https://api.push.apple.com"
    push_id = str(uuid5(NAMESPACE_URL, f"findudu:{job.reference_id}:{device_id}"))
    async with httpx.AsyncClient(http2=True, timeout=10) as client:
        response = await client.post(
            f"{host}/3/device/{token}",
            headers={
                "authorization": "bearer " + provider_token(),
                "apns-topic": topic,
                "apns-push-type": "alert",
                "apns-priority": "10",
                "apns-id": push_id,
                "apns-collapse-id": str(job.reference_id),
            },
            json={
                "aps": {"alert": {"title": "Niti", "body": body}, "sound": "default"},
                "event_id": str(job.reference_id),
                **route_payload(notification),
            },
        )
    if response.status_code == 200:
        return
    try:
        reason = response.json().get("reason", "unknown")
    except ValueError:
        reason = "invalid_response"
    if response.status_code == 410 or reason in {"BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered"}:
        async with SessionLocal() as db:
            await db.execute(
                update(DeviceToken)
                .where(
                    DeviceToken.id == device_id,
                    DeviceToken.token == token,
                    DeviceToken.environment == environment,
                    DeviceToken.topic == topic,
                )
                .values(enabled=False)
            )
            await db.commit()
        return
    if reason == "ExpiredProviderToken":
        global _provider_token
        _provider_token = None
    raise DeliveryError(
        f"apns_{response.status_code}",
        response.status_code in {429, 500, 503} or reason == "ExpiredProviderToken",
    )
