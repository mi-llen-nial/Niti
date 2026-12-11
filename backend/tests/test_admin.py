"""Staff access, CSRF, appeals and complete erasure use the actual PostgreSQL schema."""

from uuid import UUID, uuid4

import pytest
import pytest_asyncio
from sqlalchemy import select

from test_auth import auth_env as auth_env, login
from test_product import env as env, case, hint, call, opened_chat, people
from app.admin.router import router
from app.admin.deletion import purge_account
from app.admin.models import AuditEntry, DeletionJob, ModerationAction, CommunityTask
from app.core.config import settings
from app.core.security import decrypt_payload
from app.modules.auth.models import AuthChallenge, AuthSession, OutboxJob, User
from app.modules.product.models import Block, Case, Hint, Message, ProductIdempotency
from app.modules.product import services as domain


@pytest_asyncio.fixture
async def admin_env(env, monkeypatch, tmp_path):
    env[0]._transport.app.include_router(router)
    monkeypatch.setattr(settings, "deletion_journal_path", str(tmp_path / "deletions.jsonl"))
    return env


async def staff_login(env):
    tokens, headers = await login(env, "staff@example.com")
    async with env[1]() as db:
        staff = await db.get(User, UUID(tokens["user"]["id"]))
        staff.role = "admin"
        await db.commit()
    response = await env[0].post("/admin/session", headers=headers)
    assert response.status_code == 200
    return env[0].cookies.get("findudu_csrf"), headers


async def staff_action(
    env, csrf, kind, obj, action, *, report_id=None, key=None, reason="Подтверждено по связанному обращению"
):
    response = await env[0].post(
        "/admin/actions",
        data={
            "csrf": csrf,
            "operation_id": key or str(uuid4()),
            "target_type": kind,
            "target_id": obj["id"],
            "version": obj.get("version", ""),
            "report_id": report_id or "",
            "action": action,
            "reason": reason,
        },
    )
    return response


@pytest.mark.asyncio
async def test_report_checks_private_acl_and_retry(admin_env):
    users = await people(admin_env)
    _, author = users[0]
    _, helper = users[1]
    _, stranger = users[3]
    c = await case(admin_env, author)
    h = await hint(admin_env, c, helper)
    payload = {"target_type": "hint", "target_id": h["id"], "reason": "false_hint", "details": "Это мой текст жалобы."}
    await call(admin_env, "POST", "/reports", stranger, payload, 404)
    key = str(uuid4())
    first = await call(admin_env, "POST", "/reports", author, payload, 201, key)
    retry = await call(admin_env, "POST", "/reports", author, payload, 201, key)
    assert first["id"] == retry["id"]
    await call(admin_env, "POST", "/reports", author, {**payload, "reason": "spam"}, 409, key)
    assert (await call(admin_env, "GET", "/me/reports", stranger))["items"] == []
    assert "details" not in first and "helper" not in first
    assert (await call(admin_env, "GET", "/me/reports", author))["items"][0]["details"] == payload["details"]


@pytest.mark.asyncio
async def test_community_excludes_involved_before_paging(admin_env, monkeypatch):
    users = await people(admin_env)
    author_id, author = users[0]
    viewer_id, viewer = users[1]
    await call(admin_env, "GET", "/community-reviews", viewer, expected=403)
    visible = await case(admin_env, author)
    involved = await case(admin_env, author)
    await hint(admin_env, involved, viewer)
    async with admin_env[1]() as db:
        for index in range(105):
            db.add(CommunityTask(case_id=UUID(involved["id"]), owner_id=author_id, excerpt=f"Hidden {index}"))
        allowed = [
            CommunityTask(
                id=uuid4(), case_id=UUID(visible["id"]), owner_id=author_id, excerpt="Безопасный отрывок"
            )
            for _ in range(2)
        ]
        db.add_all(allowed)
        ids = {str(row.id) for row in allowed}
        await db.commit()

    async def inspector_stats(db, user):
        return {"confirmed_solved_count": 40}

    monkeypatch.setattr(domain, "profile_stats", inspector_stats)
    first = await call(admin_env, "GET", "/community-reviews?limit=1", viewer)
    assert len(first["items"]) == 1 and first["has_more"]
    second = await call(admin_env, "GET", "/community-reviews?limit=1&cursor=" + first["next_cursor"], viewer)
    assert not second["has_more"]
    assert {first["items"][0]["id"], second["items"][0]["id"]} == ids
    assert set(first["items"][0]) == {"id", "excerpt"}
    await call(admin_env, "GET", "/community-reviews?cursor=" + first["next_cursor"], author, expected=422)
    async with admin_env[1]() as db:
        owner = await db.get(User, author_id)
        owner.status = "deleting"
        await db.commit()
    assert (await call(admin_env, "GET", "/community-reviews", viewer))["items"] == []
    await call(
        admin_env,
        "PUT",
        "/community-reviews/" + first["items"][0]["id"] + "/vote",
        viewer,
        {"vote": "violation"},
        404,
    )


@pytest.mark.asyncio
async def test_staff_role_csrf_context_audit_and_case_removal(admin_env):
    users = await people(admin_env)
    _, author = users[0]
    _, viewer = users[1]
    c = await case(admin_env, author)
    r = await call(
        admin_env,
        "POST",
        "/reports",
        viewer,
        {"target_type": "case", "target_id": c["id"], "reason": "personal_data"},
        201,
    )
    assert (await admin_env[0].post("/admin/session", headers=viewer)).status_code == 403
    csrf, _ = await staff_login(admin_env)
    page = await admin_env[0].get("/admin/reports/" + r["id"])
    assert page.status_code == 200 and c["story"] in page.text
    assert page.headers["cache-control"] == "no-store"
    assert (
        await staff_action(admin_env, "invalid", "case", c, "remove", report_id=r["id"])
    ).status_code == 403
    key = str(uuid4())
    assert (
        await staff_action(admin_env, csrf, "case", c, "remove", report_id=r["id"], key=key)
    ).status_code == 303
    assert (
        await staff_action(admin_env, csrf, "case", c, "remove", report_id=r["id"], key=key)
    ).status_code == 303
    await call(admin_env, "GET", "/cases/" + c["id"], viewer, expected=404)
    async with admin_env[1]() as db:
        rows = (await db.scalars(select(ModerationAction))).all()
        assert len(rows) == 1
        assert await db.scalar(select(AuditEntry.id).where(AuditEntry.report_id == UUID(r["id"])))


@pytest.mark.asyncio
async def test_banned_user_can_appeal_but_cannot_reenter_product(admin_env):
    users = await people(admin_env)
    uid, headers = users[1]
    csrf, _ = await staff_login(admin_env)
    assert (await staff_action(admin_env, csrf, "user", {"id": str(uid)}, "ban")).status_code == 303
    await call(admin_env, "GET", "/cases", headers, expected=401)
    tokens, limited = await login(admin_env, "helper@example.com", onboard=False)
    assert tokens["scope"] == "account_limited"
    await call(admin_env, "GET", "/cases", limited, expected=403)
    actions = await call(admin_env, "GET", "/me/moderation-actions", limited)
    action = actions["items"][0]
    created = await call(
        admin_env,
        "POST",
        "/moderation-actions/" + action["id"] + "/appeals",
        limited,
        {"body": "Прошу пересмотреть обстоятельства решения."},
        201,
    )
    submitted, = (await call(admin_env, "GET", "/me/appeals", limited))["items"]
    assert submitted["body"] == "Прошу пересмотреть обстоятельства решения."
    assert not (await call(admin_env, "GET", "/me/appeals", users[3][1]))["items"]
    for invalid in ({}, {"outcome": "unknown"}, {"outcome": "overturn"}):
        response = await admin_env[0].post(
            "/admin/appeals/" + created["id"],
            data={"csrf": csrf, "decision": "Пересмотр обстоятельств обращения", **invalid},
        )
        assert response.status_code == 422
    response = await admin_env[0].post(
        "/admin/appeals/" + created["id"],
        data={
            "csrf": csrf,
            "operation_id": str(uuid4()),
            "outcome": "overturn",
            "decision": "Основания блокировки не подтвердились",
        },
    )
    assert response.status_code == 303
    await call(admin_env, "GET", "/cases", limited, expected=401)
    _, restored = await login(admin_env, "helper@example.com")
    await call(admin_env, "GET", "/cases", restored)


@pytest.mark.asyncio
async def test_secret_html_is_escaped_and_direct_private_staff_access_is_denied(admin_env):
    users = await people(admin_env)
    _, author = users[0]
    _, helper = users[1]
    c = await case(admin_env, author)
    h = await hint(admin_env, c, helper, body="<script>alert(1)</script> Приватные обстоятельства.")
    r = await call(
        admin_env,
        "POST",
        "/reports",
        author,
        {"target_type": "hint", "target_id": h["id"], "reason": "spam"},
        201,
    )
    await staff_login(admin_env)
    denied = await admin_env[0].get("/admin/review/hint/" + h["id"])
    assert denied.status_code == 404
    response = await admin_env[0].get("/admin/reports/" + r["id"])
    assert response.status_code == 200
    assert "&lt;script&gt;" in response.text and "<script>alert(1)</script>" not in response.text


@pytest.mark.asyncio
async def test_delete_hides_immediately_and_erases_secondary_storage(admin_env):
    users = await people(admin_env)
    author_id, author = users[0]
    _, helper = users[1]
    from test_case_photos import jpeg
    assert (await call(admin_env, "PUT", "/me/avatar", author, {"image": jpeg()}))["avatar_version"]
    c = await case(admin_env, author, photos=[jpeg(), jpeg("purple")])
    assert c["photo_count"] == 2
    independent = await case(admin_env, helper, category="witnesses")
    h = await hint(admin_env, independent, author, body="Сведения отправителя для последующего удаления.")
    cl = await opened_chat(admin_env, c, author, helper)
    async with admin_env[1]() as db:
        db.add(Block(blocker_id=users[3][0], blocked_id=author_id, context_label="Old private username"))
        db.add(CommunityTask(case_id=UUID(c["id"]), owner_id=author_id, excerpt="Удаляемый отрывок"))
        for session in (await db.scalars(select(AuthSession).where(AuthSession.user_id == author_id))).all():
            session.device_label = "Личное имя устройства"
        await db.commit()
    await call(
        admin_env,
        "POST",
        "/chats/" + cl["chat_id"] + "/messages",
        author,
        {"body": "Приватный текст удаляемого автора", "client_message_id": str(uuid4())},
    )
    response = await call(admin_env, "POST", "/auth/reauth/request", author, {"operation": "delete_account"})
    async with admin_env[1]() as db:
        job = await db.scalar(
            select(OutboxJob).where(OutboxJob.reference_id == UUID(response["challenge_id"]))
        )
        code = decrypt_payload(job.payload_cipher)["code"]
    proof = await call(
        admin_env,
        "POST",
        "/auth/reauth/verify",
        author,
        {"challenge_id": response["challenge_id"], "code": code},
    )
    receipt = await call(admin_env, "DELETE", "/me", author, {"reauth_proof": proof["reauth_proof"]})
    listed = await call(admin_env, "GET", "/me/blocks", users[3][1])
    assert "Old private username" not in str(listed)
    await call(admin_env, "GET", "/me", author, expected=401)
    await call(admin_env, "GET", "/cases/" + c["id"], helper, expected=404)
    assert (await call(admin_env, "GET", "/cases/" + independent["id"], helper))["id"] == independent["id"]
    async with admin_env[1]() as db:
        task = await db.scalar(select(CommunityTask).where(CommunityTask.owner_id == author_id))
        assert task.status == "closed" and task.excerpt == ""
        job = await db.scalar(select(DeletionJob).where(DeletionJob.user_id == author_id))
        await purge_account(db, job)
        await purge_account(db, job)
        await db.commit()
        assert not await db.scalar(select(Block.id).where(Block.blocked_id == author_id))
        assert not any(
            (await db.scalars(select(AuthSession.device_label).where(AuthSession.user_id == author_id))).all()
        )
    status = await admin_env[0].get("/v1/me/deletion-status", params={"receipt": receipt["receipt"]})
    assert status.status_code == 200 and status.json()["status"] == "completed"
    async with admin_env[1]() as db:
        user = await db.get(User, author_id)
        assert user.email is None and user.username is None and user.status == "deleted"
        assert user.avatar_version is None
        assert await db.scalar(select(User.avatar_image).where(User.id == author_id)) is None
        record = await db.get(Case, UUID(c["id"]))
        assert record.story == "" and record.answer_hmac is None
        assert record.photo_count == 0 and await db.scalar(select(Case.photos).where(Case.id == record.id)) is None
        assert (await db.get(Hint, UUID(h["id"]))).removed_at
        assert all(
            x.body is None
            for x in (await db.scalars(select(Message).where(Message.sender_id == author_id))).all()
        )
        assert not await db.scalar(select(ProductIdempotency).where(ProductIdempotency.actor_id == author_id))
        assert not await db.scalar(
            select(AuthChallenge.id).where(AuthChallenge.email == "author@example.com")
        )
    assert (await admin_env[0].get("/v1/me/deletion-status", params={"receipt": "wrong"})).status_code == 404


@pytest.mark.asyncio
async def test_legal_pages_and_unconfigured_aasa_are_real_routes(admin_env):
    for path in ("/terms", "/privacy", "/admin/login"):
        response = await admin_env[0].get(path)
        assert response.status_code == 200 and "Niti" in response.text
    response = await admin_env[0].get("/.well-known/apple-app-site-association")
    assert response.status_code == 200 and "applinks" in response.json()

@pytest.mark.asyncio
async def test_publisher_access_is_scoped_and_revocable(admin_env, monkeypatch):
    client = admin_env[0]
    tokens, headers = await login(admin_env, "publisher@example.com")
    user_id = tokens["user"]["id"]
    assert (await client.post("/admin/session", headers=headers)).status_code == 403
    monkeypatch.setattr(settings, "publisher_user_id", user_id)
    assert (await client.post("/admin/session", headers=headers)).status_code == 200
    home = await client.get("/admin", follow_redirects=False)
    assert home.status_code == 303 and home.headers["location"] == "/admin/announcements"
    assert (await client.get("/admin/audit")).status_code == 403
    monkeypatch.setattr(settings, "publisher_user_id", "")
    assert (await client.get("/admin")).status_code == 401
    assert (await client.get("/v1/me", headers=headers)).status_code == 200
