"""Pair conversations across mutually agreed listing contacts. Legacy chat IDs are context handles."""

from datetime import datetime
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import func, or_, select, tuple_
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.errors import AppError
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from .chat_views import chat_summaries, message_content
from .dto import CasePreviewDTO, ChatDTO, DTO, MessageDTO, Page
from .listing_previews import listing_previews
from .models import Case, Chat, Claim, Message
from .schemas import Version
from .services import close_contact, context_key, cursor_decode, cursor_encode, envelope, get_chat, idem

router = APIRouter(prefix="/conversations", tags=["chats"])


class ConversationContext(DTO):
    id: UUID
    claim_id: UUID
    case_id: UUID
    case_number: int
    listing: CasePreviewDTO | None
    opened_at: datetime
    status: str
    last_read_seq: int
    counterparty_read_seq: int
    last_edit_seq: int


class ConversationDTO(ChatDTO):
    compose_chat_id: UUID | None
    contexts: list[ConversationContext] | None = None


def participant(user):
    return or_(Chat.owner_id == user.id, Chat.claimant_id == user.id)


async def summaries(db, keys, user, *, detail=False):
    if not keys:
        return []
    rows = (
        await db.scalars(
            select(Chat).where(Chat.pair_key.in_(keys), participant(user)).order_by(Chat.created_at, Chat.id)
        )
    ).all()
    parts = await chat_summaries(db, [row.id for row in rows], user)
    previews = await listing_previews(db, [r.case_id for r in rows], user) if detail else {}
    by_id = {row.id: row for row in rows}
    grouped = {}
    for part in parts:
        row = by_id[part["id"]]
        grouped.setdefault(row.pair_key, []).append((row, part))
    result = []
    for key in keys:
        entries = grouped.get(key)
        if not entries:
            continue
        first = entries[0][0]
        active = next((part for row, part in reversed(entries) if row.status == "open"), None)
        primary = active or entries[-1][1]
        latest = max(
            (part["last_message"] for row, part in entries if part["last_message"]),
            key=lambda msg: (msg["created_at"], msg["id"]),
            default=None,
        )
        item = {
            **primary,
            "id": first.id,
            "compose_chat_id": active["id"] if active else None,
            "last_message": latest,
            "unread_count": sum(part["unread_count"] for _, part in entries),
            "version": sum(row.version for row, _ in entries),
        }
        if detail:
            item["contexts"] = [
                {
                    **{
                        field: part[field]
                        for field in (
                            "id",
                            "case_id",
                            "case_number",
                            "status",
                            "last_read_seq",
                            "counterparty_read_seq",
                            "last_edit_seq",
                        )
                    },
                    "claim_id": row.claim_id,
                    "opened_at": row.created_at,
                    "listing": previews.get(row.case_id),
                }
                for row, part in entries
            ]
        result.append(item)
    return result


@router.get("", response_model=Page[ConversationDTO], response_model_exclude_unset=True)
async def conversations(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    context = context_key(["conversations", user.id])
    state = cursor_decode(cursor, context) if cursor else {"context": context, "as_of": utcnow().isoformat()}
    as_of = datetime.fromisoformat(state["as_of"])
    latest = (
        select(Message.created_at)
        .where(Message.chat_id == Chat.id, Message.created_at <= as_of)
        .order_by(Message.created_at.desc(), Message.id.desc())
        .limit(1)
        .correlate(Chat)
        .scalar_subquery()
    )
    groups = (
        select(Chat.pair_key, func.max(func.greatest(Chat.created_at, latest)).label("activity"))
        .where(participant(user), Chat.created_at <= as_of)
        .group_by(Chat.pair_key)
        .subquery()
    )
    query = select(groups.c.pair_key, groups.c.activity)
    if cursor:
        query = query.where(
            tuple_(groups.c.activity, groups.c.pair_key)
            < tuple_(datetime.fromisoformat(state["at"]), state["pair"])
        )
    rows = (
        await db.execute(query.order_by(groups.c.activity.desc(), groups.c.pair_key.desc()).limit(limit + 1))
    ).all()
    more = len(rows) > limit
    rows = rows[:limit]
    nxt = (
        cursor_encode({**state, "at": rows[-1].activity.isoformat(), "pair": rows[-1].pair_key})
        if more
        else None
    )
    return envelope(await summaries(db, [row.pair_key for row in rows], user), nxt, more)


@router.get("/{chat_id}", response_model=ConversationDTO)
async def conversation(
    chat_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    chat = await get_chat(db, chat_id, user)
    items = await summaries(db, [chat.pair_key], user, detail=True)
    if not items:
        raise AppError(404, "chat_not_found", "Чат недоступен.")
    return items[0]


@router.get("/{chat_id}/messages", response_model=Page[MessageDTO])
async def history(
    chat_id: UUID,
    before: UUID | None = None,
    after: UUID | None = None,
    around: UUID | None = None,
    limit: int = Query(50, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    chat = await get_chat(db, chat_id, user)
    if sum(x is not None for x in (before, after, around)) > 1:
        raise AppError(422, "invalid_cursor", "Укажите одно направление истории.")
    within = select(Chat.id).where(Chat.pair_key == chat.pair_key, participant(user))
    query = (
        select(Message, User.status)
        .outerjoin(User, User.id == Message.sender_id)
        .where(Message.chat_id.in_(within))
    )
    if around is not None:
        target = await db.scalar(select(Message).where(Message.id == around, Message.chat_id.in_(within)))
        if target is None:
            raise AppError(404, "message_unavailable", "Сообщение недоступно.")
        boundary = tuple_(target.created_at, target.id)
        location = tuple_(Message.created_at, Message.id)
        older_limit = limit // 2
        older = (await db.execute(query.where(location < boundary)
                                 .order_by(Message.created_at.desc(), Message.id.desc())
                                 .limit(older_limit + 1))).all()
        has_older = len(older) > older_limit
        older = list(reversed(older[:older_limit]))
        following = (await db.execute(query.where(location >= boundary)
                                     .order_by(Message.created_at, Message.id)
                                     .limit(limit - len(older)))).all()
        result = [message_content(msg, user.id, status) for msg, status in older + following]
        return envelope(result, str(result[0]["id"]) if has_older else None, has_older)
    if anchor := before or after:
        item = await db.scalar(select(Message).where(Message.id == anchor, Message.chat_id.in_(within)))
        if not item:
            raise AppError(422, "invalid_cursor", "Сообщение недоступно.")
        location = tuple_(Message.created_at, Message.id)
        boundary = tuple_(item.created_at, item.id)
        query = query.where(location > boundary if after else location < boundary)
    order = (Message.created_at, Message.id) if after else (Message.created_at.desc(), Message.id.desc())
    rows = (await db.execute(query.order_by(*order).limit(limit + 1))).all()
    more = len(rows) > limit
    result = [message_content(msg, user.id, status) for msg, status in rows[:limit]]
    nxt = str(result[-1]["id"]) if more else None
    if not after:
        result.reverse()
    return envelope(result, nxt, more)


@router.post("/{chat_id}/revoke-consent")
async def revoke_conversation(
    chat_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    chat = await get_chat(db, chat_id, user)
    if record.result_id:
        return {"ok": True}
    rows = (await db.scalars(select(Chat).where(Chat.pair_key == chat.pair_key, participant(user)))).all()
    if data.expected_version != sum(row.version for row in rows):
        raise AppError(409, "version_conflict", "Переписка изменилась. Откройте ее еще раз.")
    for row in rows:
        if row.status == "open":
            await close_contact(
                db, await db.get(Case, row.case_id), await db.get(Claim, row.claim_id), "revoked", user.id
            )
    record.result_id = chat.id
    record.result_type = "conversation_closed"
    return {"ok": True}
