# SPDX-License-Identifier: Apache-2.0
"""Shared HTTP fake helpers for pylib unit tests: no cases of its own.

A test file imports it as `pylib.tests.httphelp` and lists `# unit: conveyor/pylib/tests/httphelp.py`
so conveyor/unit/unit.sh re-runs it when this module changes.
"""
from __future__ import annotations

import email.message
import io
import json
import urllib.error
from typing import Any


class FakeResponse:
    def __init__(self, body: Any, headers: dict[str, str] | None = None, status: int = 200) -> None:
        raw = body if isinstance(body, (bytes, bytearray)) else json.dumps(body).encode("utf-8")
        self._buf = io.BytesIO(raw)
        self.headers = headers or {}
        self.status = status

    def read(self, n: int = -1) -> bytes:
        return self._buf.read(n)

    def __enter__(self):
        return self

    def __exit__(self, *_exc: object) -> None:
        return None


def http_error(url: str, code: int, body: str, headers: dict[str, str] | None = None) -> urllib.error.HTTPError:
    msg = email.message.Message()
    for key, value in (headers or {}).items():
        msg[key] = value
    return urllib.error.HTTPError(url, code, "Error", msg, io.BytesIO(body.encode("utf-8")))


class OpenerRecorder:
    def __init__(self, handler) -> None:
        self._handler = handler
        self.requests: list[tuple[str, str, dict[str, str], Any]] = []
        self.handlers: list[Any] = []

    def build(self, *handlers):
        self.handlers.extend(handlers)
        recorder = self

        class _Opener:
            def open(self, req, timeout=None):
                body = json.loads(req.data.decode("utf-8")) if req.data is not None else None
                headers = {k.lower(): v for k, v in req.header_items()}
                recorder.requests.append((req.get_method(), req.full_url, headers, body))
                return recorder._handler(req.get_method(), req.full_url, headers, body, timeout)

        return _Opener()
