#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""The dashboard's 7-day limit panel, called by dashboard.sh.

  dashboard_limit.py fetch [<config-folder> [<cache-dir>]]
      Claude's own usage reading (the statusline's source) as JSON on stdout;
      exit 1 with no output when there is no login token or the read fails, and
      the cause as one stderr line (dashboard.sh shows it and honours its
      `retry after <n> s`). The reading is the account in use's (with a folder: that folder's account; the
      engine's guard names the account a project's cards use; an empty folder is the account in use) and carries it
      as `account`. With a cache folder the account's 429 deadline is the one `accounts` keeps for it: both honour it
      and both keep their reads there. Every reader on a machine (the Board, the engine's guard, the Foreman's
      watcher) passes the machine's one folder, ${XDG_CACHE_HOME:-~/.cache}/conveyor/accounts: a reader that kept its
      own, or none, asked again inside the wait another reader's 429 named, and the account stayed refused for days.
  dashboard_limit.py account <snapshot> <now-epoch>
      The active Claude account and the build machine readings for this collect.
  dashboard_limit.py accounts <cache-dir> [<usage-file>]
      Every Claude account this machine can read, each with its own usage (accounts()). The email is for the
      Board alone: it is never written anywhere else. With dashboard.sh's usage file (its copy of fetch's
      reading), the account fetch reads is shown from that file and not read a second time.
  dashboard_limit.py build <status> <usage-file> <now-epoch> <cache-dir> <projects-dir> [<codex-sessions-dir> [<project-folder>...]]
      The panel's JSON. <status> is dashboard.sh's record for the usage file.
      With the Codex sessions folder it adds `codex`: Codex's own 7-day
      reading, never summed with Claude's. With project folders, `today`
      counts only the sessions run in them. `outside` groups today's non-card Conveyor sessions on this machine
      using the host file PP_HOST. The env PP_PRICES holds
      the pack's model prices, added models and aliases (its `prices`, as JSON), put over the built-in table (use_prices).
  dashboard_limit.py cards  < {cards: [...], prices, since, research}
      Conveyor's cards with each finished session, review and test run priced at list price.
  dashboard_limit.py work  < {steps: [...], live, prices}
      A benchmark trial's sessions priced the same way, as one figure that says whether it is whole (work_cost).
  dashboard_limit.py unpriced  < {prices, models: [...]}
      The model IDs of models that no price row prices, the pack's prices put over the table (unpriced), as a JSON list.

Every figure comes from that reading or from Claude Code's own transcripts; a
figure with no source is null, never 0 or an estimate. Dollars are list-price
equivalents of the transcripts' token counts: what the same
usage would cost on the pay-as-you-go API. The reading carries no
history, so the chart reads weekly samples from <cache-dir>/limit-history.jsonl.
Five-hour samples go in limit-5h-history.jsonl beside it.
"""
import hashlib
import json
import os
import sys
import time
import types
from datetime import datetime

_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

# Explicit sibling imports keep one shared object per table/cache/helper; pricing starts first, imports
# requests, and requests loads usage in full before pricing defines its tables and copies _BUILTINS.
# The snapshot keys its prices by the text of all four files.
import dashboard_limit_outside as _outside
import dashboard_limit_pricing as _pricing
import dashboard_limit_probes as _probes
import dashboard_limit_requests as _requests
import dashboard_limit_usage as _usage
from dashboard_limit_outside import (  # noqa: F401
    antigravity_lane_requests,
    ledger_cost,
    opencode_lane_requests,
    outside_cost,
    outside_totals,
    week_start,
)
from dashboard_limit_pricing import (  # noqa: F401
    _BUILTINS,
    ALIASES,
    LONG_AT,
    LONG_PRICES,
    LONG_PROMPT,
    OVERRIDDEN,
    PRICE_KEYS,
    PRICES,
    PRICES_FROM,
    UNKNOWN_TIER,
    canon,
    card_costs,
    cost,
    display,
    estimate,
    estimated,
    known,
    lane_hits,
    lane_models,
    lane_transcripts,
    lanes_keep,
    lanes_kept,
    lanes_key,
    price,
    rate_at,
    unpriced,
    use_prices,
    work_cost,
    write_rate,
)
from dashboard_limit_probes import (  # noqa: F401
    card_rate_limit,
    parse_rate_limit_event,
)
from dashboard_limit_requests import (  # noqa: F401
    ANTIGRAVITY_TIMEOUT,
    CARD_DIR,
    CODEX_TAIL,
    CODEX_TIMEOUT,
    antigravity,
    api_week,
    billing,
    cache_day,
    cache_write_pct,
    cache_writes,
    card_of,
    codex,
    codex_history,
    codex_requests,
    codex_row,
    codex_sources,
    codex_subscription,
    covered,
    gone,
    model_calls,
    parse_antigravity_usage,
    parse_codex_rate_limits,
    request_cache_scope,
    requests,
    reuses,
    under,
)
from dashboard_limit_usage import (  # noqa: F401
    ACCOUNT_TTL,
    DAY,
    FIVE_HOURS,
    HISTORY_KEEP,
    PARTS,
    RATE_LIMITED,
    USAGE_URL,
    WEEK,
    account_cache,
    account_email,
    account_reading,
    accounts,
    accounts_cache,
    active_folder,
    choose_reading,
    closing_root,
    config_folders,
    epoch,
    extra_profile_roots,
    fetch,
    foreman_holder_map,
    foreman_session_repos,
    in_backoff,
    iso,
    merge_codex_accounts,
    metadata,
    note,
    pace,
    private_mode,
    private_open,
    read_five_hour_history,
    read_history,
    record,
    record_five_hour,
    request_key,
    request_row,
    shared_reading,
    tail_lines,
    token,
    usage,
)

_LIVE = {"_BUILD_CACHES": _requests}
_OWNERS = {}
_ns = globals()
for _mod in (_usage, _pricing, _probes, _requests, _outside):
    for _name, _val in vars(_mod).items():
        if _name.startswith("__"):
            continue
        if _name in _LIVE:
            _OWNERS[_name] = [_LIVE[_name]]
            continue
        if _name in _ns and _val is _ns[_name]:
            owners = _OWNERS.setdefault(_name, [])
            if _mod not in owners:
                owners.append(_mod)


class _LimitModule(types.ModuleType):
    """Forward attribute patches on dashboard_limit (e.g. mock.patch.object(limit, 'codex_row', ...))
    to every owning sibling module so intra-module calls observe the patch, and expose rebound scalars live."""

    def __getattr__(self, name):
        owner = _LIVE.get(name)
        if owner is not None:
            return getattr(owner, name)
        raise AttributeError(f"module {self.__name__!r} has no attribute {name!r}")

    def __setattr__(self, name, value):
        for owner in _OWNERS.get(name, ()):
            setattr(owner, name, value)
        if name not in _LIVE:
            super().__setattr__(name, value)

    def __delattr__(self, name):
        for owner in _OWNERS.get(name, ()):
            if hasattr(owner, name):
                delattr(owner, name)
        if name not in _LIVE:
            super().__delattr__(name)


_self = sys.modules.get(__name__)
if _self is not None:
    _self.__class__ = _LimitModule


def cached_usage(status, usage_path):
    if status in ("fresh", "stale"):
        try:
            with open(usage_path) as f:
                data = json.load(f)
                # Prefer the reading's own readAt (e.g. a Claude card rate_limit_event), else the file's mtime.
                ev_at = _usage.epoch(data.get("readAt")) if isinstance(data, dict) else None
                return data, ev_at if ev_at is not None else os.fstat(f.fileno()).st_mtime
        except (OSError, ValueError):
            return None, None
    return None, None


def day_start(now):
    return datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()


def build_host_cost(state, now, since=None):
    start = day_start(now) if since is None else since
    return {"Plans": _outside.ledger_cost([state], "plans/spend.jsonl", start, now),
            "Self-heals": _outside.ledger_cost([state], "heals-spend.jsonl", start, now),
            "Research reviews": _outside.ledger_cost([state], "research-spend.jsonl", start, now),
            "Compare readings": _outside.ledger_cost([state], "bench-spend.jsonl", start, now),
            "Test actions": _outside.ledger_cost([state], "testactions-spend.jsonl", start, now)}


def build(status, usage_path, now, cache_dir, projects, sessions=None, roots=None):
    with _requests.request_cache_scope():
        return _build(status, usage_path, now, cache_dir, projects, sessions, roots)


def _build(status, usage_path, now, cache_dir, projects, sessions=None, roots=None):
    usage_data, read_at = cached_usage(status, usage_path)
    readings = _usage.collected_usage()
    active = readings.get("account") or {}
    host_read = readings.get("claude", {}).get(active.get("email"))
    from_host = host_read and host_read["bodyAt"] > (read_at or 0)
    if from_host:
        usage_data = dict(host_read["body"], account=active)
        read_at = host_read["bodyAt"]
    event_account = (usage_data or {}).get("account") if isinstance((usage_data or {}).get("account"), dict) else active
    event_folder = event_account.get("folder") if isinstance(event_account.get("folder"), str) else active.get("folder")
    if event_folder:
        ev_body, ev_at = _probes.card_rate_limit(event_folder, now, email=event_account.get("email"))
        if ev_body is not None and ev_at > (read_at or 0):
            usage_data = dict(ev_body, account=event_account)
            read_at = ev_at
            from_host = False
    at = min(int(read_at), int(now)) if read_at is not None else None
    seven = (usage_data or {}).get("seven_day") or {}
    five = (usage_data or {}).get("five_hour") or {}
    # The account the reading was made for (fetch() writes it); history is kept and drawn per account.
    account = (usage_data or {}).get("account")
    account = {"folder": account.get("folder"), "email": account.get("email")} if isinstance(account, dict) and isinstance(account.get("folder"), str) else None
    folder = account["folder"] if account else None
    used = seven.get("utilization") if isinstance(seven.get("utilization"), (int, float)) else None
    reset = _usage.epoch(seven.get("resets_at"))
    out = _usage.pace(used, reset, now)
    live = out["usedPct"] is not None
    start = reset - _usage.WEEK if live else None
    hist_path = os.path.join(cache_dir, "limit-history.jsonl")
    five_reset = _usage.epoch(five.get("resets_at"))
    five_used = five.get("utilization") if isinstance(five.get("utilization"), (int, float)) else None
    five_live = five_reset is not None and five_reset > now
    if five_live and five_used is not None:
        _usage.record_five_hour(os.path.join(cache_dir, "limit-5h-history.jsonl"), at, five_used, five_reset, now, folder)
    if live:
        rows = _usage.record(hist_path, at, used, now, folder)
    else:
        rows = _usage.read_history(hist_path, folder)
    # The cache write share is a rolling 24 h, so the first day after a reset reads back before the window start.
    since = min(start, now - 86400) if live else None
    places, api_places = [], []
    loaded = _requests.requests(projects, os.path.join(cache_dir, "limit-requests.json"), since, now, places=places) if live else None
    reqs = [r for r in loaded if r[0] >= start] if loaded is not None else None
    out.update({
        "account": account,
        # Keep the source time even when the snapshot is reused.
        "readAt": _usage.iso_precise(read_at) if live else None,
        "windowStart": _usage.iso(start) if live else None,
        "resetsAt": _usage.iso(reset) if live else None,
        "fiveHour": {"start": _usage.iso(five_reset - _usage.FIVE_HOURS), "end": _usage.iso(five_reset), "usedPct": five_used}
        if live and five_live else None,
        "history": [{"at": _usage.iso(a), "pct": p} for a, p in rows if live and start <= a <= now],
        "requests": len(reqs) if reqs is not None else None,
        "cost": _pricing.cost(reqs, used, start, now) if reqs is not None else None,
        "cacheWritePct24h": _requests.cache_write_pct(loaded, now),
        "cacheWrites24h": _requests.cache_writes(loaded, now, places),
        "codex": _requests.codex(sessions, now, cache_dir=_usage.accounts_cache()),
    })
    if from_host:
        # A failed local fetch does not mean the selected reading is missing.
        out["fromHost"] = True
        if reset is None:
            # The guard can report a percent without a reset. No pace can be inferred.
            out.update(usedPct=used, readAt=_usage.iso_precise(read_at))
    local_cx = out["codex"]
    if not local_cx.get("subscription") and local_cx.get("readAt"):
        local_cx["subscription"] = _requests.codex_subscription(sessions)
    host_cxs = readings.get("codexAccounts")
    if not isinstance(host_cxs, list):
        host_cxs = [readings["codex"]] if readings.get("codex") else []
    merged_cx = _usage.merge_codex_accounts([local_cx], host_cxs, now)
    out["codexAccounts"] = merged_cx
    if merged_cx:
        cx = dict(merged_cx[0])
        if cx.get("subscription") is None:
            cx["subscription"] = _requests.codex_subscription(sessions) if cx.get("readAt") == local_cx.get("readAt") else True
        out["codex"] = cx
    else:
        out["codex"]["subscription"] = _requests.codex_subscription(sessions)
    out["codex"]["history"] = _requests.codex_history(cache_dir, out["codex"], now)
    host = {}
    if os.environ.get("PP_HOST"):
        try:
            with open(os.environ["PP_HOST"]) as f:
                host = json.load(f)
        except FileNotFoundError:
            pass  # A checkout without a host file has no configured lanes.
    ag = readings.get("antigravity")
    if ag is None:
        engine = os.path.join(os.path.dirname(os.path.dirname(_HERE)), "conveyor")
        if engine not in sys.path:
            sys.path.insert(0, engine)
        from pylib import local_checkout as lc
        # Only run local agy on a single-machine setup; remote Board machines only report what the build host sends.
        if not lc.is_remote_host(host):
            ag = _requests.antigravity(_usage.accounts_cache(), now)
    out["antigravity"] = ag
    # The subscription keys above are the same in both modes; API mode adds its own block beside them.
    mode, limit = _requests.billing(cache_dir)
    out["billing"] = mode
    out["api"] = None
    missed = []
    codex_dirs = _requests.codex_sources(sessions)
    if mode == "api":
        monday = _usage.epoch(_requests.api_week(None, None, now)["windowStart"])
        codex_rows = _requests.codex_requests(codex_dirs, os.path.join(cache_dir, "codex-requests.json"), monday, now, missed)
        api_rows = _requests.requests(projects, os.path.join(cache_dir, "limit-requests.json"), min(monday, now - 86400), now, places=api_places)
        out["api"] = _requests.api_week(limit, api_rows, now, codex_rows, bool(missed))
        # With no subscription reading nothing above loaded the requests, and cache writes still cost dollars here.
        if out["cacheWritePct24h"] is None:
            out["cacheWritePct24h"], out["cacheWrites24h"] = _requests.cache_write_pct(api_rows, now), _requests.cache_writes(api_rows, now, api_places)
    # The day's cost for the top strip: both providers since host-local midnight, in either billing mode. Unlike
    # every figure above, which is the account's, it counts only the sessions run in `roots`: one project's own.
    # Read from midnight itself, which is over 24 h back on the day the clocks go back.
    # The project's closing review copies are its own sessions too.
    roots = [*roots, _usage.closing_root()] if roots else roots
    midnight = day_start(now)
    wk_start = _outside.week_start(now)
    lost_cx = []
    places, cx_places = [], []
    rows = _requests.requests(projects, os.path.join(cache_dir, "limit-requests.json"), wk_start, now, places=places)
    cx = _requests.codex_requests(codex_dirs, os.path.join(cache_dir, "codex-requests.json"), wk_start, now, lost_cx, places=cx_places)

    def local(source, locations, since=midnight):
        return None if source is None else [r for r, (cwd, _) in zip(source, locations) if r[0] >= since and _requests.under(cwd, roots)]

    today = _requests.api_week(None, local(rows, places), now, local(cx, cx_places), bool(lost_cx), midnight)
    checkout = roots[0] if roots else None
    holder_map = _usage.foreman_holder_map(host, checkout)
    codex_real = {os.path.realpath(d) for d in codex_dirs}
    fm_by_state, fm_all, fm_lost_states = {}, [], []
    for state in sorted(holder_map):
        pdir = os.path.join(state, "foreman/clients/codex/.codex/sessions")
        if os.path.realpath(pdir) in codex_real:
            continue
        p_lost = []
        key = hashlib.sha256(os.path.realpath(state).encode()).hexdigest()[:8]
        p_rows = _requests.codex_requests([pdir], os.path.join(cache_dir, f"foreman-requests-{key}.json"), wk_start, now, p_lost)
        if p_lost:
            fm_lost_states.append(state)
        if p_rows:
            fm_by_state[state] = p_rows
            fm_all.extend(r for r in p_rows if r[0] >= midnight)
    # Cost counts all working folders, including private Foreman profiles. Only the strip uses local().
    # Codex reports read errors in lost_cx / fm_lost_states. Neither CLI needs a session folder until first use.
    main_rows_day = None if rows is None else [r for r in rows if r[0] >= midnight]
    main_cx_day = None if cx is None else [r for r in cx if r[0] >= midnight]
    machine_rows = [] if rows is None and _requests.gone(projects) else main_rows_day
    machine_cx = list(main_cx_day or [])
    if fm_all:
        machine_cx = machine_cx + fm_all
    machine = _requests.api_week(None, machine_rows, now, machine_cx, bool(lost_cx) or bool(fm_lost_states), midnight)
    out["machineToday"] = {k: machine[k] for k in ("spentUsd", "requests", "complete")}
    home = os.path.expanduser("~")
    lmap = _outside._lane_map(host)
    lane_missed = []
    extra_lanes = []
    if lmap:
        extra_lanes.extend(_outside.antigravity_lane_requests(home, cache_dir, wk_start, now, lmap, missed=lane_missed))
        extra_lanes.extend(_outside.opencode_lane_requests(home, cache_dir, wk_start, now, lmap, missed=lane_missed))
    main_lost = bool(lost_cx) or (rows is None and not _requests.gone(projects))
    engine = os.path.join(os.path.dirname(os.path.dirname(_HERE)), "conveyor")
    if engine not in sys.path:
        sys.path.insert(0, engine)
    from pylib import local_checkout as _lc
    out_limit = {}
    out_today, out_week, out_by_repo = _outside.outside_totals(
        ((rows, places), (cx, cx_places)), host, checkout, midnight, wk_start, now,
        holder_map, fm_by_state, extra_lanes=extra_lanes, lane_missed=lane_missed,
        fm_lost_states=fm_lost_states, main_lost=main_lost,
        limit_out=out_limit, include_fm_ledgers=bool(_lc.is_remote_host(host)),
    )
    out["outside"] = out_today
    out["outsideWeek"] = out_week
    out["outsideByRepo"] = out_by_repo
    out["outsideLimit"] = out_limit
    out["today"] = {k: today[k] for k in ("windowStart", "spentUsd", "claudeUsd", "codexUsd", "estimatedUsd", "requests",
                                          "unpricedRequests", "unpricedModels", "complete")}
    json.dump(out, sys.stdout)
    return 0


def main(argv):
    if argv[1:2] == ["fetch"] and len(argv) <= 4:
        return _usage.fetch(argv[2] if len(argv) >= 3 and argv[2] else None, argv[3] if len(argv) == 4 else None)
    if len(argv) in (3, 4) and argv[1] == "accounts":
        json.dump(_usage.accounts(argv[2], time.time(), argv[3] if len(argv) == 4 else None), sys.stdout)
        return 0
    if len(argv) == 4 and argv[1] == "account":
        with open(argv[2]) as f:
            json.dump(_usage.snapshot_usage(json.load(f), float(argv[3])), sys.stdout)
        return 0
    if len(argv) == 2 and argv[1] == "cards":
        json.dump(_pricing.card_costs(json.load(sys.stdin)), sys.stdout)
        return 0
    if len(argv) == 2 and argv[1] == "work":
        json.dump(_pricing.work_cost(json.load(sys.stdin)), sys.stdout)
        return 0
    if len(argv) == 2 and argv[1] == "unpriced":
        json.dump(_pricing.unpriced(json.load(sys.stdin)), sys.stdout)
        return 0
    if len(argv) >= 7 and argv[1] == "build":
        try:
            _pricing.use_prices(json.loads(os.environ.get("PP_PRICES") or "{}"))
        except ValueError:
            pass  # overrides that do not read are none: the built-in table prices every request
        return build(argv[2], argv[3], float(argv[4]), argv[5], argv[6], argv[7] if len(argv) > 7 else None, argv[8:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
