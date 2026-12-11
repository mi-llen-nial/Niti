import re
from typing import Literal
from uuid import NAMESPACE_URL, uuid5

from fastapi import APIRouter, Depends, Query, Request
from fastapi.responses import HTMLResponse, RedirectResponse
from pydantic import BaseModel
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from app.admin.models import AuditEntry, IOSUpdatePolicy
from app.admin.router import csrf_form, publisher_identity, render
from app.core.errors import AppError
from app.db.session import get_db
from app.modules.auth.models import User

router = APIRouter(tags=["App updates"])
Channel = Literal["app_store", "testflight"]
Mode = Literal["off", "optional", "required"]
CHANNELS = {"app_store": "App Store", "testflight": "TestFlight"}
APP_STORE_URL = "https://apps.apple.com/app/id6836439668"
TESTFLIGHT_APP_URL = "https://apps.apple.com/app/testflight/id899247664"
VERSION = r"[0-9]{1,5}(?:\.[0-9]{1,5}){0,2}"
MAX_BUILD = 2_147_483_647


class AvailableUpdate(BaseModel):
    mode: Mode = "off"
    version: str | None = None
    build: int | None = None
    url: str | None = None


def version_order(version: str, build: int) -> tuple[int, ...]:
    parts = [int(part) for part in version.split(".")]
    return (*parts, *([0] * (3 - len(parts))), build)


@router.get("/v1/app/updates/ios", response_model=AvailableUpdate)
async def available_update(
    channel: Channel,
    version: str = Query(pattern=f"^{VERSION}$"),
    build: int = Query(ge=1, le=MAX_BUILD),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    row = await db.get(IOSUpdatePolicy, channel)
    if row and row.mode != "off" and version_order(version, build) < version_order(row.version, row.build):
        return AvailableUpdate(mode=row.mode, version=row.version, build=row.build, url=row.url)
    return AvailableUpdate()


@router.get("/admin/updates", response_class=HTMLResponse, include_in_schema=False)
async def update_settings(
    request: Request,
    staff: User = Depends(publisher_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    rows = (await db.scalars(select(IOSUpdatePolicy))).all()
    return render(request, "app_updates.html", channels=CHANNELS, policies={r.channel: r for r in rows})


@router.post("/admin/updates/{channel}", include_in_schema=False)
async def save_settings(
    channel: Channel,
    request: Request,
    staff: User = Depends(publisher_identity),
    db: AsyncSession = Depends(get_db, scope="function"),
):
    form = await csrf_form(request)
    mode = str(form.get("mode", ""))
    revision = str(form.get("revision", ""))
    if mode not in ("off", "optional", "required") or not re.fullmatch(r"[0-9]{1,10}", revision):
        raise AppError(422, "invalid_form", "Проверьте режим обновления и обновите страницу")
    version = build = url = None
    if mode != "off":
        version = str(form.get("version", "")).strip()
        raw_build = str(form.get("build", "")).strip()
        if not re.fullmatch(VERSION, version) or not re.fullmatch(r"[0-9]{1,10}", raw_build):
            raise AppError(422, "invalid_version", "Введите версию и целый номер сборки")
        build = int(raw_build)
        if not 1 <= build <= MAX_BUILD:
            raise AppError(422, "invalid_build", "Проверьте номер сборки")
        if channel == "app_store":
            url = APP_STORE_URL
        else:
            url = str(form.get("url", "")).strip() or TESTFLIGHT_APP_URL
            if url != TESTFLIGHT_APP_URL and not re.fullmatch(r"https://testflight\.apple\.com/join/[a-zA-Z0-9]{8}", url):
                raise AppError(
                    422, "invalid_install_url", "Укажите публичную ссылку группы Niti из TestFlight"
                )

    await db.execute(
        insert(IOSUpdatePolicy)
        .values(channel=channel, mode="off", revision=0)
        .on_conflict_do_nothing(index_elements=[IOSUpdatePolicy.channel])
    )
    policy = (
        await db.scalars(select(IOSUpdatePolicy).where(IOSUpdatePolicy.channel == channel).with_for_update())
    ).one()
    requested = (mode, version, build, url)
    if (policy.mode, policy.version, policy.build, policy.url) != requested:
        if policy.revision != int(revision):
            raise AppError(409, "version_conflict", "Настройки изменились. Обновите страницу")
        policy.mode, policy.version, policy.build, policy.url = requested
        policy.revision += 1
        db.add(
            AuditEntry(
                actor_id=staff.id,
                action=f"ios_update_{mode}",
                target_type="ios_update",
                target_id=uuid5(NAMESPACE_URL, f"app.findudu.ios/{channel}"),
            )
        )
    return RedirectResponse("/admin/updates", status_code=303)
