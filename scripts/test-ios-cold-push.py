#!/usr/bin/env python3
"""Run the native push cold-start regression on a disposable simulator and seeded local Niti API."""

import argparse
import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import threading
from urllib.parse import urlparse
from uuid import UUID, uuid4, uuid5


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="UDID of a disposable booted iOS simulator")
    parser.add_argument("--api", required=True, help="Loopback URL of the seeded test API (with local Mailpit)")
    parser.add_argument("--derived-data", required=True)
    parser.add_argument("--result-bundle", required=True)
    args = parser.parse_args()
    device = str(UUID(args.device)).upper()
    if urlparse(args.api).hostname not in {"localhost", "127.0.0.1"}:
        parser.error("--api must point to a local test instance")
    project = Path(__file__).resolve().parents[1] / "ios/Niti.xcodeproj"
    # Fixture owned by timur@example.com in backend/app/seed.py.
    event = uuid5(UUID("5b3160c2-aa86-49b4-a398-7b528bf1f641"), "notification:announcement:timur")
    path = "/" + str(uuid4())

    class Trigger(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != path:
                self.send_error(404)
                return
            payload = {"aps": {"alert": {"title": "Niti", "body": "Проверка запуска"}, "sound": "default"},
                       "event_id": str(event)}
            result = subprocess.run(["xcrun", "simctl", "push", device, "app.findudu.ios", "-"],
                                    input=json.dumps(payload).encode(), check=False)
            self.send_response(204 if result.returncode == 0 else 500)
            self.end_headers()

    with HTTPServer(("127.0.0.1", 0), Trigger) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        env = {**os.environ, "TEST_RUNNER_NITI_TEST_API_URL": args.api,
               "TEST_RUNNER_NITI_TEST_PUSH_TRIGGER_URL": f"http://127.0.0.1:{server.server_port}{path}"}
        try:
            return subprocess.call(["xcodebuild", "-project", str(project), "-scheme", "Niti",
                "-destination", "id=" + device, "-derivedDataPath", args.derived_data,
                "-resultBundlePath", args.result_bundle, "-parallel-testing-enabled", "NO",
                "-only-testing:NitiUITests/LiveFlowTests/testColdLaunchFromSystemNotification",
                "API_BASE_URL=" + args.api, "PUBLIC_WEB_URL=" + args.api, "CODE_SIGN_IDENTITY=-", "test"], env=env)
        finally:
            server.shutdown()


if __name__ == "__main__":
    raise SystemExit(main())
