#!/usr/bin/env python3
"""Provision only Niti's two Neon Free projects and one Render Free web service.

Default: authenticated, read-only inventory. --apply explicitly permits creation.
Run with backend/.venv/bin/python. No billing, update, delete, email-send or upload API.
Schemas checked 2026-11-18:
https://neon.com/api_spec/release/v2.json
https://api-docs.render.com/openapi/render-public-api-1.json
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import re
import tempfile
from contextlib import ExitStack
from email.utils import parseaddr
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import httpx
import yaml
from cryptography.fernet import Fernet
from dotenv import dotenv_values

ROOT = Path(__file__).resolve().parents[1]
REPO = "https://github.com/mi-llen-nial/findudu"
PROJECTS = (
    ("findudu-preview", "findudu", "NEON_PRIMARY_PROJECT_ID", "DATABASE_URL"),
    (
        "findudu-deletion-journal",
        "findudu_journal",
        "NEON_JOURNAL_PROJECT_ID",
        "DELETION_JOURNAL_DATABASE_URL",
    ),
)
REQUIRED = (
    "RENDER_API_KEY",
    "NEON_API_KEY",
    "EMAIL_FROM",
    "SUPPORT_EMAIL",
)
CONTROL_KEYS = {
    "RENDER_API_KEY",
    "NEON_API_KEY",
    "GITHUB_TOKEN",
    "GH_TOKEN",
}
EMAIL_PROVIDERS = {
    "brevo": ("https://api.brevo.com/v3", "BREVO_API_KEY"),
    "resend": ("https://api.resend.com", "RESEND_API_KEY"),
}


class Blocked(Exception):
    """Only static error codes and setting names belong in this exception."""


class API:
    def __init__(self, provider, base, key, *, apply=False, transport=None):
        self.provider, self.apply = provider, apply
        headers = (
            {"api-key": key}
            if provider == "brevo"
            else {"Authorization": f"Bearer {key}"}
        )
        self.client = httpx.Client(
            base_url=base,
            headers={**headers, "Accept": "application/json"},
            timeout=30,
            follow_redirects=False,
            transport=transport,
        )

    def request(self, method, path, **kwargs):
        allowed = (self.provider, path) in {
            ("neon", "/projects"),
            ("render", "/services"),
        }
        if method != "GET" and not (self.apply and method == "POST" and allowed):
            raise Blocked("mutation_not_authorized")
        try:
            response = self.client.request(method, path, **kwargs)
        except httpx.HTTPError:
            # Never echo URLs, request/response bodies, credentials or provider text.
            # POST is not retried: rerun inventory after an uncertain outcome.
            raise Blocked(
                f"{self.provider}_{method}_network_error_inventory_before_retry"
            ) from None
        if not 200 <= response.status_code < 300:
            if (
                self.provider == "resend"
                and method == "GET"
                and path == "/domains"
                and response.status_code == 401
            ):
                try:
                    sending_only = response.json().get("name") == "restricted_api_key"
                except (ValueError, AttributeError):
                    sending_only = False
                if sending_only:
                    raise Blocked("resend_sending_only_key")
            raise Blocked(f"{self.provider}_{method}_http_{response.status_code}")
        try:
            return response.json()
        except ValueError:
            raise Blocked(f"{self.provider}_invalid_json") from None

    def close(self):
        self.client.close()


def identifier(value):
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9-]{1,100}", value):
        raise Blocked("provider_identifier_invalid")
    return value


def select_account(rows, selected, setting):
    matches = [row for row in rows if row.get("id") == selected] if selected else rows
    if len(matches) != 1:
        raise Blocked(f"choose_explicit_{setting}_from_provider_dashboard")
    identifier(matches[0].get("id"))
    return matches[0]


def render_list(api, path, key, **params):
    result, cursor, seen = [], None, set()
    while True:
        rows = api.request(
            "GET",
            path,
            params={**params, "limit": 100, **({"cursor": cursor} if cursor else {})},
        )
        if not isinstance(rows, list):
            raise Blocked("render_inventory_shape_invalid")
        result.extend(row[key] for row in rows)
        if len(rows) < 100:
            return result
        cursor = rows[-1].get("cursor")
        if not cursor or cursor in seen:
            raise Blocked("render_pagination_incomplete")
        seen.add(cursor)


def neon_projects(api, org):
    result, cursor, seen = [], None, set()
    while True:
        data = api.request(
            "GET",
            "/projects",
            params={
                "org_id": org,
                "limit": 400,
                **({"cursor": cursor} if cursor else {}),
            },
        )
        result.extend(data["projects"])
        if len(data["projects"]) < 400:
            return result
        cursor = data.get("pagination", {}).get("cursor")
        if not cursor or cursor in seen:
            raise Blocked("neon_pagination_incomplete")
        seen.add(cursor)


def neon_payload(name, database, org):
    return {
        "project": {
            "name": name,
            "org_id": org,
            "region_id": "aws-eu-central-1",
            "pg_version": 16,
            "branch": {
                "name": "main",
                "database_name": database,
                "role_name": database + "_owner",
            },
            "default_endpoint_settings": {
                "autoscaling_limit_min_cu": 0.25,
                "autoscaling_limit_max_cu": 0.25,
            },
            "history_retention_seconds": 21600,
            "store_passwords": True,
        }
    }


def blueprint(path):
    document = yaml.safe_load(path.read_text())
    if set(document) != {"services"} or len(document["services"]) != 1:
        raise Blocked("blueprint_must_have_only_one_service")
    row = document["services"][0]
    expected = {
        "type": "web",
        "name": "findudu-preview",
        "runtime": "docker",
        "plan": "free",
        "region": "frankfurt",
        "autoDeployTrigger": "off",
    }
    if any(row.get(key) != value for key, value in expected.items()) or any(
        key in row for key in ("disk", "autoscaling", "preDeployCommand")
    ):
        raise Blocked("blueprint_free_service_contract_changed")
    keys = [item["key"] for item in row["envVars"]]
    if len(keys) != len(set(keys)) or CONTROL_KEYS.intersection(keys):
        raise Blocked("blueprint_environment_allowlist_invalid")
    return row


def render_env(row, values, *, unresolved=False):
    provider, _, provider_key = selected_email_provider(values)
    specs = {item["key"]: item for item in row["envVars"]}
    other_email_keys = {item[1] for item in EMAIL_PROVIDERS.values()} - {provider_key}
    if (
        specs.get("EMAIL_PROVIDER", {}).get("value") != provider
        or provider_key not in specs
        or other_email_keys.intersection(specs)
    ):
        raise Blocked("blueprint_selected_email_provider_mismatch")
    env = []
    push_enabled = values.get("APNS_ENABLED") or "false"
    optional_push = {"APNS_KEY_ID", "APNS_TEAM_ID", "APNS_TOPIC", "APNS_PRIVATE_KEY_PATH"}
    for spec in row["envVars"]:
        key = spec["key"]
        value = str(spec["value"]) if "value" in spec else values.get(key, "")
        if key == "PUBLISHER_USER_ID" and not value:
            continue
        if key == "APNS_ENVIRONMENT":
            value = values.get(key) or "sandbox"
            if value not in {"sandbox", "production", "both"}:
                raise Blocked("invalid_APNS_ENVIRONMENT")
        if key == "APNS_ENABLED":
            value = push_enabled
        if key in optional_push and not value and push_enabled.lower() in {"0", "false", "no", "off"}:
            continue
        if (
            not value
            and unresolved
            and key in {"DATABASE_URL", "DELETION_JOURNAL_DATABASE_URL"}
        ):
            value = "<created-Neon-connection>"
        if not value:
            raise Blocked(f"missing_runtime_setting:{key}")
        env.append({"key": key, "value": value})
    return env


def render_payload(row, values, owner, *, unresolved=False):
    return {
        "type": "web_service",
        "name": "findudu-preview",
        "ownerId": owner,
        "repo": REPO,
        "branch": "main",
        "autoDeployTrigger": "off",
        "rootDir": "",
        "envVars": render_env(row, values, unresolved=unresolved),
        "serviceDetails": {
            "runtime": "docker",
            "plan": "free",
            "region": "frankfurt",
            "numInstances": 1,
            "healthCheckPath": row["healthCheckPath"],
            "envSpecificDetails": {
                key: row[key]
                for key in ("dockerfilePath", "dockerContext", "dockerCommand")
            },
        },
    }


def validate_secrets(row, values):
    generated = [item["key"] for item in row["envVars"] if item.get("generateValue")]
    secrets = [values.get(key, "") for key in generated]
    if any(len(value) < 32 for value in secrets) or len(set(secrets)) != len(secrets):
        raise Blocked("independent_runtime_secrets_required")
    try:
        for key in ("OUTBOX_ENCRYPTION_KEY", "PRIVATE_DATA_ENCRYPTION_KEY"):
            Fernet(values[key].encode())
    except (ValueError, KeyError):
        raise Blocked("valid_Fernet_runtime_keys_required") from None
    selected_email_provider(values)


def selected_email_provider(values):
    provider = values.get("EMAIL_PROVIDER")
    if provider not in EMAIL_PROVIDERS:
        raise Blocked("preview_email_provider_must_be_resend_or_brevo")
    base, key = EMAIL_PROVIDERS[provider]
    return provider, base, key


def check_brevo(api, values):
    account = api.request("GET", "/account")
    if account.get("relay", {}).get("enabled") is not True:
        raise Blocked("brevo_transactional_email_not_enabled")
    plans = account.get("plan", [])
    plan_types = {plan.get("type") for plan in plans}
    # Brevo returns SMS credits alongside its email subscription. They do not
    # turn the Free transactional-email plan into a paid email subscription.
    if "free" not in plan_types or not plan_types <= {"free", "sms"}:
        raise Blocked("brevo_free_plan_unconfirmed")
    sender = parseaddr(values["EMAIL_FROM"])[1].casefold()
    rows = api.request("GET", "/senders").get("senders", [])
    if not sender or not any(
        row.get("email", "").casefold() == sender and row.get("active") is True
        for row in rows
    ):
        raise Blocked("brevo_selected_sender_not_active")
    return {"provider": "brevo", "sender_active": True, "delivery_verified": False}


def check_resend(api, values):
    # https://resend.com/docs/api-reference/domains/list-domains
    # https://resend.com/docs/api-reference/errors
    sender = parseaddr(values["EMAIL_FROM"])[1]
    if "@" not in sender:
        raise Blocked("valid_sender_required")
    domain = sender.rsplit("@", 1)[1].casefold()
    cursor, seen = None, set()
    while True:
        try:
            data = api.request(
                "GET",
                "/domains",
                params={"limit": 100, **({"after": cursor} if cursor else {})},
            )
        except Blocked as error:
            if str(error) != "resend_sending_only_key":
                raise
            # Sending-only is appropriate for runtime. Domain verification and
            # actual delivery remain unconfirmed until the operator's send test.
            return {
                "provider": "resend",
                "domain_verified": None,
                "key_scope": "sending_only",
                "delivery_verified": False,
            }
        rows = data.get("data", [])
        for row in rows:
            if row.get("name", "").casefold() == domain:
                if row.get("status") == "partially_failed":
                    detail = api.request("GET", f"/domains/{identifier(row.get('id'))}")
                    records = detail.get("records", [])
                    required = {("DKIM", "TXT"), ("SPF", "TXT"), ("SPF", "MX")}
                    verified = {
                        (record.get("record"), record.get("type"))
                        for record in records
                        if record.get("status") == "verified"
                    }
                    pending = [
                        record
                        for record in records
                        if record.get("status") != "verified"
                    ]
                    if (
                        detail.get("name", "").casefold() == domain
                        and detail.get("status") == "partially_failed"
                        and detail.get("capabilities", {}).get("sending") == "enabled"
                        and required <= verified
                        and pending
                        and all(
                            record.get("record") == "Tracking"
                            and record.get("type") == "CNAME"
                            for record in pending
                        )
                    ):
                        # Niti sends plain text OTPs without links. Do not
                        # modify tracking/DNS on a domain shared by other apps.
                        return {
                            "provider": "resend",
                            "domain_verified": False,
                            "sending_dns_verified": True,
                            "tracking_dns_verified": False,
                            "message_scope": "plain_text_OTP_without_links",
                            "delivery_verified": False,
                        }
                    raise Blocked("resend_selected_sender_DKIM_SPF_not_verified")
                if (
                    row.get("status") != "verified"
                    or row.get("capabilities", {}).get("sending", "enabled")
                    != "enabled"
                ):
                    raise Blocked(
                        "resend_selected_sender_domain_not_verified_for_sending"
                    )
                return {
                    "provider": "resend",
                    "domain_verified": True,
                    "delivery_verified": False,
                }
        if not data.get("has_more"):
            raise Blocked("resend_selected_sender_domain_not_found")
        cursor = rows[-1].get("id") if rows else None
        if not cursor or cursor in seen:
            raise Blocked("resend_domains_pagination_incomplete")
        seen.add(cursor)


def validate_project(project, name, org):
    if any(
        project.get(key) != expected
        for key, expected in {
            "name": name,
            "org_id": org,
            "region_id": "aws-eu-central-1",
            "pg_version": 16,
        }.items()
    ):
        raise Blocked("existing_Niti_project_configuration_mismatch")
    identifier(project.get("id"))
    bounds = project.get("default_endpoint_settings", {})
    if any(
        bounds.get(key) != 0.25
        for key in ("autoscaling_limit_min_cu", "autoscaling_limit_max_cu")
    ):
        raise Blocked("existing_Niti_project_compute_mismatch")


def direct_uri(api, project_id, database):
    data = api.request(
        "GET",
        f"/projects/{identifier(project_id)}/connection_uri",
        params={
            "database_name": database,
            "role_name": database + "_owner",
            "pooled": "false",
        },
    )
    uri = data.get("uri", "")
    parsed = urlsplit(uri)
    if (
        parsed.scheme not in {"postgresql", "postgres"}
        or not parsed.username
        or not parsed.password
        or not (parsed.hostname or "").endswith(".neon.tech")
        or "-pooler." in parsed.hostname
        or parse_qs(parsed.query).get("sslmode") not in [["require"], ["verify-full"]]
    ):
        raise Blocked("neon_direct_TLS_connection_unconfirmed")
    return uri


def persist(path, updates):
    """Atomic 0600 env edit; preserve unrelated values/comments, never print them."""
    original = path.read_text()
    contents = original
    for key, value in updates.items():
        if "\n" in value or "\r" in value:
            raise Blocked("multiline_provider_value_rejected")
        expression = rf"(?m)^{re.escape(key)}=.*$"
        if len(re.findall(expression, contents)) > 1:
            raise Blocked("duplicate_env_setting")
        replacement = key + "='" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"
        contents = (
            re.sub(expression, lambda _, replacement=replacement: replacement, contents)
            if re.search(expression, contents)
            else contents.rstrip("\n") + "\n" + replacement + "\n"
        )
    fd, temporary = tempfile.mkstemp(prefix=".findudu-preview-", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as output:
            output.write(contents)
            output.flush()
            os.fsync(output.fileno())
        if path.read_text() != original:
            raise Blocked("env_changed_concurrently_retry_inventory")
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def validate_render_service(service, desired):
    details, expected = service.get("serviceDetails", {}), desired["serviceDetails"]
    trigger = service.get("autoDeployTrigger")
    if trigger is None:
        # The GET schema still requires legacy autoDeploy; the newer field is
        # optional. Render documents no == off and yes == commit.
        trigger = {"no": "off", "yes": "commit"}.get(service.get("autoDeploy"))
    if (
        any(
            service.get(key) != desired[key]
            for key in ("ownerId", "type", "repo", "branch", "rootDir")
        )
        or trigger != desired["autoDeployTrigger"]
        or any(
            details.get(key) != expected[key]
            for key in ("plan", "runtime", "region", "healthCheckPath", "numInstances")
        )
        or details.get("disk")
        or details.get("autoscaling")
    ):
        raise Blocked("existing_Niti_service_configuration_mismatch")
    if any(
        details.get("envSpecificDetails", {}).get(key) != value
        for key, value in expected["envSpecificDetails"].items()
    ):
        raise Blocked("existing_Niti_Docker_configuration_mismatch")


def provision(values, env_path, row, neon, render, email, *, apply=False):
    validate_secrets(row, values)
    render_env(row, values, unresolved=True)
    provider, _, _ = selected_email_provider(values)
    email_result = (check_resend if provider == "resend" else check_brevo)(
        email, values
    )
    orgs = (
        neon.request("GET", "/users/me/organizations")["organizations"]
        if not values.get("NEON_ORG_ID")
        else [{"id": values["NEON_ORG_ID"]}]
    )
    org_id = select_account(orgs, values.get("NEON_ORG_ID"), "NEON_ORG_ID")["id"]
    org = neon.request("GET", f"/organizations/{identifier(org_id)}")
    if org.get("plan") != "free":
        raise Blocked("neon_organization_Free_plan_unconfirmed")
    owners = render_list(render, "/owners", "owner")
    owner_id = select_account(owners, values.get("RENDER_OWNER_ID"), "RENDER_OWNER_ID")[
        "id"
    ]
    projects = neon_projects(neon, org_id)
    chosen = []
    for name, database, id_key, url_key in PROJECTS:
        matches = [project for project in projects if project.get("name") == name]
        if len(matches) > 1:
            raise Blocked("duplicate_Niti_projects_resolve_before_retry")
        project = matches[0] if matches else None
        if values.get(id_key) and (not project or project["id"] != values[id_key]):
            raise Blocked(f"existing_resource_binding_mismatch:{id_key}")
        if project:
            validate_project(project, name, org_id)
            uri = direct_uri(neon, project["id"], database)
            if values.get(url_key) and values[url_key] != uri:
                raise Blocked(f"existing_connection_differs:{url_key}")
            values[url_key] = uri
        elif values.get(url_key):
            raise Blocked(f"unbound_existing_connection:{url_key}")
        chosen.append(project)
    services = render_list(
        render, "/services", "service", ownerId=owner_id, name="findudu-preview"
    )
    services = [
        service for service in services if service.get("name") == "findudu-preview"
    ]
    if len(services) > 1:
        raise Blocked("duplicate_Niti_services")
    service = services[0] if services else None
    if values.get("RENDER_SERVICE_ID") and (
        not service or service["id"] != values["RENDER_SERVICE_ID"]
    ):
        raise Blocked("existing_Render_binding_mismatch")
    desired = render_payload(row, values, owner_id, unresolved=True)
    if service:
        validate_render_service(service, desired)
        remote_env = {
            item["key"]: item["value"]
            for item in render_list(
                render, f"/services/{identifier(service['id'])}/env-vars", "envVar"
            )
        }
        if remote_env != {item["key"]: item["value"] for item in desired["envVars"]}:
            raise Blocked("existing_Niti_environment_differs_no_automatic_overwrite")
    report = {
        "mode": "apply" if apply else "check",
        "repo": REPO,
        "neon_plan": "free",
        "render_service_plan": "free",
        "workspace_billing_changed": False,
        "projects": [
            {"name": spec[0], "action": "reuse" if project else "create"}
            for spec, project in zip(PROJECTS, chosen, strict=True)
        ],
        "web_service": "reuse" if service else "create",
        "email_provider_checks": email_result,
    }
    if not apply:
        return report
    persist(env_path, {"NEON_ORG_ID": org_id, "RENDER_OWNER_ID": owner_id})
    for index, (name, database, id_key, url_key) in enumerate(PROJECTS):
        project = chosen[index]
        if project is None:
            # Recheck plan immediately before each create; never upgrade it.
            if neon.request("GET", f"/organizations/{org_id}").get("plan") != "free":
                raise Blocked("neon_plan_changed_stop")
            project = neon.request(
                "POST", "/projects", json=neon_payload(name, database, org_id)
            )["project"]
            identifier(project.get("id"))
            persist(env_path, {id_key: project["id"]})
            validate_project(project, name, org_id)
        values[id_key], values[url_key] = (
            project["id"],
            direct_uri(neon, project["id"], database),
        )
        persist(env_path, {id_key: values[id_key], url_key: values[url_key]})
    if values["NEON_PRIMARY_PROJECT_ID"] == values["NEON_JOURNAL_PROJECT_ID"]:
        raise Blocked("deletion_journal_must_use_independent_project")
    if service is None:
        service = render.request(
            "POST", "/services", json=render_payload(row, values, owner_id)
        )["service"]
    service_id = identifier(service.get("id"))
    persist(env_path, {"RENDER_SERVICE_ID": service_id})
    if service.get("serviceDetails", {}).get("plan") != "free":
        raise Blocked("render_returned_non_free_service_stop_and_inspect")
    public_url = service.get("serviceDetails", {}).get("url", "")
    parsed = urlsplit(public_url)
    if (
        parsed.scheme != "https"
        or not (parsed.hostname or "").endswith(".onrender.com")
        or parsed.username
        or parsed.password
    ):
        raise Blocked("render_assigned_HTTPS_URL_unconfirmed")
    persist(env_path, {"PUBLIC_WEB_URL": public_url, "API_PUBLIC_URL": public_url})
    return {
        **report,
        "service_id": service_id,
        "public_url": public_url,
        "deployment_readiness": "check_separately",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env.preview.local")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    if not args.env_file.is_file() or args.env_file.stat().st_mode & 0o077:
        raise Blocked("preview_env_missing_or_permissions_not_0600")
    values = {
        key: value or ""
        for key, value in dotenv_values(args.env_file, interpolate=False).items()
    }
    provider, provider_url, provider_key = selected_email_provider(values)
    missing = [key for key in (*REQUIRED, provider_key) if not values.get(key)]
    if missing:
        raise Blocked("missing_settings:" + ",".join(missing))
    row = blueprint(ROOT / "render.yaml")
    runtime = ROOT / ".runtime"
    runtime.mkdir(exist_ok=True)
    with (runtime / "preview-provision.lock").open("a") as lock, ExitStack() as stack:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Blocked("provisioning_already_running") from None
        clients = []
        for name, url, key in (
            ("neon", "https://console.neon.tech/api/v2", "NEON_API_KEY"),
            ("render", "https://api.render.com/v1", "RENDER_API_KEY"),
            (provider, provider_url, provider_key),
        ):
            api = API(name, url, values[key], apply=args.apply)
            stack.callback(api.close)
            clients.append(api)
        report = provision(values, args.env_file, row, *clients, apply=args.apply)
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    try:
        main()
    except Blocked as error:
        print(json.dumps({"status": "blocked", "code": str(error)}))
        raise SystemExit(1) from None
    except Exception as error:  # noqa: BLE001 -- CLI boundary must redact provider payloads and secrets.
        print(
            json.dumps(
                {
                    "status": "blocked",
                    "code": "local_or_provider_shape_error",
                    "error_type": type(error).__name__,
                }
            )
        )
        raise SystemExit(1) from None
