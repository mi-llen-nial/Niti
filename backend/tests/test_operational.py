"""Regression checks for readiness and idempotent worker cleanup on PostgreSQL."""

import asyncio
from datetime import timedelta
from uuid import UUID

import pytest
from sqlalchemy import event, select, text

from app import main
from app.db.base import utcnow
from app.jobs import worker
from app.modules.auth.models import AuthChallenge, OutboxJob
from test_auth import auth_env as auth_env, request_challenge


@pytest.mark.asyncio
async def test_readiness_uses_the_running_migration_and_postgis(auth_env, monkeypatch):
    _, sessions, _, _ = auth_env
    monkeypatch.setattr(main, "SessionLocal", sessions)
    head = main.expected_revision()
    async with sessions.begin() as db:
        await db.execute(text("CREATE TABLE alembic_version (version_num text PRIMARY KEY)"))
        await db.execute(text("INSERT INTO alembic_version VALUES (:rev)"), {"rev": "old"})
    assert (await main.ready()).status_code == 503
    async with sessions.begin() as db:
        await db.execute(text("UPDATE alembic_version SET version_num = :rev"), {"rev": head})
    assert await main.ready() == {"status": "ready", "migration": head}


@pytest.mark.asyncio
async def test_cleanup_preserves_a_concurrent_terminal_decision(auth_env, monkeypatch):
    _, sessions, _, _ = auth_env
    monkeypatch.setattr(worker, "SessionLocal", sessions)
    response, _ = await request_challenge(auth_env)
    cid = UUID(response["challenge_id"])
    async with sessions.begin() as db:
        item = await db.get(AuthChallenge, cid)
        item.expires_at = utcnow() - timedelta(seconds=1)

    waiting = asyncio.Event()
    def note_expiry(conn, cursor, sql, params, context, many):
        if "UPDATE" in sql and "auth_challenges" in sql and "delivery_state" in sql:
            waiting.set()

    sync_engine = sessions.kw["bind"].sync_engine
    async with sessions.begin() as verifier:
        item = await verifier.get(AuthChallenge, cid, with_for_update=True)
        item.status = "used"
        item.code_hmac = None
        item.terminal_at = utcnow()
        await verifier.flush()
        event.listen(sync_engine, "before_cursor_execute", note_expiry)
        cleanup = asyncio.create_task(worker.cleanup_auth())
        try:
            await asyncio.wait_for(waiting.wait(), 5)
        finally:
            event.remove(sync_engine, "before_cursor_execute", note_expiry)
    await asyncio.wait_for(cleanup, 10)
    async with sessions() as db:
        assert (await db.get(AuthChallenge, cid)).status == "used"
        job = await db.scalar(select(OutboxJob).where(OutboxJob.reference_id == cid))
        assert job.state != "cancelled"


@pytest.mark.asyncio
async def test_cleanup_does_not_rewrite_scrubbed_challenges(auth_env, monkeypatch):
    _, sessions, _, _ = auth_env
    monkeypatch.setattr(worker, "SessionLocal", sessions)
    response, _ = await request_challenge(auth_env)
    cid = UUID(response["challenge_id"])
    async with sessions.begin() as db:
        item = await db.get(AuthChallenge, cid)
        item.status = "expired"
        item.terminal_at = utcnow() - timedelta(days=2)
    await worker.cleanup_auth()
    row = text("SELECT ctid::text, email FROM auth_challenges WHERE id=:id")
    async with sessions() as db:
        version, email = (await db.execute(row, {"id": cid})).one()
        assert email is None
    await worker.cleanup_auth()
    async with sessions() as db:
        assert (await db.execute(row, {"id": cid})).one() == (version, None)
