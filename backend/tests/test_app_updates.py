import pytest
from sqlalchemy import select

from app.admin.app_updates import APP_STORE_URL, TESTFLIGHT_APP_URL, router
from app.modules.auth.models import User
from test_admin import admin_env as admin_env, staff_login
from test_product import env as env
from test_auth import auth_env as auth_env


@pytest.mark.asyncio
async def test_update_policy_publish_dismissal_target_rollback_and_roles(admin_env):
    client, factory = admin_env[:2]
    client._transport.app.include_router(router)
    path = "/v1/app/updates/ios"
    params = {"channel": "testflight", "version": "1.9", "build": 100}
    assert (await client.get(path, params=params)).json()["mode"] == "off"
    assert (await client.get("/admin/updates")).status_code == 401
    csrf, _ = await staff_login(admin_env)
    assert (await client.get("/admin/updates")).status_code == 200
    action = "/admin/updates/testflight"
    invite = "https://testflight.apple.com/join/Test1234"
    data = {"mode": "optional", "revision": "0", "version": "1.10.0", "build": "9", "url": invite}
    assert (await client.post(action, data=data)).status_code == 403
    data["csrf"] = csrf
    for url in ["https://example.test/join/Test1234", invite + "?other=1"]:
        assert (await client.post(action, data={**data, "url": url})).status_code == 422
    for version, build in [("1..2", "3"), ("1.0", "0"), ("1.0", "2147483648")]:
        assert (
            await client.post(action, data={**data, "version": version, "build": build})
        ).status_code == 422
    assert (await client.post(action, data=data)).status_code == 303
    assert (await client.post(action, data=data)).status_code == 303
    assert (await client.get(path, params=params)).json() == {
        "mode": "optional",
        "version": "1.10.0",
        "build": 9,
        "url": invite,
    }
    for version, build, expected in [
        ("1.10", 8, "optional"),
        ("1.10", 9, "off"),
        ("1.10", 10, "off"),
        ("2.0", 1, "off"),
    ]:
        assert (await client.get(path, params={**params, "version": version, "build": build})).json()[
            "mode"
        ] == expected
    assert (await client.get(path, params={**params, "channel": "app_store"})).json()["mode"] == "off"
    assert (await client.post(action, data={**data, "mode": "required"})).status_code == 409
    assert (await client.post(action, data={**data, "mode": "required", "revision": "1"})).status_code == 303
    assert (await client.get(path, params=params)).json()["mode"] == "required"
    assert (await client.post(action, data={"mode": "off", "revision": "2", "csrf": csrf})).status_code == 303
    assert (await client.get(path, params=params)).json()["mode"] == "off"
    assert (await client.post("/admin/updates/app_store", data=data)).status_code == 303
    assert (await client.get(path, params={**params, "channel": "app_store"})).json()["url"] == APP_STORE_URL
    assert (await client.post(action, data={**data, "revision": "3", "url": ""})).status_code == 303
    assert (await client.get(path, params=params)).json()["url"] == TESTFLIGHT_APP_URL
    async with factory() as db:
        (await db.scalars(select(User).where(User.role == "admin"))).one().role = "moderator"
        await db.commit()
    assert (await client.get("/admin/updates")).status_code == 403
    assert (await client.post(action, data=data)).status_code == 403
