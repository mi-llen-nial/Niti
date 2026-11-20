#!/usr/bin/env python3
"""Reject device loopback URLs and invalid distribution settings before compiling."""

from __future__ import annotations

import ipaddress
import os
import re
import sys
from urllib.parse import urlsplit


def public_https(value: str, label: str) -> str:
    try:
        url = urlsplit(value)
        host = url.hostname or ""
        if (
            url.scheme != "https"
            or not host
            or url.username
            or url.password
            or url.query
            or url.fragment
        ):
            raise ValueError()
        if host in {"localhost", "example.com", "example.org", "example.net"} or any(
            host.endswith(suffix)
            for suffix in (".invalid", ".test", ".localhost", ".local", ".example.com")
        ):
            raise ValueError()
        try:
            address = ipaddress.ip_address(host)
        except ValueError:
            if "." not in host:
                raise ValueError()
        else:
            if not address.is_global:
                raise ValueError()
        _ = url.port
    except (ValueError, TypeError):
        raise ValueError(
            f"{label}: нужен реальный публичный HTTPS-адрес без credentials/query/fragment"
        )
    return value.rstrip("/")


def validate_settings(settings: dict[str, str]) -> dict[str, str]:
    errors = []
    team = settings.get("DEVELOPMENT_TEAM", "")
    bundle = settings.get("PRODUCT_BUNDLE_IDENTIFIER", "")
    version = settings.get("MARKETING_VERSION", "")
    build = settings.get("CURRENT_PROJECT_VERSION", "")
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        errors.append("DEVELOPMENT_TEAM: укажите выбранную Apple Developer team явно")
    if not re.fullmatch(
        r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+){2,}", bundle
    ) or bundle.startswith("com.example."):
        errors.append("PRODUCT_BUNDLE_IDENTIFIER: нужен зарегистрированный Bundle ID")
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", version):
        errors.append("MARKETING_VERSION: используйте числовую версию, например 1.0.0")
    if not re.fullmatch(r"[1-9]\d*", build):
        errors.append("CURRENT_PROJECT_VERSION: нужен положительный номер сборки")
    for key in ("API_BASE_URL", "PUBLIC_WEB_URL"):
        try:
            public_https(settings.get(key, ""), key)
        except ValueError as error:
            errors.append(str(error))
    if (
        settings.get("APNS_ENABLED") == "YES"
        and settings.get("APNS_ENVIRONMENT") != "production"
    ):
        errors.append("TestFlight APNs требует APNS_ENVIRONMENT=production")
    if "DEBUG" in settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split():
        errors.append("Release не должен включать DEBUG compilation condition")
    if errors:
        raise ValueError("\n".join(errors))
    return {
        "team_id": team,
        "bundle_id": bundle,
        "version": version,
        "build": build,
        "api_base_url": settings["API_BASE_URL"],
        "public_web_url": settings["PUBLIC_WEB_URL"],
        "apns_enabled": settings.get("APNS_ENABLED", "NO"),
    }


def main() -> int:
    if (
        os.environ.get("CONFIGURATION") == "Debug"
        and os.environ.get("PLATFORM_NAME") == "iphoneos"
    ):
        # Loopback on an iPhone cannot reach the API running on the developer's Mac.
        for key in ("API_BASE_URL", "PUBLIC_WEB_URL"):
            host = (urlsplit(os.environ.get(key, "")).hostname or "").rstrip(".").lower()
            try:
                loopback = ipaddress.ip_address(host).is_loopback
            except ValueError:
                loopback = host == "localhost" or host.endswith(".localhost")
            if loopback:
                print(
                    f"error: {key}: loopback указывает на сам iPhone. "
                    "Настройте DebugDevice.local.xcconfig по образцу DebugDevice.xcconfig.example.",
                    file=sys.stderr,
                )
                return 1
    # Ordinary simulator/device builds remain possible with development settings.
    if os.environ.get("ACTION") != "install" or os.environ.get("CONFIGURATION") not in {
        "Release",
        "Staging",
    }:
        return 0
    if (os.environ.get("NITI_UNSIGNED_VALIDATION") or os.environ.get("FINDUDU_UNSIGNED_VALIDATION")) == "YES":
        if os.environ.get("CODE_SIGNING_ALLOWED") != "NO":
            print(
                "error: unsigned validation bypass is only allowed with CODE_SIGNING_ALLOWED=NO",
                file=sys.stderr,
            )
            return 1
        print(
            "Niti: unsigned device validation only; this archive cannot be uploaded."
        )
        return 0
    try:
        report = validate_settings(dict(os.environ))
    except ValueError as error:
        for line in str(error).splitlines():
            print("error: " + line, file=sys.stderr)
        return 1
    print(
        f"Niti release configuration: {report['bundle_id']} {report['version']} ({report['build']}), team {report['team_id']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
