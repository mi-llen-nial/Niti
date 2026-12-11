from datetime import timedelta
from uuid import UUID
from typing import Literal
from fastapi import APIRouter, Depends, Header, Request, Response
from sqlalchemy import select, update
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.config import settings
from app.core.errors import AppError
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.deps import current_account, current_user, optional_account
from app.modules.auth.models import AuthChallenge, City, DeviceToken, District, User
from app.modules.auth.schemas import (
    AuthDTO,
    ChallengeDTO,
    DeviceRequest,
    EmailRequest,
    GeographyListDTO,
    OnboardingRequest,
    PasswordLoginRequest,
    PasswordReauthRequest,
    PasswordSetRequest,
    ProfilePatch,
    ReauthDTO,
    ReauthRequest,
    ReauthVerify,
    RefreshRequest,
    SessionDTO,
    SettingsPatch,
    UserDTO,
    VerifyRequest,
    valid_username,
)
from app.modules.auth.service import (
    challenge_dto,
    idempotency_key,
    lock_subject,
    lock_active_profile,
    password_login,
    password_reauth,
    rate_limit,
    request_code,
    revoke_sessions,
    rotate_refresh,
    set_password,
    user_dto,
    verify_login,
    verify_reauth,
)

router = APIRouter(tags=["Account"])


def client_ip(request: Request) -> str:
    # Uvicorn must only trust explicitly configured reverse proxies; never read arbitrary X-Forwarded-For here.
    return request.client.host if request.client else "unknown"


@router.post("/auth/email/request", response_model=ChallengeDTO)
async def email_request(
    body: EmailRequest,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await request_code(db, str(body.email), client_ip(request), idempotency_key(key))


@router.get("/auth/email/challenges/{challenge_id}/delivery", response_model=ChallengeDTO)
async def delivery(
    challenge_id: UUID, request: Request, db: AsyncSession = Depends(get_db, scope="function")
):
    await rate_limit(db, "delivery_ip", client_ip(request), 360, 600)
    challenge = await db.get(AuthChallenge, challenge_id)
    if not challenge:
        raise AppError(404, "not_found", "Запрос недоступен")
    result = challenge_dto(challenge)
    if challenge.status in {"superseded", "expired", "locked"} or challenge.expires_at <= utcnow():
        result["delivery_state"] = "expired"
    return result


@router.post("/auth/email/verify", response_model=AuthDTO)
async def email_verify(
    body: VerifyRequest,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await verify_login(
        db, body.challenge_id, body.code, client_ip(request), idempotency_key(key), body.device_label
    )


@router.post("/auth/refresh", response_model=AuthDTO)
async def refresh(body: RefreshRequest, db: AsyncSession = Depends(get_db, scope="function")):
    return await rotate_refresh(db, body.refresh_token, body.refresh_request_id)


@router.post("/auth/password/login", response_model=AuthDTO)
async def login_password(
    body: PasswordLoginRequest,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await password_login(
        db,
        str(body.email),
        body.password.get_secret_value(),
        client_ip(request),
        idempotency_key(key),
        body.device_label,
    )


@router.post("/auth/reauth/password", response_model=ReauthDTO)
async def reauth_password(
    body: PasswordReauthRequest,
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await password_reauth(
        db,
        user,
        request.state.auth_session,
        body.password.get_secret_value(),
        body.operation,
        client_ip(request),
        idempotency_key(key),
    )


@router.post("/me/password", response_model=UserDTO)
async def update_password(
    body: PasswordSetRequest,
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await set_password(
        db,
        user,
        request.state.auth_session,
        body.password.get_secret_value(),
        body.reauth_proof,
        idempotency_key(key),
    )


@router.get("/auth/session", response_model=SessionDTO)
async def session_info(request: Request, user: User = Depends(current_account)):
    return {
        "scope": request.state.auth_session.scope,
        "user": user_dto(user),
        "terms_version": settings.terms_version,
    }


@router.post("/auth/logout", status_code=204)
async def logout(
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await revoke_sessions(db, user.id, session_id=request.state.auth_session.id)
    return Response(status_code=204)


@router.post("/auth/logout-all", status_code=204)
async def logout_all(
    user: User = Depends(current_account), db: AsyncSession = Depends(get_db, scope="function")
):
    await revoke_sessions(db, user.id)
    return Response(status_code=204)


@router.post("/auth/reauth/request", response_model=ChallengeDTO)
async def reauth_request(
    body: ReauthRequest,
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await request_code(
        db,
        user.email,
        client_ip(request),
        idempotency_key(key),
        body.operation,
        user,
        request.state.auth_session,
    )


@router.post("/auth/reauth/verify", response_model=ReauthDTO)
async def reauth_verify(
    body: ReauthVerify,
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
    key: str | None = Header(None, alias="Idempotency-Key"),
):
    return await verify_reauth(
        db,
        user,
        request.state.auth_session,
        body.challenge_id,
        body.code,
        client_ip(request),
        idempotency_key(key),
    )


@router.get("/me", response_model=UserDTO)
async def me(user: User = Depends(current_account)):
    return user_dto(user)


async def validate_district(db: AsyncSession, city_id: UUID, district_id: UUID):
    city = await db.get(City, city_id)
    district = await db.get(District, district_id)
    if not city or not city.active or not district or district.city_id != city_id:
        raise AppError(422, "district_invalid", "Выберите район города", {"district_id": "Район не найден"})


async def assign_username(db: AsyncSession, user: User, username: str):
    await lock_subject(db, "username:" + username)
    owner = await db.scalar(select(User.id).where(User.username == username, User.id != user.id))
    if owner:
        raise AppError(409, "username_taken", "Ник уже занят", {"username": "Ник уже занят"})
    user.username = username


@router.post("/me/onboarding", response_model=UserDTO)
async def onboarding(
    body: OnboardingRequest,
    request: Request,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    if user.status != "active" or request.state.auth_session.scope not in {"onboarding", "product"}:
        raise AppError(403, "account_limited", "Действие недоступно")
    if not body.adult_confirmed or not body.terms_accepted or body.terms_version != settings.terms_version:
        raise AppError(
            422,
            "consent_required",
            "Подтвердите возраст и примите правила",
            {"terms_accepted": "Примите действующие правила", "adult_confirmed": "Сервис доступен с 18 лет"},
        )
    await lock_active_profile(db, user)
    await validate_district(db, body.city_id, body.district_id)
    if user.onboarding_completed_at and user.district_id != body.district_id:
        if user.district_changed_at and user.district_changed_at + timedelta(days=30) > utcnow():
            raise AppError(409, "district_change_limited", "Район можно менять раз в 30 дней")
    await assign_username(db, user, body.username)
    if user.district_id != body.district_id:
        user.district_changed_at = utcnow()
    user.city_id, user.district_id = body.city_id, body.district_id
    user.adult_confirmed_at = user.adult_confirmed_at or utcnow()
    user.terms_version, user.terms_accepted_at = body.terms_version, utcnow()
    user.onboarding_completed_at = user.onboarding_completed_at or utcnow()
    request.state.auth_session.scope = "product"
    await db.flush()
    return user_dto(user)


@router.patch("/me", response_model=UserDTO)
async def update_profile(
    body: ProfilePatch,
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await lock_active_profile(db, user)
    if body.username:
        await assign_username(db, user, body.username)
    if body.district_id or body.city_id:
        city_id, district_id = body.city_id or user.city_id, body.district_id or user.district_id
        await validate_district(db, city_id, district_id)
        if district_id != user.district_id:
            if user.district_changed_at and user.district_changed_at + timedelta(days=30) > utcnow():
                raise AppError(409, "district_change_limited", "Район можно менять раз в 30 дней")
            user.district_changed_at = utcnow()
            user.district_id = district_id
        user.city_id = city_id
    await db.flush()
    return user_dto(user)


@router.get("/me/settings")
async def get_settings(user: User = Depends(current_user)):
    return user.settings


@router.patch("/me/settings")
async def update_settings(
    body: SettingsPatch,
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await lock_active_profile(db, user)
    new = dict(user.settings or {})
    if body.theme is not None:
        new["theme"] = body.theme
    if body.notification_preferences is not None:
        new["notification_preferences"] = {
            **new.get("notification_preferences", {}),
            **body.notification_preferences,
        }
    user.settings = new
    return new


@router.get("/cities", response_model=GeographyListDTO)
async def cities(db: AsyncSession = Depends(get_db, scope="function")):
    rows = (await db.scalars(select(City).where(City.active.is_(True)).order_by(City.name))).all()
    return {
        "items": [
            {
                "id": x.id,
                "name": x.name,
                "latitude": x.latitude,
                "longitude": x.longitude,
                "timezone": x.timezone,
            }
            for x in rows
        ],
        "next_cursor": None,
        "has_more": False,
    }


@router.get("/cities/{city_id}/districts", response_model=GeographyListDTO)
async def districts(city_id: UUID, db: AsyncSession = Depends(get_db, scope="function")):
    rows = (
        await db.scalars(select(District).where(District.city_id == city_id).order_by(District.name))
    ).all()
    return {
        "items": [
            {
                "id": x.id,
                "city_id": x.city_id,
                "name": x.name,
                "latitude": x.latitude,
                "longitude": x.longitude,
            }
            for x in rows
        ],
        "next_cursor": None,
        "has_more": False,
    }


@router.get("/usernames/{username}/availability")
async def username_availability(
    username: str,
    request: Request,
    db: AsyncSession = Depends(get_db, scope="function"),
    user: User | None = Depends(optional_account),
):
    await rate_limit(db, "username_ip", client_ip(request), 120, 600)
    try:
        normalized = valid_username(username)
    except ValueError:
        return {"available": False}
    exists = await db.scalar(select(User.id).where(User.username == normalized))
    return {"available": exists is None or (user is not None and exists == user.id)}


@router.get("/me/devices/status")
async def push_status(
    environment: Literal["sandbox", "production"], user: User = Depends(current_user)
) -> dict[str, bool]:
    from app.integrations.apns import provider_available

    return {"available": provider_available(environment)}


@router.put("/me/devices/{device_id}", status_code=204)
async def register_device(
    device_id: UUID,
    body: DeviceRequest,
    request: Request,
    user: User = Depends(current_user),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    if settings.apns_enabled and body.environment not in settings.apns_environments:
        raise AppError(409, "push_environment_unavailable", "Push для этой сборки пока недоступен")
    topic = settings.apns_topic or settings.ios_bundle_id or "local.findudu"
    await db.execute(update(DeviceToken).where(DeviceToken.device_id == device_id).values(enabled=False))
    stmt = insert(DeviceToken).values(
        device_id=device_id,
        user_id=user.id,
        session_id=request.state.auth_session.id,
        token=body.token.lower(),
        environment=body.environment,
        topic=topic,
        enabled=True,
    )
    await db.execute(
        stmt.on_conflict_do_update(
            index_elements=["token", "environment", "topic"],
            set_={
                "device_id": device_id,
                "user_id": user.id,
                "session_id": request.state.auth_session.id,
                "enabled": True,
            },
        )
    )
    return Response(status_code=204)


@router.delete("/me/devices/{device_id}", status_code=204)
async def unregister_device(
    device_id: UUID,
    user: User = Depends(current_account),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    await db.execute(
        update(DeviceToken)
        .where(DeviceToken.device_id == device_id, DeviceToken.user_id == user.id)
        .values(enabled=False)
    )
    return Response(status_code=204)
