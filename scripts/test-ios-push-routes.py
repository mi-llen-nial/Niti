#!/usr/bin/env python3
"""Exercise cold, warm and foreground notification routes against a seeded local database.

The two extra notifications belong to a development fixture account. The runner uses
simctl push only; it never sends to APNs or a physical device.
"""

import argparse
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import threading
from urllib.parse import urlparse
from uuid import UUID, uuid4, uuid5


FIXTURES = r"""
import asyncio, getpass, sys
from uuid import UUID, uuid5
import asyncpg

ns = UUID('5b3160c2-aa86-49b4-a398-7b528bf1f641')
def stable(value): return uuid5(ns, value)
async def main():
    con = await asyncpg.connect(host='127.0.0.1', port=5432, user=getpass.getuser(), database=sys.argv[1])
    try:
        recipient = stable('user:dina')
        assert await con.fetchval('SELECT is_test FROM users WHERE id=$1 AND email=$2', recipient, 'dina@example.com'), 'Requires a seeded development fixture'
        chat = await con.fetchval('SELECT chat_id FROM messages WHERE id=$1', stable('conversation-message:6'))
        assert chat is not None, 'Run app.seed first'
        for kind, case_id, entity, source, title in [
            ('chat_message', stable('case:6'), chat, str(stable('conversation-message:6')), 'Новое сообщение'),
            ('comment', stable('case:1'), stable('comment:1'), 'ui-push-routing-comment', 'Новый комментарий')
        ]:
            event = stable('notification:ui-push:' + kind)
            await con.execute('INSERT INTO notifications(id,created_at,recipient_id,type,title,case_id,entity_id,source_event) '
                'VALUES ($1,now(),$2,$3,$4,$5,$6,$7) ON CONFLICT (recipient_id,type,source_event) DO NOTHING',
                event,recipient,kind,title,case_id,entity,source)
    finally:
        await con.close()
asyncio.run(main())
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--api', required=True)
    parser.add_argument('--database', required=True, help='Disposable, locally seeded Postgres database')
    parser.add_argument('--derived-data', required=True)
    parser.add_argument('--result-bundle', required=True)
    args = parser.parse_args()
    device = str(UUID(args.device)).upper()
    if urlparse(args.api).hostname not in {'localhost', '127.0.0.1'}:
        parser.error('--api must point to a local test instance')
    repo = Path(__file__).resolve().parents[1]
    subprocess.run([str(repo / 'backend/.venv/bin/python'), '-c', FIXTURES, args.database], check=True)
    ns = UUID('5b3160c2-aa86-49b4-a398-7b528bf1f641')
    events = {key: str(uuid5(ns, 'notification:ui-push:' + kind))
              for key, kind in [('chat', 'chat_message'), ('comment', 'comment')]}
    path = '/' + str(uuid4())

    class Trigger(BaseHTTPRequestHandler):
        def do_GET(self):
            event = events.get(self.path.removeprefix(path + '/')) if self.path.startswith(path + '/') else None
            if event is None:
                self.send_error(404)
                return
            payload = {'aps': {'alert': {'title': 'Niti', 'body': 'Проверка перехода'}, 'sound': 'default'}, 'event_id': event}
            result = subprocess.run(['xcrun', 'simctl', 'push', device, 'app.findudu.ios', '-'],
                                    input=json.dumps(payload).encode(), check=False)
            self.send_response(204 if result.returncode == 0 else 500)
            self.end_headers()

    with HTTPServer(('127.0.0.1', 0), Trigger) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env = {**os.environ,
               'TEST_RUNNER_NITI_TEST_API_URL': args.api,
               'TEST_RUNNER_NITI_TEST_PUSH_ROUTES_URL': f'http://127.0.0.1:{server.server_port}{path}',
               'TEST_RUNNER_NITI_TEST_PUSH_CASE_ID': str(uuid5(ns, 'case:6')),
               'TEST_RUNNER_NITI_TEST_PUSH_MESSAGE_ID': str(uuid5(ns, 'conversation-message:6'))}
        try:
            return subprocess.call(['xcodebuild', '-project', str(repo / 'ios/Niti.xcodeproj'), '-scheme', 'Niti',
                '-destination', 'id=' + device, '-derivedDataPath', args.derived_data,
                '-resultBundlePath', args.result_bundle, '-parallel-testing-enabled', 'NO',
                '-only-testing:NitiTests/PushRoutingTests',
                '-only-testing:NitiUITests/LiveFlowTests/testSystemPushOpensExactChatAndCommentAcrossLaunchStates',
                'API_BASE_URL=' + args.api, 'PUBLIC_WEB_URL=' + args.api, 'CODE_SIGN_IDENTITY=-', 'test'], env=env)
        finally:
            server.shutdown()


if __name__ == '__main__':
    raise SystemExit(main())
