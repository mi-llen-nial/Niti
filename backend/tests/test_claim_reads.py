"""Claim lists and lazy expiration must respect moderation and concurrent writes."""

from datetime import timedelta
from uuid import UUID

import pytest
from sqlalchemy import select

from app.db.base import utcnow
from app.modules.auth.models import User
from app.modules.product.models import Claim, Notification
from app.modules.product.services import get_claim, lock_domain
from test_auth import auth_env as auth_env
from test_product import env as env, call, case, claim, people


@pytest.mark.asyncio
async def test_banned_owner_cannot_break_my_claims_pagination(env):
    (inactive_id, inactive), (_, active), (_, viewer), _ = await people(env)
    kept = await claim(env, await case(env, active, category="witnesses"), viewer)
    hidden = await claim(env, await case(env, inactive, category="witnesses"), viewer)
    async with env[1]() as db:
        (await db.get(User, inactive_id)).status = "banned"
        await db.commit()

    page = await call(env, "GET", "/me/claims?limit=1", viewer)
    assert [row["id"] for row in page["items"]] == [kept["id"]]
    assert not page["has_more"]
    await call(env, "GET", "/claims/" + hidden["id"], viewer, expected=404)


@pytest.mark.asyncio
async def test_stale_claim_read_cannot_undo_a_committed_withdrawal(env):
    (_, owner), (member_id, member), *_ = await people(env)
    row = await claim(env, await case(env, owner, category="witnesses"), member)
    claim_id = UUID(row["id"])
    async with env[1]() as db:
        (await db.get(Claim, claim_id)).expires_at = utcnow() - timedelta(seconds=1)
        await db.commit()

    async with env[1]() as reader:
        # A page may already hold this object before the writer wins the domain lock.
        stale = await reader.get(Claim, claim_id)
        member_record = await reader.get(User, member_id)
        async with env[1]() as writer:
            await lock_domain(writer)
            written = await writer.get(Claim, claim_id)
            written.status = "withdrawn"
            written.version += 1
            await writer.commit()
        assert stale.status == "pending"
        item, _ = await get_claim(reader, claim_id, member_record)
        assert item.status == "withdrawn"
        await reader.commit()
    async with env[1]() as db:
        item = await db.get(Claim, claim_id)
        assert item.status == "withdrawn" and item.version == row["version"] + 1
        assert not await db.scalar(
            select(Notification.id).where(Notification.source_event == f"expire:{claim_id}")
        )


@pytest.mark.asyncio
async def test_reapplying_after_expiration_keeps_one_notification_for_old_claim(env):
    (_, owner), (member_id, member), *_ = await people(env)
    listing = await case(env, owner, category="witnesses")
    old = await claim(env, listing, member)
    old_id = UUID(old["id"])
    async with env[1]() as db:
        (await db.get(Claim, old_id)).expires_at = utcnow() - timedelta(seconds=1)
        await db.commit()

    new = await claim(env, listing, member)
    assert new["id"] != old["id"] and new["status"] == "pending"
    assert (await call(env, "GET", f"/claims/{old_id}", member))["status"] == "expired"
    async with env[1]() as db:
        recipients = await db.scalars(
            select(Notification.recipient_id).where(Notification.source_event == f"expire:{old_id}")
        )
        assert list(recipients) == [member_id]
