"""Independent durable tombstones for hosts without persistent disks.

This table lives in a second database project, never in Base or a primary DB migration.
"""

import argparse
import asyncio
from functools import lru_cache
import json
import os
from pathlib import Path
import tempfile
from sqlalchemy import Column, DateTime, MetaData, Table, Uuid, select, text
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import create_async_engine
from app.core.config import settings
from app.db.connection import connection_options

metadata = MetaData()
tombstones = Table(
    "findudu_deletion_journal",
    metadata,
    Column("user_id", Uuid, primary_key=True),
    Column("job_id", Uuid, nullable=False),
    Column("requested_at", DateTime(timezone=True), nullable=False),
)


@lru_cache
def journal_engine():
    url, options = connection_options(settings.deletion_journal_database_url)
    return create_async_engine(url, connect_args=options, pool_size=1, max_overflow=1, pool_pre_ping=True)


async def initialize():
    async with journal_engine().begin() as connection:
        await connection.execute(text("SELECT pg_advisory_xact_lock(45179031413203)"))
        await connection.run_sync(metadata.create_all)


async def record_intention(job):
    async with journal_engine().begin() as connection:
        await connection.execute(
            insert(tombstones)
            .values(user_id=job.user_id, job_id=job.id, requested_at=job.requested_at)
            .on_conflict_do_nothing(index_elements=[tombstones.c.user_id])
        )


async def export_to(path: Path):
    if path.exists():
        raise FileExistsError("Journal export already exists")
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as output:
            async with journal_engine().connect() as connection:
                rows = await connection.stream(select(tombstones).order_by(tombstones.c.requested_at))
                async for row in rows.mappings():
                    output.write(json.dumps({key: str(value) for key, value in row.items()}) + "\n")
            output.flush()
            os.fsync(output.fileno())
        # Hard link publishes the complete file atomically and refuses an existing
        # destination. A failed stream never leaves a replayable partial export.
        os.link(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        os.unlink(temporary)


async def run_command(args):
    try:
        if args.command == "initialize":
            await initialize()
        else:
            await export_to(args.output)
    finally:
        await journal_engine().dispose()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("initialize")
    export = commands.add_parser("export")
    export.add_argument("output", type=Path)
    args = parser.parse_args()
    try:
        asyncio.run(run_command(args))
    except Exception as error:
        print(f"Deletion journal operation failed: {type(error).__name__}")
        raise SystemExit(1) from None
    print("Deletion journal operation completed.")


if __name__ == "__main__":
    main()
