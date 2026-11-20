from .dto import CommentDTO, HintDTO, InvitationDTO, InvitationDestination, OK, Page, ProofDTO
import hmac
import json
import secrets
from datetime import timedelta
from uuid import UUID
from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import select, or_
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.config import settings
from app.core.errors import AppError
from app.core.security import encrypt, decrypt, token_hash, answer_hash
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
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
    hint_dto,
    idem,
    lock_domain,
    notify,
    notify_followers,
    page,
    private_policy,
    public_policy,
    require_open,
    user_brief,
    version,
)

router = APIRouter(tags=["discussion"])


async def comment_dto(db, c, user):
    case = await db.get(Case, c.case_id)
    anon = case.is_anonymous and c.author_id == case.owner_user_id
    author = None if anon else await user_brief(db, c.author_id)
    return {
        "id": c.id,
        "case_id": c.case_id,
        "author": author,
        "author_display_name": "Автор дела" if anon else (author or {}).get("username", "Удаленный аккаунт"),
        "body": c.body if not c.deleted_at else "Комментарий удален",
        "created_at": c.created_at,
        "helpful": c.helpful_at is not None,
        "is_mine": c.author_id == user.id,
        "version": c.version,
        "moderation_status": c.moderation_status,
    }


@router.get("/cases/{case_id}/comments", response_model=Page[CommentDTO])
async def comments(
    case_id: UUID,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await get_case(db, case_id, user)
    excluded = await blocked_ids(db, user.id)
    stmt = (
        select(Comment)
        .join(User, User.id == Comment.author_id)
        .where(
            Comment.case_id == case_id,
            User.status == "active",
            or_(Comment.moderation_status == "published", Comment.author_id == user.id),
            ~Comment.author_id.in_(excluded),
        )
    )
    rows, nxt, more = await page(
        db, Comment, stmt, limit, cursor, context_key(["comments", user.id, case_id])
    )
    return envelope([await comment_dto(db, c, user) for c in rows], nxt, more)


@router.post("/cases/{case_id}/comments", response_model=CommentDTO)
async def add_comment(
    case_id: UUID,
    data: CommentCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    case = await get_case(db, case_id, user, write=True)
    if record.result_id:
        row = await db.get(Comment, record.result_id)
        return await comment_dto(db, row, user)
    require_open(case)
    state = public_policy({"body": data.body})
    row = Comment(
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
    if user.id != case.owner_user_id:
        await notify(
            db, case.owner_user_id, "comment", "Новый комментарий", f"comment:{row.id}", case.id, row.id
        )
    if state == "published":
        day = utcnow().date().isoformat()
        await notify_followers(
            db,
            case,
            "comment_followed",
            "Обсуждение дела обновилось",
            f"follow-comment:{case.id}:{day}",
            user.id,
        )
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
        is_local=user.district_id == case.district_id,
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
    return envelope([await hint_dto(db, h, user) for h in rows], nxt, more)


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
    return envelope([await hint_dto(db, h, user) for h in rows], nxt, more)


@router.get("/hints/{hint_id}", response_model=HintDTO)
async def hint_detail(
    hint_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    h, c = await get_hint(db, hint_id, user)
    if c.owner_user_id == user.id and h.delivery_state == "sent":
        h.delivery_state = "viewed"
        h.viewed_at = utcnow()
    return await hint_dto(db, h, user)


@router.patch("/hints/{hint_id}", response_model=HintDTO)
async def edit_hint(
    hint_id: UUID,
    data: HintEdit,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    h, c = await get_hint(db, hint_id, user)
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
