"""Profile PATCH operations must merge the committed state after waiting for a row lock."""

import asyncio
from uuid import UUID

import pytest
from sqlalchemy import event, select

from app.modules.auth.models import User
from test_auth import auth_env as auth_env, login


@pytest.mark.asyncio
async def test_concurrent_settings_patches_merge_independent_preferences(auth_env):
    client, sessions, _, _ = auth_env
    tokens, headers = await login(auth_env)
    uid = UUID(tokens["user"]["id"])
    engine = sessions.kw["bind"].sync_engine
    both_waiting = asyncio.Event()
    waiting = 0

    def observe_lock(conn, cursor, statement, parameters, context, executemany):
        nonlocal waiting
        if "FOR UPDATE" in statement and "users" in statement:
            waiting += 1
            if waiting == 2:
                both_waiting.set()

    async with sessions() as blocker:
        await blocker.execute(select(User.id).where(User.id == uid).with_for_update())
        # Authenticate both requests first so they initially see the same preferences.
        event.listen(engine, "before_cursor_execute", observe_lock)
        writes = asyncio.gather(
            client.patch(
                "/v1/me/settings",
                headers=headers,
                json={"theme": "dark", "notification_preferences": {"hints": False}},
            ),
            client.patch(
                "/v1/me/settings", headers=headers, json={"notification_preferences": {"chats": False}}
            ),
        )
        try:
            await asyncio.wait_for(both_waiting.wait(), timeout=10)
        finally:
            event.remove(engine, "before_cursor_execute", observe_lock)
            await blocker.rollback()
            responses = await writes
    assert [response.status_code for response in responses] == [200, 200]
    saved = (await client.get("/v1/me/settings", headers=headers)).json()
    assert saved == {"theme": "dark", "notification_preferences": {"hints": False, "chats": False}}
