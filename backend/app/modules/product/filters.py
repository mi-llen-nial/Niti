"""Bounded identity filters shared by snapshot and realtime endpoints."""

from uuid import UUID
from app.core.errors import AppError


def identity_filter(value: str | None, maximum: int = 50) -> frozenset[UUID] | None:
    if value is None:
        return None
    try:
        parts = value.split(",")
        if len(parts) > maximum:
            raise ValueError()
        return frozenset(UUID(item) for item in parts)
    except (ValueError, AttributeError):
        raise AppError(422, "invalid_ids", "Проверьте список записей.") from None
