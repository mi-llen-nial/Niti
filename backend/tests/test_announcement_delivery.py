"""Exercise the real inbox/worker pipeline using a local database and an APNs mock."""

import asyncio
import json
import re
from uuid import uuid4

import httpx
import pytest
from sqlalchemy import func, select

from app.admin.announcements import router
from app.admin.models import AuditEntry
from app.core.config import settings
from app.integrations import apns
from app.jobs.extensions import handle_job
from app.modules.auth.models import OutboxJob, User
from app.modules.product.models import Notification
from test_admin import admin_env as admin_env, staff_action, staff_login
from test_auth import auth_env as auth_env
from test_product import env as env, call, case, opened_chat, people


def mock_apns(env, monkeypatch, *, hosts=None):
    payloads = []
    monkeypatch.setattr(settings, "apns_enabled", True)
    monkeypatch.setattr(settings, "apns_environment", "sandbox")
    monkeypatch.setattr(settings, "apns_topic", "test.niti")
    monkeypatch.setattr(apns, "SessionLocal", env[1])
    monkeypatch.setattr(apns, "provider_token", lambda: "test-provider")

    def receive(request):
        if hosts is not None:
            hosts.append(request.url.host)
        payloads.append(json.loads(request.content))
        return httpx.Response(200)

    original = httpx.AsyncClient
    monkeypatch.setattr(
        apns.httpx, "AsyncClient", lambda **kw: original(**kw, transport=httpx.MockTransport(receive))
    )
    return payloads


async def register(env, headers, environment="sandbox", expected=204):
    await call(
        env,
        "PUT",
        f"/me/devices/{uuid4()}",
        headers,
        {"token": uuid4().hex * 2, "environment": environment},
        expected=expected,
    )


@pytest.mark.asyncio
async def test_replies_and_messages_notify_recipient_once_and_honor_mutes(env, monkeypatch):
    (owner_id, owner), (_, member), *_ = await people(env)
    payloads = mock_apns(env, monkeypatch)
    await register(env, owner)
    await register(env, member)
    c = await case(env, owner)
    chat = await opened_chat(env, c, owner, member)
    comment = {"body": "Посмотрите у входа в парк."}
    message = {"body": "Нашел ваш ежедневник.", "client_message_id": str(uuid4())}
    for path, body in [
        (f"/cases/{c['id']}/comments", comment),
        (f"/chats/{chat['chat_id']}/messages", message),
    ]:
        key = str(uuid4())
        await call(env, "POST", path, member, body, key=key)
        await call(env, "POST", path, member, body, key=key)
    async with env[1]() as db:
        deliveries = (
            await db.execute(
                select(Notification, OutboxJob)
                .join(OutboxJob, OutboxJob.reference_id == Notification.id)
                .where(OutboxJob.kind == "push", Notification.type.in_(("claim", "comment", "chat_message")))
            )
        ).all()
    assert sorted(n.type for n, _ in deliveries) == ["chat_message", "claim", "comment"]
    assert all(n.recipient_id == job.user_id == owner_id for n, job in deliveries)
    for n, job in deliveries:
        await apns.process_push(job)
        alert = payloads[-1]["aps"]["alert"]
        assert alert == {"title": "Niti", "body": apns.alert_text(n.type, "")}
        assert payloads[-1]["event_id"] == str(n.id)
        assert comment["body"] not in str(alert) and message["body"] not in str(alert)
    await call(env, "PATCH", "/me/settings", owner, {"notification_preferences": {"chats": False}})
    queued = next(job for notice, job in deliveries if notice.type == "chat_message")
    await apns.process_push(queued)
    assert len(payloads) == 3
    await call(
        env,
        "POST",
        f"/chats/{chat['chat_id']}/messages",
        member,
        {"body": "Увидимся у входа.", "client_message_id": str(uuid4())},
    )
    async with env[1]() as db:
        notices = (await db.scalars(select(Notification).where(Notification.type == "chat_message"))).all()
        assert len(notices) == 2
        assert (
            await db.scalar(
                select(func.count(OutboxJob.id)).where(
                    OutboxJob.reference_id.in_([n.id for n in notices]), OutboxJob.kind == "push"
                )
            )
            == 1
        )


@pytest.mark.asyncio
async def test_broadcast_preview_send_replay_and_withdrawal(admin_env, monkeypatch):
    env = admin_env
    client = env[0]
    client._transport.app.include_router(router)
    assert (await client.get("/admin/announcements")).status_code == 401
    users = await people(env)
    payloads = mock_apns(env, monkeypatch)
    for _, headers in users[:2]:
        await call(
            env, "PATCH", "/me/settings", headers, {"notification_preferences": {"announcements": True}}
        )
        await register(env, headers)
    csrf, _ = await staff_login(env)
    text = "В субботу встречаемся у парка."
    path = "/admin/announcements"
    assert (await client.post(path + "/preview", data={"text": text})).status_code == 403
    preview = await client.post(path + "/preview", data={"text": text, "csrf": csrf})
    assert preview.status_code == 200 and "· 2" in preview.text
    form = dict(re.findall(r'<input type="hidden" name="([^"]+)" value="([^"]*)">', preview.text))
    assert form["text"] == text and form["preview_signature"]
    assert (await client.post(path + "/send", data={**form, "text": "Изменено"})).status_code == 403
    async with env[1]() as db:
        assert (
            await db.scalar(select(func.count(Notification.id)).where(Notification.type == "announcement"))
            == 0
        )
    results = await asyncio.gather(*(client.post(path + "/send", data=form) for _ in range(2)))
    assert all(r.status_code == 303 for r in results)
    report = await client.get(results[0].headers["location"])
    assert "Добавлено во «Входящие» · 2" in report.text
    await call(
        env, "PATCH", "/me/settings", users[1][1], {"notification_preferences": {"announcements": False}}
    )
    async with env[1]() as db:
        assert (
            await db.scalar(select(func.count(AuditEntry.id)).where(AuditEntry.action == "send_announcement"))
            == 1
        )
        jobs = (await db.scalars(select(OutboxJob).where(OutboxJob.kind == "announcement_push"))).all()
        assert {job.user_id for job in jobs} == {uid for uid, _ in users[:2]}
        for job in jobs:
            await handle_job(db, job)
            await handle_job(db, job)
        await db.commit()
        pushes = (await db.scalars(select(OutboxJob).where(OutboxJob.kind == "push"))).all()
    assert len(pushes) == 1 and pushes[0].user_id == users[0][0]
    await apns.process_push(pushes[0])
    assert payloads[0]["aps"]["alert"] == {"title": "Niti", "body": text}
    assert (await call(env, "GET", "/notifications", users[0][1]))["items"][0]["title"] == text
    assert (await call(env, "GET", "/notifications", users[2][1]))["items"] == []
    async with env[1]() as db:
        operator = await db.scalar(select(User).where(User.email == "staff@example.com"))
        operator.role = "moderator"
        await db.commit()
    assert (await client.post(path + "/send", data=form)).status_code == 403


@pytest.mark.asyncio
async def test_dual_environment_broadcast_routes_each_device_to_its_provider(admin_env, monkeypatch):
    env = admin_env
    client = env[0]
    client._transport.app.include_router(router)
    users = await people(env)
    hosts = []
    payloads = mock_apns(env, monkeypatch, hosts=hosts)
    await register(env, users[1][1], "production", expected=409)
    monkeypatch.setattr(settings, "apns_environment", "both")
    for (_, headers), environment in zip(users[:2], ("sandbox", "production")):
        available = await call(env, "GET", "/me/devices/status?environment=" + environment, headers)
        assert available == {"available": True}
        await call(
            env, "PATCH", "/me/settings", headers, {"notification_preferences": {"announcements": True}}
        )
        await register(env, headers, environment)
    csrf, _ = await staff_login(env)
    preview = await client.post("/admin/announcements/preview", data={"csrf": csrf, "text": "Новости района"})
    form = dict(re.findall(r'<input type="hidden" name="([^"]+)" value="([^"]*)">', preview.text))
    assert (await client.post("/admin/announcements/send", data=form)).status_code == 303
    async with env[1]() as db:
        jobs = (await db.scalars(select(OutboxJob).where(OutboxJob.kind == "announcement_push"))).all()
        assert len(jobs) == 2
        for job in jobs:
            await handle_job(db, job)
        await db.commit()
        pushes = (await db.scalars(select(OutboxJob).where(OutboxJob.kind == "push"))).all()
    assert len(pushes) == 2
    production_job = next(job for job in pushes if job.user_id == users[1][0])
    monkeypatch.setattr(settings, "apns_environment", "sandbox")
    await apns.process_push(production_job)
    assert not hosts
    monkeypatch.setattr(settings, "apns_environment", "both")
    for job in pushes:
        await apns.process_push(job)
    assert sorted(hosts) == ["api.push.apple.com", "api.sandbox.push.apple.com"]
    assert all(p["aps"]["alert"]["body"] == "Новости района" for p in payloads)


@pytest.mark.asyncio
async def test_foreground_poll_respects_muted_types_when_apns_is_off(env, monkeypatch):
    (uid, headers), *_ = await people(env)
    monkeypatch.setattr(settings, "apns_enabled", False)
    async with env[1]() as db:
        for kind in ("announcement", "chat_message"):
            db.add(Notification(recipient_id=uid, type=kind, title=kind, source_event=str(uuid4())))
        await db.commit()
    path = "/notifications/unread-count?preview=true&since=2020-01-01T00:00:00Z"

    async def choose(**values):
        await call(env, "PATCH", "/me/settings", headers, {"notification_preferences": values})
        return await call(env, "GET", path, headers)

    # Service news requires consent even for the polling banner.
    assert (await call(env, "GET", path, headers))["latest"]["type"] == "chat_message"
    muted = await choose(chats=False)
    assert muted["count"] == 2 and "latest" not in muted
    assert (await choose(announcements=True))["latest"]["type"] == "announcement"
    assert (await choose(announcements=False, chats=True))["latest"]["type"] == "chat_message"

@pytest.mark.asyncio
async def test_held_reply_notifies_owner_and_parent_only_after_approval(admin_env, monkeypatch):
    env = admin_env
    users = await people(env)
    owner, commenter, respondent = [headers for _, headers in users[:3]]
    listing = await case(env, owner)
    path = f"/cases/{listing['id']}/comments"
    parent = await call(env, "POST", path, commenter, {"body": "Куда принести находку?"})
    payloads = mock_apns(env, monkeypatch)
    for headers in (owner, commenter):
        await register(env, headers)
    held = await call(env, "POST", path, respondent,
                      {"body": "Там каждый день открыто с обеда.", "reply_to_id": parent["id"]})
    assert held["moderation_status"] == "pending_review"

    async def deliveries():
        async with env[1]() as db:
            notices = (await db.scalars(select(Notification).where(
                Notification.source_event.in_(["comment:" + held["id"], "comment-reply:" + held["id"]])
            ))).all()
            return (await db.scalars(select(OutboxJob).where(
                OutboxJob.kind == "push", OutboxJob.reference_id.in_([n.id for n in notices])
            ))).all()

    assert await deliveries() == []
    csrf, _ = await staff_login(env)
    key = str(uuid4())
    for _ in range(2):
        assert (await staff_action(env, csrf, "comment", held, "approve", key=key)).status_code == 303
    jobs = await deliveries()
    assert {j.user_id for j in jobs} == {uid for uid, _ in users[:2]} and len(jobs) == 2
    await apns.process_push(jobs[0])
    assert len(payloads) == 1
    await call(env, "DELETE", "/comments/" + held["id"], respondent)
    await apns.process_push(jobs[1])
    assert len(payloads) == 1
    assert all(n["entity_id"] != held["id"] for n in (await call(env, "GET", "/notifications", commenter))["items"])
