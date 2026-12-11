import hmac
from datetime import timedelta
from pathlib import Path
from uuid import UUID, uuid4

from fastapi import APIRouter, Depends, Header, Query, Request
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse
from fastapi.templating import Jinja2Templates
from app.modules.product.photos import case_photos
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import settings
from app.core.errors import AppError
from app.core.security import decrypt, encrypt, opaque_token, token_hash
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_account, current_user, valid_session
from app.modules.auth.models import AuthSession, User, WorkerHeartbeat
from app.modules.auth.service import idempotency_key
from app.modules.product import models as p
from app.modules.product import services as domain
from . import service
from .deletion import start_deletion
from .models import (
    Appeal,
    AuditEntry,
    CommunityTask,
    CommunityVote,
    DeletionJob,
    ModerationAction,
    Report,
    StaffSession,
)
from .schemas import (
    AppealInput,
    DeletionInput,
    ReportInput,
    VoteInput,
    Page,
    ReportOut,
    OwnReportOut,
    ActionOut,
    AppealCreated,
    AppealOut,
    DeletionReceipt,
    DeletionState,
    ReviewTaskOut,
    Ok,
)

router = APIRouter()
templates = Jinja2Templates(directory=str(Path(__file__).parent / "templates"))


@router.post("/v1/reports", response_model=ReportOut, status_code=201)
async def create_report(
    data: ReportInput,
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(default=None, alias="Idempotency-Key"),
):
    key = idempotency_key(key)
    await domain.lock_domain(db)
    fingerprint = domain.context_key(data.model_dump())
    existing = await db.scalar(select(Report).where(Report.reporter_id == user.id, Report.request_key == key))
    if existing:
        if existing.request_hash != fingerprint:
            raise AppError(409, "idempotency_conflict", "Запрос уже использован")
        return service.report_dto(existing)
    _, owner = await service.report_target(db, user, data.target_type, data.target_id)
    row = Report(
        reporter_id=user.id,
        target_type=data.target_type,
        target_id=data.target_id,
        target_owner_id=owner,
        reason=data.reason,
        details_cipher=encrypt(data.details),
        request_key=key,
        request_hash=fingerprint,
    )
    db.add(row)
    await db.flush()
    return service.report_dto(row)


@router.get("/v1/me/reports", response_model=Page[OwnReportOut])
async def my_reports(
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
):
    rows, next_cursor, more = await domain.page(
        db, Report, select(Report).where(Report.reporter_id == user.id), limit, cursor, f"reports:{user.id}"
    )
    items = [{**service.report_dto(row), "details": decrypt(row.details_cipher) if row.details_cipher else None} for row in rows]
    return domain.envelope(items, next_cursor, more)


@router.get("/v1/me/moderation-actions", response_model=Page[ActionOut])
async def my_decisions(
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
):
    rows, next_cursor, more = await domain.page(
        db,
        ModerationAction,
        select(ModerationAction).where(ModerationAction.affected_user_id == user.id),
        limit,
        cursor,
        f"decisions:{user.id}",
    )
    return domain.envelope([service.action_dto(row) for row in rows], next_cursor, more)


@router.post("/v1/moderation-actions/{action_id}/appeals", response_model=AppealCreated, status_code=201)
async def appeal(
    action_id: UUID,
    data: AppealInput,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await domain.lock_domain(db)
    action = await db.get(ModerationAction, action_id)
    if not action or action.affected_user_id != user.id:
        raise AppError(404, "decision_unavailable", "Решение недоступно")
    row = await db.scalar(
        select(Appeal).where(Appeal.user_id == user.id, Appeal.moderation_action_id == action_id)
    )
    if row is None:
        row = Appeal(user_id=user.id, moderation_action_id=action_id, body_cipher=encrypt(data.body))
        db.add(row)
        await db.flush()
    return {"id": row.id, "status": row.status, "created_at": row.created_at}


@router.get("/v1/me/appeals", response_model=Page[AppealOut])
async def my_appeals(
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
):
    rows, next_cursor, more = await domain.page(
        db, Appeal, select(Appeal).where(Appeal.user_id == user.id), limit, cursor, f"appeals:{user.id}"
    )
    return domain.envelope(
        [
            {
                "id": x.id,
                "moderation_action_id": x.moderation_action_id,
                "body": decrypt(x.body_cipher) if x.body_cipher else None,
                "status": x.status,
                "decision": x.decision,
                "created_at": x.created_at,
            }
            for x in rows
        ],
        next_cursor,
        more,
    )


@router.delete("/v1/me", response_model=DeletionReceipt)
async def delete_account(
    data: DeletionInput,
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    return await start_deletion(db, user, request.state.auth_session, data.reauth_proof)


@router.get("/v1/me/deletion-status", response_model=DeletionState)
async def deletion_status(receipt: str, db: AsyncSession = Depends(get_db, scope="function")):
    if len(receipt) > 200:
        raise AppError(404, "receipt_not_found", "Запрос недоступен")
    row = await db.scalar(
        select(DeletionJob).where(
            DeletionJob.receipt_hash == token_hash(receipt),
            DeletionJob.requested_at > utcnow() - timedelta(days=30),
        )
    )
    if not row:
        raise AppError(404, "receipt_not_found", "Запрос недоступен")
    return {"status": row.status, "progress": row.progress, "completed_at": row.completed_at}


async def community_eligible(db, user, task):
    stats = await domain.profile_stats(db, user)
    if stats["confirmed_solved_count"] < 40:
        raise AppError(403, "rank_required", "Доступно со звания Инспектор")
    owner = await db.get(User, task.owner_id)
    case = await db.get(p.Case, task.case_id)
    if (
        not owner
        or owner.status != "active"
        or not case
        or case.moderation_status not in ("published", "pending_review")
    ):
        return False
    if task.owner_id == user.id or await domain.blocked(db, task.owner_id, user.id):
        return False
    involved = bool(
        await db.scalar(
            select(p.Hint.id).where(p.Hint.case_id == task.case_id, p.Hint.helper_id == user.id).limit(1)
        )
    )
    involved |= bool(
        await db.scalar(
            select(p.Claim.id).where(p.Claim.case_id == task.case_id, p.Claim.claimant_id == user.id).limit(1)
        )
    )
    involved |= bool(
        await db.scalar(
            select(p.Comment.id)
            .where(p.Comment.case_id == task.case_id, p.Comment.author_id == user.id)
            .limit(1)
        )
    )
    involved |= bool(
        await db.scalar(
            select(Report.id)
            .where(
                Report.target_type == "case", Report.target_id == task.case_id, Report.reporter_id == user.id
            )
            .limit(1)
        )
    )
    return not involved


@router.get("/v1/community-reviews", response_model=Page[ReviewTaskOut])
async def community_reviews(
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
    cursor: str | None = None,
    limit: int = Query(20, ge=1, le=50),
):
    if (await domain.profile_stats(db, user))["confirmed_solved_count"] < 40:
        raise AppError(403, "rank_required", "Доступно со звания Инспектор")
    excluded = await domain.blocked_ids(db, user.id)
    stmt = select(CommunityTask).where(
        CommunityTask.status == "open",
        CommunityTask.owner_id != user.id,
        CommunityTask.owner_id.not_in(excluded),
        select(User.id).where(User.id == CommunityTask.owner_id, User.status == "active").exists(),
        select(p.Case.id)
        .where(
            p.Case.id == CommunityTask.case_id, p.Case.moderation_status.in_(("published", "pending_review"))
        )
        .exists(),
        ~select(CommunityVote.task_id)
        .where(CommunityVote.task_id == CommunityTask.id, CommunityVote.user_id == user.id)
        .exists(),
        ~select(p.Hint.id)
        .where(p.Hint.case_id == CommunityTask.case_id, p.Hint.helper_id == user.id)
        .exists(),
        ~select(p.Claim.id)
        .where(p.Claim.case_id == CommunityTask.case_id, p.Claim.claimant_id == user.id)
        .exists(),
        ~select(p.Comment.id)
        .where(p.Comment.case_id == CommunityTask.case_id, p.Comment.author_id == user.id)
        .exists(),
        ~select(Report.id)
        .where(
            Report.target_type == "case",
            Report.target_id == CommunityTask.case_id,
            Report.reporter_id == user.id,
        )
        .exists(),
    )
    rows, next_cursor, more = await domain.page(
        db, CommunityTask, stmt, limit, cursor, f"community:{user.id}"
    )
    return domain.envelope([{"id": row.id, "excerpt": row.excerpt} for row in rows], next_cursor, more)


@router.put("/v1/community-reviews/{task_id}/vote", response_model=Ok)
async def community_vote(
    task_id: UUID,
    data: VoteInput,
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await domain.lock_domain(db)
    task = await db.get(CommunityTask, task_id)
    if not task or task.status != "open" or not await community_eligible(db, user, task):
        raise AppError(404, "task_unavailable", "Задание недоступно")
    old = await db.get(CommunityVote, (task_id, user.id))
    if old and old.vote != data.vote:
        raise AppError(409, "vote_exists", "Голос уже учтен")
    if old is None:
        db.add(CommunityVote(task_id=task_id, user_id=user.id, vote=data.vote))
    return {"ok": True}


@router.get("/admin/login", response_class=HTMLResponse)
async def staff_login(request: Request):
    return templates.TemplateResponse(request=request, name="login.html", context={})


def can_publish(user: User) -> bool:
    return user.role == "admin" or str(user.id) == settings.publisher_user_id


@router.post("/admin/session")
async def staff_session(
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    if user.status != "active" or (user.role != "moderator" and not can_publish(user)):
        raise AppError(403, "staff_required", "Доступ только для сотрудников")
    token, csrf = opaque_token(), opaque_token()
    db.add(
        StaffSession(
            user_id=user.id,
            auth_session_id=request.state.auth_session.id,
            token_hash=token_hash(token),
            csrf_hash=token_hash(csrf),
            expires_at=utcnow() + timedelta(hours=2),
        )
    )
    response = JSONResponse({"ok": True})
    secure = settings.app_env in ("staging", "production")
    response.set_cookie(
        "findudu_staff", token, max_age=7200, httponly=True, secure=secure, samesite="strict", path="/admin"
    )
    response.set_cookie(
        "findudu_csrf", csrf, max_age=7200, httponly=True, secure=secure, samesite="strict", path="/admin"
    )
    response.headers["Cache-Control"] = "no-store"
    return response


async def operator_identity(request: Request, db: AsyncSession = Depends(get_db, scope="function")):
    token = request.cookies.get("findudu_staff")
    row = (
        await db.scalar(select(StaffSession).where(StaffSession.token_hash == token_hash(token)))
        if token
        else None
    )
    user = await db.get(User, row.user_id) if row else None
    auth = await db.get(AuthSession, row.auth_session_id) if row else None
    if (
        not row
        or row.expires_at <= utcnow()
        or not valid_session(auth, user)
        or user.status != "active"
        or (user.role != "moderator" and not can_publish(user))
    ):
        raise AppError(401, "staff_session_required", "Войдите через /admin/login")
    request.state.staff_session = row
    return user


async def staff_identity(user: User = Depends(operator_identity)):
    if user.role not in ("moderator", "admin"):
        raise AppError(403, "staff_required", "Доступ только для сотрудников модерации")
    return user


async def publisher_identity(user: User = Depends(operator_identity)):
    if not can_publish(user):
        raise AppError(403, "publisher_required", "Нет доступа к публикации")
    return user


async def csrf_form(request):
    form = await request.form()
    token = str(form.get("csrf", ""))
    if not token or not hmac.compare_digest(token_hash(token), request.state.staff_session.csrf_hash):
        raise AppError(403, "csrf_failed", "Обновите страницу и повторите действие")
    return form


def render(request, name, **context):
    response = templates.TemplateResponse(
        request=request,
        name=name,
        context={"csrf": request.cookies.get("findudu_csrf", ""), "operation_id": str(uuid4()), **context},
    )
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Frame-Options"] = "DENY"
    return response


@router.get("/admin", response_class=HTMLResponse)
async def staff_queue(
    request: Request,
    staff: User = Depends(operator_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
    report_status: str = Query("active", pattern="^(active|open|in_review|resolved_action_taken|dismissed)$"),
    target_type: str = Query("all", pattern="^(all|case|comment|hint|claim|message|thanks|user)$"),
):
    if staff.role not in ("moderator", "admin"):
        return RedirectResponse("/admin/announcements", status_code=303)
    report_query = select(Report)
    if report_status == "active":
        report_query = report_query.where(Report.status.in_(("open", "in_review")))
    else:
        report_query = report_query.where(Report.status == report_status)
    if target_type != "all":
        report_query = report_query.where(Report.target_type == target_type)
    reports = (await db.scalars(report_query.order_by(Report.created_at).limit(100))).all()
    pending = []
    for kind, model in [("case", p.Case), ("comment", p.Comment), ("thanks", p.Thanks)]:
        pending.extend(
            (kind, x)
            for x in (
                await db.scalars(select(model).where(model.moderation_status == "pending_review").limit(50))
            ).all()
        )
    appeals = (
        await db.scalars(select(Appeal).where(Appeal.status == "open").order_by(Appeal.created_at).limit(50))
    ).all()
    heartbeat = (await db.scalars(select(WorkerHeartbeat))).all()
    return render(
        request,
        "queue.html",
        staff=staff,
        can_publish=can_publish(staff),
        reports=reports,
        pending=pending,
        appeals=appeals,
        heartbeat=heartbeat,
        report_status=report_status,
        target_type=target_type,
    )


@router.get("/admin/reports/{report_id}", response_class=HTMLResponse)
async def staff_report(
    report_id: UUID,
    request: Request,
    staff: User = Depends(staff_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    row = await db.get(Report, report_id)
    if not row:
        raise AppError(404, "report_not_found", "Жалоба недоступна")
    obj = await db.get(service.TARGETS[row.target_type], row.target_id)
    db.add(
        AuditEntry(
            actor_id=staff.id,
            action="view_report_context",
            target_type=row.target_type,
            target_id=row.target_id,
            report_id=row.id,
        )
    )
    if row.status == "open":
        row.status = "in_review"
    return render(
        request,
        "detail.html",
        report=row,
        photos=await case_photos(db, obj) if row.target_type == "case" else [],
        obj=obj,
        kind=row.target_type,
        target_id=row.target_id,
        text=service.private_text(row.target_type, obj) if obj else "Текст удален",
        details=decrypt(row.details_cipher) if row.details_cipher else "",
        actions=actions_for(row.target_type, report=True),
    )


def actions_for(kind, report=False):
    mapping = {
        "case": [
            ("approve", "Опубликовать"),
            ("reject", "Отклонить"),
            ("remove", "Скрыть"),
            ("restore", "Восстановить"),
            ("request_edit", "Запросить исправление"),
            ("close_case", "Закрыть дело"),
            ("mark_complex", "Сложное дело"),
            ("community_review", "Запросить мнение сообщества"),
        ],
        "comment": [
            ("approve", "Опубликовать"),
            ("reject", "Отклонить"),
            ("request_edit", "Запросить исправление"),
            ("remove", "Скрыть"),
            ("restore", "Восстановить"),
        ],
        "thanks": [("approve", "Разрешить публикацию"), ("reject", "Отклонить"), ("remove", "Скрыть")],
        "hint": [("confirm_abuse", "Подтвердить нарушение"), ("penalty", "Штраф −50")],
        "user": [("ban", "Заблокировать"), ("unban", "Снять блокировку"), ("penalty", "Штраф −50")],
        "ledger": [("reverse_award", "Отменить начисление"), ("restore_award", "Восстановить начисление")],
        "resolution": [
            ("reverse_resolution", "Отменить результат"),
            ("restore_resolution", "Восстановить результат"),
        ],
    }
    if report and kind in ("hint", "message", "claim", "comment", "case", "thanks"):
        choices = mapping.get(kind, [])
        if kind in ("hint", "message", "claim"):
            choices = choices + [("remove", "Удалить текст")]
        mapping[kind] = choices + [("ban_author", "Заблокировать автора нарушения")]
    return mapping.get(kind, []) + ([("dismiss", "Отклонить жалобу")] if report else [])


@router.get("/admin/review/{kind}/{target_id}", response_class=HTMLResponse)
async def review_public(
    kind: str,
    target_id: UUID,
    request: Request,
    staff: User = Depends(staff_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    if kind not in ("case", "comment", "thanks", "ledger", "resolution"):
        raise AppError(404, "review_unavailable", "Проверка недоступна")
    obj = await db.get(service.TARGETS[kind], target_id)
    if not obj or (kind == "thanks" and obj.moderation_status != "pending_review"):
        raise AppError(404, "review_unavailable", "Проверка недоступна")
    db.add(
        AuditEntry(actor_id=staff.id, action="view_assigned_review", target_type=kind, target_id=target_id)
    )
    return render(
        request,
        "detail.html",
        report=None,
        photos=await case_photos(db, obj) if kind == "case" else [],
        obj=obj,
        kind=kind,
        target_id=target_id,
        text=service.private_text(kind, obj),
        details="",
        actions=actions_for(kind),
    )


@router.post("/admin/actions")
async def staff_action(
    request: Request,
    staff: User = Depends(staff_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    form = await csrf_form(request)
    try:
        target_id = UUID(str(form["target_id"]))
        report_id = UUID(str(form["report_id"])) if form.get("report_id") else None
        expected = int(str(form["version"])) if form.get("version") else None
        await service.apply_action(
            db,
            staff,
            action_name=str(form["action"]),
            target_type=str(form["target_type"]),
            target_id=target_id,
            reason=str(form["reason"]),
            request_key=str(form["operation_id"]),
            expected_version=expected,
            report_id=report_id,
            excerpt=str(form.get("excerpt", "")),
        )
    except (ValueError, KeyError):
        raise AppError(422, "invalid_form", "Проверьте поля формы") from None
    return RedirectResponse("/admin", status_code=303)


@router.get("/admin/appeals/{appeal_id}", response_class=HTMLResponse)
async def staff_appeal(
    appeal_id: UUID,
    request: Request,
    staff: User = Depends(staff_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    row = await db.get(Appeal, appeal_id)
    if not row:
        raise AppError(404, "appeal_not_found", "Апелляция недоступна")
    action = await db.get(ModerationAction, row.moderation_action_id)
    db.add(AuditEntry(actor_id=staff.id, action="view_appeal", target_type="appeal", target_id=row.id))
    return render(
        request,
        "appeal.html",
        appeal=row,
        action=action,
        text=decrypt(row.body_cipher) if row.body_cipher else "Текст удален",
    )


@router.post("/admin/appeals/{appeal_id}")
async def decide_appeal(
    appeal_id: UUID,
    request: Request,
    staff: User = Depends(staff_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    form = await csrf_form(request)
    await domain.lock_domain(db)
    row = await db.get(Appeal, appeal_id)
    if not row:
        raise AppError(404, "appeal_not_found", "Апелляция недоступна")
    if row.status != "open":
        return RedirectResponse("/admin", status_code=303)
    decision = str(form.get("decision", "")).strip()
    if not 3 <= len(decision) <= 500:
        raise AppError(422, "decision_required", "Укажите решение")
    domain.public_policy({"decision": decision})
    outcome = form.get("outcome")
    if outcome not in ("uphold", "overturn"):
        raise AppError(422, "invalid_outcome", "Выберите решение по апелляции")
    if outcome == "overturn":
        original = await db.get(ModerationAction, row.moderation_action_id)
        operation_id = form.get("operation_id")
        if not isinstance(operation_id, str) or not operation_id.strip():
            raise AppError(422, "invalid_form", "Обновите страницу и повторите действие")
        inverse = {
            "ban": "unban",
            "remove": "restore",
            "reject": "restore",
            "request_edit": "restore",
            "reverse_award": "restore_award",
            "restore_award": "reverse_award",
            "reverse_resolution": "restore_resolution",
            "restore_resolution": "reverse_resolution",
        }
        if original.action == "ban_author":
            await service.apply_action(
                db,
                staff,
                action_name="unban",
                target_type="user",
                target_id=original.affected_user_id,
                reason=decision,
                request_key=operation_id,
            )
        elif original.action == "penalty":
            base = await db.scalar(
                select(p.Ledger).where(
                    p.Ledger.moderation_action_id == original.id, p.Ledger.entry_kind == "award"
                )
            )
            if not base:
                raise AppError(409, "award_unavailable", "Начисление недоступно")
            await service.apply_action(
                db,
                staff,
                action_name="reverse_award",
                target_type="ledger",
                target_id=base.id,
                reason=decision,
                request_key=operation_id,
            )
        elif original.action == "confirm_abuse":
            hint = await db.get(p.Hint, original.target_id)
            hint.review_status = original.changes.get("before", {}).get("review_status", "unreviewed")
            hint.version += 1
            action = ModerationAction(
                id=uuid4(),
                actor_id=staff.id,
                affected_user_id=hint.helper_id,
                action="restore_hint_review",
                target_type="hint",
                target_id=hint.id,
                reason=decision,
                request_key=operation_id,
                changes={},
            )
            db.add(action)
            for adjustment in (
                await db.scalars(select(p.Ledger).where(p.Ledger.moderation_action_id == original.id))
            ).all():
                base = await db.scalar(
                    select(p.Ledger).where(
                        p.Ledger.award_id == adjustment.award_id, p.Ledger.entry_kind == "award"
                    )
                )
                await service.correct_award(db, base, action, restore=True)
            await domain.update_badges(db, hint.helper_id)
        elif original.action in inverse:
            target = await db.get(service.TARGETS[original.target_type], original.target_id)
            await service.apply_action(
                db,
                staff,
                action_name=inverse[original.action],
                target_type=original.target_type,
                target_id=original.target_id,
                reason=decision,
                request_key=operation_id,
                expected_version=getattr(target, "version", None),
            )
        else:
            raise AppError(
                409, "manual_correction_required", "Сначала исправьте связанный результат через его карточку"
            )
        row.status = "overturned"
    else:
        row.status = "upheld"
    row.decision = decision
    row.resolved_at = utcnow()
    await domain.notify(
        db, row.user_id, "appeal_decision", "Апелляция рассмотрена", f"appeal:{row.id}", entity_id=row.id
    )
    return RedirectResponse("/admin", status_code=303)


@router.post("/admin/logout")
async def staff_logout(
    request: Request,
    staff: User = Depends(operator_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await csrf_form(request)
    await db.delete(request.state.staff_session)
    response = RedirectResponse("/admin/login", status_code=303)
    response.delete_cookie("findudu_staff", path="/admin")
    response.delete_cookie("findudu_csrf", path="/admin")
    return response


@router.get("/admin/audit", response_class=HTMLResponse)
async def audit(
    request: Request,
    staff: User = Depends(staff_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    rows = (await db.scalars(select(AuditEntry).order_by(AuditEntry.created_at.desc()).limit(100))).all()
    actions = (
        await db.scalars(select(ModerationAction).order_by(ModerationAction.created_at.desc()).limit(100))
    ).all()
    return render(request, "audit.html", rows=rows, actions=actions)


@router.get("/support", response_class=HTMLResponse)
async def support(request: Request):
    return render(
        request,
        "support.html",
        support=settings.support_email,
        operator_name=settings.legal_operator_name,
        operator_address=settings.legal_operator_address,
    )


@router.get("/terms", response_class=HTMLResponse)
async def terms(request: Request):
    return render(
        request,
        "legal.html",
        kind="terms",
        support=settings.support_email,
        version=settings.terms_version,
        operator_name=settings.legal_operator_name,
        operator_address=settings.legal_operator_address,
    )


@router.get("/privacy", response_class=HTMLResponse)
async def privacy(request: Request):
    return render(
        request,
        "legal.html",
        kind="privacy",
        support=settings.support_email,
        version=settings.terms_version,
        operator_name=settings.legal_operator_name,
        operator_address=settings.legal_operator_address,
        email_service={"resend": "Resend", "brevo": "Brevo"}.get(settings.email_provider),
    )


@router.get("/c/{number}", response_class=HTMLResponse)
async def case_preview(
    number: int, request: Request, comment: UUID | None = None, db: AsyncSession = Depends(get_db, scope="function"),
):
    case = await db.scalar(select(p.Case).where(p.Case.public_number == number))
    if not case:
        raise AppError(404, "case_not_found", "Дело недоступно")
    await domain.get_case(db, case.id, None)
    return render(
        request,
        "preview.html",
        case=case,
        number=number,
        app_store_url=settings.app_store_url,
        native_url=f"findudu://case/{case.id}" + (f"?comment={comment}" if comment else ""),
        support=settings.support_email,
    )


@router.get("/i/{token}", response_class=HTMLResponse)
async def invitation_preview(
    token: str, request: Request, db: AsyncSession = Depends(get_db, scope="function")
):
    row = (
        await db.scalar(select(p.Invitation).where(p.Invitation.token_hash == token_hash(token)))
        if len(token) <= 200
        else None
    )
    if not row:
        raise AppError(404, "invitation_not_found", "Ссылка недоступна")
    case = await domain.get_case(db, row.case_id, None)
    valid = row.revoked_at is None and row.expires_at > utcnow()
    response = render(
        request,
        "preview.html",
        case=case,
        number=case.public_number,
        app_store_url=settings.app_store_url,
        native_url=f"findudu://invite/{token}" if valid else f"findudu://case/{case.id}",
        expired=not valid,
        support=settings.support_email,
    )
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    response.headers["Referrer-Policy"] = "no-referrer"
    return response


@router.get("/.well-known/apple-app-site-association")
async def aasa():
    identifier = settings.ios_application_identifier
    details = [{"appIDs": [identifier], "components": [{"/": "/c/*"}, {"/": "/i/*"}]}] if identifier else []
    return {"applinks": {"details": details}}
