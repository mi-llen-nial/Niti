#!/usr/bin/env python3
"""Create independent production secrets once; external account values remain empty."""

import argparse
import base64
import os
from pathlib import Path
import re
import secrets

ROOT = Path(__file__).resolve().parents[1]


def initialize(target: Path, host: str, preview: bool = False) -> None:
    if not re.fullmatch(r"(?=.{4,253}$)[a-z0-9]+(?:[.-][a-z0-9]+)+", host):
        raise ValueError("Use a DNS hostname without scheme, path or credentials")
    if target.exists():
        raise FileExistsError("Existing configuration is kept unchanged")
    password = secrets.token_urlsafe(48)
    values = {
        "POSTGRES_PASSWORD": password,
        "DATABASE_URL": f"postgresql+asyncpg://findudu:{password}@db:5432/findudu",
        "TEST_DATABASE_URL": f"postgresql+asyncpg://findudu:{password}@db:5432/findudu_test",
        "JWT_SIGNING_KEY": secrets.token_urlsafe(64),
        "OTP_PEPPER": secrets.token_urlsafe(48),
        "ANSWER_PEPPER": secrets.token_urlsafe(48),
        "OUTBOX_ENCRYPTION_KEY": base64.urlsafe_b64encode(os.urandom(32)).decode(),
        "PRIVATE_DATA_ENCRYPTION_KEY": base64.urlsafe_b64encode(os.urandom(32)).decode(),
        "PUBLIC_HOST": host,
        "PUBLIC_WEB_URL": f"https://{host}",
        "API_PUBLIC_URL": f"https://{host}",
    }
    if preview:
        for key in (
            "POSTGRES_PASSWORD",
            "DATABASE_URL",
            "TEST_DATABASE_URL",
            "PUBLIC_HOST",
            "PUBLIC_WEB_URL",
            "API_PUBLIC_URL",
        ):
            values.pop(key, None)
    lines = []
    template = "free-preview.env.example" if preview else "production.env.example"
    for line in (ROOT / "infra" / template).read_text().splitlines():
        key = line.partition("=")[0]
        lines.append(f"{key}={values[key]}" if key in values else line)
    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as stream:
        stream.write("\n".join(lines) + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", type=Path)
    parser.add_argument(
        "--preview", action="store_true", help="Prepare independent secrets for free staging instead"
    )
    parser.add_argument("--host", default="findudu.metrix.com.ai")
    args = parser.parse_args()
    try:
        target = args.env_file or ROOT / (".env.preview.local" if args.preview else ".env.production.local")
        initialize(target, args.host, args.preview)
    except (ValueError, OSError) as error:
        print(f"Configuration not created: {type(error).__name__}. Existing files are unchanged.")
        return 1
    label = "free preview" if args.preview else "production"
    print(f"Created independent {label} configuration (0600). No secret values were printed.")
    print("Hosting, databases, email delivery, legal contacts and Apple identifiers remain unconfirmed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
