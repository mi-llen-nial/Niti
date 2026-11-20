from uuid import UUID
import jwt
from fastapi import Depends, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from app.core.config import settings
from app.core.errors import AppError
from app.core.security import decode_access
from app.db.base import utcnow
from app.db.session import get_db
from app.modules.auth.models import AuthSession, User

bearer = HTTPBearer(auto_error=False)


def valid_session(session: AuthSession | None, user: User | None) -> bool:
    if session is None or user is None or session.revoked_at or session.expires_at <= utcnow():
        return False
    if user.status in {"deleting", "deleted"}:
        return False
    if user.status == "banned" and session.scope != "account_limited":
        return False
    return True


async def current_account(
    request: Request,
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer),
    db: AsyncSession = Depends(get_db, scope="function"),
) -> User:
    if credentials is None:
        raise AppError(401, "authentication_required", "Войдите в аккаунт")
    try:
        claims = decode_access(credentials.credentials)
        session_id, user_id = UUID(claims["sid"]), UUID(claims["sub"])
    except (jwt.InvalidTokenError, KeyError, ValueError, TypeError):
        raise AppError(401, "session_expired", "Войдите снова") from None
    row = (
        await db.execute(
            select(AuthSession, User)
            .join(User, User.id == AuthSession.user_id)
            .where(AuthSession.id == session_id, User.id == user_id)
        )
    ).first()
    if row is None or not valid_session(row[0], row[1]):
        raise AppError(401, "session_expired", "Войдите снова")
    request.state.auth_session = row[0]
    return row[1]


async def current_user(request: Request, user: User = Depends(current_account)) -> User:
    session = request.state.auth_session
    if session.scope != "product" or user.status != "active":
        raise AppError(403, "account_limited", "Действие недоступно")
    if not user.onboarding_completed_at or not user.adult_confirmed_at:
        raise AppError(403, "onboarding_required", "Завершите профиль")
    if user.terms_version != settings.terms_version:
        raise AppError(403, "terms_required", "Примите обновленные правила")
    return user


async def optional_account(
    request: Request,
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer),
    db: AsyncSession = Depends(get_db, scope="function"),
) -> User | None:
    if credentials is None:
        return None
    return await current_account(request, credentials, db)


async def require_staff(user: User = Depends(current_user)) -> User:
    if user.role not in {"moderator", "admin"}:
        raise AppError(403, "staff_required", "Действие недоступно")
    return user
