from .listing_previews import listing_previews
from .chat_views import chat_summaries, chat_dto, message_dto, message_content
from .dto import BlockDTO, ChatDTO, CountDTO, MessageDTO, NotificationDTO, OK, Page
from uuid import UUID
from pydantic import AwareDatetime
from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import String, cast, select, func, or_, and_, update, union
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.errors import AppError
from app.core.security import encrypt, decrypt, safe_request_hash
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from .models import Block, Case, Chat, Claim, Comment, Hint, Message, Notification, Resolution, Thanks
from .schemas import MessageCreate, MessageEdit, ReadCursor, Version
from .services import (
    blocked_ids,
    close_contact,
    context_key,
    envelope,
    get_case,
    get_chat,
    get_claim,
    idem,
    lock_domain,
    lock_users,
    notify,
    page,
    private_policy,
    user_brief,
    version,
)

router = APIRouter(tags=["chats", "activity", "blocks"])


@router.get("/chats", response_model=Page[ChatDTO])
async def chats(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    rows, nxt, more = await page(
        db,
        Chat,
        select(Chat).where(or_(Chat.owner_id == user.id, Chat.claimant_id == user.id)),
        limit,
        cursor,
        context_key(["chats", user.id]),
    )
    return envelope(await chat_summaries(db, [chat.id for chat in rows], user), nxt, more)


@router.get("/chats/{chat_id}", response_model=ChatDTO)
async def chat_detail(
    chat_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    return await chat_dto(db, chat_id, user)


@router.get("/chats/{chat_id}/messages", response_model=Page[MessageDTO])
async def messages(
    chat_id: UUID,
    after_seq: int | None = Query(None, ge=0),
    before_seq: int | None = Query(None, ge=1),
    edits_after: int | None = Query(None, ge=0),
    limit: int = Query(50, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await get_chat(db, chat_id, user)
    if sum(value is not None for value in (after_seq, before_seq, edits_after)) > 1:
        raise AppError(422, "invalid_cursor", "Укажите одно направление истории.")
    stmt = (
        select(Message, User.status)
        .outerjoin(User, User.id == Message.sender_id)
        .where(Message.chat_id == chat_id)
    )
    if edits_after is not None:
        stmt = stmt.where(Message.edit_seq > edits_after).order_by(Message.edit_seq)
    elif after_seq is not None:
        stmt = stmt.where(Message.seq > after_seq).order_by(Message.seq)
    else:
        if before_seq is not None:
            stmt = stmt.where(Message.seq < before_seq)
        stmt = stmt.order_by(Message.seq.desc())
    rows = (await db.execute(stmt.limit(limit + 1))).all()
    more = len(rows) > limit
    items = [message_content(msg, user.id, status) for msg, status in rows[:limit]]
    if edits_after is not None:
        cursor = items[-1]["edit_seq"] if more else None
    elif after_seq is not None:
        cursor = items[-1]["seq"] if more else None
    else:
        items.reverse()
        cursor = items[0]["seq"] if more else None
    return envelope(items, str(cursor) if more else None, more)


@router.post("/chats/{chat_id}/messages", response_model=MessageDTO)
async def send(
    chat_id: UUID,
    data: MessageCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    chat = await get_chat(db, chat_id, user)
    existing = await db.scalar(
        select(Message).where(
            Message.sender_id == user.id, Message.client_message_id == data.client_message_id
        )
    )
    if existing:
        if existing.initial_body_hash:
            same_body = initial_message_hash(existing.id, data.body) == existing.initial_body_hash
        else:
            same_body = bool(existing.body) and decrypt(existing.body) == data.body
        if existing.chat_id != chat.id or not same_body:
            raise AppError(409, "message_id_conflict", "Идентификатор сообщения уже использован.")
        return await message_dto(db, existing, user)
    chat = await get_chat(db, chat_id, user, send=True)
    private_policy(data.body, data.own_contact_confirmed)
    chat.last_message_seq += 1
    row = Message(
        chat_id=chat.id,
        sender_id=user.id,
        client_message_id=data.client_message_id,
        seq=chat.last_message_seq,
        body=encrypt(data.body),
    )
    db.add(row)
    await db.flush()
    record.result_id = row.id
    record.result_type = "message"
    recipient_id = chat.claimant_id if chat.owner_id == user.id else chat.owner_id
    await notify(db, recipient_id, "chat_message", "Новое сообщение", row.id, chat.case_id, chat.id)
    return await message_dto(db, row, user)


def initial_message_hash(message_id, body):
    # Match retries of the original send after an edit without keeping the original text.
    return safe_request_hash({"message": message_id, "original": body})


@router.get("/chats/{chat_id}/messages/{message_id}", response_model=MessageDTO)
async def chat_message(
    chat_id: UUID,
    message_id: UUID,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await get_chat(db, chat_id, user)
    row = await db.get(Message, message_id)
    if row is None or row.chat_id != chat_id:
        raise AppError(404, "message_unavailable", "Сообщение недоступно.")
    return await message_dto(db, row, user)


@router.patch("/chats/{chat_id}/messages/{message_id}", response_model=MessageDTO)
async def edit_message(
    chat_id: UUID,
    message_id: UUID,
    data: MessageEdit,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    chat = await get_chat(db, chat_id, user, send=True)
    row = await db.get(Message, message_id)
    if row is None or row.chat_id != chat.id or row.sender_id != user.id or row.deleted_at or not row.body:
        raise AppError(404, "message_unavailable", "Сообщение недоступно.")
    if record.result_id == row.id:
        return await message_dto(db, row, user)
    if data.expected_edit_seq != row.edit_seq:
        raise AppError(409, "message_edit_conflict", "Сообщение уже изменено. Откройте последнюю версию.")
    private_policy(data.body, data.own_contact_confirmed)
    current_body = decrypt(row.body)
    if current_body != data.body:
        if not row.initial_body_hash:
            row.initial_body_hash = initial_message_hash(row.id, current_body)
        chat.last_edit_seq += 1
        row.edit_seq = chat.last_edit_seq
        row.edited_at = utcnow()
        row.body = encrypt(data.body)
    record.result_id = row.id
    record.result_type = "message_edit"
    return await message_dto(db, row, user)


@router.put("/chats/{chat_id}/read", response_model=OK)
async def read_chat(
    chat_id: UUID,
    data: ReadCursor,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    chat = await get_chat(db, chat_id, user)
    seq = min(chat.last_message_seq, data.last_read_seq)
    if user.id == chat.owner_id:
        chat.owner_read_seq = max(chat.owner_read_seq, seq)
    else:
        chat.claimant_read_seq = max(chat.claimant_read_seq, seq)
    await db.execute(
        update(Notification)
        .where(
            Notification.recipient_id == user.id,
            Notification.entity_id == chat.id,
            Notification.type == "chat_message",
            Notification.read_at.is_(None),
            Notification.source_event.in_(
                select(cast(Message.id, String)).where(Message.chat_id == chat.id, Message.seq <= seq)
            ),
        )
        .values(read_at=utcnow())
    )
    return {"ok": True}


@router.post("/chats/{chat_id}/revoke-consent", response_model=ChatDTO)
async def revoke(
    chat_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    chat = await get_chat(db, chat_id, user)
    if chat.status == "closed":
        return await chat_dto(db, chat.id, user)
    version(chat, data.expected_version)
    claim = await db.get(Claim, chat.claim_id)
    case = await db.get(Case, chat.case_id)
    await close_contact(db, case, claim, "revoked", user.id)
    await db.flush()
    return await chat_dto(db, chat.id, user)


async def visible_notifications(db, user):
    excluded = await blocked_ids(db, user.id)
    unavailable = select(User.id).where(or_(User.status != "active", User.id.in_(excluded)))
    unavailable_entities = union(
        select(Hint.id).where(Hint.helper_id.in_(unavailable)),
        select(Claim.id).where(Claim.claimant_id.in_(unavailable)),
        select(Comment.id).where(or_(Comment.author_id.in_(unavailable), Comment.deleted_at.is_not(None),
                                     Comment.moderation_status != "published")),
        select(Chat.id).where(or_(Chat.owner_id.in_(unavailable), Chat.claimant_id.in_(unavailable))),
        select(Thanks.id).where(
            or_(Thanks.from_user_id.in_(unavailable), Thanks.to_user_id.in_(unavailable))
        ),
    )
    # Notifications never contain actors or private payload. Hidden case events disappear.
    return (
        select(Notification)
        .outerjoin(Case, Case.id == Notification.case_id)
        .outerjoin(User, User.id == Case.owner_user_id)
        .where(
            Notification.recipient_id == user.id,
            or_(Notification.entity_id.is_(None), ~Notification.entity_id.in_(unavailable_entities)),
            or_(
                Notification.case_id.is_(None),
                and_(
                    User.status == "active",
                    ~Case.owner_user_id.in_(excluded),
                    or_(Case.owner_user_id == user.id, Case.moderation_status == "published"),
                ),
            ),
        )
    )


@router.get("/notifications", response_model=Page[NotificationDTO])
async def notifications(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    rows, nxt, more = await page(
        db,
        Notification,
        await visible_notifications(db, user),
        limit,
        cursor,
        context_key(["notifications", user.id]),
    )
    items = await inbox_notifications(db, rows, user)
    return envelope(items, nxt, more)


def notification_dto(row):
    from .notification_targets import message_id

    return {"message_id": message_id(row), **{key: getattr(row, key) for key in
            ("id", "type", "title", "case_id", "entity_id", "created_at", "read_at")}}


async def inbox_notifications(db, rows, user):
    context_types = {"hint", "new_hint", "hint_received", "hint_reviewed", "claim", "new_claim",
                     "claim_received", "claim_accepted", "claim_invalidated", "claim_changed", "claim_expired"}
    previews = await listing_previews(db, (n.case_id for n in rows if n.type in context_types), user)
    return [
        {**notification_dto(n), "listing": previews.get(n.case_id) if n.type in context_types else None}
        for n in rows
    ]


@router.get("/notifications/unread-count", response_model=CountDTO, response_model_exclude_none=True)
async def unread(
    preview: bool = False,
    since: AwareDatetime | None = None,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    snapshot = utcnow()
    unread_items = (await visible_notifications(db, user)).where(Notification.read_at.is_(None))
    count = await db.scalar(select(func.count()).select_from(unread_items.subquery())) or 0
    if not preview:
        return {"count": count}
    result = {"count": count, "snapshot_at": snapshot}
    if since is not None and count:
        from sqlalchemy import case as sql_case
        from app.integrations.apns import PREFERENCE_DEFAULTS, PREFERENCE_PREFIXES

        preferences = {**PREFERENCE_DEFAULTS, **(user.settings or {}).get("notification_preferences", {})}
        disabled = [key for key, enabled in preferences.items() if not enabled]
        candidates = unread_items.where(Notification.created_at > since)
        if disabled:
            category = sql_case(
                *((Notification.type.startswith(prefix), key) for prefix, key in PREFERENCE_PREFIXES),
                else_="follows",
            )
            candidates = candidates.where(category.not_in(disabled))
        latest = await db.scalar(
            candidates.order_by(Notification.created_at.desc(), Notification.id.desc()).limit(1)
        )
        if latest:
            (item,) = await inbox_notifications(db, [latest], user)
            result["latest"] = item
    return result


@router.get("/notifications/{notification_id}", response_model=NotificationDTO)
async def notification_detail(
    notification_id: UUID,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    stmt = (await visible_notifications(db, user)).where(Notification.id == notification_id)
    row = await db.scalar(stmt)
    if not row:
        raise AppError(404, "notification_not_found", "Уведомление недоступно.")
    (item,) = await inbox_notifications(db, [row], user)
    return item


@router.put("/notifications/read-all", response_model=OK)
async def read_all(db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)):
    await db.execute(
        update(Notification)
        .where(Notification.recipient_id == user.id, Notification.read_at.is_(None))
        .values(read_at=utcnow())
    )
    return {"ok": True}


@router.put("/notifications/{notification_id}/read", response_model=OK)
async def read_notification(
    notification_id: UUID,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    row = await db.get(Notification, notification_id)
    if not row or row.recipient_id != user.id:
        raise AppError(404, "notification_not_found", "Уведомление недоступно.")
    row.read_at = row.read_at or utcnow()
    return {"ok": True}


async def block_user(db, user, other_id, label, hide_identity=False):
    await lock_users(db, user.id, other_id)
    if user.id == other_id:
        raise AppError(422, "self_block", "Нельзя заблокировать себя.")
    other = await db.get(User, other_id)
    if not other or other.status in ("deleting", "deleted"):
        raise AppError(404, "user_not_found", "Пользователь недоступен.")
    row = await db.scalar(select(Block).where(Block.blocker_id == user.id, Block.blocked_id == other_id))
    if not row:
        row = Block(blocker_id=user.id, blocked_id=other_id, context_label=label, hide_identity=hide_identity)
        db.add(row)
    claims = (
        await db.execute(
            select(Claim, Case)
            .join(Case, Case.id == Claim.case_id)
            .where(
                or_(
                    and_(Case.owner_user_id == user.id, Claim.claimant_id == other_id),
                    and_(Case.owner_user_id == other_id, Claim.claimant_id == user.id),
                )
            )
        )
    ).all()
    for claim, case in claims:
        if claim.status == "pending":
            claim.status = "invalidated"
            claim.invalidation_reason = "blocked"
            claim.version += 1
        await close_contact(db, case, claim, "blocked", user.id)
    resolutions = (
        await db.execute(
            select(Resolution, Case)
            .join(Case, Case.id == Resolution.case_id)
            .where(
                Resolution.status == "pending_confirmation",
                or_(
                    and_(Case.owner_user_id == user.id, Resolution.helper_id == other_id),
                    and_(Case.owner_user_id == other_id, Resolution.helper_id == user.id),
                ),
            )
        )
    ).all()
    for r, _ in resolutions:
        r.status = "cancelled"
        r.version += 1
    await db.flush()
    return {
        "id": row.id,
        "label": row.context_label,
        "user": None if row.hide_identity else await user_brief(db, row.blocked_id),
    }


@router.put("/blocks/{user_id}", response_model=BlockDTO)
async def block(
    user_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    other = await user_brief(db, user_id)
    return await block_user(db, user, user_id, (other or {}).get("username", "Участник"))


@router.post("/cases/{case_id}/block-author", response_model=BlockDTO)
async def block_author(
    case_id: UUID,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, {})
    if record.result_id:
        return await saved_block(db, record.result_id, user)
    c = await get_case(db, case_id, user, write=True)
    result = await block_user(db, user, c.owner_user_id, f"Автор дела #{c.public_number}", c.is_anonymous)
    record.result_id = result["id"]
    return result


@router.post("/claims/{claim_id}/block-counterparty", response_model=BlockDTO)
async def block_claim(
    claim_id: UUID,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, {})
    if record.result_id:
        return await saved_block(db, record.result_id, user)
    claim, c = await get_claim(db, claim_id, user)
    other = claim.claimant_id if user.id == c.owner_user_id else c.owner_user_id
    chat = await db.scalar(select(Chat).where(Chat.claim_id == claim.id))
    result = await block_user(db, user, other, f"Участник дела #{c.public_number}", not bool(chat))
    record.result_id = result["id"]
    return result


async def saved_block(db, block_id, user):
    row = await db.get(Block, block_id)
    if not row or row.blocker_id != user.id:
        raise AppError(409, "block_changed", "Блокировка уже отменена.")
    return {
        "id": row.id,
        "label": row.context_label,
        "user": None if row.hide_identity else await user_brief(db, row.blocked_id),
    }


@router.get("/me/blocks", response_model=Page[BlockDTO])
async def blocks(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    rows, nxt, more = await page(
        db,
        Block,
        select(Block).where(Block.blocker_id == user.id),
        limit,
        cursor,
        context_key([user.id, "blocks"]),
    )
    return envelope(
        [
            {
                "id": row.id,
                "label": row.context_label,
                "user": None if row.hide_identity else await user_brief(db, row.blocked_id),
            }
            for row in rows
        ],
        nxt,
        more,
    )


@router.delete("/me/blocks/{block_id}", response_model=OK)
async def unblock(
    block_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    await lock_domain(db)
    row = await db.get(Block, block_id)
    if not row or row.blocker_id != user.id:
        raise AppError(404, "block_not_found", "Блокировка недоступна.")
    await db.delete(row)
    return {"ok": True}
