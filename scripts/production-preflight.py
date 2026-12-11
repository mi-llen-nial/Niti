#!/usr/bin/env python3
"""Read-only production checks. Never print environment values or provider credentials."""

import argparse
from datetime import UTC, datetime
from email.utils import parseaddr
import ipaddress
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys

from cryptography.fernet import Fernet
from dotenv import dotenv_values
from email_validator import validate_email
import httpx

ROOT = Path(__file__).resolve().parents[1]
SECRET_KEYS = (
    "POSTGRES_PASSWORD",
    "JWT_SIGNING_KEY",
    "OTP_PEPPER",
    "ANSWER_PEPPER",
    "OUTBOX_ENCRYPTION_KEY",
    "PRIVATE_DATA_ENCRYPTION_KEY",
)
EXTERNAL_KEYS = (
    "EMAIL_FROM",
    "SUPPORT_EMAIL",
    "LEGAL_OPERATOR_NAME",
    "APPLE_TEAM_ID",
    "IOS_BUNDLE_ID",
    "IOS_APPLICATION_IDENTIFIER",
)


def validate_values(values: dict, development: dict | None = None) -> list[str]:
    errors = []
    for key in (*SECRET_KEYS, *EXTERNAL_KEYS, "PUBLIC_HOST", "PUBLIC_WEB_URL", "API_PUBLIC_URL"):
        if not str(values.get(key) or "").strip():
            errors.append(f"missing:{key}")
    if values.get("APP_ENV") != "production":
        errors.append("APP_ENV_must_be_production")
    if str(values.get("DEV_SEED_ENABLED", "")).lower() != "false":
        errors.append("DEV_SEED_ENABLED_must_be_false")
    provider = values.get("EMAIL_PROVIDER")
    if provider not in {"resend", "brevo"}:
        errors.append("EMAIL_PROVIDER_requires_supported_HTTPS_provider")
    elif not values.get("RESEND_API_KEY" if provider == "resend" else "BREVO_API_KEY"):
        errors.append("missing:RESEND_API_KEY" if provider == "resend" else "missing:BREVO_API_KEY")
    host = values.get("PUBLIC_HOST", "")
    if not re.fullmatch(r"(?=.{4,253}$)[a-z0-9]+(?:[.-][a-z0-9]+)+", host):
        errors.append("PUBLIC_HOST_invalid")
    if host.endswith((".test", ".local", ".invalid")) or host.startswith("localhost"):
        errors.append("PUBLIC_HOST_reserved")
    for key in ("PUBLIC_WEB_URL", "API_PUBLIC_URL"):
        if values.get(key) != f"https://{host}":
            errors.append(f"{key}_must_match_PUBLIC_HOST_without_path")
    secrets = [values.get(key, "") for key in SECRET_KEYS]
    if any(len(value or "") < 32 for value in secrets):
        errors.append("secret_missing_or_too_short")
    if len(set(secrets)) != len(secrets):
        errors.append("secrets_must_be_independent")
    for key in ("OUTBOX_ENCRYPTION_KEY", "PRIVATE_DATA_ENCRYPTION_KEY"):
        try:
            Fernet(values.get(key, "").encode())
        except (ValueError, TypeError):
            errors.append(f"{key}_invalid")
    if development and any(value and value in {development.get(k) for k in SECRET_KEYS} for value in secrets):
        errors.append("development_secret_reused")
    for key in ("EMAIL_FROM", "SUPPORT_EMAIL"):
        try:
            email = validate_email(parseaddr(values.get(key, ""))[1], check_deliverability=False)
            if email.domain in {"example.com", "example.org", "example.net"}:
                raise ValueError()
        except ValueError:
            errors.append(f"{key}_invalid")
    for key in ("POSTGRES_USER", "POSTGRES_DB"):
        if not re.fullmatch(r"[a-z][a-z0-9_]{0,62}", values.get(key, "")):
            errors.append(f"{key}_invalid")
    password = values.get("POSTGRES_PASSWORD", "")
    if not re.fullmatch(r"[A-Za-z0-9_-]{32,}", password):
        errors.append("POSTGRES_PASSWORD_requires_generated_URL_safe_secret")
    database = (
        f"postgresql+asyncpg://{values.get('POSTGRES_USER')}:{password}@db:5432/{values.get('POSTGRES_DB')}"
    )
    if values.get("DATABASE_URL") != database:
        errors.append("DATABASE_URL_must_use_private_compose_database")
    if values.get("TEST_DATABASE_URL") == database:
        errors.append("TEST_DATABASE_URL_must_be_separate")
    if not re.fullmatch(r"[A-Z0-9]{10}", values.get("APPLE_TEAM_ID", "")):
        errors.append("APPLE_TEAM_ID_invalid")
    bundle = values.get("IOS_BUNDLE_ID", "")
    if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+){2,}", bundle):
        errors.append("IOS_BUNDLE_ID_invalid")
    app_id = values.get("IOS_APPLICATION_IDENTIFIER", "")
    if not re.fullmatch(r"[A-Z0-9]{10}\." + re.escape(bundle), app_id):
        errors.append("IOS_APPLICATION_IDENTIFIER_must_match_signed_application")
    try:
        network = ipaddress.ip_network(values.get("PROXY_NETWORK_CIDR", ""))
        proxy = ipaddress.ip_address(values.get("PROXY_IPV4_ADDRESS", ""))
        if (
            network.version != 4
            or not network.is_private
            or proxy not in network
            or proxy in {network.network_address, network.broadcast_address, network.network_address + 1}
        ):
            raise ValueError()
    except ValueError:
        errors.append("proxy_private_network_invalid")
    if str(values.get("APNS_ENABLED", "")).lower() not in {"false", "true"}:
        errors.append("APNS_ENABLED_invalid")
    if str(values.get("APNS_ENABLED", "")).lower() == "true":
        for key in ("APNS_KEY_ID", "APNS_TEAM_ID", "APNS_PRIVATE_KEY_PATH", "APNS_TOPIC"):
            if not values.get(key):
                errors.append(f"missing:{key}")
        if values.get("APNS_ENVIRONMENT") not in {"production", "both"} or values.get("APNS_TOPIC") != bundle:
            errors.append("APNS_must_match_distribution_topic_and_environment")
    return errors


def validate_compose(model: dict, values: dict) -> list[str]:
    errors = []
    services = model.get("services", {})
    for name in ("db", "api", "worker", "migrate"):
        service = services.get(name, {})
        if not service:
            errors.append(f"compose_missing:{name}")
        if service.get("ports"):
            errors.append(f"compose_public_port_forbidden:{name}")
    for name in ("api", "worker", "migrate"):
        env = services.get(name, {}).get("environment", {})
        for key in (
            "APP_ENV",
            "EMAIL_PROVIDER",
            "DEV_SEED_ENABLED",
            "PUBLIC_WEB_URL",
            "API_PUBLIC_URL",
            *SECRET_KEYS[1:],
        ):
            if str(env.get(key)) != str(values.get(key)):
                errors.append(f"compose_environment_mismatch:{name}:{key}")
    proxy = services.get("proxy", {})
    if {str(port.get("target")) for port in proxy.get("ports", [])} != {"80", "443"}:
        errors.append("compose_proxy_ports_invalid")
    command = services.get("api", {}).get("command", [])
    if "--forwarded-allow-ips" not in command or command[
        command.index("--forwarded-allow-ips") + 1
    ] != values.get("PROXY_IPV4_ADDRESS"):
        errors.append("compose_proxy_trust_invalid")
    if not model.get("networks", {}).get("backend", {}).get("internal"):
        errors.append("compose_database_network_not_internal")
    if not services.get("worker", {}).get("healthcheck"):
        errors.append("compose_worker_healthcheck_missing")
    if "mailpit" in services and "dev" not in services["mailpit"].get("profiles", []):
        errors.append("compose_mailpit_not_dev_only")
    if str(values.get("APNS_ENABLED", "")).lower() == "true":
        key_path = values.get("APNS_PRIVATE_KEY_PATH", "")
        mounts = services.get("worker", {}).get("volumes", [])
        if not any(
            key_path.startswith(mount.get("target", "") + "/") or key_path == mount.get("target")
            for mount in mounts
            if mount.get("read_only")
        ):
            errors.append("compose_APNs_key_read_only_mount_missing")
    return errors


def command_environment(values: dict, path: Path) -> dict:
    environment = {key: value for key, value in os.environ.items() if key not in values}
    environment["NITI_ENV_FILE"] = str(path)
    return environment


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env.production.local")
    parser.add_argument(
        "--dns", action="store_true", help="Verify public DNS against the operator supplied server IP"
    )
    parser.add_argument("--expected-ip", action="append", default=[])
    parser.add_argument(
        "--live", action="store_true", help="Read HTTPS readiness, public pages and AASA after deployment"
    )
    parser.add_argument("--report", type=Path, default=ROOT / ".runtime/production-preflight.json")
    args = parser.parse_args()
    path = args.env_file.resolve()
    errors, verified = [], []
    if not path.is_file():
        errors.append("production_env_missing")
        values = {}
    else:
        if path.stat().st_mode & 0o077:
            errors.append("production_env_permissions_must_be_0600")
        values = {key: value or "" for key, value in dotenv_values(path, interpolate=False).items()}
        development = dict(dotenv_values(ROOT / ".env", interpolate=False)) if path != ROOT / ".env" else {}
        errors.extend(validate_values(values, development))
        for key in values:
            if key in os.environ and os.environ[key] != values[key]:
                errors.append(f"shell_override_conflicts:{key}")
        try:
            result = subprocess.run(
                [
                    "docker",
                    "compose",
                    "--project-name",
                    "findudu-production",
                    "--env-file",
                    str(path),
                    "-f",
                    str(ROOT / "compose.yaml"),
                    "-f",
                    str(ROOT / "compose.production.yaml"),
                    "--profile",
                    "deployment",
                    "config",
                    "--format",
                    "json",
                ],
                env=command_environment(values, path),
                capture_output=True,
                timeout=30,
                check=False,
            )
            if result.returncode:
                errors.append("compose_configuration_invalid")
            else:
                errors.extend(validate_compose(json.loads(result.stdout), values))
                verified.append("compose_configuration_inspected_without_starting_services")
        except (OSError, ValueError, subprocess.TimeoutExpired):
            errors.append("compose_configuration_unavailable")
    if not errors:
        # Validate the actual application guard in a child process. Discard exception
        # text because Pydantic errors may contain the rejected input values.
        env = {**command_environment(values, path), **values, "PYTHONPATH": str(ROOT / "backend")}
        check = subprocess.run(
            [sys.executable, "-c", "from app.core.config import settings"],
            env=env,
            cwd=ROOT,
            capture_output=True,
            timeout=15,
            check=False,
        )
        if check.returncode:
            errors.append("application_production_guard_failed")
        else:
            verified.append("independent_secrets_and_application_configuration")
    if args.dns or args.live:
        try:
            expected = {str(ipaddress.ip_address(value)) for value in args.expected_ip}
            if not expected or any(not ipaddress.ip_address(value).is_global for value in expected):
                raise ValueError()
            addresses = {
                row[4][0]
                for row in socket.getaddrinfo(values.get("PUBLIC_HOST", ""), 443, type=socket.SOCK_STREAM)
            }
            if addresses != expected:
                errors.append("DNS_does_not_match_expected_server_IPs")
            else:
                verified.append("DNS_matches_operator_supplied_IPs")
        except (ValueError, OSError):
            errors.append("DNS_or_expected_public_server_IP_unconfirmed")
    if args.live and not errors:
        try:
            with httpx.Client(
                base_url=values["API_PUBLIC_URL"], timeout=10, follow_redirects=False
            ) as client:
                ready = client.get("/health/ready")
                if ready.status_code != 200 or ready.json().get("status") != "ready":
                    errors.append("HTTPS_API_not_ready")
                for route in ("/terms", "/privacy", "/support"):
                    response = client.get(route)
                    if (
                        response.status_code != 200
                        or values["SUPPORT_EMAIL"] not in response.text
                        or values["LEGAL_OPERATOR_NAME"] not in response.text
                    ):
                        errors.append("public_legal_or_support_page_incomplete:" + route)
                aasa = client.get("/.well-known/apple-app-site-association")
                if aasa.status_code != 200 or values["IOS_APPLICATION_IDENTIFIER"] not in aasa.text:
                    errors.append("AASA_signed_application_identifier_missing")
            if not errors:
                verified.append("HTTPS_readiness_legal_support_and_AASA")
        except (httpx.HTTPError, ValueError):
            errors.append("HTTPS_live_verification_failed")
    unverified = [
        "real_email_OTP_delivery",
        "DNS_provider_access",
        "server_operator_access",
        "off_host_backups_and_deletion_journal_replication",
        "physical_iPhone_and_TestFlight",
    ]
    if not (args.dns or args.live):
        unverified.append("DNS_target_server")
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
    for error in report["errors"]:
        print("BLOCKED " + error)
    for item in verified:
        print("PASS " + item)
    for item in unverified:
        print("UNVERIFIED " + item)
    print(
        "Preflight blocked."
        if errors
        else "Requested checks passed. External release gates above remain unverified."
    )
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
