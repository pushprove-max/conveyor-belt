# SPDX-License-Identifier: Apache-2.0
"""The snapshot's per-card figures (metrics.cardruns()), made again only for the issues whose cards changed, from a
summary kept beside the card records (<state>.cardruns), which this module alone reads and writes: each build
measured every card of the history again, and grew with the card count.

What metrics.runs() makes of a card reads only the cards of its issue, and of the rest only: the samples (slot(): each
card's count of samples, and of full samples, and the wait causes they name for its issue, from its issue's creation
to its pick), now (only when a card of the issue is open, or blocked and not retried: opened()), every and yes. So the
cards of an issue are measured only when their lines, or what they read of those, changed since the last build; the
rest are taken from the summary. The summary starts with `<key> <sha256 of the rest>` (key: the code, every and yes),
followed by ` <lineage> <byte offset> <JSON meta>` (`env`, `smp`, `smpSha`, `live`) when lineage metadata is kept, then
`<group key> TAB <card> TAB <waits> TAB <waits> TAB <issue key> TAB <card id>` a card (reading also accepts legacy
four-field rows without the issue key and card id); any other summary is not used. For issue zero the issue key
includes the card id, the count and latest of its prior blocks and, for a blocked card, its next pick. When two issues
share a card name, every card is one issue (metrics.runsof() reads the cards by name across issues then)."""
import bisect
import contextlib
import functools
import hashlib
import json
import os

from .. import views
from ..cardruns import isnum
from . import metrics
from .jqv import enc, fromdate, fromdate_or, g, sort_by, tostring
from .jqv import key as jqkey


def issuekey(v):
    """The issue as jq compares it: 1 and 1.0 are one issue."""
    return ("n", float(v)) if isnum(v) else ("v", enc(v))


def issuekey_str(v):
    """Compact string form of issuekey(v) for the summary's per-card index."""
    k, val = issuekey(v)
    return f"{k}:{val}"


def _smpsha(smp):
    """Digest of a samples prefix so incremental builds can check whether smp is append-only."""
    return hashlib.sha256(json.dumps(smp, separators=(",", ":"), sort_keys=True).encode("utf-8", "surrogateescape")).hexdigest()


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


def _group_hash(cs, ix, key, now, sm):
    """SHA-256 of everything metrics.runs() reads for the card indices ix."""
    h = hashlib.sha256(key.encode("utf-8", "surrogateescape"))
    if any(opened(cs[i]) for i in ix):
        h.update(b"now " + enc(now).encode())
    for i in ix:
        h.update(("\n" + enc(cs[i]) + "\n" + enc(slot(cs[i], sm))).encode("utf-8", "surrogateescape"))
    return h.hexdigest()


def grouped(cs, key, now, sm, groups, dirty):
    """Hash only groups that may have changed, including the dependencies in their index keys."""
    of, byk = {}, {}
    for ik in dirty:
        ix = groups[ik]
        hd = _group_hash(cs, ix, key + ik, now, sm)
        byk[hd] = ix
        for i in ix:
            of[i] = hd
    return of, byk


def readkept(kept, key):
    """The summary at kept: ({group key: [(card, w1, w2)]}, {issue_key_str: [(gk, cid, c, w1, w2)]}, meta_or_None);
    empty when missing, has another key or its sum is not its body's."""
    was, by_issue, meta = {}, {}, None
    try:
        with open(kept, "rb") as fh:
            head_line, body = fh.readline(), fh.read()
        head = head_line.decode("utf-8", "surrogateescape").strip().split(None, 4)
        if len(head) >= 2 and head[:2] == [key, hashlib.sha256(body).hexdigest()]:
            if len(head) == 5 and head[3].isdigit():
                m = json.loads(head[4])
                if isinstance(m, dict) and isinstance(m.get("smp"), int) and isinstance(m.get("smpSha"), str) and isinstance(m.get("live"), list):
                    meta = {"g": head[2], "b": int(head[3]), "env": m.get("env", ""), "smp": m["smp"], "smpSha": m["smpSha"], "live": m["live"]}
            for ln in body.decode("utf-8", "surrogateescape").split("\n")[:-1]:
                parts = ln.split("\t")
                if len(parts) == 4:
                    k, c, w1, w2 = parts
                    was.setdefault(k, []).append((c, w1, w2))
                elif len(parts) == 6:
                    k, c, w1, w2, ik, cid = parts
                    was.setdefault(k, []).append((c, w1, w2))
                    by_issue.setdefault(ik, []).append((k, cid, c, w1, w2))
                else:
                    return {}, {}, None
    except (OSError, ValueError):
        return {}, {}, None
    return was, by_issue, meta


def keep(kept, key, rows, meta=None):
    """The summary rows ([(gk, c, w1, w2, ik, cid)]) written to kept, through a file of its own and one rename: a build
    beside this one never reads half of it. With meta, the header also records the copy's lineage and byte offset."""
    body = "".join(f"{k}\t{c}\t{w1}\t{w2}\t{ik}\t{cid}\n" for k, c, w1, w2, ik, cid in rows).encode("utf-8", "surrogateescape")
    h = f"{key} {hashlib.sha256(body).hexdigest()}"
    if meta is not None:
        m = json.dumps({"env": meta["env"], "smp": meta["smp"], "smpSha": meta["smpSha"], "live": meta["live"]}, separators=(",", ":"))
        h += f" {meta['g']} {meta['b']} {m}"
    tmp = f"{kept}.{os.getpid()}"
    try:
        with open(tmp, "wb") as fh:
            fh.write((h + "\n").encode("utf-8", "surrogateescape") + body)
        os.replace(tmp, kept)
    except OSError:
        with contextlib.suppress(OSError):
            os.unlink(tmp)


def _delta_touched(link, start, end):
    """(touched card ids, touched issue key strs) from bytes [start, end) of link; None if unreadable."""
    if start == end:
        return set(), set()
    try:
        with open(link, "rb") as fh:
            fh.seek(start)
            data = fh.read(end - start)
    except OSError:
        return None
    if len(data) != end - start:
        return None
    cards_, issues_ = set(), set()
    for ln in data.decode("utf-8", "replace").split("\n"):
        if not ln:
            continue
        try:
            o = json.loads(ln)
        except ValueError:
            return None
        if not isinstance(o, dict):
            return None
        if isinstance(o.get("card"), str):
            cards_.add(o["card"])
        if "issue" in o and o["issue"] != 0:
            issues_.add(issuekey_str(o.get("issue")))
    return cards_, issues_


def _issue_groups(cs, inputs):
    """Index numbered issues together and issue-zero cards separately unless issues share a name."""
    picks, blocks = inputs
    # cardm counts prior blocks and uses the last of the latest ties.
    zero = sort_by([b for b in blocks if b["issue"] == 0], lambda b: b["end"])
    ends = [jqkey(b["end"]) for b in zero]
    groups, names = {}, {}
    for i, c in enumerate(cs):
        cid = c.get("card")
        ik = issuekey_str(c.get("issue"))
        names.setdefault(cid if isinstance(cid, str) else enc(cid), set()).add(ik)
        if c.get("issue") == 0:
            count = bisect.bisect_right(ends, jqkey(c.get("startedAt")))
            latest = zero[count - 1] if count else None
            nx = metrics.next_pick(c, picks, fromdate(g(c, "x", "endAt"))) if c.get("step") == "blocked" else None
            ik = "card:" + enc([cid, count, latest, nx])
        groups.setdefault(ik, []).append(i)
    return None if any(len(v) > 1 for v in names.values()) else groups


def _card_dirty(c, t_cards, live_all, min_new_t):
    """Whether a single card requires re-hashing its issue group."""
    cid = c.get("card")
    if (isinstance(cid, str) and (cid in t_cards or cid in live_all)) or opened(c):
        return True
    if any(isinstance(s, dict) and (s.get("estimate") is not None or bool(s.get("unread"))) for s in (c.get("steps") or ())):
        return True
    if min_new_t is None:
        return False
    pk = fromdate_or(c.get("startedAt"))
    return pk is None or pk >= min_new_t


def _dirty_issues(cs, groups, by_issue, t_cards, t_issues, live_all, min_new_t):
    """Issue keys whose card runs must be hashed/computed again."""
    dirty = groups.keys() & t_issues
    for ik, ix in groups.items():
        kept_grp = by_issue.get(ik)
        if (kept_grp is None or len(kept_grp) != len(ix)
                or [tostring(cs[i].get("card")) for i in ix] != [r[1] for r in kept_grp]
                or any(_card_dirty(cs[i], t_cards, live_all, min_new_t) for i in ix)):
            dirty.add(ik)
    return dirty


def _merge_incremental(cs, groups, dirty, by_issue, of, made, was):
    """Assemble per-card results and serialized summary rows from clean kept groups and recomputed dirty groups."""
    got_at: list[tuple[str, str, str] | None] = [None] * len(cs)
    out_rows = []
    for ik, ix in groups.items():
        if ik not in dirty:
            for i, (gk, cid, c, w1, w2) in zip(ix, by_issue[ik]):
                got_at[i] = (c, w1, w2)
                out_rows.append((gk, c, w1, w2, ik, cid))
        else:
            gk = of[ix[0]]
            for i, (c, w1, w2) in zip(ix, made.get(gk) or was[gk]):
                got_at[i] = (c, w1, w2)
                out_rows.append((gk, c, w1, w2, ik, tostring(cs[i].get("card"))))
    return got_at, out_rows


def _can_incremental(meta, lineage, link, env, smp):
    return (link is not None and env is not None and meta is not None and meta["g"] == lineage[0]
            and 0 <= meta["b"] <= lineage[1] and meta["env"] == env
            and len(smp) >= meta["smp"] and _smpsha(smp[:meta["smp"]]) == meta["smpSha"])


def cardruns(f, cs, now, smp, every, yes, lineage=None, link=None, env="", live_ids=()):
    """Reuse unchanged runs. With matching lineage and append-only samples, skip hashing clean groups too."""
    kept = f.state + ".cardruns"
    key = hashlib.sha256(enc([code(), every, yes]).encode()).hexdigest()
    was, by_issue, meta = readkept(kept, key)
    new_meta = ({"g": lineage[0], "b": lineage[1], "env": env, "smp": len(smp), "smpSha": _smpsha(smp), "live": sorted(live_ids)}
                if lineage is not None and env is not None else None)
    inputs = metrics.run_inputs(cs)
    groups = _issue_groups(cs, inputs)
    touched = None
    if groups is None:
        groups = {"all": list(range(len(cs)))}
    elif lineage is not None and _can_incremental(meta, lineage, link, env, smp):
        touched = _delta_touched(link, meta["b"], lineage[1])
    if touched is None:
        dirty = groups.keys()
    else:
        new_ts = [t for x in smp[meta["smp"]:] if (t := fromdate_or(x.get("time"))) is not None]
        dirty = _dirty_issues(cs, groups, by_issue, *touched, set(live_ids) | set(meta["live"]), min(new_ts, default=None))
    sm = metrics.Samples(smp, every) if dirty else None
    of, byk = grouped(cs, key, now, sm, groups, dirty)
    todo = sorted(i for k, ix in byk.items() if len(was.get(k, [])) != len(ix) for i in ix)
    made = {}
    if todo:
        for i, (c, w1, w2) in zip(todo, metrics.runs([cs[i] for i in todo], now, smp, every, yes, inputs)):
            made.setdefault(of[i], []).append((enc(c), enc(w1), enc(w2)))
    got, out_rows = _merge_incremental(cs, groups, dirty, by_issue, of, made, was)
    if made or groups.keys() != by_issue.keys() or (new_meta is not None and meta != new_meta):
        keep(kept, key, out_rows, new_meta)
    out = [views.parse(c, f"a card of {kept}") for c, _, _ in got]
    w1s, w2s = ([w for t in got for w in views.parse(t[n], f"the waits of a card of {kept}")] for n in (1, 2))
    return out, w1s + w2s
