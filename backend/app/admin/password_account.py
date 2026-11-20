"""Create one ordinary password-enabled account; never seed or grant staff privileges.

Example from backend/: python -m app.admin.password_account --email ADDRESS
--username NAME --city-id UUID --district-id UUID --password-stdin
The account completes the normal age/terms onboarding after signing in.
No password or session token is accepted as a command argument or printed.
"""

import argparse
import asyncio
import json
import os
import stat
import sys
from pathlib import Path
from uuid import UUID, uuid4

from sqlalchemy import select
from sqlalchemy.exc import SQLAlchemyError

from app.core.security import password_hash_async
from app.db.session import SessionLocal
from app.modules.auth.models import City, District, User
from app.modules.auth.schemas import EmailRequest, valid_username
from app.modules.auth.service import lock_subject
from app.admin.models import AuditEntry


async def create_account(db, *, email, username, city_id, district_id, password):
    address = str(EmailRequest(email=email).email)
    username = valid_username(username)
    await lock_subject(db, "user_email:" + address)
    await lock_subject(db, "username:" + username)
    if await db.scalar(select(User.id).where(User.email == address)):
        raise ValueError("Account already exists; this command never overwrites credentials")
    if await db.scalar(select(User.id).where(User.username == username)):
        raise ValueError("Username is already used")
    city, district = await db.get(City, city_id), await db.get(District, district_id)
    if not city or not city.active or not district or district.city_id != city_id:
        raise ValueError("Choose an active city and one of its districts")
    digest = await password_hash_async(password)
    user = User(
        id=uuid4(),
        email=address,
        username=username,
        city_id=city_id,
        district_id=district_id,
        password_hash=digest,
        status="active",
        role="user",
        is_test=False,
    )
    db.add(user)
    await db.flush()
    db.add(
        AuditEntry(
            actor_id=None, action="operator_create_password_user", target_type="user", target_id=user.id
        )
    )
    return user


def read_password(path):
    if path is None:
        if sys.stdin.isatty():
            raise ValueError("Use redirected stdin or a private password file")
        value = sys.stdin.read(1025)
    else:
        # No symlink, shared permissions, or unbounded read of a mistakenly chosen file.
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "r") as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) & 0o077:
                raise ValueError("Password file must be a regular owner-only file (0600)")
            value = handle.read(1025)
    value = value.removesuffix("\n").removesuffix("\r")
    if "\n" in value or "\r" in value or not 15 <= len(value) <= 128:
        raise ValueError("Password must be one line of 15 to 128 characters")
    return value


async def run(args, password):
    async with SessionLocal() as db:
        user = await create_account(
            db,
            email=args.email,
            username=args.username,
            city_id=args.city_id,
            district_id=args.district_id,
            password=password,
        )
        await db.commit()
    print(json.dumps({"created": True, "user_id": str(user.id), "role": "user", "onboarding_required": True}))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--email", required=True)
    parser.add_argument("--username", required=True)
    parser.add_argument("--city-id", type=UUID, required=True)
    parser.add_argument("--district-id", type=UUID, required=True)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--password-stdin", action="store_true")
    source.add_argument("--password-file", type=Path)
    args = parser.parse_args()
    try:
        asyncio.run(run(args, read_password(args.password_file)))
    except (OSError, ValueError, SQLAlchemyError):
        # Validation libraries and DB exceptions must not print private inputs.
        raise SystemExit(
            "Account not created: check input, uniqueness, geography and private password file"
        ) from None


if __name__ == "__main__":
    main()
