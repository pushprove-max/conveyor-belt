# SPDX-License-Identifier: Apache-2.0
"""foreman.sh live: the live summary, at most a cap of bytes of whole lines, apart from "unavailable" lines, which
always print. For each of the Foreman's records (common.mine) its Conveyor snapshot (one read of it: its time is on
the first line; loop, state, in flight, blocked, waiting on the owner's yes, after a card or before its build, waits
for a lane, held cards with no issue, push), and the open decisions of each record's ledger
(.claude/metrics/decisions.jsonl of common.ledger), newest first. A source that cannot be read is one "unavailable" line saying why: no stale or guessed value."""
import contextlib
import io
import os
import re
import shutil
import tempfile
import threading

from ..snapshot.acts import Bad, values
from ..snapshot.jqv import (
    JqError,
    alt,
    cut,
    fromdate_or,
    g,
    group_by,
    gsub,
    jlen,
    sort_by,
    tostring,
    truth,
)
from . import common, run, watch_record
from .common_filing import ask


def why(rc, said):
    """The last 200 bytes of what a source said (its whitespace squeezed), else what its exit means."""
    b = re.sub(rb"[ \t\n\v\f\r]+", b" ", said.encode("utf-8", "surrogateescape"))[-200:]
    b = b.removeprefix(b" ").removesuffix(b" ")
    if b:
        return b.decode("utf-8", "surrogateescape")
    return "no answer in time" if rc == 124 else f"exit {rc}"


def one(v):
    """A value on one line, cut at 160 characters."""
    return cut(gsub(tostring(v), r"\s+", " "), 160)


def ref(c):
    """A card by its issue, a main-red fix card (issue 0) by its name, "Main is red (<commit>)"."""
    n = g(c, "name")
    return n if isinstance(n, str) else "#" + tostring(g(c, "issue"))


def lanebusy(repo, v, stale=False):
    """A line for each item of the snapshot v's queue.laneBusy (lanebusy(), snapshot/snapbelt.py): the kinds queued that
    wait only because every lane that takes them holds a card. No line when the list is empty or missing (an older
    engine), so a queue that does not start is read as a wait, not a fault. A kept snapshot built before the control
    record's last change (controlNewer: snapprint(), commands/snapshot.sh), or a saved fallback snapshot read after a
    failed ask (stale), reports the wait and lending in the past tense so a later `control lanes lend on` is not
    described as waiting or off now."""
    q = v.get("queue") if isinstance(v, dict) else None
    lb = q.get("laneBusy") if isinstance(q, dict) else None
    ctl = isinstance(v, dict) and v.get("controlNewer") is True
    old = ctl or stale
    out = []
    for x in lb if isinstance(lb, list) else []:
        if not isinstance(x, dict):
            continue
        ln = x.get("lanes") if isinstance(x.get("lanes"), list) else []
        kd = tostring(x.get("kind"))
        lanes = ", ".join("Card " + tostring(n) for n in ln)
        if old:
            tail = "; the control record changed after it" if ctl else ""
            out.append(f"{repo} waited for a lane when the snapshot was made: {tostring(x.get('count'))} {kd} card(s); "
                       f"{lanes} took {kd} and were busy; lending was off{tail}")
        else:
            out.append(f"{repo} waits for a lane: {tostring(x.get('count'))} {kd} card(s); "
                       f"{lanes} take {kd} and are busy; lending is off")
    return out


HELDMAX = 20  # the held cards the summary names


def heldcards(repo, v, now):
    """The lines of the held cards with no GitHub issue (the snapshot v's queue.cards held, less one on its belt), one a
    card, "held cards: <card> (<kind>, held <n> d[, its file changed on main <date>])" (fileChanged: parts.fufiles(),
    snapshot/parts.py), oldest first, HELDMAX at most and then a line "held cards: and <n> more". A line a card, so
    the live summary's byte cap cuts the newest cards and never all of them. A held issue is never a queued card: the
    held line names it. [] when there is no such card."""
    q = v.get("queue") if isinstance(v, dict) else None
    qc = q.get("cards") if isinstance(q, dict) else None
    on = {g(c, "card") for c in v.get("belt") or [] if isinstance(c, dict)} if isinstance(v.get("belt"), list) else set()
    held = [x for x in qc if isinstance(x, dict) and x.get("held") is True and isinstance(x.get("card"), str)
            and x["card"] not in on] if isinstance(qc, list) else []
    if not held:
        return []
    held.sort(key=lambda x: (fromdate_or(x.get("created")) is None, fromdate_or(x.get("created")) or 0))

    def item(x):
        t = fromdate_or(x.get("created"))
        age = f"held {max(0, int(now - t) // 86400)} d" if t is not None else "held for an unknown time"
        fc = x.get("fileChanged")
        d = fc.get("date") if isinstance(fc, dict) else None
        ch = f", its file changed on main {d[:10]}" if isinstance(d, str) and d else ""
        kd = x.get("cardKind") if isinstance(x.get("cardKind"), str) and x.get("cardKind") else "card"
        return f"{x['card']} ({kd}, {age}{ch})"
    more = [f"{repo} held cards: and {len(held) - HELDMAX} more"] if len(held) > HELDMAX else []
    return [f"{repo} held cards: {item(x)}" for x in held[:HELDMAX]] + more


def belt(repo, text, now=None):
    """The summary's lines of a record's snapshot (text, its JSON); JqError when it is not a snapshot."""
    try:
        vals = values(text)
    except Bad as e:
        raise JqError(f"cannot parse the snapshot ({e})") from None
    out = []
    for v in vals:
        h = v.get("health") if isinstance(v, dict) else None
        if not (isinstance(h, dict) and isinstance(h.get("loop"), bool)
                and all(isinstance(h.get(k), list) for k in ("blocked", "waiting")) and isinstance(v.get("belt"), list)):
            raise JqError("not a snapshot")
        b = v["belt"]
        reason = ": " + one(h["reason"]) if truth(h.get("reason")) else ""
        out.append(f"Conveyor {repo} (snapshot as of {tostring(alt(v.get('snapshotAt'), 'an unknown time'))}): loop "
                   f"{'running' if h['loop'] else 'not running'}, state {tostring(alt(h.get('state'), 'unknown'))}{reason}")
        fl = [f"{ref(c)} {tostring(g(c, 'step'))}" for c in b if not truth(g(c, "landed"))]
        out.append(f"{repo} in flight: {', '.join(fl) if fl else 'none'}")
        if jlen(h["blocked"]) == 0:
            out.append(f"{repo} blocked: none")
        out += [f"{repo} blocked: {ref(c)} since {tostring(g(c, 'since'))}: {one(g(c, 'reason'))}" for c in h["blocked"]]
        before = [x for x in h["before"] if isinstance(x, dict)] if isinstance(h.get("before"), list) else []
        if len(h["waiting"]) + len(before) == 0:
            out.append(f"{repo} waiting on the owner's yes: none")
        out += [f"{repo} waiting on the owner's yes: {ref(c)} since {tostring(g(c, 'since'))}" for c in h["waiting"]]
        out += [f"{repo} waiting on the owner's yes before its build: #{tostring(g(c, 'issue'))} since "
                f"{tostring(g(c, 'since'))}: {one(g(c, 'title'))}" for c in before]
        out += lanebusy(repo, v)
        out += heldcards(repo, v, watch_record.now_of() if now is None else now)
        if truth(h.get("pushError")):
            out.append(f"{repo} push failing since {tostring(h.get('pushFailingSince'))}: {one(g(h['pushError'], 'reason'))}")
        else:
            out.append(f"{repo} push errors: none")
    return out


def decisions(repo, path):
    """The lines of a ledger's open decisions (each id's last row, not answered), newest first; JqError or Bad when
    it does not read."""
    rows = values(common._read(path, whole=True))
    rows = [x[-1] for x in group_by(rows, lambda r: g(r, "id"))]
    rows = sort_by([r for r in rows if g(r, "answeredAt") is None], lambda r: g(r, "askedAt"))[::-1]
    if not rows:
        return [f"{repo} open decisions: none"]
    return [f"{repo} open decisions ({len(rows)}, newest first):"] + [f"- {tostring(g(r, 'id'))}: {one(g(r, 'question'))}"
                                                                      for r in rows]


def _said(path):
    """The lines a source said on stderr, as `while read -r` reads them (a last line with no newline is not read)."""
    t = common._read(path, whole=True)
    return t.split("\n")[:-1] if t else []


def live(cap=run.LIVE_CAP):
    """The live summary's lines, as foreman.sh live prints them."""
    lines, must = ["# Live summary (built at startup; never saved)"], set()
    try:
        tmp = tempfile.mkdtemp()
    except OSError:
        return ["# Live summary unavailable: no temp folder"]
    try:
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            recs = common.mine()
        if recs is None:
            must.add(len(lines))
            lines.append("Conveyor: unavailable: " + why(1, err.getvalue()))
            recs = []
        _snapshots(recs, tmp, lines, must)
        _ledgers(recs, lines, must)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return _capped(lines, must, cap)


def _must(lines, must, line):
    """Adds a line that always prints: an "unavailable" line, or a note a snapshot gave."""
    must.add(len(lines))
    lines.append(line)


def _snapshots(recs, tmp, lines, must):
    """Adds each record's snapshot lines, read at once for all (each ask's stderr in tmp), or why it is unavailable."""
    got: list = [(1, "")] * len(recs)

    def read(i, repo, main):
        got[i] = ask(repo, main, "snapshot", limit=10, capture=True, err=f"{tmp}/{i}.err", envs={"ASK_LIMIT": "10"})

    ts = [threading.Thread(target=read, args=(i, r, m)) for i, (r, m) in enumerate(recs)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    for i, (repo, _) in enumerate(recs):
        rc, text = got[i]
        bad = common._read(f"{tmp}/{i}.err", whole=True)
        if rc == 0:
            try:
                lines += belt(repo, text) or [""]  # no value: the one empty line `mapfile <<<""` reads
            except JqError as e:
                rc, bad = 1, f"jq: error: {e}"
            else:
                # A note the snapshot gave on its stderr as it read (a set-aside record that stays, said once: qsay(),
                # lib/views.sh) is a line of its own, never cut: dropped here, no later read says it again.
                for x in _said(f"{tmp}/{i}.err"):
                    if x.strip(" \t\n\v\f\r"):
                        _must(lines, must, f"{repo}: {x}")
                continue
        _must(lines, must, f"Conveyor {repo}: unavailable: {why(rc, bad)}")


def _ledgers(recs, lines, must):
    """Adds each record's open decisions, or why they are unavailable."""
    for repo, main in recs:
        # A main on another host is read from this checkout's ledger when it is that record's (common.ledger); any
        # other has its ledger there: not read here, which is not "none".
        led = common.ledger(repo, main)
        f = f"{led}/.claude/metrics/decisions.jsonl"
        if led is None:
            _must(lines, must, f"{repo} open decisions: unavailable: its main checkout {main} is not on this machine")
        elif not os.path.exists(f):
            lines.append(f"{repo} open decisions: none (no ledger)")
        else:
            try:
                lines += decisions(repo, f)
            except (JqError, Bad) as e:
                _must(lines, must, f"{repo} open decisions: unavailable: {why(1, f'jq: error: {e}')}")


def _capped(lines, must, cap):
    """The lines within the cap. It counts bytes. An "unavailable" line always prints, by reserve, so other lines never
    hide a failure; any other line that does not fit drops the rest of those with the cut line, which fits by reserve."""
    cutline = f"[live summary cut at {cap} bytes]"
    need, used, cutting, shown = sum(run.nb(lines[i]) + 1 for i in must), 0, False, []
    for i, line in enumerate(lines):
        if i in must:
            shown.append(line)
            used += run.nb(line) + 1
            need -= run.nb(line) + 1
            continue
        if cutting:
            continue
        if used + run.nb(line) + 1 + run.nb(cutline) + 1 + need > cap:
            shown.append(cutline)
            cutting = True
            continue
        shown.append(line)
        used += run.nb(line) + 1
    return shown
