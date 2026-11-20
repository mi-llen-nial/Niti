"""Exit unsuccessfully when the worker heartbeat is missing or stale; never print DB errors."""

import asyncio
from datetime import timedelta
from sqlalchemy import select
from app.db.base import utcnow
from app.db.session import SessionLocal, engine
from app.modules.auth.models import WorkerHeartbeat


async def healthy() -> bool:
    try:
        async with SessionLocal() as db:
            last_seen = await db.scalar(
                select(WorkerHeartbeat.last_seen_at).where(WorkerHeartbeat.name == "default")
            )
            return last_seen is not None and last_seen > utcnow() - timedelta(seconds=120)
    except Exception:
        return False
    finally:
        await engine.dispose()


if __name__ == "__main__":
    raise SystemExit(0 if asyncio.run(healthy()) else 1)
