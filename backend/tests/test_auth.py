"""PostgreSQL integration tests. Each test uses an isolated schema in TEST_DATABASE_URL."""

import asyncio
from datetime import timedelta
from uuid import uuid4
from unittest.mock import AsyncMock
import httpx
import pytest
import pytest_asyncio
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from sqlalchemy import select, text
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine
from app.core.config import Settings, settings
from app.core.errors import AppError
from app.core.security import decrypt_payload, normalize_answer, answer_hash
from app.db.base import Base, utcnow
from app.db.session import get_db
from app.modules.auth.models import AuthChallenge, AuthSession, City, District, OutboxJob, ReauthProof, User
from app.modules.auth.router import router
from app.modules.auth.service import consume_reauth
from app.modules.product.models import Notification


@pytest_asyncio.fixture
async def auth_env(monkeypatch):
    assert settings.app_env in {"development", "test"}, (
        "Auth tests are disabled outside local/test environments"
    )
    assert settings.test_database_url != settings.database_url, "Tests require an isolated test database"
    schema = "auth_" + uuid4().hex
    control = create_async_engine(settings.test_database_url)
    async with control.begin() as conn:
        await conn.execute(text(f"CREATE SCHEMA {schema}"))
    engine = create_async_engine(
        settings.test_database_url,
        connect_args={"server_settings": {"search_path": schema + ",public"}},
        execution_options={"schema_translate_map": {None: schema}},
    )
    sessions = async_sessionmaker(engine, expire_on_commit=False, autoflush=False)
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    city_id, district_id = uuid4(), uuid4()
    async with sessions() as db:
        db.add(City(id=city_id, name="Алматы"))
        await db.flush()
        db.add(
            District(id=district_id, city_id=city_id, name="Бостандыкский", latitude=43.20, longitude=76.90)
        )
        await db.commit()
    app = FastAPI()
    app.include_router(router, prefix="/v1")

    async def test_db():
        async with sessions() as db:
            try:
                yield db
                await db.commit()
            except BaseException:
                await db.rollback()
                raise

    app.dependency_overrides[get_db] = test_db

    @app.exception_handler(AppError)
    async def handle_error(request: Request, exc: AppError):
        return JSONResponse(
            {"error": {"code": exc.code, "message": exc.message, "field_errors": exc.field_errors}},
            status_code=exc.status,
            headers=exc.headers,
        )

    monkeypatch.setattr(settings, "otp_resend_seconds", 0)
    monkeypatch.setattr(settings, "otp_email_hour_limit", 100)
    monkeypatch.setattr(settings, "otp_email_day_limit", 100)
    monkeypatch.setattr(settings, "otp_ip_hour_limit", 1000)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        yield client, sessions, city_id, district_id
    await engine.dispose()
    async with control.begin() as conn:
        await conn.execute(text(f"DROP SCHEMA {schema} CASCADE"))
    await control.dispose()


async def request_challenge(env, email="person@example.com", key=None):
    client, sessions, _, _ = env
    key = key or str(uuid4())
    response = await client.post(
        "/v1/auth/email/request", json={"email": email}, headers={"Idempotency-Key": key}
    )
    assert response.status_code == 200, response.json()
    challenge = response.json()
    from uuid import UUID

    async with sessions() as db:
        job = await db.scalar(
            select(OutboxJob).where(OutboxJob.reference_id == UUID(challenge["challenge_id"]))
        )
        payload = decrypt_payload(job.payload_cipher)
    return challenge, payload["code"]


async def login(env, email="person@example.com", onboard=True):
    client, _, city_id, district_id = env
    challenge, code = await request_challenge(env, email)
    response = await client.post(
        "/v1/auth/email/verify",
        json={"challenge_id": challenge["challenge_id"], "code": code},
        headers={"Idempotency-Key": str(uuid4())},
    )
    assert response.status_code == 200, response.json()
    tokens = response.json()
    headers = {"Authorization": "Bearer " + tokens["access_token"]}
    if onboard:
        response = await client.post(
            "/v1/me/onboarding",
            headers=headers,
            json={
                "username": "u" + uuid4().hex[:12],
                "city_id": str(city_id),
                "district_id": str(district_id),
                "adult_confirmed": True,
                "terms_accepted": True,
                "terms_version": settings.terms_version,
            },
        )
        assert response.status_code == 200, response.json()
    return tokens, headers


@pytest.mark.asyncio
async def test_request_encrypts_code_and_does_not_expose_it(auth_env, monkeypatch):
    monkeypatch.setattr("app.modules.auth.service.secrets.randbelow", lambda maximum: 7)
    challenge, code = await request_challenge(auth_env)
    assert code == "000007"
    assert "code" not in challenge and "email" not in challenge
    client, sessions, _, _ = auth_env
    async with sessions() as db:
        job = await db.scalar(select(OutboxJob))
        record = await db.scalar(select(AuthChallenge))
        assert "000007" not in job.payload_cipher
        assert record.code_hmac != code and len(record.code_hmac) == 64
    result = await client.post(
        "/v1/auth/email/verify",
        json={"challenge_id": challenge["challenge_id"], "code": code},
        headers={"Idempotency-Key": str(uuid4())},
    )
    assert result.status_code == 200
    assert result.json()["scope"] == "onboarding"


@pytest.mark.asyncio
async def test_wrong_attempts_persist_and_lock(auth_env):
    client, sessions, _, _ = auth_env
    challenge, code = await request_challenge(auth_env)
    wrong = "111111" if code != "111111" else "222222"
    for _ in range(5):
        response = await client.post(
            "/v1/auth/email/verify",
            json={"challenge_id": challenge["challenge_id"], "code": wrong},
            headers={"Idempotency-Key": str(uuid4())},
        )
        assert response.status_code == 422
    async with sessions() as db:
        record = await db.scalar(select(AuthChallenge))
        assert record.attempts == 5 and record.status == "locked" and record.code_hmac is None
    response = await client.post(
        "/v1/auth/email/verify",
        json={"challenge_id": challenge["challenge_id"], "code": code},
        headers={"Idempotency-Key": str(uuid4())},
    )
    assert response.status_code == 422
    assert response.json()["error"]["code"] == "code_expired"


@pytest.mark.asyncio
async def test_verify_concurrency_is_idempotent(auth_env):
    client, sessions, _, _ = auth_env
    challenge, code = await request_challenge(auth_env)
    body = {"challenge_id": challenge["challenge_id"], "code": code}
    key = str(uuid4())
    first, second = await asyncio.gather(
        *[client.post("/v1/auth/email/verify", json=body, headers={"Idempotency-Key": key}) for _ in range(2)]
    )
    assert first.status_code == second.status_code == 200
    assert first.json()["refresh_token"] == second.json()["refresh_token"]
    async with sessions() as db:
        assert len((await db.scalars(select(AuthSession))).all()) == 1
    third = await client.post("/v1/auth/email/verify", json=body, headers={"Idempotency-Key": str(uuid4())})
    assert third.status_code == 422


@pytest.mark.asyncio
async def test_new_challenge_invalidates_old(auth_env):
    client, sessions, _, _ = auth_env
    first, first_code = await request_challenge(auth_env)
    await request_challenge(auth_env)
    response = await client.post(
        "/v1/auth/email/verify",
        json={"challenge_id": first["challenge_id"], "code": first_code},
        headers={"Idempotency-Key": str(uuid4())},
    )
    assert response.status_code == 422
    async with sessions() as db:
        jobs = (await db.scalars(select(OutboxJob).order_by(OutboxJob.created_at))).all()
        assert jobs[0].state == "cancelled" and jobs[0].payload_cipher is None


@pytest.mark.asyncio
async def test_onboarding_gates_product_and_rejects_role_injection(auth_env):
    client, _, city_id, district_id = auth_env
    tokens, headers = await login(auth_env, onboard=False)
    assert (await client.get("/v1/me/settings", headers=headers)).status_code == 403
    body = {
        "username": "Normal_User",
        "city_id": str(city_id),
        "district_id": str(district_id),
        "adult_confirmed": False,
        "terms_accepted": True,
        "terms_version": settings.terms_version,
    }
    assert (await client.post("/v1/me/onboarding", headers=headers, json=body)).status_code == 422
    body["adult_confirmed"] = True
    response = await client.post("/v1/me/onboarding", headers=headers, json=body)
    assert response.status_code == 200 and response.json()["username"] == "normal_user"
    assert (await client.get("/v1/me/settings", headers=headers)).status_code == 200
    response = await client.patch("/v1/me", headers=headers, json={"role": "admin"})
    assert response.status_code == 422


@pytest.mark.asyncio
async def test_refresh_retry_and_reuse_revoke_family(auth_env):
    client, _, _, _ = auth_env
    tokens, headers = await login(auth_env)
    body = {"refresh_token": tokens["refresh_token"], "refresh_request_id": str(uuid4())}
    first, retry = await asyncio.gather(*[client.post("/v1/auth/refresh", json=body) for _ in range(2)])
    assert first.status_code == retry.status_code == 200
    assert first.json()["refresh_token"] == retry.json()["refresh_token"]
    body["refresh_request_id"] = str(uuid4())
    assert (await client.post("/v1/auth/refresh", json=body)).status_code == 401
    assert (await client.get("/v1/me", headers=headers)).status_code == 401
    assert (
        await client.get("/v1/me", headers={"Authorization": "Bearer " + first.json()["access_token"]})
    ).status_code == 401


@pytest.mark.asyncio
async def test_updated_terms_gate_product_and_keep_profile_and_district_cooldown(auth_env, monkeypatch):
    client, sessions, city_id, district_id = auth_env
    _, headers = await login(auth_env)
    before = (await client.get("/v1/me", headers=headers)).json()
    monkeypatch.setattr(settings, "terms_version", "next-test-version")
    blocked = await client.get("/v1/me/settings", headers=headers)
    assert blocked.status_code == 403 and blocked.json()["error"]["code"] == "terms_required"
    state = (await client.get("/v1/auth/session", headers=headers)).json()
    assert state["terms_version"] == "next-test-version"
    assert state["user"]["terms_version"] != state["terms_version"]
    body = {
        "username": before["username"],
        "city_id": str(city_id),
        "district_id": str(district_id),
        "adult_confirmed": True,
        "terms_accepted": True,
        "terms_version": state["terms_version"],
    }
    other_district = uuid4()
    async with sessions() as db:
        db.add(
            District(id=other_district, city_id=city_id, name="Другой район", latitude=43.22, longitude=76.92)
        )
        await db.commit()
    change = await client.post(
        "/v1/me/onboarding", headers=headers, json={**body, "district_id": str(other_district)}
    )
    assert change.status_code == 409 and change.json()["error"]["code"] == "district_change_limited"
    accepted = await client.post("/v1/me/onboarding", headers=headers, json=body)
    assert accepted.status_code == 200
    after = accepted.json()
    assert after["id"] == before["id"] and after["username"] == before["username"]
    assert after["district_changed_at"] == before["district_changed_at"]
    assert after["terms_version"] == "next-test-version"
    assert (await client.get("/v1/me/settings", headers=headers)).status_code == 200


@pytest.mark.asyncio
async def test_logout_all_revokes_independent_sessions_and_refresh_retry(auth_env):
    client, _, _, _ = auth_env
    _, first = await login(auth_env)
    second_tokens, second = await login(auth_env, onboard=False)
    rotation = {"refresh_token": second_tokens["refresh_token"], "refresh_request_id": str(uuid4())}
    assert (await client.post("/v1/auth/refresh", json=rotation)).status_code == 200
    assert (await client.post("/v1/auth/logout-all", headers=first)).status_code == 204
    assert (await client.get("/v1/me", headers=first)).status_code == 401
    assert (await client.get("/v1/me", headers=second)).status_code == 401
    assert (await client.post("/v1/auth/refresh", json=rotation)).status_code == 401


@pytest.mark.asyncio
async def test_logout_revokes_access_and_retry_cache(auth_env):
    client, _, _, _ = auth_env
    tokens, headers = await login(auth_env)
    body = {"refresh_token": tokens["refresh_token"], "refresh_request_id": str(uuid4())}
    fresh = await client.post("/v1/auth/refresh", json=body)
    assert fresh.status_code == 200
    assert (await client.post("/v1/auth/logout", headers=headers)).status_code == 204
    assert (await client.post("/v1/auth/refresh", json=body)).status_code == 401
    assert (await client.get("/v1/me", headers=headers)).status_code == 401


@pytest.mark.asyncio
async def test_banned_login_has_limited_scope_after_refresh(auth_env):
    client, sessions, _, _ = auth_env
    _, headers = await login(auth_env)
    async with sessions() as db:
        user = await db.scalar(select(User))
        user.status = "banned"
        await db.commit()
    assert (await client.get("/v1/me", headers=headers)).status_code == 401
    tokens, limited_headers = await login(auth_env, onboard=False)
    assert tokens["scope"] == "account_limited"
    assert (await client.get("/v1/me/settings", headers=limited_headers)).status_code == 403
    refreshed = await client.post(
        "/v1/auth/refresh",
        json={"refresh_token": tokens["refresh_token"], "refresh_request_id": str(uuid4())},
    )
    assert refreshed.status_code == 200 and refreshed.json()["scope"] == "account_limited"


@pytest.mark.asyncio
async def test_reauth_is_session_bound_and_consumed_once(auth_env):
    client, sessions, _, _ = auth_env
    _, headers = await login(auth_env)
    response = await client.post(
        "/v1/auth/reauth/request",
        headers={**headers, "Idempotency-Key": str(uuid4())},
        json={"operation": "delete_account"},
    )
    assert response.status_code == 200
    challenge_id = response.json()["challenge_id"]
    from uuid import UUID

    async with sessions() as db:
        job = await db.scalar(select(OutboxJob).where(OutboxJob.reference_id == UUID(challenge_id)))
        code = decrypt_payload(job.payload_cipher)["code"]
    response = await client.post(
        "/v1/auth/reauth/verify",
        headers={**headers, "Idempotency-Key": str(uuid4())},
        json={"challenge_id": challenge_id, "code": code},
    )
    assert response.status_code == 200
    proof = response.json()["reauth_proof"]
    async with sessions() as db:
        record = await db.scalar(select(ReauthProof))
        user = await db.get(User, record.user_id)
        session = await db.get(AuthSession, record.session_id)
        other = AuthSession(
            id=uuid4(), user_id=user.id, scope="product", expires_at=utcnow() + timedelta(days=1)
        )
        with pytest.raises(AppError):
            await consume_reauth(db, user, other, proof)
        await consume_reauth(db, user, session, proof)
        await db.commit()
        with pytest.raises(AppError):
            await consume_reauth(db, user, session, proof)


@pytest.mark.asyncio
async def test_worker_lease_fences_old_owner(auth_env, monkeypatch):
    from app.jobs import worker

    _, sessions, _, _ = auth_env
    await request_challenge(auth_env)
    monkeypatch.setattr(worker, "SessionLocal", sessions)
    delivery = AsyncMock()
    monkeypatch.setattr(worker, "send_otp", delivery)
    old = await worker.claim_job()
    async with sessions() as db:
        job = await db.get(OutboxJob, old.id)
        job.lease_until = utcnow() - timedelta(seconds=1)
        await db.commit()
    new = await worker.claim_job()
    assert new.lease_version > old.lease_version
    await worker.process_email(old)
    delivery.assert_not_awaited()
    await worker.process_email(new)
    delivery.assert_awaited_once()
    async with sessions() as db:
        job = await db.get(OutboxJob, old.id)
        assert job.state == "succeeded" and job.payload_cipher is None


def test_secret_answer_normalization_and_binding():
    assert normalize_answer("  ЁЖ  И\tЕж ") == "еж и еж"
    case_id = uuid4()
    assert answer_hash(case_id, 1, "ЕЖ") == answer_hash(case_id, 1, "ёж")
    assert answer_hash(case_id, 1, "еж") != answer_hash(case_id, 2, "еж")


def test_production_requires_real_email_and_https():
    values = settings.model_dump()
    values.update(app_env="production", email_provider="smtp")
    with pytest.raises(ValueError):
        Settings(**values)
    values.update(
        email_provider="resend",
        resend_api_key="configured-for-validation",
        public_web_url="https://findudu.kz",
        api_public_url="https://api.findudu.kz",
        email_from="Niti <noreply@findudu.kz>",
        support_email="support@findudu.kz",
        dev_seed_enabled=False,
        legal_operator_name="Test operator for configuration validation",
        legal_operator_address="Test postal address for configuration validation",
    )
    assert Settings(**values).app_env == "production"
    for invalid in ("", "missing-at", "noreply@example.com", "Niti <noreply@findudu.TEST>"):
        with pytest.raises(ValueError):
            Settings(**{**values, "email_from": invalid})
    for invalid in ("http://api.findudu.kz", "https://", "https://secret@api.findudu.kz"):
        with pytest.raises(ValueError):
            Settings(**{**values, "api_public_url": invalid})


@pytest.mark.asyncio
async def test_transient_email_failure_retries_same_payload(auth_env, monkeypatch):
    from app.jobs import worker
    from app.integrations.email import DeliveryError

    _, sessions, _, _ = auth_env
    await request_challenge(auth_env)
    monkeypatch.setattr(worker, "SessionLocal", sessions)
    monkeypatch.setattr(worker, "send_otp", AsyncMock(side_effect=DeliveryError("resend_503")))
    assert await worker.run_once()
    async with sessions() as db:
        job = await db.scalar(select(OutboxJob))
        first_payload = job.payload_cipher
        assert job.state == "pending" and job.attempts == 1 and first_payload
        job.next_attempt_at = utcnow() - timedelta(seconds=1)
        await db.commit()
    sender = AsyncMock()
    monkeypatch.setattr(worker, "send_otp", sender)
    assert await worker.run_once()
    async with sessions() as db:
        job = await db.scalar(select(OutboxJob))
        challenge = await db.scalar(select(AuthChallenge))
        assert job.state == "succeeded" and job.payload_cipher is None
        assert challenge.delivery_state == "sent"
        assert sender.call_args.args[1] == decrypt_payload(first_payload)["code"]


@pytest.mark.asyncio
async def test_cleanup_removes_expired_payload_and_terminal_email(auth_env, monkeypatch):
    from app.jobs import worker
    from app.modules.auth.models import AuthIdempotency

    _, sessions, _, _ = auth_env
    await request_challenge(auth_env)
    monkeypatch.setattr(worker, "SessionLocal", sessions)
    async with sessions() as db:
        challenge = await db.scalar(select(AuthChallenge))
        challenge.expires_at = utcnow() - timedelta(minutes=1)
        record = await db.scalar(select(AuthIdempotency))
        record.expires_at = utcnow() - timedelta(seconds=1)
        await db.commit()
    await worker.cleanup_auth()
    async with sessions() as db:
        challenge = await db.scalar(select(AuthChallenge))
        assert challenge.status == "expired" and challenge.code_hmac is None
        job = await db.scalar(select(OutboxJob).where(OutboxJob.kind == "email_otp"))
        assert job.payload_cipher is None and job.state == "cancelled"
        assert await db.scalar(select(AuthIdempotency)) is None
        challenge.terminal_at = utcnow() - timedelta(days=1, seconds=1)
        await db.commit()
    await worker.cleanup_auth()
    async with sessions() as db:
        challenge = await db.scalar(select(AuthChallenge))
        assert challenge.email is None


@pytest.mark.asyncio
async def test_apns_payload_is_neutral_and_unregistered_device_disabled(auth_env, monkeypatch):
    from app.integrations import apns
    from app.modules.auth.models import DeviceToken

    client, sessions, _, _ = auth_env
    tokens, headers = await login(auth_env)
    monkeypatch.setattr(settings, "apns_enabled", True)
    monkeypatch.setattr(settings, "apns_topic", "test.findudu")
    monkeypatch.setattr(settings, "apns_environment", "sandbox")
    monkeypatch.setattr(apns, "SessionLocal", sessions)
    monkeypatch.setattr(apns, "provider_token", lambda: "test-provider-token")
    status = "/v1/me/devices/status"
    assert (await client.get(status, params={"environment": "sandbox"}, headers=headers)).json() == {
        "available": True
    }
    assert (await client.get(status, params={"environment": "production"}, headers=headers)).json() == {
        "available": False
    }
    with monkeypatch.context() as context:
        context.setattr(settings, "apns_enabled", False)
        assert (await client.get(status, params={"environment": "sandbox"}, headers=headers)).json() == {
            "available": False
        }
    device_id = uuid4()
    response = await client.put(
        "/v1/me/devices/" + str(device_id),
        headers=headers,
        json={"token": "ab" * 32, "environment": "sandbox"},
    )
    assert response.status_code == 204
    from uuid import UUID

    user_id = UUID(tokens["user"]["id"])
    notification_id = uuid4()
    async with sessions() as db:
        db.add(
            Notification(
                id=notification_id,
                recipient_id=user_id,
                type="hint",
                title="PRIVATE CONTENT MUST NOT ENTER PUSH",
                source_event="test:" + str(notification_id),
            )
        )
        await db.flush()
        await apns.queue_push(db, user_id, notification_id)
        await db.commit()
        job = await db.scalar(select(OutboxJob).where(OutboxJob.kind == "push"))
    requests = []

    def transport(request):
        requests.append(request)
        assert b"PRIVATE CONTENT" not in request.content
        assert str(notification_id).encode() in request.content
        return httpx.Response(410, json={"reason": "Unregistered"})

    original_client = httpx.AsyncClient
    monkeypatch.setattr(
        apns.httpx,
        "AsyncClient",
        lambda **kwargs: original_client(**kwargs, transport=httpx.MockTransport(transport)),
    )
    await apns.process_push(job)
    assert len(requests) == 1
    async with sessions() as db:
        device = await db.scalar(select(DeviceToken).where(DeviceToken.device_id == device_id))
        assert device.enabled is False


@pytest.mark.asyncio
async def test_apns_reassigned_binding_drops_old_notification(auth_env, monkeypatch):
    from app.integrations import apns
    from app.modules.auth.models import DeviceToken

    client, sessions, _, _ = auth_env
    tokens, headers = await login(auth_env)
    monkeypatch.setattr(settings, "apns_enabled", True)
    monkeypatch.setattr(settings, "apns_topic", "test.findudu")
    monkeypatch.setattr(settings, "apns_environment", "sandbox")
    monkeypatch.setattr(apns, "SessionLocal", sessions)
    device_id = uuid4()
    assert (
        await client.put(
            "/v1/me/devices/" + str(device_id),
            headers=headers,
            json={"token": "cd" * 32, "environment": "sandbox"},
        )
    ).status_code == 204
    from uuid import UUID

    user_id = UUID(tokens["user"]["id"])
    async with sessions() as db:
        notification = Notification(
            recipient_id=user_id, type="hint", title="New hint", source_event=str(uuid4())
        )
        db.add(notification)
        await db.flush()
        await apns.queue_push(db, user_id, notification.id)
        await db.commit()
        job = await db.scalar(select(OutboxJob).where(OutboxJob.kind == "push"))
        device = await db.scalar(select(DeviceToken).where(DeviceToken.device_id == device_id))
        device.enabled = False
        await db.commit()
    transport = AsyncMock()
    monkeypatch.setattr(apns, "provider_token", transport)
    await apns.process_push(job)
    transport.assert_not_called()


@pytest.mark.asyncio
async def test_resend_retries_keep_exact_provider_payload(monkeypatch):
    from app.integrations import email

    monkeypatch.setattr(settings, "email_provider", "resend")
    monkeypatch.setattr(settings, "resend_api_key", "test-key")
    responses = iter([429, 503, 200, 400])
    requests = []

    def transport(request):
        requests.append(request)
        return httpx.Response(next(responses), json={"id": "test-message"})

    original_client = httpx.AsyncClient
    monkeypatch.setattr(
        email.httpx,
        "AsyncClient",
        lambda **kwargs: original_client(**kwargs, transport=httpx.MockTransport(transport)),
    )
    payload = email.build_otp_message("person@example.com", "000007", "delete_account")
    for _ in range(2):
        with pytest.raises(email.DeliveryError) as exc:
            await email.send_otp("person@example.com", "000007", "stable-key", message=payload)
        assert exc.value.retryable
    await email.send_otp("person@example.com", "000007", "stable-key", message=payload)
    assert len({request.content for request in requests}) == 1
    assert all(request.headers["Idempotency-Key"] == "stable-key" for request in requests)
    with pytest.raises(email.DeliveryError) as exc:
        await email.send_otp("person@example.com", "000007", "stable-key", message=payload)
    assert exc.value.retryable is False


@pytest.mark.asyncio
async def test_resend_timeout_is_retryable_transport_failure(monkeypatch):
    from app.integrations import email

    monkeypatch.setattr(settings, "email_provider", "resend")

    def transport(request):
        raise httpx.ReadTimeout("timeout", request=request)

    original_client = httpx.AsyncClient
    monkeypatch.setattr(
        email.httpx,
        "AsyncClient",
        lambda **kwargs: original_client(**kwargs, transport=httpx.MockTransport(transport)),
    )
    with pytest.raises(httpx.ReadTimeout):
        await email.send_otp("person@example.com", "000007", "stable-key")


@pytest.mark.asyncio
async def test_resend_cooldown_and_same_request_retry(auth_env, monkeypatch):
    client, sessions, _, _ = auth_env
    monkeypatch.setattr(settings, "otp_resend_seconds", 60)
    key = str(uuid4())
    first = await client.post(
        "/v1/auth/email/request", json={"email": "person@example.com"}, headers={"Idempotency-Key": key}
    )
    same = await client.post(
        "/v1/auth/email/request", json={"email": "person@example.com"}, headers={"Idempotency-Key": key}
    )
    other = await client.post(
        "/v1/auth/email/request",
        json={"email": "person@example.com"},
        headers={"Idempotency-Key": str(uuid4())},
    )
    assert first.status_code == same.status_code == 200
    assert first.json()["challenge_id"] == same.json()["challenge_id"]
    assert other.status_code == 429 and int(other.headers["Retry-After"]) > 0
    async with sessions() as db:
        assert len((await db.scalars(select(OutboxJob))).all()) == 1


@pytest.mark.asyncio
async def test_expired_code_never_issues_session(auth_env):
    client, sessions, _, _ = auth_env
    challenge, code = await request_challenge(auth_env)
    async with sessions() as db:
        stored = await db.scalar(select(AuthChallenge))
        stored.expires_at = utcnow() - timedelta(seconds=1)
        await db.commit()
    result = await client.post(
        "/v1/auth/email/verify",
        json={"challenge_id": challenge["challenge_id"], "code": code},
        headers={"Idempotency-Key": str(uuid4())},
    )
    assert result.status_code == 422 and result.json()["error"]["code"] == "code_expired"
    async with sessions() as db:
        assert await db.scalar(select(AuthSession)) is None
