import hashlib
import hmac
import secrets
from datetime import timedelta
from uuid import UUID, uuid4
from fastapi.encoders import jsonable_encoder
from sqlalchemy import delete, select, text, update
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.config import settings
from app.core.errors import AppError
from app.core.security import (
    access_token,
    decrypt_payload,
    encrypt_payload,
    opaque_token,
    password_hash_async,
    password_verify_async,
    otp_hash,
    safe_request_hash,
    token_hash,
)
from app.db.base import utcnow
from app.integrations.email import build_otp_message
from app.modules.auth.deps import valid_session
from app.modules.auth.models import (
    AuthChallenge,
    AuthIdempotency,
    AuthSession,
    DeviceToken,
    OutboxJob,
    RateLimitBucket,
    ReauthProof,
    RefreshToken,
    User,
)


async def lock_subject(db: AsyncSession, subject: str) -> None:
    key = int.from_bytes(hashlib.sha256(subject.encode()).digest()[:8], "big", signed=True)
    await db.execute(text("SELECT pg_advisory_xact_lock(:key)"), {"key": key})


async def lock_active_profile(db: AsyncSession, user: User) -> None:
    # Authentication already loaded this object. Read the committed settings after
    # acquiring the row lock so two PATCHes merge against the latest profile.
    await db.refresh(user, with_for_update=True)
    if user.status != "active":
        raise AppError(403, "account_limited", "Действие недоступно")


def idempotency_key(value: str | None) -> str:
    if not value or len(value) > 128:
        raise AppError(422, "idempotency_key_required", "Не удалось подготовить запрос")
    return value


async def rate_limit(db: AsyncSession, scope: str, subject: str, maximum: int, seconds: int) -> None:
    now = utcnow()
    bucket = int(now.timestamp()) // seconds
    key = f"{scope}:{token_hash(subject)}:{bucket}"
    expiry = now + timedelta(seconds=seconds)
    stmt = insert(RateLimitBucket).values(key=key, count=1, expires_at=expiry)
    stmt = stmt.on_conflict_do_update(
        index_elements=[RateLimitBucket.key], set_={"count": RateLimitBucket.count + 1}
    ).returning(RateLimitBucket.count)
    count = (await db.execute(stmt)).scalar_one()
    if count > maximum:
        await db.commit()  # Failed requests must still consume the abuse budget.
        retry = seconds - int(now.timestamp()) % seconds
        raise AppError(
            429,
            "rate_limited",
            "Слишком много попыток. Попробуйте позже",
            headers={"Retry-After": str(retry)},
        )


async def cached(db: AsyncSession, scope: str, actor: str, key: str, request_hash: str) -> dict | None:
    await lock_subject(db, f"idempotency:{scope}:{actor}:{key}")
    record = await db.scalar(
        select(AuthIdempotency).where(
            AuthIdempotency.scope == scope, AuthIdempotency.actor == actor, AuthIdempotency.key == key
        )
    )
    if record is None:
        return None
    if record.request_hash != request_hash:
        raise AppError(409, "idempotency_conflict", "Этот запрос уже использован для другого действия")
    if record.expires_at <= utcnow():
        await db.delete(record)
        await db.flush()
        return None
    if record.session_id:
        session = await db.get(AuthSession, record.session_id)
        user = await db.get(User, record.user_id)
        if not valid_session(session, user):
            raise AppError(401, "session_expired", "Войдите снова")
    result = decrypt_payload(record.response_cipher)
    if record.session_id and "user" in result:
        result["scope"] = session.scope
        result["user"] = jsonable_encoder(user_dto(user))
    return result


async def remember(
    db: AsyncSession,
    scope: str,
    actor: str,
    key: str,
    request_hash: str,
    response: dict,
    ttl: int,
    session: AuthSession | None = None,
) -> None:
    db.add(
        AuthIdempotency(
            scope=scope,
            actor=actor,
            key=key,
            request_hash=request_hash,
            response_cipher=encrypt_payload(jsonable_encoder(response)),
            expires_at=utcnow() + timedelta(seconds=ttl),
            session_id=session.id if session else None,
            user_id=session.user_id if session else None,
        )
    )


def user_dto(user: User) -> dict:
    return {
        "id": user.id,
        "avatar_version": user.avatar_version,
        "username": user.username,
        "email": user.email,
        "city_id": user.city_id,
        "district_id": user.district_id,
        "onboarding_completed": bool(user.onboarding_completed_at),
        "role": user.role,
        "status": user.status,
        "settings": user.settings or {},
        "terms_version": user.terms_version,
        "district_changed_at": user.district_changed_at,
        "has_password": user.password_hash is not None,
    }


def challenge_dto(challenge: AuthChallenge) -> dict:
    return {
        "challenge_id": challenge.id,
        "expires_at": challenge.expires_at,
        "resend_available_at": challenge.created_at + timedelta(seconds=settings.otp_resend_seconds),
        "delivery_state": challenge.delivery_state,
    }


async def request_code(
    db: AsyncSession,
    email: str,
    ip: str,
    key: str,
    purpose: str = "login",
    user: User | None = None,
    session: AuthSession | None = None,
) -> dict:
    actor = token_hash(email + ":" + purpose + ":" + (str(session.id) if session else ""))
    fingerprint = safe_request_hash(
        {"email": email, "purpose": purpose, "session": session.id if session else None}
    )
    previous = await cached(db, "request_code", actor, key, fingerprint)
    if previous:
        return previous
    await lock_subject(db, "otp:" + email + ":" + purpose)
    await rate_limit(db, "email_hour", email, settings.otp_email_hour_limit, 3600)
    await rate_limit(db, "email_day", email, settings.otp_email_day_limit, 86400)
    await rate_limit(db, "ip_hour", ip, settings.otp_ip_hour_limit, 3600)
    recent = await db.scalar(
        select(AuthChallenge)
        .where(AuthChallenge.email == email, AuthChallenge.purpose == purpose)
        .order_by(AuthChallenge.created_at.desc())
        .limit(1)
    )
    now = utcnow()
    if recent and recent.created_at + timedelta(seconds=settings.otp_resend_seconds) > now:
        retry = max(
            1, int((recent.created_at + timedelta(seconds=settings.otp_resend_seconds) - now).total_seconds())
        )
        await db.commit()
        raise AppError(429, "resend_too_soon", "Код уже запрошен", headers={"Retry-After": str(retry)})
    obsolete = (
        await db.scalars(
            select(AuthChallenge).where(
                AuthChallenge.email == email,
                AuthChallenge.purpose == purpose,
                AuthChallenge.status == "pending",
            )
        )
    ).all()
    for old in obsolete:
        old.status = "superseded"
        old.terminal_at = now
        old.code_hmac = None
        await db.execute(
            update(OutboxJob)
            .where(OutboxJob.reference_id == old.id, OutboxJob.kind == "email_otp")
            .values(payload_cipher=None, state="cancelled")
        )
    challenge_id = uuid4()
    code = f"{secrets.randbelow(1_000_000):06d}"
    challenge = AuthChallenge(
        id=challenge_id,
        email=email,
        purpose=purpose,
        code_hmac=otp_hash(purpose, challenge_id, email, code),
        expires_at=now + timedelta(seconds=settings.otp_ttl_seconds),
        created_at=now,
        attempts=0,
        status="pending",
        delivery_state="queued",
        user_id=user.id if user else None,
        session_id=session.id if session else None,
    )
    db.add(challenge)
    db.add(
        OutboxJob(
            dedupe_key=f"email_otp/{challenge_id}",
            kind="email_otp",
            reference_id=challenge_id,
            user_id=user.id if user else None,
            payload_cipher=encrypt_payload(
                {
                    "email": email,
                    "code": code,
                    "challenge_id": str(challenge_id),
                    "purpose": purpose,
                    "message": build_otp_message(email, code, purpose),
                }
            ),
        )
    )
    await db.flush()
    result = challenge_dto(challenge)
    await remember(db, "request_code", actor, key, fingerprint, result, settings.otp_ttl_seconds)
    return result


async def verify_challenge(
    db: AsyncSession,
    challenge_id: UUID,
    code: str,
    ip: str,
    purpose: str = "login",
    session_id: UUID | None = None,
) -> AuthChallenge:
    await rate_limit(db, "verify_ip", ip, 100, 3600)
    challenge = await db.scalar(
        select(AuthChallenge).where(AuthChallenge.id == challenge_id).with_for_update()
    )
    if challenge is None or challenge.purpose != purpose or challenge.session_id != session_id:
        await db.commit()
        raise AppError(422, "code_invalid", "Неверный код", {"code": "Неверный код"})
    if challenge.email:
        await rate_limit(db, "verify_email", challenge.email, 25, 3600)
    if (
        challenge.status != "pending"
        or challenge.expires_at <= utcnow()
        or challenge.attempts >= settings.otp_max_attempts
    ):
        if challenge.status == "pending" and challenge.expires_at <= utcnow():
            challenge.status = "expired"
            challenge.terminal_at = utcnow()
            challenge.code_hmac = None
        await db.commit()
        raise AppError(422, "code_expired", "Запросите новый код", {"code": "Код больше не действует"})
    expected = otp_hash(purpose, challenge.id, challenge.email, code)
    if not hmac.compare_digest(challenge.code_hmac or "", expected):
        challenge.attempts += 1
        if challenge.attempts >= settings.otp_max_attempts:
            challenge.status = "locked"
            challenge.terminal_at = utcnow()
            challenge.code_hmac = None
        await db.commit()
        raise AppError(422, "code_invalid", "Неверный код", {"code": "Неверный код"})
    challenge.status = "used"
    challenge.used_at = utcnow()
    challenge.terminal_at = challenge.used_at
    challenge.code_hmac = None
    await db.execute(
        update(OutboxJob)
        .where(OutboxJob.reference_id == challenge.id, OutboxJob.kind == "email_otp")
        .values(payload_cipher=None)
    )
    return challenge


async def issue_tokens(db: AsyncSession, user: User, session: AuthSession) -> tuple[dict, RefreshToken]:
    raw_refresh = opaque_token()
    refresh = RefreshToken(
        id=uuid4(), session_id=session.id, token_hash=token_hash(raw_refresh), expires_at=session.expires_at
    )
    db.add(refresh)
    await db.flush()
    return {
        "access_token": access_token(user.id, session.id),
        "refresh_token": raw_refresh,
        "expires_in": settings.access_ttl_seconds,
        "scope": session.scope,
        "user": user_dto(user),
    }, refresh


async def verify_login(
    db: AsyncSession, challenge_id: UUID, code: str, ip: str, key: str, device_label: str
) -> dict:
    actor = token_hash(str(challenge_id))
    fingerprint = safe_request_hash(
        {"challenge_id": challenge_id, "code": code, "device_label": device_label}
    )
    previous = await cached(db, "verify_login", actor, key, fingerprint)
    if previous:
        return previous
    challenge = await verify_challenge(db, challenge_id, code, ip)
    await lock_subject(db, "user_email:" + challenge.email)
    user = await db.scalar(select(User).where(User.email == challenge.email).with_for_update())
    if user is None:
        user = User(id=uuid4(), email=challenge.email, status="active", role="user")
        db.add(user)
        await db.flush()
    if user.status in {"deleting", "deleted"}:
        await db.commit()
        raise AppError(403, "account_deleting", "Аккаунт удаляется")
    scope = (
        "account_limited"
        if user.status == "banned"
        else ("product" if user.onboarding_completed_at else "onboarding")
    )
    session = AuthSession(
        id=uuid4(),
        user_id=user.id,
        scope=scope,
        expires_at=utcnow() + timedelta(days=settings.session_ttl_days),
        device_label=device_label,
    )
    db.add(session)
    challenge.user_id = user.id
    await db.flush()
    result, _ = await issue_tokens(db, user, session)
    await remember(db, "verify_login", actor, key, fingerprint, result, settings.token_retry_seconds, session)
    return result


async def password_login(
    db: AsyncSession, email: str, password: str, ip: str, key: str, device_label: str
) -> dict:
    actor = token_hash(email)
    fingerprint = safe_request_hash({"email": email, "password": password, "device_label": device_label})
    previous = await cached(db, "password_login", actor, key, fingerprint)
    if previous:
        return previous
    await rate_limit(db, "password_ip", ip, 60, 900)
    await rate_limit(db, "password_login_account", email, 10, 900)
    await lock_subject(db, "user_email:" + email)
    user = await db.scalar(select(User).where(User.email == email).with_for_update())
    valid = await password_verify_async(password, user.password_hash if user else None)
    if not valid or user is None or user.status in {"deleting", "deleted"}:
        await db.commit()
        raise AppError(401, "invalid_credentials", "Неверная почта или пароль")
    scope = (
        "account_limited"
        if user.status == "banned"
        else ("product" if user.onboarding_completed_at else "onboarding")
    )
    session = AuthSession(
        id=uuid4(),
        user_id=user.id,
        scope=scope,
        expires_at=utcnow() + timedelta(days=settings.session_ttl_days),
        device_label=device_label,
    )
    db.add(session)
    await db.flush()
    result, _ = await issue_tokens(db, user, session)
    await remember(
        db, "password_login", actor, key, fingerprint, result, settings.token_retry_seconds, session
    )
    return result


async def password_reauth(
    db: AsyncSession, user: User, session: AuthSession, password: str, operation: str, ip: str, key: str
) -> dict:
    actor = token_hash(str(session.id))
    fingerprint = safe_request_hash({"session": session.id, "password": password, "operation": operation})
    previous = await cached(db, "password_reauth", actor, key, fingerprint)
    if previous:
        return previous
    await rate_limit(db, "password_ip", ip, 60, 900)
    await rate_limit(db, "password_reauth_account", str(user.id), 10, 900)
    user = await db.scalar(
        select(User).where(User.id == user.id).with_for_update().execution_options(populate_existing=True)
    )
    await db.refresh(session)
    if not valid_session(session, user):
        await db.commit()
        raise AppError(401, "session_expired", "Войдите снова")
    if not await password_verify_async(password, user.password_hash):
        await db.commit()
        raise AppError(401, "invalid_credentials", "Неверная почта или пароль")
    result = make_reauth_proof(db, user, session, operation)
    await remember(
        db, "password_reauth", actor, key, fingerprint, result, settings.token_retry_seconds, session
    )
    return result


async def set_password(
    db: AsyncSession, user: User, session: AuthSession, password: str, proof: str, key: str
) -> dict:
    actor = token_hash(str(session.id))
    fingerprint = safe_request_hash({"session": session.id, "password": password, "proof": proof})
    previous = await cached(db, "password_set", actor, key, fingerprint)
    if previous:
        return previous
    user = await db.scalar(
        select(User).where(User.id == user.id).with_for_update().execution_options(populate_existing=True)
    )
    await db.refresh(session)
    if not valid_session(session, user) or user.status != "active":
        raise AppError(403, "account_limited", "Действие недоступно")
    await consume_reauth(db, user, session, proof, "change_password")
    user.password_hash = await password_hash_async(password)
    other_sessions = list(
        (
            await db.scalars(
                select(AuthSession.id).where(AuthSession.user_id == user.id, AuthSession.id != session.id)
            )
        ).all()
    )
    for sid in other_sessions:
        await revoke_sessions(db, user.id, session_id=sid)
    # Old-password retries and proofs must not remain usable, including this session.
    await db.execute(delete(AuthIdempotency).where(AuthIdempotency.user_id == user.id))
    await db.execute(delete(ReauthProof).where(ReauthProof.user_id == user.id))
    session.auth_time = utcnow()
    result = user_dto(user)
    await remember(db, "password_set", actor, key, fingerprint, result, settings.token_retry_seconds, session)
    return result


async def rotate_refresh(db: AsyncSession, raw_token: str, request_id: UUID) -> dict:
    actor = token_hash(raw_token)
    fingerprint = safe_request_hash({"token_hash": actor, "request_id": request_id})
    previous = await cached(db, "refresh", actor, str(request_id), fingerprint)
    if previous:
        return previous
    token = await db.scalar(select(RefreshToken).where(RefreshToken.token_hash == actor).with_for_update())
    if token is None:
        raise AppError(401, "session_expired", "Войдите снова")
    session = await db.scalar(select(AuthSession).where(AuthSession.id == token.session_id).with_for_update())
    user = await db.get(User, session.user_id)
    if not valid_session(session, user) or token.expires_at <= utcnow():
        raise AppError(401, "session_expired", "Войдите снова")
    if token.used_at:
        await revoke_sessions(db, user.id, family_id=session.family_id)
        await db.commit()
        raise AppError(401, "refresh_reused", "Войдите снова")
    token.used_at = utcnow()
    result, replacement = await issue_tokens(db, user, session)
    token.replaced_by = replacement.id
    await remember(
        db, "refresh", actor, str(request_id), fingerprint, result, settings.token_retry_seconds, session
    )
    return result


async def revoke_sessions(
    db: AsyncSession, user_id: UUID, session_id: UUID | None = None, family_id: UUID | None = None
) -> None:
    query = select(AuthSession.id).where(AuthSession.user_id == user_id)
    if session_id:
        query = query.where(AuthSession.id == session_id)
    if family_id:
        query = query.where(AuthSession.family_id == family_id)
    ids = list((await db.scalars(query)).all())
    if ids:
        await db.execute(update(AuthSession).where(AuthSession.id.in_(ids)).values(revoked_at=utcnow()))
        await db.execute(update(DeviceToken).where(DeviceToken.session_id.in_(ids)).values(enabled=False))
        await db.execute(delete(AuthIdempotency).where(AuthIdempotency.session_id.in_(ids)))
        await db.execute(delete(ReauthProof).where(ReauthProof.session_id.in_(ids)))


async def verify_reauth(
    db: AsyncSession, user: User, session: AuthSession, challenge_id: UUID, code: str, ip: str, key: str
) -> dict:
    fingerprint = safe_request_hash({"challenge_id": challenge_id, "code": code, "session": session.id})
    actor = token_hash(str(session.id) + str(challenge_id))
    previous = await cached(db, "reauth", actor, key, fingerprint)
    if previous:
        return previous
    challenge = await db.get(AuthChallenge, challenge_id)
    operation = challenge.purpose if challenge else "delete_account"
    if operation not in {"delete_account", "change_password"}:
        operation = "delete_account"
    await verify_challenge(db, challenge_id, code, ip, operation, session.id)
    result = make_reauth_proof(db, user, session, operation)
    await remember(db, "reauth", actor, key, fingerprint, result, settings.token_retry_seconds, session)
    return result


def make_reauth_proof(db: AsyncSession, user: User, session: AuthSession, operation: str) -> dict:
    if operation not in {"delete_account", "change_password"}:
        raise AppError(422, "operation_invalid", "Действие недоступно")
    raw = opaque_token()
    expires = utcnow() + timedelta(minutes=5)
    db.add(
        ReauthProof(
            token_hash=token_hash(raw),
            user_id=user.id,
            session_id=session.id,
            operation=operation,
            expires_at=expires,
        )
    )
    return {"reauth_proof": raw, "expires_at": expires, "operation": operation}


async def consume_reauth(
    db: AsyncSession, user: User, session: AuthSession, token: str, operation: str = "delete_account"
) -> None:
    proof = await db.scalar(
        select(ReauthProof).where(ReauthProof.token_hash == token_hash(token)).with_for_update()
    )
    if (
        proof is None
        or proof.user_id != user.id
        or proof.session_id != session.id
        or proof.operation != operation
        or proof.expires_at <= utcnow()
        or proof.consumed_at
    ):
        raise AppError(403, "reauth_required", "Подтвердите действие еще раз")
    proof.consumed_at = utcnow()
