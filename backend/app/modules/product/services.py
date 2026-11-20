"""Domain policies shared by HTTP handlers, staff actions and jobs."""

import base64
import hashlib
import hmac
import json
import math
import re
import unicodedata
from datetime import datetime, timedelta
from decimal import Decimal, ROUND_HALF_UP
from uuid import UUID, uuid4
from zoneinfo import ZoneInfo

from sqlalchemy import and_, or_, select, func, text
from sqlalchemy.dialects.postgresql import insert

from app.core.config import settings
from app.core.errors import AppError
from app.core.security import decrypt
from app.db.base import utcnow
from app.modules.auth.models import User, District
from .models import (
    Badge,
    Block,
    Case,
    Chat,
    Claim,
    Comment,
    Consent,
    ContactClosure,
    Follow,
    Hint,
    Ledger,
    Message,
    MonthlyTitle,
    Notification,
    ProductIdempotency,
    Resolution,
    Thanks,
)

DOMAIN_LOCK_ID = 413004301
RANKS = [
    ("witness", "Очевидец", 0),
    ("tracker", "Следопыт", 1),
    ("sleuth", "Сыщик", 5),
    ("detective", "Детектив", 15),
    ("inspector", "Инспектор", 40),
    ("legend", "Легенда Niti", 100),
]
BADGES = {
    "first_hint": "Первая подсказка",
    "first_solve": "Первое раскрытие",
    "district_expert": "Знаток района",
    "cold_case": "Холодное дело",
}


async def lock_domain(db):
    # Short database-only transactions; conservative serial ordering in the first release.
    await db.execute(text("SELECT pg_advisory_xact_lock(:key)"), {"key": DOMAIN_LOCK_ID})


async def lock_users(db, *user_ids):
    await lock_domain(db)
    ids = sorted(set(user_ids), key=str)
    if ids:
        await db.execute(select(User).where(User.id.in_(ids)).order_by(User.id).with_for_update())


async def blocked(db, a, b):
    if a == b:
        return False
    return bool(
        await db.scalar(
            select(Block.id)
            .where(
                or_(
                    and_(Block.blocker_id == a, Block.blocked_id == b),
                    and_(Block.blocker_id == b, Block.blocked_id == a),
                )
            )
            .limit(1)
        )
    )


async def blocked_ids(db, user_id):
    rows = (
        await db.execute(
            select(Block.blocker_id, Block.blocked_id).where(
                or_(Block.blocker_id == user_id, Block.blocked_id == user_id)
            )
        )
    ).all()
    return [b if a == user_id else a for a, b in rows]


def pair_key(a, b):
    return ":".join(sorted((str(a), str(b))))


def version(obj, expected):
    if obj.version != expected:
        raise AppError(409, "version_conflict", "Данные изменились. Обновите экран.")


def require_open(case):
    if case.lifecycle != "open" or case.moderation_status != "published" or case.archived_at:
        raise AppError(409, "case_not_open", "Дело больше не принимает новые действия.")


def approximate_point(lat, lon):
    latitude_step = 300 / 111320
    longitude_step = 300 / (111320 * math.cos(math.radians(43.25)))
    return round(round(lat / latitude_step) * latitude_step, 7), round(
        round(lon / longitude_step) * longitude_step, 7
    )


def public_policy(fields):
    state = "published"
    errors = {}
    for name, value in fields.items():
        if not value:
            continue
        value = unicodedata.normalize("NFKC", value).casefold()
        compact = re.sub(r"[\s\-().\u200b\u200c\u200d]+", "", value)
        if (
            re.search(r"[\w.+-]+\s*@\s*[\w-]+\s*\.", value)
            or re.search(r"https?\s*:|www\.|@[\w.]{2,}", value)
            or re.search(r"\+?\d{10,15}", compact)
        ):
            errors[name] = "Уберите контакты и ссылки из публичного текста."
        if re.search(
            r"домашн\w* адрес|квартир\w*\s*\d|кажд(?:ый|ую)\s+(?:день|вечер)|несовершеннолет|\b(?:1[0-7]|[1-9])\s*лет\b|убью|преследую",
            value,
        ):
            state = "pending_review"
    if errors:
        raise AppError(422, "public_personal_data", "Уберите личные данные.", errors)
    return state


def private_policy(body, own_contact_confirmed=False):
    value = unicodedata.normalize("NFKC", body).casefold()
    if re.search(
        r"домашн\w* адрес|живет\s+по\s+адресу|квартир\w*\s*\d|кажд(?:ый|ую)\s+(?:день|вечер)|текущ\w* геопозиц",
        value,
    ):
        raise AppError(
            422,
            "unsafe_private_data",
            "Не передавайте чужой адрес или распорядок.",
            {"body": "Уберите сведения о частной жизни."},
        )
    try:
        public_policy({"body": body})
    except AppError:
        if not own_contact_confirmed:
            raise AppError(
                422,
                "contact_confirmation_required",
                "Подтвердите, что это ваши контакты или материалы.",
                {"body": "Чужие контакты передавать нельзя."},
            )


async def get_case(db, case_id, user, write=False, owner=False):
    if write:
        await lock_domain(db)
    case = await db.scalar(select(Case).where(Case.id == case_id).execution_options(populate_existing=True))
    if not case:
        raise AppError(404, "case_not_found", "Дело недоступно.")
    creator = await db.get(User, case.owner_user_id)
    if not creator or creator.status in ("banned", "deleting", "deleted"):
        raise AppError(404, "case_not_found", "Дело недоступно.")
    mine = user is not None and case.owner_user_id == user.id
    if owner and not mine:
        raise AppError(404, "case_not_found", "Дело недоступно.")
    if user and not mine and await blocked(db, user.id, case.owner_user_id):
        raise AppError(404, "case_not_found", "Дело недоступно.")
    if not mine:
        public = (
            case.moderation_status == "published"
            and case.lifecycle in ("open", "solved")
            and not case.archived_at
        )
        if not public:
            history = False
            if (
                user
                and case.moderation_status == "published"
                and case.lifecycle == "closed"
                and not case.archived_at
            ):
                history = bool(
                    await db.scalar(
                        select(Claim.id)
                        .where(Claim.case_id == case.id, Claim.claimant_id == user.id)
                        .limit(1)
                    )
                ) or bool(
                    await db.scalar(
                        select(Hint.id).where(Hint.case_id == case.id, Hint.helper_id == user.id).limit(1)
                    )
                )
            if not history:
                raise AppError(404, "case_not_found", "Дело недоступно.")
    return case


async def active_awards(db, user_id, reason=None):
    stmt = select(Ledger.award_id, func.sum(Ledger.amount).label("total")).where(Ledger.user_id == user_id)
    if reason:
        stmt = stmt.where(Ledger.reason == reason)
    return (await db.execute(stmt.group_by(Ledger.award_id).having(func.sum(Ledger.amount) > 0))).all()


async def profile_stats(db, user):
    solves = len(await active_awards(db, user.id, "solve"))
    helpful = (
        await db.scalar(
            select(func.count())
            .select_from(Hint)
            .where(Hint.helper_id == user.id, Hint.review_status == "helpful")
        )
        or 0
    )
    sent = await db.scalar(select(func.count()).select_from(Hint).where(Hint.helper_id == user.id)) or 0
    reviewed = (
        await db.scalar(
            select(func.count())
            .select_from(Hint)
            .where(Hint.helper_id == user.id, Hint.review_status != "unreviewed")
        )
        or 0
    )
    points = (
        await db.scalar(select(func.coalesce(func.sum(Ledger.amount), 0)).where(Ledger.user_id == user.id))
        or 0
    )
    rank = 0
    if helpful or solves:
        rank = 1
    for i, (_, _, threshold) in enumerate(RANKS[2:], 2):
        if solves >= threshold:
            rank = i
    next_rank = RANKS[rank + 1] if rank < 5 else None
    remaining = max(0, (next_rank[2] - solves)) if next_rank else 0
    progress = 1 if not next_rank else min(1, solves / next_rank[2])
    badges = (
        await db.scalars(select(Badge).where(Badge.user_id == user.id, Badge.revoked_at.is_(None)))
    ).all()
    previous_month = (
        utcnow().astimezone(ZoneInfo("Asia/Almaty")).replace(day=1) - timedelta(days=1)
    ).strftime("%Y-%m")
    title = await db.scalar(
        select(MonthlyTitle)
        .where(MonthlyTitle.month == previous_month, MonthlyTitle.winner_user_id == user.id)
        .limit(1)
    )
    return {
        "monthly_title": "Шерлок района" if title else None,
        "current_rank": RANKS[rank][1],
        "rank_key": RANKS[rank][0],
        "next_rank": next_rank[1] if next_rank else None,
        "points": points,
        "confirmed_solved_count": solves,
        "helpful_hint_count": helpful,
        "sent_hint_count": sent,
        "reputation": int(
            (Decimal(100) * helpful / Decimal(reviewed)).quantize(Decimal("1"), rounding=ROUND_HALF_UP)
        )
        if reviewed >= 5
        else None,
        "review_count": reviewed,
        "progress": progress,
        "remaining": remaining,
        "requirements": {
            "mode": "any_of" if rank == 0 else "all_of",
            "helpful_hint_target": 1 if rank == 0 else None,
            "solve_target": next_rank[2] if next_rank else None,
        },
        "badges": [{"key": b.key, "title": BADGES[b.key], "earned_at": b.earned_at} for b in badges],
    }


async def user_brief(db, user_id):
    u = await db.get(User, user_id)
    if not u or u.status in ("banned", "deleting", "deleted"):
        return None
    p = await profile_stats(db, u)
    return {"id": u.id, "username": u.username or "Участник", "rank": p["current_rank"]}


def thanks_visibility(user_id, excluded, public_only=False):
    """Use the same access predicate for nested profiles, direct reads and reports."""
    active_users = select(User.id).where(User.status == "active")
    published_cases = select(Case.id).where(Case.moderation_status == "published", Case.archived_at.is_(None))
    public = and_(
        Thanks.publication_consent == "granted",
        Thanks.moderation_status == "published",
        Thanks.case_id.in_(published_cases),
    )
    allowed = (
        public if public_only else or_(Thanks.from_user_id == user_id, Thanks.to_user_id == user_id, public)
    )
    return and_(
        Thanks.deleted_at.is_(None),
        Thanks.from_user_id.in_(active_users),
        Thanks.to_user_id.in_(active_users),
        ~Thanks.from_user_id.in_(excluded),
        ~Thanks.to_user_id.in_(excluded),
        allowed,
    )


async def get_accessible_thanks(db, thanks_id, user):
    row = await db.scalar(
        select(Thanks).where(
            Thanks.id == thanks_id, thanks_visibility(user.id, await blocked_ids(db, user.id))
        )
    )
    if not row:
        raise AppError(404, "thanks_not_found", "Благодарность недоступна.")
    return row


async def case_dto(db, case, user=None, distance=None):
    exclude = await blocked_ids(db, user.id) if user else []
    comment_count = (
        await db.scalar(
            select(func.count())
            .select_from(Comment)
            .where(
                Comment.case_id == case.id,
                Comment.moderation_status == "published",
                Comment.deleted_at.is_(None),
                ~Comment.author_id.in_(exclude),
            )
        )
        or 0
    )
    hint_count = (
        await db.scalar(
            select(func.count())
            .select_from(Hint)
            .where(Hint.case_id == case.id, Hint.removed_at.is_(None), ~Hint.helper_id.in_(exclude))
        )
        or 0
    )
    district = await db.get(District, case.district_id)
    author = None if case.is_anonymous else await user_brief(db, case.owner_user_id)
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
        "district_name": district.name if district else "",
        "comment_count": comment_count,
        "hint_count": hint_count,
        "is_followed": bool(user and await db.get(Follow, (user.id, case.id))),
        "distance_m": round(distance / 100) * 100 if distance is not None else None,
    }


async def notify(db, user_id, kind, title, event, case_id=None, entity_id=None):
    result = await db.execute(
        insert(Notification)
        .values(
            id=uuid4(),
            recipient_id=user_id,
            type=kind,
            title=title,
            source_event=str(event),
            case_id=case_id,
            entity_id=entity_id,
            created_at=utcnow(),
        )
        .on_conflict_do_nothing(index_elements=["recipient_id", "type", "source_event"])
        .returning(Notification.id)
    )
    notification_id = result.scalar_one_or_none()
    if notification_id is not None:
        from app.integrations.apns import queue_push

        await queue_push(db, user_id, notification_id)


async def notify_followers(db, case, kind, title, event, actor_id=None):
    recipients = (await db.scalars(select(Follow.user_id).where(Follow.case_id == case.id))).all()
    for uid in recipients:
        if uid not in (actor_id, case.owner_user_id) and not await blocked(db, uid, case.owner_user_id):
            await notify(db, uid, kind, title, event, case.id, case.id)


def cursor_encode(data):
    raw = json.dumps(data, separators=(",", ":"), sort_keys=True).encode()
    encoded = base64.urlsafe_b64encode(raw).decode().rstrip("=")
    signature = hmac.new(settings.jwt_signing_key.encode(), encoded.encode(), hashlib.sha256).hexdigest()
    return encoded + "." + signature


def cursor_decode(value, context):
    try:
        encoded, signature = value.split(".")
        expected = hmac.new(settings.jwt_signing_key.encode(), encoded.encode(), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(signature, expected):
            raise ValueError()
        data = json.loads(base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)))
        if data["context"] != context or utcnow() - datetime.fromisoformat(data["as_of"]) > timedelta(
            hours=24
        ):
            raise ValueError()
        return data
    except (ValueError, KeyError, TypeError):
        raise AppError(422, "invalid_cursor", "Обновите список.")


def context_key(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, default=str).encode()).hexdigest()


async def page(db, model, stmt, limit=20, cursor=None, context=""):
    state = cursor_decode(cursor, context) if cursor else {"as_of": utcnow().isoformat(), "context": context}
    stmt = stmt.where(model.created_at <= datetime.fromisoformat(state["as_of"]))
    if cursor:
        stmt = stmt.where(
            or_(
                model.created_at < datetime.fromisoformat(state["at"]),
                and_(model.created_at == datetime.fromisoformat(state["at"]), model.id < UUID(state["id"])),
            )
        )
    rows = list(
        (await db.scalars(stmt.order_by(model.created_at.desc(), model.id.desc()).limit(limit + 1))).all()
    )
    more = len(rows) > limit
    rows = rows[:limit]
    nxt = (
        cursor_encode({**state, "at": rows[-1].created_at.isoformat(), "id": str(rows[-1].id)})
        if more
        else None
    )
    return rows, nxt, more


def envelope(items, cursor=None, more=False):
    return {"items": items, "next_cursor": cursor, "has_more": more}


async def idem(db, user, request, payload):
    await lock_domain(db)
    key = request.headers.get("Idempotency-Key")
    if not key or len(key) > 100:
        raise AppError(422, "idempotency_key_required", "Повторите отправку с идентификатором запроса.")
    route = request.url.path
    digest = context_key(payload)
    record = await db.get(ProductIdempotency, (user.id, route, key))
    if record:
        if record.request_hash != digest:
            raise AppError(409, "idempotency_conflict", "Идентификатор уже использован для другого действия.")
        if record.expires_at <= utcnow():
            await db.delete(record)
            await db.flush()
            record = None
    if not record:
        record = ProductIdempotency(
            actor_id=user.id,
            route=route,
            key=key,
            request_hash=digest,
            expires_at=utcnow() + timedelta(hours=24),
        )
        db.add(record)
        await db.flush()
    return record


async def award(db, user_id, case, reason, base, event, hint=None, district_id=None):
    source = str(event)
    existing = await db.scalar(select(Ledger).where(Ledger.source_event_id == source))
    if not existing and reason in ("helpful_hint", "helpful_comment"):
        existing = await db.scalar(
            select(Ledger).where(
                Ledger.case_id == case.id,
                Ledger.user_id == user_id,
                Ledger.reason == reason,
                Ledger.entry_kind == "award",
            )
        )
    if not existing and reason in ("solve", "contact"):
        existing = await db.scalar(
            select(Ledger).where(
                Ledger.case_id == case.id, Ledger.reason == reason, Ledger.entry_kind == "award"
            )
        )
    if existing:
        return existing
    if user_id == case.owner_user_id:
        raise AppError(409, "self_award", "Нельзя начислить баллы себе.")
    multiplier = (
        (1.5 if hint and hint.is_local else 1) * (2 if hint and hint.is_cold else 1)
        if reason in ("solve", "helpful_hint")
        else 1
    )
    now = utcnow()
    row = Ledger(
        user_id=user_id,
        case_id=case.id,
        reason=reason,
        amount=int(base * multiplier),
        source_event_id=source,
        district_id=hint.district_id if hint else district_id,
        case_district_id=hint.case_district_id if hint else case.district_id,
        is_local=bool(hint and hint.is_local),
        is_cold=bool(hint and hint.is_cold),
        effective_at=now,
        ranking_month=now.astimezone(ZoneInfo("Asia/Almaty")).strftime("%Y-%m"),
    )
    db.add(row)
    await db.flush()
    await notify(db, user_id, "points", f"Начислено {row.amount} баллов", f"award:{row.id}", case.id, row.id)
    await update_badges(db, user_id)
    return row


async def update_badges(db, user_id):
    await db.flush()
    helpful = bool(
        await db.scalar(
            select(Hint.id).where(Hint.helper_id == user_id, Hint.review_status == "helpful").limit(1)
        )
    )
    positive = {a for a, total in await active_awards(db, user_id, "solve")}
    solves = (
        await db.scalars(
            select(Ledger).where(
                Ledger.user_id == user_id,
                Ledger.reason == "solve",
                Ledger.entry_kind == "award",
                Ledger.award_id.in_(positive),
            )
        )
    ).all()
    districts = {
        d: sum(1 for a in solves if a.is_local and a.case_district_id == d)
        for d in {a.case_district_id for a in solves}
    }
    expert = next((d for d, count in districts.items() if count >= 5), None)
    wanted = {
        "first_hint": helpful,
        "first_solve": bool(solves),
        "cold_case": any(a.is_cold for a in solves),
        "district_expert": expert is not None,
    }
    for key, eligible in wanted.items():
        row = await db.get(Badge, (user_id, key))
        if eligible and not row:
            db.add(Badge(user_id=user_id, key=key, district_id=expert if key == "district_expert" else None))
            await notify(db, user_id, "badge", BADGES[key], f"badge:{key}", None, None)
        elif row:
            if eligible:
                row.revoked_at = None
            elif not row.revoked_at:
                row.revoked_at = utcnow()

    await db.flush()
    current_user = await db.get(User, user_id)
    if current_user:
        progression = await profile_stats(db, current_user)
        if progression["rank_key"] != "witness":
            await notify(
                db,
                user_id,
                "rank",
                "Новое звание: " + progression["current_rank"],
                "rank:" + progression["rank_key"],
            )


async def notify_district(db, case):
    if case.moderation_status != "published" or case.lifecycle != "open" or case.archived_at:
        return
    opted_in = User.settings["notification_preferences"]["district_cases"].as_boolean()
    recipients = (
        await db.scalars(
            select(User.id).where(
                User.id != case.owner_user_id,
                User.status == "active",
                User.district_id == case.district_id,
                User.onboarding_completed_at.is_not(None),
                opted_in.is_(True),
            )
        )
    ).all()
    for user_id in recipients:
        if not await blocked(db, user_id, case.owner_user_id):
            await notify(
                db,
                user_id,
                "district_case",
                "Новое дело в вашем районе",
                f"district-case:{case.id}",
                case.id,
                case.id,
            )


async def adjust_award(db, base_ledger, moderation_action_id):
    await lock_domain(db)
    prior = await db.scalar(
        select(Ledger).where(
            Ledger.award_id == base_ledger.award_id, Ledger.moderation_action_id == moderation_action_id
        )
    )
    if prior:
        return prior
    latest = await db.scalar(
        select(Ledger)
        .where(Ledger.award_id == base_ledger.award_id)
        .order_by(Ledger.created_at.desc(), Ledger.id.desc())
        .limit(1)
    )
    row = Ledger(
        user_id=latest.user_id,
        case_id=latest.case_id,
        award_id=latest.award_id,
        entry_kind="adjustment",
        reason=latest.reason,
        amount=-latest.amount,
        source_event_id=f"adjust:{latest.award_id}:{moderation_action_id}",
        district_id=latest.district_id,
        case_district_id=latest.case_district_id,
        is_local=latest.is_local,
        is_cold=latest.is_cold,
        effective_at=latest.effective_at,
        ranking_month=latest.ranking_month,
        adjustment_of=latest.id,
        moderation_action_id=moderation_action_id,
    )
    db.add(row)
    await db.flush()
    await update_badges(db, row.user_id)
    await notify(
        db, row.user_id, "points_adjusted", "Баллы скорректированы", row.source_event_id, row.case_id, row.id
    )
    return row


async def close_contact(db, case, claim, reason, actor_id=None):
    await lock_domain(db)
    await db.execute(
        insert(ContactClosure)
        .values(
            case_id=case.id,
            pair_key=pair_key(case.owner_user_id, claim.claimant_id),
            reason=reason,
            closed_at=utcnow(),
        )
        .on_conflict_do_nothing()
    )
    consents = (await db.scalars(select(Consent).where(Consent.claim_id == claim.id))).all()
    for c in consents:
        if c.status == "granted" and (not actor_id or c.actor_id == actor_id):
            c.status = "revoked"
            c.changed_at = utcnow()
    chat = await db.scalar(select(Chat).where(Chat.claim_id == claim.id))
    if chat and chat.status != "closed":
        chat.status = "closed"
        chat.version += 1
        for uid in (chat.owner_id, chat.claimant_id):
            await notify(
                db, uid, "contact_closed", "Общение прекращено", f"closed:{chat.id}", case.id, chat.id
            )
    resolution = await db.scalar(
        select(Resolution).where(Resolution.claim_id == claim.id, Resolution.status == "pending_confirmation")
    )
    if resolution:
        resolution.status = "cancelled"
        resolution.version += 1


async def consent_states(db, claim):
    rows = (await db.scalars(select(Consent).where(Consent.claim_id == claim.id))).all()
    return {row.side: row.status for row in rows}


async def maybe_open_chat(db, case, claim):
    state = await consent_states(db, claim)
    if claim.status != "accepted" or state.get("owner") != "granted" or state.get("claimant") != "granted":
        return None
    old = await db.scalar(
        select(Chat).where(
            Chat.case_id == case.id, Chat.pair_key == pair_key(case.owner_user_id, claim.claimant_id)
        )
    )
    if old:
        if old.status == "closed":
            raise AppError(409, "contact_closed", "Общение прекращено.")
        return old
    require_open(case)
    if await blocked(db, case.owner_user_id, claim.claimant_id) or await db.get(
        ContactClosure, (case.id, pair_key(case.owner_user_id, claim.claimant_id))
    ):
        raise AppError(409, "contact_closed", "Общение прекращено.")
    chat = Chat(
        case_id=case.id,
        claim_id=claim.id,
        owner_id=case.owner_user_id,
        claimant_id=claim.claimant_id,
        pair_key=pair_key(case.owner_user_id, claim.claimant_id),
    )
    db.add(chat)
    await db.flush()
    for uid in (case.owner_user_id, claim.claimant_id):
        await notify(db, uid, "chat_opened", "Открыт чат по делу", f"chat:{chat.id}", case.id, chat.id)
    return chat


async def claim_dto(db, claim, user):
    case = await db.get(Case, claim.case_id)
    chat = await db.scalar(select(Chat).where(Chat.claim_id == claim.id))
    states = await consent_states(db, claim)
    return {
        **{
            k: getattr(claim, k)
            for k in [
                "id",
                "case_id",
                "status",
                "check_status",
                "desired_contact",
                "version",
                "created_at",
                "expires_at",
                "invalidation_reason",
            ]
        },
        "case_number": case.public_number,
        "context": decrypt(claim.context) if claim.context else "",
        "owner_consent": states.get("owner", "unknown"),
        "claimant_consent": states.get("claimant", "unknown"),
        "claimant": await user_brief(db, claim.claimant_id) if chat or claim.claimant_id == user.id else None,
        "is_mine": claim.claimant_id == user.id,
        "chat_id": chat.id if chat else None,
    }


async def invalidate_pending_claims(db, case, reason):
    claims = (
        await db.scalars(select(Claim).where(Claim.case_id == case.id, Claim.status == "pending"))
    ).all()
    for claim in claims:
        claim.status = "invalidated"
        claim.invalidation_reason = reason
        claim.version += 1
        await notify(
            db,
            claim.claimant_id,
            "claim_invalidated",
            "Отклик больше не актуален",
            f"invalidate:{claim.id}:{reason}",
            case.id,
            claim.id,
        )


async def hint_dto(db, hint, user):
    case = await db.get(Case, hint.case_id)
    status = (
        "removed"
        if hint.removed_at
        else {"helpful": "helpful", "not_helpful": "rejected", "confirmed_abuse": "rejected"}.get(
            hint.review_status, hint.delivery_state
        )
    )
    decisive = await db.scalar(
        select(Resolution.id).where(
            Resolution.case_id == hint.case_id, Resolution.decisive_hint_id == hint.id
        )
    )
    events = [f"hint:{hint.id}"]
    if decisive:
        events.extend([f"solve:{hint.case_id}", f"contact:{hint.case_id}"])
    award_ids = select(Ledger.award_id).where(
        Ledger.entry_kind == "award", Ledger.user_id == hint.helper_id, Ledger.source_event_id.in_(events)
    )
    amount = (
        await db.scalar(
            select(func.coalesce(func.sum(Ledger.amount), 0)).where(Ledger.award_id.in_(award_ids))
        )
        or 0
    )
    return {
        **{
            k: getattr(hint, k)
            for k in ["id", "case_id", "source", "review_status", "delivery_state", "version", "created_at"]
        },
        "case_number": case.public_number,
        "body": decrypt(hint.body) if hint.body and not hint.removed_at else "",
        "status": status,
        "helper": await user_brief(db, hint.helper_id),
        "is_mine": hint.helper_id == user.id,
        "awarded_points": amount,
    }


async def message_dto(db, msg, user):
    sender = await db.get(User, msg.sender_id)
    erased = not sender or sender.status in ("deleting", "deleted") or msg.deleted_at is not None
    return {
        **{k: getattr(msg, k) for k in ["id", "chat_id", "client_message_id", "seq", "created_at"]},
        "sender_id": None if erased else msg.sender_id,
        "body": decrypt(msg.body) if msg.body and not erased else "Сообщение удалено",
        "is_mine": not erased and msg.sender_id == user.id,
    }


async def chat_dto(db, chat, user):
    case = await db.get(Case, chat.case_id)
    last = await db.scalar(
        select(Message).where(Message.chat_id == chat.id).order_by(Message.seq.desc()).limit(1)
    )
    read = chat.owner_read_seq if user.id == chat.owner_id else chat.claimant_read_seq
    count = (
        await db.scalar(
            select(func.count())
            .select_from(Message)
            .where(
                Message.chat_id == chat.id,
                Message.seq > read,
                Message.sender_id != user.id,
                Message.deleted_at.is_(None),
            )
        )
        or 0
    )
    return {
        "id": chat.id,
        "case_id": case.id,
        "case_number": case.public_number,
        "title": f"Дело #{case.public_number}",
        "status": chat.status,
        "counterparty": await user_brief(db, chat.claimant_id if user.id == chat.owner_id else chat.owner_id),
        "last_message": await message_dto(db, last, user) if last else None,
        "unread_count": count,
        "last_read_seq": read,
        "version": chat.version,
    }


def resolution_dto(row):
    return {
        k: getattr(row, k)
        for k in [
            "id",
            "case_id",
            "status",
            "version",
            "outcome",
            "verification_kind",
            "claim_id",
            "decisive_hint_id",
            "owner_confirmed",
            "participant_confirmed",
            "confirmed_at",
        ]
    }


async def get_hint(db, id, user):
    hint = await db.get(Hint, id)
    case = await db.get(Case, hint.case_id) if hint else None
    if not hint or not case or user.id not in (hint.helper_id, case.owner_user_id):
        raise AppError(404, "hint_not_found", "Подсказка недоступна.")
    other = await db.get(User, case.owner_user_id if user.id == hint.helper_id else hint.helper_id)
    if other and other.status in ("banned", "deleting", "deleted"):
        raise AppError(404, "hint_not_found", "Подсказка недоступна.")
    return hint, case


async def get_claim(db, id, user):
    claim = await db.get(Claim, id)
    case = await db.get(Case, claim.case_id) if claim else None
    if not claim or not case or user.id not in (claim.claimant_id, case.owner_user_id):
        raise AppError(404, "claim_not_found", "Отклик недоступен.")
    other_id = case.owner_user_id if user.id == claim.claimant_id else claim.claimant_id
    other = await db.get(User, other_id)
    if not other or other.status in ("banned", "deleting", "deleted"):
        raise AppError(404, "claim_not_found", "Отклик недоступен.")
    if claim.status == "pending" and claim.expires_at <= utcnow():
        claim.status = "expired"
        claim.version += 1
        await notify(
            db,
            claim.claimant_id,
            "claim_expired",
            "Срок отклика истек",
            f"expire:{claim.id}",
            case.id,
            claim.id,
        )
    return claim, case


async def get_chat(db, id, user, send=False):
    if send:
        await lock_domain(db)
    chat = await db.get(Chat, id, populate_existing=True)
    if not chat or user.id not in (chat.owner_id, chat.claimant_id):
        raise AppError(404, "chat_not_found", "Чат недоступен.")
    if send:
        other = await db.get(User, chat.claimant_id if user.id == chat.owner_id else chat.owner_id)
        case = await db.get(Case, chat.case_id)
        claim = await db.get(Claim, chat.claim_id)
        states = await consent_states(db, claim)
        if (
            chat.status != "open"
            or not other
            or other.status != "active"
            or case.moderation_status == "removed"
            or claim.status != "accepted"
            or any(states.get(s) != "granted" for s in ("owner", "claimant"))
            or await blocked(db, chat.owner_id, chat.claimant_id)
        ):
            raise AppError(409, "contact_closed", "Общение прекращено.")
    return chat
