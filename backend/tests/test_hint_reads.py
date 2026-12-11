from uuid import UUID

import pytest
from sqlalchemy import event

from app.modules.auth.models import User
from app.modules.product.discussion import edit_hint
from app.modules.product.models import Hint
from app.modules.product.schemas import HintEdit
from test_auth import auth_env as auth_env
from test_product import call, case, env as env, hint, people


@pytest.mark.asyncio
async def test_hint_pages_fetch_related_data_in_batches(env):
    (_, owner), (_, helper), (_, other), _ = await people(env)
    listing = await case(env, owner)
    tips = [await hint(env, listing, helper if index % 2 else other) for index in range(10)]
    for tip in tips[:2]:
        await call(
            env,
            "PUT",
            f"/hints/{tip['id']}/review",
            owner,
            {"review": "helpful", "expected_version": tip["version"]},
        )

    statements = []

    def count(conn, cursor, statement, parameters, context, executemany):
        statements.append(statement)

    engine = env[1].kw["bind"].sync_engine
    event.listen(engine, "before_cursor_execute", count)
    try:
        for path, viewer, expected in [
            (f"/cases/{listing['id']}/hints", owner, tips),
            ("/me/hints", helper, tips[1::2]),
        ]:
            counts = []
            for limit in (1, 20):
                statements.clear()
                items = (await call(env, "GET", f"{path}?limit={limit}", viewer))["items"]
                counts.append(len(statements))
            assert [row["id"] for row in items] == [tip["id"] for tip in reversed(expected)]
            for row in items:
                original = next(tip for tip in expected if tip["id"] == row["id"])
                assert row["body"] == original["body"]
                assert row["helper"]["id"] == original["helper"]["id"]
                assert row["listing"]["id"] == listing["id"]
                assert row["awarded_points"] == (30 if original in tips[:2] else 0)
            print(path, counts)
            assert counts[0] == counts[1]
    finally:
        event.remove(engine, "before_cursor_execute", count)


@pytest.mark.asyncio
async def test_edit_after_owner_read_resets_seen_state(env):
    (_, owner), (helper_id, helper), *_ = await people(env)
    listing = await case(env, owner)
    tip = await hint(env, listing, helper)
    hint_id = UUID(tip["id"])
    async with env[1]() as editor:
        # A concurrent owner read commits after the editor first observes "sent".
        stale = await editor.get(Hint, hint_id)
        member = await editor.get(User, helper_id)
        assert stale.delivery_state == "sent"
        viewed = await call(env, "GET", f"/hints/{hint_id}", owner)
        assert viewed["delivery_state"] == "viewed"
        edited = await edit_hint(
            hint_id, HintEdit(expected_version=1, body="Теперь есть новые детали."), editor, member
        )
        assert edited["version"] == 2
        await editor.commit()
    async with env[1]() as db:
        current = await db.get(Hint, hint_id)
        assert current.viewed_at is None
        assert current.delivery_state == "sent"
