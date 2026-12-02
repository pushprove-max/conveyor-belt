# SPDX-License-Identifier: Apache-2.0
"""The arguments of a call of pylib/claim/state.py, as lib/claim.sh sends them: each reader takes the one shape it
knows and refuses any other (Refused), naming the argument or the line."""
import json
import re

ID = re.compile(r"[A-Za-z0-9._-]+")
PID = re.compile(r"[1-9][0-9]*")
DIGITS = re.compile(r"[0-9]+")
NUM = re.compile(r"[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?")
KIND = re.compile(r"fixing|fix|red|")


class Refused(Exception):
    """A call this module does not understand: its message names the argument and what it was."""


def js(text, what, kind):
    """The JSON argument what, of kind (dict or list); Refused naming it when it is not."""
    try:
        v = json.loads(text)
    except ValueError:
        v = None
    if not isinstance(v, kind):
        raise Refused(f"{what}: not a JSON {kind.__name__}: {text[:200]!r}")
    return v


def word(text, what, pattern=ID):
    """The argument what, which pattern matches whole; Refused naming it when it does not."""
    if not pattern.fullmatch(text):
        raise Refused(f"{what}: not of the form {pattern.pattern}: {text[:200]!r}")
    return text


def waitarg(text):
    """claim()'s wait: {on: <card>, ...}, or {past: [<card>...], fit: [<card>...]}."""
    w = js(text, "wait", dict)
    ids = [w.get(k, []) for k in ("past", "fit")]
    if not (ID.fullmatch(w["on"]) if isinstance(w.get("on"), str) else
            "on" not in w and all(isinstance(l, list) and all(isinstance(x, str) for x in l) for l in ids)):
        raise Refused(f"wait: neither {{on: <card>, ...}} nor {{past: [<card>...], fit: [<card>...]}}: {text[:200]!r}")
    return w


def two(text, a, b):
    """The two lines of stdin, a then b; Refused naming both when there are not two."""
    t = text.split("\n")
    if t[-1:] == [""]:
        t.pop()
    if len(t) != 2:
        raise Refused(f"stdin: not two lines, {a} and {b}, but {len(t)}")
    return t


def pair(text):
    """claim()'s stdin: its files (a JSON list), then its wait (waitarg()), a line each. Not arguments: either may be
    over 128 KiB (a wait on 2,000 long paths), and one argument that long fails to start a program on Linux."""
    p, w = two(text, "the files", "the wait")
    return js(p, "paths", list), waitarg(w)


def rdyarg(text):
    """orderfix()'s "<card>\\t<since>" lines, as {card: since}; Refused naming the first line of another form."""
    out = {}
    for n, line in enumerate(text.split("\n"), 1):
        c, _, s = line.partition("\t")
        if line and not (ID.fullmatch(c) and NUM.fullmatch(s)):
            raise Refused(f"rdy line {n}: not <card> TAB <seconds>: {line[:200]!r}")
        out.update({c: float(s)} if line else {})
    return out
