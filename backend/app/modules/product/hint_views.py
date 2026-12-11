"""Participant-facing hint summaries for detail and paginated history."""

from sqlalchemy import func, select
from sqlalchemy.orm import aliased

from app.core.security import decrypt
from .models import Case, Ledger, Resolution
from .services import user_briefs


async def hint_summaries(db, hints, user):
    if not hints:
        return []
    case_numbers = {}
    decisive_hints = set()
    cases = await db.execute(
        select(Case.id, Case.public_number, Resolution.decisive_hint_id)
        .outerjoin(Resolution, Resolution.case_id == Case.id)
        .where(Case.id.in_({hint.case_id for hint in hints}))
    )
    for case_id, number, decisive_id in cases:
        case_numbers[case_id] = number
        if decisive_id:
            decisive_hints.add(decisive_id)

    helpers = await user_briefs(db, {hint.helper_id for hint in hints})
    points = await hint_points(db, hints, decisive_hints)
    return [
        hint_summary(
            hint, user.id, case_numbers[hint.case_id], helpers.get(hint.helper_id), points.get(hint.id, 0)
        )
        for hint in hints
    ]


async def hint_points(db, hints, decisive_hints):
    # Adjustments share an award ID with the original event. Include contact/solve
    # points only when the same member supplied the decisive hint.
    by_event = {}
    for hint in hints:
        by_event[f"hint:{hint.id}"] = hint
        if hint.id in decisive_hints:
            by_event[f"contact:{hint.case_id}"] = hint
            by_event[f"solve:{hint.case_id}"] = hint
    award = aliased(Ledger)
    rows = await db.execute(
        select(award.source_event_id, award.user_id, func.sum(Ledger.amount))
        .select_from(award)
        .join(Ledger, Ledger.award_id == award.award_id)
        .where(award.entry_kind == "award", award.source_event_id.in_(by_event.keys()))
        .group_by(award.source_event_id, award.user_id)
    )
    points = {}
    for source, recipient, amount in rows:
        hint = by_event[source]
        if hint.helper_id == recipient:
            points[hint.id] = points.get(hint.id, 0) + amount
    return points


def hint_summary(hint, viewer_id, case_number, helper, points):
    status = (
        "removed"
        if hint.removed_at
        else {"helpful": "helpful", "not_helpful": "rejected", "confirmed_abuse": "rejected"}.get(
            hint.review_status, hint.delivery_state
        )
    )
    return {
        "id": hint.id,
        "case_id": hint.case_id,
        "case_number": case_number,
        "source": hint.source,
        "review_status": hint.review_status,
        "delivery_state": hint.delivery_state,
        "version": hint.version,
        "created_at": hint.created_at,
        "body": decrypt(hint.body) if hint.body and not hint.removed_at else "",
        "status": status,
        "helper": helper,
        "is_mine": hint.helper_id == viewer_id,
        "awarded_points": points,
    }


async def hint_dto(db, hint, user):
    (item,) = await hint_summaries(db, [hint], user)
    return item
