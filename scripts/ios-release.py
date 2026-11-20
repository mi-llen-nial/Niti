#!/usr/bin/env python3
"""Build, inspect, export and explicitly upload Niti using the selected Apple team.

Only Xcode reads an optional ASC private key. This script never opens its contents.
No provisioning changes or uploads happen during check/unsigned-archive/validate.
"""

from __future__ import annotations

import argparse
import json
import plistlib
import subprocess
import sys
import tempfile
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.error import URLError
from urllib.request import Request, urlopen

from ios_release_guard import validate_settings

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "ios/Niti.xcodeproj"
DEFAULT_CONFIG = ROOT / "ios/Niti/Configuration/Distribution.local.xcconfig"
OUTPUT = ROOT / ".runtime/ios-distribution"


def run(command, capture=False):
    result = subprocess.run(
        [str(arg) for arg in command],
        cwd=ROOT,
        text=True,
        capture_output=capture,
        check=False,
    )
    if result.returncode:
        if capture:
            print(result.stderr, file=sys.stderr)
        raise RuntimeError(f"{command[0]} завершился с кодом {result.returncode}")
    return result.stdout if capture else ""


def base_command(config=None):
    args = [
        "xcodebuild",
        "-project",
        PROJECT,
        "-scheme",
        "Niti",
        "-configuration",
        "Release",
        "-destination",
        "generic/platform=iOS",
        "-derivedDataPath",
        OUTPUT / "DerivedData",
    ]
    if config:
        if not config.is_file():
            raise ValueError(
                f"Нет конфигурации {config}; заполните Distribution.xcconfig.example"
            )
        args += ["-xcconfig", config.resolve()]
    return args


def selected_settings(config):
    rows = json.loads(
        run(base_command(config) + ["-showBuildSettings", "-json"], capture=True)
    )
    settings = next(
        row["buildSettings"] for row in rows if row.get("target") == "Niti"
    )
    return settings, validate_settings(settings)


def network_check(report):
    urls = [report["api_base_url"].rstrip("/") + "/health/ready"]
    urls += [
        report["public_web_url"].rstrip("/") + path
        for path in ("/terms", "/privacy", "/support")
    ]
    for url in urls:
        request = Request(url, headers={"User-Agent": "Niti-release-check/1"})
        try:
            with urlopen(request, timeout=120) as response:
                if response.status != 200 or not response.url.startswith("https://"):
                    raise ValueError(f"Endpoint недоступен по HTTPS: {url}")
                if url.endswith("/health/ready"):
                    status = json.load(response)
                    if status.get("status") != "ready":
                        raise ValueError(f"Backend не готов: {url}")
        except (URLError, TimeoutError) as error:
            raise ValueError(f"Endpoint не прошел проверку: {url}: {error}")
        print("HTTPS OK:", url)


def auth_arguments(args):
    values = (args.key_path, args.key_id, args.issuer_id)
    if any(values) and not all(values):
        raise ValueError(
            "ASC auth требует одновременно --key-path, --key-id и --issuer-id"
        )
    options = []
    if args.allow_provisioning_updates:
        options.append("-allowProvisioningUpdates")
    if all(values):
        if not args.key_path.is_file():
            raise ValueError("Указанный ASC private-key файл не существует")
        options += [
            "-authenticationKeyPath",
            args.key_path.resolve(),
            "-authenticationKeyID",
            args.key_id,
            "-authenticationKeyIssuerID",
            args.issuer_id,
        ]
    return options


def inspect_app(app, expected=None, require_signed=True):
    with (app / "Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if "iPhoneOS" not in info.get("CFBundleSupportedPlatforms", []):
        raise ValueError("Архив должен содержать device build iPhoneOS, не Simulator")
    if info.get("NSAppTransportSecurity"):
        raise ValueError("В Release обнаружены ATS-исключения")
    if info.get("ITSAppUsesNonExemptEncryption") is not False:
        raise ValueError("Не задана проверенная декларация export compliance")
    if not (app / "PrivacyInfo.xcprivacy").is_file():
        raise ValueError("В собранном приложении нет PrivacyInfo.xcprivacy")
    if (
        not info.get("CFBundleIcons", {})
        .get("CFBundlePrimaryIcon", {})
        .get("CFBundleIconName")
    ):
        raise ValueError("В приложении не обнаружен AppIcon")
    report = {
        "bundle_id": info.get("CFBundleIdentifier"),
        "version": info.get("CFBundleShortVersionString"),
        "build": info.get("CFBundleVersion"),
        "api_base_url": info.get("API_BASE_URL"),
        "public_web_url": info.get("PUBLIC_WEB_URL"),
        "signed": require_signed,
    }
    if expected:
        for key in ("bundle_id", "version", "build", "api_base_url", "public_web_url"):
            if str(report.get(key, "")).rstrip("/") != str(expected[key]).rstrip("/"):
                raise ValueError(f"Архив не совпадает с выбранной конфигурацией: {key}")
    executable = app / info["CFBundleExecutable"]
    archs = run(["lipo", "-archs", executable], capture=True).strip()
    if "arm64" not in archs.split():
        raise ValueError("Device executable не содержит arm64")
    report["architectures"] = archs
    if require_signed:
        run(["codesign", "--verify", "--deep", "--strict", app])
        signature = subprocess.run(
            ["codesign", "-d", "--verbose=4", str(app)],
            text=True,
            capture_output=True,
            check=True,
        )
        team = next(
            (
                line.split("=", 1)[1]
                for line in signature.stderr.splitlines()
                if line.startswith("TeamIdentifier=")
            ),
            "",
        )
        if not expected or team != expected["team_id"]:
            raise ValueError("Team подписи архива не совпадает с явно выбранной team")
        report["team_id"] = team
        if not (app / "embedded.mobileprovision").is_file():
            raise ValueError("В подписанном приложении нет provisioning profile")
    return report


def inspect_archive(archive, expected=None, require_signed=True):
    info_file = archive / "Info.plist"
    if not info_file.is_file():
        raise ValueError(f"Нет xcarchive: {archive}")
    with info_file.open("rb") as handle:
        info = plistlib.load(handle)
    relative = info.get("ApplicationProperties", {}).get("ApplicationPath")
    if not relative:
        raise ValueError("xcarchive не содержит iOS application product")
    return inspect_app(archive / "Products" / relative, expected, require_signed)


def export_options(report, destination):
    with (ROOT / "ios/Niti/Configuration/ExportOptions.plist.example").open(
        "rb"
    ) as handle:
        options = plistlib.load(handle)
    options.update(
        teamID=report["team_id"],
        destination=destination,
        distributionBundleIdentifier=report["bundle_id"],
    )
    return options


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "action",
        choices=[
            "check",
            "unsigned-archive",
            "archive",
            "validate",
            "export",
            "upload",
        ],
    )
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    parser.add_argument(
        "--archive",
        type=Path,
        help="xcarchive path; defaults to .runtime/ios-distribution",
    )
    parser.add_argument("--output", type=Path, default=OUTPUT / "export")
    parser.add_argument(
        "--online", action="store_true", help="Also check HTTPS/backend during check"
    )
    parser.add_argument(
        "--allow-provisioning-updates",
        action="store_true",
        help="Explicitly allow Xcode to create/update Apple App IDs/profiles/certificates",
    )
    parser.add_argument(
        "--key-path",
        type=Path,
        help="Optional ASC key path; contents are only read by Xcode",
    )
    parser.add_argument("--key-id")
    parser.add_argument("--issuer-id")
    args = parser.parse_args()
    unsigned = args.action == "unsigned-archive"
    archive = (
        args.archive
        or OUTPUT / ("Niti-unsigned.xcarchive" if unsigned else "Niti.xcarchive")
    ).resolve()
    if unsigned:
        if args.allow_provisioning_updates or any(
            (args.key_path, args.key_id, args.issuer_id)
        ):
            raise ValueError(
                "unsigned-archive не использует Apple credentials/provisioning"
            )
        if archive.exists():
            raise ValueError(
                "Архив уже существует; выберите новый --archive, существующий не перезаписывается"
            )
        run(
            base_command()
            + [
                "archive",
                "-archivePath",
                archive,
                "CODE_SIGNING_ALLOWED=NO",
                "NITI_UNSIGNED_VALIDATION=YES",
            ]
        )
        result = inspect_archive(archive, require_signed=False)
        result["uploadable"] = False
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return
    _, report = selected_settings(args.config)
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if args.online or args.action in {"archive", "upload"}:
        network_check(report)
    if args.action == "check":
        return
    if args.action == "archive":
        if archive.exists():
            raise ValueError("Архив уже существует; выберите новый --archive")
        run(
            base_command(args.config)
            + ["archive", "-archivePath", archive]
            + auth_arguments(args)
        )
    result = inspect_archive(archive, report)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if args.action in {"archive", "validate"}:
        print(
            "Local archive validation passed. App Store server validation/processing is not yet verified."
        )
        return
    destination = "upload" if args.action == "upload" else "export"
    if (
        destination == "export"
        and args.output.exists()
        and list(args.output.glob("*.ipa"))
    ):
        raise ValueError("Каталог уже содержит IPA; выберите новый --output")
    args.output.mkdir(parents=True, exist_ok=True)
    options_path = args.output / (
        "UploadOptions.plist" if destination == "upload" else "ExportOptions.plist"
    )
    options_path.write_bytes(plistlib.dumps(export_options(report, destination)))
    run(
        [
            "xcodebuild",
            "-exportArchive",
            "-archivePath",
            archive,
            "-exportPath",
            args.output.resolve(),
            "-exportOptionsPlist",
            options_path.resolve(),
        ]
        + auth_arguments(args)
    )
    if destination == "export":
        packages = list(args.output.glob("*.ipa"))
        if len(packages) != 1:
            raise ValueError(
                "Ожидался один экспортированный IPA; используйте отдельный --output"
            )
        with tempfile.TemporaryDirectory(prefix="niti-export-") as temp:
            with zipfile.ZipFile(packages[0]) as package:
                package.extractall(temp)
            apps = list((Path(temp) / "Payload").glob("*.app"))
            if len(apps) != 1:
                raise ValueError("IPA должен содержать одно основное приложение")
            inspect_app(apps[0], report)
            profile_data = subprocess.run(
                [
                    "security",
                    "cms",
                    "-D",
                    "-i",
                    str(apps[0] / "embedded.mobileprovision"),
                ],
                capture_output=True,
                check=True,
            ).stdout
            profile = plistlib.loads(profile_data)
            if (
                profile.get("Entitlements", {}).get("get-task-allow") is not False
                or profile.get("ProvisionedDevices")
                or profile.get("ProvisionsAllDevices")
            ):
                raise ValueError("IPA подписан не App Store distribution profile")
            if profile.get("TeamIdentifier") != [report["team_id"]]:
                raise ValueError("Team профиля IPA не совпадает с выбранной team")
            identifier = profile.get("Entitlements", {}).get(
                "application-identifier", ""
            )
            if not identifier.endswith("." + report["bundle_id"]):
                raise ValueError("App ID профиля IPA не совпадает с Bundle ID")
            expiry = profile.get("ExpirationDate")
            if not expiry or expiry <= datetime.now(timezone.utc).replace(tzinfo=None):  # noqa: UP017 -- supports macOS system Python 3.9
                raise ValueError("Distribution provisioning profile истек")
        print("Distribution IPA validated locally:", packages[0])
    else:
        print(
            "Xcode upload completed. Confirm processing and TestFlight availability in App Store Connect."
        )


if __name__ == "__main__":
    try:
        main()
    except (
        ValueError,
        RuntimeError,
        OSError,
        subprocess.CalledProcessError,
        StopIteration,
    ) as error:
        print("Release check failed:", error, file=sys.stderr)
        raise SystemExit(1)
