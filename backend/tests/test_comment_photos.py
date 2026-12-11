import base64
from io import BytesIO
from uuid import UUID

import pytest
from PIL import Image, ImageColor
from sqlalchemy import select

from app.modules.product.models import Comment
from test_auth import auth_env as auth_env
from test_case_photos import jpeg
from test_product import env as env, call, case, people


@pytest.mark.asyncio
async def test_photo_only_thread_order_retries_and_removal(env):
    (_, owner), (_, helper), *_ = await people(env)
    listing = await case(env, owner)
    path = f"/cases/{listing['id']}/comments"
    colors = ["red", "green", "blue", "orange", "purple"]
    photos = [jpeg(color, (900, 700)) for color in colors]
    comment = await call(env, "POST", path, helper, {"photos": photos}, key="photo-comment")
    again = await call(env, "POST", path, helper, {"photos": photos}, key="photo-comment")
    assert comment["id"] == again["id"] and comment["body"] == "" and comment["photo_count"] == 5
    assert "photos" not in comment
    child = await call(env, "POST", path, owner, {"body": "Спасибо!", "reply_to_id": comment["id"]})
    assert child["reply_to"]["body"] == "Фото"
    photo_path = f"{path}/{comment['id']}/photos"
    for index, color in enumerate(colors):
        photo = await call(env, "GET", f"{photo_path}/{index}", owner)
        with Image.open(BytesIO(base64.b64decode(photo["image"]))) as full:
            assert full.size == (900, 700) and not full.getexif()
            assert all(abs(a-b) <= 3 for a, b in zip(full.getpixel((0, 0)), ImageColor.getrgb(color)))
    preview = await call(env, "GET", photo_path + "/0?thumbnail=true", owner)
    with Image.open(BytesIO(base64.b64decode(preview["image"]))) as thumb:
        assert max(thumb.size) == 640
    await call(env, "GET", photo_path + "/5", owner, expected=404)
    for invalid in ({"body": "   "}, {"photos": photos + photos[:1]}, {"photos": ["bad!"]}):
        await call(env, "POST", path, helper, invalid, expected=422)
    await call(env, "DELETE", f"/comments/{comment['id']}", helper)
    await call(env, "GET", photo_path + "/0", owner, expected=404)
    async with env[1]() as db:
        stored = (await db.execute(select(Comment.photo_count, Comment.photos)
                                    .where(Comment.id == UUID(comment["id"])))).one()
        assert stored == (0, None)


@pytest.mark.asyncio
async def test_comment_attachment_uses_comment_and_listing_visibility(env):
    (_, owner), (helper_id, helper), (_, reader), _ = await people(env)
    listing = await case(env, owner)
    path = f"/cases/{listing['id']}/comments"
    pending = await call(env, "POST", path, helper, {"body": "Домашний адрес", "photos": [jpeg()]})
    assert pending["moderation_status"] == "pending_review"
    photo = f"{path}/{pending['id']}/photos/0"
    await call(env, "GET", photo, helper)
    await call(env, "GET", photo, owner, expected=404)
    assert (await env[0].get("/v1" + photo)).status_code == 401
    other = await case(env, owner)
    await call(env, "GET", photo.replace(listing["id"], other["id"]), helper, expected=404)
    async with env[1]() as db:
        row = await db.get(Comment, UUID(pending["id"]))
        row.moderation_status = "published"
        await db.commit()
    await call(env, "GET", photo, reader)
    await call(env, "PUT", "/blocks/" + str(helper_id), reader)
    await call(env, "GET", photo, reader, expected=404)
