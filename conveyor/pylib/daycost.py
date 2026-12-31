# SPDX-License-Identifier: Apache-2.0
"""Today's all-cost daily limit accounting shared by records.sh, recordserver.py, healthin.py and healthrun.py.

Combines priced card steps, build-host spend ledgers read directly from the project's state folder, and the
Board-written outside-cost.json (Foreman and Lanes only; strict allowlist so build-host ledgers never count twice)."""
import datetime
import json
import math
import os
import re
import sys
import time

from . import summaries
from .snapshot.jqv import isnum, iso_epoch, jround, localmidnight, tostring

OUTSIDE_FILE = "outside-cost.json"
OUTSIDE_KEYS = frozenset({"Foreman", "Lanes"})
TOP_KEYS = frozenset({"day", "readAt", "usd", "unpriced"})
DAY_RE = re.compile(r"\d{4}-\d{2}-\d{2}")
STALE_SEC = 900

# Build-host Foreman CLI ledgers (the five other build-host ledgers come from dash.build_host_cost()).
FOREMAN_LEDGERS = ("opencode", "antigravity")

BUILD_HOST_LABELS = {
    "Plans": "plans",
    "Self-heals": "self-heals",
    "Research reviews": "research reviews",
    "Compare readings": "compare readings",
    "Test actions": "test actions",
}

# Display order in daily-limit pause reasons.
SPLIT_ORDER = (
    ("cards", "cards"),
    ("Foreman", "Foreman"),
    ("Lanes", "lanes"),
    ("plans", "plans"),
    ("self-heals", "self-heals"),
    ("research reviews", "research reviews"),
    ("compare readings", "compare readings"),
    ("test actions", "test actions"),
)


def usd(x):
    """Format a dollar figure like USDFMT in lib/records.sh and usd() in healthin.py."""
    c = int(jround(x * 100))
    return f"${c // 100}" + ("" if c % 100 == 0 else f".{c % 100:02d}")


def day_bounds(now):
    """Local midnight start and next local midnight end (epoch seconds) for epoch `now`."""
    d = datetime.date.fromtimestamp(now)
    return localmidnight(d), localmidnight(d + datetime.timedelta(days=1))


def day_str(epoch):
    return time.strftime("%F", time.localtime(epoch))


def _finite_nonneg(v):
    return isnum(v) and math.isfinite(v) and v >= 0


def _valid_day(v):
    if not isinstance(v, str) or not DAY_RE.fullmatch(v):
        return False
    try:
        datetime.date.fromisoformat(v)
    except ValueError:
        return False
    return True


def _validate_outside(obj, path):
    if not isinstance(obj, dict):
        return f"{path} is not a JSON object"
    extra = set(obj) - TOP_KEYS
    missing = TOP_KEYS - set(obj)
    if extra or missing:
        bad = ", ".join(sorted(extra or missing))
        return f"{path} has {'unexpected' if extra else 'missing'} keys ({bad})"
    if not _valid_day(obj["day"]):
        return f"{path} has an invalid day"
    if not isinstance(obj["readAt"], str) or iso_epoch(obj["readAt"]) is None:
        return f"{path} has an invalid readAt"
    for field in ("usd", "unpriced"):
        sub = obj[field]
        if not isinstance(sub, dict):
            return f"{path} field {field} is not an object"
        bad_keys = sorted(set(sub) - OUTSIDE_KEYS)
        if bad_keys:
            return f"{path} field {field} has unexpected keys ({', '.join(bad_keys)})"
        for k, v in sub.items():
            if field == "usd":
                if v is not None and not _finite_nonneg(v):
                    return f"{path} field usd.{k} is not a non-negative number"
            elif type(v) is not int or v < 0:
                return f"{path} field unpriced.{k} is not a non-negative integer"
    return None


def read_outside(st, today):
    """Read <st>/outside-cost.json for local date `today` (YYYY-MM-DD).

    Returns (parts_usd, unpriced, read_at, error). A missing or invalid file returns zero spend and an error message
    for Health. A valid file from another day returns zero spend and no error."""
    if not st:
        return {}, 0, None, f"The outside cost was not read: {OUTSIDE_FILE} is missing."
    path = os.path.join(st, OUTSIDE_FILE)
    try:
        with open(path, encoding="utf-8") as fh:
            raw = fh.read()
    except FileNotFoundError:
        return {}, 0, None, f"The outside cost was not read: {OUTSIDE_FILE} is missing."
    except OSError as exc:
        return {}, 0, None, f"The outside cost was not read: {OUTSIDE_FILE} could not be read ({exc})."
    try:
        obj = json.loads(raw)
    except ValueError as exc:
        return {}, 0, None, f"The outside cost was not read: {OUTSIDE_FILE} is not valid JSON ({exc})."
    err = _validate_outside(obj, OUTSIDE_FILE)
    if err:
        return {}, 0, None, f"The outside cost was not read: {err}."
    if obj["day"] != today:
        return {}, 0, None, None
    parts = {k: float(v) for k, v in obj["usd"].items() if v is not None and v > 0}
    unpriced = sum(obj["unpriced"].values())
    return parts, unpriced, obj["readAt"], None


def outside_error(st):
    """Return the Health error string if <st>/outside-cost.json is missing or invalid, else None."""
    if not st:
        return f"The outside cost was not read: {OUTSIDE_FILE} is missing."
    _, _, _, err = read_outside(st, "")
    return err


def _add_ledger_row(parts, label, row):
    u = row.get("usd") if isinstance(row, dict) else None
    if u is not None and _finite_nonneg(u) and u > 0:
        parts[label] = parts.get(label, 0.0) + float(u)
    lo = row.get("leftOut") if isinstance(row, dict) else 0
    return lo if isinstance(lo, int) and not isinstance(lo, bool) and lo > 0 else 0


def host_ledgers_cost(st, start, end, prices, dash):
    """Sum today's build-host spend ledgers in <st> over [start, end) via dash.build_host_cost() and Foreman CLI ledgers."""
    if not st or not os.path.isdir(st):
        return {}, 0
    parts = {}
    unpriced = 0
    upper = end - 1e-3
    with summaries.PRICE_LOCK:
        dash._pricing._reset_builtins()  # another call of this process can have left its own pack's prices
        dash.use_prices(prices if isinstance(prices, dict) else {})
        for cli in FOREMAN_LEDGERS:
            unpriced += _add_ledger_row(parts, "Foreman", dash.ledger_cost([st], f"foreman/{cli}-spend.jsonl", start, upper))
        host_rows = dash.build_host_cost(st, upper, since=start)
        if isinstance(host_rows, dict):
            for name, row in host_rows.items():
                unpriced += _add_ledger_row(parts, BUILD_HOST_LABELS.get(name, name.lower()), row)
    return parts, unpriced


def total(st, card_usd, card_unpriced, start, end, prices, dash):
    """Combine card spend, build-host spend ledgers, and today's outside-cost.json."""
    c_usd = float(card_usd) if _finite_nonneg(card_usd) else 0.0
    c_unp = int(card_unpriced) if isinstance(card_unpriced, int) and not isinstance(card_unpriced, bool) and card_unpriced >= 0 else 0
    parts = {}
    if c_usd > 0:
        parts["cards"] = c_usd
    unpriced = c_unp
    if st and dash is not None:
        lp, lu = host_ledgers_cost(st, start, end, prices, dash)
        for k, v in lp.items():
            parts[k] = parts.get(k, 0.0) + v
        unpriced += lu
    today = day_str(start)
    op, ou, read_at, _ = read_outside(st, today)
    for k, v in op.items():
        parts[k] = parts.get(k, 0.0) + v
    unpriced += ou
    out = {"usd": round(sum(parts.values()), 6), "unpriced": unpriced, "parts": parts}
    if read_at:
        out["outsideReadAt"] = read_at
    return out


def _is_stale(read_at, now):
    if not isinstance(read_at, str):
        return False
    at = iso_epoch(read_at)
    return at is not None and now - at > STALE_SEC


def split_note(parts, read_at=None, now=None):
    """Format `(cards $..., Foreman $..., ...; outside cost read at ...)` when outside spend is present, else ''."""
    if not isinstance(parts, dict):
        return ""
    has_outside = any(isnum(v) and v > 0 for k, v in parts.items() if k != "cards")
    if not has_outside:
        return ""
    items = []
    seen = set()
    for key, label in SPLIT_ORDER:
        seen.add(key)
        v = parts.get(key)
        if isnum(v) and v > 0:
            items.append(f"{label} {usd(v)}")
    for key in sorted(parts):
        if key not in seen:
            v = parts[key]
            if isnum(v) and v > 0:
                items.append(f"{key} {usd(v)}")
    if not items:
        return ""
    stale = f"; outside cost read at {read_at}" if read_at and now is not None and _is_stale(read_at, now) else ""
    return f" ({', '.join(items)}{stale})"


def merge_parts(spends):
    """Sum parts dicts across multiple project spend readings."""
    merged = {}
    for s in spends:
        if not isinstance(s, dict):
            continue
        p = s.get("parts")
        if isinstance(p, dict) and p:
            for k, v in p.items():
                if _finite_nonneg(v) and v > 0:
                    merged[k] = merged.get(k, 0.0) + float(v)
        elif _finite_nonneg(s.get("usd")) and s["usd"] > 0:
            merged["cards"] = merged.get("cards", 0.0) + float(s["usd"])
    return merged


def oldest_stale_read(spends, now):
    """Return the oldest outsideReadAt among stale readings (> STALE_SEC), else None."""
    oldest = None
    for s in spends:
        ra = s.get("outsideReadAt") if isinstance(s, dict) else None
        if isinstance(ra, str) and _is_stale(ra, now):
            at = iso_epoch(ra)
            if at is not None and (oldest is None or at < oldest[0]):
                oldest = (at, ra)
    return oldest[1] if oldest else None


def daywhy(limit, spent, now=None):
    """Reason string when today's spend reaches 90% of `limit`, else None."""
    if not isnum(limit) or limit <= 0 or not isinstance(spent, dict) or not isnum(spent.get("usd")):
        return None
    if spent["usd"] * 100 < limit * 90 - 1e-6:
        return None
    note = split_note(spent.get("parts"), spent.get("outsideReadAt"), time.time() if now is None else now)
    return f"today's spend {usd(spent['usd'])} is 90% or more of the ${tostring(limit)} daily limit{note}"


def machinedaywhy(limit, total_usd, parts, read_at=None, now=None):
    """Reason string when all projects' spend reaches 90% of `limit`, else None."""
    if not isnum(limit) or limit <= 0 or not isnum(total_usd):
        return None
    if total_usd * 100 < limit * 90 - 1e-6:
        return None
    note = split_note(parts, read_at, time.time() if now is None else now)
    return f"today's spend of every project, {usd(total_usd)}, is 90% or more of the ${tostring(limit)} all-projects daily limit{note}"


def _cli(argv):
    if len(argv) == 4 and argv[0] == "total":
        from types import SimpleNamespace

        from .snapshot.healthin import dashboard
        _, st, start_s, end_s = argv
        try:
            work = json.loads(sys.stdin.read() or "")
            if not isinstance(work, dict) or not isnum(work.get("unpriced")):
                return 1
            card_usd = work.get("usd")
            if card_usd is not None and not isnum(card_usd):
                return 1
            start, end = int(start_s), int(end_s)
            prices = json.loads(os.environ.get("DAYPRICES") or "{}")
        except (ValueError, TypeError):
            return 1
        code = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        dash = dashboard(SimpleNamespace(code=code))
        print(json.dumps(total(st, card_usd or 0, work["unpriced"], start, end, prices, dash), separators=(",", ":")))
        return 0
    if len(argv) == 2 and argv[0] == "why":
        try:
            limit = float(argv[1]) if "." in argv[1] else int(argv[1])
            spent = json.loads(sys.stdin.read() or "")
        except ValueError:
            return 1
        raw_now = os.environ.get("CONVEYOR_NOW") or ""
        try:
            now = float(raw_now) if raw_now else time.time()
        except ValueError:
            now = time.time()
        why = daywhy(limit, spent, now)
        if why is None:
            return 1
        print(why)
        return 0
    print("usage: pylib.daycost total <state-dir> <start> <end> | why <limit>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(_cli(sys.argv[1:]))
