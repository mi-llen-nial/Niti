#!/usr/bin/env python3
"""Encrypted local backup and optional restore into a disposable database only."""
import argparse
import asyncio
import json
import os
from pathlib import Path
import subprocess
import sys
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
    async with engine.connect() as db:
        assert await db.scalar(text('SELECT count(*) FROM alembic_version')) == 1
        count = await db.scalar(text('SELECT count(*) FROM cases'))
        user_id = await db.scalar(text("SELECT id FROM users WHERE status='active' ORDER BY created_at LIMIT 1"))
    if user_id:
        journal.write_text(json.dumps({'user_id': str(user_id), 'requested_at': utcnow().isoformat()}) + '\n')
        journal.chmod(0o600)
        env = {**os.environ, 'DATABASE_URL': url, 'APP_ENV': 'test', 'DELETION_JOURNAL_PATH': str(journal)}
        command([sys.executable, '-m', 'app.admin.cli', 'replay-deletions', str(journal)],
                cwd=ROOT / 'backend', env=env, stdout=subprocess.PIPE)
        async with engine.connect() as db:
            assert await db.scalar(text('SELECT status FROM users WHERE id=:id'), {'id': user_id}) == 'deleted'
            assert await db.scalar(text('SELECT count(*) FROM cases WHERE owner_user_id=:id AND story != :empty'),
                                   {'id': user_id, 'empty': ''}) == 0
    await engine.dispose()
    return count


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
    encrypted = Fernet(settings.private_data_encryption_key.encode()).encrypt(data)
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'wb') as stream:
        stream.write(encrypted)
    print(f'Encrypted backup: {output.relative_to(ROOT)}')
    if not args.verify_restore:
        return
    name = 'findudu_restore_' + uuid4().hex
    try:
        psql('postgres', f'CREATE DATABASE {name}')
        command(COMPOSE + ['exec', '-T', 'db', 'pg_restore', '-U', url.username, '-d', name,
                           '--no-owner', '--exit-on-error'], input=Fernet(settings.private_data_encryption_key.encode()).decrypt(encrypted),
                stdout=subprocess.PIPE)
        clone_url = url.set(database=name).render_as_string(hide_password=False)
        count = asyncio.run(check_restored(clone_url, folder / (name + '.deletions.jsonl')))
        print(f'Restore PASS: migration history and {count} cases restored; deletion replay PASS.')
    finally:
        psql('postgres', f'DROP DATABASE IF EXISTS {name} WITH (FORCE)')


if __name__ == '__main__':
    main()
