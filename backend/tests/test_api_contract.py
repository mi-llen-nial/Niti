"""Verify published error schemas and safe request diagnostics through the real app."""

import logging
from uuid import UUID, uuid4

import httpx
import pytest

from app.main import app


@pytest.mark.asyncio
async def test_canonical_client_request_id_matches_response_error_and_safe_log(caplog):
    request_id = str(uuid4())
    logger = logging.getLogger("findudu.api")
    logger.addHandler(caplog.handler)
    try:
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            response = await client.get("/unknown", headers={"X-Request-ID": request_id})
    finally:
        logger.removeHandler(caplog.handler)
    assert response.status_code == 404
    assert response.headers["X-Request-ID"] == response.json()["error"]["request_id"] == request_id
    assert f"request id={request_id} " in caplog.text


@pytest.mark.asyncio
@pytest.mark.parametrize("header", [None, "private-request-marker@example.com", "A" * 36, "7F5358FD-82E4-4E70-AE54-6F9BD6F339BE", "7f5358fd82e44e70ae546f9bd6f339be"])
async def test_noncanonical_request_id_is_replaced_without_logging_input(header, caplog):
    logger = logging.getLogger("findudu.api")
    logger.addHandler(caplog.handler)
    try:
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            response = await client.get("/health/live", headers={"X-Request-ID": header} if header else {})
    finally:
        logger.removeHandler(caplog.handler)
    request_id = response.headers["X-Request-ID"]
    assert response.status_code == 200
    assert str(UUID(request_id)) == request_id and UUID(request_id).version == 4
    assert request_id != header
    if header:
        assert header not in caplog.text


@pytest.mark.asyncio
@pytest.mark.parametrize("chunked", [False, True])
async def test_request_body_limit_rejects_large_stream_before_validation(chunked):
    async def stream():
        yield b"x" * (70 * 1024)
        yield b"y" * (70 * 1024)

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        response = await client.post(
            "/v1/auth/email/request", content=stream() if chunked else b"x" * (129 * 1024)
        )
    assert response.status_code == 413
    assert response.json()["error"]["code"] == "request_too_large"
    assert response.json()["error"]["request_id"] == response.headers["X-Request-ID"]


@pytest.mark.asyncio
async def test_error_envelope_matches_openapi_and_logs_only_safe_code(caplog):
    logger = logging.getLogger("findudu.api")
    assert logger.isEnabledFor(logging.INFO)
    assert not logger.propagate
    assert len([handler for handler in logger.handlers if handler.get_name() == "findudu-api"]) == 1
    assert not logging.getLogger("httpx").isEnabledFor(logging.INFO)
    assert not logging.getLogger("httpcore").isEnabledFor(logging.DEBUG)
    logger.addHandler(caplog.handler)
    try:
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test"
        ) as client:
            malformed = await client.post(
                "/v1/auth/email/request?private-query=must-not-log", json={"email": "private-invalid-value"}
            )
            unauthorized = await client.get("/v1/me")
            missing = await client.get("/unknown-private-path?secret=must-not-log")
    finally:
        logger.removeHandler(caplog.handler)
    for response, code in [
        (malformed, "validation_error"),
        (unauthorized, "authentication_required"),
        (missing, "not_found"),
    ]:
        error = response.json()["error"]
        assert error["code"] == code
        assert error["request_id"] == response.headers["X-Request-ID"]
        assert "field_errors" in error
        assert f"error_code={code}" in caplog.text
    assert "must-not-log" not in caplog.text
    assert "private-invalid-value" not in caplog.text
    assert "unknown-private-path" not in caplog.text
    assert "private-invalid-value" not in malformed.text
    schema = app.openapi()
    for path, method, status in [("/v1/auth/email/request", "post", "422"), ("/v1/me", "get", "401")]:
        assert schema["paths"][path][method]["responses"][status]["content"]["application/json"][
            "schema"
        ] == {"$ref": "#/components/schemas/ErrorEnvelope"}


@pytest.mark.asyncio
async def test_avatar_upload_limit_and_private_error_body(caplog):
    marker = "private-avatar-content"
    permitted = {"image": marker + "a" * (180 * 1024)}
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        unauthorized = await client.put("/v1/me/avatar", json=permitted)
        assert unauthorized.status_code == 401
        oversized = await client.put("/v1/me/avatar", json={"image": marker + "a" * (384 * 1024)})
        assert oversized.status_code == 413 and oversized.json()["error"]["code"] == "request_too_large"
    assert marker not in unauthorized.text + oversized.text + caplog.text


@pytest.mark.asyncio
@pytest.mark.parametrize("method,path", [("POST", "/v1/cases"), ("PATCH", "/v1/cases/" + str(UUID(int=7)))])
async def test_five_photo_envelope_budget_is_limited_to_case_writes(method, path):
    # Each input is the same length as a canonical 192 KiB JPEG in base64.
    five = {"photos": ["A" * 262144] * 5}
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        assert (await client.request(method, path, json=five)).status_code == 401
        async def stream():
            for _ in range(13):
                yield b"x" * (128 * 1024)
        oversized = await client.request(method, path, content=stream())
        assert oversized.status_code == 413 and oversized.json()["error"]["code"] == "request_too_large"
        assert (await client.post("/v1/auth/email/request", json=five)).status_code == 413


def test_comment_contract_exposes_likes_only_and_keeps_legacy_zero_count():
    schemas = app.openapi()["components"]["schemas"]
    for schema, field in [("CommentReactionUpdate", "reaction"), ("CommentDTO", "viewer_reaction")]:
        assert schemas[schema]["properties"][field]["anyOf"] == [
            {"type": "string", "const": "like"}, {"type": "null"},
        ]
    assert schemas["CommentDTO"]["properties"]["dislike_count"]["const"] == 0
