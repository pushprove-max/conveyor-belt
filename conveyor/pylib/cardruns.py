#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""How the engine's Python readers take a time and a number as jq does: epoch() (jq's fromdate of a time the engine
writes) and isnum() (a JSON number). The snapshot's card runs, made again only for the issues whose cards changed,
are snapshot/linesum.py's runs()."""
from __future__ import annotations

import calendar
import re
import time
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from typing import TypeIs

ISO =re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\Z")


def epoch(s):
    """s as jq's fromdate reads it, or None when it may read otherwise."""
    if isinstance(s, str) and ISO.match(s):
        try:
            return calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))
        except ValueError:
            return None
    return None


def isnum(v) -> TypeIs[int | float]:
    """Whether v is a JSON number (jq's numbers): an int or a float, never a bool."""
    return isinstance(v, (int, float)) and not isinstance(v, bool)
