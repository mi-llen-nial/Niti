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
from app.modules.product.models import Case, Comment, Hint, Ledger, Message, Chat, CheckAttempt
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
async def test_reply_targets_follow_visibility_and_idempotency(env):
    (_, author), (helper_id, helper), (_, reader), (_, outsider) = await people(env)
    listing = await case(env, author)
    path = f"/cases/{listing['id']}/comments"
    top = await call(env, "POST", path, author, {"body": "Первый комментарий от автора."})
    assert not top["is_reply"] and not top["can_reply"]
    public = (await call(env, "GET", path, helper))["items"][0]
    assert public["can_reply"] and public["author"] is None
    await call(env, "POST", path, author, {"body": "Ответ себе.", "reply_to_id": top["id"]}, 422)
    other_case = await case(env, author)
    await call(
        env,
        "POST",
        f"/cases/{other_case['id']}/comments",
        helper,
        {"body": "Ответ в другом деле.", "reply_to_id": top["id"]},
        404,
    )
    key = str(uuid4())
    payload = {"body": "Ответ помощника.", "reply_to_id": top["id"]}
    reply = await call(env, "POST", path, helper, payload, key=key)
    assert reply["reply_to"] == {"id": top["id"], "author_display_name": "Автор дела", "body": top["body"]}
    assert (
        reply["is_reply"] and (await call(env, "POST", path, helper, payload, key=key))["id"] == reply["id"]
    )
    nested = await call(env, "POST", path, reader, {"body": "Уточняющий вопрос.", "reply_to_id": reply["id"]})
    assert nested["reply_to"]["id"] == reply["id"]
    await call(env, "PUT", f"/blocks/{helper_id}", outsider)
    rows = (await call(env, "GET", path, outsider))["items"]
    assert next(r for r in rows if r["id"] == nested["id"])["reply_to"] is None
    await call(env, "POST", path, outsider, {"body": "Скрытый адресат.", "reply_to_id": reply["id"]}, 404)
    async with env[1]() as db:
        moderated = await db.get(Comment, UUID(reply["id"]))
        moderated.moderation_status = "hidden"
        await db.commit()
    rows = (await call(env, "GET", path, reader))["items"]
    assert next(r for r in rows if r["id"] == nested["id"])["reply_to"] is None
    await call(env, "POST", path, reader, {"body": "Еще ответ.", "reply_to_id": reply["id"]}, 404)
    await call(env, "DELETE", f"/comments/{top['id']}", author)
    rows = (await call(env, "GET", path, helper))["items"]
    assert next(r for r in rows if r["id"] == reply["id"])["reply_to"] is None
    assert not next(r for r in rows if r["id"] == top["id"])["can_reply"]
    await call(env, "POST", path, helper, payload, 404)


@pytest.mark.asyncio
async def test_message_edits_are_private_conflict_checked_and_synchronized(env):
    (_, owner), (_, member), (_, outsider), _ = await people(env)
    listing = await case(env, owner)
    opened = await opened_chat(env, listing, owner, member)
    chat_path = f"/chats/{opened['chat_id']}"
    path = chat_path + "/messages"
    original = {"body": "Встречаемся у парка.", "client_message_id": str(uuid4())}
    first = await call(env, "POST", path, owner, original)
    second = await call(env, "POST", path, owner, {"body": "Рядом с фонтаном.", "client_message_id": str(uuid4())})
    target = path + "/" + first["id"]
    await call(env, "PUT", chat_path + "/read", member, {"last_read_seq": 2})
    edit = {"body": "Встречаемся у восточного входа.", "expected_edit_seq": 0}
    assert first["edit_seq"] == 0 and first["edited_at"] is None

    await call(env, "PATCH", target, member, edit, 404)
    await call(env, "PATCH", target, outsider, edit, 404)
    await call(env, "GET", target, outsider, expected=404)
    other = await opened_chat(env, await case(env, owner), owner, outsider)
    await call(env, "PATCH", f"/chats/{other['chat_id']}/messages/{first['id']}", owner, edit, 404)
    key = str(uuid4())
    saved = await call(env, "PATCH", target, owner, edit, key=key)
    assert (saved["id"], saved["seq"], saved["created_at"]) == (first["id"], 1, first["created_at"])
    assert saved["body"] == edit["body"] and saved["edited_at"] and saved["edit_seq"] == 1
    retry = await call(env, "PATCH", target, owner, edit, key=key)
    assert retry == saved
    assert (await call(env, "POST", path, owner, original))["body"] == edit["body"]
    await call(env, "POST", path, owner, {**original, "body": "Другое сообщение."}, 409)
    conflict = await call(env, "PATCH", target, owner, {**edit, "body": "Устаревший черновик."}, 409)
    assert conflict["error"]["code"] == "message_edit_conflict"
    assert (await call(env, "GET", target, member))["body"] == edit["body"]
    original_notices = [n for n in (await call(env, "GET", "/notifications", member))["items"] if n["type"] == "chat_message"]
    assert len(original_notices) == 2 and all(n["title"] == "Новое сообщение" for n in original_notices)

    check_contact = {"expected_edit_seq": 1, "body": "Моя почта hello@example.com"}
    key = str(uuid4())
    rejected = await call(env, "PATCH", target, owner, check_contact, 422, key=key)
    assert rejected["error"]["code"] == "contact_confirmation_required"
    saved = await call(env, "PATCH", target, owner, {**check_contact, "own_contact_confirmed": True}, key=key)
    assert saved["edit_seq"] == 2 and saved["body"] == check_contact["body"]
    await call(env, "PATCH", target, owner, {"expected_edit_seq": 2, "body": "Его квартира 10", "own_contact_confirmed": True}, 422)
    outcomes = await asyncio.gather(*[
        env[0].patch("/v1" + target, headers={**owner, "Idempotency-Key": str(uuid4())},
                     json={"body": text, "expected_edit_seq": 2})
        for text in ["У синего входа.", "У белого входа."]
    ])
    assert sorted(result.status_code for result in outcomes) == [200, 409]
    await call(env, "PATCH", path + "/" + second["id"], owner, {"body": "Рядом с часами.", "expected_edit_seq": 0})
    changes = await call(env, "GET", path + "?edits_after=0&limit=1", member)
    assert changes["has_more"] and changes["items"][0]["id"] == first["id"]
    more = await call(env, "GET", path + "?edits_after=" + changes["next_cursor"], member)
    assert not more["has_more"] and [m["id"] for m in more["items"]] == [second["id"]]
    assert not (await call(env, "GET", path + "?after_seq=2", member))["items"]
    await call(env, "GET", path + "?after_seq=2&edits_after=0", member, expected=422)
    remote = await call(env, "GET", chat_path, member)
    assert remote["unread_count"] == 0 and remote["last_edit_seq"] == 4
    assert (await call(env, "GET", chat_path, owner))["counterparty_read_seq"] == 2
    async with env[1]() as db:
        row = await db.get(Message, UUID(first["id"]))
        assert row.initial_body_hash and len(row.initial_body_hash) == 64
        assert all(text not in row.body for text in ["Встречаемся", "входа", "example"])
        row.deleted_at = utcnow()
        row.body = None
        await db.commit()
    await call(env, "PATCH", target, owner, {"body": "Другой текст.", "expected_edit_seq": 3}, 404)
    await call(env, "POST", chat_path + "/revoke-consent", member, {"expected_version": remote["version"]})
    await call(env, "PATCH", path + "/" + second["id"], owner, {"body": "Новый текст.", "expected_edit_seq": 4}, 409)


@pytest.mark.asyncio
async def test_each_participant_sees_the_other_read_boundary(env):
    (_, owner), (_, member), (_, outsider), _ = await people(env)
    listing = await case(env, owner)
    chat = await opened_chat(env, listing, owner, member)
    path = f"/chats/{chat['chat_id']}"
    for text in ["Первое сообщение.", "Второе сообщение."]:
        await call(env, "POST", path + "/messages", owner, {"body": text, "client_message_id": str(uuid4())})
    await call(env, "PUT", path + "/read", member, {"last_read_seq": 1})
    mine = await call(env, "GET", path, owner)
    theirs = await call(env, "GET", path, member)
    assert mine["counterparty_read_seq"] == 1 and theirs["unread_count"] == 1
    assert theirs["counterparty_read_seq"] == 0
    await call(env, "PUT", path + "/read", outsider, {"last_read_seq": 2}, 404)
    await call(env, "PUT", path + "/read", member, {"last_read_seq": 99})
    assert (await call(env, "GET", path, owner))["counterparty_read_seq"] == 2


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
    events = (await call(env, "GET", "/notifications", claimant))["items"]
    notices = [item for item in events if item["type"] == "chat_message"]
    assert len(notices) == 1 and notices[0]["entity_id"] == chat_id
    route = f"/notifications/{notices[0]['id']}"
    assert (await call(env, "GET", route, claimant))["read_at"] is None
    await call(env, "GET", route, outsider, expected=404)
    await call(env, "GET", route, author, expected=404)
    baseline = await call(env, "GET", "/notifications/unread-count?preview=true", claimant)
    assert "snapshot_at" in baseline and "latest" not in baseline
    preview_path = "/notifications/unread-count?preview=true&since=2020-01-01T00:00:00Z"
    assert (await call(env, "GET", preview_path, claimant))["latest"]["id"] == notices[0]["id"]
    assert "latest" not in await call(env, "GET", "/notifications/unread-count", claimant)
    assert (await call(env, "GET", f"/chats/{chat_id}", claimant))["unread_count"] == 1
    assert (await call(env, "GET", f"/chats/{chat_id}", author))["counterparty_read_seq"] == 0
    await call(env, "GET", f"/chats/{chat_id}/messages", claimant)
    assert (await call(env, "GET", f"/chats/{chat_id}", author))["counterparty_read_seq"] == 0
    await call(env, "PUT", f"/chats/{chat_id}/read", claimant, {"last_read_seq": 1})
    await call(env, "PUT", f"/chats/{chat_id}/read", claimant, {"last_read_seq": 0})
    assert (await call(env, "GET", f"/chats/{chat_id}", author))["counterparty_read_seq"] == 1
    assert (await call(env, "GET", f"/chats/{chat_id}", claimant))["counterparty_read_seq"] == 0
    assert (await call(env, "GET", f"/chats/{chat_id}", claimant))["unread_count"] == 0
    assert (await call(env, "GET", route, claimant))["read_at"] is not None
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
    (decisive,) = (await call(env, "GET", f"/cases/{c['id']}/hints", author))["items"]
    assert decisive["id"] == h["id"] and decisive["awarded_points"] == 230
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
    helper_id, helper = users[1]
    _, observer = users[3]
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
    assert (await call(env, "GET", "/me/progression", helper))["points"] == 30
    await call(env, "GET", f"/cases/{c['id']}/thanks/recipients", author, expected=409)
    assert (await call(env, "GET", f"/cases/{c['id']}", author))["lifecycle"] == "open"
    await call(
        env, "POST", f"/resolutions/{r['id']}/confirm", helper, {"expected_version": r["version"] + 1}, 409
    )
    r = await call(env, "POST", f"/resolutions/{r['id']}/confirm", helper, {"expected_version": r["version"]})
    assert r["status"] == "confirmed"
    await call(env, "POST", f"/resolutions/{r['id']}/confirm", helper, {"expected_version": r["version"]})
    stats = await call(env, "GET", "/me/progression", helper)
    assert (stats["points"], stats["confirmed_solved_count"]) == (180, 1)
    path = f"/cases/{c['id']}/thanks"
    (person,) = await call(env, "GET", path + "/recipients", author)
    assert person["id"] == str(helper_id) and not person["is_return_claim"]
    body = {"to_user_id": person["id"], "body": "Спасибо, что привезли вещь!"}
    key = str(uuid4())
    thanks = await call(env, "POST", path, author, body, key=key)
    assert (await call(env, "POST", path, author, body, key=key))["id"] == thanks["id"]
    assert not (await call(env, "GET", f"/users/{helper_id}/profile", observer))["thanks"]
    received = (await call(env, "GET", "/me/thanks", helper))["items"]
    assert [entry["id"] for entry in received] == [thanks["id"]]
    await call(env, "PUT", f"/thanks/{thanks['id']}/publication-consent", helper,
               {"status": "granted", "expected_version": thanks["version"]})
    public = (await call(env, "GET", f"/users/{helper_id}/profile", observer))["thanks"]
    assert [entry["body"] for entry in public] == [body["body"]]
    assert (await call(env, "GET", "/me/progression", helper))["points"] == 180


@pytest.mark.asyncio
@pytest.mark.parametrize("direction", ["lost", "found"])
async def test_thanks_for_confirmed_return_without_hint(env, direction):
    (_, owner), (finder_id, finder), (other_id, other), _ = await people(env)
    listing = await case(env, owner, "lost", lost_direction=direction)
    path = f"/cases/{listing['id']}"
    reply = await claim(env, listing, finder, desired=True)
    await call(env, "POST", f"/claims/{reply['id']}/accept", owner,
               {"expected_version": reply["version"], "grant_contact": False})
    result = await call(env, "POST", path + "/resolution", owner, {
        "expected_version": listing["version"], "outcome": "item_returned", "claim_id": reply["id"]
    })
    await call(env, "POST", f"/resolutions/{result['id']}/confirm", finder,
               {"expected_version": result["version"]})
    people_to_thank = await call(env, "GET", path + "/thanks/recipients", owner)
    text = {"body": "Спасибо за возврат!"}
    await call(env, "POST", path + "/thanks", owner, {**text, "to_user_id": str(other_id)}, 422)
    await call(env, "GET", path + "/thanks/recipients", other, expected=404)
    if direction == "found":
        # Collecting one's own belongings earns no reward or returner attribution.
        assert not people_to_thank
        await call(env, "POST", path + "/thanks", owner, {**text, "return_claim_id": reply["id"]}, 422)
    else:
        (choice,) = people_to_thank
        assert choice["is_return_claim"] and choice["id"] == reply["id"]
        await call(env, "POST", path + "/thanks", owner, {**text, "to_user_id": str(finder_id)}, 422)
        thx = await call(env, "POST", path + "/thanks", owner, {**text, "return_claim_id": choice["id"]})
        assert thx["to_user"] is None
        assert (await call(env, "GET", "/me/thanks", finder))["items"][0]["id"] == thx["id"]
        assert not (await call(env, "GET", f"/users/{finder_id}/profile", other))["thanks"]
    assert (await call(env, "GET", "/me/progression", finder))["points"] == 0


@pytest.mark.asyncio
async def test_removed_hint_does_not_reveal_private_return_participant(env):
    (_, owner), (_, finder), *_ = await people(env)
    listing = await case(env, owner, "lost")
    clue = await hint(env, listing, finder)
    await call(env, "PUT", f"/hints/{clue['id']}/review", owner,
               {"expected_version": clue["version"], "review": "helpful"})
    # A removed contribution retains its review history.
    async with env[1]() as db:
        removed = await db.get(Hint, UUID(clue["id"]))
        removed.removed_at = utcnow()
        await db.commit()
    response = await claim(env, listing, finder)
    await call(env, "POST", f"/claims/{response['id']}/accept", owner,
               {"expected_version": response["version"], "grant_contact": False})
    path = f"/cases/{listing['id']}"
    result = await call(env, "POST", path + "/resolution", owner, {
        "expected_version": listing["version"], "outcome": "item_returned", "claim_id": response["id"]
    })
    await call(env, "POST", f"/resolutions/{result['id']}/confirm", finder,
               {"expected_version": result["version"]})
    (choice,) = await call(env, "GET", path + "/thanks/recipients", owner)
    assert choice["is_return_claim"]
    thanks = await call(env, "POST", path + "/thanks", owner,
                        {"return_claim_id": choice["id"], "body": "Спасибо за ключи!"})
    assert thanks["to_user"] is None
    assert (await call(env, "GET", f"/thanks/{thanks['id']}", owner))["to_user"] is None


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
