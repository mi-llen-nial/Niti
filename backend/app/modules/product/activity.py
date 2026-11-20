from .dto import BlockDTO, ChatDTO, CountDTO, MessageDTO, NotificationDTO, OK, Page
from uuid import UUID
from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import select, func, or_, and_, update, union
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.errors import AppError
from app.core.security import encrypt, decrypt
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from .models import Block, Case, Chat, Claim, Comment, Hint, Message, Notification, Resolution, Thanks
from .schemas import MessageCreate, ReadCursor, Version
from .services import (
    blocked_ids,
    chat_dto,
    close_contact,
    context_key,
    envelope,
    get_case,
    get_chat,
    get_claim,
    idem,
    lock_domain,
    lock_users,
    message_dto,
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
    return envelope([await chat_dto(db, c, user) for c in rows], nxt, more)


@router.get("/chats/{chat_id}", response_model=ChatDTO)
async def chat_detail(
    chat_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    return await chat_dto(db, await get_chat(db, chat_id, user), user)


@router.get("/chats/{chat_id}/messages", response_model=Page[MessageDTO])
async def messages(
    chat_id: UUID,
    after_seq: int | None = Query(None, ge=0),
    before_seq: int | None = Query(None, ge=1),
    limit: int = Query(50, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await get_chat(db, chat_id, user)
    if after_seq is not None and before_seq is not None:
        raise AppError(422, "invalid_cursor", "Укажите одно направление истории.")
    stmt = select(Message).where(Message.chat_id == chat_id)
    if after_seq is not None:
        stmt = stmt.where(Message.seq > after_seq).order_by(Message.seq)
    else:
        if before_seq is not None:
            stmt = stmt.where(Message.seq < before_seq)
        stmt = stmt.order_by(Message.seq.desc())
    rows = list((await db.scalars(stmt.limit(limit + 1))).all())
    more = len(rows) > limit
    rows = rows[:limit]
    if after_seq is None:
        rows.reverse()
    return envelope(
        [await message_dto(db, m, user) for m in rows],
        str(rows[0].seq) if more and after_seq is None else str(rows[-1].seq) if more else None,
        more,
    )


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
        if existing.chat_id != chat.id or not existing.body or decrypt(existing.body) != data.body:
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
        return await chat_dto(db, chat, user)
    version(chat, data.expected_version)
    claim = await db.get(Claim, chat.claim_id)
    case = await db.get(Case, chat.case_id)
    await close_contact(db, case, claim, "revoked", user.id)
    return await chat_dto(db, chat, user)


async def visible_notifications(db, user):
    excluded = await blocked_ids(db, user.id)
    unavailable = select(User.id).where(or_(User.status != "active", User.id.in_(excluded)))
    unavailable_entities = union(
        select(Hint.id).where(Hint.helper_id.in_(unavailable)),
        select(Claim.id).where(Claim.claimant_id.in_(unavailable)),
        select(Comment.id).where(Comment.author_id.in_(unavailable)),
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
    return envelope(
        [
            {
                k: getattr(n, k)
                for k in ("id", "type", "title", "case_id", "entity_id", "created_at", "read_at")
            }
            for n in rows
        ],
        nxt,
        more,
    )


@router.get("/notifications/unread-count", response_model=CountDTO)
async def unread(db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)):
    stmt = (await visible_notifications(db, user)).where(Notification.read_at.is_(None)).subquery()
    return {"count": await db.scalar(select(func.count()).select_from(stmt)) or 0}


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
