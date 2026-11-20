#!/usr/bin/env python3
"""Read-only checks for Render Free + two Neon Free projects. No emails or resources are created."""

import argparse
import asyncio
from datetime import UTC, datetime
import json
import os
from pathlib import Path
import subprocess
import sys
from urllib.parse import urlsplit

from dotenv import dotenv_values
import httpx
import yaml
from sqlalchemy import text
from sqlalchemy.ext.asyncio import create_async_engine
from sqlalchemy.pool import NullPool

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))

SECRETS = (
    "JWT_SIGNING_KEY",
    "OTP_PEPPER",
    "ANSWER_PEPPER",
    "OUTBOX_ENCRYPTION_KEY",
    "PRIVATE_DATA_ENCRYPTION_KEY",
)
EMAIL_PROVIDER_KEYS = {"resend": "RESEND_API_KEY", "brevo": "BREVO_API_KEY"}
REQUIRED = (
    *SECRETS,
    "DATABASE_URL",
    "DELETION_JOURNAL_DATABASE_URL",
    "EMAIL_PROVIDER",
    "EMAIL_FROM",
    "SUPPORT_EMAIL",
    "LEGAL_OPERATOR_NAME",
    "APPLE_TEAM_ID",
    "IOS_BUNDLE_ID",
    "IOS_APPLICATION_IDENTIFIER",
)


def inspect_values(values: dict) -> tuple[dict, list[str]]:
    from app.hosting.free_preview import prepare_environment
    from app.db.connection import connection_options

    errors = [f"missing:{key}" for key in REQUIRED if not values.get(key)]
    try:
        values = prepare_environment(values)
    except (ValueError, TypeError):
        errors.append("free_preview_staging_configuration_required")
    if values.get("DEV_SEED_ENABLED", "").lower() != "false":
        errors.append("development_seed_must_be_disabled")
    provider_key = EMAIL_PROVIDER_KEYS.get(values.get("EMAIL_PROVIDER"))
    if not provider_key:
        errors.append("HTTPS_email_provider_required")
    elif not values.get(provider_key):
        errors.append(f"missing:{provider_key}")
    public_url = values.get("PUBLIC_WEB_URL", "")
    parsed = urlsplit(public_url)
    if (
        parsed.scheme != "https"
        or not (parsed.hostname or "").endswith(".onrender.com")
        or parsed.username
        or parsed.password
        or parsed.query
        or parsed.fragment
        or parsed.path not in {"", "/"}
    ):
        errors.append("assigned_HTTPS_onrender_URL_required")
    if values.get("API_PUBLIC_URL") != public_url:
        errors.append("API_and_public_URL_must_match")
    if len({values.get(key) for key in SECRETS}) != len(SECRETS):
        errors.append("secrets_must_be_independent")
    local = dotenv_values(ROOT / ".env", interpolate=False)
    if any(values.get(key) and values[key] in {local.get(k) for k in SECRETS} for key in SECRETS):
        errors.append("development_secret_reused")
    for key in ("DATABASE_URL", "DELETION_JOURNAL_DATABASE_URL"):
        try:
            url, options = connection_options(values.get(key, ""))
            if (
                not (url.host or "").endswith(".neon.tech")
                or "-pooler." in url.host
                or not options.get("ssl")
            ):
                raise ValueError()
        except (ValueError, TypeError):
            errors.append(f"direct_verified_TLS_Neon_URL_required:{key}")
    return values, errors


def inspect_email_blueprint(service: dict, values: dict) -> list[str]:
    """Prevent a provider/key mismatch between the local check and deployed service."""
    env = {item.get("key"): item for item in service.get("envVars", [])}
    provider = env.get("EMAIL_PROVIDER", {}).get("value")
    provider_key = EMAIL_PROVIDER_KEYS.get(provider)
    errors = []
    if not provider_key:
        errors.append("blueprint_HTTPS_email_provider_required")
    elif provider_key not in env or env[provider_key].get("sync") is not False:
        errors.append("blueprint_email_key_must_be_supplied_privately")
    if values.get("EMAIL_PROVIDER") and provider != values["EMAIL_PROVIDER"]:
        errors.append("blueprint_and_local_email_provider_must_match")
    if any(key in env for key in EMAIL_PROVIDER_KEYS.values() if key != provider_key):
        errors.append("blueprint_contains_unselected_email_provider_key")
    return errors


async def check_databases(values: dict) -> list[str]:
    from app.db.connection import connection_options

    errors = []
    for name in ("DATABASE_URL", "DELETION_JOURNAL_DATABASE_URL"):
        url, options = connection_options(values[name])
        engine = create_async_engine(url, connect_args=options, poolclass=NullPool)
        try:
            async with asyncio.timeout(15), engine.connect() as connection:
                await connection.execute(text("SELECT 1"))
                if name == "DATABASE_URL":
                    extensions = set(
                        (
                            await connection.execute(
                                text(
                                    "SELECT name FROM pg_available_extensions WHERE name IN ('postgis','pg_trgm')"
                                )
                            )
                        ).scalars()
                    )
                    if extensions != {"postgis", "pg_trgm"}:
                        errors.append("required_PostGIS_extensions_unavailable")
        except Exception:
            errors.append(f"database_connection_unconfirmed:{name}")
        finally:
            await engine.dispose()
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env.preview.local")
    parser.add_argument("--database-check", action="store_true")
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--report", type=Path, default=ROOT / ".runtime/preview-preflight.json")
    args = parser.parse_args()
    errors, verified = [], []
    if not args.env_file.is_file():
        errors.append("preview_env_missing")
        values = {}
    else:
        if args.env_file.stat().st_mode & 0o077:
            errors.append("preview_env_permissions_must_be_0600")
        values = {key: value or "" for key, value in dotenv_values(args.env_file, interpolate=False).items()}
        values, validation = inspect_values(values)
        errors.extend(validation)
    blueprint = yaml.safe_load((ROOT / "render.yaml").read_text())
    services = blueprint.get("services", [])
    if (
        len(services) != 1
        or services[0].get("type") != "web"
        or services[0].get("plan") != "free"
        or services[0].get("disk")
        or blueprint.get("databases")
    ):
        errors.append("blueprint_contains_non_free_resources")
    else:
        verified.append("blueprint_only_one_explicitly_free_web_service")
        errors.extend(inspect_email_blueprint(services[0], values))
    if not errors:
        environment = {**os.environ, **values, "PYTHONPATH": str(ROOT / "backend")}
        result = subprocess.run(
            [sys.executable, "-c", "from app.core.config import settings"],
            env=environment,
            capture_output=True,
            cwd=ROOT,
            timeout=15,
            check=False,
        )
        if result.returncode:
            errors.append("application_staging_guard_failed")
        else:
            verified.append("staging_configuration_and_independent_secrets")
    if args.database_check and not errors:
        errors.extend(asyncio.run(check_databases(values)))
        if not errors:
            verified.append("both_TLS_database_connections_and_available_PostGIS")
    if args.live and not errors:
        try:
            with httpx.Client(
                base_url=values["PUBLIC_WEB_URL"], timeout=70, follow_redirects=False
            ) as client:
                ready = client.get("/health/ready")
                if ready.status_code != 200 or ready.json().get("status") != "ready":
                    errors.append("HTTPS_API_not_ready")
                for route in ("/terms", "/privacy", "/support"):
                    page = client.get(route)
                    if (
                        page.status_code != 200
                        or values["LEGAL_OPERATOR_NAME"] not in page.text
                        or values["SUPPORT_EMAIL"] not in page.text
                    ):
                        errors.append("public_legal_page_incomplete:" + route)
                aasa = client.get("/.well-known/apple-app-site-association")
                app_ids = [
                    app_id
                    for detail in aasa.json().get("applinks", {}).get("details", [])
                    for app_id in detail.get("appIDs", [])
                ]
                if aasa.status_code != 200 or values["IOS_APPLICATION_IDENTIFIER"] not in app_ids:
                    errors.append("AASA_identifier_missing")
            if not errors:
                verified.append("HTTPS_readiness_legal_support_and_AASA")
        except (httpx.HTTPError, ValueError):
            errors.append("public_HTTPS_check_failed_or_service_still_waking")
    unverified = [
        "provider_account_activation_and_sender_verification",
        "real_external_email_OTP_delivery",
        "Neon_projects_are_independent_and_selected_Free",
        "Render_account_uses_Free_without_paid_addons",
        "restore_with_fresh_independent_tombstones",
        "physical_iPhone_and_TestFlight",
    ]
    if not args.database_check:
        unverified.append("remote_databases_and_PostGIS")
    if not args.live:
        unverified.append("public_HTTPS_deployment")
    report = {
        "checked_at": datetime.now(UTC).isoformat(),
        "status": "blocked" if errors else "checks_passed",
        "errors": sorted(set(errors)),
        "verified": verified,
        "unverified": unverified,
    }
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2) + "\n")
    for category, items in (("BLOCKED", report["errors"]), ("PASS", verified), ("UNVERIFIED", unverified)):
        for item in items:
            print(category + " " + item)
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
