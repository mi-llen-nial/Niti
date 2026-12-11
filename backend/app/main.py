from functools import cache
from contextlib import asynccontextmanager
import logging
import time
from uuid import UUID, uuid4
from pathlib import Path
from alembic.script import ScriptDirectory
from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException
from sqlalchemy import text
from sqlalchemy.exc import IntegrityError
from app.core.errors import AppError, ErrorEnvelope
from app.core.body_limit import RequestBodyLimit
from app.db.session import SessionLocal
from app.modules.auth.router import router as auth_router
from app.modules.product.router import router as product_router
from app.admin.router import router as admin_router
from app.admin.app_updates import router as updates_router
from app.admin.announcements import router as announcements_router
from app.modules.product.sync import router as sync_router
from app.core.realtime import hub

logger = logging.getLogger("findudu.api")
logger.setLevel(logging.INFO)
logger.propagate = False
if not any(handler.get_name() == "findudu-api" for handler in logger.handlers):
    handler = logging.StreamHandler()
    handler.set_name("findudu-api")
    handler.setFormatter(logging.Formatter("%(levelname)s %(name)s %(message)s"))
    logger.addHandler(handler)
# HTTP transport URLs may contain device tokens; keep their routine diagnostics off.
logging.getLogger("httpx").setLevel(logging.WARNING)
logging.getLogger("httpcore").setLevel(logging.WARNING)


@asynccontextmanager
async def lifespan(app):
    yield
    await hub.stop()


app = FastAPI(
    lifespan=lifespan,
    title="Niti",
    version="0.1.0",
    docs_url="/docs",
    redoc_url=None,
    responses={
        status: {"model": ErrorEnvelope} for status in (400, 401, 403, 404, 405, 409, 413, 422, 429, 500, 503)
    },
)
app.include_router(auth_router, prefix="/v1")
app.include_router(product_router, prefix="/v1")
app.include_router(sync_router, prefix="/v1")
app.include_router(admin_router)
app.include_router(updates_router)
app.include_router(announcements_router)
app.add_middleware(RequestBodyLimit)


@app.middleware("http")
async def request_context(request: Request, call_next):
    request.state.request_id = safe_request_id(request.headers.get("X-Request-ID"))
    request.state.error_code = None
    started = time.monotonic()
    try:
        response = await call_next(request)
    except Exception as error:
        logger.error("request_failed id=%s error_code=%s", request.state.request_id, type(error).__name__)
        response = JSONResponse(
            error_payload(request, "internal_error", "Не удалось выполнить запрос"), status_code=500
        )
    response.headers["X-Request-ID"] = request.state.request_id
    response.headers["X-Content-Type-Options"] = "nosniff"
    if request.url.path.startswith(("/v1", "/admin")):
        response.headers["Cache-Control"] = "no-store"
    route = request.scope.get("route")
    template = route.path if route else "<unmatched>"
    logger.info(
        "request id=%s endpoint=%s status=%s duration_ms=%d error_code=%s",
        request.state.request_id,
        template,
        response.status_code,
        (time.monotonic() - started) * 1000,
        request.state.error_code or "none",
    )
    return response


def safe_request_id(value: str | None) -> str:
    """Accept a canonical UUID for client correlation, never arbitrary log input."""
    if value is not None and len(value) == 36:
        try:
            normalized = str(UUID(value))
            if value == normalized:
                return normalized
        except ValueError:
            pass
    return str(uuid4())


def error_payload(request: Request, code: str, message: str, fields=None):
    request.state.error_code = code
    return {
        "error": {
            "code": code,
            "message": message,
            "field_errors": fields or {},
            "request_id": getattr(request.state, "request_id", str(uuid4())),
        }
    }


@app.exception_handler(HTTPException)
async def http_error(request: Request, exc: HTTPException):
    code, message = {
        404: ("not_found", "Объект недоступен"),
        405: ("method_not_allowed", "Действие недоступно"),
        413: ("request_too_large", "Превышен размер запроса"),
        429: ("rate_limited", "Слишком много попыток. Попробуйте позже"),
    }.get(exc.status_code, ("http_error", "Не удалось выполнить запрос"))
    return JSONResponse(
        error_payload(request, code, message), status_code=exc.status_code, headers=exc.headers
    )


@app.exception_handler(AppError)
async def application_error(request: Request, exc: AppError):
    return JSONResponse(
        error_payload(request, exc.code, exc.message, exc.field_errors),
        status_code=exc.status,
        headers=exc.headers,
    )


@app.exception_handler(RequestValidationError)
async def validation_error(request: Request, exc: RequestValidationError):
    fields = {str(error["loc"][-1]): "Проверьте значение" for error in exc.errors() if error.get("loc")}
    return JSONResponse(
        error_payload(request, "validation_error", "Проверьте заполненные поля", fields), status_code=422
    )


@app.exception_handler(IntegrityError)
async def integrity_error(request: Request, exc: IntegrityError):
    return JSONResponse(
        error_payload(request, "conflict", "Данные изменились. Обновите экран"), status_code=409
    )


@app.exception_handler(Exception)
async def unexpected_error(request: Request, exc: Exception):
    logger.error(
        "request_failed id=%s error_code=%s", getattr(request.state, "request_id", ""), type(exc).__name__
    )
    return JSONResponse(
        error_payload(request, "internal_error", "Не удалось выполнить запрос"), status_code=500
    )


@app.get("/health/live", tags=["Operations"])
async def live():
    return {"status": "ok"}


@cache
def expected_revision() -> str | None:
    # The migration files belong to the running image. Read their head once.
    return ScriptDirectory(str(Path(__file__).resolve().parents[1] / "migrations")).get_current_head()


@app.get(
    "/health/ready",
    tags=["Operations"],
    responses={
        503: {
            "content": {
                "application/json": {
                    "schema": {
                        "type": "object",
                        "properties": {"status": {"type": "string", "enum": ["not_ready"]}},
                        "required": ["status"],
                    }
                }
            }
        }
    },
)
async def ready():
    try:
        async with SessionLocal() as db:
            result = await db.execute(text("SELECT version_num, PostGIS_Version() FROM alembic_version"))
            revision, postgis = result.one()
            if revision != expected_revision() or not postgis:
                return JSONResponse({"status": "not_ready"}, status_code=503)
        return {"status": "ready", "migration": revision}
    except Exception:
        return JSONResponse({"status": "not_ready"}, status_code=503)
