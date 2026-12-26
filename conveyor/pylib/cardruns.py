#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""How the engine's Python readers take a time and a number as jq does: epoch() (jq's fromdate of a time the engine
writes) and isnum() (a JSON number); Memo, a string's result kept for one build. The snapshot's card runs, made again only for the issues whose cards changed,
are snapshot/runskept.py's cardruns()."""
from __future__ import annotations

import calendar
import contextvars
import json
import re
import time
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from typing import TypeIs

ISO =re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\Z")
MEMO_MAX = 200_000
MISS = object()
MEMOS: list[Memo] = []
record_objects: contextvars.ContextVar[dict | None] = contextvars.ContextVar("record_objects", default=None)


def record(line):
    """During a snapshot, share even the lines decoded while bringing the state indexes up to date."""
    cache = record_objects.get()
    if cache is None:
        return json.loads(line)
    from . import views
    cache.setdefault(line, MISS)
    return views.loads(line)


class Memo(dict):
    """A memo of one build: a string's result, worked out once (epoch(), views.text()). At most limit entries: put()
    empties it when it is full. Nothing is kept on disk; fresh() empties every memo when a build starts."""

    def __init__(self, limit=MEMO_MAX):
        super().__init__()
        self.limit = limit
        MEMOS.append(self)

    def put(self, k, v):
        if len(self) >= self.limit:
            self.clear()
        self[k] = v
        return v


def fresh():
    """Empties every memo, so a build keeps nothing of the one before it (the daemon builds in one process)."""
    for m in MEMOS:
        m.clear()


EPOCHS = Memo()


def epoch(s):
    """s as jq's fromdate reads it, or None when it may read otherwise (each string worked out once: EPOCHS)."""
    if not isinstance(s, str):
        return None
    t = EPOCHS.get(s, MISS)
    return EPOCHS.put(s, readepoch(s)) if t is MISS else t


def readepoch(s):
    if ISO.match(s):
        try:
            return calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))
        except ValueError:
            return None
    return None


def isnum(v) -> TypeIs[int | float]:
    """Whether v is a JSON number (jq's numbers): an int or a float, never a bool."""
    return isinstance(v, (int, float)) and not isinstance(v, bool)
