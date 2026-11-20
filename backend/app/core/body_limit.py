"""Bound HTTP request memory even when the hosting provider has no custom proxy."""

import re
from uuid import uuid4
from starlette.responses import JSONResponse


class RequestBodyLimit:
    def __init__(self, app, maximum: int = 128 * 1024):
        self.app, self.maximum = app, maximum

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)

        path = scope["path"]
        case_write = (scope["method"] == "POST" and path == "/v1/cases") or (
            scope["method"] == "PATCH" and re.fullmatch(r"/v1/cases/[0-9a-fA-F-]{36}", path)
        )
        maximum = 1024 * 1024 if case_write else self.maximum

        async def reject():
            state = scope.setdefault("state", {})
            state["error_code"] = "request_too_large"
            await JSONResponse(
                {
                    "error": {
                        "code": "request_too_large",
                        "message": "Превышен размер запроса",
                        "field_errors": {},
                        "request_id": state.setdefault("request_id", str(uuid4())),
                    }
                },
                status_code=413,
            )(scope, receive, send)

        for name, value in scope["headers"]:
            if name.lower() == b"content-length":
                try:
                    if int(value) > maximum:
                        return await reject()
                except ValueError:
                    pass  # The counted stream remains authoritative.
        body = bytearray()
        while True:
            message = await receive()
            if message["type"] == "http.disconnect":
                return
            chunk = message.get("body", b"")
            if len(body) + len(chunk) > maximum:
                return await reject()
            body.extend(chunk)
            if not message.get("more_body", False):
                break
        consumed = False

        async def replay():
            nonlocal consumed
            if not consumed:
                consumed = True
                return {"type": "http.request", "body": bytes(body), "more_body": False}
            return await receive()

        await self.app(scope, replay, send)
