from uuid import UUID, uuid4

import pytest

from app.modules.auth.models import City, District, User
from app.modules.product.models import Hint
from test_auth import auth_env as auth_env
from test_product import call, case, env as env, hint, people


@pytest.mark.asyncio
async def test_city_and_pin_travel_together_and_map_uses_its_coordinates(env):
    (_, owner), (other_id, other), *_ = await people(env)
    city = uuid4()
    async with env[1]() as db:
        db.add(City(id=city, name="Бишкек", timezone="Asia/Bishkek", latitude=42.87, longitude=74.59))
        await db.flush()
        db.add(District(id=city, city_id=city, name="Весь город", latitude=42.87, longitude=74.59))
        # A helper who chose the whole city has no known neighborhood for the bonus.
        await db.flush()
        member = await db.get(User, other_id)
        member.city_id = member.district_id = city
        await db.commit()
    listing = await case(env, owner, category="witnesses", city_id=str(city), district_id=str(city),
                         latitude=42.871, longitude=74.591, place_label="У сквера в Бишкеке")
    path = f"/cases/{listing['id']}"
    saved = await call(env, "GET", path, owner)
    assert saved["city_id"] == saved["district_id"] == str(city)
    for route in ["/cases/nearby?lat=42.871&lon=74.591", "/cases/map?bbox=74.57,42.85,74.62,42.90"]:
        result = await call(env, "GET", route, owner)
        assert listing["id"] in [c["id"] for c in result["items"]]
    feed = await call(env, "GET", "/cases", owner)
    assert listing["id"] not in [c["id"] for c in feed["items"]]

    await call(env, "PUT", path + "/follow", owner)
    saved_page = await call(env, "GET", "/me/followed-cases", owner)
    assert listing["id"] in [c["id"] for c in saved_page["items"]]

    tip = await hint(env, listing, other)
    async with env[1]() as db:
        assert not (await db.get(Hint, UUID(tip["id"]))).is_local

    version = {"expected_version": saved["version"]}
    await call(env, "PATCH", path, owner, {**version, "city_id": str(env[2])}, expected=422)
    moved = await call(env, "PATCH", path, owner, {
        **version, "city_id": str(env[2]), "district_id": str(env[3]), "latitude": 43.241,
        "longitude": 76.911, "place_label": "У библиотеки в Алматы",
    })
    assert (moved["city_id"], moved["district_id"]) == (str(env[2]), str(env[3]))
    legacy = await call(env, "PATCH", path, owner, {
        "expected_version": moved["version"], "district_id": str(env[3]), "signs": "Синие страницы",
    })
    assert legacy["city_id"] == str(env[2]) and legacy["place_label"] == moved["place_label"]
