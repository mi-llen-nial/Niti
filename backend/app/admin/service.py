"""Explicit staff permissions; private content is opened only with a report or assigned review."""

from datetime import timedelta
from uuid import uuid4
from zoneinfo import ZoneInfo

from sqlalchemy import delete, func, or_, select, update

from app.core.errors import AppError
from app.core.security import decrypt, encrypt
from app.db.base import utcnow
from app.modules.auth.models import User
from app.modules.auth.service import revoke_sessions
from app.modules.product import models as p
from app.modules.product import services as domain
from .models import Appeal, AuditEntry, CommunityTask, ModerationAction, Report

TARGETS = {
    "case": p.Case,
    "comment": p.Comment,
    "hint": p.Hint,
    "claim": p.Claim,
    "message": p.Message,
    "thanks": p.Thanks,
    "user": User,
    "ledger": p.Ledger,
    "resolution": p.Resolution,
}


def owner_of(kind, obj):
    return {
        "case": "owner_user_id",
        "comment": "author_id",
        "hint": "helper_id",
        "claim": "claimant_id",
        "message": "sender_id",
        "thanks": "from_user_id",
        "user": "id",
        "ledger": "user_id",
    }.get(kind)


async def report_target(db, user, kind, target_id):
    obj = await db.get(TARGETS[kind], target_id)
    if obj is None:
        raise AppError(404, "target_unavailable", "Объект недоступен")
    if kind == "case":
        await domain.get_case(db, obj.id, user)
    elif kind == "comment":
        await domain.get_case(db, obj.case_id, user)
        if obj.deleted_at or (obj.moderation_status != "published" and obj.author_id != user.id):
            raise AppError(404, "target_unavailable", "Объект недоступен")
        if await domain.blocked(db, user.id, obj.author_id):
            raise AppError(404, "target_unavailable", "Объект недоступен")
    elif kind == "hint":
        await domain.get_hint(db, obj.id, user)
    elif kind == "claim":
        await domain.get_claim(db, obj.id, user)
    elif kind == "message":
        await domain.get_chat(db, obj.chat_id, user)
        if obj.deleted_at:
            raise AppError(404, "target_unavailable", "Объект недоступен")
    elif kind == "thanks":
        await domain.get_accessible_thanks(db, obj.id, user)
    elif kind == "user":
        if obj.status != "active" or not obj.username or await domain.blocked(db, user.id, obj.id):
            raise AppError(404, "target_unavailable", "Объект недоступен")
    return obj, getattr(obj, owner_of(kind, obj))


def report_dto(row):
    return {
        key: getattr(row, key) for key in ("id", "target_type", "target_id", "reason", "status", "created_at")
    }


def action_dto(row):
    return {key: getattr(row, key) for key in ("id", "action", "reason", "created_at")}


async def case_stop(db, case, reason):
    await domain.invalidate_pending_claims(db, case, reason)
    claims = (await db.scalars(select(p.Claim).where(p.Claim.case_id == case.id))).all()
    for claim in claims:
        await domain.close_contact(db, case, claim, reason)
    resolution = await db.scalar(select(p.Resolution).where(p.Resolution.case_id == case.id))
    if resolution and resolution.status == "pending_confirmation":
        resolution.status = "cancelled"
        resolution.version += 1


async def correct_award(db, base, action, restore=False):
    total = await db.scalar(select(func.sum(p.Ledger.amount)).where(p.Ledger.award_id == base.award_id)) or 0
    expected = 0 if restore else base.amount
    if total != expected:
        raise AppError(409, "award_state_conflict", "Состояние начисления изменилось")
    await domain.adjust_award(db, base, action.id)


async def apply_action(
    db,
    staff,
    *,
    action_name,
    target_type,
    target_id,
    reason,
    request_key,
    expected_version=None,
    report_id=None,
    excerpt=None,
):
    await domain.lock_domain(db)
    previous = await db.scalar(
        select(ModerationAction).where(
            ModerationAction.actor_id == staff.id, ModerationAction.request_key == request_key
        )
    )
    if previous:
        if (previous.action, previous.target_type, previous.target_id, previous.reason) != (
            action_name,
            target_type,
            target_id,
            reason,
        ):
            raise AppError(409, "idempotency_conflict", "Запрос уже использован")
        return previous
    if target_type not in TARGETS:
        raise AppError(422, "invalid_target", "Неверный объект")
    obj = await db.get(TARGETS[target_type], target_id, populate_existing=True)
    if obj is None:
        raise AppError(404, "target_unavailable", "Объект недоступен")
    if not 3 <= len(reason.strip()) <= 500:
        raise AppError(422, "reason_required", "Укажите причину решения")
    domain.public_policy({"reason": reason})
    if hasattr(obj, "version"):
        domain.version(obj, expected_version)
    report = await db.get(Report, report_id) if report_id else None
    if report_id and (not report or report.target_type != target_type or report.target_id != target_id):
        raise AppError(409, "report_target_mismatch", "Жалоба относится к другому объекту")
    owner_attr = owner_of(target_type, obj)
    owner_id = getattr(obj, owner_attr) if owner_attr else None
    if target_type == "resolution":
        owner_id = (await db.get(p.Case, obj.case_id)).owner_user_id
    action = ModerationAction(
        id=uuid4(),
        actor_id=staff.id,
        affected_user_id=owner_id,
        report_id=report_id,
        action=action_name,
        target_type=target_type,
        target_id=target_id,
        reason=reason,
        request_key=request_key,
        changes={},
    )
    db.add(action)
    await db.flush()
    before = {}
    if action_name == "remove" and target_type in ("hint", "message", "claim"):
        if not report:
            raise AppError(422, "report_required", "Нужна связанная жалоба")
        if target_type == "hint":
            obj.removed_at = utcnow()
            obj.body = encrypt("")
        elif target_type == "message":
            chat = await db.get(p.Chat, obj.chat_id)
            chat.last_edit_seq += 1
            obj.edit_seq = chat.last_edit_seq
            obj.deleted_at = utcnow()
            obj.initial_body_hash = None
            obj.body = None
        else:
            obj.context = encrypt("")
            obj.status = "invalidated"
            obj.invalidation_reason = "moderation_removed"
            await domain.close_contact(db, await db.get(p.Case, obj.case_id), obj, "moderation_removed")
    elif action_name == "ban_author":
        if not report or owner_id == staff.id:
            raise AppError(422, "report_required", "Нужна жалоба на другого участника")
        subject = await db.get(User, owner_id)
        if subject.status in ("deleting", "deleted"):
            raise AppError(409, "account_unavailable", "Аккаунт недоступен")
        if subject.role in ("admin", "moderator") and staff.role != "admin":
            raise AppError(403, "admin_required", "Нужна роль администратора")
        before["status"] = subject.status
        subject.status = "banned"
        await revoke_sessions(db, subject.id)
        for chat in (
            await db.scalars(
                select(p.Chat).where(or_(p.Chat.owner_id == subject.id, p.Chat.claimant_id == subject.id))
            )
        ).all():
            await domain.close_contact(
                db,
                await db.get(p.Case, chat.case_id),
                await db.get(p.Claim, chat.claim_id),
                "account_banned",
                subject.id,
            )
    elif action_name in ("approve", "reject", "remove", "restore", "request_edit"):
        if target_type not in ("case", "comment", "thanks"):
            raise AppError(422, "invalid_action", "Действие не подходит объекту")
        before["moderation_status"] = obj.moderation_status
        if action_name == "approve" and obj.moderation_status != "pending_review":
            raise AppError(409, "review_state_changed", "Публикация уже обработана")
        obj.moderation_status = {
            "approve": "published",
            "restore": "published",
            "reject": "rejected",
            "remove": "removed",
            "request_edit": "rejected",
        }[action_name]
        if target_type == "case":
            creator = await db.get(User, obj.owner_user_id)
            if action_name in ("approve", "restore") and creator.status != "active":
                raise AppError(409, "owner_unavailable", "Аккаунт автора недоступен")
            if obj.moderation_status == "published" and obj.published_at is None:
                obj.published_at = utcnow()
                await domain.notify_district(db, obj)
            if obj.moderation_status in ("removed", "rejected"):
                if obj.moderation_status == "removed":
                    await case_stop(db, obj, "moderation_removed")
                else:
                    await domain.invalidate_pending_claims(db, obj, "moderation_rejected")
                    resolution = await db.scalar(select(p.Resolution).where(p.Resolution.case_id == obj.id))
                    if resolution and resolution.status == "pending_confirmation":
                        resolution.status = "cancelled"
                        resolution.version += 1
        elif target_type == "comment" and obj.moderation_status == "published" and before["moderation_status"] != "published":
            author = await db.get(User, obj.author_id)
            if author.status == "active":
                await domain.notify_published_comment(db, await db.get(p.Case, obj.case_id), obj)
    elif action_name in ("ban", "unban"):
        if target_type != "user" or obj.id == staff.id or obj.status in ("deleting", "deleted"):
            raise AppError(422, "invalid_action", "Нельзя изменить этот аккаунт")
        if obj.role in ("admin", "moderator") and staff.role != "admin":
            raise AppError(403, "admin_required", "Нужна роль администратора")
        before["status"] = obj.status
        obj.status = "banned" if action_name == "ban" else "active"
        await revoke_sessions(db, obj.id)
        if action_name == "ban":
            for chat in (
                await db.scalars(
                    select(p.Chat).where(or_(p.Chat.owner_id == obj.id, p.Chat.claimant_id == obj.id))
                )
            ).all():
                await domain.close_contact(
                    db,
                    await db.get(p.Case, chat.case_id),
                    await db.get(p.Claim, chat.claim_id),
                    "account_banned",
                    obj.id,
                )
    elif action_name == "close_case":
        if target_type != "case" or obj.lifecycle != "open":
            raise AppError(409, "case_not_open", "Дело уже закрыто")
        before["lifecycle"] = obj.lifecycle
        obj.lifecycle = "closed"
        await case_stop(db, obj, "staff_closed")
    elif action_name == "mark_complex":
        if target_type != "case":
            raise AppError(422, "invalid_action", "Нужно выбрать дело")
        before["is_complex"] = obj.is_complex
        obj.is_complex = not obj.is_complex
    elif action_name == "confirm_abuse":
        if target_type != "hint" or not report:
            raise AppError(422, "report_required", "Нужна жалоба на подсказку")
        before["review_status"] = obj.review_status
        obj.review_status = "confirmed_abuse"
        bases = (
            await db.scalars(
                select(p.Ledger).where(
                    p.Ledger.case_id == obj.case_id,
                    p.Ledger.user_id == obj.helper_id,
                    p.Ledger.entry_kind == "award",
                    p.Ledger.reason == "helpful_hint",
                    p.Ledger.source_event_id == f"hint:{obj.id}",
                )
            )
        ).all()
        for base in bases:
            if await db.scalar(select(func.sum(p.Ledger.amount)).where(p.Ledger.award_id == base.award_id)):
                await correct_award(db, base, action)
        await domain.update_badges(db, obj.helper_id)
    elif action_name == "penalty":
        if not report or target_type not in ("hint", "user"):
            raise AppError(422, "report_required", "Для штрафа нужна жалоба на нарушение")
        if target_type == "hint" and obj.review_status != "confirmed_abuse":
            raise AppError(409, "abuse_not_confirmed", "Сначала подтвердите нарушение")
        event = (
            f"penalty:{target_type}:{target_id}" if target_type == "hint" else f"penalty:report:{report.id}"
        )
        if await db.scalar(select(p.Ledger.id).where(p.Ledger.source_event_id == event)):
            raise AppError(409, "penalty_exists", "Штраф за это нарушение уже вынесен")
        recipient = await db.get(User, owner_id)
        now = utcnow()
        db.add(
            p.Ledger(
                user_id=owner_id,
                case_id=obj.case_id if target_type == "hint" else None,
                reason="abuse",
                amount=-50,
                source_event_id=event,
                district_id=recipient.district_id,
                effective_at=now,
                ranking_month=now.astimezone(ZoneInfo("Asia/Almaty")).strftime("%Y-%m"),
                moderation_action_id=action.id,
            )
        )
    elif action_name in ("reverse_award", "restore_award"):
        if target_type != "ledger" or obj.entry_kind != "award":
            raise AppError(422, "invalid_award", "Выберите исходное начисление")
        await correct_award(db, obj, action, restore=action_name == "restore_award")
    elif action_name in ("reverse_resolution", "restore_resolution"):
        if target_type != "resolution":
            raise AppError(422, "invalid_action", "Выберите результат")
        restore = action_name == "restore_resolution"
        if obj.status != ("reversed" if restore else "confirmed"):
            raise AppError(409, "resolution_state_changed", "Состояние результата изменилось")
        before["status"] = obj.status
        obj.status = "confirmed" if restore else "reversed"
        case = await db.get(p.Case, obj.case_id)
        case.lifecycle = "solved" if restore else "closed"
        case.version += 1
        bases = (
            await db.scalars(
                select(p.Ledger).where(
                    p.Ledger.case_id == obj.case_id,
                    p.Ledger.entry_kind == "award",
                    p.Ledger.reason.in_(("solve", "contact")),
                )
            )
        ).all()
        for base in bases:
            await correct_award(db, base, action, restore=restore)
    elif action_name == "community_review":
        if target_type != "case" or not excerpt or not 10 <= len(excerpt) <= 1500:
            raise AppError(422, "excerpt_required", "Введите безопасную выдержку")
        if domain.public_policy({"excerpt": excerpt}) != "published":
            raise AppError(422, "unsafe_excerpt", "Уберите чувствительные сведения")
        db.add(CommunityTask(case_id=obj.id, owner_id=obj.owner_user_id, excerpt=excerpt))
    elif action_name == "dismiss":
        if not report:
            raise AppError(422, "report_required", "Выберите жалобу")
    else:
        raise AppError(422, "invalid_action", "Неизвестное действие")
    if hasattr(obj, "version"):
        obj.version += 1
    action.changes = {"before": before}
    if report:
        report.status = "dismissed" if action_name == "dismiss" else "resolved_action_taken"
        report.resolved_at = utcnow()
        await domain.notify(
            db,
            report.reporter_id,
            "report_decision",
            "Жалоба рассмотрена",
            f"report-decision:{action.id}",
            entity_id=report.id,
        )
    if owner_id:
        await domain.notify(
            db, owner_id, "moderation", "Решение модерации", f"moderation:{action.id}", entity_id=action.id
        )
    await db.flush()
    return action


async def cleanup_moderation(db):
    now = utcnow()
    cutoff = now - timedelta(days=90)
    await db.execute(
        update(Report)
        .where(Report.resolved_at < cutoff, Report.details_cipher.is_not(None))
        .values(details_cipher=None)
    )
    await db.execute(
        update(Appeal)
        .where(Appeal.resolved_at < cutoff, Appeal.body_cipher.is_not(None))
        .values(body_cipher=None)
    )
    await db.execute(delete(AuditEntry).where(AuditEntry.created_at < now - timedelta(days=180)))


def private_text(kind, obj):
    if kind in ("hint", "message", "thanks"):
        return decrypt(obj.body) if obj.body else "Текст удален"
    if kind == "claim":
        return decrypt(obj.context) if obj.context else ""
    if kind == "case":
        return "\n".join((obj.story, obj.signs, obj.place_label, obj.occurred_label))
    if kind == "comment":
        return obj.body
    if kind == "user":
        return obj.username or "Профиль недоступен"
    return str(obj.id)
