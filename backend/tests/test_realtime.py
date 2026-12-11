"""Real Postgres commit boundaries, scoped invalidations and push navigation contracts."""

import asyncio
import importlib.util
import time
from pathlib import Path
from types import SimpleNamespace
from uuid import UUID, uuid4
from unittest.mock import AsyncMock, Mock

import pytest
import pytest_asyncio
from sqlalchemy import text

from test_auth import auth_env as auth_env
from test_product import env as env, people, case, opened_chat, call, hint
from test_case_photos import jpeg
from test_conversations import send
from app.core.config import settings
from app.core.realtime import ChangeHub, Subscription, listener_options
from app.core.security import decode_access
from app.db.base import utcnow
from app.modules.auth.models import AuthSession, User
from app.modules.product.models import Comment
from app.modules.product.notification_targets import message_id, route_payload
from app.modules.product.sync import stream, visible_change


@pytest_asyncio.fixture
async def realtime_env(env):
    spec = importlib.util.spec_from_file_location("realtime_migration", Path(__file__).parents[1] / "migrations/versions/0013_realtime_changes.py")
    migration = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(migration)
    async with env[1]() as db:
        await db.execute(text(migration.FUNCTION))
        for table in migration.TABLES:
            await db.execute(text(f"CREATE TRIGGER niti_change_insert_delete AFTER INSERT OR DELETE ON {table} FOR EACH ROW EXECUTE FUNCTION niti_change_notify()"))
            await db.execute(text(f"CREATE TRIGGER niti_change_update AFTER UPDATE ON {table} FOR EACH ROW WHEN (OLD.* IS DISTINCT FROM NEW.*) EXECUTE FUNCTION niti_change_notify()"))
        await db.commit()
    yield env


def subscription(user, listing=None, city=None):
    return Subscription(user, city, frozenset([UUID(listing)]) if listing else frozenset(), frozenset())


async def next_kind(sub, table):
    async with asyncio.timeout(3):
        while True:
            value = await sub.queue.get()
            if value.get("table") == table:
                return value


def empty(sub):
    while not sub.queue.empty():
        sub.queue.get_nowait()


@pytest.mark.asyncio
async def test_database_commit_only_delivery_across_workers_and_reconnect(realtime_env):
    env = realtime_env
    (owner_id, owner), (helper_id, helper), _, _ = await people(env)
    listing = await case(env, owner, category="lost")
    a, b = ChangeHub(settings.test_database_url), ChangeHub(settings.test_database_url)
    left, right = subscription(owner_id, listing["id"]), subscription(helper_id, listing["id"])
    await a.subscribe(left)
    await b.subscribe(right)
    try:
        async with env[1]() as db:
            comment = Comment(id=uuid4(), case_id=UUID(listing["id"]), author_id=helper_id, body="Видел на скамейке.")
            db.add(comment)
            await db.flush()
            with pytest.raises(TimeoutError):
                await asyncio.wait_for(left.queue.get(), 0.04)
            await db.rollback()
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(left.queue.get(), 0.04)
        posted = await call(env, "POST", f"/cases/{listing['id']}/comments", helper, {"body": "Ключи лежат у входа."})
        for sub in (left, right):
            changed = await next_kind(sub, "comments")
            assert changed["id"] == posted["id"] and changed["case_id"] == listing["id"]
            assert "body" not in changed and "author_id" not in changed
        # An explicit listener disconnect must restore LISTEN and tell clients to resync.
        empty(right)
        b.connection.terminate()
        async with asyncio.timeout(6):
            while (await right.queue.get()).get("reset") != "reconnected":
                pass
        assert b.ready.is_set()
    finally:
        await a.unsubscribe(left)
        await b.unsubscribe(right)
    assert a.task is None and b.task is None


@pytest.mark.asyncio
async def test_message_read_events_reach_participants_with_canonical_context(realtime_env):
    env = realtime_env
    (anna_id, anna), (timur_id, timur), (stranger_id, _), _ = await people(env)
    first = await case(env, anna, category="lost")
    canonical = (await opened_chat(env, first, anna, timur))["chat_id"]
    second = await case(env, timur, category="lost")
    context = (await opened_chat(env, second, timur, anna))["chat_id"]
    broker = ChangeHub(settings.test_database_url)
    recipients = [subscription(x) for x in (anna_id, timur_id, stranger_id)]
    for sub in recipients:
        await broker.subscribe(sub)
    try:
        sent = await send(env, timur, context, "Нашел ваши ключи.")
        for sub in recipients[:2]:
            raw = await next_kind(sub, "messages")
            async with env[1]() as db:
                user = await db.get(User, sub.user_id)
                event, data = await visible_change(db, raw, sub, user)
            assert event == "change" and data["kind"] == "message"
            assert data["id"] == sent["id"] and data["conversation_id"] == canonical
            assert data["chat_id"] == context
            empty(sub)
        await call(env, "PUT", f"/chats/{context}/read", anna, {"last_read_seq": sent["seq"]})
        raw = await next_kind(recipients[1], "chats")
        assert raw["operation"] == "read"
        async with env[1]() as db:
            _, data = await visible_change(db, raw, recipients[1], await db.get(User, timur_id))
        assert data["claimant_read_seq"] == sent["seq"]
        assert recipients[2].queue.empty()
    finally:
        for sub in recipients:
            await broker.unsubscribe(sub)


@pytest.mark.asyncio
async def test_stream_filters_hidden_content_blocks_and_revoked_sessions(realtime_env):
    env = realtime_env
    (owner_id, owner), (helper_id, helper), _, _ = await people(env)
    listing = await case(env, owner, category="lost")
    sent = await call(env, "POST", f"/cases/{listing['id']}/comments", helper, {"body": "Видел у фонтана."})
    sub = subscription(owner_id, listing["id"])
    raw = {"table": "comments", "id": sent["id"], "case_id": listing["id"], "operation": "upsert"}
    async with env[1]() as db:
        comment = await db.get(Comment, UUID(sent["id"]))
        comment.moderation_status = "removed"
        await db.commit()
        event, data = await visible_change(db, raw, sub, await db.get(User, owner_id))
        assert event == "reset" and data == {"reason": "visibility"}
    await call(env, "PUT", f"/blocks/{helper_id}", owner)
    async with env[1]() as db:
        event, data = await visible_change(db, raw, subscription(helper_id), await db.get(User, helper_id))
        assert event == "reset" and "id" not in data and "case_id" not in data
    session_id = UUID(decode_access(owner["Authorization"].split()[1])["sid"])
    broker = ChangeHub(settings.test_database_url)
    await broker.subscribe(sub)
    request = SimpleNamespace(is_disconnected=AsyncMock(return_value=False))
    generator = stream(request, sub, session_id, time.time()+30, sessions=env[1], broker=broker)
    assert "event: reset" in await anext(generator)
    async with env[1]() as db:
        session = await db.get(AuthSession, session_id)
        session.revoked_at = utcnow()
        await db.commit()
    assert '"code":"session_expired"' in await anext(generator)
    with pytest.raises(StopAsyncIteration):
        await anext(generator)
    assert broker.task is None


@pytest.mark.asyncio
async def test_stream_coalesces_repeated_entities_and_expires_without_data_polling(env):
    (owner_id, owner), (_, helper), _, _ = await people(env)
    listing = await case(env, owner, category="lost")
    comment = await call(env, "POST", f"/cases/{listing['id']}/comments", helper, {"body": "Ключи у входа."})
    sub = subscription(owner_id, listing["id"])
    session_id = UUID(decode_access(owner["Authorization"].split()[1])["sid"])
    broker = SimpleNamespace(unsubscribe=AsyncMock())
    request = SimpleNamespace(is_disconnected=AsyncMock(return_value=False))
    generator = stream(request, sub, session_id, time.time()+.2, sessions=env[1], broker=broker)
    await anext(generator)
    for table in ("comments", "comment_reactions", "comment_reactions"):
        sub.put({"table": table, "id": comment["id"], "case_id": listing["id"]})
    assert '"kind":"comment"' in await anext(generator)
    assert await anext(generator) == ": heartbeat\n\n"
    assert '"code":"session_expired"' in await anext(generator)
    await generator.aclose()


def test_subscription_bounds_and_safe_neon_endpoint():
    own, other = uuid4(), uuid4()
    sub = subscription(own)
    assert not sub.interested({"table": "messages", "users": [str(other)]})
    assert sub.interested({"table": "auth_sessions", "users": [str(own)]})
    for index in range(65):
        sub.put({"id": index})
    assert sub.queue.qsize() == 1 and sub.queue.get_nowait() == {"reset": "overflow"}
    dsn, options = listener_options("postgresql://user:pass@ep-one-pooler.eu.neon.tech/app?sslmode=require&channel_binding=require")
    assert "ep-one.eu.neon.tech" in dsn and "sslmode" not in dsn and options["ssl"].check_hostname
    dsn, _ = listener_options("postgresql://user:pass@untrusted-pooler.example/app")
    assert "untrusted-pooler.example" in dsn
    profile_city, map_city, elsewhere = uuid4(), uuid4(), uuid4()
    sub = subscription(own, city=profile_city)
    sub.city_ids = frozenset([map_city])
    assert sub.interested({"table": "cases", "city_id": str(profile_city)})
    assert sub.interested({"table": "cases", "city_id": str(map_city)})
    assert sub.interested({"table": "cases", "city_id": str(elsewhere), "previous_city_id": str(map_city)})
    assert not sub.interested({"table": "cases", "city_id": str(elsewhere)})


@pytest.mark.asyncio
async def test_around_message_window_and_notification_target_preserve_privacy(env):
    (_, anna), (_, timur), (_, stranger), _ = await people(env)
    listing = await case(env, anna, category="lost")
    chat = (await opened_chat(env, listing, anna, timur))["chat_id"]
    messages = [await send(env, timur, chat, f"Сообщение номер {index}.") for index in range(7)]
    root = f"/conversations/{chat}/messages"
    middle = await call(env, "GET", root + f"?around={messages[3]['id']}&limit=5", anna)
    assert [x["id"] for x in middle["items"]] == [x["id"] for x in messages[1:6]]
    assert middle["has_more"] and middle["next_cursor"] == messages[1]["id"]
    beginning = await call(env, "GET", root + f"?around={messages[0]['id']}&limit=3", anna)
    assert not beginning["has_more"] and beginning["items"][0]["id"] == messages[0]["id"]
    await call(env, "GET", root + f"?around={messages[0]['id']}&after={messages[1]['id']}", anna, expected=422)
    await call(env, "GET", root + "?around=" + str(uuid4()), anna, expected=404)
    await call(env, "GET", root + f"?around={messages[0]['id']}", stranger, expected=404)
    notifications = (await call(env, "GET", "/notifications", anna))["items"]
    assert {n["message_id"] for n in notifications if n["type"] == "chat_message"} == {x["id"] for x in messages}
    target = SimpleNamespace(type="chat_message", source_event=messages[0]["id"], case_id=UUID(listing["id"]), entity_id=UUID(chat))
    payload = route_payload(target)
    assert payload["message_id"] == messages[0]["id"] and payload["entity_id"] == chat
    target.source_event = "not a UUID"
    assert message_id(target) is None


@pytest.mark.asyncio
async def test_targeted_case_refresh_keeps_filters_and_ownership(env):
    (_, owner), (_, helper), _, _ = await people(env)
    first = await case(env, owner, category="lost", story="Потерял ключи возле парка.")
    other = await case(env, helper, story="Мы обсуждали книги возле фонтана.")
    identifiers = first["id"] + "," + other["id"]
    rows = (await call(env, "GET", "/cases?ids=" + identifiers + "&category=lost", owner))["items"]
    assert [r["id"] for r in rows] == [first["id"]]
    assert not (await call(env, "GET", "/cases?ids=" + first["id"] + "&q=шарф", owner))["items"]
    assert [r["id"] for r in (await call(env, "GET", "/me/cases?ids=" + identifiers, owner))["items"]] == [first["id"]]
    assert not (await call(env, "GET", "/me/followed-cases?ids=" + identifiers, owner))["items"]
    nearby = "/cases/nearby?lat=43.25&lon=76.92&radius_m=2000&ids=" + first["id"]
    assert [r["id"] for r in (await call(env, "GET", nearby, owner))["items"]] == [first["id"]]
    assert not (await call(env, "GET", nearby.replace("43.25", "42.25"), owner))["items"]
    await call(env, "GET", "/cases?ids=invalid", owner, expected=422)
    await call(env, "GET", "/cases?ids=" + ",".join(str(uuid4()) for _ in range(51)), owner, expected=422)


@pytest.mark.asyncio
async def test_stream_releases_dependency_transaction_before_response_body(env, monkeypatch):
    from app.db.session import get_db
    from app.modules.product import sync

    (_, headers), *_ = await people(env)
    app = env[0]._transport.app
    app.include_router(sync.router, prefix="/v1")
    previous = app.dependency_overrides[get_db]
    active = False

    async def tracked_database():
        nonlocal active
        active = True
        try:
            async for db in previous():
                yield db
        finally:
            active = False

    async def finite_stream(*args):
        assert not active, "SSE must not keep an auth transaction or pool slot open"
        yield sync.event("reset", {"reason": "connected"})

    app.dependency_overrides[get_db] = tracked_database
    broker = SimpleNamespace(subscribe=AsyncMock(), unsubscribe=AsyncMock())
    monkeypatch.setattr(sync, "hub", broker)
    monkeypatch.setattr(sync, "stream", finite_stream)
    response = await env[0].get("/v1/sync/events", headers=headers)
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/event-stream")
    assert response.headers["x-accel-buffering"] == "no"
    assert "event: reset" in response.text
    broker.unsubscribe.assert_awaited_once()
    before = broker.subscribe.await_count
    response = await env[0].get("/v1/sync/events")
    assert response.status_code == 401 and broker.subscribe.await_count == before
    response = await env[0].get("/v1/sync/events?case_ids=invalid", headers=headers)
    assert response.status_code == 422 and broker.subscribe.await_count == before
    response = await env[0].get("/v1/sync/events?city_ids=" + ",".join(str(uuid4()) for _ in range(6)), headers=headers)
    assert response.status_code == 422 and broker.subscribe.await_count == before
    map_city = str(uuid4())
    response = await env[0].get("/v1/sync/events?city_ids=" + map_city, headers=headers)
    assert response.status_code == 200
    assert broker.subscribe.call_args.args[0].city_ids == frozenset([UUID(map_city)])


@pytest.mark.asyncio
async def test_comments_replies_photos_and_hints_invalidate_only_affected_cards(realtime_env):
    env = realtime_env
    (_, owner), (_, helper), (reader_id, reader), _ = await people(env)
    broker = ChangeHub(settings.test_database_url)
    sub = subscription(reader_id, city=env[2])
    await broker.subscribe(sub)
    try:
        listing = await case(env, owner, category="lost", photos=[jpeg()])
        raw = await next_kind(sub, "cases")
        assert raw["id"] == listing["id"]
        sub.case_ids = frozenset([UUID(listing["id"])])
        empty(sub)
        parent = await call(env, "POST", f"/cases/{listing['id']}/comments", helper, {"body": "Ключи возле остановки."})
        assert (await next_kind(sub, "cases"))["id"] == listing["id"]
        assert (await call(env, "GET", "/cases?ids=" + listing["id"], reader))["items"][0]["comment_count"] == 1
        empty(sub)
        reply = await call(env, "POST", f"/cases/{listing['id']}/comments", owner,
                           {"body": "Спасибо, проверю.", "reply_to_id": parent["id"]})
        await next_kind(sub, "cases")
        assert (await next_kind(sub, "comments"))["id"] == parent["id"]
        current = await call(env, "GET", f"/cases/{listing['id']}/comments/{parent['id']}", reader)
        assert current["reply_count"] == 1
        empty(sub)
        await call(env, "DELETE", "/comments/" + reply["id"], owner)
        assert (await next_kind(sub, "cases"))["id"] == listing["id"]
        assert (await next_kind(sub, "comments"))["id"] == parent["id"]
        current = await call(env, "GET", f"/cases/{listing['id']}/comments/{parent['id']}", reader)
        assert current["reply_count"] == 0
        empty(sub)
        await call(env, "PUT", "/comments/" + parent["id"] + "/reaction", owner, {"reaction": "like"})
        assert (await next_kind(sub, "comment_reactions"))["id"] == parent["id"]
        assert sub.queue.empty()  # A like must not reload the case or the entire feed.
        await hint(env, listing, helper)
        raw = await next_kind(sub, "cases")
        assert raw["id"] == listing["id"] and "hint_id" not in raw and "helper_id" not in raw
        assert (await call(env, "GET", "/cases?ids=" + listing["id"], reader))["items"][0]["hint_count"] == 1
        empty(sub)
        changed = await call(env, "PATCH", "/cases/" + listing["id"], owner,
                             {"expected_version": listing["version"], "photos": [jpeg("blue"), jpeg("red")]})
        assert changed["photo_count"] == 2 and (await next_kind(sub, "cases"))["id"] == listing["id"]
    finally:
        await broker.unsubscribe(sub)


@pytest.mark.asyncio
async def test_listener_retries_interface_error_during_listen_and_close(monkeypatch):
    import asyncpg

    real_connect = asyncpg.connect
    interrupted = SimpleNamespace(
        add_termination_listener=Mock(),
        add_listener=AsyncMock(side_effect=asyncpg.InterfaceError("connection is closed")),
        is_closed=Mock(return_value=False),
        close=AsyncMock(side_effect=asyncpg.InterfaceError("connection is closed")),
    )
    attempts = 0

    async def flaky_connect(*args, **kwargs):
        nonlocal attempts
        attempts += 1
        if attempts == 1:
            return interrupted
        return await real_connect(*args, **kwargs)

    monkeypatch.setattr(asyncpg, "connect", flaky_connect)
    broker = ChangeHub(settings.test_database_url)
    sub = subscription(uuid4())
    try:
        async with asyncio.timeout(6):
            await broker.subscribe(sub)
        assert attempts == 2 and broker.ready.is_set()
        interrupted.close.assert_awaited_once()
    finally:
        await broker.unsubscribe(sub)
    assert broker.task is None
