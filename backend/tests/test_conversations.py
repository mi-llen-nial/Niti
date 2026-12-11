"""End-to-end contracts for legacy consent contexts in a shared two-person history."""

from uuid import uuid4

import pytest

from test_auth import auth_env as auth_env
from test_product import call, case, claim, env as env, opened_chat, people


async def send(env, who, context, body, expected=200):
    return await call(
        env,
        "POST",
        f"/chats/{context}/messages",
        who,
        {"client_message_id": str(uuid4()), "body": body},
        expected,
    )


@pytest.mark.asyncio
async def test_two_listings_one_conversation_preserves_legacy_messages_and_consents(env):
    (_, anna), (_, timur), (_, stranger), _ = await people(env)
    first = await case(env, anna, category="lost", story="В парке потерялась связка ключей.")
    a = (await opened_chat(env, first, anna, timur))["chat_id"]
    old = await send(env, timur, a, "Я нашел ключи.")
    second = await case(env, timur, category="lost", story="У фонтана остался шарф.")
    b = (await opened_chat(env, second, timur, anna))["chat_id"]
    assert a != b  # Original context IDs remain usable by older apps and push notifications.
    scarf = await send(env, timur, b, "Шарф на скамейке.")
    recent = await send(env, anna, a, "Там было три ключа.")
    pending = await case(env, timur, category="lost")
    await claim(env, pending, anna)
    for viewer in (anna, timur):
        single = (await call(env, "GET", "/conversations", viewer))["items"]
        assert [r["id"] for r in single] == [a]
        assert single[0]["last_message"]["id"] == recent["id"]
        assert {r["id"] for r in (await call(env, "GET", "/chats", viewer))["items"]} == {a, b}
        for alias in (a, b):
            detail = await call(env, "GET", f"/conversations/{alias}", viewer)
            assert detail["id"] == a and detail["compose_chat_id"] == b
            assert [(c["case_id"], c["listing"]["story"]) for c in detail["contexts"]] == [
                (first["id"], first["story"]),
                (second["id"], second["story"]),
            ]
            assert all(c["listing"]["author_display_name"] == "Аноним" for c in detail["contexts"])
    pushes = (await call(env, "GET", "/notifications", anna))["items"]
    old_push = next(n for n in pushes if n["type"] == "chat_message" and n["entity_id"] == b)
    root = "/conversations/" + old_push["entity_id"]
    assert (await call(env, "GET", root, anna))["id"] == a
    page = await call(env, "GET", root + "/messages?limit=2", anna)
    assert page["has_more"] and [m["id"] for m in page["items"]] == [scarf["id"], recent["id"]]
    earlier = await call(env, "GET", root + "/messages?before=" + page["next_cursor"], anna)
    assert [m["id"] for m in earlier["items"]] == [old["id"]]
    after = await call(env, "GET", root + "/messages?after=" + old["id"], anna)
    assert [(m["chat_id"], m["seq"]) for m in after["items"]] == [(b, 1), (a, 2)]
    assert (await call(env, "GET", root, anna))["unread_count"] == 2
    await call(env, "PUT", f"/chats/{b}/read", anna, {"last_read_seq": 1})
    assert (await call(env, "GET", root, anna))["unread_count"] == 1
    other = await call(env, "GET", root, timur)
    assert [scope["counterparty_read_seq"] for scope in other["contexts"]] == [0, 1]
    update = {"body": "Шарф рядом со скамейкой.", "expected_edit_seq": 0}
    await call(env, "PATCH", f"/chats/{a}/messages/{scarf['id']}", timur, update, 404)
    await call(env, "PATCH", f"/chats/{b}/messages/{scarf['id']}", timur, update)
    assert (
        next(
            m for m in (await call(env, "GET", root + "/messages", anna))["items"] if m["id"] == scarf["id"]
        )["body"]
        == update["body"]
    )
    await call(env, "GET", root, stranger, expected=404)
    await call(env, "GET", root + "/messages", stranger, expected=404)
    legacy = await call(env, "GET", f"/chats/{b}", timur)
    await call(env, "POST", f"/chats/{b}/revoke-consent", timur, {"expected_version": legacy["version"]})
    detail = await call(env, "GET", root, anna)
    assert detail["compose_chat_id"] == a and [c["status"] for c in detail["contexts"]] == ["open", "closed"]
    await send(env, anna, b, "Старое объявление.", 409)
    await send(env, anna, a, "Ключи забрала.")
    ended = {"expected_version": detail["version"]}
    await call(env, "POST", root + "/revoke-consent", anna, {"expected_version": 1}, 409)
    key = str(uuid4())
    await call(env, "POST", root + "/revoke-consent", anna, ended, key=key)
    await call(env, "POST", root + "/revoke-consent", anna, ended, key=key)
    assert (await call(env, "GET", root, timur))["compose_chat_id"] is None
    await send(env, timur, a, "Новое сообщение.", 409)
    assert len((await call(env, "GET", root + "/messages", timur))["items"]) == 4


@pytest.mark.asyncio
async def test_inbox_pagination_and_block_across_listing_contexts(env):
    (_, anna), (timur_id, timur), (_, vera), (_, outsider) = await people(env)
    first = await case(env, anna, category="lost")
    a = (await opened_chat(env, first, anna, timur))["chat_id"]
    second = await case(env, timur, category="lost")
    b = (await opened_chat(env, second, timur, anna))["chat_id"]
    c = (await opened_chat(env, first, anna, vera))["chat_id"]
    foreign = await send(env, vera, c, "Другая переписка.")
    page = await call(env, "GET", "/conversations?limit=1", anna)
    assert [row["id"] for row in page["items"]] == [c] and page["has_more"]
    await send(env, timur, b, "Новое сообщение во время прокрутки.")
    rest = await call(env, "GET", "/conversations?limit=1&cursor=" + page["next_cursor"], anna)
    assert [row["id"] for row in rest["items"]] == [a] and not rest["has_more"]
    await call(env, "GET", f"/conversations/{a}/messages?after=" + foreign["id"], anna, expected=422)
    await call(env, "GET", f"/conversations/{a}/messages?before=" + foreign["id"], timur, expected=422)
    await call(env, "POST", f"/conversations/{b}/revoke-consent", outsider, {"expected_version": 2}, 404)
    await call(env, "PUT", f"/blocks/{timur_id}", anna)
    for viewer in (anna, timur):
        detail = await call(env, "GET", f"/conversations/{b}", viewer)
        assert detail["id"] == a and detail["compose_chat_id"] is None
        assert all(ctx["status"] == "closed" for ctx in detail["contexts"])
        for ctx in (a, b):
            await send(env, viewer, ctx, "Сообщение после блокировки.", 409)
    detail = await call(env, "GET", f"/conversations/{b}", anna)
    assert next(ctx for ctx in detail["contexts"] if ctx["id"] == b)["listing"] is None
    await send(env, anna, c, "Спасибо за помощь.")


@pytest.mark.asyncio
async def test_one_listing_keeps_messages_consents_and_result_scoped_to_each_pair(env):
    (_, owner), (_, first), (_, second), _ = await people(env)
    listing = await case(env, owner, category="lost")
    accepted = await opened_chat(env, listing, owner, first)
    first_chat = accepted["chat_id"]
    await send(env, first, first_chat, "Я видел ключи на остановке.")

    claim_two = await claim(env, listing, second)
    pending_consent = await call(env, "POST", f"/claims/{claim_two['id']}/accept", owner,
                                 {"expected_version": claim_two["version"], "grant_contact": False})
    assert pending_consent["status"] == "accepted" and pending_consent["chat_id"] is None
    assert not (await call(env, "GET", "/conversations", second))["items"]
    agreed = await call(env, "PUT", f"/claims/{claim_two['id']}/consent", owner,
                        {"expected_version": pending_consent["version"], "status": "granted"})
    second_chat = agreed["chat_id"]
    assert second_chat and second_chat != first_chat
    await send(env, second, second_chat, "Ключи у дежурного.")
    for participant, allowed, forbidden, body in [
        (first, first_chat, second_chat, "Я видел ключи на остановке."),
        (second, second_chat, first_chat, "Ключи у дежурного."),
    ]:
        own = await call(env, "GET", f"/conversations/{allowed}/messages", participant)
        assert [m["body"] for m in own["items"]] == [body]
        await call(env, "GET", f"/conversations/{forbidden}/messages", participant, expected=404)
        await send(env, participant, forbidden, "Чужой диалог.", 404)
        events = (await call(env, "GET", "/notifications", participant))["items"]
        assert not any(event["entity_id"] == forbidden for event in events)

    path = f"/cases/{listing['id']}/resolution"
    body = {"expected_version": listing["version"], "claim_id": claim_two["id"], "outcome": "item_returned",
            "verification_kind": "participant_confirmed"}
    proposal = await call(env, "POST", path, owner, body)
    other = await call(env, "POST", path, owner, {**body, "claim_id": accepted["id"]}, 409)
    assert other["error"]["code"] == "resolution_exists"
    confirmation = f"/resolutions/{proposal['id']}/confirm"
    await call(env, "POST", confirmation, first, {"expected_version": proposal["version"]}, 404)

    await call(env, "PUT", f"/claims/{accepted['id']}/consent", first,
               {"expected_version": accepted["version"], "status": "revoked"})
    await send(env, owner, first_chat, "Недоступно.", 409)
    assert (await call(env, "GET", f"/conversations/{first_chat}/messages", first))["items"]
    await send(env, owner, second_chat, "Большое спасибо!")
    confirmed = await call(env, "POST", confirmation, second, {"expected_version": proposal["version"]})
    assert confirmed["status"] == "confirmed" and confirmed["claim_id"] == claim_two["id"]
    duplicate = await call(env, "POST", path, owner, {**body, "claim_id": accepted["id"]}, 409)
    assert duplicate["error"]["code"] == "result_final"
