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
      {machine, projects: {repo: ...}}: the machine's model prices, which count every session here, and each project's
      own in force, which count its Foreman, its lanes and its `today`, each put over the built-in table (use_prices).
  dashboard_limit.py ran <host-file> <project-folder> <cache-dir> <projects-dir> <codex-sessions-dir>
      {repo: [model ID]}: what each project's Foreman and lanes ran this week on this machine (outside_models).
  dashboard_limit.py cards  < {cards: [...], prices, since, research}
      Conveyor's cards with each finished session, review and test run priced at list price.
  dashboard_limit.py work  < {steps: [...], live, prices}
      A benchmark trial's sessions priced the same way, as one figure that says whether it is whole (work_cost).
  dashboard_limit.py unpriced  < {prices, models: [...]}
      The model IDs of models that no price row prices, the given prices put over the table (unpriced), as a JSON list.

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
import dashboard_limit_rollups as _rollups
import dashboard_limit_starters as _starters
import dashboard_limit_starters_readers as _starters_readers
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
for _mod in (_usage, _pricing, _probes, _rollups, _requests, _starters_readers, _starters, _outside):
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


def _outside_read(host, checkout, cache_dir, projects, codex_dirs, since, now):
    """This machine's sessions from `since` on, as outside_totals() finds the Foreman's and the lanes' among them: Claude
    Code's (rows, places), Codex's (cx, cx_places), those of each Foreman with Codex folders of its own (fm, by state
    folder: holders), the starter command windows, and the Antigravity and OpenCode sessions (lanes, extra_fm).
    lost_cx, fm_lost, fm_missed, lane_missed, main_lost: what did not read."""
    engine = os.path.join(os.path.dirname(os.path.dirname(_HERE)), "conveyor")
    if engine not in sys.path:
        sys.path.insert(0, engine)
    got = types.SimpleNamespace(
        places=[], cx_places=[], lost_cx=[], fm={}, fm_lost=[], fm_missed=[],
        lanes=[], extra_fm=[], lane_missed=[], claude_meta={}, codex_meta={},
        starters=[], excluded_sids=set(),
    )
    cl_meta, cx_meta = {}, {}
    got.rows = _requests.requests(projects, os.path.join(cache_dir, "limit-requests.json"), since, now, places=got.places, meta_out=cl_meta)
    got.cx = _requests.codex_requests(codex_dirs, os.path.join(cache_dir, "codex-requests.json"), since, now, got.lost_cx, places=got.cx_places, meta_out=cx_meta)
    got.claude_meta = cl_meta.get("sessions", {})
    got.codex_meta = cx_meta.get("sessions", {})
    got.holders = _usage.foreman_holder_map(host, checkout)
    fm_repos = _usage.foreman_session_repos(host, checkout, history=True)
    fm_roots = _starters.foreman_roots(host, checkout, got.holders)
    fm_live = _starters.foreman_live_sessions(got.holders)
    got.excluded_sids, starter_excluded = _starters.spend_exclusions(got.holders, lost_states=got.fm_lost, cache_dir=cache_dir)
    fm_codex_files = {}
    codex_real = {os.path.realpath(d) for d in codex_dirs}
    for state in sorted(got.holders):
        pdir = os.path.join(state, "foreman/clients/codex/.codex/sessions")
        if os.path.realpath(pdir) in codex_real:
            continue
        p_lost, p_meta = [], {}
        key = hashlib.sha256(os.path.realpath(state).encode()).hexdigest()[:8]
        p_rows = _requests.codex_requests([pdir], os.path.join(cache_dir, f"foreman-requests-{key}.json"), since, now, p_lost, meta_out=p_meta)
        if p_lost:
            got.fm_lost.append(state)
        if p_rows:
            got.fm[state] = p_rows
        p_sessions = p_meta.get("sessions") or {}
        p_items = sorted(
            (sid, path, p_sessions[sid][5] if isinstance(p_sessions.get(sid), (list, tuple)) and len(p_sessions[sid]) >= 6 else None)
            for sid, path in (p_meta.get("files") or {}).items()
        )
        if p_items:
            fm_codex_files[state] = p_items
    lmap = _outside._lane_map(host)
    home = os.path.expanduser("~")
    got.starters = _starters.collect_starter_windows(
        home, cache_dir, now, got.holders, fm_repos, fm_roots, fm_live, lmap,
        got.claude_meta, cl_meta.get("files", {}), got.codex_meta, cx_meta.get("files", {}),
        fm_codex_files=fm_codex_files, excluded_sids=starter_excluded,
        fm_lost_states=got.fm_lost, fm_missed=got.fm_missed, lane_missed=got.lane_missed,
        agy_folders_fn=_outside.antigravity_folders, db_sig_fn=_outside._db_sig,
    )
    if lmap or fm_repos or got.starters:
        got.lanes.extend(_outside.antigravity_lane_requests(
            home, cache_dir, since, now, lmap, missed=got.lane_missed,
            starters=got.starters, fm_repos=fm_repos, excluded_sids=got.excluded_sids,
            fm_out=got.extra_fm, fm_missed=got.fm_missed,
        ))
        got.lanes.extend(_outside.opencode_lane_requests(
            home, cache_dir, since, now, lmap, missed=got.lane_missed,
            starters=got.starters, fm_repos=fm_repos, excluded_sids=got.excluded_sids,
            fm_out=got.extra_fm, fm_missed=got.fm_missed,
        ))
    got.main_lost = bool(got.lost_cx) or (got.rows is None and not _requests.gone(projects))
    return got


def outside_models(host_path, checkout, cache_dir, projects, sessions, now):
    """{project: the model IDs its Foreman and its lanes ran this week on this machine}, for the engine's look for models
    with no price (noprice(), conveyor/lib/control.sh), which needs no Board. Each source that did not read is named on
    stderr: the models in it are not known."""
    host = {}
    if os.path.exists(host_path):
        with open(host_path) as f:
            host = json.load(f)
    since, models = _outside.week_start(now), {}
    with _requests.request_cache_scope():
        got = _outside_read(host, checkout, cache_dir, projects, _requests.codex_sources(sessions), since, now)
    lost = [str(x) for x in (*got.lost_cx, *got.fm_lost, *(m[0] for m in got.fm_missed), *(m[0] for m in got.lane_missed))] or ([projects] if got.main_lost else [])
    if lost:
        print(f"the models in these sessions are not known, as they did not read: {', '.join(lost)}", file=sys.stderr)
    _outside.outside_totals(((got.rows, got.places, "claude"), (got.cx, got.cx_places, "codex")), host, checkout, since, since, now,
                            got.holders, got.fm, extra_lanes=got.lanes, extra_fm=got.extra_fm, models_out=models,
                            session_meta={"claude": got.claude_meta, "codex": got.codex_meta},
                            starter_windows=got.starters, excluded_sids=got.excluded_sids)
    return models


def build(status, usage_path, now, cache_dir, projects, sessions=None, roots=None, project_prices=None):
    with _requests.request_cache_scope():
        return _build(status, usage_path, now, cache_dir, projects, sessions, roots, project_prices)


def _build(status, usage_path, now, cache_dir, projects, sessions=None, roots=None, project_prices=None):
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
    checkout = roots[0] if roots else None
    got = _outside_read(host, checkout, cache_dir, projects, codex_dirs, wk_start, now)
    rows, places, cx, cx_places, lost_cx = got.rows, got.places, got.cx, got.cx_places, got.lost_cx

    def local(source, locations, since=midnight):
        return None if source is None else [r for r, (cwd, _) in zip(source, locations) if r[0] >= since and _requests.under(cwd, roots)]

    # _outside_read() put the engine on the path.
    from pylib import local_checkout as _lc

    own = project_prices or {}
    if not host.get("records") and len(own) == 1:
        own = {None: next(iter(own.values()))}  # the one project of a host file that names none
    here = _lc.find_checkout_record(host, checkout) or {}
    with _pricing.using(own.get(here.get("repo"))):
        today = _requests.api_week(None, local(rows, places), now, local(cx, cx_places), bool(lost_cx), midnight)
    fm_all = [r for rs in got.fm.values() for r in rs if r[0] >= midnight]
    # Cost counts all working folders, including private Foreman profiles. Only the strip uses local().
    # Codex reports read errors in lost_cx / fm_lost_states. Neither CLI needs a session folder until first use.
    main_rows_day = None if rows is None else [r for r in rows if r[0] >= midnight]
    main_cx_day = None if cx is None else [r for r in cx if r[0] >= midnight]
    machine_rows = [] if rows is None and _requests.gone(projects) else main_rows_day
    machine_cx = list(main_cx_day or [])
    if fm_all:
        machine_cx = machine_cx + fm_all
    machine = _requests.api_week(None, machine_rows, now, machine_cx, bool(lost_cx) or bool(got.fm_lost), midnight)
    out["machineToday"] = {k: machine[k] for k in ("spentUsd", "requests", "complete")}
    out_limit, out_models = {}, {}
    out_today, out_week, out_by_repo = _outside.outside_totals(
        ((rows, places, "claude"), (cx, cx_places, "codex")), host, checkout, midnight, wk_start, now,
        got.holders, got.fm, extra_lanes=got.lanes, extra_fm=got.extra_fm,
        lane_missed=got.lane_missed, fm_lost_states=got.fm_lost, fm_missed=got.fm_missed,
        main_lost=got.main_lost, limit_out=out_limit, include_fm_ledgers=bool(_lc.is_remote_host(host)),
        models_out=out_models, project_prices=own,
        session_meta={"claude": got.claude_meta, "codex": got.codex_meta},
        starter_windows=got.starters, excluded_sids=got.excluded_sids,
    )
    out["outside"] = out_today
    out["outsideWeek"] = out_week
    out["outsideByRepo"] = out_by_repo
    out["outsideLimit"] = out_limit
    out["outsideModels"] = out_models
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
    if len(argv) == 7 and argv[1] == "ran":
        json.dump(outside_models(*argv[2:7], time.time()), sys.stdout)
        return 0
    if len(argv) >= 7 and argv[1] == "build":
        prices = json.loads(os.environ.get("PP_PRICES") or "{}")
        own = {repo: _pricing.tables_of(p) for repo, p in (prices.get("projects") or {}).items()}
        _pricing.use_prices(prices.get("machine") or {})
        return build(argv[2], argv[3], float(argv[4]), argv[5], argv[6], argv[7] if len(argv) > 7 else None, argv[8:], own)
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
