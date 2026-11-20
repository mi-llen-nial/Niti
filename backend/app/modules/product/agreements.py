from .dto import ClaimDTO, Page, ResolutionDTO
from uuid import UUID
from datetime import timedelta
from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.errors import AppError
from app.core.security import encrypt, token_hash
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_user
from app.modules.auth.models import User
from .models import Case, Chat, CheckProof, Claim, Consent, ContactClosure, Hint, Invitation, Resolution
from .schemas import AcceptClaim, ClaimCreate, ConsentUpdate, ResolutionCreate, Version
from .services import (
    award,
    blocked,
    blocked_ids,
    claim_dto,
    close_contact,
    consent_states,
    context_key,
    envelope,
    get_case,
    get_claim,
    idem,
    invalidate_pending_claims,
    lock_domain,
    maybe_open_chat,
    notify,
    notify_followers,
    page,
    pair_key,
    private_policy,
    require_open,
    resolution_dto,
    version,
)

router = APIRouter(tags=["claims", "resolutions"])


@router.post("/cases/{case_id}/claims", response_model=ClaimDTO)
async def create_claim(
    case_id: UUID,
    data: ClaimCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    c = await get_case(db, case_id, user, write=True)
    if record.result_id:
        return await claim_dto(db, await db.get(Claim, record.result_id), user)
    require_open(c)
    if c.owner_user_id == user.id:
        raise AppError(409, "own_case", "Нельзя откликаться на свое дело.")
    if not data.desired_contact and c.category not in ("meeting", "old_friends"):
        raise AppError(422, "contact_required", "Выберите готовность к контакту.")
    if await db.get(ContactClosure, (c.id, pair_key(c.owner_user_id, user.id))):
        raise AppError(409, "contact_closed", "Общение по этому делу прекращено.")
    existing = await db.scalar(
        select(Claim).where(
            Claim.case_id == c.id, Claim.claimant_id == user.id, Claim.status.in_(["pending", "accepted"])
        )
    )
    if existing:
        if existing.status == "pending" and existing.expires_at <= utcnow():
            existing.status = "expired"
            existing.version += 1
            await db.flush()
        else:
            raise AppError(409, "claim_exists", "У вас уже есть отклик по этому делу.")
    private_policy(data.context)
    check_status = "not_configured"
    if c.question:
        proof = await db.scalar(
            select(CheckProof).where(CheckProof.token_hash == token_hash(data.proof or ""))
        )
        if (
            not proof
            or proof.user_id != user.id
            or proof.case_id != c.id
            or proof.question_version != c.question_version
            or proof.expires_at <= utcnow()
            or proof.consumed_at
        ):
            raise AppError(422, "proof_required", "Ответьте на проверочный вопрос.")
        proof.consumed_at = utcnow()
        check_status = "passed"
    attribution = None
    if data.invitation_token:
        invite = await db.scalar(
            select(Invitation).where(
                Invitation.token_hash == token_hash(data.invitation_token),
                Invitation.case_id == c.id,
                Invitation.expires_at > utcnow(),
                Invitation.revoked_at.is_(None),
            )
        )
        if not invite:
            raise AppError(410, "invitation_expired", "Ссылка больше не действует.")
        hint = await db.get(Hint, invite.hint_id)
        if hint and not hint.removed_at and hint.helper_id != user.id:
            attribution = hint.id
    row = Claim(
        case_id=c.id,
        claimant_id=user.id,
        question_version=c.question_version,
        check_status=check_status,
        context=encrypt(data.context),
        desired_contact=data.desired_contact,
        attribution_hint_id=attribution,
        expires_at=utcnow() + timedelta(days=7),
    )
    db.add(row)
    await db.flush()
    db.add(Consent(claim_id=row.id, side="owner", actor_id=c.owner_user_id, status="unknown"))
    db.add(
        Consent(
            claim_id=row.id,
            side="claimant",
            actor_id=user.id,
            status="granted" if data.desired_contact else "declined",
        )
    )
    if not data.desired_contact:
        db.add(ContactClosure(case_id=c.id, pair_key=pair_key(c.owner_user_id, user.id), reason="declined"))
    await db.flush()
    record.result_id = row.id
    record.result_type = "claim"
    await notify(db, c.owner_user_id, "claim", "Поступил отклик", f"claim:{row.id}", c.id, row.id)
    return await claim_dto(db, row, user)


@router.get("/cases/{case_id}/claims", response_model=Page[ClaimDTO])
async def case_claims(
    case_id: UUID,
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await get_case(db, case_id, user, owner=True)
    excluded = await blocked_ids(db, user.id)
    stmt = (
        select(Claim)
        .join(User, User.id == Claim.claimant_id)
        .where(Claim.case_id == case_id, User.status == "active", ~Claim.claimant_id.in_(excluded))
    )
    rows, nxt, more = await page(db, Claim, stmt, limit, cursor, context_key(["claims", case_id, user.id]))
    result = []
    for row in rows:
        row, _ = await get_claim(db, row.id, user)
        result.append(await claim_dto(db, row, user))
    return envelope(result, nxt, more)


@router.get("/me/claims", response_model=Page[ClaimDTO])
async def own_claims(
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    stmt = (
        select(Claim)
        .join(Case, Case.id == Claim.case_id)
        .join(User, User.id == Case.owner_user_id)
        .where(Claim.claimant_id == user.id, User.status.not_in(["deleting", "deleted"]))
    )
    rows, nxt, more = await page(db, Claim, stmt, limit, cursor, context_key(["my-claims", user.id]))
    return envelope(
        [await claim_dto(db, (await get_claim(db, r.id, user))[0], user) for r in rows], nxt, more
    )


@router.get("/claims/{claim_id}", response_model=ClaimDTO)
async def claim_detail(
    claim_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    row, _ = await get_claim(db, claim_id, user)
    return await claim_dto(db, row, user)


@router.post("/claims/{claim_id}/accept", response_model=ClaimDTO)
async def accept_claim(
    claim_id: UUID,
    data: AcceptClaim,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    row, c = await get_claim(db, claim_id, user)
    if c.owner_user_id != user.id:
        raise AppError(404, "claim_not_found", "Отклик недоступен.")
    if row.status == "accepted":
        if data.grant_contact:
            states = await consent_states(db, row)
            if states.get("owner") != "granted":
                raise AppError(409, "consent_required", "Подтвердите согласие отдельным действием.")
        return await claim_dto(db, row, user)
    version(row, data.expected_version)
    require_open(c)
    if row.status != "pending" or row.question_version != c.question_version:
        raise AppError(409, "claim_unavailable", "Отклик больше не доступен для принятия.")
    if await blocked(db, user.id, row.claimant_id):
        raise AppError(409, "contact_closed", "Общение прекращено.")
    if c.category != "witnesses" and await db.scalar(
        select(Claim.id).where(Claim.case_id == c.id, Claim.status == "accepted", Claim.id != row.id).limit(1)
    ):
        raise AppError(409, "accepted_claim_exists", "В этом деле уже принят другой отклик.")
    if data.grant_contact and not row.desired_contact:
        raise AppError(409, "contact_declined", "Участник не хочет контакта.")
    row.status = "accepted"
    row.version += 1
    if data.grant_contact:
        consent = await db.get(Consent, (row.id, "owner"))
        consent.status = "granted"
        consent.changed_at = utcnow()
    await db.flush()
    await maybe_open_chat(db, c, row)
    await notify(db, row.claimant_id, "claim_accepted", "Ваш отклик принят", f"accept:{row.id}", c.id, row.id)
    return await claim_dto(db, row, user)


async def terminate_claim(db, row, c, user, expected, status):
    if row.status == status:
        return await claim_dto(db, row, user)
    version(row, expected)
    if row.status not in ("pending", "accepted"):
        raise AppError(409, "claim_final", "Решение уже сохранено.")
    resolution = await db.scalar(
        select(Resolution).where(
            Resolution.case_id == c.id, Resolution.status == "confirmed", Resolution.claim_id == row.id
        )
    )
    if resolution:
        raise AppError(409, "result_confirmed", "Результат подтвержден. Можно прекратить общение.")
    row.status = status
    row.version += 1
    await close_contact(db, c, row, status, user.id)
    await notify(
        db,
        row.claimant_id if user.id == c.owner_user_id else c.owner_user_id,
        "claim_changed",
        "Статус отклика изменился",
        f"{status}:{row.id}",
        c.id,
        row.id,
    )
    return await claim_dto(db, row, user)


@router.post("/claims/{claim_id}/reject", response_model=ClaimDTO)
async def reject_claim(
    claim_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    row, c = await get_claim(db, claim_id, user)
    if c.owner_user_id != user.id:
        raise AppError(404, "claim_not_found", "Отклик недоступен.")
    return await terminate_claim(db, row, c, user, data.expected_version, "rejected")


@router.post("/claims/{claim_id}/withdraw", response_model=ClaimDTO)
async def withdraw_claim(
    claim_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    row, c = await get_claim(db, claim_id, user)
    if row.claimant_id != user.id:
        raise AppError(404, "claim_not_found", "Отклик недоступен.")
    return await terminate_claim(db, row, c, user, data.expected_version, "withdrawn")


@router.put("/claims/{claim_id}/consent", response_model=ClaimDTO)
async def consent(
    claim_id: UUID,
    data: ConsentUpdate,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await lock_domain(db)
    row, c = await get_claim(db, claim_id, user)
    side = "owner" if user.id == c.owner_user_id else "claimant"
    item = await db.get(Consent, (row.id, side))
    if item.status == data.status:
        return await claim_dto(db, row, user)
    version(row, data.expected_version)
    if data.status == "granted":
        require_open(c)
        if (
            row.status != "accepted"
            or item.status in ("declined", "revoked")
            or await db.get(ContactClosure, (c.id, pair_key(c.owner_user_id, row.claimant_id)))
        ):
            raise AppError(409, "contact_closed", "Контакт нельзя возобновить.")
        if await blocked(db, c.owner_user_id, row.claimant_id):
            raise AppError(409, "contact_closed", "Общение прекращено.")
    item.status = data.status
    item.changed_at = utcnow()
    row.version += 1
    if data.status != "granted":
        await close_contact(db, c, row, data.status, user.id)
    await db.flush()
    if data.status == "granted":
        await maybe_open_chat(db, c, row)
    return await claim_dto(db, row, user)


async def validate_resolution(db, c, row):
    owner = await db.get(User, c.owner_user_id)
    if not owner or owner.status != "active":
        raise AppError(409, "owner_unavailable", "Автор дела недоступен.")
    mapping = {
        "meeting": {"found_contact", "found_no_contact"},
        "old_friends": {"found_contact", "found_no_contact"},
        "witnesses": {"information_received"},
        "lost": {"item_returned" if c.lost_kind == "item" else "pet_returned"},
    }
    if row.outcome not in mapping[c.category]:
        raise AppError(422, "invalid_outcome", "Результат не соответствует категории.")
    if row.verification_kind == "author_reported":
        if row.claim_id or row.decisive_hint_id or row.helper_id:
            raise AppError(422, "external_attribution", "Внешний результат нельзя приписать участнику.")
        return None, None
    claim = await db.get(Claim, row.claim_id) if row.claim_id else None
    if claim:
        if (
            claim.case_id != c.id
            or claim.status != "accepted"
            or await blocked(db, c.owner_user_id, claim.claimant_id)
        ):
            raise AppError(409, "invalid_claim", "Нужен действующий принятый отклик.")
        claimant = await db.get(User, claim.claimant_id)
        if not claimant or claimant.status != "active":
            raise AppError(409, "invalid_claim", "Участник недоступен.")
    if c.category != "witnesses" and not claim:
        raise AppError(422, "claim_required", "Выберите принятый отклик.")
    if row.outcome == "found_contact":
        states = await consent_states(db, claim)
        chat = await db.scalar(select(Chat).where(Chat.claim_id == claim.id, Chat.status == "open"))
        if states.get("owner") != "granted" or states.get("claimant") != "granted" or not chat:
            raise AppError(409, "mutual_consent_required", "Нужны два согласия и открытый чат.")
    if row.outcome == "found_no_contact":
        states = await consent_states(db, claim)
        if claim.desired_contact or states.get("claimant") != "declined":
            raise AppError(409, "no_contact_required", "Участник не выбрал отказ от контакта.")
    hint = await db.get(Hint, row.decisive_hint_id) if row.decisive_hint_id else None
    if row.decisive_hint_id:
        if (
            not hint
            or hint.case_id != c.id
            or hint.review_status != "helpful"
            or hint.removed_at
            or hint.helper_id == c.owner_user_id
            or await blocked(db, c.owner_user_id, hint.helper_id)
        ):
            raise AppError(422, "invalid_attribution", "Выберите полезную подсказку по этому делу.")
        helper = await db.get(User, hint.helper_id)
        if not helper or helper.status != "active":
            raise AppError(422, "invalid_attribution", "Помощник недоступен.")
        if (
            claim
            and hint.helper_id == claim.claimant_id
            and (
                c.category in ("meeting", "old_friends")
                or c.category == "lost"
                and c.lost_direction == "found"
            )
        ):
            raise AppError(422, "self_identification_award", "Самоподтверждение не приносит награду.")
    return claim, hint


async def finalize_resolution(db, c, row):
    if row.status == "confirmed":
        return
    require_open(c)
    claim, hint = await validate_resolution(db, c, row)
    if not row.owner_confirmed:
        return
    if (
        c.category == "lost"
        and row.verification_kind == "participant_confirmed"
        and not row.participant_confirmed
    ):
        return
    row.status = "confirmed"
    row.confirmed_at = utcnow()
    row.helper_id = hint.helper_id if hint else None
    row.version += 1
    c.lifecycle = "solved"
    c.version += 1
    await invalidate_pending_claims(db, c, "case_solved")
    if hint:
        await award(db, hint.helper_id, c, "solve", 100, f"solve:{c.id}", hint=hint)
        if row.outcome == "found_contact" and row.verification_kind == "participant_confirmed":
            await award(db, hint.helper_id, c, "contact", 50, f"contact:{c.id}", hint=hint)
    await notify(
        db, c.owner_user_id, "case_solved", "Результат подтвержден", f"resolution:{row.id}", c.id, row.id
    )
    if claim:
        await notify(
            db,
            claim.claimant_id,
            "case_solved",
            "Результат подтвержден",
            f"resolution:{row.id}",
            c.id,
            row.id,
        )
    await notify_followers(db, c, "case_solved", "Дело завершено", f"resolution:{row.id}", c.owner_user_id)


@router.post("/cases/{case_id}/resolution", response_model=ResolutionDTO)
async def create_resolution(
    case_id: UUID,
    data: ResolutionCreate,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    record = await idem(db, user, request, data.model_dump(mode="json"))
    c = await get_case(db, case_id, user, write=True, owner=True)
    row = await db.scalar(select(Resolution).where(Resolution.case_id == c.id))
    if record.result_id and row:
        return resolution_dto(row)
    if row and row.status == "confirmed":
        if all(
            getattr(row, k) == getattr(data, k)
            for k in ("outcome", "verification_kind", "claim_id", "decisive_hint_id")
        ):
            return resolution_dto(row)
        raise AppError(409, "result_final", "Результат уже подтвержден.")
    version(c, data.expected_version)
    require_open(c)
    if row and row.status not in ("rejected", "cancelled"):
        raise AppError(409, "resolution_exists", "Предложение результата уже создано.")
    if not row:
        row = Resolution(case_id=c.id, version=1)
        db.add(row)
    else:
        row.history = list(row.history or []) + [
            {
                "version": row.version,
                "status": row.status,
                "outcome": row.outcome,
                "claim_id": str(row.claim_id) if row.claim_id else None,
                "decisive_hint_id": str(row.decisive_hint_id) if row.decisive_hint_id else None,
            }
        ]
        row.version += 1
    for key in ("outcome", "verification_kind", "claim_id", "decisive_hint_id"):
        setattr(row, key, getattr(data, key))
    row.owner_confirmed = True
    row.participant_confirmed = False
    row.helper_id = None
    row.status = "pending_confirmation"
    row.confirmed_at = None
    await validate_resolution(db, c, row)
    await db.flush()
    record.result_id = row.id
    record.result_type = "resolution"
    await finalize_resolution(db, c, row)
    if row.status == "pending_confirmation" and row.claim_id:
        claim = await db.get(Claim, row.claim_id)
        await notify(
            db,
            claim.claimant_id,
            "resolution_confirmation",
            "Подтвердите результат дела",
            f"proposal:{row.id}:{row.version}",
            c.id,
            row.id,
        )
    return resolution_dto(row)


async def get_resolution(db, id, user):
    row = await db.get(Resolution, id)
    c = await db.get(Case, row.case_id) if row else None
    claim = await db.get(Claim, row.claim_id) if row and row.claim_id else None
    if not row or not c or user.id not in (c.owner_user_id, claim.claimant_id if claim else None):
        raise AppError(404, "resolution_not_found", "Результат недоступен.")
    return row, c, claim


@router.get("/cases/{case_id}/resolution", response_model=ResolutionDTO)
async def resolution_detail(
    case_id: UUID, db: AsyncSession = Depends(get_db, scope="function"), user: User = Depends(current_user)
):
    id = await db.scalar(select(Resolution.id).where(Resolution.case_id == case_id))
    if not id:
        raise AppError(404, "resolution_not_found", "Результат еще не создан.")
    row, _, _ = await get_resolution(db, id, user)
    return resolution_dto(row)


@router.post("/resolutions/{resolution_id}/confirm", response_model=ResolutionDTO)
async def confirm_resolution(
    resolution_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    row, c, claim = await get_resolution(db, resolution_id, user)
    if row.status == "confirmed":
        return resolution_dto(row)
    version(row, data.expected_version)
    if row.status != "pending_confirmation":
        raise AppError(409, "resolution_final", "Предложение больше не действует.")
    if user.id == c.owner_user_id:
        row.owner_confirmed = True
    elif claim and user.id == claim.claimant_id:
        row.participant_confirmed = True
    await finalize_resolution(db, c, row)
    return resolution_dto(row)


@router.post("/resolutions/{resolution_id}/reject", response_model=ResolutionDTO)
async def reject_resolution(
    resolution_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    row, c, claim = await get_resolution(db, resolution_id, user)
    if not claim or user.id != claim.claimant_id:
        raise AppError(403, "participant_required", "Отказ доступен участнику передачи.")
    if row.status == "rejected":
        return resolution_dto(row)
    version(row, data.expected_version)
    if row.status != "pending_confirmation":
        raise AppError(409, "resolution_final", "Предложение больше не действует.")
    row.status = "rejected"
    row.version += 1
    await notify(
        db,
        c.owner_user_id,
        "resolution_rejected",
        "Участник не подтвердил результат",
        f"reject:{row.id}:{row.version}",
        c.id,
        row.id,
    )
    return resolution_dto(row)


@router.post("/resolutions/{resolution_id}/cancel", response_model=ResolutionDTO)
async def cancel_resolution(
    resolution_id: UUID,
    data: Version,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User = Depends(current_user),
):
    await idem(db, user, request, data.model_dump(mode="json"))
    await lock_domain(db)
    row, c, claim = await get_resolution(db, resolution_id, user)
    if user.id != c.owner_user_id:
        raise AppError(403, "owner_required", "Отмена доступна автору.")
    if row.status == "cancelled":
        return resolution_dto(row)
    version(row, data.expected_version)
    if row.status != "pending_confirmation":
        raise AppError(409, "resolution_final", "Предложение больше не действует.")
    row.status = "cancelled"
    row.version += 1
    return resolution_dto(row)
