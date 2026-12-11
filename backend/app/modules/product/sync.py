"""Authenticated invalidation stream. Entity data still uses normal permission-checked GETs."""

import asyncio
import json
import time
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request
from fastapi.responses import StreamingResponse
from sqlalchemy import select
from starlette.background import BackgroundTask

from app.core.config import settings
from app.core.errors import AppError
from app.core.realtime import Subscription, hub
from app.core.security import decode_access
from app.db.session import SessionLocal
from app.modules.auth.deps import current_user, valid_session
from app.modules.auth.models import AuthSession, User
from .activity import visible_notifications
from .comment_views import visible_comments
from .models import Chat, Comment, Notification
from .filters import identity_filter
from .services import get_case, get_chat

router = APIRouter(prefix="/sync", tags=["sync"])


def event(name, value):
    return f"event: {name}\ndata: {json.dumps(value, separators=(',', ':'))}\n\n"


async def authenticated(db, session_id, user_id):
    row = (await db.execute(select(AuthSession, User).join(User, User.id == AuthSession.user_id)
                           .where(AuthSession.id == session_id, User.id == user_id))).first()
    if not row or not valid_session(*row):
        return None, "session_expired"
    session, user = row
    if (session.scope != "product" or user.status != "active"
            or not user.onboarding_completed_at or not user.adult_confirmed_at):
        return None, "account_limited"
    if user.terms_version != settings.terms_version:
        return None, "terms_required"
    return user, None


async def visible_change(db, raw, sub, user):
    """No event includes an identity or message text; check current visibility, not trigger-time state."""
    table = raw.get("table")
    if raw.get("reset") or raw.get("visibility") or table == "blocks":
        return "reset", {"reason": raw.get("reset", "visibility")}
    if table == "auth_sessions":
        return None  # Authentication was just rechecked.
    if table == "users":
        return "change", {"kind": "profile", "id": str(user.id), "operation": "upsert"}
    identifier = raw.get("id")
    operation = raw.get("operation", "upsert")
    if table == "notifications":
        row = await db.scalar((await visible_notifications(db, user)).where(Notification.id == UUID(identifier)))
        if row:
            return "change", {"kind": "notification", "id": identifier, "operation": operation}
        return "change", {"kind": "notification", "operation": "remove"}
    if table in {"messages", "chats"}:
        try:
            chat = await get_chat(db, UUID(raw["chat_id"]), user)
        except AppError:
            return None
        canonical = await db.scalar(select(Chat.id).where(Chat.pair_key == chat.pair_key)
                                    .order_by(Chat.created_at, Chat.id).limit(1))
        result = {"kind": "message" if table == "messages" else "chat", "id": identifier,
                  "chat_id": str(chat.id), "conversation_id": str(canonical), "case_id": str(chat.case_id),
                  "operation": operation, "last_message_seq": chat.last_message_seq,
                  "owner_read_seq": chat.owner_read_seq, "claimant_read_seq": chat.claimant_read_seq}
        return "change", result
    case_id = raw.get("case_id")
    if not case_id:
        return None
    try:
        await get_case(db, UUID(case_id), user)
    except AppError:
        # An inaccessible ID must not be disclosed, even in a deletion notification.
        return "reset", {"reason": "visibility"}
    if table == "cases":
        return "change", {"kind": "case", "id": case_id, "case_id": case_id, "operation": operation}
    if table == "case_follows":
        return "change", {"kind": "bookmark", "id": case_id, "case_id": case_id, "operation": operation}
    if table in {"comments", "comment_reactions", "comment_bookmarks"}:
        visible = await db.scalar(visible_comments(user).with_only_columns(Comment.id)
                                  .where(Comment.id == UUID(identifier), Comment.deleted_at.is_(None)))
        if not visible:
            return "reset", {"reason": "visibility"}
        return "change", {"kind": "comment", "case_id": case_id, "operation": "upsert", "id": identifier}
    return None


async def stream(request, sub, session_id, expires, *, sessions=SessionLocal, broker=hub):
    try:
        # Subscribe before this reset: any change racing the initial snapshot is queued.
        yield event("reset", {"reason": "connected"})
        while not await request.is_disconnected():
            remaining = expires - time.time()
            if remaining <= 0:
                yield event("auth", {"code": "session_expired"})
                return
            try:
                raw = await asyncio.wait_for(sub.queue.get(), timeout=min(20, remaining))
            except TimeoutError:
                yield ": heartbeat\n\n"
                continue
            # Notifications from one commit arrive together. Coalesce repeated
            # invalidations without an artificial delay or repeated GET requests.
            changes = [raw]
            while not sub.queue.empty():
                changes.append(sub.queue.get_nowait())
            unique = {}
            for item in changes:
                family = "comments" if item.get("table") == "comment_reactions" else item.get("table")
                unique[(family, item.get("id"), item.get("reset"))] = item
            for item in unique.values():
                if time.time() >= expires:
                    yield event("auth", {"code": "session_expired"})
                    return
                # A slow consumer may take time between frames. Recheck before
                # each delivery so a queued event cannot bypass a new block/revoke.
                async with sessions() as db:
                    user, failure = await authenticated(db, session_id, sub.user_id)
                    change = await visible_change(db, item, sub, user) if not failure else None
                if failure:
                    yield event("auth", {"code": failure})
                    return
                if change:
                    yield event(*change)
    finally:
        await broker.unsubscribe(sub)


@router.get("/events", response_class=StreamingResponse)
async def changes(
    request: Request,
    city_id: UUID | None = None,
    city_ids: str | None = Query(default=None, max_length=185),
    case_ids: str | None = Query(default=None, max_length=740),
    chat_ids: str | None = Query(default=None, max_length=370),
    user: User = Depends(current_user),
):
    sub = Subscription(
        user.id, city_id,
        identity_filter(case_ids, 20) or frozenset(), identity_filter(chat_ids, 10) or frozenset(),
        city_ids=identity_filter(city_ids, 5) or frozenset(),
    )
    # current_user validated this bearer. Expiry is enforced for long-lived connections too.
    claims = decode_access(request.headers["Authorization"].split(" ", 1)[1])
    session = request.state.auth_session
    expires = min(float(claims["exp"]), session.expires_at.timestamp())
    try:
        await hub.subscribe(sub)
    except (TimeoutError, OSError, ConnectionError):
        raise AppError(503, "sync_unavailable", "Соединение восстанавливается.",
                       headers={"Retry-After": "5"}) from None
    return StreamingResponse(stream(request, sub, session.id, expires), media_type="text/event-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
                             background=BackgroundTask(hub.unsubscribe, sub))
