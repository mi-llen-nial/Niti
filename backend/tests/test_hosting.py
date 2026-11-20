"""Hosting guards, verified provider TLS, and independent deletion intent commits."""

import json
import base64
from contextlib import asynccontextmanager
import os
from pathlib import Path
import runpy
import re
import ssl
import sys
from types import SimpleNamespace
from uuid import uuid4

import pytest
from cryptography.fernet import Fernet
from sqlalchemy import select
from app.core.config import Settings, settings
from app.db.base import utcnow
from app.db.connection import connection_options
from app.hosting.free_preview import prepare_environment, supervise
from app.hosting import free_preview
from app.integrations import deletion_journal
from app.modules.auth.models import User
from test_auth import auth_env as auth_env

ROOT = Path(__file__).resolve().parents[2]


def external_settings():
    return {
        **settings.model_dump(),
        "app_env": "staging",
        "hosting_mode": "free_preview",
        "email_provider": "resend",
        "resend_api_key": "configured-test-provider",
        "email_from": "Niti <sender@findudu.kz>",
        "support_email": "support@findudu.kz",
        "public_web_url": "https://findudu-preview.onrender.com",
        "api_public_url": "https://findudu-preview.onrender.com",
        "dev_seed_enabled": False,
        "legal_operator_name": "Configuration test operator",
        "legal_operator_address": "Configuration test address",
        "database_url": "postgresql://test:secret@ep-primary.aws.neon.tech/findudu?sslmode=require&channel_binding=require",
        "deletion_journal_database_url": "postgresql://test:secret@ep-journal.aws.neon.tech/journal?sslmode=require",
    }


def test_provider_connection_uses_verified_TLS_and_rejects_insecure_channel_binding():
    raw = external_settings()["database_url"]
    url, options = connection_options(raw)
    assert url.drivername == "postgresql+asyncpg"
    assert not url.query
    assert options["ssl"].verify_mode == ssl.CERT_REQUIRED and options["ssl"].check_hostname
    local, local_options = connection_options("postgresql+asyncpg://test:secret@localhost/test")
    assert not local_options and local.host == "localhost"
    with pytest.raises(ValueError):
        connection_options("postgresql://test:secret@remote/test?sslmode=disable&channel_binding=require")
    with pytest.raises(ValueError):
        connection_options("")


def test_Render_generated_base64_256bit_secret_is_valid_Fernet_without_derivation():
    key = base64.b64encode(os.urandom(32))
    cipher = Fernet(key)
    assert Fernet(key).decrypt(cipher.encrypt(b"durable payload")) == b"durable payload"


def test_free_preview_requires_staging_and_separate_direct_TLS_journal():
    values = external_settings()
    assert Settings(**values).hosting_mode == "free_preview"
    for changes in (
        {"app_env": "production"},
        {"deletion_journal_database_url": ""},
        {"deletion_journal_database_url": values["database_url"]},
        {"database_url": values["database_url"].replace("ep-primary.", "ep-primary-pooler.")},
        {"database_url": values["database_url"].split("?")[0]},
        {"legal_operator_name": ""},
    ):
        with pytest.raises(ValueError):
            Settings(**{**values, **changes})


def test_free_preview_uses_assigned_Render_URL_and_rejects_production_entrypoint():
    environment = prepare_environment(
        {
            "APP_ENV": "staging",
            "HOSTING_MODE": "free_preview",
            "RENDER_EXTERNAL_URL": "https://assigned.onrender.com/",
            "PORT": "12345",
        }
    )
    assert environment["PUBLIC_WEB_URL"] == environment["API_PUBLIC_URL"] == "https://assigned.onrender.com"
    assert environment["PORT"] == "12345"
    with pytest.raises(ValueError):
        prepare_environment({**environment, "APP_ENV": "production"})
    with pytest.raises(ValueError):
        prepare_environment({**environment, "PORT": "70000"})


@pytest.mark.asyncio
async def test_supervisor_stops_other_process_after_child_failure(capsys):
    result = await supervise(
        [
            [sys.executable, "-c", "import time,sys;time.sleep(0.2);sys.exit(3)"],
            [sys.executable, "-c", "import time;time.sleep(60)"],
        ],
        {},
    )
    assert result == 1
    output = capsys.readouterr().out
    assert "preview_children_started duration_ms=" in output
    assert "preview_shutdown_started" in output
    assert re.search(r"preview_shutdown_complete duration_ms=\d+", output)
    assert "time.sleep" not in output


@pytest.mark.parametrize("result_code", [0, 1])
def test_startup_stage_timings_never_expose_subprocess_diagnostics(result_code, monkeypatch, capsys):
    monkeypatch.setenv("APP_ENV", "staging")
    monkeypatch.setenv("HOSTING_MODE", "free_preview")
    monkeypatch.setattr(settings, "hosting_mode", "free_preview")
    calls = []

    def run(command, **kwargs):
        calls.append(command)
        assert kwargs["capture_output"] is True
        return SimpleNamespace(returncode=result_code, stdout="private-output", stderr="private-database-url")

    async def supervise_without_children(commands, environment):
        return 0

    monkeypatch.setattr(free_preview.subprocess, "run", run)
    monkeypatch.setattr(free_preview, "supervise", supervise_without_children)
    assert free_preview.main() == result_code
    output = capsys.readouterr().out
    assert "stage=configuration" in output and "stage=migrations" in output
    assert re.search(r"duration_ms=\d+", output)
    assert "private-output" not in output and "private-database-url" not in output
    if result_code:
        assert "preview_start_failed stage=migrations exit_code=1" in output
        assert len(calls) == 1
    else:
        assert "preview_stage_complete stage=deletion_journal" in output
        assert "preview_initialization_complete duration_ms=" in output
        assert len(calls) == 2


@pytest.mark.asyncio
async def test_remote_deletion_intent_survives_primary_rollback_and_exports_once(
    auth_env, monkeypatch, tmp_path
):
    sessions = auth_env[1]
    monkeypatch.setattr(deletion_journal, "journal_engine", lambda: sessions.kw["bind"])
    await deletion_journal.initialize()
    job = SimpleNamespace(user_id=uuid4(), id=uuid4(), requested_at=utcnow())
    async with sessions() as db:
        db.add(User(id=job.user_id, email="journal-check@example.com", status="active", role="user"))
        await db.flush()
        await deletion_journal.record_intention(job)
        await db.rollback()
    await deletion_journal.record_intention(job)
    async with sessions() as db:
        assert await db.get(User, job.user_id) is None
        rows = (await db.execute(select(deletion_journal.tombstones))).all()
        assert len(rows) == 1 and rows[0].user_id == job.user_id
    output = tmp_path / "deletions.jsonl"
    await deletion_journal.export_to(output)
    content = json.loads(output.read_text())
    assert set(content) == {"user_id", "job_id", "requested_at"}
    assert content["user_id"] == str(job.user_id)
    assert output.stat().st_mode & 0o777 == 0o600
    with pytest.raises(FileExistsError):
        await deletion_journal.export_to(output)


@pytest.mark.asyncio
async def test_failed_journal_export_never_publishes_partial_file(monkeypatch, tmp_path):
    class Rows:
        sent = False

        def mappings(self):
            return self

        def __aiter__(self):
            return self

        async def __anext__(self):
            if not self.sent:
                self.sent = True
                return {"user_id": str(uuid4()), "job_id": str(uuid4()), "requested_at": utcnow().isoformat()}
            raise RuntimeError("database stream interrupted")

    class Connection:
        async def stream(self, query):
            return Rows()

    class Engine:
        @asynccontextmanager
        async def connect(self):
            yield Connection()

    monkeypatch.setattr(deletion_journal, "journal_engine", Engine)
    output = tmp_path / "deletions.jsonl"
    with pytest.raises(RuntimeError):
        await deletion_journal.export_to(output)
    assert not output.exists()
    assert list(tmp_path.iterdir()) == []


def test_production_initializer_never_reuses_or_overwrites_secrets(tmp_path):
    initialize = runpy.run_path(str(ROOT / "scripts/init-production-env.py"))["initialize"]
    first, second = tmp_path / "first.env", tmp_path / "second.env"
    initialize(first, "findudu.metrix.com.ai")
    initialize(second, "findudu.metrix.com.ai")
    assert first.read_text() != second.read_text()
    assert first.stat().st_mode & 0o777 == 0o600
    original = first.read_bytes()
    with pytest.raises(FileExistsError):
        initialize(first, "findudu.metrix.com.ai")
    assert first.read_bytes() == original
    from dotenv import dotenv_values

    values = dict(dotenv_values(first))
    check = runpy.run_path(str(ROOT / "scripts/production-preflight.py"))["validate_values"]
    errors = check(values)
    assert "missing:EMAIL_FROM" in errors and "missing:RESEND_API_KEY" in errors
    assert all(values["JWT_SIGNING_KEY"] not in error for error in errors)


@pytest.mark.parametrize("provider,key", [("resend", "RESEND_API_KEY"), ("brevo", "BREVO_API_KEY")])
def test_preview_preflight_checks_selected_provider_and_private_runtime_key(provider, key):
    checks = runpy.run_path(str(ROOT / "scripts/preview-preflight.py"))
    values = {"EMAIL_PROVIDER": provider}
    _, errors = checks["inspect_values"](values)
    assert f"missing:{key}" in errors
    _, errors = checks["inspect_values"]({**values, key: "test-runtime-key"})
    assert f"missing:{key}" not in errors
    service = {"envVars": [{"key": "EMAIL_PROVIDER", "value": provider}, {"key": key, "sync": False}]}
    assert checks["inspect_email_blueprint"](service, values) == []
    service["envVars"][1] = {"key": key, "value": "test-runtime-key"}
    assert "blueprint_email_key_must_be_supplied_privately" in checks["inspect_email_blueprint"](service, values)


def test_preview_preflight_rejects_provider_drift_and_unselected_key():
    check = runpy.run_path(str(ROOT / "scripts/preview-preflight.py"))["inspect_email_blueprint"]
    service = {"envVars": [
        {"key": "EMAIL_PROVIDER", "value": "resend"},
        {"key": "RESEND_API_KEY", "sync": False},
        {"key": "BREVO_API_KEY", "sync": False},
    ]}
    assert check(service, {"EMAIL_PROVIDER": "brevo"}) == [
        "blueprint_and_local_email_provider_must_match",
        "blueprint_contains_unselected_email_provider_key",
    ]


def test_preview_initializer_and_blueprint_select_resend(tmp_path):
    import yaml
    from dotenv import dotenv_values

    initialize = runpy.run_path(str(ROOT / "scripts/init-production-env.py"))["initialize"]
    target = tmp_path / "preview.env"
    initialize(target, "findudu.metrix.com.ai", preview=True)
    values = dict(dotenv_values(target, interpolate=False))
    assert values["EMAIL_PROVIDER"] == "resend"
    assert "RESEND_API_KEY" in values and "BREVO_API_KEY" not in values
    service = yaml.safe_load((ROOT / "render.yaml").read_text())["services"][0]
    check = runpy.run_path(str(ROOT / "scripts/preview-preflight.py"))["inspect_email_blueprint"]
    assert check(service, values) == []
