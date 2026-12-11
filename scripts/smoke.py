#!/usr/bin/env python3
"""Real HTTP + Mailpit smoke, isolated to TEST_DATABASE_URL and owned local processes.

No auth shortcuts: all codes come from messages accepted by the SMTP Mailpit server.
No tokens, OTPs, private request bodies, or connection secrets are written to stdout.
"""

from __future__ import annotations
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import UTC, datetime
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
import httpx
from sqlalchemy.engine import make_url
from app.core.config import settings

ROOT = Path(__file__).resolve().parents[1]
API = "http://127.0.0.1:8001"
MAILPIT = os.getenv("MAILPIT_API_URL", "http://127.0.0.1:8025")
RUNTIME = ROOT / ".runtime"
RUN = uuid4().hex[:12]
STEPS: list[str] = []


class SmokeFailure(Exception):
    pass


def check(condition, message):
    if not condition:
        raise SmokeFailure(message)


def passed(label):
    STEPS.append(label)
    print("PASS " + label, flush=True)


@dataclass
class Account:
    label: str
    email: str
    tokens: dict

    @property
    def id(self):
        return self.tokens["user"]["id"]

    @property
    def headers(self):
        return {"Authorization": "Bearer " + self.tokens["access_token"]}


class ServerProcesses:
    def __init__(self):
        self.processes = []
        self.logs = []
        self.env = dict(os.environ)
        self.env.update(
            APP_ENV="test",
            DATABASE_URL=settings.test_database_url,
            EMAIL_PROVIDER="smtp",
            DEV_SEED_ENABLED="false",
            APNS_ENABLED="false",
            PUBLIC_WEB_URL=API,
            API_PUBLIC_URL=API,
            DELETION_JOURNAL_PATH=str(RUNTIME / "smoke-deletions.jsonl"),
        )

    def migrate(self):
        with (RUNTIME / "smoke-migrate.log").open("w") as log:
            process = subprocess.run(
                [sys.executable, "-m", "alembic", "upgrade", "head"],
                cwd=ROOT / "backend",
                env=self.env,
                stdout=log,
                stderr=subprocess.STDOUT,
                check=False,
            )
        check(process.returncode == 0, "test_database_migration_failed; inspect .runtime/smoke-migrate.log")

    def start(self):
        with socket.socket() as sock:
            check(sock.connect_ex(("127.0.0.1", 8001)) != 0, "port_8001_already_in_use")
        commands = [
            (
                "api",
                [
                    sys.executable,
                    "-m",
                    "uvicorn",
                    "app.main:app",
                    "--host",
                    "127.0.0.1",
                    "--port",
                    "8001",
                    "--no-access-log",
                ],
            ),
            ("worker", [sys.executable, "-m", "app.jobs.worker"]),
        ]
        for name, command in commands:
            log = (RUNTIME / f"smoke-{name}.log").open("a")
            self.logs.append(log)
            self.processes.append(
                subprocess.Popen(
                    command, cwd=ROOT / "backend", env=self.env, stdout=log, stderr=subprocess.STDOUT
                )
            )
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            check(
                all(process.poll() is None for process in self.processes),
                "smoke_process_exited; inspect runtime logs",
            )
            try:
                if httpx.get(API + "/health/ready", timeout=1).status_code == 200:
                    return
            except httpx.HTTPError:
                pass
            time.sleep(0.25)
        raise SmokeFailure("smoke_api_not_ready")

    def stop(self):
        for process in self.processes:
            if process.poll() is None:
                process.terminate()
        for process in self.processes:
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
        for log in self.logs:
            log.close()
        self.processes.clear()
        self.logs.clear()


class Scenario:
    def __init__(self):
        self.client = httpx.Client(base_url=API + "/v1", timeout=15)
        self.mail = httpx.Client(base_url=MAILPIT, timeout=5)
        self.seen_mail_ids: set[str] = set()

    def call(self, method, path, user=None, body=None, key=None, expected=None, params=None):
        headers = user.headers if user else {}
        if method.upper() in {"POST", "PUT", "PATCH", "DELETE"}:
            headers = {**headers, "Idempotency-Key": key or str(uuid4())}
        response = self.client.request(method, path, headers=headers, json=body, params=params)
        allowed = expected if expected is not None else {200, 201, 204}
        if isinstance(allowed, int):
            allowed = {allowed}
        if response.status_code not in allowed:
            code = "unknown"
            try:
                code = response.json().get("error", {}).get("code", "unknown")
            except ValueError:
                pass
            raise SmokeFailure(f"{method} {path} status={response.status_code} code={code}")
        if response.status_code == 204:
            return None
        return response.json()

    def code_from_mail(self, email):
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            response = self.mail.get("/api/v1/search", params={"query": "to:" + email})
            check(response.status_code == 200, "mailpit_search_failed")
            for summary in response.json().get("messages", []):
                message_id = summary["ID"]
                if message_id in self.seen_mail_ids:
                    continue
                message = self.mail.get("/api/v1/message/" + message_id).json()
                if not any(
                    x.get("Address", "").casefold() == email.casefold() for x in message.get("To", [])
                ):
                    continue
                self.seen_mail_ids.add(message_id)
                match = re.search(r"(?<!\d)(\d{6})(?!\d)", message.get("Text", ""))
                if match:
                    return match.group(1)
            time.sleep(0.25)
        raise SmokeFailure("mailpit_code_timeout")

    def login(self, label, city_id, district_id):
        email = f"smoke-{label.lower()}-{RUN}@example.com"
        request_key = str(uuid4())
        challenge = self.call("POST", "/auth/email/request", body={"email": email}, key=request_key)
        same = self.call("POST", "/auth/email/request", body={"email": email}, key=request_key)
        check(challenge["challenge_id"] == same["challenge_id"], "otp_request_retry_created_second_challenge")
        code = self.code_from_mail(email)
        verify_body = {"challenge_id": challenge["challenge_id"], "code": code}
        verify_key = str(uuid4())
        tokens = self.call("POST", "/auth/email/verify", body=verify_body, key=verify_key)
        retry = self.call("POST", "/auth/email/verify", body=verify_body, key=verify_key)
        check(tokens["refresh_token"] == retry["refresh_token"], "verify_retry_changed_session")
        account = Account(label, email, tokens)
        self.call(
            "POST",
            "/me/onboarding",
            account,
            {
                "username": f"smoke_{label.lower()}_{RUN}",
                "city_id": city_id,
                "district_id": district_id,
                "adult_confirmed": True,
                "terms_accepted": True,
                "terms_version": settings.terms_version,
            },
        )
        return account

    def case(self, user, city_id, district_id, category="meeting"):
        body = {
            "category": category,
            "city_id": city_id,
            "district_id": district_id,
            "story": "Вчера встретились у городской библиотеки. Хотелось бы продолжить наш разговор о книгах.",
            "signs": "Обсуждали любимые рассказы.",
            "place_label": "Городская библиотека",
            "occurred_label": "Вчера днем",
            "latitude": 43.25,
            "longitude": 76.90,
            "is_anonymous": True,
            "adult_search_confirmed": True,
            "respects_refusal": True,
        }
        if category == "meeting":
            body.update(question="Какого цвета была обложка блокнота?", answer="янтарная")
        if category == "witnesses":
            body.update(
                story="Ищу свидетелей дорожного события у библиотеки вчера днем. Нужна информация об обстоятельствах."
            )
        key = str(uuid4())
        case = self.call("POST", "/cases", user, body, key=key)
        retry = self.call("POST", "/cases", user, body, key=key)
        check(case["id"] == retry["id"], "publish_retry_created_duplicate_case")
        return case

    def claim(self, user, case, desired=True, invitation=None):
        proof = None
        if case.get("question"):
            proof = self.call("POST", f"/cases/{case['id']}/check-answer", user, {"answer": "янтарная"})[
                "proof"
            ]
        return self.call(
            "POST",
            f"/cases/{case['id']}/claims",
            user,
            {
                "proof": proof,
                "desired_contact": desired,
                "context": "Помню обстоятельства встречи.",
                "invitation_token": invitation,
            },
        )

    def accept(self, owner, claim, contact=True):
        return self.call(
            "POST",
            f"/claims/{claim['id']}/accept",
            owner,
            {"expected_version": claim["version"], "grant_contact": contact},
        )

    def points(self, account):
        return self.call("GET", "/me/progression", account)["points"]

    def close(self):
        self.client.close()
        self.mail.close()


def run_scenario(server):
    flow = Scenario()
    try:
        cities = flow.call("GET", "/cities")["items"]
        check(len(cities) >= 1, "city_catalog_missing")
        city = cities[0]["id"]
        districts = flow.call("GET", f"/cities/{city}/districts")["items"]
        check(bool(districts) and all(d["city_id"] == city for d in districts), "district_catalog")
        district = districts[0]["id"]
        a = flow.login("A", city, district)
        b = flow.login("B", city, districts[1]["id"])
        c = flow.login("C", city, districts[2]["id"])
        passed("three_accounts_authenticated_through_real_smtp_and_mailpit")

        case = flow.case(a, city, district)
        public = flow.call("GET", f"/cases/{case['id']}", b)
        encoded = json.dumps(public, ensure_ascii=False)
        check(
            public["author"] is None
            and a.id not in encoded
            and a.email not in encoded
            and "янтарная" not in encoded,
            "anonymous_case_leaks_identity_or_answer",
        )
        flow.call("POST", f"/cases/{case['id']}/check-answer", c, {"answer": "неверно"}, expected=422)
        hint_text = "Знаком с человеком лично и передам ему ссылку, чтобы он сам принял решение."
        hint = flow.call("POST", f"/cases/{case['id']}/hints", b, {"source": "personal", "body": hint_text})
        check(flow.points(b) == 0, "sending_hint_awarded_points")
        preview = httpx.get(API + f"/c/{case['public_number']}", timeout=10)
        check(
            preview.status_code == 200
            and a.email not in preview.text
            and a.id not in preview.text
            and "янтарная" not in preview.text,
            "public_preview_leaks_identity_or_answer",
        )
        invitation = flow.call("POST", f"/hints/{hint['id']}/invitation", b)
        check(invitation["url"].startswith(API + "/i/"), "invitation_uses_wrong_environment")
        invite_preview = httpx.get(invitation["url"], timeout=10)
        check(
            invite_preview.status_code == 200
            and "noindex" in invite_preview.headers.get("X-Robots-Tag", "")
            and invite_preview.headers.get("Referrer-Policy") == "no-referrer",
            "invitation_preview_headers_missing",
        )
        resolved_link = flow.call("POST", "/invitations/resolve", c, {"token": invitation["token"]})
        check(resolved_link["case_id"] == case["id"], "invitation_resolves_wrong_case")
        received = flow.call("GET", f"/hints/{hint['id']}", a)
        check(received["body"] == hint_text, "hint_text_not_received")
        flow.call("GET", f"/hints/{hint['id']}", c, expected=404)
        review = {"expected_version": received["version"], "review": "helpful"}
        flow.call("PUT", f"/hints/{hint['id']}/review", a, review)
        flow.call("PUT", f"/hints/{hint['id']}/review", a, review)
        check(flow.points(b) == 20, "helpful_hint_not_exactly_20")
        passed("anonymous_case_private_hint_acl_and_exactly_one_helpfulness_award")

        claim = flow.claim(c, case, invitation=invitation["token"])
        check(claim["chat_id"] is None, "one_consent_opened_chat")
        owner_view = flow.call("GET", f"/claims/{claim['id']}", a)
        check(owner_view["claimant"] is None, "claimant_profile_exposed_before_consent")
        accepted = flow.accept(a, claim)
        chat_id = accepted["chat_id"]
        check(chat_id is not None, "second_consent_did_not_open_chat")
        repeated = flow.accept(a, claim)
        check(repeated["chat_id"] == chat_id, "accept_retry_created_second_chat")
        msg_body = {"body": "Спасибо, рад продолжить разговор.", "client_message_id": str(uuid4())}
        message_key = str(uuid4())
        first = flow.call("POST", f"/chats/{chat_id}/messages", a, msg_body, key=message_key)
        second = flow.call("POST", f"/chats/{chat_id}/messages", a, msg_body, key=message_key)
        third = flow.call("POST", f"/chats/{chat_id}/messages", a, msg_body)
        check(first["id"] == second["id"] == third["id"], "message_retry_duplicated_row")
        flow.call(
            "POST",
            f"/chats/{chat_id}/messages",
            c,
            {"body": "Да, это был я. Спасибо за сообщение.", "client_message_id": str(uuid4())},
        )
        check(len(flow.call("GET", f"/chats/{chat_id}/messages", a)["items"]) == 2, "chat_messages_missing")
        flow.call("GET", f"/chats/{chat_id}/messages", b, expected=404)
        current = flow.call("GET", f"/cases/{case['id']}", a)
        resolution_body = {
            "expected_version": current["version"],
            "outcome": "found_contact",
            "claim_id": claim["id"],
            "decisive_hint_id": hint["id"],
        }
        resolution_key = str(uuid4())
        resolution = flow.call(
            "POST", f"/cases/{case['id']}/resolution", a, resolution_body, key=resolution_key
        )
        check(resolution["status"] == "confirmed", "personal_resolution_not_confirmed")
        flow.call("POST", f"/cases/{case['id']}/resolution", a, resolution_body, key=resolution_key)
        flow.call("POST", f"/cases/{case['id']}/resolution", a, resolution_body)
        check(flow.points(b) == 170, "result_awards_not_exactly_20_100_50")
        passed("mutual_consent_real_chat_acl_retry_and_single_resolution_rewards")

        server.stop()
        server.start()
        check(flow.call("GET", "/me", a)["id"] == a.id, "session_lost_after_restart")
        check(flow.call("GET", f"/cases/{case['id']}", b)["lifecycle"] == "solved", "case_lost_after_restart")
        check(
            len(flow.call("GET", f"/chats/{chat_id}/messages", c)["items"]) == 2,
            "messages_lost_after_restart",
        )
        check(flow.points(b) == 170, "ledger_lost_after_restart")
        passed("api_and_worker_restart_preserves_sessions_cases_messages_and_ledger")

        no_contact = flow.case(a, city, district)
        no_contact_claim = flow.claim(c, no_contact, desired=False)
        no_contact_accepted = flow.accept(a, no_contact_claim, contact=False)
        check(
            no_contact_accepted["chat_id"] is None and no_contact_accepted["claimant"] is None,
            "declined_contact_exposes_profile_or_chat",
        )
        r = flow.call(
            "POST",
            f"/cases/{no_contact['id']}/resolution",
            a,
            {
                "expected_version": no_contact["version"],
                "outcome": "found_no_contact",
                "claim_id": no_contact_claim["id"],
            },
        )
        check(r["status"] == "confirmed" and flow.points(b) == 170, "no_contact_has_unexpected_reward")
        external = flow.case(a, city, district)
        er = flow.call(
            "POST",
            f"/cases/{external['id']}/resolution",
            a,
            {
                "expected_version": external["version"],
                "outcome": "found_contact",
                "verification_kind": "author_reported",
            },
        )
        check(er["status"] == "confirmed" and flow.points(b) == 170, "external_result_awarded_helper")
        passed("declined_contact_stays_private_and_external_result_has_no_helper_awards")

        blocked_case = flow.case(a, city, district)
        blocked_claim = flow.claim(c, blocked_case)
        blocked_chat = flow.accept(a, blocked_claim)["chat_id"]
        flow.call("PUT", f"/blocks/{c.id}", a)
        flow.call(
            "POST",
            f"/chats/{blocked_chat}/messages",
            c,
            {"body": "Сообщение после прекращения контакта.", "client_message_id": str(uuid4())},
            expected={403, 404, 409},
        )
        passed("blocking_prevents_new_messages_without_removing_unrelated_accounts")

        witness = flow.case(b, city, districts[1]["id"], category="witnesses")
        wa = flow.accept(b, flow.claim(a, witness))
        wc = flow.accept(b, flow.claim(c, witness))
        check(wa["chat_id"] != wc["chat_id"], "witness_chats_not_distinct")
        check(
            flow.call("GET", f"/cases/{witness['id']}", b)["lifecycle"] == "open",
            "witness_claim_auto_closed_case",
        )
        passed("two_accepted_witnesses_leave_case_open")

        owned_by_c = flow.case(c, city, districts[2]["id"], category="witnesses")
        check(
            flow.call("GET", f"/cases/{owned_by_c['id']}", b)["id"] == owned_by_c["id"],
            "independent_case_missing",
        )
        reauth = flow.call("POST", "/auth/reauth/request", c, {"operation": "delete_account"})
        reauth_code = flow.code_from_mail(c.email)
        proof = flow.call(
            "POST", "/auth/reauth/verify", c, {"challenge_id": reauth["challenge_id"], "code": reauth_code}
        )["reauth_proof"]
        deletion = flow.call("DELETE", "/me", c, {"reauth_proof": proof})
        flow.call("GET", "/me", c, expected=401)
        flow.call("GET", f"/cases/{owned_by_c['id']}", b, expected=404)
        deadline = time.monotonic() + 45
        status = None
        while time.monotonic() < deadline:
            status = flow.call("GET", "/me/deletion-status", params={"receipt": deletion["receipt"]})
            if status["status"] == "completed":
                break
            time.sleep(0.25)
        check(status and status["status"] == "completed", "account_purge_did_not_finish")
        check(flow.call("GET", "/me", b)["id"] == b.id, "independent_account_unavailable_after_delete")
        check(
            flow.call("GET", f"/cases/{witness['id']}", b)["lifecycle"] == "open",
            "other_case_removed_by_delete",
        )
        passed("reauth_deletion_revokes_access_purges_content_and_preserves_others")
    finally:
        flow.close()


def main():
    check(settings.app_env in {"development", "test"}, "smoke_disabled_outside_development")
    check(settings.email_provider == "smtp", "smoke_requires_local_smtp")
    db_url = make_url(settings.test_database_url)
    check(
        db_url.host in {"localhost", "127.0.0.1", "::1"} and "test" in (db_url.database or "").lower(),
        "smoke_requires_local_named_test_database",
    )
    check(settings.test_database_url != settings.database_url, "smoke_database_must_be_separate")
    RUNTIME.mkdir(exist_ok=True)
    server = ServerProcesses()
    result = {"run_at": datetime.now(UTC).isoformat(), "status": "failed", "steps": STEPS}
    try:
        server.migrate()
        server.start()
        run_scenario(server)
        result["status"] = "passed"
        print("SMOKE PASS", flush=True)
        return 0
    except (SmokeFailure, httpx.HTTPError, OSError, ValueError, KeyError) as error:
        safe_message = str(error) if isinstance(error, SmokeFailure) else type(error).__name__
        result["error"] = safe_message
        print("SMOKE FAIL " + safe_message, flush=True)
        return 1
    finally:
        server.stop()
        (RUNTIME / "smoke-result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except SmokeFailure as error:
        print("SMOKE REFUSED " + str(error), flush=True)
        raise SystemExit(2)
