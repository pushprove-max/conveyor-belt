# SPDX-License-Identifier: Apache-2.0
"""The snapshot's per-card figures (metrics.cardruns()), made again only for the issues whose cards changed, from a
summary kept beside the card records (<state>.cardruns.db): each build
measured every card of the history again, and grew with the card count.

What metrics.runs() makes of a card reads only the cards of its issue, and of the rest only: the samples (slot(): each
card's count of samples, and of full samples, and the wait causes they name for its issue, from its issue's creation
to its pick), now (only when a card of the issue is open, or blocked and not retried: opened()), every and yes. So the
cards of an issue are measured only when their lines, or what they read of those, changed since the last build; the
rest are taken from the summary. Each line holds a group hash, the printed metrics.cards row, the sums, pricing,
issue key and card id. The database binds the code, pricing inputs, lineage and sample hours to the checksums of the groups.
For issue zero the issue key includes the card id, prior blocks and next pick. Shared names join all issues.

Readers of an ended card:
* Pricing reads exact step dollars, pricedAs, pricedBy (dollars and tokens per model), overrides, estimates,
  unpriced reasons, model uses and dated costs. Median estimates always use the current 30-day window.
* metrics.perlanded reads run steps' pricedBy, pricedAs, model, step, usd, estimate, unread and token counts.
* snapcost and metrics.totals read the fields in TOTALS below, runReviews, runFixes,
  usd, tokens, waits and daily usd, estimates and last step times. Run steps join the priced steps of prior tries.
* timerates reads STEPSEC and TOTALS, end time, intervals, dollars and estimate flag by card, step and origin.
* Tests reads its own lines. Panels and history take the printed card, issue, title, state, at, sha and metrics.
  History also reads the ranges of that text to include in historySum, excluding waitMaxSec and runSec.
  cuts reads step, time, writes and judgeWrites from the source steps. The benchmark reads positive step prices,
  model, time, unread and usage. PrintedRow parses its text on an unlisted lookup."""
import bisect
import contextlib
import functools
import hashlib
import json
import os
import re
import sqlite3
import sys
import time

from .. import views
from ..cardruns import isnum
from . import metrics, snapcost, snapdefs, timerates
from .jqv import each, enc, fromdate, fromdate_or, g, loads, sort_by, tostring
from .jqv import key as jqkey


def issuekey(v):
    """The issue as jq compares it: 1 and 1.0 are one issue."""
    return ("n", float(v)) if isnum(v) else ("v", enc(v))


def issuekey_str(v):
    """Compact string form of issuekey(v) for the summary's per-card index."""
    k, val = issuekey(v)
    return f"{k}:{val}"


def _sample_hours(smp):
    """Keep order and duplicates within each UTC hour, including both partial ends of a sliding window."""
    hours = {}
    for sample in smp:
        hours.setdefault(sample["time"][:13], []).append(sample)
    return {hour: hashlib.sha256(json.dumps(rows, separators=(",", ":"), sort_keys=True).encode()).hexdigest()
            for hour, rows in hours.items()}


@functools.cache
def code():
    """The sum of the code that measures and prints the cards."""
    h = hashlib.sha256()
    for p in (metrics.__file__, snapcost.__file__, snapdefs.__file__, timerates.__file__, __file__):
        with open(p, "rb") as fh:
            h.update(fh.read())
    return h.hexdigest()


def _window(c):
    log = g(c, "x", "log") or []
    p = log[0] if log else {}
    cr = fromdate_or(p.get("created")) if isinstance(p, dict) else None
    pk = fromdate(c.get("startedAt"))
    return (cr, pk) if cr is not None and cr <= pk else None


def slot(c, sm):
    """What metrics.cardm() reads of the samples sm for the card c: None when it reads none; else its counts of the
    samples and of the full ones from its issue's creation to its pick, and the wait causes its issue's samples name
    in that time."""
    window = _window(c)
    if window is None:
        return None
    cr, pk = window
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


def readkept(path, expected=None):
    from .linesum import sha

    if not os.path.exists(path):
        raise FileNotFoundError(path)
    with contextlib.closing(sqlite3.connect(path)) as db:
        db.execute("BEGIN")
        record = db.execute("SELECT header, digest FROM summary").fetchone()
        if record is None:
            raise ValueError("missing card summary header")
        header, digest = record
        if sha(header.encode()) != digest:
            raise ValueError("bad card summary header")
        key, meta, checks = json.loads(header)
        if expected is not None and key != expected:
            return None, []
        rows = []
        for issue, body in db.execute("SELECT issue, body FROM runs"):
            if checks.pop(issue, None) != sha(body):
                raise ValueError("bad card summary checksum")
            rows.extend(line.split("\t") for line in body.decode().split("\n")[:-1])
        if checks:
            raise ValueError("missing card summary group")
        return meta, rows


def cache_path(f):
    return f.state + ".cardruns.db"


class Cache:
    def __init__(self, f, pricing):
        from .linesum import sha

        self.path = cache_path(f)
        self.key = sha(enc([code(), pricing, os.environ.get("TZ"), list(time.tzname), time.timezone]).encode())
        self.groups = {}
        self.prices = {}
        self.current = []
        self.meta: dict | None = None
        try:
            meta, rows = readkept(self.path, self.key)
            for group, raw, sums, price, issue, cid in rows:
                self.groups.setdefault(issue, []).append((group, json.loads(cid), raw, loads(sums), sums))
                if price:
                    self.prices[price[:64]] = price
            self.meta = meta
        except FileNotFoundError:
            pass
        except (OSError, ValueError, sqlite3.Error) as exc:
            print(f"conveyor: cannot read {self.path}: {exc}", file=sys.stderr)
            self.groups.clear()
            self.prices.clear()

    def price(self, card, priced):
        """Reuse the fields priced() adds, before estimate_rest changes them."""
        from .linesum import sha

        steps = card["steps"]
        live = isinstance(card.get("live"), dict)
        key = "-" * 64 if live else sha(json.dumps(steps, separators=(",", ":")).encode())
        saved = None if live else self.prices.get(key)
        if saved:
            usd, fields, usage = loads(saved[64:])
            card["usd"] = usd
            for step, values in zip(steps, fields):
                step.update(values)
        else:
            usage = priced(card)
            names = ("usd", "pricedAs", "pricedBy", "override", "unpriced", "estimate", "step", "time", "usage", "unread")
            fields = [{k: s[k] for k in names if k in s} for s in steps]
            saved = key + json.dumps([card["usd"], fields, usage], separators=(",", ":"))
        self.current.append(saved)
        return usage

    def keep(self, groups, changed, meta):
        from .linesum import sha

        try:
            os.close(os.open(self.path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600))
            with contextlib.closing(sqlite3.connect(self.path)) as db, db:
                db.execute("BEGIN IMMEDIATE")
                db.execute("CREATE TABLE IF NOT EXISTS runs(issue TEXT PRIMARY KEY, groupkey TEXT, body BLOB, digest TEXT)")
                db.execute("CREATE TABLE IF NOT EXISTS summary(header TEXT, digest TEXT)")
                stored = {issue: (key, digest) for issue, key, digest in db.execute("SELECT issue, groupkey, digest FROM runs")}
                # Another snapshot may have committed while this one measured the changed groups.
                for issue in groups.keys() - changed.keys():
                    if issue not in stored or stored[issue][0] != self.groups[issue][0][0]:
                        return
                db.executemany("DELETE FROM runs WHERE issue=?", [(k,) for k in stored.keys() - groups.keys()])
                checks = {k: stored[k][1] for k in groups.keys() - changed.keys()}
                for issue, rows in changed.items():
                    body = "".join("\t".join(row) + "\n" for row in rows).encode()
                    checks[issue] = sha(body)
                    db.execute("INSERT OR REPLACE INTO runs VALUES(?,?,?,?)", (issue, rows[0][0], body, checks[issue]))
                header = json.dumps([self.key, meta, checks], separators=(",", ":"))
                db.execute("DELETE FROM summary")
                db.execute("INSERT INTO summary VALUES(?,?)", (header, sha(header.encode())))
        except (OSError, sqlite3.Error) as exc:
            print(f"conveyor: cannot write {self.path}: {exc}", file=sys.stderr)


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
            o = loads(ln)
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


def _card_dirty(c, t_cards, live_all, hours):
    """Whether a single card requires re-hashing its issue group."""
    cid = c.get("card")
    if (isinstance(cid, str) and (cid in t_cards or cid in live_all)) or opened(c):
        return True
    if any(isinstance(s, dict) and (s.get("estimate") is not None or bool(s.get("unread"))) for s in (c.get("steps") or ())):
        return True
    if not hours or (window := _window(c)) is None:
        return False
    cr, pk = window
    i = bisect.bisect_left(hours, cr // 3600)
    return i < len(hours) and hours[i] <= pk // 3600


def _dirty_issues(cs, groups, by_issue, t_cards, t_issues, live_all, hours):
    """Issue keys whose card runs must be hashed/computed again."""
    dirty = groups.keys() & t_issues
    for ik, ix in groups.items():
        kept_grp = by_issue.get(ik)
        if (kept_grp is None or len(kept_grp) != len(ix)
                or [tostring(cs[i].get("card")) for i in ix] != [r[1] for r in kept_grp]
                or any(_card_dirty(cs[i], t_cards, live_all, hours) for i in ix)):
            dirty.add(ik)
    return dirty


class Card(dict):
    """The source fields with the run totals and the row used by snapcost.metrics."""
    printed: views.PrintedRow
    daily: dict
    rates = None


TOTALS = ("runs", "firstReview", "firstReviewOwn", "leadSec", "cycleSec", "findings", "followups", "blockClass",
          "rebuilds", "fixes", "limit", "usdKnown", "unpriced", "estimate", "thisRun", *timerates.STEPSEC.values())


def summary(c, w1, w2, now):
    raw = enc(snapcost.metricrow(c))
    sums = {k: c[k] for k in ("runReviews", "runFixes", "usd")}
    # cardm and thisRun put these numeric fields between other fields. Other shapes need the full metrics.
    cuts = list(re.finditer(r',"(?:waitMaxSec|runSec)":(?:null|[-+0-9.eE]+)(?=,)', raw))
    if len(cuts) == raw.count('"waitMaxSec":') + raw.count('"runSec":'):
        sums["history"] = [0, *(i for match in cuts for i in match.span()), len(raw)]
    m = c["metrics"]
    sums["totals"] = [m.get(k) for k in TOTALS]
    sums["daily"] = snapcost.dailycost(c)
    if c["metrics"]["runs"] > 1:
        sums["tokens"] = c["x"]["tokens"]
    if not opened(c):
        sums["rates"] = timerates.steps([c], now, float("-inf"))
    sums["waits"] = [w1, w2]
    text = enc(sums)
    return raw, loads(text), text


def restore(c, run, raw, sums, fresh):
    if fresh:
        m = views.parse(raw, "a kept snapshot row")["metrics"]
    else:
        # metricrow ends with the metrics object. Keep its JSON intact for landed rows too.
        m = views.PrintedRow(raw.split(',"metrics":', 1)[1][:-1], zip(TOTALS, sums["totals"]))
    row = Card(c, metrics=m, runSteps=[s for x in run for s in each(x.get("steps"))],
               runReviews=sums["runReviews"], runFixes=sums["runFixes"])
    row["usd"] = sums["usd"]
    row.daily = sums["daily"]
    if "tokens" in sums:
        row["x"] = {**c["x"], "tokens": sums["tokens"]}
    row.rates = sums.get("rates")
    row.printed = views.PrintedRow(raw, snapcost.metricrow(row))
    row.printed.history = sums.get("history")
    row.printed.steps = c.get("steps") or []
    return row


def _run_meta(lineage, env, smp, live_ids):
    if lineage is None or env is None:
        return None
    return {"g": lineage[0], "b": lineage[1], "env": env, "smpHours": _sample_hours(smp), "live": sorted(live_ids)}


def _can_incremental(meta, lineage, link, env):
    return (link is not None and env is not None and meta["g"] == lineage[0]
            and 0 <= meta["b"] <= lineage[1] and meta["env"] == env
            and isinstance(meta.get("smpHours"), dict))


def cardruns(f, cs, now, smp, every, yes, lineage=None, link=None, env="", live_ids=(), cache=None):
    """Reuse unchanged runs. With matching lineage, skip hashing groups outside changed sample hours."""
    cache = cache or Cache(f, [every, yes])
    by_issue, meta = cache.groups, cache.meta
    new_meta = _run_meta(lineage, env, smp, live_ids)
    inputs = metrics.run_inputs(cs)
    groups = _issue_groups(cs, inputs)
    touched = None
    if groups is None:
        groups = {"all": list(range(len(cs)))}
    elif meta is not None and lineage is not None and _can_incremental(meta, lineage, link, env):
        touched = _delta_touched(link, meta["b"], lineage[1])
    if touched is None or meta is None or new_meta is None:
        dirty = groups.keys()
    else:
        old, new = meta["smpHours"], new_meta["smpHours"]
        hours = sorted(fromdate(h + ":00:00Z") // 3600 for h in old.keys() | new.keys() if old.get(h) != new.get(h))
        dirty = _dirty_issues(cs, groups, by_issue, *touched, set(live_ids) | set(meta["live"]), hours)
    sm = metrics.Samples(smp, every) if dirty else None
    of, byk = grouped(cs, cache.key, now, sm, groups, dirty)
    was = {rows[0][0]: rows for rows in by_issue.values()}
    todo = sorted(i for k, ix in byk.items() if len(was.get(k, [])) != len(ix) for i in ix)
    made = {}
    if todo:
        for i, (c, w1, w2) in zip(todo, metrics.runs([cs[i] for i in todo], now, smp, every, yes, inputs)):
            made[i] = (of[i], tostring(c.get("card")), *summary(c, w1, w2, now))
    runs = metrics.runsof(cs)
    out, waits, changed = {}, {}, {}
    for issue, ix in groups.items():
        for j, i in enumerate(ix):
            group, cid, raw, sums, text = made[i] if i in made else by_issue[issue][j]
            c = cs[i]
            out[i] = restore(c, runs.get(c.get("card")) or [c], raw, sums, i in made)
            waits[i] = sums["waits"]
            if i in made:
                price = cache.current[i] if len(cache.current) == len(cs) else ""
                changed.setdefault(issue, []).append((group, raw, text, price, issue, enc(cid)))
    if changed or groups.keys() != by_issue.keys() or meta != new_meta:
        cache.keep(groups, changed, new_meta)
    return [out[i] for i in range(len(cs))], [w for n in (0, 1) for i in range(len(cs)) for w in waits[i][n]]


if __name__ == "__main__":
    # swe_pertask uses exact prices before moving median estimates, including finished steps on live cards.
    try:
        if len(sys.argv) == 3 and os.path.exists(sys.argv[1]):
            with contextlib.closing(sqlite3.connect(sys.argv[1])) as db:
                if db.execute("SELECT 1 FROM sqlite_master WHERE name='step'").fetchone():
                    print("[" + ",".join(x for x, in db.execute("SELECT detail FROM step WHERE usd>0")) + "]")
                    sys.exit(0)
        if len(sys.argv) == 3 and not os.path.exists(sys.argv[2]):
            print("[]")
        else:
            print("conveyor: using legacy cardruns.db for benchmark prices", file=sys.stderr)
            _, rows = readkept(sys.argv[-1])
            print(enc([s for _, _, _, price, _, _ in rows if price for s in loads(price[64:])[1]
                       if isnum(s["usd"]) and s["usd"] > 0]))
    except (OSError, ValueError, KeyError, IndexError, sqlite3.Error) as exc:
        sys.exit(f"conveyor: cannot read benchmark session prices: {exc}")
