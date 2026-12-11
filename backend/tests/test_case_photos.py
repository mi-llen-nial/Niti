import base64
import random
from io import BytesIO
from uuid import UUID

import pytest
from PIL import Image, ImageColor
from app.core.errors import AppError
from app.modules.product.models import Case
from app.modules.product.photos import clean_photo, clean_photos, thumbnail
from test_auth import auth_env as auth_env
from test_product import env as env, call, case, people


def jpeg(color="orange", size=(360, 280)):
    out = BytesIO()
    metadata = Image.Exif()
    metadata[270] = "private camera description"
    Image.new("RGB", size, color).save(out, "JPEG", exif=metadata, comment=b"private camera description", icc_profile=b"private source")
    return base64.b64encode(out.getvalue()).decode()


@pytest.mark.asyncio
async def test_lost_photo_visibility_edit_and_block(env):
    (owner_id, owner), (_, reader), *_ = await people(env)
    c = await case(env, owner, "lost", photos=[jpeg(), jpeg()])
    path = "/cases/" + c["id"]
    assert c["photo_count"] == 2 and "photos" not in c
    image = await call(env, "GET", path + "/photos/1", reader)
    with Image.open(BytesIO(base64.b64decode(image["image"]))) as saved:
        assert saved.size == (360, 280) and not saved.getexif()
    await call(env, "GET", path + "/photos/2", reader, expected=404)
    await call(env, "PUT", "/blocks/" + str(owner_id), reader)
    await call(env, "GET", path + "/photos/0", reader, expected=404)
    changed = await call(env, "PATCH", path, owner, {"expected_version": c["version"], "photos": []})
    assert changed["photo_count"] == 0
    await call(env, "GET", path + "/photos/0", owner, expected=404)


@pytest.mark.parametrize("category", ["lost", "witnesses", "meeting", "old_friends"])
@pytest.mark.asyncio
async def test_five_ordered_photos_in_each_category(env, category):
    (_, owner), (_, reader), *_ = await people(env)
    colors = ["red", "blue", "orange", "yellow", "purple"]
    c = await case(env, owner, category, photos=[jpeg(color, (1000, 700)) for color in colors])
    path = "/cases/" + c["id"]
    assert c["photo_count"] == 5 and "photos" not in c
    feed = (await call(env, "GET", "/cases", reader))["items"]
    feed_case = next(item for item in feed if item["id"] == c["id"])
    assert feed_case["photo_count"] == 5 and not ({"photos", "image", "thumbnails"} & feed_case.keys())
    saved = []
    for i, color in enumerate(colors):
        image = (await call(env, "GET", f"{path}/photos/{i}", reader))["image"]
        saved.append(image)
        with Image.open(BytesIO(base64.b64decode(image))) as full:
            assert full.size == (1000, 700)
            assert all(abs(a-b) <= 3 for a, b in zip(full.getpixel((100, 100)), ImageColor.getrgb(color)))
            assert not full.getexif() and "comment" not in full.info and "icc_profile" not in full.info
    small = (await call(env, "GET", path + "/photos/4?thumbnail=true", reader))["image"]
    with Image.open(BytesIO(base64.b64decode(small))) as preview:
        assert preview.size == (640, 448) and not preview.getexif()
        assert "private camera description" not in str(preview.info)
    await call(env, "GET", path + "/photos/5", reader, expected=404)
    await call(env, "GET", path + "/photos/-1?thumbnail=true", reader, expected=404)
    assert (await env[0].get("/v1" + path + "/photos/0")).status_code == 401

    # A legacy client touching only the text keeps the whole gallery.
    changed = await call(env, "PATCH", path, owner, {"expected_version": c["version"], "signs": "Синий цвет."})
    assert changed["photo_count"] == 5
    payload = {"expected_version": changed["version"], "photos": [saved[4], saved[1]]}
    await call(env, "PATCH", path, reader, payload, 404)
    reordered = await call(env, "PATCH", path, owner, payload)
    assert reordered["photo_count"] == 2
    assert (await call(env, "GET", path + "/photos/0", reader))["image"] == saved[4]
    await call(env, "PATCH", path, owner, payload, 409)
    await call(env, "PATCH", path, owner, {"expected_version": reordered["version"], "photos": [saved[0]] * 6}, 422)
    await call(env, "PATCH", path, owner, {"expected_version": reordered["version"], "photos": [saved[0], "bad!"]}, 422)
    assert (await call(env, "GET", path + "/photos/1", reader))["image"] == saved[1]


@pytest.mark.asyncio
async def test_photo_thumbnail_visibility_follows_moderation_and_blocks(env):
    (owner_id, owner), (_, reader), *_ = await people(env)
    c = await case(env, owner, "witnesses", photos=[jpeg("purple")])
    path = "/cases/" + c["id"] + "/photos/0"
    async with env[1]() as db:
        item = await db.get(Case, UUID(c["id"]))
        item.moderation_status = "pending_review"
        await db.commit()
    await call(env, "GET", path, reader, expected=404)
    await call(env, "GET", path + "?thumbnail=true", reader, expected=404)
    assert (await call(env, "GET", path + "?thumbnail=true", owner))["image"]
    async with env[1]() as db:
        item = await db.get(Case, UUID(c["id"]))
        item.moderation_status = "published"
        await db.commit()
    await call(env, "PUT", "/blocks/" + str(owner_id), reader)
    await call(env, "GET", path + "?thumbnail=true", reader, expected=404)


def test_thumbnail_never_outgrows_normalized_noisy_photo():
    rng = random.Random(20261120)
    for quality in (40, 42, 44, 46, 48):
        pixels = rng.randbytes(672 * 672 * 3)
        source = BytesIO()
        Image.frombytes("RGB", (672, 672), pixels).save(source, "JPEG", quality=quality)
        stored = clean_photo(base64.b64encode(source.getvalue()).decode())
        encoded = base64.b64encode(stored).decode()
        preview = thumbnail(encoded)
        assert len(preview) <= len(encoded)
        decoded = base64.b64decode(preview)
        assert len(decoded) <= len(stored)
        with Image.open(BytesIO(decoded)) as image:
            image.load()
            assert image.size == (640, 640) and not image.getexif()

    small = clean_photos([jpeg(size=(640, 1))])[0]
    assert thumbnail(small) == small


def test_tightly_compressed_stripes_fit_the_original_budget():
    # Block-aligned stripes become more expensive when resized to 640.
    row = bytes(255 * ((x // 8) % 2) for x in range(641))
    image = Image.frombytes("L", (641, 641), row * 641).convert("RGB")
    buf = BytesIO()
    image.save(buf, "JPEG", quality=80)
    source = clean_photo(base64.b64encode(buf.getvalue()).decode())
    result = base64.b64decode(thumbnail(base64.b64encode(source).decode()))
    assert len(result) <= len(source)
    with Image.open(BytesIO(result)) as preview:
        preview.load()
        assert 0 < preview.width == preview.height <= 640


def test_invalid_photo():
    with pytest.raises(AppError):
        clean_photos(["not a photograph"])


@pytest.mark.asyncio
async def test_avatar_replacement_privacy_and_deletion(env):
    (owner_id, owner), (_, reader), (other_id, other), *_ = await people(env)
    path = f"/users/{owner_id}/avatar"
    assert (await call(env, "GET", "/me", owner))["avatar_version"] is None
    assert (await env[0].get("/v1" + path)).status_code == 401
    await call(env, "GET", path, reader, expected=404)
    original = jpeg(size=(860, 660))
    submit = {"image": original}
    result = await call(env, "PUT", "/me/avatar", owner, submit)
    version = result["avatar_version"]
    assert version and "image" not in result
    assert version == (await call(env, "PUT", "/me/avatar", owner, submit))["avatar_version"]
    profile = await call(env, "GET", f"/users/{owner_id}/profile", reader)
    assert profile["avatar_version"] == version
    image = await call(env, "GET", path + "?version=" + version, reader)
    with Image.open(BytesIO(base64.b64decode(image["image"]))) as saved:
        assert saved.size == (512, 512) and not saved.getexif()
    assert (await case(env, owner, is_anonymous=False))["author"]["avatar_version"] == version
    anonymous = await case(env, owner, is_anonymous=True)
    assert anonymous["author"] is None
    await call(env, "PUT", f"/blocks/{other_id}", owner)
    await call(env, "GET", path, other, expected=404)
    await call(env, "PUT", "/me/avatar", owner, {"image": jpeg(size=(1601, 220))}, expected=422)
    await call(env, "PUT", "/me/avatar", owner, {"image": "a" * 262145}, expected=422)
    await call(env, "PUT", "/me/avatar", owner, {"image": "bm90YW5pbWFnZQ=="}, expected=422)
    assert (await call(env, "GET", "/me", owner))["avatar_version"] == version
    changed = await call(env, "PUT", "/me/avatar", owner, {"image": jpeg(color="black")})
    assert changed["avatar_version"] != version
    await call(env, "GET", path + "?version=" + version, reader, expected=404)
    assert (await call(env, "DELETE", "/me/avatar", owner))["avatar_version"] is None
    assert (await call(env, "DELETE", "/me/avatar", owner))["avatar_version"] is None
    await call(env, "GET", path, reader, expected=404)
