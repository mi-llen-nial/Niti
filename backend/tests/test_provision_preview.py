"""Provider guards reject paid email and changed Render build behavior."""

from copy import deepcopy
from pathlib import Path
import runpy

import httpx
import pytest

provision = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/provision-free-preview.py"))


class Brevo:
    def __init__(self, plans):
        self.plans = plans
        self.calls = []

    def request(self, method, path):
        self.calls.append((method, path))
        assert method == "GET"
        if path == "/account":
            return {"relay": {"enabled": True}, "plan": [{"type": plan} for plan in self.plans]}
        assert path == "/senders"
        return {"senders": [{"email": "sender@findudu.kz", "active": True}]}


@pytest.mark.parametrize("plans", [["free"], ["free", "sms"]])
def test_free_email_with_optional_sms_balance_is_allowed(plans):
    api = Brevo(plans)
    provision["check_brevo"](api, {"EMAIL_FROM": "Niti <sender@findudu.kz>"})
    assert api.calls == [("GET", "/account"), ("GET", "/senders")]


@pytest.mark.parametrize(
    "plans", [[], ["sms"], ["free", "subscription"], ["free", "payAsYouGo"], ["unknown"]]
)
def test_missing_free_or_paid_email_plan_stops_before_sender_read(plans):
    api = Brevo(plans)
    with pytest.raises(provision["Blocked"], match="^brevo_free_plan_unconfirmed$"):
        provision["check_brevo"](api, {"EMAIL_FROM": "Niti <sender@findudu.kz>"})
    assert api.calls == [("GET", "/account")]


@pytest.fixture
def render_configuration():
    root = Path(__file__).resolve().parents[2]
    row = provision["blueprint"](root / "render.yaml")
    values = {item["key"]: "fixture" for item in row["envVars"]}
    values["EMAIL_PROVIDER"] = next(
        item["value"] for item in row["envVars"] if item["key"] == "EMAIL_PROVIDER"
    )
    values["APNS_ENVIRONMENT"] = "sandbox"
    return provision["render_payload"](row, values, "tea-niti")


@pytest.mark.parametrize(
    "changes",
    [{"rootDir": "backend"}, {"autoDeployTrigger": "commit"}, {"autoDeployTrigger": "checksPass"}],
)
def test_existing_render_service_rejects_changed_build_root_or_autodeploy(render_configuration, changes):
    existing = deepcopy(render_configuration)
    existing.update(changes)
    with pytest.raises(provision["Blocked"], match="^existing_Niti_service_configuration_mismatch$"):
        provision["validate_render_service"](existing, render_configuration)


def test_render_existing_source_accepts_explicit_off_and_documented_legacy_no(render_configuration):
    existing = deepcopy(render_configuration)
    provision["validate_render_service"](existing, render_configuration)
    del existing["autoDeployTrigger"]
    existing["autoDeploy"] = "no"
    provision["validate_render_service"](existing, render_configuration)
    existing["autoDeploy"] = "yes"
    with pytest.raises(provision["Blocked"], match="configuration_mismatch"):
        provision["validate_render_service"](existing, render_configuration)


def resend_api(handler):
    return provision["API"](
        "resend", "https://api.resend.com", "private-key", transport=httpx.MockTransport(handler)
    )


def test_resend_verified_domain_pagination_uses_read_only_get():
    calls = []

    def handler(request):
        assert request.method == "GET" and request.url.path == "/domains"
        assert request.headers["Authorization"] == "Bearer private-key"
        calls.append(request.url.params.get("after"))
        if len(calls) == 1:
            return httpx.Response(
                200,
                json={
                    "has_more": True,
                    "data": [{"id": "domain-first", "name": "unrelated.kz", "status": "verified"}],
                },
            )
        return httpx.Response(
            200,
            json={
                "has_more": False,
                "data": [
                    {
                        "id": "domain-selected",
                        "name": "findudu.kz",
                        "status": "verified",
                        "capabilities": {"sending": "enabled"},
                    }
                ],
            },
        )

    api = resend_api(handler)
    try:
        result = provision["check_resend"](api, {"EMAIL_FROM": "Niti <sender@findudu.kz>"})
    finally:
        api.close()
    assert calls == [None, "domain-first"]
    assert result["domain_verified"] is True and result["delivery_verified"] is False
    assert "private-key" not in str(result) and "sender@" not in str(result)


@pytest.mark.parametrize(
    "status,name,allowed",
    [
        (401, "restricted_api_key", True),
        (401, "validation_error", False),
        (403, "restricted_api_key", False),
        (403, "suspended_api_key", False),
    ],
)
def test_only_documented_sending_only_key_is_deferred(status, name, allowed):
    api = resend_api(
        lambda request: httpx.Response(status, json={"name": name, "message": "private recipient and secret"})
    )
    try:
        if allowed:
            result = provision["check_resend"](api, {"EMAIL_FROM": "sender@findudu.kz"})
            assert result["key_scope"] == "sending_only" and result["domain_verified"] is None
        else:
            with pytest.raises(provision["Blocked"], match=f"^resend_GET_http_{status}$"):
                provision["check_resend"](api, {"EMAIL_FROM": "sender@findudu.kz"})
    finally:
        api.close()


@pytest.mark.parametrize("broken_record", [None, "DKIM", "SPF"])
def test_partial_resend_tracking_failure_only_is_usable_for_plain_text_OTP(broken_record):
    records = [
        {"record": "DKIM", "type": "TXT", "status": "verified"},
        {"record": "SPF", "type": "TXT", "status": "verified"},
        {"record": "SPF", "type": "MX", "status": "verified"},
        {"record": "Tracking", "type": "CNAME", "status": "failed"},
    ]
    for record in records:
        if record["record"] == broken_record:
            record["status"] = "failed"

    def handler(request):
        assert request.method == "GET"
        row = {
            "id": "domain-selected",
            "name": "findudu.kz",
            "status": "partially_failed",
            "capabilities": {"sending": "enabled"},
        }
        if request.url.path == "/domains":
            return httpx.Response(200, json={"has_more": False, "data": [row]})
        assert request.url.path == "/domains/domain-selected"
        return httpx.Response(200, json={**row, "records": records})

    api = resend_api(handler)
    try:
        if broken_record is None:
            result = provision["check_resend"](api, {"EMAIL_FROM": "sender@findudu.kz"})
            assert result["sending_dns_verified"] is True and result["tracking_dns_verified"] is False
            assert result["delivery_verified"] is False
        else:
            with pytest.raises(provision["Blocked"], match="DKIM_SPF_not_verified"):
                provision["check_resend"](api, {"EMAIL_FROM": "sender@findudu.kz"})
    finally:
        api.close()


def test_resend_runtime_key_is_allowed_but_management_and_unused_provider_keys_are_not(render_configuration):
    keys = {item["key"] for item in render_configuration["envVars"]}
    assert "RESEND_API_KEY" in keys and "BREVO_API_KEY" not in keys
    assert not keys.intersection(provision["CONTROL_KEYS"])
    selected = provision["selected_email_provider"]({"EMAIL_PROVIDER": "resend"})
    assert selected == ("resend", "https://api.resend.com", "RESEND_API_KEY")
    assert "BREVO_API_KEY" not in provision["REQUIRED"]

@pytest.mark.parametrize("configured, expected", [("", "sandbox"), ("production", "production"), ("both", "both")])
def test_preview_preserves_apns_environment(configured, expected):
    root = Path(__file__).resolve().parents[2]
    row = provision["blueprint"](root / "render.yaml")
    specs = {item["key"]: item for item in row["envVars"]}
    assert specs["APNS_ENVIRONMENT"] == {"key": "APNS_ENVIRONMENT", "sync": False}
    values = {key: "fixture" for key in specs}
    values["EMAIL_PROVIDER"] = specs["EMAIL_PROVIDER"]["value"]
    values["APNS_ENVIRONMENT"] = configured
    env = {entry["key"]: entry["value"] for entry in provision["render_env"](row, values)}
    assert env["APNS_ENVIRONMENT"] == expected
