#!/usr/bin/env python3
"""Create local secrets once. Never print or overwrite existing values."""
from pathlib import Path
import base64
import os
import secrets

ROOT = Path(__file__).resolve().parents[1]
target = ROOT / '.env'
if target.exists():
    print('.env already exists; kept unchanged.')
else:
    password = secrets.token_hex(24)
    values = {
        'POSTGRES_PASSWORD': password,
        'DATABASE_URL': f'postgresql+asyncpg://findudu:{password}@127.0.0.1:55432/findudu',
        'TEST_DATABASE_URL': f'postgresql+asyncpg://findudu:{password}@127.0.0.1:55432/findudu_test',
        'JWT_SIGNING_KEY': secrets.token_urlsafe(64),
        'OTP_PEPPER': secrets.token_urlsafe(48),
        'ANSWER_PEPPER': secrets.token_urlsafe(48),
        'OUTBOX_ENCRYPTION_KEY': base64.urlsafe_b64encode(os.urandom(32)).decode(),
        'PRIVATE_DATA_ENCRYPTION_KEY': base64.urlsafe_b64encode(os.urandom(32)).decode(),
        'DELETION_JOURNAL_PATH': str(ROOT / '.runtime/deletions.jsonl'),
    }
    lines = []
    for line in (ROOT / '.env.example').read_text().splitlines():
        key = line.partition('=')[0]
        lines.append(f'{key}={values[key]}' if key in values else line)
    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w') as stream:
        stream.write('\n'.join(lines) + '\n')
    print('Created .env with random local secrets (mode 0600).')
(ROOT / '.runtime').mkdir(exist_ok=True)

