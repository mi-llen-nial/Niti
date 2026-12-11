from .dto import (
    CasePhotoDTO,
    DistrictRankingDTO,
    LedgerDTO,
    OK,
    Page,
    ProfileDTO,
    ProgressionDTO,
    ThanksDTO,
    ThanksRecipientDTO,
    UserRankingDTO,
)
import base64
import re
from uuid import UUID, uuid4
from datetime import datetime
from zoneinfo import ZoneInfo
from fastapi import APIRouter, Depends, Query, Request
from starlette.concurrency import run_in_threadpool
from sqlalchemy import select, func, text, or_
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.errors import AppError
from app.core.security import encrypt, decrypt
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from app.modules.auth.schemas import UserDTO
from app.modules.auth.service import lock_active_profile, user_dto
from .models import Case, Claim, Hint, Ledger, Resolution, Thanks
from .photos import clean_photo
from .schemas import AvatarUpload, PublicationConsent, ThanksCreate
from .services import (
    blocked,
    blocked_ids,
    context_key,
    cursor_decode,
    cursor_encode,
    envelope,
    get_case,
    get_accessible_thanks,
    idem,
    lock_domain,
    notify,
    page,
    profile_stats,
    public_policy,
    user_briefs,
    thanks_visibility,
    version,
)

router = APIRouter(tags=["profiles", "rankings", "thanks"])


def month_value(value):
    value = value or utcnow().astimezone(ZoneInfo("Asia/Almaty")).strftime("%Y-%m")
    if not re.fullmatch(r"20\d{2}-(0[1-9]|1[0-2])", value):
        raise AppError(422, "invalid_month", "Выберите месяц.")
    return value


@router.get("/me/progression", response_model=ProgressionDTO)
async def progression(
    db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    return await profile_stats(db, user)


@router.get("/me/points-ledger", response_model=Page[LedgerDTO])
async def ledger(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    rows, nxt, more = await page(
        db,
        Ledger,
        select(Ledger).where(Ledger.user_id == user.id),
        limit,
        cursor,
        context_key(["ledger", user.id]),
    )
    result = []
    for row in rows:
        case = await db.get(Case, row.case_id) if row.case_id else None
        result.append(
            {
                "id": row.id,
                "amount": row.amount,
                "reason": row.reason,
                "case_id": row.case_id,
                "case_number": case.public_number if case else None,
                "created_at": row.created_at,
            }
        )
    return envelope(result, nxt, more)


async def thanks_dto(db, row, user=None):
    case = await db.get(Case, row.case_id)
    sender = await db.get(User, row.from_user_id)
    recipient = await db.get(User, row.to_user_id)
    authors = await user_briefs(db, [row.to_user_id] if case.is_anonymous else [row.from_user_id, row.to_user_id])
    from_user = None if case.is_anonymous else authors.get(row.from_user_id)
    to_user = authors.get(row.to_user_id)
    if (user and user.id == row.from_user_id and case.lost_direction == "lost"
            and not (row.publication_consent == "granted" and row.moderation_status == "published")):
        named_helper = await db.scalar(
            select(Hint.id).where(
                Hint.case_id == case.id, Hint.helper_id == row.to_user_id,
                Hint.review_status == "helpful", Hint.removed_at.is_(None),
            ).limit(1)
        )
        if not named_helper:
            to_user = None
    erased = (
        not sender
        or not recipient
        or sender.status in ("deleting", "deleted")
        or recipient.status in ("deleting", "deleted")
    )
    return {
        "id": row.id,
        "case_id": row.case_id,
        "case_number": case.public_number,
        "body": decrypt(row.body) if row.body and not row.deleted_at and not erased else "",
        "from_user": from_user,
        "from_display_name": "Автор дела"
        if case.is_anonymous
        else (from_user or {}).get("username", "Удаленный аккаунт"),
        "to_user": to_user,
        "publication_consent": row.publication_consent,
        "moderation_status": row.moderation_status,
        "created_at": row.created_at,
        "is_recipient": bool(user and user.id == row.to_user_id),
        "is_mine": bool(user and user.id == row.from_user_id),
        "version": row.version,
    }


async def visible_profile(db: AsyncSession, user: User, user_id: UUID) -> User:
    other = await db.get(User, user_id)
    if (
        not other
        or other.status != "active"
        or not other.onboarding_completed_at
        or await blocked(db, user.id, user_id)
    ):
        raise AppError(404, "profile_not_found", "Профиль недоступен.")
    return other


@router.get("/users/{user_id}/avatar", response_model=CasePhotoDTO)
async def avatar(
    user_id: UUID,
    version: UUID | None = None,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    other = await visible_profile(db, user, user_id)
    revision = version or other.avatar_version
    if revision is not None:
        image = await db.scalar(
            select(User.avatar_image).where(User.id == user_id, User.avatar_version == revision)
        )
        if image:
            return {"image": base64.b64encode(image).decode("ascii")}
    raise AppError(404, "avatar_not_found", "Фото профиля недоступно.")


async def save_avatar(db: AsyncSession, user: User, image: bytes | None):
    await lock_active_profile(db, user)
    existing = await db.scalar(select(User.avatar_image).where(User.id == user.id))
    if existing != image:
        user.avatar_image = image
        user.avatar_version = uuid4() if image else None
        await db.flush()
    return user_dto(user)


@router.put("/me/avatar", response_model=UserDTO)
async def upload_avatar(
    data: AvatarUpload,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    image = await run_in_threadpool(clean_photo, data.image, square=True)
    return await save_avatar(db, user, image)


@router.delete("/me/avatar", response_model=UserDTO)
async def delete_avatar(
    db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    return await save_avatar(db, user, None)


@router.get("/users/{user_id}/profile", response_model=ProfileDTO)
async def profile(
    user_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    other = await visible_profile(db, user, user_id)
    stats = await profile_stats(db, other)
    thanks = (
        await db.scalars(
            select(Thanks)
            .where(
                Thanks.to_user_id == other.id,
                thanks_visibility(user.id, await blocked_ids(db, user.id), public_only=True),
            )
            .order_by(Thanks.created_at.desc())
            .limit(20)
        )
    ).all()
    return {
        "id": other.id,
        "avatar_version": other.avatar_version,
        "username": other.username,
        "district_id": other.district_id,
        "rank": stats["current_rank"],
        **{
            k: stats[k]
            for k in [
                "points",
                "confirmed_solved_count",
                "helpful_hint_count",
                "reputation",
                "review_count",
                "badges",
                "monthly_title",
            ]
        },
        "thanks": [await thanks_dto(db, t, user) for t in thanks],
    }


@router.get("/rankings/districts", response_model=Page[DistrictRankingDTO])
async def districts_ranking(
    city_id: UUID,
    month: str | None = None,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    month = month_value(month)
    result = await db.execute(
        text("""
        WITH scores AS (
          SELECT l.district_id, SUM(l.amount)::bigint AS score
          FROM points_ledger l JOIN users u ON u.id=l.user_id
          WHERE l.ranking_month=:month AND NOT u.is_test AND u.role='user'
          GROUP BY l.district_id
        ) SELECT d.id AS district_id,d.name,COALESCE(s.score,0)::bigint AS score
        FROM districts d LEFT JOIN scores s ON s.district_id=d.id
        WHERE d.city_id=:city_id AND d.id<>d.city_id ORDER BY score DESC,d.name,d.id
    """),
        {"month": month, "city_id": city_id},
    )
    return envelope([{**dict(r), "place": i} for i, r in enumerate(result.mappings().all(), 1)])


RANKING_SQL = """
WITH awards AS (
  SELECT b.id,b.user_id,b.effective_at,b.reason,SUM(l.amount)::bigint AS amount
  FROM points_ledger b JOIN points_ledger l ON l.award_id=b.award_id
  JOIN users u ON u.id=b.user_id
  WHERE b.entry_kind='award' AND b.ranking_month=:month AND b.district_id=:district_id
    AND NOT u.is_test AND u.role='user'
  GROUP BY b.id,b.user_id,b.effective_at,b.reason
), totals AS (
  SELECT user_id,SUM(amount)::bigint AS score,
    COUNT(*) FILTER(WHERE reason='solve' AND amount>0)::int AS solves
  FROM awards GROUP BY user_id HAVING SUM(amount)>0
), running AS (
  SELECT a.*,SUM(amount) OVER(PARTITION BY user_id ORDER BY effective_at,id ROWS UNBOUNDED PRECEDING) AS running
  FROM awards a
), reached AS (
  SELECT r.user_id,MAX(r.effective_at) FILTER(WHERE r.running-r.amount<t.score AND r.running>=t.score) AS reached_at
  FROM running r JOIN totals t ON t.user_id=r.user_id GROUP BY r.user_id
), ranked AS (
  SELECT u.id AS user_id,u.username,t.score,t.solves AS confirmed_solved_count,r.reached_at,
    ROW_NUMBER() OVER(ORDER BY t.score DESC,t.solves DESC,r.reached_at,u.id)::int AS place
  FROM totals t JOIN reached r ON r.user_id=t.user_id JOIN users u ON u.id=t.user_id
  WHERE u.status NOT IN ('deleting','deleted')
)
SELECT * FROM ranked
WHERE CAST(:cursor_score AS bigint) IS NULL OR score<CAST(:cursor_score AS bigint)
 OR (score=CAST(:cursor_score AS bigint) AND confirmed_solved_count<CAST(:cursor_solves AS integer))
 OR (score=CAST(:cursor_score AS bigint) AND confirmed_solved_count=CAST(:cursor_solves AS integer) AND reached_at>CAST(:cursor_reached AS timestamptz))
 OR (score=CAST(:cursor_score AS bigint) AND confirmed_solved_count=CAST(:cursor_solves AS integer) AND reached_at=CAST(:cursor_reached AS timestamptz) AND user_id>CAST(:cursor_id AS uuid))
ORDER BY score DESC,confirmed_solved_count DESC,reached_at,user_id LIMIT :limit
"""


async def rank_rows(db, district_id, month, limit=51, state=None):
    state = state or {}
    params = {
        "month": month,
        "district_id": district_id,
        "limit": limit,
        "cursor_score": state.get("score"),
        "cursor_solves": state.get("solves"),
        "cursor_reached": datetime.fromisoformat(state["reached"]) if state.get("reached") else None,
        "cursor_id": UUID(state["id"]) if state.get("id") else None,
    }
    return list((await db.execute(text(RANKING_SQL), params)).mappings().all())


@router.get("/rankings/users", response_model=Page[UserRankingDTO])
async def users_ranking(
    district_id: UUID,
    month: str | None = None,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    month = month_value(month)
    watermark = await db.scalar(
        select(func.max(Ledger.created_at)).where(
            Ledger.district_id == district_id, Ledger.ranking_month == month
        )
    )
    mark = watermark.isoformat() if watermark else ""
    context = context_key(["ranking", district_id, month, user.id])
    state = (
        cursor_decode(cursor, context)
        if cursor
        else {"context": context, "as_of": utcnow().isoformat(), "watermark": mark}
    )
    if state["watermark"] != mark:
        raise AppError(409, "ranking_changed", "Рейтинг обновился. Обновите список.")
    rows = await rank_rows(db, district_id, month, limit + 1, state)
    more = len(rows) > limit
    rows = rows[:limit]
    nxt = (
        cursor_encode(
            {
                **state,
                "score": rows[-1]["score"],
                "solves": rows[-1]["confirmed_solved_count"],
                "reached": rows[-1]["reached_at"].isoformat(),
                "id": str(rows[-1]["user_id"]),
            }
        )
        if more
        else None
    )
    return envelope(
        [
            {k: r[k] for k in ("user_id", "username", "score", "confirmed_solved_count", "place")}
            | {"is_me": r["user_id"] == user.id}
            for r in rows
        ],
        nxt,
        more,
    )


async def thanks_recipients(db, case, resolution, user):
    """Map selectable references to recipients without exposing a private claim's user ID."""
    excluded = await blocked_ids(db, user.id)
    named = (await db.execute(
        select(User.id, User.username)
        .join(Hint, Hint.helper_id == User.id)
        .where(Hint.case_id == case.id, Hint.review_status == "helpful", Hint.removed_at.is_(None),
               User.status == "active", User.id != user.id, ~User.id.in_(excluded))
        .distinct().order_by(User.username, User.id)
    )).all()
    choices = {uid: ThanksRecipientDTO(id=uid, name=name, is_return_claim=False) for uid, name in named}
    if (case.lost_direction == "lost" and resolution.participant_confirmed
            and resolution.outcome in {"item_returned", "pet_returned"} and resolution.claim_id):
        claim = await db.get(Claim, resolution.claim_id)
        if claim and claim.case_id == case.id and claim.claimant_id not in choices:
            person = await db.get(User, claim.claimant_id)
            if person and person.status == "active" and person.id != user.id and person.id not in excluded:
                label = "Участник, вернувший питомца" if case.lost_kind == "pet" else "Участник, вернувший вещь"
                choices[person.id] = ThanksRecipientDTO(id=claim.id, name=label, is_return_claim=True)
    return choices


async def confirmed_result(db, case):
    result = await db.scalar(select(Resolution).where(Resolution.case_id == case.id, Resolution.status == "confirmed"))
    if not result:
        raise AppError(409, "result_required", "Благодарность доступна после результата.")
    return result


@router.get("/cases/{case_id}/thanks/recipients", response_model=list[ThanksRecipientDTO])
async def list_thanks_recipients(
    case_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    case = await get_case(db, case_id, user, owner=True)
    result = await confirmed_result(db, case)
    return list((await thanks_recipients(db, case, result, user)).values())


@router.post("/cases/{case_id}/thanks", response_model=ThanksDTO)
async def thank(
    case_id: UUID,
    data: ThanksCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json", exclude_none=True))
    c = await get_case(db, case_id, user, write=True, owner=True)
    if record.result_id:
        return await thanks_dto(db, await get_accessible_thanks(db, record.result_id, user), user)
    result = await confirmed_result(db, c)
    recipients = await thanks_recipients(db, c, result, user)
    recipient_id = next((
        uid for uid, choice in recipients.items()
        if (choice.is_return_claim and choice.id == data.return_claim_id)
        or (not choice.is_return_claim and choice.id == data.to_user_id)
    ), None)
    if recipient_id is None:
        raise AppError(422, "helper_required", "Выберите помощника по делу.")
    state = public_policy({"body": data.body})
    row = Thanks(
        case_id=c.id,
        from_user_id=user.id,
        to_user_id=recipient_id,
        body=encrypt(data.body),
        moderation_status=state,
    )
    db.add(row)
    await db.flush()
    record.result_id = row.id
    record.result_type = "thanks"
    await notify(
        db, row.to_user_id, "thanks_request", "Вам отправили благодарность", f"thanks:{row.id}", c.id, row.id
    )
    return await thanks_dto(db, row, user)


@router.get("/me/thanks", response_model=Page[ThanksDTO])
async def my_thanks(
    state: str | None = None,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    stmt = select(Thanks).where(
        or_(Thanks.to_user_id == user.id, Thanks.from_user_id == user.id),
        thanks_visibility(user.id, await blocked_ids(db, user.id)),
    )
    if state:
        stmt = stmt.where(Thanks.publication_consent == state)
    rows, nxt, more = await page(db, Thanks, stmt, limit, cursor, context_key(["thanks", user.id, state]))
    return envelope([await thanks_dto(db, r, user) for r in rows], nxt, more)


@router.get("/thanks/{thanks_id}", response_model=ThanksDTO)
async def get_thanks(
    thanks_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    row = await get_accessible_thanks(db, thanks_id, user)
    return await thanks_dto(db, row, user)


@router.put("/thanks/{thanks_id}/publication-consent", response_model=ThanksDTO)
async def consent_thanks(
    thanks_id: UUID,
    data: PublicationConsent,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    row = await get_accessible_thanks(db, thanks_id, user)
    if row.to_user_id != user.id:
        raise AppError(404, "thanks_not_found", "Благодарность недоступна.")
    if await blocked(db, user.id, row.from_user_id):
        raise AppError(409, "contact_closed", "Общение прекращено.")
    if row.publication_consent == data.status:
        return await thanks_dto(db, row, user)
    version(row, data.expected_version)
    row.publication_consent = data.status
    row.version += 1
    await notify(
        db,
        row.from_user_id,
        "thanks_decision",
        "Статус благодарности изменился",
        f"thanks:{row.id}:{row.version}",
        row.case_id,
        row.id,
    )
    return await thanks_dto(db, row, user)


@router.delete("/thanks/{thanks_id}", response_model=OK)
async def delete_thanks(
    thanks_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    await lock_domain(db)
    row = await db.get(Thanks, thanks_id)
    if not row or user.id not in (row.to_user_id, row.from_user_id):
        raise AppError(404, "thanks_not_found", "Благодарность недоступна.")
    row.deleted_at = utcnow()
    row.body = ""
    row.version += 1
    return {"ok": True}
