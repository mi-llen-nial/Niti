"""Staging-only supervisor for one free web container; it never prevents platform sleep."""

import asyncio
from contextlib import suppress
import os
import signal
import subprocess
import sys
import time


def prepare_environment(environment: dict[str, str]) -> dict[str, str]:
    env = dict(environment)
    if env.get("APP_ENV") != "staging" or env.get("HOSTING_MODE") != "free_preview":
        raise ValueError("This entry point is restricted to free preview staging")
    external_url = env.get("RENDER_EXTERNAL_URL", "").rstrip("/")
    for name in ("PUBLIC_WEB_URL", "API_PUBLIC_URL"):
        if not env.get(name) and external_url:
            env[name] = external_url
    port = int(env.get("PORT", "10000"))
    if not 1 <= port <= 65535:
        raise ValueError("Invalid service port")
    env["PORT"] = str(port)
    return env


async def supervise(commands: list[list[str]], environment: dict[str, str]) -> int:
    started = time.monotonic()
    stopped = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stopped.set)
    processes = []
    waiting = []
    try:
        for index, command in enumerate(commands):
            processes.append(await asyncio.create_subprocess_exec(*command, env=environment))
            print(f"preview_process_started index={index} duration_ms={int((time.monotonic() - started) * 1000)}", flush=True)
        print(f"preview_children_started duration_ms={int((time.monotonic() - started) * 1000)}", flush=True)
        waiting = [asyncio.create_task(process.wait()) for process in processes]
        stop_task = asyncio.create_task(stopped.wait())
        waiting.append(stop_task)
        completed, _ = await asyncio.wait(waiting, return_when=asyncio.FIRST_COMPLETED)
        if stop_task in completed:
            print("preview_stop_requested reason=signal", flush=True)
            return 0
        print("preview_child_exited; stopping both processes", flush=True)
        return 1
    finally:
        shutdown_started = time.monotonic()
        print("preview_shutdown_started", flush=True)
        for process in processes:
            if process.returncode is None:
                with suppress(ProcessLookupError):
                    process.terminate()
        for process in processes:
            if process.returncode is None:
                try:
                    await asyncio.wait_for(process.wait(), timeout=20)
                except TimeoutError:
                    process.kill()
                    await process.wait()
        for task in waiting:
            if not task.done():
                task.cancel()
        await asyncio.gather(*waiting, return_exceptions=True)
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.remove_signal_handler(sig)
        print(f"preview_shutdown_complete duration_ms={int((time.monotonic() - shutdown_started) * 1000)}", flush=True)


def main() -> int:
    started = time.monotonic()
    stage, stage_started = "configuration", started
    print("preview_starting stage=configuration", flush=True)
    try:
        environment = prepare_environment(dict(os.environ))
        os.environ.update(environment)
        from app.core.config import settings

        if settings.hosting_mode != "free_preview":
            raise ValueError("Invalid hosting mode")
        print(f"preview_stage_complete stage={stage} duration_ms={int((time.monotonic() - stage_started) * 1000)}", flush=True)
        # Capture diagnostics to prevent startup tracebacks from exposing database
        # URLs. The operator gets only the failing stage and return code.
        for name, command in (
            ("migrations", [sys.executable, "-m", "alembic", "upgrade", "head"]),
            ("deletion_journal", [sys.executable, "-m", "app.integrations.deletion_journal", "initialize"]),
        ):
            stage, stage_started = name, time.monotonic()
            print(f"preview_stage_started stage={stage}", flush=True)
            result = subprocess.run(command, env=environment, capture_output=True, timeout=120, check=False)
            if result.returncode:
                print(f"preview_start_failed stage={stage} exit_code={result.returncode} duration_ms={int((time.monotonic() - stage_started) * 1000)}", flush=True)
                return 1
            print(f"preview_stage_complete stage={stage} duration_ms={int((time.monotonic() - stage_started) * 1000)}", flush=True)
        print(f"preview_initialization_complete duration_ms={int((time.monotonic() - started) * 1000)}", flush=True)
        stage, stage_started = "supervision", time.monotonic()
        commands = [
            [
                sys.executable,
                "-m",
                "uvicorn",
                "app.main:app",
                "--host",
                "0.0.0.0",
                "--port",
                environment["PORT"],
                "--no-access-log",
                "--no-proxy-headers",
                "--timeout-keep-alive",
                "5",
                "--limit-concurrency",
                "80",
            ],
            [sys.executable, "-m", "app.jobs.worker"],
        ]
        return asyncio.run(supervise(commands, environment))
    except Exception as error:
        print(f"preview_start_failed stage={stage} error_code={type(error).__name__} duration_ms={int((time.monotonic() - stage_started) * 1000)}", flush=True)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
