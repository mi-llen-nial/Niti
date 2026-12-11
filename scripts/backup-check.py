#!/usr/bin/env python3
"""Encrypted local backup and optional restore into a disposable database only."""
import argparse
import asyncio
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'backend'))
os.chdir(ROOT)
from cryptography.fernet import Fernet
from sqlalchemy import text
from sqlalchemy.engine import make_url
from sqlalchemy.ext.asyncio import create_async_engine
from app.core.config import settings
from app.db.base import utcnow

COMPOSE = ['docker', 'compose', '-f', str(ROOT / 'compose.yaml'), '-f', str(ROOT / 'compose.local.yaml'), '--profile', 'dev']


def command(args, **kwargs):
    result = subprocess.run(args, stderr=subprocess.PIPE, **kwargs)
    if result.returncode:
        raise RuntimeError(f'Backup operation failed ({result.returncode}); no database was replaced.')
    return result


def psql(database, statement):
    url = make_url(settings.database_url)
    return command(COMPOSE + ['exec', '-T', 'db', 'psql', '-v', 'ON_ERROR_STOP=1', '-U', url.username,
                              '-d', database, '-c', statement], stdout=subprocess.PIPE)


async def check_restored(url, journal):
    engine = create_async_engine(url)
    try:
        env = {**os.environ, 'DATABASE_URL': url, 'APP_ENV': 'test', 'DELETION_JOURNAL_PATH': str(journal)}
        async with engine.connect() as db:
            if await db.scalar(text('SELECT count(*) FROM alembic_version')) != 1:
                raise RuntimeError('Restored database has an invalid migration history.')
        # A backup may predate the code used for deletion replay.
        command([sys.executable, '-m', 'alembic', 'upgrade', 'head'],
                cwd=ROOT / 'backend', env=env, stdout=subprocess.PIPE)
        async with engine.connect() as db:
            count = await db.scalar(text('SELECT count(*) FROM cases'))
            user_id = await db.scalar(text("SELECT id FROM users WHERE status='active' ORDER BY created_at LIMIT 1"))
        if user_id is None:
            return count, False
        with os.fdopen(os.open(journal, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as stream:
            stream.write(json.dumps({'user_id': str(user_id), 'requested_at': utcnow().isoformat()}) + '\n')
        command([sys.executable, '-m', 'app.admin.cli', 'replay-deletions', str(journal)],
                cwd=ROOT / 'backend', env=env, stdout=subprocess.PIPE)
        async with engine.connect() as db:
            status = await db.scalar(text('SELECT status FROM users WHERE id=:id'), {'id': user_id})
            stories = await db.scalar(text("SELECT count(*) FROM cases WHERE owner_user_id=:id AND story != ''"),
                                      {'id': user_id})
            if status != 'deleted' or stories != 0:
                raise RuntimeError('Deletion replay did not remove all expected data in the restored clone.')
        return count, True
    finally:
        await engine.dispose()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-restore', action='store_true')
    args = parser.parse_args()
    if settings.app_env not in ('development', 'test'):
        raise SystemExit('This local verification command is disabled outside development/test.')
    url = make_url(settings.database_url)
    data = command(COMPOSE + ['exec', '-T', 'db', 'pg_dump', '-U', url.username, '-d', url.database,
                              '--format=custom'], stdout=subprocess.PIPE).stdout
    folder = ROOT / '.runtime/backups'
    folder.mkdir(parents=True, exist_ok=True)
    output = folder / (utcnow().strftime('%Y%m%dT%H%M%SZ') + '.dump.fernet')
    cipher = Fernet(settings.private_data_encryption_key.encode())
    with tempfile.NamedTemporaryFile(dir=folder) as staged:
        staged.write(cipher.encrypt(data))
        staged.flush()
        os.fsync(staged.fileno())
        # Only publish a complete encrypted file. Existing backups cannot be replaced.
        os.link(staged.name, output)
    print(f'Encrypted backup: {output.relative_to(ROOT)}')
    if not args.verify_restore:
        return
    name = 'findudu_restore_' + uuid4().hex
    psql('postgres', f'CREATE DATABASE {name}')
    try:
        command(COMPOSE + ['exec', '-T', 'db', 'pg_restore', '-U', url.username, '-d', name,
                           '--no-owner', '--exit-on-error'], input=cipher.decrypt(output.read_bytes()),
                stdout=subprocess.PIPE)
        clone_url = url.set(database=name).render_as_string(hide_password=False)
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            count, replayed = asyncio.run(check_restored(clone_url, Path(tmp) / 'deletions.jsonl'))
        print(f'Restore PASS: migration history and {count} cases restored.')
        print('Deletion replay PASS.' if replayed else 'Deletion replay skipped: no active user in backup.')
    finally:
        psql('postgres', f'DROP DATABASE IF EXISTS {name} WITH (FORCE)')


if __name__ == '__main__':
    main()
