from uuid import UUID

import pytest

from app.modules.product.models import Case
from test_auth import auth_env as auth_env
from test_product import call, case, claim, env as env, hint, people


@pytest.mark.asyncio
async def test_responses_and_inbox_include_only_visible_listing_context(env):
    (_, author), (_, helper), (_, claimant), (_, stranger) = await people(env)
    listing = await case(env, author, category="witnesses")
    tip = await hint(env, listing, helper)
    response = await claim(env, listing, claimant)
    preview = {
        "id": listing["id"],
        "public_number": listing["public_number"],
        "category": "witnesses",
        "lost_direction": None,
        "lost_kind": None,
        "story": listing["story"],
        "place_label": listing["place_label"],
        "author_display_name": "Аноним",
    }

    for history, headers, direct, expected_id in [
        ("/me/hints", helper, "/hints/", tip["id"]),
        ("/me/claims", claimant, "/claims/", response["id"]),
        (f"/cases/{listing['id']}/hints", author, "/hints/", tip["id"]),
        (f"/cases/{listing['id']}/claims", author, "/claims/", response["id"]),
    ]:
        (item,) = (await call(env, "GET", history, headers))["items"]
        assert item["id"] == expected_id and item["listing"] == preview
        assert (await call(env, "GET", direct + expected_id, headers))["listing"] == preview
        await call(env, "GET", direct + expected_id, stranger, expected=404)

    events = (await call(env, "GET", "/notifications", author))["items"]
    for item in (tip, response):
        event = next(event for event in events if event["entity_id"] == item["id"])
        assert event["listing"] == preview
        detail = await call(env, "GET", "/notifications/" + event["id"], author)
        assert detail["listing"] == preview

    latest = await call(env, "GET", "/notifications/unread-count?preview=true&since=2025-01-01T00:00:00Z", author)
    assert latest["latest"]["listing"] == {k: v for k, v in preview.items() if v is not None}

    async with env[1]() as db:
        row = await db.get(Case, UUID(listing["id"]))
        row.moderation_status = "removed"
        await db.commit()
    for path, headers in [("/me/hints", helper), ("/me/claims", claimant)]:
        (item,) = (await call(env, "GET", path, headers))["items"]
        assert item["listing"] is None and item["listing_unavailable"]
    # The owner retains access to their moderated listing.
    assert (await call(env, "GET", "/hints/" + tip["id"], author))["listing"] == preview
