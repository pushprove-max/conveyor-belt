# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: shared cost/token rollup helpers extracted from
# dashboard_limit_requests.py and dashboard_limit_outside.py.
import json
import os
from datetime import datetime, timedelta

import dashboard_limit_pricing as _pricing
import dashboard_limit_usage as _usage


def billing(cache_dir):
    """("subscription" | "api", weekly limit in dollars or None), from billing.json beside the cache folder.

    The file is {"billing": "api", "weeklyLimitUsd": 1000}. Anything else, or no file, is the subscription panel.
    """
    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(cache_dir)), "billing.json")) as f:
            b = json.load(f)
    except (OSError, ValueError):
        return "subscription", None
    if not isinstance(b, dict) or b.get("billing") != "api":
        return "subscription", None
    lim = b.get("weeklyLimitUsd")
    return "api", lim if _usage._num(lim) and lim > 0 else None


def api_week(limit, rows, now, codex_rows=None, codex_partial=False, since=None):
    """Dollars against the weekly limit for a machine that pays by API.

    The week starts Monday 00:00 host-local. Spend is the PRICES table over this host's Claude and Codex
    requests together; with no Codex session folder (codex_rows None) its share is not measured and the
    total is Claude's alone. With no limit there is no goal or pace. `since` starts the window later than
    Monday: build() passes midnight for the day's spend, so the day and the week are priced by one sum.
    """
    d = datetime.fromtimestamp(now)
    mon = (d - timedelta(days=d.weekday())).replace(hour=0, minute=0, second=0, microsecond=0)
    start, end = mon.timestamp() if since is None else since, (mon + timedelta(days=7)).timestamp()
    out = {"limitUsd": limit, "spentUsd": None, "goalUsd": None, "underUsd": None, "paceSec": None,
           "timeLeftSec": round(end - now), "windowStart": _usage.iso(start), "resetsAt": _usage.iso(end),
           "requests": None, "unpricedRequests": None, "history": None,
           "claudeUsd": None, "codexUsd": None, "estimatedUsd": None, "unpricedModels": None, "complete": False}
    if rows is None and codex_rows is None:
        return out
    week = sorted(((r, cx) for rs, cx in ((rows or [], False), (codex_rows or [], True)) for r in rs if start <= r[0] <= now),
                  key=lambda t: t[0][0])
    costs = [(r, cx, _pricing.price(r)) for r, cx in week]
    priced = [(r[0], c) for r, _, c in costs if c is not None]
    # Complete means the total can be trusted as the whole spend: both providers read, every Codex session
    # opened (codex_partial is codex_requests' missed list, non-empty), and nothing unpriced.
    out.update(requests=len(week), unpricedRequests=len(week) - len(priced),
               complete=rows is not None and codex_rows is not None and not codex_partial and len(week) == len(priced),
               unpricedModels=sorted({x[1] for r, _, c in costs if c is None for x in [r] + r[7:]
                                      if _pricing.canon(x[1]) not in _pricing.PRICES and _pricing.estimate(_pricing.canon(x[1])) is None}))
    if week and not priced:
        return out
    spent, hist = 0.0, []
    for at, c in priced:
        spent += c
        # One point per hour: the running total at that hour's last request.
        if hist and int(hist[-1][0] // 3600) == int(at // 3600):
            hist.pop()
        hist.append((at, spent))

    def share(read, cx):
        # A provider not read, or with requests none of which price, has no dollar figure: $0 would claim one.
        mine = [c for _, x, c in costs if x == cx]
        return None if read is None or (mine and all(c is None for c in mine)) else sum(c for c in mine if c is not None)

    out.update(spentUsd=spent, history=[{"at": _usage.iso(a), "usd": u} for a, u in hist + [(now, spent)]],
               claudeUsd=share(rows, False), codexUsd=share(codex_rows, True),
               estimatedUsd=sum(c for r, _, c in costs if c is not None and _pricing.estimated(r)))
    if limit is not None:
        goal = limit * (now - start) / (end - start)
        out.update(goalUsd=round(goal, 2), underUsd=round(goal - spent, 2), paceSec=round((goal - spent) / limit * (end - start)))
    return out


def model_calls(rows):
    """Each request row and the advisor calls inside it (request_row), as rows of their own."""
    return [x for r in rows for x in [r] + r[7:]]


def cache_day(rows, now):
    """The last 24 h's requests (advisor calls too) whose input, cache write and cache read counts are all known."""
    return [r for r in model_calls(rows) if r[0] >= now - 86400 and None not in (r[2], r[3], r[4], r[5])]


def cache_write_pct(rows, now):
    """Share of the last 24 h's input tokens (new + cache write + cache read) written to cache, in percent.

    A request with any of those four counts unknown is left out of both sides,
    never read as 0; with no fully known request in the day the share is None.
    """
    if rows is None:
        return None
    day = cache_day(rows, now)
    writes = sum(r[3] + r[4] for r in day)
    total = writes + sum(r[2] + r[5] for r in day)
    return writes * 100 / total if total > 0 else None


def _resolve_model(m):
    if not isinstance(m, str) or not m:
        return m
    found = _pricing.known(m)
    if found:
        return found
    if m.startswith("opencode:"):
        bare = m.removeprefix("opencode:").rsplit("/", 1)[-1]
        if bare:
            found = _pricing.known(bare)
            if found:
                return found
    return m


def _call_cost(row, reported):
    """(dollars, whether an estimate) of a call: as `_pricing.priced()` gives it when OpenCode reported no cost (None).
    Else, as a card's step (model_usd()), at the owner's price of its model, or of the model it is an alias of, in force
    when it ran; with none, the cost reported."""
    if reported is None:
        return _pricing.priced(row, _resolve_model)

    def now():
        m, k = row[1], _pricing.known(row[1])
        # The built-in table has no opencode: ID, so a row for one is the owner's.
        if k and (m.startswith("opencode:") or k in _pricing.OVERRIDDEN):
            return _pricing.priced(row, _pricing.known)
        return reported, False

    return _pricing.then(row[0], now, lambda got: got[0] is not None)


def summarize_items(items, *, partial=False):
    """Sum priced calls, tokens, estimates, and unpriced call count without dropping known spend.

    Each item is `(row, reported)` where `reported` is None or OpenCode's reported cost, a positive float
    (`_call_cost()`); a third part is the tables of its project's own prices (`_pricing.tables_of()`), None for the
    machine's.
    """
    tokens, has_tokens, tok_unknown = 0, False, False
    usd, priced_n, left_out = 0.0, 0, 0
    estimate = False
    for row, reported, *tables in items:
        for x in model_calls([row]):
            for i in (2, 3, 4, 6):
                v = x[i]
                if isinstance(v, (int, float)) and not isinstance(v, bool):
                    tokens += v
                    has_tokens = True
                else:
                    tok_unknown = True
        with _pricing.using(tables[0] if tables else None):
            c, guessed = _call_cost(row, reported)
        if c is None:
            left_out += 1
        else:
            usd += c
            priced_n += 1
        estimate |= guessed
    return {
        "tokens": tokens if has_tokens or not tok_unknown else None,
        "usd": usd if priced_n or not left_out else None,
        "estimate": estimate,
        "leftOut": left_out,
        "partial": bool(partial),
    }


def ledger_cost(states, path, since, now, previous=None, tables=None):
    """Sum entries in `[since, now]` from `<state>/<path>`, keeping known totals if an entry is unpriced. tables:
    {state: the tables of its project's own prices (`_pricing.tables_of()`)}, the machine's for a state not in it."""
    tokens, costs = [], []
    estimate = False
    partial = False
    left_out = 0
    if previous:
        prev_tok = previous.get("tokens")
        prev_usd = previous.get("usd")
        prev_lo = int(previous.get("leftOut") or 0)
        # Skip zero-item placeholders from summarize_items([]) or empty ledgers so unpriced/unread entries stay None.
        if prev_tok is None or prev_tok != 0 or (prev_usd is not None and prev_usd != 0) or prev_lo > 0:
            tokens.append(prev_tok)
            if prev_usd is not None:
                costs.append(prev_usd)
        estimate = bool(previous.get("estimate"))
        left_out = prev_lo
        partial = bool(previous.get("partial"))
    for state in states:
        file = os.path.join(state, path)
        try:
            with open(file) as stream:
                for line, raw in enumerate(stream, 1):
                    entry = json.loads(raw)
                    at = _usage.epoch(entry["time"])
                    if at is None:
                        raise ValueError(f"{file}:{line}: invalid spend time")
                    if not since <= at <= now:
                        continue
                    step = entry["step"]
                    if step is None and entry["usd"] == 0:  # No event reached a model.
                        continue
                    usage = step.get("usage")
                    if step.get("unread"):
                        tokens.append(None)
                    elif step.get("tokens"):
                        tokens.extend(step["tokens"].values())
                        for part in (step.get("stats") or {}).get("approvals", {}).get("parts", []):
                            tokens.extend(part["usage"][key] for key in ("input", "write", "output"))
                    elif usage:  # Claude plan and check records keep the usage split alone.
                        tokens.extend(usage[key] for key in ("input", "write", "write1h", "output"))
                    else:
                        tokens.append(None)
                    if path == "foreman/antigravity-spend.jsonl" and usage:
                        row = [at, step["model"], *(usage[k] for k in ("input", "write", "write1h", "read", "output"))]
                        with _pricing.using((tables or {}).get(state)):
                            c, guessed = _pricing.priced(row, lambda m: _pricing.known(m) or m)
                        if c is None:
                            left_out += 1
                        else:
                            costs.append(c)
                        estimate |= guessed
                    else:
                        c = entry["usd"]
                        if c is None:
                            left_out += 1
                        else:
                            costs.append(c)
        except FileNotFoundError:
            continue
        except OSError:
            partial = True
    known_tok = [t for t in tokens if t is not None]
    out = {
        "tokens": sum(known_tok) if known_tok or not tokens else None,
        "usd": sum(costs) if costs or not left_out else None,
        "estimate": estimate,
    }
    if left_out or (previous and "leftOut" in previous):
        out["leftOut"] = left_out
    if partial or (previous and "partial" in previous):
        out["partial"] = partial
    return out


def _models_run(items):
    """The model IDs the items' calls ran, sorted: for the alert of a model with no price (noprice(), lib/control.sh). A
    call of no model, or one whose record names none, has none; a speed's ID is its model's when that has no price."""
    out = set()
    for x in model_calls([row for row, *_ in items]):
        m = x[1]
        if not isinstance(m, str) or m in ("", "<synthetic>") or m.startswith("unknown "):
            continue
        m = m.removesuffix(_pricing.UNKNOWN_TIER)
        base = m.removesuffix(":fast")
        out.add(m if _pricing.known(base) else base)
    return sorted(out)
