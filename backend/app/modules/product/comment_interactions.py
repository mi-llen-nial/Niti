"""Reaction and bookmark mutations on published comments."""

from uuid import UUID
from fastapi import APIRouter, Depends, Query
from sqlalchemy import delete, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import aliased

from app.core.errors import AppError
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from .comment_views import (
    comment_dto,
    comment_dtos,
    published_comments,
    supports_interactions,
    visible_authors,
)
from .dto import CommentDTO, Page, SavedCommentDTO
from .listing_previews import listing_previews
from .models import Case, Comment, CommentBookmark, CommentReaction
from .schemas import CommentReactionUpdate
from .services import blocked_user_ids, context_key, envelope, get_case, page

router = APIRouter(tags=["discussion"])


async def interaction_target(db, comment_id, user):
    row = await db.scalar(
        published_comments(user).where(Comment.id == comment_id).with_for_update(of=Comment)
    )
    if not row:
        raise AppError(404, "comment_not_found", "Комментарий недоступен.")
    case = await get_case(db, row.case_id, user)
    if not supports_interactions(case):
        raise AppError(409, "case_not_public", "Объявление закрыто для новых действий.")
    return row, case


@router.put("/comments/{comment_id}/reaction", response_model=CommentDTO)
async def set_comment_reaction(
    comment_id: UUID,
    data: CommentReactionUpdate,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    row, case = await interaction_target(db, comment_id, user)
    if data.reaction is None:
        await db.execute(
            delete(CommentReaction).where(
                CommentReaction.comment_id == row.id, CommentReaction.user_id == user.id
            )
        )
    else:
        reaction = insert(CommentReaction).values(comment_id=row.id, user_id=user.id, reaction=data.reaction)
        await db.execute(
            reaction.on_conflict_do_update(
                index_elements=[CommentReaction.comment_id, CommentReaction.user_id],
                set_={"reaction": data.reaction},
                where=CommentReaction.reaction != data.reaction,
            )
        )
    return await comment_dto(db, row, user, case)


@router.put("/comments/{comment_id}/bookmark", response_model=CommentDTO)
async def save_comment(
    comment_id: UUID,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    row, case = await interaction_target(db, comment_id, user)
    await db.execute(
        insert(CommentBookmark)
        .values(comment_id=row.id, user_id=user.id)
        .on_conflict_do_nothing(index_elements=[CommentBookmark.user_id, CommentBookmark.comment_id])
    )
    return await comment_dto(db, row, user, case)


@router.delete("/comments/{comment_id}/bookmark", response_model=CommentDTO)
async def unsave_comment(
    comment_id: UUID,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    row, case = await interaction_target(db, comment_id, user)
    await db.execute(
        delete(CommentBookmark).where(
            CommentBookmark.comment_id == row.id, CommentBookmark.user_id == user.id
        )
    )
    return await comment_dto(db, row, user, case)


@router.get("/me/saved-comments", response_model=Page[SavedCommentDTO])
async def saved_comments(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    owner = aliased(User)
    stmt = (
        select(CommentBookmark)
        .join(Comment, Comment.id == CommentBookmark.comment_id)
        .join(User, User.id == Comment.author_id)
        .join(Case, Case.id == Comment.case_id)
        .join(owner, owner.id == Case.owner_user_id)
        .where(
            CommentBookmark.user_id == user.id,
            Comment.moderation_status == "published",
            Comment.deleted_at.is_(None),
            *visible_authors(user),
            owner.status == "active",
            ~owner.id.in_(blocked_user_ids(user.id)),
            Case.moderation_status == "published",
            Case.archived_at.is_(None),
            Case.lifecycle.in_(("open", "solved")),
        )
    )
    bookmarks, nxt, more = await page(
        db, CommentBookmark, stmt, limit, cursor, context_key(["saved-comments", user.id])
    )
    if not bookmarks:
        return envelope([], nxt, more)
    pairs = await db.execute(
        published_comments(user)
        .add_columns(Case)
        .join(Case, Case.id == Comment.case_id)
        .where(Comment.id.in_([b.comment_id for b in bookmarks]))
    )
    comments, cases = {}, {}
    for comment, case in pairs:
        comments[comment.id] = comment
        cases[case.id] = case
    previews = await listing_previews(db, cases.keys(), user)
    rows = []
    for bookmark in bookmarks:
        comment = comments.get(bookmark.comment_id)
        if comment and comment.case_id in previews and supports_interactions(cases[comment.case_id]):
            rows.append(comment)
    dtos = await comment_dtos(db, rows, user, cases)
    return envelope([{"comment": dto, "listing": previews[dto["case_id"]]} for dto in dtos], nxt, more)
