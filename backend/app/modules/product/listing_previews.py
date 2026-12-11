"""Small listing references for participant histories, inbox rows and chats."""

from sqlalchemy import and_, case as sql_case, exists, func, or_, select

from app.modules.auth.models import User
from .models import Case, Claim, Hint
from .services import blocked_user_ids


async def listing_previews(db, case_ids, user):
    ids = {value for value in case_ids if value is not None}
    if not ids:
        return {}
    participated = or_(
        exists().where(Claim.case_id == Case.id, Claim.claimant_id == user.id),
        exists().where(Hint.case_id == Case.id, Hint.helper_id == user.id),
    )
    visible = or_(
        Case.owner_user_id == user.id,
        and_(
            Case.moderation_status == "published",
            Case.archived_at.is_(None),
            or_(Case.lifecycle.in_(("open", "solved")), and_(Case.lifecycle == "closed", participated)),
        ),
    )
    stmt = (
        select(
            Case.id,
            Case.public_number,
            Case.category,
            Case.lost_direction,
            Case.lost_kind,
            func.left(Case.story, 200).label("story"),
            Case.place_label,
            sql_case(
                (Case.is_anonymous, "Аноним"), else_=func.coalesce(User.username, "Автор объявления")
            ).label("author_display_name"),
        )
        .join(User, User.id == Case.owner_user_id)
        .where(Case.id.in_(ids), User.status == "active", ~User.id.in_(blocked_user_ids(user.id)), visible)
    )
    return {row["id"]: dict(row) for row in (await db.execute(stmt)).mappings()}


async def with_listing_previews(db, records, user):
    previews = await listing_previews(db, (row["case_id"] for row in records), user)
    return [
        {
            **row,
            "listing": previews.get(row["case_id"]),
            "listing_unavailable": row["case_id"] not in previews,
        }
        for row in records
    ]
