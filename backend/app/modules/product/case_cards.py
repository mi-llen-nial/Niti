"""Viewer-specific projections for public, followed and owned case cards."""

from sqlalchemy import func, select
from app.modules.auth.models import District, User
from .models import Comment, Follow, Hint
from .services import blocked_user_ids, user_briefs


async def case_cards(db, cases, user, distances=None):
    if not cases:
        return []
    ids = [case.id for case in cases]
    visible_users = select(User.id).where(User.status == "active", ~User.id.in_(blocked_user_ids(user.id)))
    comments = (
        select(Comment.case_id, func.count())
        .where(
            Comment.case_id.in_(ids),
            Comment.author_id.in_(visible_users),
            Comment.moderation_status == "published",
            Comment.deleted_at.is_(None),
        )
        .group_by(Comment.case_id)
    )
    hints = (
        select(Hint.case_id, func.count())
        .where(Hint.case_id.in_(ids), Hint.removed_at.is_(None), Hint.helper_id.in_(visible_users))
        .group_by(Hint.case_id)
    )
    comment_counts = dict((await db.execute(comments)).all())
    hint_counts = dict((await db.execute(hints)).all())
    followed = set(
        await db.scalars(select(Follow.case_id).where(Follow.user_id == user.id, Follow.case_id.in_(ids)))
    )
    districts = dict(
        (
            await db.execute(
                select(District.id, District.name).where(
                    District.id.in_({case.district_id for case in cases})
                )
            )
        ).all()
    )
    authors = await user_briefs(db, {case.owner_user_id for case in cases if not case.is_anonymous})
    distances = distances or {}
    return [
        case_card(
            case,
            user,
            districts.get(case.district_id, ""),
            None if case.is_anonymous else authors.get(case.owner_user_id),
            comment_counts.get(case.id, 0),
            hint_counts.get(case.id, 0),
            case.id in followed,
            distances.get(case.id),
        )
        for case in cases
    ]


async def case_dto(db, case, user):
    (card,) = await case_cards(db, [case], user)
    return card


def case_card(case, user, district, author, comment_count, hint_count, is_followed, distance):
    return {
        **{
            k: getattr(case, k)
            for k in [
                "id",
                "public_number",
                "photo_count",
                "category",
                "lost_direction",
                "lost_kind",
                "city_id",
                "district_id",
                "story",
                "signs",
                "place_label",
                "occurred_label",
                "latitude",
                "longitude",
                "question",
                "question_version",
                "is_anonymous",
                "lifecycle",
                "moderation_status",
                "is_complex",
                "version",
                "created_at",
                "published_at",
            ]
        },
        "author": author,
        "author_display_name": "Аноним"
        if case.is_anonymous
        else (author or {}).get("username", "Удаленный аккаунт"),
        "is_mine": bool(user and user.id == case.owner_user_id),
        "district_name": district,
        "comment_count": comment_count,
        "hint_count": hint_count,
        "is_followed": is_followed,
        "distance_m": round(distance / 100) * 100 if distance is not None else None,
    }
