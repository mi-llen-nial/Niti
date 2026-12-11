"""Boundary and privacy regression scenarios for the domain API."""

import asyncio
from datetime import datetime, timedelta, timezone
from uuid import UUID, uuid4

import pytest
from sqlalchemy import select, func

from test_product import env as env, people, call, case, hint, claim, opened_chat
from test_auth import auth_env as auth_env
from app.admin.models import ModerationAction
from app.modules.auth.models import User, District
from app.modules.product.models import Case, Hint, Ledger, MonthlyTitle
from app.modules.product.services import adjust_award
from app.modules.product.maintenance import run_maintenance
from app.db.base import utcnow


@pytest.mark.asyncio
async def test_search_uses_public_russian_text_and_claim_invalidation_notifies(env):
    users = await people(env)
    _, author = users[0]
    _, helper = users[1]
    _, claimant = users[2]
    c = await case(env, author)
    await hint(env, c, helper, body="Секретфраза только в приватной подсказке.")
    found = await call(env, "GET", "/cases?q=книга", helper)
    assert [row["id"] for row in found["items"]] == [c["id"]]
    for query in ("Секретфраза", "называлась", "%25"):
        assert not (await call(env, "GET", f"/cases?q={query}", helper))["items"]
    cl = await claim(env, c, claimant)
    c = await call(
        env,
        "PATCH",
        f"/cases/{c['id']}",
        author,
        {
            "expected_version": c["version"],
            "check_action": "replace",
            "question": "Какой чай мы заказали?",
            "answer": "Липовый",
        },
    )
    invalidated = await call(env, "GET", f"/claims/{cl['id']}", claimant)
    assert invalidated["status"] == "invalidated"
    assert invalidated["invalidation_reason"] == "question_changed"
    notifications = (await call(env, "GET", "/notifications", claimant))["items"]
    assert any(n["type"] == "claim_invalidated" and n["entity_id"] == cl["id"] for n in notifications)


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "local,cold,expected", [(False, False, 20), (True, False, 30), (False, True, 40), (True, True, 60)]
)
async def test_contribution_multipliers_are_frozen_at_send(env, local, cold, expected):
    users = await people(env)
    _, author = users[0]
    helper_id, helper = users[1]
    if not local:
        async with env[1]() as db:
            district = District(city_id=env[2], name="Другой район", latitude=43.3, longitude=76.9)
            db.add(district)
            await db.flush()
            u = await db.get(User, helper_id)
            u.district_id = district.id
            await db.commit()
    c = await case(env, author)
    if cold:
        async with env[1]() as db:
            row = await db.get(Case, UUID(c["id"]))
            row.published_at = utcnow() - timedelta(days=31)
            await db.commit()
    h = await hint(env, c, helper)
    async with env[1]() as db:
        row = await db.get(Case, UUID(c["id"]))
        row.published_at = utcnow() - timedelta(days=100)
        moved = District(city_id=env[2], name="Исправленный район дела", latitude=43.31, longitude=76.9)
        db.add(moved)
        await db.flush()
        row.district_id = moved.id
        u = await db.get(User, helper_id)
        u.district_id = env[3]
        await db.commit()
    rated = await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    assert rated["awarded_points"] == expected
    async with env[1]() as db:
        entry = await db.scalar(select(Ledger).where(Ledger.user_id == helper_id))
        assert entry.case_district_id == env[3]
    second = await hint(env, c, helper, body="Это еще одна подробность об обстоятельствах.")
    rated2 = await call(
        env,
        "PUT",
        f"/hints/{second['id']}/review",
        author,
        {"expected_version": second["version"], "review": "helpful"},
    )
    assert rated2["awarded_points"] == 0
    assert (await call(env, "GET", "/me/progression", helper))["points"] == expected


@pytest.mark.asyncio
async def test_opaque_block_retry_keeps_identity_hidden_and_does_not_reapply_after_unblock(env):
    users = await people(env)
    _, author = users[0]
    _, viewer = users[1]
    c = await case(env, author)
    key = str(uuid4())
    first = await call(env, "POST", f"/cases/{c['id']}/block-author", viewer, key=key)
    retry = await call(env, "POST", f"/cases/{c['id']}/block-author", viewer, key=key)
    assert first == retry and first["user"] is None
    assert len((await call(env, "GET", "/me/blocks?limit=1", viewer))["items"]) == 1
    await call(env, "DELETE", f"/me/blocks/{first['id']}", viewer)
    await call(env, "POST", f"/cases/{c['id']}/block-author", viewer, expected=409, key=key)
    assert not (await call(env, "GET", "/me/blocks", viewer))["items"]


@pytest.mark.asyncio
async def test_notifications_filter_blocked_helpers_before_pagination(env):
    users = await people(env)
    _, author = users[0]
    helper_id, helper = users[1]
    _, other = users[2]
    c = await case(env, author)
    visible = await hint(env, c, other)
    hidden = await hint(env, c, helper)
    await call(env, "PUT", f"/blocks/{helper_id}", author)
    notifications = await call(env, "GET", "/notifications?limit=1", author)
    assert notifications["items"][0]["entity_id"] == visible["id"]
    assert not notifications["has_more"]
    assert all(n["entity_id"] != hidden["id"] for n in notifications["items"])
    assert (await call(env, "GET", "/notifications/unread-count", author))["count"] == 1


@pytest.mark.asyncio
async def test_public_thanks_respects_sender_block_ban_and_case_visibility(env):
    users = await people(env)
    author_id, author = users[0]
    helper_id, helper = users[1]
    _, viewer = users[2]
    c = await case(env, author, is_anonymous=False)
    h = await hint(env, c, helper)
    await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    await call(
        env,
        "POST",
        f"/cases/{c['id']}/resolution",
        author,
        {
            "expected_version": c["version"],
            "outcome": "found_no_contact",
            "verification_kind": "author_reported",
        },
    )
    thanks = await call(
        env,
        "POST",
        f"/cases/{c['id']}/thanks",
        author,
        {
            "to_user_id": str(helper_id),
            "body": "Спасибо за внимательность и помощь с поиском.",
        },
    )
    path = f"/thanks/{thanks['id']}"
    # Both parties retain the private text before and after refusing publication.
    for headers in (author, helper):
        assert (await call(env, "GET", path, headers))["body"] == thanks["body"]
    await call(env, "GET", path, viewer, expected=404)
    declined = await call(
        env,
        "PUT",
        path + "/publication-consent",
        helper,
        {"status": "declined", "expected_version": thanks["version"]},
    )
    assert (await call(env, "GET", path, helper))["body"] == thanks["body"]
    await call(
        env,
        "PUT",
        path + "/publication-consent",
        helper,
        {"status": "granted", "expected_version": declined["version"]},
    )
    profile_path = f"/users/{helper_id}/profile"
    assert (await call(env, "GET", profile_path, viewer))["thanks"]

    block = await call(env, "PUT", f"/blocks/{author_id}", viewer)
    assert not (await call(env, "GET", profile_path, viewer))["thanks"]
    await call(env, "GET", path, viewer, expected=404)
    from app.admin.service import report_target
    from app.core.errors import AppError

    async with env[1]() as db:
        account = await db.get(User, users[2][0])
        with pytest.raises(AppError) as denied:
            await report_target(db, account, "thanks", UUID(thanks["id"]))
        assert denied.value.status == 404
    await call(env, "DELETE", f"/me/blocks/{block['id']}", viewer)

    async with env[1]() as db:
        account = await db.get(User, author_id)
        account.status = "banned"
        await db.commit()
    assert not (await call(env, "GET", profile_path, viewer))["thanks"]
    await call(env, "GET", path, viewer, expected=404)
    async with env[1]() as db:
        account = await db.get(User, author_id)
        account.status = "active"
        row = await db.get(Case, UUID(c["id"]))
        row.moderation_status = "removed"
        await db.commit()
    assert not (await call(env, "GET", profile_path, viewer))["thanks"]
    await call(env, "GET", path, viewer, expected=404)
    for headers in (author, helper):
        assert (await call(env, "GET", path, headers))["body"] == thanks["body"]
        assert (await call(env, "GET", "/me/thanks", headers))["items"][0]["body"] == thanks["body"]
    await call(env, "PUT", f"/blocks/{author_id}", helper)
    assert not (await call(env, "GET", "/me/thanks?limit=1", helper))["items"]


@pytest.mark.asyncio
async def test_public_comment_reward_is_once_and_does_not_grant_tracker(env):
    users = await people(env)
    _, author = users[0]
    _, helper = users[1]
    c = await case(env, author)
    for body in ("В парке можно спросить у смотрителя.", "У входа есть информационная стойка."):
        comment = await call(env, "POST", f"/cases/{c['id']}/comments", helper, {"body": body})
        await call(
            env, "PUT", f"/comments/{comment['id']}/helpful", author, {"expected_version": comment["version"]}
        )
    stats = await call(env, "GET", "/me/progression", helper)
    assert stats["points"] == 5 and stats["current_rank"] == "Очевидец"


@pytest.mark.asyncio
@pytest.mark.parametrize("category", ["meeting", "old_friends", "lost", "witnesses"])
async def test_concurrent_accepts_open_a_private_chat_per_claimant(env, category):
    (_, owner), (_, first), (_, second), _ = await people(env)
    listing = await case(env, owner, category=category)
    pending = [await claim(env, listing, author) for author in (first, second)]

    async def accept(row):
        return await call(env, "POST", f"/claims/{row['id']}/accept", owner,
                          {"expected_version": row["version"], "grant_contact": True})

    accepted = await asyncio.gather(*(accept(row) for row in pending))
    chat_ids = {row["chat_id"] for row in accepted}
    assert len(chat_ids) == 2 and None not in chat_ids
    assert all(row["status"] == "accepted" for row in accepted)
    assert (await accept(pending[0]))["chat_id"] == accepted[0]["chat_id"]
    assert {row["id"] for row in (await call(env, "GET", "/conversations", owner))["items"]} == chat_ids
    for row, participant in zip(accepted, (first, second), strict=True):
        inbox = (await call(env, "GET", "/conversations", participant))["items"]
        assert [chat["id"] for chat in inbox] == [row["chat_id"]]


@pytest.mark.asyncio
async def test_immediate_deleting_account_hides_existing_message_and_comments(env):
    users = await people(env)
    _, author = users[0]
    sender_id, sender = users[2]
    c = await case(env, author)
    cl = await opened_chat(env, c, author, sender)
    await call(
        env,
        "POST",
        f"/chats/{cl['chat_id']}/messages",
        sender,
        {"body": "Приватный текст удаляемого человека", "client_message_id": str(uuid4())},
    )
    await call(
        env, "POST", f"/cases/{c['id']}/comments", sender, {"body": "Публичный текст удаляемого человека"}
    )
    async with env[1]() as db:
        u = await db.get(User, sender_id)
        u.status = "deleting"
        await db.commit()
    messages = (await call(env, "GET", f"/chats/{cl['chat_id']}/messages", author))["items"]
    assert messages[0]["sender_id"] is None and messages[0]["body"] == "Сообщение удалено"
    assert not (await call(env, "GET", f"/cases/{c['id']}/comments", author))["items"]
    await call(env, "GET", f"/claims/{cl['id']}", author, expected=404)


@pytest.mark.asyncio
async def test_geo_radii_and_nonfinite_input(env):
    users = await people(env)
    _, author = users[0]
    _, viewer = users[1]
    ids = []
    for offset in (0, 0.013, 0.032, 0.070):
        ids.append((await case(env, author, latitude=43.25 + offset))["id"])
    for radius, expected in ((1000, ids[:1]), (2000, ids[:2]), (5000, ids[:3])):
        rows = (await call(env, "GET", f"/cases/nearby?lat=43.25&lon=76.92&radius_m={radius}", viewer))[
            "items"
        ]
        assert set(r["id"] for r in rows) == set(expected)
    await call(env, "GET", "/cases/nearby?lat=NaN&lon=76.92", viewer, expected=422)
    await call(env, "GET", "/cases/map?bbox=0,0,100,100", viewer, expected=422)


@pytest.mark.asyncio
async def test_rank_and_opt_in_district_notifications(env):
    users = await people(env)
    _, author = users[0]
    helper_id, helper = users[1]
    _, other = users[2]
    await call(env, "PATCH", "/me/settings", helper, {"notification_preferences": {"district_cases": True}})
    c = await case(env, author)
    rows = (await call(env, "GET", "/notifications", helper))["items"]
    assert sum(r["type"] == "district_case" for r in rows) == 1
    assert not any(
        r["type"] == "district_case" for r in (await call(env, "GET", "/notifications", other))["items"]
    )
    h = await hint(env, c, helper)
    await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    rows = (await call(env, "GET", "/notifications", helper))["items"]
    assert sum(r["type"] == "rank" for r in rows) == 1
    await call(env, "PUT", "/notifications/read-all", helper)
    assert (await call(env, "GET", "/notifications/unread-count", helper))["count"] == 0


@pytest.mark.asyncio
async def test_month_attribution_title_recalculation_and_zero_districts(env, monkeypatch):
    users = await people(env)
    _, author = users[0]
    helper_id, helper = users[1]
    async with env[1]() as db:
        for index in range(7):
            db.add(District(city_id=env[2], name=f"Нулевой {index}", latitude=43.2, longitude=76.9))
        await db.commit()
    c = await case(env, author)
    h = await hint(env, c, helper)
    async with env[1]() as db:
        row = await db.get(Hint, UUID(h["id"]))
        row.created_at = datetime(2026, 1, 31, 18, 59, tzinfo=timezone.utc)
        await db.commit()
    with monkeypatch.context() as m:
        m.setattr(
            "app.modules.product.services.utcnow", lambda: datetime(2026, 1, 31, 19, 1, tzinfo=timezone.utc)
        )
        await call(
            env,
            "PUT",
            f"/hints/{h['id']}/review",
            author,
            {"expected_version": h["version"], "review": "helpful"},
        )
    february = (await call(env, "GET", f"/rankings/users?district_id={env[3]}&month=2026-02", author))[
        "items"
    ]
    january = (await call(env, "GET", f"/rankings/users?district_id={env[3]}&month=2026-01", author))["items"]
    assert february[0]["score"] == 30 and not january
    districts = (await call(env, "GET", f"/rankings/districts?city_id={env[2]}&month=2026-02", author))[
        "items"
    ]
    assert len(districts) == 8 and sum(d["score"] == 0 for d in districts) == 7
    async with env[1]() as db:
        await run_maintenance(db)
        await db.commit()
        row = await db.get(MonthlyTitle, ("2026-02", env[3]))
        assert row.winner_user_id == helper_id
        base = await db.scalar(
            select(Ledger).where(Ledger.user_id == helper_id, Ledger.entry_kind == "award")
        )
        await adjust_award(db, base, uuid4())
        await db.commit()
        await run_maintenance(db)
        await db.commit()
        row = await db.get(MonthlyTitle, ("2026-02", env[3]), populate_existing=True)
        assert row.winner_user_id is None and row.score == 0
        audits = await db.scalar(
            select(func.count())
            .select_from(ModerationAction)
            .where(
                ModerationAction.action == "monthly_title_recalculated", ModerationAction.target_id == env[3]
            )
        )
        await run_maintenance(db)
        await db.commit()
        assert (
            await db.scalar(
                select(func.count())
                .select_from(ModerationAction)
                .where(
                    ModerationAction.action == "monthly_title_recalculated",
                    ModerationAction.target_id == env[3],
                )
            )
            == audits
        )
