"""Behavior and authorization tests against isolated PostgreSQL/PostGIS schemas."""

import asyncio
from datetime import timedelta
from uuid import UUID, uuid4

import pytest
import pytest_asyncio
from sqlalchemy import select, func

from test_auth import auth_env as auth_env, login
from app.db.base import utcnow
from app.modules.product.router import router
from app.modules.product.models import Case, Hint, Ledger, Message, Chat, CheckAttempt
from app.modules.product.services import adjust_award, public_policy, private_policy
from app.core.errors import AppError


@pytest_asyncio.fixture
async def env(auth_env):
    client, sessions, city, district = auth_env
    client._transport.app.include_router(router, prefix="/v1")
    return auth_env


async def people(env):
    result = []
    for name in ("author", "helper", "claimant", "outsider"):
        tokens, headers = await login(env, name + "@example.com")
        result.append((UUID(tokens["user"]["id"]), headers))
    return result


async def call(env, method, path, headers, body=None, expected=200, key=None):
    response = await env[0].request(
        method, "/v1" + path, headers={**headers, "Idempotency-Key": key or str(uuid4())}, json=body
    )
    assert response.status_code == expected, (path, response.status_code, response.text)
    return response.json() if response.content else None


async def case(env, headers, category="meeting", **kwargs):
    data = {
        "category": category,
        "city_id": str(env[2]),
        "district_id": str(env[3]),
        "story": "Мы встретились в городском парке и долго обсуждали книги.",
        "place_label": "Городской парк",
        "occurred_label": "Прошлая суббота",
        "latitude": 43.25,
        "longitude": 76.92,
        "is_anonymous": True,
        "adult_search_confirmed": True,
        "respects_refusal": True,
    }
    if category == "meeting":
        data.update(question="Как называлась книга?", answer="Лунный сад")
    if category == "lost":
        data.update(lost_direction="lost", lost_kind="item")
    data.update(kwargs)
    return await call(env, "POST", "/cases", headers, data)


async def hint(env, c, headers, **kwargs):
    data = {"source": "firsthand", "body": "Я помню обстоятельства и могу передать ссылку."}
    data.update(kwargs)
    return await call(env, "POST", f"/cases/{c['id']}/hints", headers, data)


async def claim(env, c, headers, desired=True, **kwargs):
    proof = None
    if c["question"]:
        proof = (
            await call(env, "POST", f"/cases/{c['id']}/check-answer", headers, {"answer": "Лунный сад"})
        )["proof"]
    return await call(
        env,
        "POST",
        f"/cases/{c['id']}/claims",
        headers,
        {"proof": proof, "desired_contact": desired, "context": "Помню эту встречу.", **kwargs},
    )


async def opened_chat(env, c, author, claimant):
    cl = await claim(env, c, claimant)
    cl = await call(
        env,
        "POST",
        f"/claims/{cl['id']}/accept",
        author,
        {"expected_version": cl["version"], "grant_contact": True},
    )
    assert cl["chat_id"]
    return cl


@pytest.mark.asyncio
async def test_anonymous_case_visibility_pi_filter_and_idempotency(env):
    users = await people(env)
    aid, author = users[0]
    _, other = users[1]
    c = await case(env, author)
    feed = await call(env, "GET", "/cases", other)
    public = feed["items"][0]
    assert public["author"] is None and public["author_display_name"] == "Аноним"
    assert str(aid) not in str(public) and "email" not in public and "answer" not in public
    detail = await call(env, "GET", f"/cases/by-number/{c['public_number']}", other)
    assert detail["id"] == c["id"] and not detail["is_mine"]
    await call(
        env, "POST", f"/cases/{c['id']}/comments", other, {"body": "Пишите на person@example.com"}, 422
    )
    await call(
        env,
        "POST",
        f"/cases/{c['id']}/hints",
        author,
        {"source": "firsthand", "body": "Моя собственная подсказка."},
        409,
    )
    key = str(uuid4())
    data = {"body": "Там есть стойка забытых вещей."}
    a = await call(env, "POST", f"/cases/{c['id']}/comments", other, data, key=key)
    b = await call(env, "POST", f"/cases/{c['id']}/comments", other, data, key=key)
    assert a["id"] == b["id"]
    await call(
        env, "POST", f"/cases/{c['id']}/comments", other, {"body": "Совсем другой текст."}, 409, key=key
    )


@pytest.mark.asyncio
async def test_hint_acl_concurrent_helpful_and_single_award(env):
    users = await people(env)
    _, author = users[0]
    helper_id, helper = users[1]
    _, stranger = users[3]
    c = await case(env, author)
    h = await hint(env, c, helper)
    assert (await call(env, "GET", f"/hints/{h['id']}", author))["body"] == h["body"]
    await call(env, "GET", f"/hints/{h['id']}", stranger, expected=404)
    body = {"expected_version": h["version"], "review": "helpful"}
    results = await asyncio.gather(
        *[call(env, "PUT", f"/hints/{h['id']}/review", author, body) for _ in range(2)]
    )
    assert all(r["review_status"] == "helpful" for r in results)
    h2 = await hint(env, c, helper, body="Я уточнил обстоятельства у знакомого.")
    await call(
        env,
        "PUT",
        f"/hints/{h2['id']}/review",
        author,
        {"expected_version": h2["version"], "review": "helpful"},
    )
    stats = await call(env, "GET", "/me/progression", helper)
    assert stats["points"] == 30 and stats["helpful_hint_count"] == 2 and stats["current_rank"] == "Следопыт"
    async with env[1]() as db:
        assert (
            await db.scalar(select(func.count()).select_from(Ledger).where(Ledger.user_id == helper_id)) == 1
        )
        row = await db.get(Hint, UUID(h["id"]))
        assert h["body"] not in row.body


@pytest.mark.asyncio
async def test_two_consents_chat_retry_acl_and_block(env):
    users = await people(env)
    aid, author = users[0]
    _, helper = users[1]
    cid, claimant = users[2]
    _, outsider = users[3]
    c = await case(env, author)
    cl = await claim(env, c, claimant)
    assert cl["owner_consent"] == "unknown"
    owner_list = await call(env, "GET", f"/cases/{c['id']}/claims", author)
    assert owner_list["items"][0]["claimant"] is None
    cl = await call(
        env,
        "POST",
        f"/claims/{cl['id']}/accept",
        author,
        {"expected_version": cl["version"], "grant_contact": False},
    )
    assert not cl["chat_id"] and not (await call(env, "GET", "/chats", author))["items"]
    cl = await call(
        env,
        "PUT",
        f"/claims/{cl['id']}/consent",
        author,
        {"expected_version": cl["version"], "status": "granted"},
    )
    chat_id = cl["chat_id"]
    assert chat_id
    await call(env, "GET", f"/chats/{chat_id}", helper, expected=404)
    body = {"body": "Рад снова встретиться.", "client_message_id": str(uuid4())}
    messages = await asyncio.gather(
        *[call(env, "POST", f"/chats/{chat_id}/messages", author, body) for _ in range(2)]
    )
    assert messages[0]["id"] == messages[1]["id"] and messages[0]["seq"] == 1
    assert (await call(env, "GET", f"/chats/{chat_id}", claimant))["unread_count"] == 1
    await call(env, "PUT", f"/chats/{chat_id}/read", claimant, {"last_read_seq": 1})
    assert (await call(env, "GET", f"/chats/{chat_id}", claimant))["unread_count"] == 0
    block = await call(env, "PUT", f"/blocks/{cid}", author)
    await call(
        env,
        "POST",
        f"/chats/{chat_id}/messages",
        claimant,
        {"body": "Еще одно сообщение.", "client_message_id": str(uuid4())},
        409,
    )
    await call(env, "DELETE", f"/me/blocks/{block['id']}", author)
    await call(
        env,
        "POST",
        f"/chats/{chat_id}/messages",
        claimant,
        {"body": "После разблокировки.", "client_message_id": str(uuid4())},
        409,
    )
    assert (await call(env, "GET", f"/chats/{chat_id}/messages", claimant))["items"][0]["body"] == body[
        "body"
    ]
    async with env[1]() as db:
        assert await db.scalar(select(func.count()).select_from(Chat)) == 1
        assert await db.scalar(select(func.count()).select_from(Message)) == 1


@pytest.mark.asyncio
async def test_resolution_contact_rewards_and_repeats(env):
    users = await people(env)
    _, author = users[0]
    hid, helper = users[1]
    _, claimant = users[2]
    c = await case(env, author)
    h = await hint(env, c, helper)
    await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    cl = await opened_chat(env, c, author, claimant)
    body = {
        "expected_version": c["version"],
        "outcome": "found_contact",
        "verification_kind": "participant_confirmed",
        "claim_id": cl["id"],
        "decisive_hint_id": h["id"],
    }
    r = await call(env, "POST", f"/cases/{c['id']}/resolution", author, body)
    assert r["status"] == "confirmed"
    again = await call(env, "POST", f"/cases/{c['id']}/resolution", author, body)
    assert again["id"] == r["id"]
    stats = await call(env, "GET", "/me/progression", helper)
    assert stats["points"] == 230 and stats["confirmed_solved_count"] == 1
    assert (await call(env, "GET", f"/cases/{c['id']}", author))["lifecycle"] == "solved"
    await call(
        env,
        "POST",
        f"/cases/{c['id']}/hints",
        helper,
        {"source": "firsthand", "body": "Еще одна подсказка."},
        409,
    )
    async with env[1]() as db:
        assert await db.scalar(select(func.count()).select_from(Ledger).where(Ledger.user_id == hid)) == 3


@pytest.mark.asyncio
async def test_declined_contact_never_exposes_profile_or_gives_bonus(env):
    users = await people(env)
    _, author = users[0]
    _, helper = users[1]
    claimant_id, claimant = users[2]
    c = await case(env, author)
    h = await hint(env, c, helper)
    await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    cl = await claim(env, c, claimant, False)
    await call(
        env,
        "POST",
        f"/claims/{cl['id']}/accept",
        author,
        {"expected_version": cl["version"], "grant_contact": True},
        409,
    )
    cl = await call(
        env,
        "POST",
        f"/claims/{cl['id']}/accept",
        author,
        {"expected_version": cl["version"], "grant_contact": False},
    )
    assert cl["claimant"] is None and str(claimant_id) not in str(cl) and not cl["chat_id"]
    r = await call(
        env,
        "POST",
        f"/cases/{c['id']}/resolution",
        author,
        {
            "expected_version": c["version"],
            "outcome": "found_no_contact",
            "claim_id": cl["id"],
            "decisive_hint_id": h["id"],
        },
    )
    assert r["status"] == "confirmed"
    assert not (await call(env, "GET", "/chats", author))["items"]
    assert (await call(env, "GET", "/me/progression", helper))["points"] == 180


@pytest.mark.asyncio
async def test_return_needs_both_confirmations(env):
    users = await people(env)
    _, author = users[0]
    _, helper = users[1]
    c = await case(env, author, "lost")
    h = await hint(env, c, helper)
    await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    cl = await opened_chat(env, c, author, helper)
    r = await call(
        env,
        "POST",
        f"/cases/{c['id']}/resolution",
        author,
        {
            "expected_version": c["version"],
            "outcome": "item_returned",
            "claim_id": cl["id"],
            "decisive_hint_id": h["id"],
        },
    )
    assert r["status"] == "pending_confirmation"
    assert (await call(env, "GET", f"/cases/{c['id']}", author))["lifecycle"] == "open"
    await call(
        env, "POST", f"/resolutions/{r['id']}/confirm", helper, {"expected_version": r["version"] + 1}, 409
    )
    r = await call(env, "POST", f"/resolutions/{r['id']}/confirm", helper, {"expected_version": r["version"]})
    assert r["status"] == "confirmed" and (await call(env, "GET", "/me/progression", helper))["points"] == 180


@pytest.mark.asyncio
async def test_witnesses_multiple_claims_and_external_result(env):
    users = await people(env)
    _, author = users[0]
    _, helper = users[1]
    _, claimant = users[2]
    c = await case(env, author, "witnesses")
    for headers in (helper, claimant):
        cl = await claim(env, c, headers)
        await call(
            env,
            "POST",
            f"/claims/{cl['id']}/accept",
            author,
            {"expected_version": cl["version"], "grant_contact": True},
        )
    assert (await call(env, "GET", f"/cases/{c['id']}", author))["lifecycle"] == "open"
    r = await call(
        env,
        "POST",
        f"/cases/{c['id']}/resolution",
        author,
        {
            "expected_version": c["version"],
            "outcome": "information_received",
            "verification_kind": "author_reported",
        },
    )
    assert r["status"] == "confirmed" and r["claim_id"] is None
    assert (await call(env, "GET", "/me/progression", helper))["points"] == 0


@pytest.mark.asyncio
async def test_proof_account_binding_version_and_failed_attempts(env):
    users = await people(env)
    _, author = users[0]
    uid, helper = users[1]
    _, claimant = users[2]
    c = await case(env, author)
    await call(env, "POST", f"/cases/{c['id']}/check-answer", helper, {"answer": "Неверный ответ"}, 422)
    async with env[1]() as db:
        row = await db.get(CheckAttempt, (uid, UUID(c["id"])))
        assert row.attempts == 1
    proof = await call(env, "POST", f"/cases/{c['id']}/check-answer", helper, {"answer": "Лунный сад"})
    await call(
        env,
        "POST",
        f"/cases/{c['id']}/claims",
        claimant,
        {"proof": proof["proof"], "desired_contact": True},
        422,
    )
    await call(
        env,
        "PATCH",
        f"/cases/{c['id']}",
        author,
        {
            "expected_version": c["version"],
            "check_action": "replace",
            "question": "Какую книгу обсуждали?",
            "answer": "Лунный сад",
        },
    )
    await call(
        env,
        "POST",
        f"/cases/{c['id']}/claims",
        helper,
        {"proof": proof["proof"], "desired_contact": True},
        422,
    )


@pytest.mark.asyncio
async def test_geography_cursor_cold_and_snapshot(env, monkeypatch):
    users = await people(env)
    _, author = users[0]
    _, helper = users[1]
    c = await case(env, author)
    for _ in range(3):
        await case(env, author, "witnesses")
    first = await call(env, "GET", "/cases?limit=2", helper)
    assert first["has_more"] and first["next_cursor"]
    await case(env, author, "witnesses")
    second = await call(env, "GET", "/cases?limit=2&cursor=" + first["next_cursor"], helper)
    assert not set(r["id"] for r in first["items"]) & set(r["id"] for r in second["items"])
    await call(env, "GET", "/cases?feed=cold&cursor=" + first["next_cursor"], helper, expected=422)
    near = await call(env, "GET", "/cases/nearby?lat=43.25&lon=76.92&radius_m=1000", helper)
    assert c["id"] in [r["id"] for r in near["items"]]
    far = await call(env, "GET", "/cases/nearby?lat=44&lon=77&radius_m=1000", helper)
    assert far["items"] == []
    fixed = utcnow()
    monkeypatch.setattr("app.modules.product.cases.utcnow", lambda: fixed)
    async with env[1]() as db:
        row = await db.get(Case, UUID(c["id"]))
        row.published_at = fixed - timedelta(days=30)
        await db.commit()
    assert not (await call(env, "GET", "/cases?feed=cold", helper))["items"]
    async with env[1]() as db:
        row = await db.get(Case, UUID(c["id"]))
        row.published_at -= timedelta(microseconds=1)
        await db.commit()
    assert (await call(env, "GET", "/cases?feed=cold", helper))["items"][0]["id"] == c["id"]


@pytest.mark.asyncio
async def test_reversal_restoration_rankings_and_thanks(env):
    users = await people(env)
    _, author = users[0]
    helper_id, helper = users[1]
    _, claimant = users[2]
    c = await case(env, author)
    h = await hint(env, c, helper)
    await call(
        env,
        "PUT",
        f"/hints/{h['id']}/review",
        author,
        {"expected_version": h["version"], "review": "helpful"},
    )
    cl = await opened_chat(env, c, author, claimant)
    await call(
        env,
        "POST",
        f"/cases/{c['id']}/resolution",
        author,
        {
            "expected_version": c["version"],
            "outcome": "found_contact",
            "claim_id": cl["id"],
            "decisive_hint_id": h["id"],
        },
    )
    ranking = await call(env, "GET", f"/rankings/users?district_id={env[3]}", author)
    assert ranking["items"][0]["score"] == 230
    async with env[1]() as db:
        row = await db.scalar(
            select(Ledger).where(
                Ledger.user_id == helper_id, Ledger.reason == "solve", Ledger.entry_kind == "award"
            )
        )
        action = uuid4()
        await adjust_award(db, row, action)
        await adjust_award(db, row, action)
        await db.commit()
    assert (await call(env, "GET", "/me/progression", helper))["points"] == 80
    async with env[1]() as db:
        row = await db.scalar(
            select(Ledger).where(
                Ledger.user_id == helper_id, Ledger.reason == "solve", Ledger.entry_kind == "award"
            )
        )
        await adjust_award(db, row, uuid4())
        await db.commit()
    assert (await call(env, "GET", "/me/progression", helper))["points"] == 230
    thanks = await call(
        env,
        "POST",
        f"/cases/{c['id']}/thanks",
        author,
        {"body": "Спасибо за помощь с поиском!", "to_user_id": str(helper_id)},
    )
    assert not (await call(env, "GET", f"/users/{helper_id}/profile", claimant))["thanks"]
    granted = await call(
        env,
        "PUT",
        f"/thanks/{thanks['id']}/publication-consent",
        helper,
        {"status": "granted", "expected_version": thanks["version"]},
    )
    public = (await call(env, "GET", f"/users/{helper_id}/profile", claimant))["thanks"][0]
    assert public["from_user"] is None and public["from_display_name"] == "Автор дела"
    await call(
        env,
        "PUT",
        f"/thanks/{thanks['id']}/publication-consent",
        helper,
        {"status": "revoked", "expected_version": thanks["version"]},
        expected=409,
    )
    await call(
        env,
        "PUT",
        f"/thanks/{thanks['id']}/publication-consent",
        helper,
        {"status": "revoked", "expected_version": granted["version"]},
    )
    assert not (await call(env, "GET", f"/users/{helper_id}/profile", claimant))["thanks"]


@pytest.mark.asyncio
async def test_new_chat_after_close_and_send_block_race(env):
    users = await people(env)
    _, author = users[0]
    uid, claimant = users[2]
    c = await case(env, author)
    cl = await claim(env, c, claimant)
    cl = await call(
        env,
        "POST",
        f"/claims/{cl['id']}/accept",
        author,
        {"expected_version": cl["version"], "grant_contact": False},
    )
    await call(env, "POST", f"/cases/{c['id']}/close", author, {"expected_version": c["version"]})
    await call(
        env,
        "PUT",
        f"/claims/{cl['id']}/consent",
        author,
        {"expected_version": cl["version"], "status": "granted"},
        409,
    )
    c2 = await case(env, author)
    cl2 = await opened_chat(env, c2, author, claimant)
    chat_id = cl2["chat_id"]

    async def send_once():
        return await env[0].post(
            f"/v1/chats/{chat_id}/messages",
            headers={**claimant, "Idempotency-Key": str(uuid4())},
            json={"body": "Сообщение в гонке.", "client_message_id": str(uuid4())},
        )

    sent, block = await asyncio.gather(send_once(), env[0].put(f"/v1/blocks/{uid}", headers=author))
    assert block.status_code == 200 and sent.status_code in (200, 409)
    await call(
        env,
        "POST",
        f"/chats/{chat_id}/messages",
        claimant,
        {"body": "После фиксации блока.", "client_message_id": str(uuid4())},
        409,
    )


def test_public_and_private_content_policy():
    for value in ("person @ example.com", "+7 (777) 123-45-67", "https://example.com", "@person_name"):
        with pytest.raises(AppError):
            public_policy({"story": value})
    assert public_policy({"story": "Человек появляется каждый день у дома"}) == "pending_review"
    with pytest.raises(AppError):
        private_policy("Его домашний адрес: улица Центральная")
    private_policy("Мои материалы https://example.com", True)
