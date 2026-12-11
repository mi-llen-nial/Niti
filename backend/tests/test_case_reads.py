"""Regression checks for page-sized SQL reads and viewer-specific card metadata."""

from datetime import timedelta
from uuid import UUID

import pytest
from sqlalchemy import event

from app.db.base import utcnow
from app.modules.auth.models import User
from app.modules.product.models import Case
from test_auth import auth_env as auth_env
from test_product import env as env, call, case, hint, people


@pytest.mark.asyncio
async def test_case_pages_load_card_metadata_in_bounded_queries(env):
    (_, author), (helper_id, helper), (_, viewer), (outsider_id, outsider) = await people(env)
    # Fetch the same set of named and anonymous cases from the feed, nearby and map.
    cards = [await case(env, author, is_anonymous=(index == 0)) for index in range(20)]
    listing = cards[-1]
    path = f"/cases/{listing['id']}"
    await call(env, "PUT", path + "/follow", viewer)
    await hint(env, listing, helper)
    await hint(env, listing, outsider)
    await call(env, "POST", path + "/comments", helper, {"body": "Подсказка о месте."})
    await call(env, "POST", path + "/comments", outsider, {"body": "Открытый комментарий."})
    deleted = await call(env, "POST", path + "/comments", outsider, {"body": "Удаленный комментарий."})
    await call(env, "DELETE", f"/comments/{deleted['id']}", outsider)
    await call(env, "PUT", f"/blocks/{helper_id}", viewer)

    expected = await call(env, "GET", path, viewer)
    assert expected["comment_count"] == expected["hint_count"] == 1
    assert expected["author"] and expected["is_followed"] and not expected["is_mine"]
    other = await call(env, "GET", path, outsider)
    assert (other["comment_count"], other["hint_count"], other["is_followed"]) == (2, 2, False)

    statements = []

    def count_statements(conn, cursor, statement, parameters, context, executemany):
        statements.append(statement)

    engine = env[1].kw["bind"].sync_engine
    event.listen(engine, "before_cursor_execute", count_statements)
    try:
        paths = ("/cases", "/cases/nearby?lat=43.25&lon=76.92", "/cases/map?bbox=76.90,43.23,76.95,43.28")
        for path in paths:
            statements.clear()
            page = await call(env, "GET", path, viewer)
            assert len(page["items"]) == 20
            by_id = {item["id"]: item for item in page["items"]}
            assert by_id[cards[0]["id"]]["author"] is None
            actual = by_id[listing["id"]]
            assert actual == {**expected, "distance_m": actual["distance_m"]}
            assert (actual["distance_m"] is not None) == ("nearby" in path)
            print(f"{path} {len(statements)} SQL statements")
            assert len(statements) <= 8
    finally:
        event.remove(engine, "before_cursor_execute", count_statements)

    async with env[1]() as db:
        (await db.get(User, outsider_id)).status = "banned"
        await db.commit()
    # One contributor is blocked by this viewer, the other is now inactive.
    updated = await call(env, "GET", "/cases/" + listing["id"], viewer)
    assert (updated["hint_count"], updated["comment_count"]) == (0, 0)
    assert not (await call(env, "GET", "/cases/" + listing["id"] + "/comments", viewer))["items"]


@pytest.mark.asyncio
async def test_case_pages_keep_viewer_scope_and_cursor_snapshot(env):
    (_, owner), (viewer_id, viewer), (blocked_id, blocked), (banned_id, banned) = await people(env)
    visible = [await case(env, owner, is_anonymous=False) for _ in range(3)]
    unpublished = await case(env, viewer)
    suppressed = await case(env, banned)
    hidden_in_both_directions = await case(env, blocked)
    async with env[1]() as db:
        (await db.get(User, banned_id)).status = "banned"
        (await db.get(Case, UUID(unpublished["id"]))).moderation_status = "pending_review"
        await db.commit()

    reverse = await call(env, "PUT", f"/blocks/{viewer_id}", blocked)
    first = await call(env, "GET", "/cases?limit=2", viewer)
    assert [r["id"] for r in first["items"]] == [c["id"] for c in reversed(visible[1:])]
    assert first["has_more"]
    # The publisher can add a new case while the reader pages the existing result.
    await case(env, owner)
    second = await call(env, "GET", "/cases?limit=2&cursor=" + first["next_cursor"], viewer)
    assert [r["id"] for r in second["items"]] == [visible[0]["id"]]
    assert not second["has_more"]
    mine = await call(env, "GET", "/me/cases?status=pending_review", viewer)
    assert [(row["id"], row["is_mine"]) for row in mine["items"]] == [(unpublished["id"], True)]
    await call(env, "DELETE", f"/me/blocks/{reverse['id']}", blocked)
    await call(env, "PUT", f"/blocks/{blocked_id}", viewer)
    for path in ("/cases", "/cases/nearby?lat=43.25&lon=76.92", "/cases/map?bbox=76.90,43.23,76.95,43.28"):
        listed = {row["id"] for row in (await call(env, "GET", path, viewer))["items"]}
        assert not listed.intersection({unpublished["id"], suppressed["id"], hidden_in_both_directions["id"]})
    await call(env, "GET", "/cases/" + visible[0]["id"], banned, expected=401)


@pytest.mark.asyncio
async def test_nearby_lost_alerts_select_recent_open_losses_from_other_accounts(env):
    (_, owner), (_, viewer), (blocked_id, blocked), _ = await people(env)
    eligible = [await case(env, owner, "lost") for _ in range(2)]
    found = await case(env, owner, "lost", lost_direction="found")
    mine = await case(env, viewer, "lost")
    stale = await case(env, owner, "lost")
    solved = await case(env, owner, "lost")
    await case(env, blocked, "lost")
    await case(env, owner, "meeting")
    await call(env, "PUT", f"/blocks/{blocked_id}", viewer)
    async with env[1]() as db:
        (await db.get(Case, UUID(stale["id"]))).published_at = utcnow() - timedelta(days=15)
        (await db.get(Case, UUID(solved["id"]))).lifecycle = "solved"
        await db.commit()

    path = "/cases/nearby?lat=43.25&lon=76.92&radius_m=5000"
    base = {row["id"] for row in (await call(env, "GET", path, viewer))["items"]}
    assert {row["id"] for row in (found, mine, stale, solved)} <= base
    first = await call(env, "GET", path + "&lost_alerts=true&limit=1", viewer)
    assert first["has_more"]
    cursor = first["next_cursor"]
    second = await call(env, "GET", path + "&lost_alerts=true&limit=1&cursor=" + cursor, viewer)
    assert not second["has_more"]
    assert {row["id"] for row in first["items"] + second["items"]} == {row["id"] for row in eligible}
    await call(env, "GET", path + "&cursor=" + cursor, viewer, expected=422)
