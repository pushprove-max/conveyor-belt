# SPDX-License-Identifier: Apache-2.0
"""The jq meanings the snapshot's port reads its values with (pylib/snapshot/: the port of snapshot(), lib/snapshot.sh),
beside those of pylib/rowsview.py (g, alt, truth, each, jcmp, jadd, fromdate): sort_by, group_by, unique_by, min_by
and max_by in jq's order; todate, strflocaltime and the day of a time; round as jq's (half away from zero); tostring
as jq writes a number; and the regular expressions of jq's test, capture, sub and gsub (jq 1.8's Perl syntax: ^ at
the start of the text only and $ at its end or before a last newline, as Python's own; (?m) and (?s) as Python's). A value jq stops on raises JqError: each caller says what it gives in its place, as the
shell's `|| <fallback>` does."""
from __future__ import annotations

import calendar
import functools
import json
import math
import re
import time

from ..cardruns import isnum
from ..rowsview import (
    JqError,
    alt,
    each,
    fromdate,
    g,
    jadd,
    jcmp,
    jlen,
    jtype,
    keysorted,
    opt,
    truth,
    unique,
)
from ..views import Num, enc, integer, jqfloat, nonumber

__all__ = ["JqError", "add", "alt", "capture", "cut", "day", "each", "enc", "endswith", "floor", "fromdate",
           "fromdate_or", "g", "group_by", "gsub", "isnum", "jadd", "jcmp", "jdiv", "jin", "jlen", "jmax", "jmin",
           "jround", "jtype", "key", "local", "ltrimstr", "max_by", "min_by", "num", "opt", "r4", "rx", "sort_by",
           "startswith", "sub", "test", "todate", "tonumber", "tostring", "truth", "unique", "unique_by", "walk"]

key = functools.cmp_to_key(jcmp)


def num(v, what="value"):
    """A number jq computes with: an error of any other value."""
    if not isnum(v):
        raise JqError(f"{jtype(v)} ({enc(v)[:40]}) is not a number: {what}")
    return v


def sort_by(xs, f=lambda x: x):
    """jq's sort_by(f): stable, in jq's order of f's value (its key worked out once for each x: keysorted())."""
    xs = list(xs)
    got = keysorted(xs, f)
    if got is not None:
        return [x for _, x in got]
    return sorted(xs, key=lambda x: key(f(x)))


def group_by(xs, f=lambda x: x):
    """jq's group_by(f): the groups in jq's order of f's value, each in its first order."""
    xs = list(xs)
    got = keysorted(xs, f)
    if got is not None:
        out = []
        for i, (k, x) in enumerate(got):
            if i and k == got[i - 1][0]:
                out[-1].append(x)
            else:
                out.append([x])
        return out
    out = []
    for x in sorted(xs, key=lambda x: key(f(x))):
        if out and jcmp(f(out[-1][0]), f(x)) == 0:
            out[-1].append(x)
        else:
            out.append([x])
    return out


def unique_by(xs, f):
    """jq's unique_by(f): the first of each group_by(f)."""
    return [x[0] for x in group_by(xs, f)]


def max_by(xs, f):
    """jq's max_by(f): the last of the greatest (None for none)."""
    best = None
    for x in xs:
        if best is None or jcmp(f(x), f(best)) >= 0:
            best = x
    return best


def min_by(xs, f):
    """jq's min_by(f): the first of the least (None for none)."""
    best = None
    for x in xs:
        if best is None or jcmp(f(x), f(best)) < 0:
            best = x
    return best


def jmax(xs):
    return max_by(xs, lambda x: x)


def jmin(xs):
    return min_by(xs, lambda x: x)


def todate(t):
    """jq's todate: epoch seconds as YYYY-MM-DDTHH:MM:SSZ (the fraction dropped)."""
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(math.floor(num(t, "todate"))))


def local(t, fmt):
    """jq's strflocaltime(fmt) of epoch seconds t."""
    return time.strftime(fmt, time.localtime(math.floor(num(t, "strflocaltime"))))


def day(v):
    """The snapshot's day: fromdate | strflocaltime("%Y-%m-%d")."""
    return local(fromdate(v), "%Y-%m-%d")


def fromdate_or(v, d=None):
    """fromdate? // d."""
    try:
        return fromdate(v)
    except JqError:
        return d


def jround(v):
    """jq's round: half away from zero."""
    v = num(v, "round")
    return float(math.floor(v + 0.5) if v >= 0 else -math.floor(-v + 0.5))


def r4(v):
    """. * 10000 | round / 10000."""
    return jround(v * 10000) / 10000


def floor(v):
    return float(math.floor(num(v, "floor")))


def jdiv(a, b):
    """jq's a / b of two numbers (an error of a division by 0)."""
    if num(b, "divisor") == 0:
        raise JqError(f"{enc(a)} and {enc(b)} cannot be divided because the divisor is zero")
    return num(a, "dividend") / b


def tostring(v):
    """jq's tostring: a string as it is, any other value as jq -c writes it."""
    if isinstance(v, str):
        return v
    if isinstance(v, Num):
        return v.text
    if isinstance(v, float) and v == math.floor(v) and abs(v) < 1e17:
        return jqfloat(v)
    return enc(v)


def tonumber(v):
    """jq's tonumber? : the number of a number or a JSON number text, else None."""
    if isnum(v):
        return v
    if isinstance(v, str) and re.fullmatch(r"\s*-?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?\s*", v):
        f = float(v)
        return int(f) if f == int(f) and abs(f) < 2 ** 53 and re.fullmatch(r"\s*-?\d+\s*", v) else f
    return None


def add(xs):
    """jq's add: None of none."""
    out = None
    for x in xs:
        out = jadd(out, x)
    return out


def jin(v, xs):
    """jq's IN(xs[]): v equals one of xs. A string, a whole number, true, false or null is compared directly: only a
    value of its kind can equal it (a whole number one that is neither less nor more, as jcmp() finds it)."""
    if type(v) is str:
        return any(type(x) is str and x == v for x in xs)
    if type(v) is int:
        return any(isnum(x) and not (x < v or x > v) for x in xs)
    if v is None or type(v) is bool:
        return any(x is v for x in xs)
    return any(jcmp(v, x) == 0 for x in xs)


@functools.lru_cache(maxsize=512)
def rx(p, flags=""):
    """A regular expression of jq 1.8 (Oniguruma's Perl syntax) as Python's: \\Z the end or before a last newline, \\z
    the end, (?<n>) a named group, the POSIX classes; flags as jq's: x extended, i ignore case, s single line (^ and $
    as they are already), p single line and . matching a newline too."""
    p = re.sub(r"\(\?<([A-Za-z_]\w*)>", r"(?P<\1>", p).replace("\\Z", "(?=\\n?\\Z)").replace("\\z", "\\Z")
    p = re.sub(r"\\k<([A-Za-z_]\w*)>", r"(?P=\1)", p)
    for k, v in (("space", r"\s"), ("alnum", r"0-9A-Za-z"), ("alpha", "A-Za-z"), ("digit", "0-9"), ("upper", "A-Z"),
                 ("lower", "a-z"), ("punct", r"!-/:-@\[-`{-~"), ("xdigit", "0-9A-Fa-f"), ("blank", r" \t")):
        p = p.replace(f"[:{k}:]", v)
    f = 0
    f |= re.VERBOSE if "x" in flags else 0
    f |= re.IGNORECASE if "i" in flags else 0
    f |= re.DOTALL if "p" in flags else 0
    return re.compile(p, f)


def _text(v):
    if not isinstance(v, str):
        raise JqError(f"{jtype(v)} ({enc(v)[:40]}) cannot be matched, as it is not a string")
    return v


def test(v, p, flags=""):
    return rx(p, flags).search(_text(v)) is not None


def capture(v, p, flags=""):
    """jq's capture: the named groups of the first match (None for no match: jq's empty), an unmatched one null."""
    m = rx(p, flags).search(_text(v))
    return None if m is None else m.groupdict()


def sub(v, p, r, flags=""):
    """jq's sub (with g in flags, gsub): r a string, or a function of the named groups giving one."""
    f = r if callable(r) else (lambda d: r)
    return rx(p, flags.replace("g", "")).sub(lambda m: f(m.groupdict()), _text(v), count=0 if "g" in flags else 1)


def gsub(v, p, r, flags=""):
    return sub(v, p, r, flags + "g")


def ltrimstr(v, s):
    return v[len(s):] if isinstance(v, str) and isinstance(s, str) and v.startswith(s) else v


def startswith(v, s):
    if not isinstance(v, str) or not isinstance(s, str):
        raise JqError("startswith() requires string inputs")
    return v.startswith(s)


def endswith(v, s):
    if not isinstance(v, str) or not isinstance(s, str):
        raise JqError("endswith() requires string inputs")
    return v.endswith(s)


def cut(v, n):
    """jq's .[0:n] of a string (by code points), null of null."""
    if v is None:
        return None
    if not isinstance(v, (str, list)):
        raise JqError(f"cannot index {jtype(v)} with object")
    return v[:n]


def walk(v, f):
    """jq's walk(f): f of each value, the innermost first."""
    if isinstance(v, list):
        v = [walk(x, f) for x in v]
    elif isinstance(v, dict):
        v = {k: walk(x, f) for k, x in v.items()}
    return f(v)


def loads(s):
    """A JSON text as jq reads it (pylib.views' numbers: a literal it passes on is written as it was read), ValueError
    when it does not read."""
    return json.loads(s, parse_float=Num, parse_int=integer, parse_constant=nonumber)


def timegm(s):
    return calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))
