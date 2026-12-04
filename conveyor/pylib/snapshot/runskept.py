# SPDX-License-Identifier: Apache-2.0
"""The snapshot's per-card figures (metrics.cardruns()), made again only for the issues whose cards changed, from a
summary kept beside the card records (<state>.cardruns), as pylib/cardruns.py keeps it for the shell's build: each
build measured every card of the history again, and grew with the card count.

What metrics.runs() makes of a card reads only the cards of its issue, and of the rest only: the samples (slot(): each
card's count of samples, and of full samples, and the wait causes they name for its issue, from its issue's creation
to its pick), now (only when a card of the issue is open, or blocked and not retried: opened()), every and yes. So the
cards of an issue are measured only when their lines, or what they read of those, changed since the last build; the
rest are taken from the summary. The summary is a line `<key> <sha256 of the rest>` (key: the code, every and yes),
then `<the issue's key> TAB <card> TAB <waits> TAB <waits>` a card; any other summary is not used. When two issues
share a card name, every card is one issue (metrics.runsof() reads the cards by name across issues then)."""
import contextlib
import functools
import hashlib
import os

from .. import views
from ..cardruns import isnum
from . import metrics
from .jqv import enc, fromdate, fromdate_or, g, tostring


def issuekey(v):
    """The issue as jq compares it: 1 and 1.0 are one issue."""
    return ("n", float(v)) if isnum(v) else ("v", enc(v))


@functools.cache
def code():
    """The sum of the code that measures the cards (metrics.py) and of this module."""
    h = hashlib.sha256()
    for p in (metrics.__file__, __file__):
        with open(p, "rb") as fh:
            h.update(fh.read())
    return h.hexdigest()


def slot(c, sm):
    """What metrics.cardm() reads of the samples sm for the card c: None when it reads none; else its counts of the
    samples and of the full ones from its issue's creation to its pick, and the wait causes its issue's samples name
    in that time."""
    log = g(c, "x", "log") or []
    p = log[0] if log else {}
    cr = fromdate_or(p.get("created")) if isinstance(p, dict) else None
    pk = fromdate(c.get("startedAt"))
    if cr is None or cr > pk:
        return None
    return [metrics.pos(sm.st, pk + 0.5) - metrics.pos(sm.st, cr - 0.5), metrics.pos(sm.sf, pk + 0.5) - metrics.pos(sm.sf, cr - 0.5),
            [[w["t"], w["why"]] for w in sm.sw.get(tostring(c.get("issue")), []) if cr <= w["t"] <= pk]]


def opened(c):
    """Whether what metrics.runs() makes of the card c reads now: it has not ended, or is blocked and not retried."""
    x = c.get("x")
    return not isinstance(x, dict) or x.get("endAt") is None or (c.get("step") == "blocked" and x.get("retried") in (None, False))


def grouped(cs, key, now, sm):
    """(the key of each card's group, by its place in cs; the cards of each group key, by place): a group is an
    issue's cards, or every card when two issues share a card name. A group's key sums what its cards read."""
    groups, names = {}, {}
    for i, c in enumerate(cs):
        gk = issuekey(c.get("issue"))
        groups.setdefault(gk, []).append(i)
        names.setdefault(enc(c.get("card")), set()).add(gk)
    if any(len(v) > 1 for v in names.values()):
        groups = {("all",): list(range(len(cs)))}
    of, byk = [""] * len(cs), {}
    for ix in groups.values():
        h = hashlib.sha256(key.encode())
        if any(opened(cs[i]) for i in ix):
            h.update(b"now " + enc(now).encode())
        for i in ix:
            h.update(("\n" + enc(cs[i]) + "\n" + enc(slot(cs[i], sm))).encode("utf-8", "surrogateescape"))
        byk[h.hexdigest()] = ix
        for i in ix:
            of[i] = h.hexdigest()
    return of, byk


def readkept(kept, key):
    """The summary at kept: {group key: [(card, waits, waits) as JSON texts]}; empty when it is not there, has
    another key or its sum is not its body's."""
    was = {}
    try:
        with open(kept, "rb") as fh:
            head, body = fh.readline().split(), fh.read()
        if head == [key.encode(), hashlib.sha256(body).hexdigest().encode()]:
            for ln in body.decode("utf-8", "surrogateescape").split("\n")[:-1]:
                k, c, w1, w2 = ln.split("\t")
                was.setdefault(k, []).append((c, w1, w2))
    except (OSError, ValueError):
        return {}
    return was


def keep(kept, key, now):
    """The summary now written to kept, through a file of its own and one rename: a build beside this one never
    reads half of it."""
    body = "".join(f"{k}\t{c}\t{w1}\t{w2}\n" for k, v in now.items() for c, w1, w2 in v).encode("utf-8", "surrogateescape")
    tmp = f"{kept}.{os.getpid()}"
    try:
        with open(tmp, "wb") as fh:
            fh.write(f"{key} {hashlib.sha256(body).hexdigest()}\n".encode() + body)
        os.replace(tmp, kept)
    except OSError:
        with contextlib.suppress(OSError):
            os.unlink(tmp)


def cardruns(f, cs, now, smp, every, yes):
    """metrics.cardruns() of the priced cards cs, each issue's cards taken from the summary <state>.cardruns while
    what they read is as it was. Each value is read back from its JSON text, so a build from the summary and one
    from scratch give the same values."""
    kept = f.state + ".cardruns"
    key = hashlib.sha256(enc([code(), every, yes]).encode()).hexdigest()
    of, byk = grouped(cs, key, now, metrics.Samples(smp, every))
    was = readkept(kept, key)
    todo = sorted(i for k, ix in byk.items() if len(was.get(k, [])) != len(ix) for i in ix)
    made = {}
    for i, (c, w1, w2) in zip(todo, metrics.runs([cs[i] for i in todo], now, smp, every, yes)):
        made.setdefault(of[i], []).append((enc(c), enc(w1), enc(w2)))
    now_ = {k: made.get(k) or was[k] for k in byk}
    if made or set(was) != set(now_):
        keep(kept, key, now_)
    left = {k: iter(v) for k, v in now_.items()}
    got = [next(left[of[i]]) for i in range(len(cs))]
    out = [views.parse(c, f"a card of {kept}") for c, _, _ in got]
    w1s, w2s = ([w for t in got for w in views.parse(t[n], f"the waits of a card of {kept}")] for n in (1, 2))
    return out, w1s + w2s
