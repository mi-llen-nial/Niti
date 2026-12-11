"""Inbox reads keep their cost bounded by page size and preserve per-member visibility."""

from uuid import UUID, uuid4

import pytest
from sqlalchemy import event

from app.core.security import encrypt
from app.db.base import utcnow
from app.modules.auth.models import User
from app.modules.product.models import Chat, Message
from test_auth import auth_env as auth_env
from test_product import call, case, env as env, opened_chat, people


async def conversations(env):
    viewer, member, leaving, outsider = await people(env)
    ids = []
    for i in range(20):
        other = leaving if i == 4 else member
        owner, claimant = (viewer, other) if i % 2 == 0 else (other, viewer)
        listing = await case(env, owner[1], category="witnesses")
        opened = await opened_chat(env, listing, owner[1], claimant[1])
        ids.append(UUID(opened["chat_id"]))
    # A separate conversation must never join the viewer's page or totals.
    separate = await case(env, outsider[1], category="witnesses")
    await opened_chat(env, separate, outsider[1], member[1])
    async with env[1]() as db:
        for i, cid in enumerate(ids):
            if i == 0:
                continue  # No messages.
            chat = await db.get(Chat, cid)
            chat.last_message_seq = 3
            chat.owner_read_seq, chat.claimant_read_seq = 1, 2
            if i == 5:
                chat.status = "closed"
            if i == 6:
                chat.last_edit_seq = 1
            other_id = leaving[0] if i == 4 else member[0]
            for seq in range(1, 4):
                from_me = seq == 2 or (i == 1 and seq == 3)
                edited = i == 6 and seq == 3
                msg = Message(
                    chat_id=cid,
                    seq=seq,
                    client_message_id=uuid4(),
                    sender_id=viewer[0] if from_me else other_id,
                    body=encrypt(f"Текст {i}/{seq}"),
                    deleted_at=utcnow() if i == 3 and seq == 3 else None,
                    edit_seq=1 if edited else 0,
                    edited_at=utcnow() if edited else None,
                )
                db.add(msg)
        (await db.get(User, leaving[0])).status = "deleted"
        await db.commit()
    return viewer, member, outsider, [str(cid) for cid in ids]


@pytest.mark.asyncio
async def test_chat_page_batches_messages_and_keeps_role_specific_projection(env):
    viewer, member, outsider, ids = await conversations(env)
    count = 0

    def record(conn, cursor, statement, parameters, context, executemany):
        nonlocal count
        count += 1

    engine = env[1].kw["bind"].sync_engine
    event.listen(engine, "before_cursor_execute", record)
    try:
        result = await call(env, "GET", "/chats", viewer[1])
    finally:
        event.remove(engine, "before_cursor_execute", record)
    print(f"20 chats: {count} SQL statements")
    assert count <= 5
    items = result["items"]
    assert [row["id"] for row in items] == list(reversed(ids))
    assert not result["has_more"]
    rows = {row["id"]: row for row in items}
    assert rows[ids[0]]["last_message"] is None and rows[ids[0]]["unread_count"] == 0
    assert rows[ids[1]]["last_message"]["is_mine"] and rows[ids[1]]["unread_count"] == 0
    assert rows[ids[2]]["unread_count"] == 1
    assert rows[ids[3]]["unread_count"] == 0
    assert rows[ids[4]]["unread_count"] == 1
    for i in [3, 4]:
        last = rows[ids[i]]["last_message"]
        assert (last["sender_id"], last["body"], last["is_mine"]) == (None, "Сообщение удалено", False)
    assert rows[ids[3]]["counterparty"] and rows[ids[4]]["counterparty"] is None
    assert rows[ids[5]]["status"] == "closed"
    edited = rows[ids[6]]
    assert edited["last_edit_seq"] == edited["last_message"]["edit_seq"] == 1
    assert edited["last_message"]["edited_at"]
    for i in range(7):
        row = rows[ids[i]]
        assert row["last_read_seq"] == (0 if i == 0 else 2 if i % 2 else 1)
        assert row["counterparty_read_seq"] == (0 if i == 0 else 1 if i % 2 else 2)
        assert row == await call(env, "GET", f"/chats/{ids[i]}", viewer[1])
        history = await call(env, "GET", f"/chats/{ids[i]}/messages", viewer[1])
        assert row["last_message"] == (history["items"][-1] if history["items"] else None)
    other = await call(env, "GET", f"/chats/{ids[2]}", member[1])
    assert other["counterparty"]["id"] == str(viewer[0])
    assert (other["last_read_seq"], other["counterparty_read_seq"], other["unread_count"]) == (2, 1, 0)
    await call(env, "GET", f"/chats/{ids[2]}", outsider[1], expected=404)
    first = await call(env, "GET", "/chats?limit=13", viewer[1])
    second = await call(env, "GET", "/chats?limit=13&cursor=" + first["next_cursor"], viewer[1])
    assert first["items"] + second["items"] == items and not second["has_more"]
