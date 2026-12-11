from sqlalchemy.dialects.postgresql import insert

from app.admin.deletion import purge_account
from app.admin.models import DeletionJob
from app.admin.service import cleanup_moderation
from app.db.base import utcnow
from app.modules.auth.models import OutboxJob
from app.modules.product.maintenance import run_maintenance


async def schedule_maintenance(db):
    now = utcnow()
    bucket = int(now.timestamp()) // 300
    await db.execute(
        insert(OutboxJob)
        .values(
            dedupe_key=f"domain-maintenance/{bucket}",
            kind="domain_maintenance",
            state="pending",
            attempts=0,
            next_attempt_at=now,
            lease_version=0,
            created_at=now,
        )
        .on_conflict_do_nothing(index_elements=["dedupe_key"])
    )


async def handle_job(db, job):
    if job.kind == "delete_account":
        deletion = await db.get(DeletionJob, job.reference_id)
        if deletion:
            await purge_account(db, deletion)
    elif job.kind == "announcement_push":
        from app.integrations.apns import queue_push

        await queue_push(db, job.user_id, job.reference_id)
    elif job.kind == "domain_maintenance":
        await run_maintenance(db)
        await cleanup_moderation(db)
    else:
        raise ValueError("unknown_job_kind")
