import hmac
import json
import secrets
from datetime import timedelta
from uuid import UUID
from starlette.concurrency import run_in_threadpool
from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.config import settings
from app.core.errors import AppError
from app.core.security import encrypt, decrypt, token_hash, answer_hash
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from .comment_views import comment_dto, comment_dtos, published_comments, reply_targets, visible_comments
from .dto import CasePhotoDTO, CommentDTO, HintDTO, InvitationDTO, InvitationDestination, OK, Page, ProofDTO
from .hint_views import hint_dto, hint_summaries
from .listing_previews import with_listing_previews
from .photos import clean_photos, thumbnail as photo_thumbnail
from .models import Case, CheckAttempt, CheckProof, Comment, Hint, Invitation
from .schemas import Answer, CommentCreate, HintCreate, HintEdit, HintReview, InvitationResolve, Version
from .services import (
    award,
    blocked,
    blocked_ids,
    context_key,
    envelope,
    get_case,
    get_hint,
    idem,
    lock_domain,
    notify,
    notify_published_comment,
    page,
    private_policy,
    public_policy,
    require_open,
    version,
)

router = APIRouter(tags=["discussion"])


@router.get("/cases/{case_id}/comments", response_model=Page[CommentDTO])
async def comments(
    case_id: UUID,
    reply_to_id: UUID | None = None,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    case = await get_case(db, case_id, user)
    stmt = visible_comments(user).where(Comment.case_id == case_id)
    context = ["comments", user.id, case_id]
    if reply_to_id is not None:
        if not await db.scalar(published_comments(user).where(Comment.id == reply_to_id, Comment.case_id == case_id)):
            raise AppError(404, "reply_unavailable", "Исходный комментарий больше недоступен.")
        stmt = stmt.where(Comment.reply_to_id == reply_to_id, Comment.deleted_at.is_(None))
        context.append(reply_to_id)
    rows, nxt, more = await page(db, Comment, stmt, limit, cursor, context_key(context))
    return envelope(await comment_dtos(db, rows, user, {case.id: case}), nxt, more)


@router.get("/cases/{case_id}/comments/{comment_id}", response_model=CommentDTO)
async def comment_detail(
    case_id: UUID, comment_id: UUID,
    db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user),
):
    case = await get_case(db, case_id, user)
    row = await db.scalar(published_comments(user).where(Comment.id == comment_id, Comment.case_id == case.id))
    if not row:
        raise AppError(404, "comment_not_found", "Комментарий недоступен.")
    return await comment_dto(db, row, user, case)


@router.get("/cases/{case_id}/comments/{comment_id}/photos/{index}", response_model=CasePhotoDTO)
async def comment_photo(
    case_id: UUID, comment_id: UUID, index: int, thumbnail: bool = False,
    db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user),
):
    await get_case(db, case_id, user)
    if not 0 <= index < 5:
        raise AppError(404, "photo_not_found", "Фото недоступно.")
    image = await db.scalar(
        visible_comments(user).with_only_columns(Comment.photos[index].astext)
        .where(
            Comment.id == comment_id, Comment.case_id == case_id, Comment.photo_count > index,
            Comment.deleted_at.is_(None), Comment.moderation_status.in_(("published", "pending_review")),
        )
    )
    if not image:
        raise AppError(404, "photo_not_found", "Фото недоступно.")
    return {"image": await run_in_threadpool(photo_thumbnail, image) if thumbnail else image}


@router.post("/cases/{case_id}/comments", response_model=CommentDTO)
async def add_comment(
    case_id: UUID,
    data: CommentCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    payload = data.model_dump(mode="json", exclude_none=True)
    if not data.photos:
        payload.pop("photos")  # Keep the idempotency hash of older text-only requests.
    record = await idem(db, user, request, payload)
    case = await get_case(db, case_id, user, write=True)
    if record.result_id:
        row = await db.get(Comment, record.result_id)
        return await comment_dto(db, row, user)
    require_open(case)
    if data.reply_to_id is not None:
        targets = await reply_targets(db, [data.reply_to_id], user)
        if data.reply_to_id not in targets or targets[data.reply_to_id][0].case_id != case.id:
            raise AppError(404, "reply_unavailable", "Исходный комментарий больше недоступен.")
        parent, _ = targets[data.reply_to_id]
        if parent.author_id == user.id:
            raise AppError(422, "reply_to_self", "Выберите комментарий другого участника.")
    state = public_policy({"body": data.body})
    photos = await run_in_threadpool(clean_photos, data.photos) if data.photos else []
    row = Comment(
        photos=photos or None,
        photo_count=len(photos),
        reply_to_id=data.reply_to_id,
        case_id=case.id,
        author_id=user.id,
        body=data.body,
        moderation_status=state,
        district_id=user.district_id,
    )
    db.add(row)
    await db.flush()
    record.result_id = row.id
    record.result_type = "comment"
    await notify_published_comment(db, case, row)
    return await comment_dto(db, row, user)


@router.delete("/comments/{comment_id}", response_model=OK)
async def delete_comment(
    comment_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    await lock_domain(db)
    row = await db.get(Comment, comment_id)
    if not row or row.author_id != user.id:
        raise AppError(404, "comment_not_found", "Комментарий недоступен.")
    row.deleted_at = utcnow()
    row.body = ""
    row.photos = None
    row.photo_count = 0
    row.version += 1
    return {"ok": True}


@router.put("/comments/{comment_id}/helpful", response_model=CommentDTO)
async def helpful_comment(
    comment_id: UUID,
    data: Version,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    row = await db.get(Comment, comment_id)
    if not row:
        raise AppError(404, "comment_not_found", "Комментарий недоступен.")
    case = await get_case(db, row.case_id, user, write=True, owner=True)
    if row.helpful_at:
        return await comment_dto(db, row, user)
    version(row, data.expected_version)
    if row.author_id == user.id:
        raise AppError(409, "self_award", "Нельзя отметить свой комментарий.")
    if row.deleted_at or row.moderation_status != "published" or await blocked(db, user.id, row.author_id):
        raise AppError(409, "comment_unavailable", "Комментарий недоступен для оценки.")
    row.helpful_at = utcnow()
    row.version += 1
    await award(
        db, row.author_id, case, "helpful_comment", 5, f"comment:{row.id}", district_id=row.district_id
    )
    return await comment_dto(db, row, user)


@router.post("/cases/{case_id}/hints", response_model=HintDTO)
async def add_hint(
    case_id: UUID,
    data: HintCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    case = await get_case(db, case_id, user, write=True)
    if record.result_id:
        return await hint_dto(db, await db.get(Hint, record.result_id), user)
    require_open(case)
    if user.id == case.owner_user_id:
        raise AppError(409, "own_case", "Нельзя отправить подсказку себе.")
    private_policy(data.body, data.own_contact_confirmed)
    row = Hint(
        case_id=case.id,
        helper_id=user.id,
        source=data.source,
        body=encrypt(data.body),
        district_id=user.district_id,
        case_district_id=case.district_id,
        is_local=case.district_id != case.city_id and user.district_id == case.district_id,
        is_cold=bool(case.published_at and utcnow() - case.published_at > timedelta(days=30)),
    )
    db.add(row)
    await db.flush()
    record.result_id = row.id
    record.result_type = "hint"
    await notify(
        db, case.owner_user_id, "hint", "Новая подсказка по вашему делу", f"hint:{row.id}", case.id, row.id
    )
    return await hint_dto(db, row, user)


@router.get("/cases/{case_id}/hints", response_model=Page[HintDTO])
async def hints(
    case_id: UUID,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await get_case(db, case_id, user, owner=True)
    excluded = await blocked_ids(db, user.id)
    stmt = (
        select(Hint)
        .join(User, User.id == Hint.helper_id)
        .where(Hint.case_id == case_id, User.status == "active", ~Hint.helper_id.in_(excluded))
    )
    rows, nxt, more = await page(db, Hint, stmt, limit, cursor, context_key(["hints", user.id, case_id]))
    items = await hint_summaries(db, rows, user)
    return envelope(await with_listing_previews(db, items, user), nxt, more)


@router.get("/me/hints", response_model=Page[HintDTO])
async def my_hints(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    stmt = (
        select(Hint)
        .join(Case, Case.id == Hint.case_id)
        .join(User, User.id == Case.owner_user_id)
        .where(Hint.helper_id == user.id, User.status == "active")
    )
    rows, nxt, more = await page(db, Hint, stmt, limit, cursor, context_key(["my_hints", user.id]))
    items = await hint_summaries(db, rows, user)
    return envelope(await with_listing_previews(db, items, user), nxt, more)


@router.get("/hints/{hint_id}", response_model=HintDTO)
async def hint_detail(
    hint_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    h, c = await get_hint(db, hint_id, user, for_update=True)
    if c.owner_user_id == user.id and h.delivery_state == "sent":
        h.delivery_state = "viewed"
        h.viewed_at = utcnow()
    (item,) = await with_listing_previews(db, [await hint_dto(db, h, user)], user)
    return item


@router.patch("/hints/{hint_id}", response_model=HintDTO)
async def edit_hint(
    hint_id: UUID,
    data: HintEdit,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    h, c = await get_hint(db, hint_id, user, for_update=True)
    if h.helper_id != user.id:
        raise AppError(404, "hint_not_found", "Подсказка недоступна.")
    version(h, data.expected_version)
    require_open(c)
    if h.review_status != "unreviewed" or h.removed_at:
        raise AppError(409, "hint_reviewed", "Оцененную подсказку нельзя изменить.")
    if await blocked(db, user.id, c.owner_user_id):
        raise AppError(409, "contact_closed", "Общение прекращено.")
    private_policy(data.body, data.own_contact_confirmed)
    h.body = encrypt(data.body)
    h.version += 1
    h.delivery_state = "sent"
    h.viewed_at = None
    return await hint_dto(db, h, user)


@router.put("/hints/{hint_id}/review", response_model=HintDTO)
async def review_hint(
    hint_id: UUID,
    data: HintReview,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    h, c = await get_hint(db, hint_id, user)
    if c.owner_user_id != user.id:
        raise AppError(404, "hint_not_found", "Подсказка недоступна.")
    if h.review_status == data.review:
        return await hint_dto(db, h, user)
    version(h, data.expected_version)
    if h.review_status != "unreviewed" or h.removed_at:
        raise AppError(409, "hint_reviewed", "Оценка уже сохранена.")
    if await blocked(db, user.id, h.helper_id):
        raise AppError(409, "contact_closed", "Общение прекращено.")
    h.review_status = data.review
    h.version += 1
    h.delivery_state = "viewed"
    h.viewed_at = h.viewed_at or utcnow()
    if data.review == "helpful":
        h.helpful_at = utcnow()
        await db.flush()
        await award(db, h.helper_id, c, "helpful_hint", 20, f"hint:{h.id}", hint=h)
    await notify(db, h.helper_id, "hint_reviewed", "Подсказка оценена", f"hint-review:{h.id}", c.id, h.id)
    return await hint_dto(db, h, user)


@router.post("/hints/{hint_id}/invitation", response_model=InvitationDTO)
async def invitation(
    hint_id: UUID,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, {})
    h, c = await get_hint(db, hint_id, user)
    if h.helper_id != user.id:
        raise AppError(404, "hint_not_found", "Подсказка недоступна.")
    require_open(c)
    if h.removed_at or await blocked(db, user.id, c.owner_user_id):
        raise AppError(409, "hint_unavailable", "Подсказка недоступна.")
    if record.encrypted_result:
        return json.loads(decrypt(record.encrypted_result))
    token = secrets.token_urlsafe(32)
    expires = utcnow() + timedelta(days=30)
    row = Invitation(case_id=c.id, hint_id=h.id, token_hash=token_hash(token), expires_at=expires)
    db.add(row)
    await db.flush()
    result = {
        "token": token,
        "url": str(settings.public_web_url).rstrip("/") + "/i/" + token,
        "expires_at": expires.isoformat(),
    }
    record.result_id = row.id
    record.result_type = "invitation"
    record.encrypted_result = encrypt(json.dumps(result))
    return result


@router.post("/invitations/resolve", response_model=InvitationDestination)
async def resolve_invite(
    data: InvitationResolve,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    row = await db.scalar(
        select(Invitation).where(
            Invitation.token_hash == token_hash(data.token),
            Invitation.expires_at > utcnow(),
            Invitation.revoked_at.is_(None),
        )
    )
    if not row:
        raise AppError(410, "invitation_expired", "Ссылка больше не действует.")
    c = await get_case(db, row.case_id, user)
    return {"case_id": c.id, "public_number": c.public_number, "token": data.token}


@router.post("/cases/{case_id}/check-answer", response_model=ProofDTO)
async def check_answer(
    case_id: UUID,
    data: Answer,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    c = await get_case(db, case_id, user, write=True)
    require_open(c)
    if c.owner_user_id == user.id:
        raise AppError(409, "own_case", "Нельзя откликаться на свое дело.")
    if not c.question or not c.answer_hmac:
        raise AppError(409, "no_question", "В этом деле нет проверочного вопроса.")
    if record.encrypted_result:
        result = json.loads(decrypt(record.encrypted_result))
        proof = await db.scalar(
            select(CheckProof).where(CheckProof.token_hash == token_hash(result["proof"]))
        )
        if (
            proof
            and proof.expires_at > utcnow()
            and not proof.consumed_at
            and proof.question_version == c.question_version
        ):
            return result
        raise AppError(409, "proof_expired", "Повторите проверку.")
    attempt = await db.get(CheckAttempt, (user.id, c.id))
    if not attempt:
        attempt = CheckAttempt(user_id=user.id, case_id=c.id, attempts=0, window_at=utcnow())
        db.add(attempt)
    if utcnow() - attempt.window_at > timedelta(hours=1):
        attempt.attempts = 0
        attempt.window_at = utcnow()
    if attempt.attempts >= 5:
        raise AppError(429, "answer_rate_limit", "Попробуйте позже.", headers={"Retry-After": "3600"})
    attempt.attempts += 1
    if not hmac.compare_digest(answer_hash(c.id, c.question_version, data.answer), c.answer_hmac):
        await db.commit()  # Failed guesses must survive the error response.
        raise AppError(422, "answer_incorrect", "Ответ не совпал.", {"answer": "Проверьте ответ."})
    token = secrets.token_urlsafe(32)
    expires = utcnow() + timedelta(minutes=5)
    proof = CheckProof(
        user_id=user.id,
        case_id=c.id,
        question_version=c.question_version,
        token_hash=token_hash(token),
        expires_at=expires,
    )
    db.add(proof)
    await db.flush()
    result = {"proof": token, "expires_at": expires.isoformat()}
    record.encrypted_result = encrypt(json.dumps(result))
    record.result_id = proof.id
    record.result_type = "proof"
    return result
