"""Visibility, concurrency and persistence of comment reactions and private saved comments."""

import asyncio
from uuid import UUID

import pytest
from sqlalchemy import event

from app.modules.auth.models import User
from app.modules.product.models import Case, Comment, CommentReaction
from test_admin import admin_env as admin_env
from test_auth import auth_env as auth_env
from test_product import env as env, call, case, people


@pytest.mark.asyncio
async def test_reaction_retries_rejection_remove_and_private_bookmarks(env):
    (_, owner), (_, writer), (_, reader), (_, other) = await people(env)
    listing = await case(env, owner)
    path = f"/cases/{listing['id']}/comments"
    parent = await call(env, "POST", path, owner, {"body": "Передам находку вечером."})
    comment = await call(env, "POST", path, writer, {"body": "Подойду в шесть.", "reply_to_id": parent["id"]})
    target = path + "/" + comment["id"]
    mutation = f"/comments/{comment['id']}"
    assert parent["is_case_author"] and parent["author"] is None
    assert comment["can_react"] and not comment["is_case_author"]
    assert comment["like_count"] == comment["dislike_count"] == comment["reply_count"] == 0
    assert comment["viewer_reaction"] is None and not comment["viewer_saved"]

    await asyncio.gather(
        *(call(env, "PUT", mutation + "/reaction", reader, {"reaction": "like"}) for _ in range(4))
    )
    own = await call(env, "PUT", mutation + "/reaction", writer, {"reaction": "like"})
    assert (own["like_count"], own["dislike_count"], own["viewer_reaction"]) == (2, 0, "like")
    rejected = await call(env, "PUT", mutation + "/reaction", reader, {"reaction": "dislike"}, expected=422)
    assert rejected["error"]["code"] == "reaction_unavailable"
    assert "Дизлайки больше недоступны" in rejected["error"]["message"]
    unchanged = await call(env, "GET", target, reader)
    assert (unchanged["like_count"], unchanged["dislike_count"], unchanged["viewer_reaction"]) == (2, 0, "like")
    other_view = await call(env, "GET", target, other)
    assert other_view["viewer_reaction"] is None and other_view["dislike_count"] == 0
    await call(env, "PUT", mutation + "/reaction", reader, {"reaction": "invalid"}, expected=422)
    await call(env, "PUT", mutation + "/reaction", reader, {}, expected=422)
    for _ in range(2):
        cleared = await call(env, "PUT", mutation + "/reaction", reader, {"reaction": None})
        assert (cleared["like_count"], cleared["dislike_count"], cleared["viewer_reaction"]) == (1, 0, None)

    await asyncio.gather(*(call(env, "PUT", mutation + "/bookmark", reader) for _ in range(3)))
    mine = await call(env, "GET", "/me/saved-comments", reader)
    assert len(mine["items"]) == 1 and not mine["has_more"]
    saved = mine["items"][0]
    assert saved["listing"]["public_number"] == listing["public_number"]
    assert saved["listing"]["author_display_name"] == "Аноним"
    assert saved["comment"]["id"] == comment["id"] and saved["comment"]["viewer_saved"]
    assert (await call(env, "GET", target, reader))["viewer_saved"]
    assert not (await call(env, "GET", target, writer))["viewer_saved"]
    assert not (await call(env, "GET", "/me/saved-comments", writer))["items"]
    for _ in range(2):
        assert not (await call(env, "DELETE", mutation + "/bookmark", reader))["viewer_saved"]
    assert not (await call(env, "GET", "/me/saved-comments", reader))["items"]
    async with env[1]() as db:
        (await db.get(Case, UUID(listing["id"]))).lifecycle = "solved"
        await db.commit()
    assert (await call(env, "PUT", mutation + "/reaction", reader, {"reaction": "like"}))["like_count"] == 2


@pytest.mark.asyncio
@pytest.mark.parametrize("reaction", ["like", None])
async def test_legacy_dislikes_are_hidden_and_can_be_replaced_or_removed(env, reaction):
    (_, owner), (_, writer), (reader_id, reader), (other_id, other) = await people(env)
    listing = await case(env, owner)
    path = f"/cases/{listing['id']}/comments"
    parent = await call(env, "POST", path, owner, {"body": "Кто сможет проверить?"})
    comment = await call(env, "POST", path, writer, {"body": "Посмотрю рядом.", "reply_to_id": parent["id"]})
    comment_id = UUID(comment["id"])
    mutation = f"/comments/{comment_id}"
    async with env[1]() as db:
        db.add_all([
            CommentReaction(comment_id=comment_id, user_id=reader_id, reaction="dislike"),
            CommentReaction(comment_id=comment_id, user_id=other_id, reaction="dislike"),
        ])
        await db.commit()
    await call(env, "PUT", mutation + "/bookmark", reader)
    detail = await call(env, "GET", path + "/" + str(comment_id), reader)
    timeline = await call(env, "GET", path, reader)
    branch = await call(env, "GET", path + "?reply_to_id=" + parent["id"], reader)
    saved = await call(env, "GET", "/me/saved-comments", reader)
    for dto in [detail, *timeline["items"], *branch["items"], saved["items"][0]["comment"]]:
        assert (dto["like_count"], dto["dislike_count"], dto["viewer_reaction"]) == (0, 0, None)
    # Reads and rejected writes must not silently delete historical reactions.
    await call(env, "PUT", mutation + "/reaction", reader, {"reaction": "dislike"}, expected=422)
    async with env[1]() as db:
        assert (await db.get(CommentReaction, (comment_id, reader_id))).reaction == "dislike"
    changed = await call(env, "PUT", mutation + "/reaction", reader, {"reaction": reaction})
    assert (changed["like_count"], changed["dislike_count"], changed["viewer_reaction"]) == (
        1 if reaction == "like" else 0, 0, reaction,
    )
    async with env[1]() as db:
        current = await db.get(CommentReaction, (comment_id, reader_id))
        assert (current.reaction if current else None) == reaction
        assert (await db.get(CommentReaction, (comment_id, other_id))).reaction == "dislike"
    other_view = await call(env, "GET", path + "/" + str(comment_id), other)
    assert other_view["dislike_count"] == 0 and other_view["viewer_reaction"] is None


@pytest.mark.asyncio
async def test_hidden_comments_and_actors_never_leak_from_counts_bookmarks_branches_or_links(env):
    (owner_id, owner), (helper_id, helper), (voter_id, voter), (_, reader) = await people(env)
    listing = await case(env, owner)
    path = f"/cases/{listing['id']}/comments"
    root = await call(env, "POST", path, owner, {"body": "Знаю ориентир."})
    reply = await call(env, "POST", path, helper, {"body": "Это у фонтана?", "reply_to_id": root["id"]})
    grandchild = await call(env, "POST", path, voter, {"body": "Рядом.", "reply_to_id": reply["id"]})
    other_listing = await case(env, owner)
    await call(env, "GET", f"/cases/{other_listing['id']}/comments/{reply['id']}", reader, expected=404)
    await call(
        env, "GET", f"/cases/{other_listing['id']}/comments?reply_to_id={reply['id']}", reader, expected=404
    )
    reaction = f"/comments/{reply['id']}/reaction"
    bookmark = f"/comments/{reply['id']}/bookmark"
    await call(env, "PUT", bookmark, reader)
    await call(env, "PUT", reaction, voter, {"reaction": "like"})
    assert (await call(env, "GET", path + "/" + root["id"], reader))["reply_count"] == 1
    branch = (await call(env, "GET", path + "?reply_to_id=" + root["id"], reader))["items"]
    assert [c["id"] for c in branch] == [reply["id"]]
    assert branch[0]["reply_count"] == 1
    assert (await call(env, "GET", path + "?reply_to_id=" + reply["id"], reader))["items"][0][
        "id"
    ] == grandchild["id"]
    await call(env, "PUT", f"/blocks/{voter_id}", reader)
    visible = await call(env, "GET", path + "/" + reply["id"], reader)
    assert visible["like_count"] == visible["dislike_count"] == visible["reply_count"] == 0
    await call(env, "PUT", f"/blocks/{helper_id}", reader)
    assert (await call(env, "GET", path + "/" + root["id"], reader))["reply_count"] == 0
    await call(env, "GET", path + "/" + reply["id"], reader, expected=404)
    await call(env, "GET", path + "?reply_to_id=" + reply["id"], reader, expected=404)
    await call(env, "PUT", reaction, reader, {"reaction": "like"}, expected=404)
    await call(env, "PUT", bookmark, reader, expected=404)
    assert not (await call(env, "GET", "/me/saved-comments", reader))["items"]
    await call(env, "PUT", bookmark, owner)
    for mode in ("pending_review", "removed", "deleted", "banned_author"):
        async with env[1]() as db:
            row = await db.get(Comment, UUID(reply["id"]))
            row.moderation_status = mode if mode in ("pending_review", "removed") else "published"
            row.deleted_at = row.created_at if mode == "deleted" else None
            (await db.get(User, helper_id)).status = "banned" if mode == "banned_author" else "active"
            await db.commit()
        await call(env, "GET", path + "/" + reply["id"], owner, expected=404)
        await call(env, "PUT", reaction, owner, {"reaction": "like"}, expected=404)
        assert not (await call(env, "GET", "/me/saved-comments", owner))["items"]
    await call(env, "PUT", f"/comments/{root['id']}/bookmark", voter)
    await call(env, "PUT", f"/blocks/{owner_id}", voter)
    assert not (await call(env, "GET", "/me/saved-comments", voter))["items"]
    await call(env, "GET", path + "/" + root["id"], voter, expected=404)


@pytest.mark.asyncio
async def test_comment_interactions_are_page_sized_and_cursors_are_scoped(env):
    (_, author), (_, helper), (_, viewer), _ = await people(env)
    listing = await case(env, author)
    path = f"/cases/{listing['id']}/comments"
    root = await call(env, "POST", path, author, {"body": "Есть новости?"})
    replies = []
    for i in range(8):
        reply = await call(env, "POST", path, helper, {"body": f"Новость {i}", "reply_to_id": root["id"]})
        await call(env, "PUT", f"/comments/{reply['id']}/reaction", viewer, {"reaction": "like"})
        await call(env, "PUT", f"/comments/{reply['id']}/bookmark", viewer)
        replies.append(reply["id"])
    statements = []

    def capture(*args):
        statements.append(args[2])

    engine = env[1].kw["bind"].sync_engine
    event.listen(engine, "before_cursor_execute", capture)
    try:
        for route in (path, "/me/saved-comments", path + "?reply_to_id=" + root["id"]):
            sizes = []
            for limit in (1, 6):
                statements.clear()
                data = await call(
                    env, "GET", route + ("&" if "?" in route else "?") + f"limit={limit}", viewer
                )
                sizes.append(len(statements))
                assert len(data["items"]) == limit and data["has_more"]
            assert sizes[0] == sizes[1], (route, sizes)
    finally:
        event.remove(engine, "before_cursor_execute", capture)
    saved = await call(env, "GET", "/me/saved-comments?limit=3", viewer)
    more = await call(env, "GET", "/me/saved-comments?cursor=" + saved["next_cursor"], viewer)
    assert [c["comment"]["id"] for c in [*saved["items"], *more["items"]]] == list(reversed(replies))
    branch = await call(env, "GET", path + "?limit=2&reply_to_id=" + root["id"], viewer)
    await call(env, "GET", path + "?cursor=" + branch["next_cursor"], viewer, expected=422)


@pytest.mark.asyncio
async def test_public_comment_link_carries_only_the_id_into_the_app(admin_env):
    (_, author), (_, helper), *_ = await people(admin_env)
    listing = await case(admin_env, author)
    comment = await call(
        admin_env,
        "POST",
        f"/cases/{listing['id']}/comments",
        helper,
        {"body": "Текст доступен только в обсуждении."},
    )
    url = f"/c/{listing['public_number']}"
    response = await admin_env[0].get(url, params={"comment": comment["id"]})
    assert response.status_code == 200
    assert f"findudu://case/{listing['id']}?comment={comment['id']}" in response.text
    assert comment["body"] not in response.text
    original = await admin_env[0].get(url)
    assert original.status_code == 200 and f'findudu://case/{listing["id"]}"' in original.text
