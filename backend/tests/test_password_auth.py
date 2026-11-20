"""Password credentials use normal sessions, bounded attempts and one-use proofs."""

import asyncio
from datetime import timedelta
from uuid import UUID, uuid4

import pytest
from sqlalchemy import func, select

from test_auth import auth_env as auth_env, login
from app.admin.deletion import purge_account
from app.admin.models import AuditEntry, DeletionJob
from app.admin.password_account import create_account, read_password
from app.admin.router import router as admin_router
from app.core.config import settings
from app.core.security import decrypt_payload, hash_password, verify_password
from app.db.base import utcnow
from app.modules.auth.models import (
    AuthIdempotency,
    AuthSession,
    OutboxJob,
    RateLimitBucket,
    ReauthProof,
    User,
)
from app.modules.auth.schemas import PasswordLoginRequest, PasswordSetRequest
from app.modules.auth.service import consume_reauth

PASSWORD = "a unique passphrase 5842!"
NEW_PASSWORD = "replacement passphrase 4927!"


async def account(env, *, address="password@example.com", status="active", onboard=True, password=PASSWORD):
    _, sessions, city, district = env
    async with sessions() as db:
        row = User(
            id=uuid4(),
            email=address,
            username="pw_" + uuid4().hex[:10],
            status=status,
            role="user",
            city_id=city,
            district_id=district,
            password_hash=hash_password(password) if password else None,
            onboarding_completed_at=utcnow() if onboard else None,
            adult_confirmed_at=utcnow() if onboard else None,
            terms_version=settings.terms_version if onboard else None,
            terms_accepted_at=utcnow() if onboard else None,
        )
        db.add(row)
        await db.commit()
        return row.id


async def password_login(env, *, address="password@example.com", password=PASSWORD, key=None):
    return await env[0].post(
        "/v1/auth/password/login",
        json={"email": address, "password": password, "device_label": "Test device"},
        headers={"Idempotency-Key": key or str(uuid4())},
    )


def headers(response):
    assert response.status_code == 200, response.text
    return {"Authorization": "Bearer " + response.json()["access_token"]}


async def proof(env, auth, operation="delete_account", password=PASSWORD, key=None):
    return await env[0].post(
        "/v1/auth/reauth/password",
        json={"password": password, "operation": operation},
        headers={**auth, "Idempotency-Key": key or str(uuid4())},
    )


def test_scrypt_salted_exact_password_and_no_schema_trimming():
    value = " leading and trailing spaces "
    first, second = hash_password(value), hash_password(value)
    assert first != second and first.startswith("scrypt$32768$8$3$")
    assert verify_password(value, first)
    assert not verify_password(value.strip(), first)
    assert not verify_password(value, None)
    assert not verify_password(value, "scrypt$999999999$8$3$00$00")
    for model, body in (
        (PasswordLoginRequest, {"email": "A@example.com", "password": value}),
        (PasswordSetRequest, {"password": value, "reauth_proof": "x" * 32}),
    ):
        request = model(**body)
        assert request.password.get_secret_value() == value
        assert value not in repr(request)


@pytest.mark.asyncio
async def test_password_login_concurrent_retry_one_session_and_no_password_disclosure(auth_env):
    uid = await account(auth_env)
    key = str(uuid4())
    first, second = await asyncio.gather(password_login(auth_env, key=key), password_login(auth_env, key=key))
    assert first.status_code == second.status_code == 200
    assert first.json() == second.json()
    assert first.json()["scope"] == "product" and first.json()["user"]["has_password"] is True
    assert PASSWORD not in first.text and "scrypt$" not in first.text
    conflict = await password_login(auth_env, key=key, password=NEW_PASSWORD)
    assert conflict.status_code == 409 and conflict.json()["error"]["code"] == "idempotency_conflict"
    async with auth_env[1]() as db:
        assert (
            await db.scalar(select(func.count()).select_from(AuthSession).where(AuthSession.user_id == uid))
            == 1
        )
        assert await db.scalar(select(func.count()).select_from(OutboxJob)) == 0
        stored = await db.scalar(select(AuthIdempotency).where(AuthIdempotency.scope == "password_login"))
        assert PASSWORD not in stored.request_hash and PASSWORD not in stored.response_cipher


@pytest.mark.asyncio
async def test_unknown_no_password_deleted_and_wrong_password_have_same_failure(auth_env):
    await account(auth_env)
    await account(auth_env, address="no-password@example.com", password=None)
    await account(auth_env, address="deleting@example.com", status="deleting")
    responses = [
        await password_login(auth_env, address="unknown@example.com"),
        await password_login(auth_env, address="no-password@example.com"),
        await password_login(auth_env, address="deleting@example.com"),
        await password_login(auth_env, password=NEW_PASSWORD),
    ]
    assert {response.status_code for response in responses} == {401}
    assert all(response.json() == responses[0].json() for response in responses)
    assert responses[0].json()["error"]["code"] == "invalid_credentials"
    async with auth_env[1]() as db:
        assert await db.scalar(select(func.count()).select_from(AuthSession)) == 0
        counters = list((await db.scalars(select(RateLimitBucket))).all())
        assert sum(row.count for row in counters if row.key.startswith("password_ip:")) == 4


@pytest.mark.asyncio
async def test_failed_password_budget_persists_across_requests(auth_env):
    for _ in range(10):
        response = await password_login(auth_env, address="unknown@example.com")
        assert response.status_code == 401
    response = await password_login(auth_env, address="unknown@example.com")
    assert response.status_code == 429 and int(response.headers["retry-after"]) > 0
    async with auth_env[1]() as db:
        row = await db.scalar(
            select(RateLimitBucket).where(RateLimitBucket.key.like("password_login_account:%"))
        )
        assert row.count == 11


@pytest.mark.asyncio
async def test_banned_and_onboarding_password_sessions_keep_existing_gates(auth_env):
    await account(auth_env, status="banned")
    response = await password_login(auth_env)
    assert response.json()["scope"] == "account_limited"
    auth = headers(response)
    assert (await auth_env[0].patch("/v1/me", json={"username": "new_name"}, headers=auth)).status_code == 403
    refreshed = await auth_env[0].post(
        "/v1/auth/refresh",
        json={
            "refresh_token": response.json()["refresh_token"],
            "refresh_request_id": str(uuid4()),
        },
    )
    assert refreshed.status_code == 200 and refreshed.json()["scope"] == "account_limited"
    await account(auth_env, address="fresh@example.com", onboard=False)
    response = await password_login(auth_env, address="fresh@example.com")
    assert response.json()["scope"] == "onboarding" and response.json()["user"]["role"] == "user"


@pytest.mark.asyncio
async def test_password_reauth_is_bound_to_session_operation_expiry_and_single_use(auth_env):
    uid = await account(auth_env)
    first, second = await password_login(auth_env), await password_login(auth_env)
    auth = headers(first)
    key = str(uuid4())
    result = await proof(auth_env, auth, key=key)
    retry = await proof(auth_env, auth, key=key)
    assert result.status_code == 200 and result.json() == retry.json()
    raw = result.json()["reauth_proof"]
    async with auth_env[1]() as db:
        user = await db.get(User, uid)
        sessions = list(
            (
                await db.scalars(
                    select(AuthSession).where(AuthSession.user_id == uid).order_by(AuthSession.created_at)
                )
            ).all()
        )
        from app.core.errors import AppError

        with pytest.raises(AppError, match="Подтвердите"):
            await consume_reauth(db, user, sessions[1], raw)
        with pytest.raises(AppError):
            await consume_reauth(db, user, sessions[0], raw, "change_password")
        row = await db.scalar(select(ReauthProof))
        row.expires_at = utcnow() - timedelta(seconds=1)
        with pytest.raises(AppError):
            await consume_reauth(db, user, sessions[0], raw)
        row.expires_at = utcnow() + timedelta(minutes=1)
        await consume_reauth(db, user, sessions[0], raw)
        with pytest.raises(AppError):
            await consume_reauth(db, user, sessions[0], raw)
    assert headers(second)


@pytest.mark.asyncio
async def test_password_change_revokes_other_sessions_old_cache_and_proofs(auth_env):
    uid = await account(auth_env)
    old_key = str(uuid4())
    old = await password_login(auth_env, key=old_key)
    current = await password_login(auth_env)
    auth = headers(current)
    wrong_operation = await proof(auth_env, auth)
    rejected = await auth_env[0].post(
        "/v1/me/password",
        headers={**auth, "Idempotency-Key": str(uuid4())},
        json={
            "password": NEW_PASSWORD,
            "reauth_proof": wrong_operation.json()["reauth_proof"],
        },
    )
    assert rejected.status_code == 403
    confirmed = await proof(auth_env, auth, "change_password")
    key = str(uuid4())
    body = {"password": NEW_PASSWORD, "reauth_proof": confirmed.json()["reauth_proof"]}
    response = await auth_env[0].post("/v1/me/password", headers={**auth, "Idempotency-Key": key}, json=body)
    assert response.status_code == 200 and response.json()["has_password"]
    retry = await auth_env[0].post("/v1/me/password", headers={**auth, "Idempotency-Key": key}, json=body)
    assert retry.status_code == 200 and retry.json() == response.json()
    assert (await auth_env[0].get("/v1/me", headers=headers(old))).status_code == 401
    assert (await auth_env[0].get("/v1/me", headers=auth)).status_code == 200
    assert (await password_login(auth_env, key=old_key)).status_code == 401
    assert (await password_login(auth_env, password=NEW_PASSWORD)).status_code == 200
    async with auth_env[1]() as db:
        user = await db.get(User, uid)
        assert verify_password(NEW_PASSWORD, user.password_hash)
        assert await db.scalar(select(func.count()).select_from(ReauthProof)) == 0


@pytest.mark.asyncio
async def test_initial_password_requires_fresh_otp_operation_proof(auth_env):
    _, auth = await login(auth_env)
    rejected = await auth_env[0].post(
        "/v1/me/password",
        headers={**auth, "Idempotency-Key": str(uuid4())},
        json={
            "password": PASSWORD,
            "reauth_proof": "x" * 43,
        },
    )
    assert rejected.status_code == 403
    requested = await auth_env[0].post(
        "/v1/auth/reauth/request",
        headers={**auth, "Idempotency-Key": str(uuid4())},
        json={"operation": "change_password"},
    )
    assert requested.status_code == 200
    async with auth_env[1]() as db:
        job = await db.scalar(
            select(OutboxJob).where(OutboxJob.reference_id == UUID(requested.json()["challenge_id"]))
        )
        payload = decrypt_payload(job.payload_cipher)
        assert payload["purpose"] == "change_password" and "пароля" in payload["message"]["subject"]
    confirmed = await auth_env[0].post(
        "/v1/auth/reauth/verify",
        headers={**auth, "Idempotency-Key": str(uuid4())},
        json={
            "challenge_id": requested.json()["challenge_id"],
            "code": payload["code"],
        },
    )
    assert confirmed.status_code == 200 and confirmed.json()["operation"] == "change_password"
    response = await auth_env[0].post(
        "/v1/me/password",
        headers={**auth, "Idempotency-Key": str(uuid4())},
        json={
            "password": PASSWORD,
            "reauth_proof": confirmed.json()["reauth_proof"],
        },
    )
    assert response.status_code == 200 and response.json()["has_password"] is True
    assert (await password_login(auth_env, address="person@example.com")).status_code == 200


@pytest.mark.asyncio
async def test_password_delete_works_without_email_and_hash_is_erased_immediately(
    auth_env, monkeypatch, tmp_path
):
    monkeypatch.setattr(settings, "deletion_journal_path", str(tmp_path / "deletions.jsonl"))
    monkeypatch.setattr(settings, "deletion_journal_database_url", "")
    auth_env[0]._transport.app.include_router(admin_router)
    uid = await account(auth_env)
    auth = headers(await password_login(auth_env))
    confirmed = await proof(auth_env, auth)
    response = await auth_env[0].request(
        "DELETE",
        "/v1/me",
        headers=auth,
        json={
            "reauth_proof": confirmed.json()["reauth_proof"],
        },
    )
    assert response.status_code == 200
    async with auth_env[1]() as db:
        user = await db.get(User, uid)
        assert user.status == "deleting" and user.password_hash is None
        assert (
            await db.scalar(select(func.count()).select_from(OutboxJob).where(OutboxJob.kind == "email_otp"))
            == 0
        )
        job = await db.scalar(select(DeletionJob).where(DeletionJob.user_id == uid))
        await purge_account(db, job)
        await db.commit()
        assert user.status == "deleted" and user.password_hash is None
    assert (await password_login(auth_env)).status_code == 401
    assert (await auth_env[0].get("/v1/me", headers=auth)).status_code == 401


@pytest.mark.asyncio
async def test_operator_account_is_ordinary_and_refuses_existing_identity(auth_env):
    _, sessions, city, district = auth_env
    async with sessions() as db:
        user = await create_account(
            db,
            email="review@example.com",
            username="review_account",
            city_id=city,
            district_id=district,
            password=PASSWORD,
        )
        await db.commit()
        assert user.role == "user" and not user.is_test and user.onboarding_completed_at is None
        assert await db.scalar(select(AuditEntry).where(AuditEntry.target_id == user.id))
    response = await password_login(auth_env, address="review@example.com")
    assert response.status_code == 200 and response.json()["scope"] == "onboarding"
    async with sessions() as db:
        with pytest.raises(ValueError, match="already exists"):
            await create_account(
                db,
                email="review@example.com",
                username="review_other",
                city_id=city,
                district_id=district,
                password=NEW_PASSWORD,
            )
        await db.rollback()
        assert verify_password(PASSWORD, (await db.get(User, user.id)).password_hash)


def test_operator_password_file_rejects_shared_permissions_and_preserves_spaces(tmp_path):
    path = tmp_path / "password"
    path.write_text(" a private long passphrase \n")
    path.chmod(0o600)
    assert read_password(path) == " a private long passphrase "
    path.chmod(0o644)
    with pytest.raises(ValueError, match="owner-only"):
        read_password(path)


@pytest.mark.asyncio
async def test_ip_limit_rejects_before_expensive_password_work(auth_env, monkeypatch):
    from unittest.mock import AsyncMock
    from app.modules.auth.service import rate_limit

    verify = AsyncMock()
    monkeypatch.setattr("app.modules.auth.service.password_verify_async", verify)
    async with auth_env[1]() as db:
        for _ in range(60):
            await rate_limit(db, "password_ip", "127.0.0.1", 60, 900)
        await db.commit()
    response = await password_login(auth_env)
    assert response.status_code == 429
    verify.assert_not_awaited()


@pytest.mark.asyncio
async def test_real_app_validation_does_not_echo_password_or_injected_role():
    import httpx
    from app.main import app

    secret = "too-long-private-password-" * 10
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        response = await client.post(
            "/v1/auth/password/login",
            json={
                "email": "person@example.com",
                "password": secret,
                "role": "admin",
            },
            headers={"Idempotency-Key": str(uuid4())},
        )
    assert response.status_code == 422
    assert secret not in response.text and "person@example.com" not in response.text
    assert set(response.json()["error"]["field_errors"]) == {"password", "role"}


@pytest.mark.asyncio
async def test_refresh_retry_after_mobile_timeout_keeps_session_valid(auth_env):
    await account(auth_env)
    first = await password_login(auth_env)
    request = {"refresh_token": first.json()["refresh_token"], "refresh_request_id": str(uuid4())}
    response = await auth_env[0].post("/v1/auth/refresh", json=request)
    assert response.status_code == 200
    assert settings.token_retry_seconds >= 180
    async with auth_env[1]() as db:
        record = await db.scalar(select(AuthIdempotency).where(AuthIdempotency.scope == "refresh"))
        # A response can be lost after the iOS 120-second request timeout.
        record.expires_at -= timedelta(seconds=130)
        await db.commit()
    retried = await auth_env[0].post("/v1/auth/refresh", json=request)
    assert retried.status_code == 200 and retried.json() == response.json()
    assert (await auth_env[0].get("/v1/me", headers=headers(retried))).status_code == 200


@pytest.mark.asyncio
async def test_operator_preassigned_username_is_available_only_to_its_owner(auth_env):
    uid = await account(auth_env)
    async with auth_env[1]() as db:
        username = (await db.get(User, uid)).username
    path = f"/v1/usernames/{username}/availability"
    assert (await auth_env[0].get(path)).json() == {"available": False}
    auth = headers(await password_login(auth_env))
    assert (await auth_env[0].get(path, headers=auth)).json() == {"available": True}
    await account(auth_env, address="other@example.com")
    other = headers(await password_login(auth_env, address="other@example.com"))
    assert (await auth_env[0].get(path, headers=other)).json() == {"available": False}
