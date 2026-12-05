# SPDX-License-Identifier: Apache-2.0
"""The snapshot's helpers as they were before each did its repeated work once a build (#2951): views.text() and
views.enc() (json.dumps and re.sub on each call), cardruns.epoch() (strptime on each call), and jqv.sort_by(),
jqv.group_by(), rowsview.unique() and jqv.jin() (rowsview.jcmp(), so rank() and isnum(), in each comparison). Kept
so test_snapshot_helpers.py can hold the new ones to their results, and build a snapshot with these in their place
(patched())."""
import calendar
import contextlib
import functools
import json
import re
import sys
import time
import types
from unittest import mock

from pylib import cardruns, rowsview, views
from pylib.cardruns import ISO
from pylib.rowsview import jcmp
from pylib.snapshot import jqv
from pylib.views import Num, jqfloat

key = functools.cmp_to_key(jcmp)


def epoch(s):
    """s as jq's fromdate reads it, or None when it may read otherwise."""
    if isinstance(s, str) and ISO.match(s):
        try:
            return calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))
        except ValueError:
            return None
    return None


def text(s):
    """The string s as jq -c writes it: DEL escaped, a lone surrogate as U+FFFD."""
    return json.dumps(re.sub("[\ud800-\udfff]", "�", s), ensure_ascii=False).replace("\x7f", "\\u007f")


def enc(v):
    """The value v as jq -c writes it."""
    if isinstance(v, dict):
        return "{" + ",".join(f"{text(k)}:{enc(x)}" for k, x in v.items()) + "}"
    if isinstance(v, list):
        return "[" + ",".join(enc(x) for x in v) + "]"
    if isinstance(v, Num):
        return v.text
    if isinstance(v, str):
        return text(v)
    if isinstance(v, float):
        return jqfloat(v)
    return json.dumps(v)


def sort_by(xs, f=lambda x: x):
    """jq's sort_by(f): stable, in jq's order of f's value."""
    return sorted(xs, key=lambda x: key(f(x)))


def group_by(xs, f=lambda x: x):
    """jq's group_by(f): the groups in jq's order of f's value, each in its first order."""
    out = []
    for x in sort_by(xs, f):
        if out and jcmp(f(out[-1][0]), f(x)) == 0:
            out[-1].append(x)
        else:
            out.append([x])
    return out


def unique(vs):
    out = []
    for v in sorted(vs, key=key):
        if not out or jcmp(out[-1], v):
            out.append(v)
    return out


def jin(v, xs):
    """jq's IN(xs[]): v equals one of xs."""
    return any(jcmp(v, x) == 0 for x in xs)


# Each new helper and the old one that stands in its place.
OLD = {cardruns.epoch: epoch, views.text: text, views.enc: enc, jqv.sort_by: sort_by, jqv.group_by: group_by,
       rowsview.unique: unique, jqv.jin: jin}


@contextlib.contextmanager
def patched():
    """The old helpers in place of the new in every loaded module of pylib, wherever a module holds a new one by its
    name (an import binds it there), until the block ends."""
    with contextlib.ExitStack() as stack:
        for m in list(sys.modules.values()):
            if not (getattr(m, "__name__", "") or "").startswith("pylib"):
                continue
            for name, v in list(vars(m).items()):
                old = OLD.get(v) if isinstance(v, types.FunctionType) else None
                if old is not None:
                    stack.enter_context(mock.patch.object(m, name, old))
        yield
