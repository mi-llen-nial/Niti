"""Operator actions; these never create an authentication bypass."""

import argparse
import asyncio
import json
from pathlib import Path
from uuid import UUID, uuid4

from sqlalchemy import select

from app.core.security import token_hash
from app.db.base import utcnow
from app.db.session import SessionLocal
from app.modules.auth.models import OutboxJob, User
from app.modules.auth.service import revoke_sessions
from app.modules.product.services import lock_domain
from .deletion import purge_account
from .models import AuditEntry, DeletionJob


async def promote(email, role):
    async with SessionLocal() as db:
        await lock_domain(db)
        user = await db.scalar(select(User).where(User.email == email.strip().casefold()))
        if not user or user.status != "active":
            raise SystemExit("Active verified account not found. Sign in using the actual email code first.")
        user.role = role
        db.add(
            AuditEntry(actor_id=None, action=f"operator_role_{role}", target_type="user", target_id=user.id)
        )
        await revoke_sessions(db, user.id)
        await db.commit()
    print("Role updated. The account must sign in again.")


async def retry_job(job_id):
    async with SessionLocal() as db:
        row = await db.get(OutboxJob, UUID(job_id), with_for_update=True)
        if not row or row.state != "failed":
            raise SystemExit("Only an existing failed job can be retried.")
        if row.kind == "email_otp":
            raise SystemExit("Request a new email code; an expired or cleaned OTP cannot be replayed.")
        row.state = "pending"
        row.next_attempt_at = utcnow()
        row.attempts = 0
        row.last_error_code = None
        await db.commit()
    print("Job queued.")


async def replay_deletions(path):
    entries = {
        UUID(json.loads(line)["user_id"]) for line in Path(path).read_text().splitlines() if line.strip()
    }
    count = 0
    for uid in entries:
        async with SessionLocal() as db:
            await lock_domain(db)
            user = await db.get(User, uid)
            if not user or user.status == "deleted":
                continue
            job = await db.scalar(select(DeletionJob).where(DeletionJob.user_id == uid))
            if not job:
                job = DeletionJob(
                    id=uuid4(),
                    user_id=uid,
                    receipt_hash=token_hash(str(uuid4())),
                    requested_at=utcnow(),
                    status="pending",
                )
                db.add(job)
                await db.flush()
            # Completed status in an old snapshot does not bypass an explicit erase replay.
            job.status = "pending"
            await purge_account(db, job)
            await db.commit()
            count += 1
    print(f"Replayed deletions: {count}. Keep the API closed until this succeeds.")


def main():
    parser = argparse.ArgumentParser(description="Niti operator commands")
    commands = parser.add_subparsers(dest="command", required=True)
    role = commands.add_parser("role")
    role.add_argument("email")
    role.add_argument("--role", choices=("user", "moderator", "admin"), default="admin")
    retry = commands.add_parser("retry-job")
    retry.add_argument("job_id")
    replay = commands.add_parser("replay-deletions")
    replay.add_argument("journal")
    args = parser.parse_args()
    if args.command == "role":
        asyncio.run(promote(args.email, args.role))
    elif args.command == "retry-job":
        asyncio.run(retry_job(args.job_id))
    else:
        asyncio.run(replay_deletions(args.journal))


if __name__ == "__main__":
    main()
