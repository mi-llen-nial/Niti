import base64
from io import BytesIO

import pytest
from PIL import Image
from app.core.errors import AppError
from app.modules.product.photos import clean_photos
from test_auth import auth_env as auth_env
from test_product import env as env, call, case, people


def jpeg():
    out = BytesIO()
    metadata = Image.Exif()
    metadata[270] = "private camera description"
    Image.new("RGB", (360, 280), "orange").save(out, "JPEG", exif=metadata)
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


def test_invalid_and_non_lost_photos():
    with pytest.raises(AppError):
        clean_photos("lost", ["not a photograph"])
    with pytest.raises(AppError):
        clean_photos("meeting", [jpeg()])

