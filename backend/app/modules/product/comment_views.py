"""Public comment presentation, including viewer-specific reactions and bookmarks."""

from sqlalchemy import func, or_, select

from app.modules.auth.models import User
from .models import Case, Comment, CommentBookmark, CommentReaction
from .services import blocked_user_ids, user_briefs


def visible_authors(user):
    return User.status == "active", ~User.id.in_(blocked_user_ids(user.id))


def visible_comments(user):
    return (
        select(Comment)
        .join(User, User.id == Comment.author_id)
        .where(
            *visible_authors(user),
            or_(Comment.moderation_status == "published", Comment.author_id == user.id),
        )
    )


def published_comments(user):
    return visible_comments(user).where(
        Comment.moderation_status == "published", Comment.deleted_at.is_(None)
    )


async def reply_targets(db, ids, user):
    if not ids:
        return {}
    rows = await db.execute(published_comments(user).add_columns(User.username).where(Comment.id.in_(ids)))
    return {row.id: (row, name) for row, name in rows}


def supports_interactions(case):
    return (
        case.moderation_status == "published"
        and case.lifecycle in ("open", "solved")
        and not case.archived_at
    )


async def comment_dtos(db, rows, user, cases):
    if not rows:
        return []
    ids = {c.id for c in rows}
    parents = await reply_targets(db, {c.reply_to_id for c in rows if c.reply_to_id}, user)
    authors = await user_briefs(
        db,
        {
            c.author_id
            for c in rows
            if not (cases[c.case_id].is_anonymous and cases[c.case_id].owner_user_id == c.author_id)
        },
    )
    reactions = await db.execute(
        select(
            CommentReaction.comment_id,
            func.count(),
            func.max(CommentReaction.reaction).filter(CommentReaction.user_id == user.id),
        )
        .join(User, User.id == CommentReaction.user_id)
        .where(
            CommentReaction.comment_id.in_(ids),
            CommentReaction.reaction == "like",
            *visible_authors(user),
        )
        .group_by(CommentReaction.comment_id)
    )
    counts = {comment_id: (likes, own) for comment_id, likes, own in reactions}
    replies = dict(
        (
            await db.execute(
                visible_comments(user)
                .with_only_columns(Comment.reply_to_id, func.count())
                .where(Comment.reply_to_id.in_(ids), Comment.deleted_at.is_(None))
                .group_by(Comment.reply_to_id)
            )
        ).all()
    )
    saved = set(
        await db.scalars(
            select(CommentBookmark.comment_id).where(
                CommentBookmark.user_id == user.id, CommentBookmark.comment_id.in_(ids)
            )
        )
    )
    result = []
    for c in rows:
        case = cases[c.case_id]
        is_owner = case.owner_user_id == c.author_id
        anon = case.is_anonymous and is_owner
        author = None if anon else authors.get(c.author_id)
        quote = None
        if not c.deleted_at and c.reply_to_id in parents:
            parent, username = parents[c.reply_to_id]
            if parent.case_id == c.case_id:
                quote = {
                    "id": parent.id,
                    "body": parent.body[:160] or ("Фото" if parent.photo_count else ""),
                    "author_display_name": "Автор дела"
                    if case.is_anonymous and parent.author_id == case.owner_user_id
                    else username or "Участник",
                }
        published = c.deleted_at is None and c.moderation_status == "published"
        likes, own = counts.get(c.id, (0, None)) if published else (0, None)
        result.append(
            {
                "id": c.id,
                "case_id": c.case_id,
                "reply_to": quote,
                "is_reply": c.reply_to_id is not None and c.deleted_at is None,
                "can_reply": published
                and c.author_id != user.id
                and case.lifecycle == "open"
                and supports_interactions(case),
                "can_react": published and supports_interactions(case),
                "is_case_author": is_owner,
                "author": author,
                "author_display_name": "Автор дела"
                if anon
                else (author or {}).get("username", "Удаленный аккаунт"),
                "body": c.body if not c.deleted_at else "Комментарий удален",
                "photo_count": c.photo_count if not c.deleted_at and c.moderation_status != "removed" else 0,
                "created_at": c.created_at,
                "helpful": c.helpful_at is not None,
                "is_mine": c.author_id == user.id,
                "version": c.version,
                "moderation_status": c.moderation_status,
                "like_count": likes,
                "dislike_count": 0,  # Retained for clients released before dislikes were removed.
                "viewer_reaction": own,
                "viewer_saved": published and c.id in saved,
                "reply_count": replies.get(c.id, 0) if published else 0,
            }
        )
    return result


async def comment_dto(db, c, user, case=None):
    case = case or await db.get(Case, c.case_id)
    (dto,) = await comment_dtos(db, [c], user, {case.id: case})
    return dto
