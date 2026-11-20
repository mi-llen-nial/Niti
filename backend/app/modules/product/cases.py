from .photos import case_photos, clean_photos
from .dto import CasePhotoDTO, CaseDTO, MapPage, OK, Page
from datetime import datetime, timedelta
from uuid import UUID, uuid4
from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import select, func, and_, or_, case as sql_case, update, literal_column
from sqlalchemy.ext.asyncio import AsyncSession
from geoalchemy2 import Geography
from sqlalchemy import cast
from app.core.errors import AppError
from app.core.security import answer_hash, normalize_answer
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User, District
from .models import Case, CheckProof, Resolution, Follow
from .schemas import CaseCreate, CaseEdit, Version
from .services import (
    approximate_point,
    blocked_ids,
    case_dto,
    context_key,
    cursor_decode,
    cursor_encode,
    envelope,
    get_case,
    idem,
    invalidate_pending_claims,
    notify_followers,
    notify_district,
    page,
    profile_stats,
    public_policy,
    version,
)

router = APIRouter(tags=["cases"])


async def feed_base(db, user, category=None, district_id=None, status=None):
    blocked_users = await blocked_ids(db, user.id)
    stmt = (
        select(Case)
        .join(User, User.id == Case.owner_user_id)
        .where(
            Case.city_id == user.city_id,
            Case.moderation_status == "published",
            Case.lifecycle.in_(["open", "solved"]),
            Case.archived_at.is_(None),
            User.status == "active",
            ~Case.owner_user_id.in_(blocked_users),
        )
    )
    if category:
        stmt = stmt.where(Case.category == category)
    if district_id:
        stmt = stmt.where(Case.district_id == district_id)
    if status:
        stmt = stmt.where(Case.lifecycle == status)
    return stmt


@router.get("/cases", response_model=Page[CaseDTO])
async def cases(
    request: Request,
    feed: str = "for_you",
    category: str | None = None,
    district_id: UUID | None = None,
    status: str | None = None,
    q: str | None = Query(default=None, max_length=120),
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    if (
        feed not in ("for_you", "cold", "complex")
        or (category and category not in ("meeting", "old_friends", "witnesses", "lost"))
        or (status and status not in ("open", "solved"))
    ):
        raise AppError(422, "invalid_filter", "Проверьте фильтры.")
    stmt = await feed_base(db, user, category, district_id, status)
    if feed == "cold":
        stmt = stmt.where(Case.lifecycle == "open", Case.published_at < utcnow() - timedelta(days=30))
    if feed == "complex":
        if (await profile_stats(db, user))["confirmed_solved_count"] < 15:
            raise AppError(403, "rank_required", "Подборка доступна с уровня Детектив.")
        stmt = stmt.where(Case.is_complex.is_(True), Case.lifecycle == "open")
    if q:
        escaped = q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        public_text = Case.story + " " + Case.signs + " " + Case.place_label
        language = literal_column("'russian'::regconfig")
        stmt = stmt.where(
            or_(
                func.to_tsvector(language, public_text).op("@@")(func.plainto_tsquery(language, q)),
                public_text.ilike("%" + escaped + "%", escape="\\"),
            )
        )
    context = context_key([user.id, user.district_id, feed, category, district_id, status, q])
    state = cursor_decode(cursor, context) if cursor else {"context": context, "as_of": utcnow().isoformat()}
    priority = sql_case((Case.district_id == user.district_id, 0), else_=1)
    stmt = stmt.where(Case.created_at <= datetime.fromisoformat(state["as_of"]))
    if cursor:
        at = datetime.fromisoformat(state["at"])
        identifier = UUID(state["id"])
        p = state["priority"]
        stmt = stmt.where(
            or_(
                priority > p,
                and_(priority == p, Case.created_at < at),
                and_(priority == p, Case.created_at == at, Case.id < identifier),
            )
        )
    rows = list(
        (
            await db.scalars(stmt.order_by(priority, Case.created_at.desc(), Case.id.desc()).limit(limit + 1))
        ).all()
    )
    more = len(rows) > limit
    rows = rows[:limit]
    next_cursor = (
        cursor_encode(
            {
                **state,
                "priority": 0 if rows[-1].district_id == user.district_id else 1,
                "at": rows[-1].created_at.isoformat(),
                "id": str(rows[-1].id),
            }
        )
        if more
        else None
    )
    return envelope([await case_dto(db, c, user) for c in rows], next_cursor, more)


@router.get("/cases/nearby", response_model=Page[CaseDTO])
async def nearby(
    lat: float = Query(ge=-90, le=90, allow_inf_nan=False),
    lon: float = Query(ge=-180, le=180, allow_inf_nan=False),
    radius_m: int = 2000,
    category: str | None = None,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    if radius_m not in (1000, 2000, 5000):
        raise AppError(422, "invalid_radius", "Выберите радиус 1, 2 или 5 км.")
    point = cast(func.ST_SetSRID(func.ST_MakePoint(lon, lat), 4326), Geography)
    distance = func.ST_Distance(Case.public_location, point)
    stmt = (await feed_base(db, user, category)).where(func.ST_DWithin(Case.public_location, point, radius_m))
    context = context_key([user.id, "nearby", lat, lon, radius_m, category])
    state = cursor_decode(cursor, context) if cursor else {"context": context, "as_of": utcnow().isoformat()}
    stmt = stmt.where(Case.created_at <= datetime.fromisoformat(state["as_of"]))
    if cursor:
        stmt = stmt.where(
            or_(
                distance > state["distance"], and_(distance == state["distance"], Case.id > UUID(state["id"]))
            )
        )
    rows = (await db.execute(stmt.add_columns(distance).order_by(distance, Case.id).limit(limit + 1))).all()
    more = len(rows) > limit
    rows = rows[:limit]
    nxt = cursor_encode({**state, "distance": rows[-1][1], "id": str(rows[-1][0].id)}) if more else None
    return envelope([await case_dto(db, c, user, d) for c, d in rows], nxt, more)


@router.get("/cases/map", response_model=MapPage)
async def map_cases(
    bbox: str,
    category: str | None = None,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    try:
        west, south, east, north = map(float, bbox.split(","))
        if not (
            -180 <= west < east <= 180
            and -90 <= south < north <= 90
            and east - west <= 1
            and north - south <= 1
        ):
            raise ValueError()
    except ValueError:
        raise AppError(422, "invalid_bbox", "Уменьшите область карты.")
    stmt = (await feed_base(db, user, category)).where(
        Case.longitude.between(west, east), Case.latitude.between(south, north)
    )
    rows = list((await db.scalars(stmt.order_by(Case.created_at.desc(), Case.id.desc()).limit(201))).all())
    return {**envelope([await case_dto(db, c, user) for c in rows[:200]]), "truncated": len(rows) > 200}


@router.get("/cases/by-number/{public_number}", response_model=CaseDTO)
async def by_number(
    public_number: int,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    id = await db.scalar(select(Case.id).where(Case.public_number == public_number))
    if not id:
        raise AppError(404, "case_not_found", "Дело недоступно.")
    return await case_dto(db, await get_case(db, id, user), user)


@router.post("/cases", response_model=CaseDTO)
async def create(
    data: CaseCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    if record.result_id:
        return await case_dto(db, await get_case(db, record.result_id, user), user)
    district = await db.get(District, data.district_id)
    if not district or district.city_id != data.city_id:
        raise AppError(
            422,
            "invalid_district",
            "Выберите район выбранного города.",
            {"district_id": "Район не относится к городу."},
        )
    values = data.model_dump()
    photos = clean_photos(data.category, values.pop("photos"))
    answer = values.pop("answer")
    values.pop("latitude")
    values.pop("longitude")
    state = public_policy(
        {k: values.get(k) for k in ("story", "signs", "place_label", "occurred_label", "question")}
    )
    if answer and normalize_answer(answer) in normalize_answer(
        " ".join(
            str(values.get(k) or "") for k in ("story", "signs", "place_label", "occurred_label", "question")
        )
    ):
        raise AppError(
            422,
            "answer_exposed",
            "Ответ уже указан в публичном тексте.",
            {"answer": "Выберите другую проверку."},
        )
    lat, lon = approximate_point(data.latitude, data.longitude)
    case = Case(
        id=uuid4(),
        owner_user_id=user.id,
        photos=photos or None,
        photo_count=len(photos),
        **values,
        latitude=lat,
        longitude=lon,
        public_location=f"SRID=4326;POINT({lon} {lat})",
        moderation_status=state,
        published_at=utcnow() if state == "published" else None,
    )
    if answer:
        case.answer_hmac = answer_hash(case.id, 1, answer)
    db.add(case)
    await db.flush()
    record.result_id = case.id
    record.result_type = "case"
    await notify_district(db, case)
    return await case_dto(db, case, user)


@router.get("/me/cases", response_model=Page[CaseDTO])
async def own_cases(
    status: str | None = None,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    stmt = select(Case).where(Case.owner_user_id == user.id)
    if status in ("pending_review", "rejected", "removed"):
        stmt = stmt.where(Case.moderation_status == status)
    elif status:
        stmt = stmt.where(Case.lifecycle == status)
    rows, nxt, more = await page(db, Case, stmt, limit, cursor, context_key(["mine", user.id, status]))
    return envelope([await case_dto(db, c, user) for c in rows], nxt, more)


@router.get("/me/followed-cases", response_model=Page[CaseDTO])
async def followed(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    stmt = (
        (await feed_base(db, user)).join(Follow, Follow.case_id == Case.id).where(Follow.user_id == user.id)
    )
    rows, nxt, more = await page(db, Case, stmt, limit, cursor, context_key(["followed", user.id]))
    return envelope([await case_dto(db, c, user) for c in rows], nxt, more)


@router.get("/cases/{case_id}/photos/{index}", response_model=CasePhotoDTO)
async def photo(
    case_id: UUID, index: int,
    db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user),
):
    item = await get_case(db, case_id, user)
    if not 0 <= index < item.photo_count:
        raise AppError(404, "photo_not_found", "Фото недоступно.")
    return {"image": (await case_photos(db, item))[index]}


@router.get("/cases/{case_id}", response_model=CaseDTO)
async def detail(
    case_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    return await case_dto(db, await get_case(db, case_id, user), user)


@router.patch("/cases/{case_id}", response_model=CaseDTO)
async def edit(
    case_id: UUID,
    data: CaseEdit,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    c = await get_case(db, case_id, user, write=True, owner=True)
    version(c, data.expected_version)
    if c.lifecycle != "open" or c.moderation_status == "removed":
        raise AppError(409, "case_not_editable", "Это дело нельзя редактировать.")
    if data.photos is not None:
        photos = clean_photos(c.category, data.photos)
        c.photos = photos or None
        c.photo_count = len(photos)
    if data.district_id:
        d = await db.get(District, data.district_id)
        if not d or d.city_id != c.city_id:
            raise AppError(422, "invalid_district", "Выберите район этого города.")
    for key in ("story", "signs", "place_label", "occurred_label", "district_id"):
        value = getattr(data, key)
        if value is not None:
            setattr(c, key, value)
    if data.latitude is not None:
        c.latitude, c.longitude = approximate_point(data.latitude, data.longitude)
        c.public_location = f"SRID=4326;POINT({c.longitude} {c.latitude})"
    if data.check_action != "keep":
        if data.check_action == "remove" and c.category == "meeting":
            raise AppError(422, "question_required", "Для встречи нужна проверка.")
        c.question_version += 1
        c.question = data.question if data.check_action == "replace" else None
        c.answer_hmac = (
            answer_hash(c.id, c.question_version, data.answer) if data.check_action == "replace" else None
        )
        await invalidate_pending_claims(db, c, "question_changed")
        await db.execute(
            update(CheckProof)
            .where(CheckProof.case_id == c.id, CheckProof.consumed_at.is_(None))
            .values(consumed_at=utcnow())
        )
    c.moderation_status = public_policy(
        {k: getattr(c, k) for k in ("story", "signs", "place_label", "occurred_label", "question")}
    )
    if data.answer and normalize_answer(data.answer) in normalize_answer(
        " ".join(
            str(getattr(c, k) or "") for k in ("story", "signs", "place_label", "occurred_label", "question")
        )
    ):
        raise AppError(422, "answer_exposed", "Ответ указан в публичном тексте.")
    if c.moderation_status == "published" and not c.published_at:
        c.published_at = utcnow()
    c.version += 1
    c.updated_at = utcnow()
    await db.flush()
    await notify_followers(db, c, "case_updated", "Дело обновлено", f"case:{c.id}:{c.version}", user.id)
    return await case_dto(db, c, user)


@router.post("/cases/{case_id}/close", response_model=CaseDTO)
async def close(
    case_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    c = await get_case(db, case_id, user, write=True, owner=True)
    if c.lifecycle == "closed":
        return await case_dto(db, c, user)
    version(c, data.expected_version)
    if c.lifecycle != "open":
        raise AppError(409, "case_not_open", "Дело уже завершено.")
    c.lifecycle = "closed"
    c.version += 1
    await invalidate_pending_claims(db, c, "case_closed")
    await db.execute(
        update(Resolution)
        .where(Resolution.case_id == c.id, Resolution.status == "pending_confirmation")
        .values(status="cancelled", version=Resolution.version + 1)
    )
    await notify_followers(db, c, "case_closed", "Дело закрыто", f"case-closed:{c.id}", user.id)
    return await case_dto(db, c, user)


@router.post("/cases/{case_id}/archive", response_model=CaseDTO)
async def archive(
    case_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    c = await get_case(db, case_id, user, write=True, owner=True)
    if c.archived_at:
        return await case_dto(db, c, user)
    version(c, data.expected_version)
    if c.lifecycle == "open":
        raise AppError(409, "case_open", "Сначала завершите или закройте дело.")
    c.archived_at = utcnow()
    c.version += 1
    return await case_dto(db, c, user)


@router.put("/cases/{case_id}/follow", response_model=OK)
async def follow(
    case_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    c = await get_case(db, case_id, user, write=True)
    if not await db.get(Follow, (user.id, c.id)):
        db.add(Follow(user_id=user.id, case_id=c.id))
    return {"ok": True}


@router.delete("/cases/{case_id}/follow", response_model=OK)
async def unfollow(
    case_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    row = await db.get(Follow, (user.id, case_id))
    if row:
        await db.delete(row)
    return {"ok": True}
