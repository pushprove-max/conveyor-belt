# SPDX-License-Identifier: Apache-2.0
"""Released but held (stop.py reply, through unreported.py): a split part that is still held by its issue's hold, where
that issue has a release on record later than the hold. The owner's yes on the issue did not reach the part (an owner's
release of a split issue that saved nothing for its parts, #3230), so the Foreman's reply is refused until it takes a
step on the part: `control release <card id>` (`control release <n>` for a part filed as GitHub issue #n), a new hold
by the owner's order (`control hold <card id>`, `control hold <n>`), or a question to the owner that names the card id
(for #n: its project and #n, as `alpha #12`, or its repository, as `owner/alpha#12`).
A split part is a card with no GitHub issue named "Split part of #<issue>" (rules.splitissues off), or a held GitHub
issue that the last split line of <issue> in the card records filed (rules.splitissues on, splitplace(),
lib/slices.sh). A part held for its own reason is left out: it waits for the owner's yes to a visible change (health's
waiting list), it waits on another card (_waits()), or the owner held it at or after the issue's release (a card's
heldat, testcardact(), lib/testcardact.sh; an issue's time in Held or owned, moved.json, movedhold(), lib/control.sh).
What must stay true: a part is kept out for a wait only while the pick, reading now, also holds it back for that wait.
So the wait is the waitsFor of a snapshot built after this check began (freshwaits(): `snapshot --fresh`), none for
an entry `control force` lets past it (forced), which reads
the card records, the open issues and their `Depends on:` lines as the pick does; no copy of that reading is made here.
A snapshot that is not built keeps no part out, and the part is named: the Foreman's step on it is safe, while a wait
taken on trust can hide a release for hours."""
from __future__ import annotations

import shlex
from contextvars import ContextVar

from ..cardruns import epoch
from ..snapshot.cards import PART
from ..snapshot.jqv import loads
from . import common


def _released_at(ctl, n):
    """The time the control record's released gives issue n (a time, or {at, ...} for an issue not the owner's), or
    None."""
    rel = ctl.get("released") if isinstance(ctl, dict) else None
    v = rel.get(str(n)) if isinstance(rel, dict) else None
    v = v.get("at") if isinstance(v, dict) else v
    return epoch(v)


def _waits(waits, kind, key):
    """Whether the part key of kind ("cards", by its card id, or "issues", by "<n>") waits on another card or issue: its
    waitsFor in waits (freshwaits()'s) is a list that is not empty. A part that waits does not name, and any part with waits None, waits on nothing."""
    w = waits.get(kind) if isinstance(waits, dict) else None
    v = w.get(key) if isinstance(w, dict) else None
    return isinstance(v, list) and v != []


def _cards(cards, ctl, waiting, waits):
    """released_held()'s parts of the record of the cards with no GitHub issue."""
    es = cards.get("cards") if isinstance(cards, dict) else None
    out = []
    for e in es if isinstance(es, list) else []:
        if not isinstance(e, dict) or e.get("held") is not True or e.get("filedheld") is not True:
            continue
        m = PART.fullmatch(e["label"]) if isinstance(e.get("label"), str) else None
        cid = e.get("id")
        n = int(m.group(1)) if m else 0
        if not m or not isinstance(cid, str) or e.get("parent") not in (None, n):
            continue
        rel = _released_at(ctl, n)
        hold = epoch(e["heldat"] if isinstance(e.get("heldat"), str) else e.get("time"))
        if rel is None or hold is None or rel <= hold:
            continue
        if cid in waiting or e.get("card") in waiting or _waits(waits, "cards", cid):
            continue
        out.append((cid, n))
    return out


def _issues(ctl, moved, splits, waiting, waits):
    """released_held()'s parts filed as GitHub issues: (s, n) of each issue s that the control record holds and the
    last split line of issue n (splits: [{issue: n, filed: [s, ...]}]) filed. Its hold, from its entry in moved.json
    (moved) in Held ("col" "held" with no time it left): the later of "at", since when it is there, and "owned", the
    owner's last hold of it, which a hold of an issue there already dates in place of "at" (movedhold())."""
    held = ctl.get("held") if isinstance(ctl, dict) else None
    held = {s for s in held if isinstance(s, int) and not isinstance(s, bool)} if isinstance(held, list) else set()
    out = []
    for x in splits if isinstance(splits, list) else []:
        n = x.get("issue") if isinstance(x, dict) else None
        filed = x.get("filed") if isinstance(x, dict) else None
        if not isinstance(n, int) or not isinstance(filed, list):
            continue
        rel = _released_at(ctl, n)
        for s in filed:
            if s not in held or s == n or not isinstance(s, int) or isinstance(s, bool):
                continue
            m = moved.get(str(s)) if isinstance(moved, dict) else None
            m = m if isinstance(m, dict) and m.get("col") == "held" and m.get("left") is None else {}
            hold = max([t for t in (epoch(m.get("at")), epoch(m.get("owned"))) if t is not None], default=None)
            if rel is None or hold is None or rel <= hold or f"#{s}" in waiting or _waits(waits, "issues", str(s)):
                continue
            out.append((s, n))
    return out


def released_held(cards, ctl, waiting=(), moved=None, splits=(), waits=None):
    """[(part, issue)] of each split part held as it was filed, by the hold it took from its issue, whose issue n has
    a release in the control record ctl later than its hold. part: a card id, or the number s of a part filed as GitHub
    issue s. cards: the record of the cards with no GitHub issue ({cards: [...]}); a part there is held and filedheld,
    named "Split part of #n" (its parent n or none) and held since heldat (the owner's last hold of the card) when it
    has one, else since the time it was filed. moved, splits: _issues()'s. waiting: the card ids, and "#<n>" refs, that
    wait for the owner's yes; waits: _waits()'s. A part with no time that reads is left out: a release cannot be said
    to come after it."""
    return _cards(cards, ctl, waiting, waits) + _issues(ctl, moved, splits, waiting, waits)


# Of the record's state folder, a line each, null for one that is not there or does not read: the control record, the
# record of the cards with no GitHub issue, moved.json (each issue's time in Held), and the last split line of each
# issue in the ended list and the card records ([{issue, filed}]).
HOSTREAD = ('{ jq -c . "$s/control.json" 2>/dev/null || echo null; } && '
            '{ jq -c . "$s/testactions/cards.json" 2>/dev/null || echo null; } && '
            '{ jq -c . "$s/moved.json" 2>/dev/null || echo null; } && '
            '{ { grep -hE \'"step": ?"split"\' "$s/archive/ended.jsonl" "$s/cards.jsonl" 2>/dev/null || :; } | jq -cs '
            '\'[.[] | select(.step == "split" and (.issue | type) == "number")] | group_by(.issue) '
            '| map(last | select((.split | type) == "object" and (.split.filed | type) == "array") '
            '| {issue, filed: .split.filed})\' '
            '2>/dev/null || echo null; }')


def hostread(main):
    """{ctl, cards, moved, splits} (HOSTREAD's) of the state folder of the record's host, where ask runs; None when it
    does not read."""
    cmd = f'{common.engine_at(main)} && s=$(CONVEYOR_MAIN={shlex.quote(main)} bash "$e" state-dir) && [ -n "$s" ] && {HOSTREAD}'
    rc, out = common.askrun(cmd, 10)
    xs = out.split("\n") if rc == 0 else []
    keys = ("ctl", "cards", "moved", "splits")
    try:
        vs = [loads(x) for x in xs[:len(keys)]] if len(xs) >= len(keys) else None
    except ValueError:
        return None
    return dict(zip(keys, vs)) if vs else None


def _parse_waits(out):
    """_waits()'s waits from a snapshot JSON string, or None when it does not parse."""
    try:
        q = loads(out).get("queue")
    except (ValueError, AttributeError):
        return None
    if not isinstance(q, dict):
        return None
    cs, hs = q.get("cards"), q.get("holding")

    def w(e):
        # An entry `control force` lets past its open dependencies (forced: true, kept with its waitsFor, queue() and
        # cards() of snapshot/cards.py) waits on nothing for the pick, so it waits on nothing here.
        return [] if e.get("forced") is True else e.get("waitsFor")
    return {"cards": {e["card"]: w(e) for e in cs if isinstance(e, dict) and isinstance(e.get("card"), str)}
            if isinstance(cs, list) else {},
            "issues": {str(e["issue"]): w(e) for e in hs if isinstance(e, dict) and isinstance(e.get("issue"), int)}
            if isinstance(hs, list) else {}}


_SNAP: ContextVar[list[str] | None] = ContextVar("relheld_snap", default=None)


def freshwaits(repo, main):
    """_waits()'s waits, {cards: {<card id>: waitsFor}, issues: {"<n>": waitsFor}}, of the queue (its cards and its
    holding) of a snapshot of record repo built after this call (`snapshot --fresh`: one built before it can predate a
    `control depends`, a landing or a shut); None when the snapshot times out or does not read."""
    # Allow for a minute-long build already holding the lock, our own fresh build and the host round trip.
    rc, out = common.ask(repo, main, "snapshot", "--fresh", limit=max(180, common.ask_limit()))
    waits = _parse_waits(out) if rc == 0 else None
    sink = _SNAP.get()
    if waits is not None and sink is not None:
        sink.append(out)
    return waits


# Kept for locked test_idle.py:562 (bugfix-test-lock) which restores the real freshwaits via relheld._FRESHWAITS.
_FRESHWAITS = freshwaits


def found(r):
    """released_held()'s [(part, issue)] of project r, [] when its record does not read. A part that health lists as
    waiting for the owner's yes, or that a fresh snapshot shows waiting on another card or issue (freshwaits()), is
    left out; both are read only for a project with such a part."""
    m = common.recmain(r)
    h = hostread(m) if m else None
    if h is None:
        return []
    out = released_held(h["cards"], h["ctl"], (), h["moved"], h["splits"])
    if out:
        w = (common.blocked_now([r], both=True) or {}).get("waiting")
        rows = w.get(r) if isinstance(w, dict) else None
        ids = {y for x in rows if isinstance(x, dict) for y in (x.get("card"), x.get("ref"))} if isinstance(rows, list) else set()
        out = released_held(h["cards"], h["ctl"], ids, h["moved"], h["splits"], freshwaits(r, m))
    return out


def name(c):
    """A part's name in a line: its card id, or "#<s>" for a part filed as GitHub issue s."""
    return c if isinstance(c, str) else f"#{c}"


def names(r):
    """The names (name()) of the released-but-held parts of project r (found()), in order: the idle row's (idle.py
    idlerow())."""
    return [name(c) for c, _ in found(r)]


def names_snap(r):
    """(names, fresh_snap): the released-but-held part names of project r and, when freshwaits() built a fresh
    snapshot, its raw JSON text (None otherwise), so idle checks read the newer snapshot rather than one predating a
    `control resume` during freshwaits()."""
    got: list[str] = []
    tok = _SNAP.set(got)
    try:
        return [name(c) for c, _ in found(r)], (got[-1] if got else None)
    finally:
        _SNAP.reset(tok)


def lines(repos):
    """("<repo>: not yet reported: released but held <part> (issue #<n>)", repo, card id, s) of each released-but-held
    part of the projects repos (found()), in order: card id "" and s its number for a part filed as GitHub issue s
    ("#<s>" in the line), s "" for a card."""
    return [(f"{r}: not yet reported: released but held {name(c)} (issue #{n})", r,
             c if isinstance(c, str) else "", "" if isinstance(c, str) else str(c)) for r in repos for c, n in found(r)]


def refusal(left):
    """The refusal of a stop that leaves the lines left (lines()'s) not reported, "" with none."""
    return (f"A card whose issue was released is still held: {'; '.join(left)}. Before the turn ends, take a step on "
            "each one: release it with `control release <card id>` (`control release <n>` for #<n>), hold it again by "
            "the owner's order with `control hold <card id>` (`control hold <n>`), or ask the owner about it with "
            "AskUserQuestion, naming the card by its card id (#<n> by its project and number, as `<project> #<n>`). A "
            "plan to do it later is not a step.") if left else ""
