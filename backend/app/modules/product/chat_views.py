"""Viewer-specific chat summaries and message presentation."""

from sqlalchemy import case, func, select

from app.core.errors import AppError
from app.core.security import decrypt
from app.modules.auth.models import User
from .models import Case, Chat, Message
from .services import user_briefs


def message_content(msg, viewer_id, sender_status):
    erased = sender_status in (None, "deleting", "deleted") or msg.deleted_at is not None
    return {
        **{
            k: getattr(msg, k)
            for k in ["id", "chat_id", "client_message_id", "seq", "created_at", "edit_seq"]
        },
        "sender_id": None if erased else msg.sender_id,
        "edited_at": None if erased else msg.edited_at,
        "body": decrypt(msg.body) if msg.body and not erased else "Сообщение удалено",
        "is_mine": not erased and msg.sender_id == viewer_id,
    }


async def message_dto(db, msg, user):
    sender = await db.get(User, msg.sender_id)
    return message_content(msg, user.id, sender.status if sender else None)


async def chat_summaries(db, ids, user):
    if not ids:
        return []
    # The unique (chat_id, seq) index supports both the newest-message lookup and
    # counting only the unread suffix, including conversations with a long history.
    latest = (
        select(Message.id)
        .where(Message.chat_id == Chat.id)
        .order_by(Message.seq.desc())
        .limit(1)
        .correlate(Chat)
        .scalar_subquery()
    )
    read_seq = case((Chat.owner_id == user.id, Chat.owner_read_seq), else_=Chat.claimant_read_seq)
    unread = (
        select(func.count())
        .select_from(Message)
        .where(
            Message.chat_id == Chat.id,
            Message.seq > read_seq,
            Message.sender_id != user.id,
            Message.deleted_at.is_(None),
        )
        .correlate(Chat)
        .scalar_subquery()
    )
    # Refresh chat cursors and their unread count from the same statement.
    rows = (
        await db.execute(
            select(Chat, Case.public_number, Message, User.status, unread)
            .select_from(Chat)
            .join(Case, Case.id == Chat.case_id)
            .outerjoin(Message, Message.id == latest)
            .outerjoin(User, User.id == Message.sender_id)
            .where(Chat.id.in_(ids), (Chat.owner_id == user.id) | (Chat.claimant_id == user.id))
            .execution_options(populate_existing=True)
        )
    ).all()
    others = await user_briefs(
        db, {chat.claimant_id if chat.owner_id == user.id else chat.owner_id for chat, _, _, _, _ in rows}
    )
    result = {}
    for chat, number, last, sender_status, count in rows:
        owner = chat.owner_id == user.id
        result[chat.id] = {
            "id": chat.id,
            "case_id": chat.case_id,
            "case_number": number,
            "title": f"Дело #{number}",
            "status": chat.status,
            "counterparty": others.get(chat.claimant_id if owner else chat.owner_id),
            "last_message": message_content(last, user.id, sender_status) if last else None,
            "unread_count": count,
            "last_read_seq": chat.owner_read_seq if owner else chat.claimant_read_seq,
            "last_edit_seq": chat.last_edit_seq,
            "counterparty_read_seq": chat.claimant_read_seq if owner else chat.owner_read_seq,
            "version": chat.version,
        }
    return [result[key] for key in ids if key in result]


async def chat_dto(db, chat_id, user):
    summaries = await chat_summaries(db, [chat_id], user)
    if not summaries:
        raise AppError(404, "chat_not_found", "Чат недоступен.")
    return summaries[0]
