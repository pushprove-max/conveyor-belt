# SPDX-License-Identifier: Apache-2.0
"""pushsame(), the Foreman's Conveyor watcher's record of a push blocked by its check (pushblock.sh, moved here);
watch_conveyor.py record() calls it.

A push blocked by its check (health pushError, kind check) after another landing is a new commit, so a new push:<sha>
key and a new wake, but the same block when its check and error are the same: that wake's line names the first block,
so it does not read as a new one (issue 1683). The error is the reason's lines that say where the hook's tests failed
(lib/push.sh failat()), else the whole reason less the push's time limit, which push.sh sets by the machine's load.
$FD/conveyor-pushblock-<repo>.json holds the first block since the last push that went through ({check, error, sha,
name, since, woken, key, again}); a block with another check or error takes its place, and does not keep its woken.
woken is set only once the key of the block's own wake (key: its push: line's key, else its again's key) is in $SEEN,
as the watcher puts a wake in pending before it saves its keys there; a line with a wake text that is not reported yet
does not set it, so a watcher stopped between the two leaves it unset. Else woken is set by the block's woken, or by
its push:<sha> key in $SEEN when it has no again, and it stays set until the push goes through: a poll while the fix
card is queued or landed (needsYou false) has no push: line, so $SEEN alone forgets the wake. A poll whose push fails
for another cause (transport) keeps the file and sets its woken when its key is in $SEEN. A snapshot with no push
failing removes the file, and, when it is woken or its key is in $SEEN, adds one problem: the push went through.
A block in the place of one whose push:<sha> key is reported (a second Push now before main moves,
pushbatchtests=all, also after a repeat on that commit) has that key, which the watcher skips. Its again ({check,
name, since} of the block it replaced, repeat when that block's sha is another (only its repeat was on this commit),
and its key, pushagain:<sha>:<since>) makes a line of that key, with its push: line's text, on each poll whose push:
key is reported and pushagain key is not, so a watcher stopped after this file is saved and before that wake is put
wakes on its next poll. again is dropped once its key is reported, or once a push: line wakes on a key not reported
(main moved, or the line came back after a poll without it)."""
import json
import os
import re

# _s: jq's "\(v)", a string as it is, any other value as jq -c writes it.
from ..snapshot.jqv import tostring as _s
from . import common, common_wake

HOOKFAIL = "conveyor: a test of the hook failed at "
TIMEOUT = re.compile(r"^exit (?P<c>[0-9]+) \(124 is the [0-9]+s timeout\): ", re.MULTILINE)  # jq's ^ is a line's start


def _name(pe):
    """The block's card: its name, else its issue (#n), else its card id, else "the last landing"."""
    if isinstance(pe.get("name"), str):
        return pe["name"]
    i = pe.get("issue")
    if isinstance(i, (int, float)) and not isinstance(i, bool) and i > 0:
        return "#" + _s(i)
    return pe.get("card") if pe.get("card") not in (None, False) else "the last landing"


def block(rec):
    """The snapshot's push blocked by its check ({check, error, sha, name, since}); None when it has none or does not
    read."""
    vs = common_wake.vals(rec)
    e = None
    for v in vs or []:
        if v is not None and not isinstance(v, dict):
            return None
        h = v.get("health") if v else None
        pe = h.get("pushError") if isinstance(h, dict) else None
        if not isinstance(pe, dict) or pe.get("kind") != "check":
            continue
        reason = _s(pe["reason"]) if pe.get("reason") not in (None, False) else ""
        at = "\n".join(x for x in reason.split("\n") if x.startswith(HOOKFAIL))
        err = at or TIMEOUT.sub(lambda m: f"exit {m['c']}: ", reason, count=1)
        e = {"check": pe.get("check"), "error": err, "sha": pe.get("sha"), "name": _name(pe), "since": pe.get("time")}
    return e


def _last_obj(path):
    """`jq -c objects <file>`: the file's last object, None when it has none or does not read."""
    vs = common_wake.vals(common._read(path)) or []
    obj = [v for v in vs if isinstance(v, dict)]
    return obj[-1] if obj else None


def _save(path, n):
    try:
        with open(path + ".tmp", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(json.dumps(n, separators=(",", ":"), ensure_ascii=False) + "\n")
        os.rename(path + ".tmp", path)
    except OSError:
        pass


def push_unknown(health):
    pushing = health.get("pushing") if isinstance(health, dict) else None
    return isinstance(pushing, dict) and "unknown" in pushing


def _failing(rec):
    """Keep the block until a readable snapshot says the push no longer fails."""
    vs = common_wake.vals(rec)
    if not vs or not all(v is None or isinstance(v, dict) for v in vs):
        return True
    h = (vs[-1] or {}).get("health")
    return not isinstance(h, dict) or h.get("pushFailingSince") is not None or push_unknown(h)


def _cleared(repo, rec, cur, f, seen):
    """No push blocked by its check: the file kept while the push fails for another cause, else removed, with the
    line "the push went through" when its block woke."""
    if not os.path.lexists(f):
        return cur
    o = _last_obj(f)
    key = o.get("key") if o is not None and isinstance(o.get("key"), str) else ""
    w = (o is not None and o.get("woken") is True) or f"{repo}/{key}" in seen
    if _failing(rec):
        if w and o is not None and o.get("woken") is not True:
            _save(f, dict(o, woken=True))
        return cur
    if w:
        o = o or {}
        cur = cur + [(f"pushok:{_s(o.get('sha'))}:{_s(o.get('since'))}\tpush went through\t\tthe push went through: the push "
                      f"block of {_s(o.get('check'))} failed after {_s(o.get('name'))} (since {_s(o.get('since'))}) is cleared")]
    try:
        os.unlink(f)
    except OSError:
        pass
    return cur


def _reported(repo, k, seen):
    """A push:<k> key of the record in $SEEN, alone or with a fix card's part after it (grep -E "^repo/push:k(:|$)")."""
    try:
        r = re.compile(f"^{repo}/push:{k}(:|$)")
    except re.error:
        return False
    return any(r.search(x) for x in seen)


def _again(n, line, rest):
    """The line of the block again's key, with its push: line's text and the block it replaced."""
    a, f = n["again"], line.split("\t")
    rep = f"the repeat after {_s(n.get('name'))} of " if a.get("repeat") is True else ""
    return "\t".join([_s(a.get("key")), common_wake.fld(f, 1), common_wake.fld(f, 2), common_wake.fld(f, 3) + "; another check or error on the same "
                      f"commit as {rep}the push block of {_s(a.get('check'))} after {_s(a.get('name'))} (since {_s(a.get('since'))}): {rest}"])


def _repeat(cur, e, first):
    """cur, each push:<sha> line of a block with the check and error of the first, on another commit, naming it."""
    out = []
    for x in cur:
        p = x.split("\t")
        if len(p) == 4 and p[0].startswith(f"push:{_s(e['sha'])}") and first.get("sha") != e["sha"] and p[3] != "":
            sha = first.get("sha")
            p[3] += (f"; the same check and error as the push block of {sha[0:12] if isinstance(sha, str) else _s(sha)} after "
                     f"{_s(first.get('name'))} (since {_s(first.get('since'))}): a repeat of that block, not a new one")
        out.append("\t".join(p))
    return out


def pushsame(repo, rec, cur, seen_path):
    """cur (the record's problem rows, <key> TAB <kind> TAB <issues> TAB <text>) with the push block's lines as the
    first block since the last push that went through makes them, and $FD/conveyor-pushblock-<repo>.json saved."""
    f = f"{common.FD}/conveyor-pushblock-{repo}.json"
    seen = common_wake.lines_of(seen_path)
    e = block(rec)
    if e is None:
        return _cleared(repo, rec, cur, f, seen)
    old = _last_obj(f)
    first = old if old is not None and old.get("check") == e["check"] and old.get("error") == e["error"] else None
    line = next((x for x in cur if x.split("\t")[0].startswith("push:") and common_wake.fld(x.split("\t"), 3) != ""), "")
    k = _s(e["sha"])
    r = _reported(repo, k, seen)
    again = None
    if old is not None and r:
        again = {"check": old.get("check"), "name": old.get("name"), "since": old.get("since"), "repeat": old.get("sha") != e["sha"],
                 "key": f"pushagain:{_s(e['sha'])}:{_s(e['since'])}"}
    n: dict = dict(first) if first is not None else dict(e, again=again)
    ag = n.get("again")
    a = _s(ag["key"]) if isinstance(ag, dict) and ag.get("key") not in (None, False) else ""
    w = bool(a and f"{repo}/{a}" in seen) or (first is not None and first.get("woken") is True)
    lk = line.split("\t")[0]
    if a and line and not w and f"{repo}/{lk}" in seen:
        cur = cur + [_again(n, line, "a new block")]
    else:
        if a and (line or w):
            n.pop("again", None)
            a = ""
        if not a and line:
            k = lk
            w = w or f"{repo}/{k}" in seen
        elif not a:
            k = "push:" + k
            w = w or r
    n["woken"], n["key"] = w, a or k
    _save(f, n)
    return cur if first is None else _repeat(cur, e, first)
