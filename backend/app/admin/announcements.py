"""Operator-written public notices for accounts subscribed to Niti news."""

import hmac
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from sqlalchemy import String, cast, exists, func, literal, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from app.admin.models import AuditEntry
from app.admin.router import csrf_form, publisher_identity, render
from app.core.config import settings
from app.core.errors import AppError
from app.core.security import safe_request_hash
from app.db.session import get_db
from app.modules.auth.models import DeviceToken, OutboxJob, User
from app.modules.product.models import Notification

router = APIRouter(prefix="/admin/announcements", include_in_schema=False)


def subscribers():
    preference = User.settings["notification_preferences"]["announcements"].as_boolean()
    return select(User.id).where(User.status == "active", preference.is_(True))


def notice_text(form):
    text = " ".join(str(form.get("text", "")).split())
    if not 1 <= len(text) <= 200 or "\x00" in text:
        raise AppError(422, "invalid_announcement", "Введите текст длиной до 200 символов")
    return text


def signature(request, operation, text):
    return safe_request_hash(
        {
            "action": "send_announcement",
            "staff_session": str(request.state.staff_session.id),
            "operation": str(operation),
            "text": text,
        }
    )


@router.get("", response_class=HTMLResponse)
async def compose(
    request: Request,
    sent: UUID | None = None,
    staff: User = Depends(publisher_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    delivered = None
    if sent is not None:
        entry = await db.get(AuditEntry, sent)
        if entry and entry.action == "send_announcement":
            delivered = await db.scalar(
                select(func.count(Notification.id)).where(
                    Notification.type == "announcement", Notification.source_event == str(sent)
                )
            )
    return render(request, "announcements.html", delivered=delivered)


@router.post("/preview", response_class=HTMLResponse)
async def preview(
    request: Request,
    staff: User = Depends(publisher_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    text = notice_text(await csrf_form(request))
    operation = uuid4()
    count = await db.scalar(select(func.count()).select_from(subscribers().subquery()))
    return render(
        request,
        "announcements.html",
        text=text,
        count=count,
        operation_id=str(operation),
        preview_signature=signature(request, operation, text),
        delivered=None,
    )


@router.post("/send")
async def send(
    request: Request,
    staff: User = Depends(publisher_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    form = await csrf_form(request)
    text = notice_text(form)
    try:
        operation = UUID(str(form.get("operation_id", "")))
    except ValueError:
        raise AppError(422, "invalid_announcement", "Откройте предпросмотр рассылки")
    if not hmac.compare_digest(
        str(form.get("preview_signature", "")).encode(), signature(request, operation, text).encode()
    ):
        raise AppError(403, "invalid_announcement_preview", "Откройте предпросмотр этого текста")

    # Audit, inbox copies and delivery jobs commit together. The preview's server-issued ID
    # makes double clicks and retries hit the same unique row even across worker processes.
    created = await db.scalar(
        insert(AuditEntry)
        .values(
            id=operation,
            action="send_announcement",
            actor_id=staff.id,
            target_id=operation,
            target_type="announcement",
        )
        .on_conflict_do_nothing(index_elements=["id"])
        .returning(AuditEntry.id)
    )
    if created is not None:
        users = subscribers().subquery()
        notices = insert(Notification).from_select(
            ["id", "recipient_id", "type", "title", "source_event", "created_at"],
            select(
                func.gen_random_uuid(),
                users.c.id,
                literal("announcement"),
                literal(text),
                literal(str(operation)),
                func.now(),
            ),
            include_defaults=False,
        )
        if settings.apns_enabled:
            inserted = notices.returning(Notification.id, Notification.recipient_id).cte("inserted_notices")
            devices = exists().where(
                DeviceToken.user_id == inserted.c.recipient_id,
                DeviceToken.enabled.is_(True),
                DeviceToken.environment.in_(settings.apns_environments),
                DeviceToken.topic == settings.apns_topic,
            )
            await db.execute(
                insert(OutboxJob).from_select(
                    [
                        "id",
                        "kind",
                        "dedupe_key",
                        "reference_id",
                        "user_id",
                        "state",
                        "attempts",
                        "lease_version",
                        "created_at",
                        "next_attempt_at",
                    ],
                    select(
                        func.gen_random_uuid(),
                        literal("announcement_push"),
                        literal("announcement-push/") + cast(inserted.c.id, String),
                        inserted.c.id,
                        inserted.c.recipient_id,
                        literal("pending"),
                        literal(0),
                        literal(0),
                        func.now(),
                        func.now(),
                    ).where(devices),
                    include_defaults=False,
                )
            )
        else:
            await db.execute(notices)
    return RedirectResponse("/admin/announcements?sent=" + str(operation), status_code=303)
