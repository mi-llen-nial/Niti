import asyncio
import logging
from datetime import timedelta
from uuid import uuid4
from sqlalchemy import and_, delete, or_, select, update
from sqlalchemy.dialects.postgresql import insert
from app.core.config import settings
from app.core.security import decrypt_payload
from app.db.base import utcnow
from app.db.session import SessionLocal
from app.integrations.email import DeliveryError, send_otp
from app.modules.auth.models import (
    AuthChallenge,
    AuthIdempotency,
    OutboxJob,
    RateLimitBucket,
    ReauthProof,
    WorkerHeartbeat,
)

logger = logging.getLogger("findudu.worker")


async def claim_job():
    now = utcnow()
    async with SessionLocal() as db:
        async with db.begin():
            job = await db.scalar(
                select(OutboxJob)
                .where(
                    OutboxJob.next_attempt_at <= now,
                    or_(
                        OutboxJob.state == "pending",
                        and_(OutboxJob.state == "running", OutboxJob.lease_until < now),
                    ),
                )
                .order_by(OutboxJob.next_attempt_at, OutboxJob.created_at)
                .with_for_update(skip_locked=True)
                .limit(1)
            )
            if job is None:
                return None
            job.state = "running"
            job.lease_owner = uuid4()
            job.lease_version += 1
            job.lease_until = now + timedelta(seconds=settings.worker_lease_seconds)
            job.attempts += 1
        return job


def fence(job):
    return (
        OutboxJob.id == job.id,
        OutboxJob.lease_owner == job.lease_owner,
        OutboxJob.lease_version == job.lease_version,
        OutboxJob.state == "running",
        OutboxJob.lease_until > utcnow(),
    )


async def process_email(job):
    async with SessionLocal() as db:
        current = await db.scalar(select(OutboxJob).where(*fence(job)))
        challenge = await db.get(AuthChallenge, job.reference_id)
        if current is None:
            return
        active = (
            challenge is not None
            and challenge.status == "pending"
            and challenge.expires_at > utcnow()
            and current.payload_cipher
        )
        if not active:
            await db.execute(
                update(OutboxJob)
                .where(*fence(job))
                .values(state="cancelled", payload_cipher=None, finished_at=utcnow())
            )
            if challenge and challenge.expires_at <= utcnow() and challenge.status == "pending":
                challenge.status = "expired"
                challenge.terminal_at = utcnow()
                challenge.code_hmac = None
                challenge.delivery_state = "expired"
            await db.commit()
            return
        payload = decrypt_payload(current.payload_cipher)
    # External delivery does not hold a database transaction or row lock.
    await send_otp(
        payload["email"],
        payload["code"],
        job.dedupe_key,
        purpose=payload.get("purpose", "login"),
        message=payload.get("message"),
    )
    async with SessionLocal() as db:
        result = await db.execute(
            update(OutboxJob)
            .where(*fence(job))
            .values(state="succeeded", payload_cipher=None, finished_at=utcnow(), lease_until=None)
        )
        if result.rowcount:
            await db.execute(
                update(AuthChallenge)
                .where(AuthChallenge.id == job.reference_id)
                .values(delivery_state="sent")
            )
        await db.commit()


async def process_push_job(job):
    from app.integrations.apns import process_push

    async with SessionLocal() as db:
        current = await db.scalar(select(OutboxJob).where(*fence(job)))
        if current is None:
            return
    await process_push(current)
    async with SessionLocal() as db:
        await db.execute(
            update(OutboxJob)
            .where(*fence(job))
            .values(state="succeeded", payload_cipher=None, finished_at=utcnow(), lease_until=None)
        )
        await db.commit()


async def process_domain(job):
    from app.jobs.extensions import handle_job

    async with SessionLocal() as db:
        async with db.begin():
            current = await db.scalar(select(OutboxJob).where(*fence(job)).with_for_update())
            if current is None:
                return
            await handle_job(db, current)
            if current.lease_until <= utcnow():
                raise DeliveryError("lease_expired")
            current.state = "succeeded"
            current.finished_at = utcnow()
            current.payload_cipher = None
            current.lease_until = None


async def fail_job(job, error: Exception):
    now = utcnow()
    code = error.code if isinstance(error, DeliveryError) else type(error).__name__
    retryable = error.retryable if isinstance(error, DeliveryError) else True
    async with SessionLocal() as db:
        current = await db.scalar(select(OutboxJob).where(*fence(job)).with_for_update())
        if current is None:
            return
        challenge = await db.get(AuthChallenge, job.reference_id) if job.kind == "email_otp" else None
        next_try = now + timedelta(seconds=min(2**job.attempts, 120))
        exhausted = not retryable or job.attempts >= settings.worker_max_attempts
        if job.kind == "email_otp" and (
            challenge is None or challenge.status != "pending" or challenge.expires_at <= next_try
        ):
            exhausted = True
        current.last_error_code = code[:80]
        current.lease_until = None
        if exhausted:
            current.state = "failed"
            current.payload_cipher = None
            current.finished_at = now
            if challenge:
                challenge.delivery_state = "failed"
        else:
            current.state = "pending"
            current.next_attempt_at = next_try
        await db.commit()
    logger.warning("job_failed kind=%s error_code=%s", job.kind, code)


async def cleanup_auth():
    now = utcnow()
    async with SessionLocal() as db:
        await db.execute(delete(AuthIdempotency).where(AuthIdempotency.expires_at <= now))
        await db.execute(delete(RateLimitBucket).where(RateLimitBucket.expires_at <= now))
        await db.execute(delete(ReauthProof).where(ReauthProof.expires_at <= now))
        # The UPDATE rechecks the pending state after waiting on any concurrent
        # verification. Only jobs for challenges actually expired here are cancelled.
        expired = (
            update(AuthChallenge)
            .where(AuthChallenge.expires_at <= now, AuthChallenge.status == "pending")
            .values(status="expired", terminal_at=now, code_hmac=None, delivery_state="expired")
            .returning(AuthChallenge.id)
            .cte("expired_challenges")
        )
        await db.execute(
            update(OutboxJob)
            .where(OutboxJob.kind == "email_otp", OutboxJob.reference_id.in_(select(expired.c.id)))
            .values(payload_cipher=None, state="cancelled")
            .execution_options(synchronize_session=False)
        )
        await db.execute(
            update(AuthChallenge)
            .where(
                AuthChallenge.terminal_at <= now - timedelta(days=1),
                or_(AuthChallenge.email.is_not(None), AuthChallenge.code_hmac.is_not(None)),
            )
            .values(email=None, code_hmac=None)
        )
        heartbeat = insert(WorkerHeartbeat).values(name="default", last_seen_at=now)
        await db.execute(heartbeat.on_conflict_do_update(index_elements=["name"], set_={"last_seen_at": now}))
        from app.jobs.extensions import schedule_maintenance

        await schedule_maintenance(db)
        await db.commit()


async def run_once() -> bool:
    job = await claim_job()
    if job is None:
        return False
    try:
        if job.kind == "email_otp":
            await process_email(job)
        elif job.kind == "push":
            await process_push_job(job)
        else:
            await process_domain(job)
    except Exception as error:
        await fail_job(job, error)
    return True


async def main():
    logging.basicConfig(level=logging.INFO)
    # HTTP clients would otherwise log APNs device tokens embedded in request URLs.
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)
    ticks = 0
    while True:
        try:
            if ticks % 30 == 0:
                await cleanup_auth()
            worked = await run_once()
            ticks += 1
            if not worked:
                await asyncio.sleep(settings.worker_poll_seconds)
        except (KeyboardInterrupt, asyncio.CancelledError):
            raise
        except Exception as error:
            logger.error("worker_cycle_failed error_code=%s", type(error).__name__)
            await asyncio.sleep(5)


if __name__ == "__main__":
    asyncio.run(main())
