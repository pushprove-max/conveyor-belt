# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_limit.py: the price tables, the pack's prices put over them, a request's price, the cards' and
# a benchmark trial's costs, and the week's cost.
import contextlib
import copy
import hashlib
import json
import os
import re
import time
from datetime import datetime

import dashboard_limit_requests as _requests
import dashboard_limit_usage as _usage

# List prices in $ per million tokens: (input, output, cache read). Cache writes
# are 1.25x input for the 5-minute TTL and 2x for 1 hour. Source:
# https://platform.claude.com/docs/en/about-claude/pricing, read 2026-12-12, and
# https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6, read 2026-12-21
# for claude-opus-5-6 and claude-sonnet-5-6.
# The ":fast" Claude rows are that page's "Fast mode pricing" table, read
# 2026-12-12; the cache multipliers stack on the fast input price. The gpt-*
# rows are Codex's models, from the Standard and Fast tables of
# https://developers.openai.com/api/docs/pricing, read 2026-12-12 (a cache
# write is 1.25x input there too; "priority" in a Codex log is its fast mode).
# The gemini-* rows are the Gemini models antigravity (agy) runs, as its model
# page https://antigravity.google/docs/models lists them, read 2026-11-29, at
# the Standard paid tier of https://aistudio.google.com/docs/pricing, read
# 2026-12-12 (gemini-3.1-pro is that page's gemini-3.1-pro-preview;
# gemini-helium is from agy 1.6.0, 2026-12-18). That
# page doubles Gemini 4 Argon and Gemini 4 Carbon from 2026-12-01, and Gemini
# 3.8 Flash and Gemini 3.6 Flash from 2027-01-01 (PRICES_FROM). agy's Gemini
# 3.7 Flash has no price there, so it stays unpriced. An agy slug names its
# effort at its end (gemini-4-neon-high, claude-opus-5-5-high): known()
# prices it as the model without it.
# A mode with no published price is priced by estimate() and its dollars are
# reported as estimated. A model with no row and nothing to estimate from is
# unpriced, never $0. Haiku 5.5 steps up for prompts over 100K tokens (input +
# cache read + cache write) and the gpt-* models over 272K: PRICES holds the
# short-prompt rate, LONG_PRICES the rest, LONG_AT a threshold that is not 100K.
PRICES = {
    "claude-fable-5-2": (8.0, 40.0, 0.20),
    "claude-mythos-5-2": (8.0, 40.0, 0.20),
    "claude-fable-5-1": (10.0, 50.0, 0.25),
    "claude-mythos-5-1": (10.0, 50.0, 0.25),
    "claude-fable-5": (10.0, 50.0, 1.00),
    "claude-mythos-5": (10.0, 50.0, 1.00),
    "claude-opus-5-6": (4.0, 20.0, 0.20),
    "claude-opus-5-5": (4.0, 20.0, 0.20),
    "claude-opus-5": (5.0, 25.0, 0.50),
    "claude-opus-4-8": (5.0, 25.0, 0.50),
    "claude-opus-4-7": (5.0, 25.0, 0.50),
    "claude-opus-4-6": (5.0, 25.0, 0.50),
    "claude-opus-4-5": (5.0, 25.0, 0.50),
    "claude-sonnet-5-6": (2.0, 10.0, 0.10),
    "claude-sonnet-5-5": (2.0, 10.0, 0.10),
    "claude-sonnet-5": (2.0, 10.0, 0.20),
    "claude-sonnet-4-6": (3.0, 15.0, 0.30),
    "claude-sonnet-4-5": (3.0, 15.0, 0.30),
    "claude-haiku-5-5": (0.10, 0.50, 0.01),
    "claude-haiku-4-5": (1.0, 5.0, 0.10),
    "claude-fable-5-2:fast": (16.0, 80.0, 0.40),
    "claude-mythos-5-2:fast": (16.0, 80.0, 0.40),
    "claude-opus-5-6:fast": (8.0, 40.0, 0.40),
    "claude-opus-5-5:fast": (8.0, 40.0, 0.40),
    "claude-opus-5:fast": (10.0, 50.0, 1.00),
    "claude-opus-4-8:fast": (10.0, 50.0, 1.00),
    "gpt-6.1-sol": (2.0, 10.0, 0.10),
    "gpt-6.1-sol:fast": (4.0, 20.0, 0.20),
    "gpt-6-astra": (10.0, 50.0, 1.00),
    "gpt-6-astra:fast": (20.0, 100.0, 2.00),
    "gpt-6.2-sol": (2.0, 10.0, 0.10),
    "gpt-6.2-sol:fast": (4.0, 20.0, 0.20),
    "gpt-6.2-astra": (8.0, 40.0, 0.40),
    "gpt-6.2-astra:fast": (16.0, 80.0, 0.80),
    "gpt-6.3-astra": (8.0, 40.0, 0.40),
    "gpt-6.3-astra:fast": (16.0, 80.0, 0.80),
    "gpt-6.1-terra": (1.0, 5.0, 0.05),
    "gpt-6.1-terra:fast": (2.0, 10.0, 0.10),
    "gpt-6-sol": (2.0, 10.0, 0.20),
    "gpt-6-sol:fast": (4.0, 20.0, 0.40),
    "gpt-6-luna": (0.10, 0.50, 0.01),
    "gpt-6-luna:fast": (0.20, 1.00, 0.02),
    "gpt-5.6-sol": (5.0, 30.0, 0.50),
    "gpt-5.6-sol:fast": (10.0, 60.0, 1.00),
    "gpt-5.6-terra": (2.0, 12.0, 0.20),
    "gpt-5.6-terra:fast": (4.0, 24.0, 0.40),
    "gpt-5.6-luna": (0.20, 1.20, 0.02),
    "gpt-5.6-luna:fast": (0.40, 2.40, 0.04),
    "gemini-4-neon": (3.0, 15.0, 0.15),
    "gemini-4-argon": (2.0, 10.0, 0.10),
    "gemini-4-carbon": (2.0, 10.0, 0.10),
    "gemini-4-hydrogen": (1.50, 7.50, 0.075),
    "gemini-helium": (1.50, 7.50, 0.075),
    "gemini-3.8-flash": (0.75, 3.75, 0.075),
    "gemini-3.6-flash": (0.75, 3.75, 0.075),
    "gemini-3.1-pro": (2.0, 12.0, 0.20),
}
# A dated price change: {model: (the first UTC day of the new rate, the new rate)}. PRICES holds the rate before it;
# rate_at() prices a step at the rate of the day it ran.
PRICES_FROM = {"gemini-4-argon": ("2026-12-01", (4.0, 20.0, 0.20)),
               "gemini-4-carbon": ("2026-12-01", (4.0, 20.0, 0.20)),
               "gemini-3.8-flash": ("2027-01-01", (1.50, 7.50, 0.15)),
               "gemini-3.6-flash": ("2027-01-01", (1.50, 7.50, 0.15))}
LONG_PRICES = {"claude-haiku-5-5": (0.50, 2.50, 0.05),
               "gpt-6.1-sol": (4.0, 15.0, 0.20), "gpt-6.1-sol:fast": (8.0, 30.0, 0.40),
               "gpt-6-astra": (20.0, 75.0, 2.00), "gpt-6-astra:fast": (40.0, 150.0, 4.00),
               "gpt-6.2-sol": (4.0, 15.0, 0.20), "gpt-6.2-sol:fast": (8.0, 30.0, 0.40),
               "gpt-6.2-astra": (16.0, 60.0, 0.80), "gpt-6.2-astra:fast": (32.0, 120.0, 1.60),
               "gpt-6.3-astra": (16.0, 60.0, 0.80), "gpt-6.3-astra:fast": (32.0, 120.0, 1.60),
               "gpt-6.1-terra": (2.0, 7.50, 0.10), "gpt-6.1-terra:fast": (4.0, 15.0, 0.20),
               "gpt-6-sol": (4.0, 15.0, 0.40), "gpt-6-sol:fast": (8.0, 30.0, 0.80),
               "gpt-6-luna": (0.20, 0.75, 0.02), "gpt-6-luna:fast": (0.40, 1.50, 0.04),
               "gpt-5.6-sol": (10.0, 45.0, 1.00), "gpt-5.6-sol:fast": (20.0, 90.0, 2.00),
               "gpt-5.6-terra": (4.0, 18.0, 0.40), "gpt-5.6-terra:fast": (8.0, 36.0, 0.80),
               "gpt-5.6-luna": (0.40, 1.80, 0.04), "gpt-5.6-luna:fast": (0.80, 3.60, 0.08)}
LONG_PROMPT = 100_000
LONG_AT = {m: 272_000 for m in LONG_PRICES if m.startswith("gpt-")}


UNKNOWN_TIER = ":tier-unknown"  # a Codex response whose speed tier nothing recorded (codex_row)


def estimate(model):
    """The price of a mode the vendor does not publish: a fast mode is twice its model's standard rate, the multiple
    both vendors publish for the fast modes they do list; a response of unknown tier is its model's standard rate.
    None when there is nothing near to estimate from."""
    if model.endswith(UNKNOWN_TIER):
        return PRICES.get(model[:-len(UNKNOWN_TIER)])
    base = PRICES.get(model[:-5]) if model.endswith(":fast") else None
    return tuple(2 * x for x in base) if base else None


# An estimated fast mode steps up for long prompts where its model does: the same doubling, on the long rate.
LONG_PRICES.update({f"{m}:fast": tuple(2 * x for x in p) for m, p in list(LONG_PRICES.items())
                    if not m.endswith(":fast") and f"{m}:fast" not in PRICES})
# An unknown tier steps up where its model's standard rate does, at the same threshold.
LONG_PRICES.update({m + UNKNOWN_TIER: p for m, p in list(LONG_PRICES.items()) if ":" not in m})
LONG_AT.update({m + UNKNOWN_TIER: n for m, n in list(LONG_AT.items()) if ":" not in m})


OVERRIDDEN = set()  # the models use_prices() priced from the pack's overrides
# Another model ID that means a model, and that model (use_prices, canon): the built-in ones, then the owner's
# aliases. gpt-daybreak-blue-latest has no price of its own: OpenAI's model page names it a deprecated alias whose
# snapshot is gpt-5.6-sol. gemini-4-helium maps to agy's gemini-helium row. The gemini-pro-orchestrator names are agy's
# for Gemini 4 Carbon and Gemini 4 Neon.
ALIASES = {"gpt-daybreak-blue-latest": "gpt-5.6-sol",
           "gemini-4-helium": "gemini-helium",
           "gemini-pro-orchestrator": "gemini-4-carbon",
           "gemini-pro-orchestrator-neon": "gemini-4-neon"}
PRICE_KEYS = ("input", "output", "cacheRead")


def canon(m):
    """The model an ID is priced as: an alias's model, keeping the alias's :fast or unknown-tier mark; else the ID."""
    if not isinstance(m, str):
        return m
    if m in ALIASES:
        return ALIASES[m]
    for tail in (":fast", UNKNOWN_TIER):
        if m.endswith(tail) and m[:-len(tail)] in ALIASES:
            return ALIASES[m[:-len(tail)]] + tail
    return m


def display(m):
    """The display name a model ID has when the pack gives it none: one made from a built-in ID (claude-opus-5-5 is
    "Opus 5.5", gpt-6.1-sol is "GPT-6.1 Sol"), else the ID itself."""
    c = re.fullmatch(r"claude-([a-z]+)-(\d+(?:-\d+)?)", m)
    if c:
        return f"{c.group(1).capitalize()} {c.group(2).replace('-', '.')}"
    g = re.fullmatch(r"gpt-([\d.]+)-([a-z]+)", m)
    return f"GPT-{g.group(1)} {g.group(2).capitalize()}" if g else m


def write_rate(p):
    """The 5-minute cache write price of a row: its own fourth price, else 1.25 times its input price."""
    return p[3] if len(p) > 3 else p[0] * 1.25


# A watch process prices many snapshots. Each pack replaces the previous one, including aliases and removed tiers.
_MUTABLE_DICTS = {"PRICES": PRICES, "ALIASES": ALIASES, "LONG_PRICES": LONG_PRICES, "LONG_AT": LONG_AT}
_BUILTINS = {**{name: table.copy() for name, table in _MUTABLE_DICTS.items()}, "OVERRIDDEN": OVERRIDDEN.copy()}


def _reset_builtins():
    """Restore each mutable pricing table in place from _BUILTINS, preserving object identity across importers."""
    for name, target in _MUTABLE_DICTS.items():
        target.clear()
        target.update(_BUILTINS[name])
    OVERRIDDEN.clear()
    OVERRIDDEN.update(_BUILTINS["OVERRIDDEN"])
    ERAS.clear()


# The prices before each change of them, oldest first: [(the epoch they held until, their tables)] (use_prices).
ERAS = []
# The key of the earlier prices in the prices in force (conveyor/pylib/hostprices.py inforce()): no model has this ID.
HISTORY = ""
_TABLES = (*_MUTABLE_DICTS, "OVERRIDDEN", "ERAS")


@contextlib.contextmanager
def using(tables):
    """Price with tables ({name: table}, tables_of()) in place of this module's until the block ends; None: no change."""
    g = globals()
    was = {k: g[k] for k in tables or ()}
    g.update(tables or {})
    try:
        yield
    finally:
        g.update(was)


def tables_of(prices):
    """The tables of these prices in force over the built-in ones, for using()."""
    with using({**{k: t.copy() for k, t in _BUILTINS.items()}, "ERAS": []}):
        use_prices(prices)
        return {k: globals()[k] for k in _TABLES}


def then(when, fn, ok):
    """fn() at the prices in force at `when` (epoch), so a later change of a price does not change a cost already
    recorded. Where those give none (ok(what fn gives) is false), the first later prices that do; with no such time, or
    no such prices, those of now."""
    for until, tables in ERAS if when is not None else ():
        if when < until:
            with using(tables):
                out = fn()
            if ok(out):
                return out
    return fn()


_made = ({}, [])  # the last prices with a history and their ERAS: card summaries price one card a call with the same ones


def _eras(prices):
    """ERAS of prices in force: each list before a change, made from the one after it, last change first."""
    global _made
    if not prices.get(HISTORY):
        return []
    if _made[0] == prices:
        return _made[1]
    at, out = {m: e for m, e in prices.items() if m != HISTORY}, []
    for c in reversed(prices[HISTORY]["was"]):
        at = {m: e for m, e in {**at, **c["prices"]}.items() if e is not None}
        until = _usage.epoch(c["until"])
        if until is None:
            raise ValueError(f"an earlier model price has no time: {c['until']}")
        out.insert(0, (until, tables_of(at)))
    _made = (copy.deepcopy(prices), out)
    return out


def use_prices(prices):
    """The owner's model prices in force (the machine's list with the pack's `prices` over it, conveyor/pylib/hostprices.py
    merge(): {model: {input, output, cacheRead, cacheWrite, name, aliases}}, $ per million tokens) put over the table above, for card_costs and build. A model with the three prices (cacheWrite is
    optional: with none, a 5-minute cache write is 1.25 times input; a 1-hour one is always twice input) is priced at
    them: one the table has not got (an added model) as a built-in one. An override wins over the model's built-in
    row, over its fast mode (estimated at twice the override, unless the override names the :fast model itself) and
    over its long-prompt rate: it is one rate for every prompt size. An entry whose rates are not numbers of 0 or more
    prices nothing: its model keeps its built-in row, or stays unpriced. An OpenCode model (opencode:<provider>/<model>)
    with prices is priced at them, in place of the cost OpenCode reports (card_costs).
    name is the model's display name, which the Board shows over its own (display). aliases are other model IDs that mean the model (a proxy's or another
    provider's ID for it): a request or step with one is priced as the model (canon). An alias that is a model itself,
    priced by the table or named in the pack, is left out: an alias never re-prices a model. A pack alias with
    the ID of a built-in alias replaces that one. Under HISTORY, the prices before each change of them: a step or a
    request is priced at those in force when it ran (then)."""
    num = lambda x: not isinstance(x, bool) and isinstance(x, (int, float)) and x >= 0
    entries, pack = prices if isinstance(prices, dict) else {}, {}
    for m, p in sorted(entries.items()):
        if not m or not isinstance(p, dict):
            continue
        rate, w = [p.get(k) for k in PRICE_KEYS], p.get("cacheWrite")
        if all(num(x) for x in rate) and (w is None or num(w)):
            PRICES[m] = tuple(rate) + (() if w is None else (w,))
            OVERRIDDEN.add(m)
        for a in p.get("aliases") if isinstance(p.get("aliases"), list) else []:
            if isinstance(a, str) and a and a != m:
                pack.setdefault(a, m)
    # The pack's alias wins over a built-in alias of the same ID: prices.sh saves it with no error, so the pack means it.
    ALIASES.update(pack)
    for a in [a for a in ALIASES if a in PRICES or a in entries]:
        del ALIASES[a]
    for m in OVERRIDDEN:
        modes = [m] if ":" in m else [m, m + ":fast", m + UNKNOWN_TIER]
        for x in modes:
            if x not in OVERRIDDEN:
                PRICES.pop(x, None)
            if x == m or x not in OVERRIDDEN:
                LONG_PRICES.pop(x, None)
                LONG_AT.pop(x, None)
    ERAS[:] = _eras(entries)


def priced(row, name=None):
    """(the dollars of a request at the prices in force when it ran, None when it has no price; whether it, or an
    advisor call inside it, is priced by estimate()). name, when given, gives the model its ID is priced as then."""
    def now():
        r = [row[0], name(row[1]), *row[2:]] if name else row
        return _price(r), any(canon(x[1]) not in PRICES and estimate(canon(x[1])) is not None for x in [r] + r[7:])
    return then(row[0], now, lambda got: got[0] is not None)


def estimated(row):
    return priced(row)[1]


def price(row):
    return priced(row)[0]


def _price(row):
    m = canon(row[1])
    # A dated price change counts from its day, as for a card's step.
    p = rate_at(m, None if row[0] is None else _usage.iso(row[0])) if m in PRICES_FROM else PRICES.get(m) or estimate(m)
    if p is None:
        # Every count present and 0 costs $0 at any price; a missing count is unknown, so it stays unpriced.
        return 0.0 if row[2:7] == [0, 0, 0, 0, 0] and not row[7:] else None
    # A count the usage lacks is unknown, not 0: the request is unpriced, for every model.
    if any(not isinstance(n, (int, float)) for n in row[2:7]):
        return None
    if m in LONG_PRICES and sum(row[2:6]) > LONG_AT.get(m, LONG_PROMPT):
        p = LONG_PRICES[m]
    inp, out, read = p[:3]
    i, w5, w1, r, o = row[2:7]
    # An advisor row with no price leaves the whole request unpriced: a partial total would read as complete.
    advisors = [_price(a) for a in row[7:]]
    if None in advisors:
        return None
    return (i * inp + w5 * write_rate(p) + w1 * inp * 2 + r * read + o * out) / 1e6 + sum(advisors)


def lane_transcripts(projects, since):
    """Yield the same transcript files for session counts and the live price key."""
    for root, _, files in os.walk(projects):
        for name in files:
            if not name.endswith(".jsonl"):
                continue
            path = os.path.join(root, name)
            try:
                st = os.stat(path)
            except OSError:
                continue
            if st.st_mtime >= since:
                yield path, st


def lane_models(projects, worktree, since, kept=None):
    """{model ID: the sessions that ran it} of the Claude Code sessions run in `worktree` (a research lane, whose
    sessions are no card's step) from `since` (epoch) on, read from their transcripts under `projects` (Claude Code's
    projects folder: one folder a working folder, its path with each other character than a letter or a digit as -,
    and subagents' transcripts below it). Claude Code files a session under the folder it began in, and each line
    carries the folder it works in then (cwd): a session begun in the main checkout, or in any other folder, that
    works in the worktree later is filed under that folder, so every folder is read. A line counts only when its own
    cwd is the worktree or inside it; one that does not hold the worktree's path as JSON writes it is not parsed.
    "<synthetic>" is no model: Claude Code writes it on a message no model answered. A file that cannot be read
    counts nothing.

    With `kept` (a file), each transcript's counted lines are kept there under its path, modification time and size,
    and under the worktree and this script's code: a transcript as it was at the last call is not read again. A
    missing, unreadable or other key's file keeps nothing, and every transcript is read."""
    if not isinstance(projects, str) or not isinstance(worktree, str) or not worktree.startswith("/") or since is None:
        return {}
    wt = json.dumps(worktree.rstrip("/"), ensure_ascii=False)[1:-1].encode("utf-8", "replace")
    key = lanes_key(worktree) if kept else None
    was = lanes_kept(kept, key) if kept else {}
    # now: {path: [mtime_ns, size, [[model, session, line time], ...]]} of the transcripts of this call. The line
    # time is kept, not the test against `since`: since moves at each call, so a line drops out when it is too old.
    now, out = {}, {}
    for path, st in lane_transcripts(projects, since):
        try:
            old = was.get(path)  # lanes_kept() let in only [mtime_ns, size, hits] entries
            # A file that can no longer be read counts nothing, as in a full read: chmod keeps its time and size,
            # so a kept entry is reused only while the file can be read; else lane_hits() raises OSError.
            same = old is not None and old[:2] == [st.st_mtime_ns, st.st_size] and os.access(path, os.R_OK)
            now[path] = old if same else [st.st_mtime_ns, st.st_size, lane_hits(path, wt, worktree)]
        except OSError:
            continue
        for m, s, t in now[path][2]:
            if t >= since:
                out.setdefault(m, set()).add(s)
    if kept and now != was:
        lanes_keep(kept, key, now)
    return {m: len(s) for m, s in out.items()}


def lanes_keep(kept, key, files):
    """lane_models' transcripts written to `kept` through a file of its own and one rename. A concurrent call
    never reads half of it. A write that fails leaves no file of its own. The
    file names transcripts, so only its owner can read it (private_open)."""
    tmp = f"{kept}.{os.getpid()}"
    try:
        with _usage.private_open(tmp) as f:
            json.dump({"key": key, "files": files}, f, separators=(",", ":"))
        os.replace(tmp, kept)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def lanes_key(worktree):
    """Include the worktree and the pricing code so a change to how a line is counted reads every transcript again."""
    code = hashlib.sha256()
    for p in (_usage._MAIN_FILE, *_usage.PARTS):
        with open(p, "rb") as f:
            code.update(f.read())
    return hashlib.sha256(json.dumps([worktree, code.hexdigest()]).encode()).hexdigest()


def lanes_kept(kept, key):
    """The transcripts lane_models kept in `kept` under `key` ({path: [mtime_ns, size, hits]}); {} when the file is
    missing, cannot be read, has another key, or holds an entry of another shape: every transcript is then read."""
    try:
        with open(kept, encoding="utf-8") as f:
            k = json.load(f)
    except (OSError, ValueError):
        return {}
    files = k.get("files") if isinstance(k, dict) and k.get("key") == key else None
    ok = isinstance(files, dict) and all(
        isinstance(v, list) and len(v) == 3 and isinstance(v[2], list)
        and all(isinstance(h, list) and len(h) == 3 and isinstance(h[0], str) and isinstance(h[1], str)
                and isinstance(h[2], (int, float)) for h in v[2])
        for v in files.values())
    return files if ok else {}


def lane_hits(path, wt, worktree):
    """[[model, session, line time (epoch, 0 when none)], ...] of the lines of one transcript that lane_models counts,
    with no test of the time: the caller tests it against its `since`. Raises OSError when the file cannot be read."""
    hits = []
    with open(path, "rb") as f:
        for line in f:
            if b'"model"' not in line or wt not in line:
                continue
            try:
                r = json.loads(line)
            except ValueError:
                continue
            msg = r.get("message") if isinstance(r, dict) else None
            m = msg.get("model") if isinstance(msg, dict) else None
            # m first: a line that is no JSON object has no model, so r.get is never asked of it.
            if not isinstance(m, str) or m in ("", "<synthetic>") or r.get("type") != "assistant" \
                    or not _requests.under(r.get("cwd"), [worktree]):
                continue
            hits.append([m, r.get("sessionId") if isinstance(r.get("sessionId"), str) else path,
                         _usage.epoch(r.get("timestamp")) or 0])
    return hits


def rate_at(m, when):
    """The PRICES row of m at the time `when` (a step's ISO time, 2026-11-29T08:50:58Z): the new rate of PRICES_FROM
    on and after its day, else PRICES[m]. A `when` that does not start with a date is today (UTC). A rate the pack
    sets (OVERRIDDEN) is one rate on every day."""
    w = when[:10] if isinstance(when, str) and re.match(r"\d{4}-\d{2}-\d{2}", when) else time.strftime("%Y-%m-%d", time.gmtime())
    day, p = PRICES_FROM.get(m, (None, None))
    return p if day is not None and m not in OVERRIDDEN and w >= day else PRICES[m]


def known(m):
    """The price row a model ID is priced at (the ID, or it with no [1m] and no date at its end, or an agy Gemini or
    Claude slug with no effort at its end, through the pack's aliases; a claude- ID is also tried with each dot between
    two digits as a dash: claude-opus-5.5 is claude-opus-5-5), or None when the table has no row for it."""
    if not isinstance(m, str):
        return None
    for x in dict.fromkeys((m, re.sub(r"(?<=\d)\.(?=\d)", "-", m) if m.startswith("claude-") else m)):
        agy = re.sub(r"^((?:gemini|claude)-.+)-(?:low|medium|high|xhigh|max)$", r"\1", x)
        for c in (x, re.sub(r"\[[^]]*\]$", "", x), re.sub(r"-\d{8}$", "", re.sub(r"\[[^]]*\]$", "", x)), agy):
            if canon(c) in PRICES:
                return canon(c)
    return None


# The name Codex gives its own approval checks. Codex does not say which model answers, so the owner can look up no
# price: it has no row in PRICES, and the Board shows its tokens with "no price".
CODEX_REVIEWER = "codex-auto-review"


def unpriced(part):
    """Of the model IDs `models` names, those with no price row (known), after the part's `prices` (those in force) are
    put over the table: what Needs you counts (noprice(), lib/control.sh). An OpenCode model keeps the cost OpenCode
    reports, so it is never one; nor is CODEX_REVIEWER, whose price the owner is not asked for."""
    _reset_builtins()  # the snapshot asks it in the daemon, where another call can have left its prices
    use_prices(part.get("prices") if isinstance(part.get("prices"), dict) else {})
    ms = list(part.get("models")) if isinstance(part.get("models"), list) else []
    return sorted({m for m in ms if isinstance(m, str) and m and m != CODEX_REVIEWER and not m.startswith("opencode:")
                   and known(m) is None})


class _CardPricing:
    def __init__(self, unrounded, since):
        self.unrounded = unrounded
        self.since = since

    def ran(self, step):
        st = step.get("stats") if isinstance(step.get("stats"), dict) else {}
        # <synthetic> is the model Claude Code names on a message no model answered: no model ran, and it has no price.
        # Lines written before sessionread.jq left it out still hold it.
        by = st.get("byModel")
        if isinstance(by, dict):
            by = {m: v for m, v in by.items() if m != "<synthetic>"}
            if by:
                return by
        ms = st.get("models")
        ms = [m for m in ms if m != "<synthetic>"] if isinstance(ms, list) else None
        if ms and len(ms) == 1 and isinstance(ms[0], str):
            return {ms[0]: None}
        return None

    def model(self, step, models):
        m = step.get("model")
        if not isinstance(m, str) and models is not None:
            m = models.get("codex" if step.get("step") == "review" else "claude")
        return m if isinstance(m, str) and m else None

    def nums(self, u, keys):
        n = [u.get(k, 0) for k in keys] if isinstance(u, dict) else None
        return None if n is None or any(isinstance(x, bool) or not isinstance(x, (int, float)) for x in n) else n

    def split(self, n, p):
        return (n[0] * p[0] + n[1] * write_rate(p) + n[2] * p[0] * 2 + n[3] * p[2] + n[4] * p[1]) / 1e6

    def unread(self, step):
        return isinstance(step.get("unread"), str) and step["unread"] != ""

    def rnd(self, v):
        return v if self.unrounded else round(v, 4)

    def total(self, steps):
        return None if any(s["usd"] is None for s in steps) else self.rnd(sum(s["usd"] for s in steps))

    def counted(self, u):
        return any(self.nums(u, ("input", "write", "write1h", "read", "output")) or ())

    def pos_cost(self, u):
        c = u.get("cost") if isinstance(u, dict) else None
        return not isinstance(c, bool) and isinstance(c, (int, float)) and c > 0

    def zero_ran(self, r):
        if r is None:
            return True
        for v in r.values():
            if v is None:
                continue
            k = self.nums(v, ("input", "write", "write1h", "read", "output"))
            if k is None or any(k):
                return False
        return True

    def zero_tokens(self, tk):
        return (isinstance(tk, dict) and bool(tk)
                and all(not isinstance(v, bool) and isinstance(v, (int, float)) and v == 0 for v in tk.values()))

    def no_model(self, step, r):
        st = step.get("stats")
        by = st.get("byModel") if isinstance(st, dict) else None
        ms = st.get("models") if isinstance(st, dict) else None
        return (not step.get("model") and r is None
                and (by is None or (isinstance(by, dict) and all(m == "<synthetic>" for m in by)))
                and (ms is None or (isinstance(ms, list) and all(m == "<synthetic>" for m in ms))))

    def none_counted(self, step):
        """True when the step counted no token, of its own or in alsoUsed: only such a step takes a median
        (estimate_rest). One that counted some and still has no price (its model has none, OpenCode reported no cost)
        stays unpriced: a median would put a guess in place of the tokens it did count."""
        also = step.get("alsoUsed") if isinstance(step.get("alsoUsed"), list) else []
        return not self.counted(step.get("usage")) and not any(isinstance(a, dict) and self.counted(a.get("usage")) for a in also)

    def step_usd(self, step, models):
        """usd() of the step, with an unread step's alsoUsed ([{model, usage, stats}]: what an earlier try on another model
        counted, or one that named other models that ran it: TRYFOLD, conveyor/lib/session.sh) added, each priced as
        usd() prices every step, a review's as a build's: at the models that try said ran it (its stats), else the
        model it asked for. So its estimate holds every token counted;
        the model priced at is then the one that cost most."""
        also = step.get("alsoUsed") if self.unread(step) and isinstance(step.get("alsoUsed"), list) else []
        also = [a for a in also if isinstance(a, dict) and self.counted(a.get("usage"))]
        if not also:
            return self.usd(step, models)
        d, m, why, by = self.usd(step, models) if self.counted(step.get("usage")) else (0, None, None, {})
        if d is None:
            return d, m, why, by
        by = by or {}
        for a in also:
            x = self.usd({"step": step.get("step"), "model": a.get("model"), "usage": a.get("usage"), "stats": a.get("stats"),
                     "time": step.get("time")}, None)
            if x[0] is None:
                return x
            d = self.rnd(d + x[0])
            for k, v in x[3].items():
                p = by.setdefault(k, {"usd": 0, "tokens": 0})
                p["usd"], p["tokens"] = self.rnd(p["usd"] + v["usd"]), p["tokens"] + v["tokens"]
        return d, max(by, key=lambda k: by[k]["usd"]), None, by

    def at_now(self, step):
        """(step_usd() of a finished step, whether an owner's price prices it) at the prices in use."""
        got = self.step_usd(step, None)
        return got, got[0] is not None and bool(got[3]) and any(x in OVERRIDDEN for x in got[3])

    def usd(self, step, models):
        """(dollars, the model priced at, why it is unpriced, {model: {usd, tokens}}); dollars None when the step
        cannot be priced. models: the models in force, for a running step only (None for a finished one)."""
        u, r = step.get("usage"), self.ran(step)
        if step.get("step") == "test":
            return 0, None, None, None
        # An unread step with tokens counted goes on, priced at them (an estimate: priced() marks it); with none, it
        # waits for estimate_rest.
        if self.unread(step) and not self.counted(u):
            return None, None, f"its token usage could not be read: {step['unread'][:200]}", None
        if step.get("ran") is False or (u is None and models is None and self.no_model(step, r) and self.zero_tokens(step.get("tokens"))):
            return 0, None, None, None
        if u is None:
            return None, None, "no token split recorded (a step recorded before the split was)", None
        n = self.nums(u, ("input", "write", "write1h", "read", "output"))
        if n is None:
            return None, None, "a token count is not a number", None
        m = step.get("model")
        # A non-unread step with zero tokens costs $0 regardless of model (e.g. a rejected or misspelled model slug);
        # keep the normal path when all models are already known or OpenCode reported a positive cost.
        if not any(n) and self.zero_ran(r) and not (isinstance(m, str) and m.startswith("opencode:") and self.pos_cost(u)):
            opencode_unpriced = isinstance(m, str) and m.startswith("opencode:") and known(m) is None
            if opencode_unpriced or (r is None and not (isinstance(m, str) and known(m) is not None)) \
                    or (r is not None and any(known(x) is None for x in r)):
                return 0, None, None, None
        return self.model_usd(step, models, n, r)

    def model_usd(self, step, models, n, r):
        m = step.get("model")
        if isinstance(m, str) and m.startswith("opencode:"):
            if known(m) is not None:
                return self.single_usd(step, n, known(m))
            c = step["usage"].get("cost")
            if isinstance(c, bool) or not isinstance(c, (int, float)) or c < 0:
                return None, None, "OpenCode reported no cost for it", None
            d = self.rnd(c)
            return d, m, None, {m: {"usd": d, "tokens": n[0] + n[1] + n[2] + n[4]}}
        if r is not None:
            bad = [m for m in r if known(m) is None]
            if bad:
                return None, None, f"no price for the model that ran it: {', '.join(str(m) for m in bad)}", None
            if len(r) == 1:
                return self.single_usd(step, n, known(next(iter(r))))
            return self.multi_usd(step, n, r)
        m = self.model(step, models)
        if m is None:
            return None, None, "no model recorded", None
        if known(m) is None:
            return None, None, f"no price for its model: {m}", None
        return self.single_usd(step, n, known(m))

    def single_usd(self, step, n, m):
        d = self.rnd(self.split(n, rate_at(m, step.get("time"))))
        return d, m, None, {m: {"usd": d, "tokens": n[0] + n[1] + n[2] + n[4]}}

    def multi_usd(self, step, n, r):
        parts, hours = {}, {}
        for m, mu in r.items():
            k = self.nums(mu, ("input", "write", "read", "output"))
            if k is None:
                return None, None, f"a token count of {m} is not a number", None
            h = mu.get("write1h") if isinstance(mu, dict) else None
            if h is not None and (isinstance(h, bool) or not isinstance(h, (int, float)) or h < 0 or h > k[1]):
                return None, None, f"the 1-hour cache writes of {m} are not a count within its cache writes", None
            if h is not None:
                hours[known(m)] = hours.get(known(m), 0) + h
            parts[known(m)] = [a + b for a, b in zip(parts.get(known(m), [0, 0, 0, 0, 0]), [k[0], k[1], 0, k[2], k[3]])]
        rest = n[2] - sum(hours.values())
        if rest > 0:
            who = [m for m in parts if m not in hours and parts[m][1] > 0]
            if len(who) != 1:
                return None, None, "its 1-hour cache writes cannot be put to the model that wrote them", None
            hours[who[0]] = rest
        for m, h in hours.items():
            h = min(h, parts[m][1])
            parts[m][1] -= h
            parts[m][2] += h
        cost = {m: self.split(k, rate_at(m, step.get("time"))) for m, k in parts.items()}
        by = {m: {"usd": self.rnd(cost[m]), "tokens": k[0] + k[1] + k[2] + k[4]} for m, k in parts.items()}
        return self.rnd(sum(cost.values())), max(cost, key=cost.get), None, by

    def exact(self, s, m):
        """The step, priced at m, marked as an estimate when its usage was not read. Returns its [time, m, its kind,
        its dollars] when it was priced exactly on m alone and counted tokens, for medians(); None when it was not.
        A step that ran on more models is no sample of m (its dollars hold the others'), nor is one of no token (a
        review that reused an earlier one's answer is priced at $0)."""
        s.pop("estimate", None)
        by = s.get("pricedBy") or {}
        if s["usd"] is not None and self.unread(s):
            s["estimate"] = "the tokens it counted, at its model's price"
        elif s["usd"] is not None and m is not None and list(by) == [m] and by[m]["tokens"] > 0 and s.get("step") != "test" \
                and isinstance(s.get("time"), str):
            return [s["time"], m, s.get("step"), s["usd"]]
        return None

    def priced(self, card):
        """The card priced, in place. Returns {uses: what seen counts of it: each step's [time, the models of its tries
        that counted tokens, were unread, reported a positive cost, or had non-zero or unreadable stats.byModel tokens,
        its route or None], of every time (count() keeps those of since or later); costs: each step priced exactly, [time,
        the model it was priced at, its kind, its dollars], what estimate_rest takes its medians from; rest: whether a
        step of it waits for estimate_rest}."""
        uses, costs = [], []
        steps = [s for s in card.get("steps") or [] if isinstance(s, dict)]
        models = card.get("models") if isinstance(card.get("models"), dict) else {}
        for s in steps:
            if s.get("step") != "test" and isinstance(s.get("time"), str):
                # Each try's models: an earlier try kept in alsoUsed (TRYFOLD) ran the step too.
                tries = [s, *(a for a in (s.get("alsoUsed") if isinstance(s.get("alsoUsed"), list) else []) if isinstance(a, dict))]
                xs = sorted({x for t in tries
                             if self.counted(t.get("usage")) or self.unread(t) or self.pos_cost(t.get("usage")) or not self.zero_ran(self.ran(t))
                             for x in (self.ran(t) or [t.get("model")]) if isinstance(x, str) and x})
                if xs:
                    uses.append([s["time"], xs, s["route"] if isinstance(s.get("route"), str) and s["route"] else None])
            at = _usage.epoch(s.get("time"))
            (s["usd"], m, why, by), mine = then(at, lambda s=s: self.at_now(s), lambda got: got[0][0] is not None)
            s.pop("pricedAs", None)
            s.pop("pricedBy", None)
            s.pop("unpriced", None)
            if s["usd"] is not None and m is not None:
                s["pricedAs"] = m
            if s["usd"] is not None and by:
                s["pricedBy"] = by
            s.pop("override", None)
            if mine:
                s["override"] = True
            if why:
                s["unpriced"] = why
            c = self.exact(s, m)
            if c:
                costs.append(c)
            # An unpriced reviewer must not hide the parent's known spend.
            approvals = (s.get("stats") or {}).get("approvals")
            if approvals and approvals.get("parts"):
                parts = []
                for part in approvals["parts"]:
                    check = dict(part, step="safety", time=s.get("time"))
                    cost = then(at, lambda p=check: self.usd(p, None)[0], lambda d: d is not None)
                    parts.append(dict(part, usd=cost))
                    if cost is not None and s["usd"] is not None:
                        s["usd"] = self.rnd(s["usd"] + cost)
                s["stats"] = dict(s["stats"], approvals=dict(approvals, parts=parts))
        card["usd"] = self.total(steps)
        if isinstance(card.get("live"), dict):
            card["live"]["usd"] = self.usd(card["live"], models)[0]
        return {"uses": uses, "costs": costs, "rest": any(s["usd"] is None and self.unread(s) and self.none_counted(s) for s in steps)}

    def medians(self, costs):
        """{(model, kind): (how many, their median dollars)} of the steps priced exactly from since on."""
        by = {}
        for t, m, k, d in costs:
            if t >= self.since:
                by.setdefault((m, k), []).append(d)
        out = {}
        for key, ds in by.items():
            ds, h = sorted(ds), len(ds) // 2
            out[key] = (len(ds), round(ds[h] if len(ds) % 2 else (ds[h - 1] + ds[h]) / 2, 4))
        return out

    def estimate_rest(self, card, med):
        """The card's unread steps with no token counted priced, in place, at the median of med for their model and
        kind, marked as an estimate; one with no median stays unpriced. Its usd is summed again. Its model is the one
        its stats say ran it, when they name one (as exact() keeps the samples), else the one it asked for. The key is
        the model its priced steps are under (usd()): the price row, through an alias; a model OpenCode ran
        (opencode:<provider>/<model>) with no price row is priced at the dollars OpenCode reported, and is its own key."""
        steps = [s for s in card.get("steps") or [] if isinstance(s, dict)]
        for s in steps:
            if s["usd"] is not None or not self.unread(s) or not self.none_counted(s):
                continue
            r = self.ran(s)
            m = next(iter(r)) if r and len(r) == 1 else self.model(s, None)
            k = known(m) or (m if isinstance(m, str) and m.startswith("opencode:") else None)
            if k is None or (k, s.get("step")) not in med:
                continue
            n, d = med[(k, s.get("step"))]
            s["usd"], s["pricedAs"], s["pricedBy"] = d, k, {k: {"usd": d, "tokens": 0}}
            s["estimate"] = f"the median of {n} {s.get('step')} step{'' if n == 1 else 's'} priced at {k} since {self.since[:10]}"
            s.pop("unpriced", None)
        card["usd"] = self.total(steps)

    def count(self, uses, seen):
        for t, xs, r in uses:
            if isinstance(self.since, str) and t >= self.since:
                for x in xs:
                    k, ways = seen.get(x, (0, set()))
                    seen[x] = (k + 1, ways | ({r} if r else set()))


def card_costs(part, *, lane_path=None, lane_counts=None):
    """Conveyor's cards priced: each finished session (build, fix, rebase), review (Codex too) and judge call (seats,
    judge, and split: the rows view makes a step of a judge or split line only when it has sec) at the list
    price of the model that ran it, from the token split its record line holds. A finished step is priced only at the
    model its own line names: a step whose line names none is unpriced, never priced at the model routing.json
    names now (after the builder moved from Fable to Opus, every earlier Fable session read at Opus rates). A running
    step's `live` names its model too; one that does not is running now, so it is priced at the card's `models` (the
    models in force), which is the model running it.

    A step's split is its whole session, not one request, so it is priced at the PRICES rate of the day it ran
    (rate_at) with no long-prompt step. A test run spends no tokens: it is $0 at any model. A step that cannot be priced has usd null and says why
    in `unpriced` (no model recorded, no price for its model, no token split recorded, its usage could not be read, a
    count that is not a number); its card's usd is then null too, never the sum of the priced part. The snapshot's
    totals sum the priced steps and count the ones left out.

    A card with a step running may hold `live`, that step's tokens so far: it is priced the same way into
    live.usd, and is no part of the card's usd, which stays the finished steps'.

    Each priced step names the model it was priced at (pricedAs), so the snapshot can sum the dollars by model, except a
    test run or a non-`unread` zero-token step with no price (or an OpenCode step with zero tokens and no positive
    cost), which is $0 with no pricedAs or pricedBy.

    A session's result names the models that actually ran (stats.models) and each one's tokens (stats.byModel):
    those are what is priced, not the model the session was launched on (asked for Sonnet, ran Opus: Opus rates). One
    model that ran prices the step's split at that model; several price each one's own tokens at its own rate, and
    pricedAs is the one that cost most. The 1-hour cache writes are each model's own (byModel write1h, read from the
    answers each model gave); those no model's count accounts for go to the one model that wrote cache with no count
    of its own, and with more than one such model the step is unpriced: whose they were is not known.
    A model that ran with no price leaves the step unpriced, never priced at another model's rate, except when the step
    is not `unread`, counted zero tokens (with no non-zero or unreadable `stats.byModel` tokens), and has no positive
    OpenCode cost: that step is $0 with no pricedAs or pricedBy.

    Each priced step also has pricedBy, {model: {usd, tokens}}: what each model that ran it cost and used, so the
    totals by model split a session that ran on two models between them.

    A step whose line says unread (its usage was read only in part, or not at all) is priced as an estimate, marked
    so (estimate: how it was made), never exactly: the tokens it counted at its model's price; with no token counted,
    the median dollars of the steps of its kind (build, review ...) priced exactly at its model from `since` on (the
    last 30 days, as the snapshot gives it), when there are any (estimate_rest). With no `since`, or no such step, it
    stays unpriced.

    A session OpenCode ran (model opencode:<provider>/<model>) is priced at the dollars OpenCode reported for it
    (usage.cost, the sum of its calls' costs): no list price here names its model, and none is guessed. One whose usage
    holds no cost (a call reported none) is unpriced, unless the step is not `unread` and counted zero tokens (with no
    non-zero or unreadable `stats.byModel` tokens), in which case it is $0 with no pricedAs or pricedBy. One whose model
    the pack prices, or names as an alias of a
    model, is priced at that price instead, from its token split.

    The part's `prices` (the pack's prices, added models and aliases) are put over the table first (use_prices), and
    taken out of the part; a step whose model is an alias is priced, and named (pricedAs, pricedBy), as the model it
    means. A step priced at a model an override prices has override: true. The part gets `table`, the built-in rows as
    they were before ({model: [input, output, cache read]}), `aliases`, the built-in aliases ({alias: model}), and `names`, the display name each model of the table or
    the pack has when the pack gives it none (display), for the Rules tab's Model prices. With `since` (a time as the steps' lines write it), it
    gets `seen` too: each model ID run by tries of that time or later that counted tokens, are `unread`, reported a
    positive `usage.cost`, or had non-zero or unreadable `stats.byModel` tokens ({model, sessions: how many steps,
    routes: the routes their lines name (proxy, subscription), as: the model it is priced as, null when none prices it}),
    the most used first. Zero-token non-`unread` tries with no positive cost and no non-zero or unreadable
    `stats.byModel` tokens are left out of `seen`. The part's `research` ({worktree, projects}: the research lane's folder and Claude Code's projects
    folder), taken out of the part, adds the model IDs its sessions ran from that time on (lane_models), one session
    each: they are no card's step. An ID only they ran has lane: true, as no card ran it: the Board counts its
    sessions, and does not list it under Also ran. With lane_path, lane_models keeps the transcripts
    there so the next call reads only the ones new or changed.
    """

    _reset_builtins()
    table, aliases = {m: list(rate_at(m, None)) for m in PRICES}, dict(ALIASES)
    pack = part.pop("prices", None)
    unrounded = part.pop("exact", False) is True
    use_prices(pack)
    part["table"], part["aliases"] = table, aliases
    part["names"] = {m: display(m) for m in [*table, *(pack if isinstance(pack, dict) else {})] if m}
    since, seen = part.pop("since", None), {}
    pricing = _CardPricing(unrounded, since)

    got = [(card, pricing.priced(card)) for card in part["cards"]]
    for _, g in got:
        pricing.count(g["uses"], seen)
    if isinstance(since, str):
        med = pricing.medians([c for _, g in got for c in g["costs"]])
        for card, g in got:
            if g["rest"]:
                pricing.estimate_rest(card, med)
    research, steps = part.pop("research", None), set(seen)
    if lane_path:
        # lane_path names transcripts: lane_models writes it only when something is new, and a part with no research
        # lane (the host record dropped it) never calls it, so a file an earlier version left readable by others is
        # narrowed here, for every snapshot.
        _usage.private_mode(lane_path)
    if isinstance(since, str) and isinstance(research, dict):
        start = _usage.epoch(since)
        lane_counts = lane_models(research.get("projects"), research.get("worktree"), start,
                                  lane_path)
    if lane_counts:
        for x, n in lane_counts.items():
            k, ways = seen.get(x, (0, set()))
            seen[x] = (k + n, ways)
    if isinstance(since, str):
        part["seen"] = [{"model": x, "sessions": k, "routes": sorted(ways), "as": known(x), **({} if x in steps else {"lane": True})}
                        for x, (k, ways) in sorted(seen.items(), key=lambda t: (-t[1][0], t[0]))]
    return part


def work_cost(part):
    """A benchmark trial's work at list price (bench/swe.sh): part is {steps, live, prices}: the trial's sessions as
    its card's record lines hold them (a judge's session a step of its own), the record of the session running now
    (null when none) and the pack's prices. Each is priced as card_costs prices a card's step. A running session whose
    answers so far all report usage 0 (zero) has no usage to price yet: it is unpriced, never $0.

    Returns {usd, state, unpriced, basis}. state is "known" when every session is priced (no session at all is a
    known $0), "partial" when only some are (usd is the priced part, unpriced how many are not) and "unknown" when
    none is (usd null). basis is the rate each model priced was priced at ({input, output, cacheRead, cacheWrite}, $
    per million tokens; a cost OpenCode reported has none), so a later change of prices leaves what was kept as it was."""
    steps = [dict(s) for s in part.get("steps") or [] if isinstance(s, dict)]
    live = part.get("live")
    if isinstance(live, dict):
        steps.append({"step": live.get("step"), "model": live.get("model"), "usage": None if live.get("zero") is True else live.get("usage")})
    exact = part.get("exact") is True
    card_costs({"cards": [{"steps": steps}], "prices": part.get("prices"), "exact": exact})
    # A step priced as an estimate (its usage read only in part) is no known cost of a trial: it counts as unpriced.
    for s in steps:
        if s.get("estimate"):
            s["usd"] = None
            s.pop("pricedBy", None)
    got = [s["usd"] for s in steps if s.get("usd") is not None]
    n = len(steps) - len(got)
    def rates(s):
        ms = list(s.get("pricedBy") or {})
        return {m: rate_at(m, s.get("time")) for m in ms if m in PRICES}, len(ms)
    basis = {m: dict(zip(PRICE_KEYS + ("cacheWrite",), list(r[:3]) + [write_rate(r)]))
             for s in steps for m, r in then(_usage.epoch(s.get("time")), lambda s=s: rates(s), lambda got: len(got[0]) == got[1])[0].items()}
    return {"usd": (sum(got) if exact else round(sum(got), 4)) if got or not n else None, "state": "known" if not n else "partial" if got else "unknown",
            "unpriced": n, "basis": basis}


def cost(rows, used, start, now):
    """List-price equivalent of this host's requests in the week, and what it projects to.

    perHour is the 100% projection spread over the 168-hour week, as the design
    pairs it with that tile. Requests that exist but none of which can be priced
    leave every dollar figure null: $0 would claim a price source there is not.
    """
    # Today runs from host-local midnight. Rows before the week start were never
    # loaded, so a day that began earlier has no total; nor do rows none of which price.
    midnight = datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    day = [r for r in rows if r[0] >= midnight]
    day_priced = [c for c in map(price, day) if c is not None]
    today = None if midnight < start or (day and not day_priced) else sum(day_priced)
    priced = [c for c in map(price, rows) if c is not None]
    if rows and not priced:
        return {"week": None, "today": today, "perHour": None, "projected": None, "perPoint": None, "unpricedRequests": len(rows)}
    week = sum(priced)
    projected = week / used * 100 if used > 0 else None
    return {"week": week, "today": today, "perHour": projected / (_usage.WEEK / 3600) if projected is not None else None,
            "projected": projected, "perPoint": week / used if used > 0 else None,
            "unpricedRequests": len(rows) - len(priced)}
