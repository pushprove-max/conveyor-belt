# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: repo-scoped gate-checked scheduled automation API (/api/automations/*), run on the
# Conveyor host over ssh (two-machine) or locally (one machine). Wired into Handler in dashboard_server_handler.py.
#   GET    /api/automations?repo=<repo>             any signed-in user: list definitions + gate presets
#   GET    /api/automations/<id>/runs?repo=<repo>   any signed-in user: run history with status badge metadata
#   POST   /api/automations                         admin, own_page: create (201) or edit (200) an automation
#   POST   /api/automations/<id>/run                admin, own_page: run one automation now
#   POST   /api/automations/<id>/toggle             admin, own_page: pause or resume one automation ({repo, enabled})
#   DELETE /api/automations/<id>?repo=<repo>        admin, own_page: delete one automation and its run history
import json
import math
import re
import shlex
import sys
import urllib.parse
import zoneinfo

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_control as _control
import dashboard_server_pages as _pages
import dashboard_server_term_foreman as _term_foreman
import dashboard_server_tracker as _tracker

MAX_AUTO_BODY = 65536
AUTO_READ_LIMIT = 30
AUTO_WRITE_LIMIT = 60
AUTO_RUN_LIMIT = 600
AUTO_LOGIN_MSG = 'log in to manage automations'
AUTO_ADMIN_MSG = 'only an admin manages automations'

AUTO_LIST_PATH = '/api/automations'
AUTO_RUNS_PATH = re.compile(r'^/api/automations/([^/]+)/runs$')
AUTO_RUN_PATH = re.compile(r'^/api/automations/([^/]+)/run$')
AUTO_TOGGLE_PATH = re.compile(r'^/api/automations/([^/]+)/toggle$')
AUTO_ITEM_PATH = re.compile(r'^/api/automations/([^/]+)$')

# Matches conveyor/lib/automations.sh validation regexes.
AUTO_ID_RE = re.compile(r'^[a-z0-9][a-z0-9_-]{0,63}$')
AUTO_TIME_RE = re.compile(r'^([01][0-9]|2[0-3]):[0-5][0-9]$')
AUTO_MODEL_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._:/-]*$')
AUTO_ACTIONS = frozenset({'plan', 'held-issue'})
AUTO_BODY_KEYS = frozenset({
    'repo', 'id', 'name', 'cadence', 'day', 'time', 'timezone',
    'cli', 'model', 'effort', 'gatePreset', 'gateCmd', 'gateTimeoutSec',
    'budgetUsd', 'action', 'prompt', 'enabled',
})
_DAY_MAP = {
    '1': 'mon', 'mon': 'mon', 'monday': 'mon',
    '2': 'tue', 'tue': 'tue', 'tues': 'tue', 'tuesday': 'tue',
    '3': 'wed', 'wed': 'wed', 'wednesday': 'wed',
    '4': 'thu', 'thu': 'thu', 'thur': 'thu', 'thurs': 'thu', 'thursday': 'thu',
    '5': 'fri', 'fri': 'fri', 'friday': 'fri',
    '6': 'sat', 'sat': 'sat', 'saturday': 'sat',
    '7': 'sun', 'sun': 'sun', 'sunday': 'sun',
}

# Deterministic read-only gate presets: exit 0 proceeds (stdout passed as evidence), exit 1 skips at $0, other fails.
GATE_PRESETS = (
    {
        'id': 'recent-commits',
        'name': 'Recent commits',
        'description': 'Run when commits landed in the last 24 hours.',
        'gateCmd': 'out=$(git log --since="24 hours ago" --oneline) || exit 2; [ -n "$out" ] && printf \'%s\\n\' "$out" || exit 1',
    },
    {
        'id': 'todo-markers',
        'name': 'TODO / FIXME markers',
        'description': 'Run when non-Markdown files contain TODO or FIXME markers.',
        'gateCmd': 'git grep -nE \'\\b(TODO|FIXME)\\b\' -- \':!*.md\'',
    },
    {
        'id': 'ahead-of-origin',
        'name': 'Ahead of origin',
        'description': 'Run when HEAD has commits not yet on origin/HEAD.',
        'gateCmd': 'out=$(git log --oneline origin/HEAD..HEAD) || exit 2; [ -n "$out" ] && printf \'%s\\n\' "$out" || exit 1',
    },
    {
        'id': 'always-run',
        'name': 'Always run',
        'description': 'Skip no scheduled windows; always run the investigation.',
        'gateCmd': "printf 'always-run\\n'",
    },
)
_PRESET_BY_ID = {p['id']: p for p in GATE_PRESETS}
_PRESET_BY_CMD = {p['gateCmd']: p['id'] for p in GATE_PRESETS}

STATUS_BADGES = {
    'findings': {'label': 'Findings', 'tone': 'warn'},
    'skipped': {'label': 'Skipped', 'tone': 'muted'},
    'gate-failed': {'label': 'Gate failed', 'tone': 'error'},
    'clean': {'label': 'Clean', 'tone': 'ok'},
    'failed': {'label': 'Failed', 'tone': 'error'},
}

# Inner bash 5.1+ script for POST /api/automations create/edit; executed after portable_path() so macOS SSH
# /bin/bash 3.2 never parses bash 5.1 syntax. Receives normalized definition JSON on stdin.
_SAVE_INNER_SCRIPT = r'''
set -euo pipefail
engine=$1
record=$2
id=$3
raw=$(cat)
st=$(CONVEYOR_MAIN=$record bash "$engine/conveyor/conveyor.sh" state-dir)
[ -n "$st" ] || { echo "conveyor: state folder could not be named" >&2; exit 1; }
dp="$st/automations/$id/definition.json"
if [ -L "$dp" ]; then
  echo "conveyor: refusing symlink automation definition: $dp" >&2
  exit 1
fi
if [ -f "$dp" ]; then
  . "$engine/conveyor/lib/portable.sh"
  . "$engine/conveyor/lib/automations.sh"
  ST=$st
  prev=$(jq -ce 'objects' "$dp" 2>/dev/null) || {
    echo "conveyor: automation '$id' definition is unreadable" >&2
    exit 1
  }
  merged=$(jq -cn --argjson prev "$prev" --argjson in "$raw" '
    $in
    + {createdAt: ($prev.createdAt // $in.createdAt // null)}
    + (if ($in | has("enabled")) then {}
       else {enabled: (if ($prev.enabled | type) == "boolean" then $prev.enabled else true end)}
       end)')
  def=$(auto_validate_def "$merged") || exit $?
  p_write_atomic "$dp" "automation definition" "$def" || exit 1
  sf=$(auto_state_path "$id")
  st_json=null
  [ ! -f "$sf" ] || st_json=$(jq -ce 'objects' "$sf" 2>/dev/null) || st_json=null
  jq -cn --argjson d "$def" --argjson s "$st_json" '{mode: "updated", automation: ($d + {state: $s})}'
else
  args=(
    --id "$id"
    --name "$(jq -r '.name' <<<"$raw")"
    --cadence "$(jq -r '.cadence' <<<"$raw")"
    --time "$(jq -r '.time' <<<"$raw")"
    --timezone "$(jq -r '.timezone' <<<"$raw")"
    --cli "$(jq -r '.cli' <<<"$raw")"
    --gate "$(jq -r '.gateCmd' <<<"$raw")"
    --gate-timeout "$(jq -r '.gateTimeoutSec | tostring' <<<"$raw")"
    --action "$(jq -r '.action' <<<"$raw")"
    --prompt-file -
  )
  day=$(jq -r 'if .day == null then "" else (.day | tostring) end' <<<"$raw")
  [ -z "$day" ] || args+=(--day "$day")
  model=$(jq -r 'if .model == null then "" else .model end' <<<"$raw")
  [ -z "$model" ] || args+=(--model "$model")
  effort=$(jq -r 'if .effort == null then "" else .effort end' <<<"$raw")
  [ -z "$effort" ] || args+=(--effort "$effort")
  budget=$(jq -r 'if .budgetUsd == null then "" else (.budgetUsd | tostring) end' <<<"$raw")
  [ -z "$budget" ] || args+=(--budget "$budget")
  enabled=$(jq -r 'if has("enabled") then (.enabled | tostring) else "true" end' <<<"$raw")
  [ "$enabled" = true ] || args+=(--disabled)
  def=$(jq -j '.prompt' <<<"$raw" | CONVEYOR_MAIN=$record bash "$engine/conveyor/conveyor.sh" automation add "${args[@]}") || exit $?
  jq -cn --argjson d "$def" '{mode: "created", automation: ($d + {state: null})}'
fi
'''


# Inner bash 5.1+ script for GET /api/automations/<id>/runs: appends safe, bounded report markdown and summary
# from $st/automations/<id>/runs/*.md without modifying core engine scripts.
_RUNS_INNER_SCRIPT = r'''
set -euo pipefail
engine=$1
record=$2
id=$3
st=$(CONVEYOR_MAIN=$record bash "$engine/conveyor/conveyor.sh" state-dir)
[ -n "$st" ] || { echo "conveyor: state folder could not be named" >&2; exit 1; }
raw=$(CONVEYOR_MAIN=$record bash "$engine/conveyor/conveyor.sh" automation history "$id" --json) || exit $?
python3 -S -c '
import json, os, re, sys

raw = sys.stdin.read()
st, auto_id = sys.argv[1], sys.argv[2]
runs = json.loads(raw)
if not isinstance(runs, list):
    sys.stdout.write(raw)
    sys.exit(0)
runs_dir = os.path.realpath(os.path.join(st, "automations", auto_id, "runs"))
cap = 65536

def extract_findings(text):
    m = re.search(r"(?m)^##[ \t]+Findings[ \t]*$", text)
    if not m:
        return text.strip()
    rest = text[m.end():]
    fence_char = ""
    fence_len = 0
    pos = 0
    cut = None
    for line in rest.splitlines(keepends=True):
        stripped = line.rstrip("\r\n")
        fm = re.match(r"^[ ]{0,3}(`{3,}|~{3,})", stripped)
        if fm:
            marker = fm.group(1)
            if not fence_char:
                fence_char, fence_len = marker[0], len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len and stripped[fm.end():].strip() == "":
                fence_char, fence_len = "", 0
        elif not fence_char and re.fullmatch(r"##[ \t]+Gate evidence[ \t]*", stripped):
            cut = pos
        pos += len(line)
    return (rest[:cut] if cut is not None else rest).strip()

def summarize(text):
    for line in text.splitlines():
        s = re.sub(r"^[#>*`\-\s]+", "", line).strip()
        if s:
            return s[:177] + "..." if len(s) > 180 else s
    return ""

for idx, rec in enumerate(runs):
    if idx >= 50 or not isinstance(rec, dict):
        continue
    rp = rec.get("reportPath")
    status = rec.get("status")
    want_findings = status == "findings" or rec.get("planReady") is True
    if not isinstance(rp, str) or not rp:
        if want_findings:
            rec["findingsError"] = "Report path is missing."
        continue
    if os.path.islink(rp):
        rec["findingsError"] = "Refused symlink report file."
        continue
    real_rp = os.path.realpath(rp)
    try:
        inside = os.path.commonpath([runs_dir, real_rp]) == runs_dir
    except ValueError:
        inside = False
    if not inside or not real_rp.endswith(".md"):
        rec["findingsError"] = "Refused report path outside automation runs folder."
        continue
    if not os.path.isfile(real_rp):
        if want_findings:
            rec["findingsError"] = "Report file is missing."
        continue
    try:
        with open(real_rp, "rb") as fh:
            data = fh.read(cap + 1)
    except OSError as exc:
        rec["findingsError"] = f"Report could not be read: {exc.strerror or exc}"
        continue
    truncated = len(data) > cap
    text = data[:cap].decode("utf-8", errors="replace")
    findings = extract_findings(text)
    rec["reportMarkdown"] = text
    rec["findingsMarkdown"] = findings
    rec["findingsSummary"] = summarize(findings)
    if truncated:
        rec["reportTruncated"] = True

sys.stdout.write(json.dumps(runs, ensure_ascii=False, separators=(",", ":")) + "\n")
' "$st" "$id" <<<"$raw"
'''


def status_badge(status):
    """Return UI badge metadata ({label, tone}) for a known automation run status, else None."""
    badge = STATUS_BADGES.get(status) if isinstance(status, str) else None
    return dict(badge) if badge is not None else None


def matching_preset(gate_cmd):
    """Return the preset id whose gateCmd exactly matches gate_cmd, else None."""
    return _PRESET_BY_CMD.get(gate_cmd) if isinstance(gate_cmd, str) else None


def validate_automation_id(auto_id):
    """Return error message if auto_id is not a valid automation id, else None."""
    if not isinstance(auto_id, str) or not AUTO_ID_RE.fullmatch(auto_id):
        return 'invalid automation id; use lowercase letters, digits, hyphens, or underscores (1-64 chars)'
    return None


def _validate_repo(val):
    if not isinstance(val, str) or not _base.REPO.fullmatch(val):
        return None, 'repo is required and must match the Board repo shape'
    return val, None


def _validate_text(val, label, *, single_line=False):
    if not isinstance(val, str) or not val.strip():
        return None, f'{label} must be a non-empty string'
    if '\x00' in val or (single_line and _tracker._has_ctrl(val)):
        return None, f'{label} contains invalid control characters'
    return val, None


def _validate_optional_str(body, key, pattern=None):
    if key not in body or body[key] is None or body[key] == '':
        return None, None
    val = body[key]
    if not isinstance(val, str) or _tracker._has_ctrl(val):
        return None, f'{key} must be a string without control characters'
    if pattern is not None and not pattern.fullmatch(val):
        return None, f'invalid {key}'
    return val, None


def _resolve_gate(body):
    preset = body.get('gatePreset')
    if preset is not None and preset != '':
        if not isinstance(preset, str) or preset not in _PRESET_BY_ID:
            return None, f'unknown gatePreset: {preset!r}'
    else:
        preset = None
    gate_cmd = body.get('gateCmd')
    if gate_cmd is not None and gate_cmd != '':
        cmd, err = _validate_text(gate_cmd, 'gateCmd')
        if err:
            return None, err
        return cmd, None
    if preset is not None:
        return _PRESET_BY_ID[preset]['gateCmd'], None
    return None, 'gateCmd or gatePreset is required'


def _validate_schedule(body):
    cadence = body.get('cadence')
    if cadence not in ('daily', 'weekly'):
        return None, 'cadence must be daily or weekly'
    raw_day = body.get('day')
    if cadence == 'weekly':
        if raw_day is None or isinstance(raw_day, bool):
            return None, 'weekly automation requires day (mon..sun or 1..7)'
        day = _DAY_MAP.get(str(raw_day).strip().lower())
        if day is None:
            return None, 'invalid day; use mon..sun or 1..7'
    else:
        if raw_day not in (None, ''):
            return None, 'daily automation cannot set day'
        day = None
    t = body.get('time')
    if not isinstance(t, str) or not AUTO_TIME_RE.fullmatch(t):
        return None, 'time must be HH:MM (00:00-23:59)'
    tz = body.get('timezone', 'UTC')
    if tz is None or tz == '':
        tz = 'UTC'
    if not isinstance(tz, str) or _tracker._has_ctrl(tz):
        return None, 'timezone must be a valid IANA timezone name'
    try:
        zoneinfo.ZoneInfo(tz)
    except (zoneinfo.ZoneInfoNotFoundError, ValueError, OSError) as exc:
        return None, f'invalid timezone {tz!r}: {exc}'
    return {'cadence': cadence, 'day': day, 'time': t, 'timezone': tz}, None


def validate_automation_body(body):
    """Validate and normalize a POST /api/automations JSON object. Returns (repo, def_dict, err)."""
    err = _base.check_extra(body, AUTO_BODY_KEYS)
    if err:
        return None, None, err
    repo, err = _validate_repo(body.get('repo'))
    if err:
        return None, None, err
    auto_id = body.get('id')
    err = validate_automation_id(auto_id)
    if err:
        return None, None, err
    name, err = _validate_text(body.get('name'), 'name', single_line=True)
    if err:
        return None, None, err
    sched, err = _validate_schedule(body)
    if err:
        return None, None, err
    cli = body.get('cli')
    if not isinstance(cli, str) or cli not in _term_foreman.TERM_FOREMAN_CLIS:
        return None, None, f'cli must be one of: {", ".join(sorted(_term_foreman.TERM_FOREMAN_CLIS))}'
    model, err = _validate_optional_str(body, 'model', AUTO_MODEL_RE)
    if err:
        return None, None, err
    effort, err = _validate_optional_str(body, 'effort')
    if err:
        return None, None, err
    gate_cmd, err = _resolve_gate(body)
    if err:
        return None, None, err
    gto = body.get('gateTimeoutSec', 60)
    if gto is None:
        gto = 60
    if type(gto) is not int or gto < 1:
        return None, None, 'gateTimeoutSec must be a positive integer'
    budget = body.get('budgetUsd')
    if budget is not None and (type(budget) not in (int, float) or not math.isfinite(budget) or budget < 0):
        return None, None, 'budgetUsd must be a finite number >= 0'
    action = body.get('action', 'plan')
    if action not in AUTO_ACTIONS:
        return None, None, 'action must be plan or held-issue'
    prompt, err = _validate_text(body.get('prompt'), 'prompt')
    if err:
        return None, None, err
    defn = {
        'id': auto_id,
        'name': name,
        **sched,
        'cli': cli,
        'model': model,
        'effort': effort,
        'gateCmd': gate_cmd,
        'gateTimeoutSec': gto,
        'budgetUsd': budget,
        'action': action,
        'prompt': prompt,
    }
    if 'enabled' in body:
        if not isinstance(body['enabled'], bool):
            return None, None, 'enabled must be a boolean'
        defn['enabled'] = body['enabled']
    return repo, defn, None


def validate_toggle_body(body):
    """Validate POST /api/automations/<id>/toggle body. Returns (repo, enabled, err)."""
    err = _base.check_extra(body, ('repo', 'enabled'))
    if err:
        return None, None, err
    repo, err = _validate_repo(body.get('repo'))
    if err:
        return None, None, err
    enabled = body.get('enabled')
    if not isinstance(enabled, bool):
        return None, None, 'enabled must be a boolean'
    return repo, enabled, None


def validate_run_body(body):
    """Validate POST /api/automations/<id>/run body. Returns (repo, err)."""
    err = _base.check_extra(body, ('repo',))
    if err:
        return None, err
    return _validate_repo(body.get('repo'))


def enrich_automation(item):
    """Copy an automation definition dict and attach gatePreset and state.badge metadata."""
    out = dict(item)
    out['gatePreset'] = matching_preset(out.get('gateCmd'))
    state = out.get('state')
    if isinstance(state, dict):
        state_out = dict(state)
        state_out['badge'] = status_badge(state_out.get('lastStatus'))
        out['state'] = state_out
    return out


def enrich_run(item):
    """Copy an automation run record dict and attach badge metadata for its status."""
    out = dict(item)
    out['badge'] = status_badge(out.get('status'))
    return out


def _conv_cmd(engine, record, subargs):
    q = shlex.quote
    return (
        f'{_base.portable_path(engine)}{_base.OWNER_ENV}'
        f'CONVEYOR_MAIN={q(record)} bash {q(engine + "/conveyor/conveyor.sh")} '
        + ' '.join(q(a) for a in subargs)
    )


# Inner bash 5.1+ script for GET /api/automations: enriches each item's state with lastUsd, lastSpendKnown,
# and gateExit from its last run record under $st/automations/<id>/runs/<lastRunId>.json.
_LIST_INNER_SCRIPT = r'''
set -euo pipefail
engine=$1
record=$2
st=$(CONVEYOR_MAIN=$record bash "$engine/conveyor/conveyor.sh" state-dir)
[ -n "$st" ] || { echo "conveyor: state folder could not be named" >&2; exit 1; }
raw=$(CONVEYOR_MAIN=$record bash "$engine/conveyor/conveyor.sh" automation list --json) || exit $?
python3 -S -c '
import json, os, re, sys

raw = sys.stdin.read()
st = sys.argv[1]
items = json.loads(raw)
if not isinstance(items, list):
    sys.stdout.write(raw)
    sys.exit(0)
id_re = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
rid_re = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$")
for item in items:
    if not isinstance(item, dict):
        continue
    auto_id = item.get("id")
    state = item.get("state")
    if not isinstance(auto_id, str) or not id_re.fullmatch(auto_id) or not isinstance(state, dict):
        continue
    rid = state.get("lastRunId")
    if not isinstance(rid, str) or not rid_re.fullmatch(rid):
        continue
    runs_dir = os.path.realpath(os.path.join(st, "automations", auto_id, "runs"))
    run_path = os.path.join(runs_dir, rid + ".json")
    if os.path.islink(run_path):
        continue
    real_path = os.path.realpath(run_path)
    try:
        inside = os.path.commonpath([runs_dir, real_path]) == runs_dir
    except ValueError:
        inside = False
    if not inside or not os.path.isfile(real_path):
        continue
    try:
        with open(real_path, "r", encoding="utf-8") as fh:
            rec = json.load(fh)
    except (OSError, ValueError):
        continue
    if not isinstance(rec, dict):
        continue
    if isinstance(rec.get("usd"), (int, float)) and not isinstance(rec.get("usd"), bool):
        state["lastUsd"] = rec["usd"]
    if isinstance(rec.get("spendKnown"), bool):
        state["lastSpendKnown"] = rec["spendKnown"]
    if isinstance(rec.get("gateExit"), int) and not isinstance(rec.get("gateExit"), bool):
        state["gateExit"] = rec["gateExit"]

sys.stdout.write(json.dumps(items, ensure_ascii=False, separators=(",", ":")) + "\n")
' "$st" <<<"$raw"
'''


def list_script(engine, record):
    q = shlex.quote
    return (
        f'{_base.portable_path(engine)}{_base.OWNER_ENV}'
        f'CONVEYOR_MAIN={q(record)} bash -c {q(_LIST_INNER_SCRIPT)} _ {q(engine)} {q(record)}'
    )


def runs_script(engine, record, auto_id):
    q = shlex.quote
    return (
        f'{_base.portable_path(engine)}{_base.OWNER_ENV}'
        f'bash -c {q(_RUNS_INNER_SCRIPT)} _ {q(engine)} {q(record)} {q(auto_id)}'
    )


def run_script_cmd(engine, record, auto_id):
    return _conv_cmd(engine, record, ['automation', 'run', auto_id])


def toggle_script(engine, record, auto_id, enabled):
    return _conv_cmd(engine, record, ['automation', 'resume' if enabled else 'pause', auto_id])


def delete_script(engine, record, auto_id):
    return _conv_cmd(engine, record, ['automation', 'delete', auto_id])


def save_script(engine, record, auto_id):
    q = shlex.quote
    return (
        f'{_base.portable_path(engine)}{_base.OWNER_ENV}'
        f'bash -c {q(_SAVE_INNER_SCRIPT)} _ {q(engine)} {q(record)} {q(auto_id)}'
    )


def _require_admin(handler):
    """Enforce own_page(), authentication, and admin role; return acting user or None after replying."""
    if not handler.own_page():
        handler.send_error(403)
        return None
    user = handler.authed()
    if not user:
        handler.reply(401, AUTO_LOGIN_MSG)
        return None
    if not _auth.is_admin(user):
        handler.reply(403, AUTO_ADMIN_MSG)
        return None
    return user


def _resolve_repo(handler, repo):
    """Return (host, target, engine, record) for repo, or None after sending 503/404."""
    try:
        host, target, engine, records = _control.conveyor_host()
    except ValueError as exc:
        handler.json_reply(503, {'error': str(exc)})
        return None
    record = records.get(repo)
    if record is None:
        handler.json_reply(404, {'error': f'conveyor/host.json has no record {repo}'})
        return None
    return host, target, engine, record


def _error_status(returncode, msg, auto_id):
    if returncode == 2:
        return 400
    if returncode == 4 or (auto_id and f"automation '{auto_id}' not found" in msg):
        return 404
    return 409


def _last_error(run, host):
    lines = (run.stderr or '').strip().splitlines()
    return lines[-1] if lines else f'{host} refused automation command (exit {run.returncode})'


def _parse_json_output(run, host, expect_type):
    try:
        data = json.loads(run.stdout)
    except ValueError:
        return None, f'{host} returned invalid automation JSON'
    if not isinstance(data, expect_type):
        return None, f'{host} returned an unexpected automation JSON shape'
    return data, None


def _invalidate(handler):
    _base.drop_history_key(handler.directory)
    _pages.drop_reads()


def _record_ruling(question, answer, user, repo):
    try:
        _control.log_ruling(question, answer, user, repo=repo)
    except OSError as exc:
        print(f'dashboard: automation ruling not logged: {exc}', file=sys.stderr, flush=True)


def _handle_list(handler):
    user = handler.authed()
    if not user:
        return handler.reply(401, AUTO_LOGIN_MSG)
    qs, qerr = _tracker._parse_query(handler.path, ('repo',), required=('repo',))
    if qerr:
        return handler.json_reply(400, {'error': qerr})
    repo, rerr = _validate_repo(qs['repo'])
    if rerr:
        return handler.json_reply(400, {'error': rerr})
    info = _resolve_repo(handler, repo)
    if info is None:
        return None
    host, target, engine, record = info
    err, run = _tracker.exec_host_script(host, target, list_script(engine, record), None, AUTO_READ_LIMIT)
    if err:
        return handler.json_reply(err[0], {'error': err[1]})
    if run.returncode != 0:
        msg = _last_error(run, host)
        return handler.json_reply(_error_status(run.returncode, msg, None), {'error': msg})
    data, perr = _parse_json_output(run, host, list)
    if perr:
        return handler.json_reply(502, {'error': perr})
    items = [enrich_automation(x) for x in data if isinstance(x, dict)]
    return handler.json_reply(200, {'repo': repo, 'automations': items, 'presets': list(GATE_PRESETS)},
                              {'Cache-Control': 'no-store'})


def _handle_runs(handler, auto_id):
    user = handler.authed()
    if not user:
        return handler.reply(401, AUTO_LOGIN_MSG)
    err = validate_automation_id(auto_id)
    if err:
        return handler.json_reply(400, {'error': err})
    qs, qerr = _tracker._parse_query(handler.path, ('repo',), required=('repo',))
    if qerr:
        return handler.json_reply(400, {'error': qerr})
    repo, rerr = _validate_repo(qs['repo'])
    if rerr:
        return handler.json_reply(400, {'error': rerr})
    info = _resolve_repo(handler, repo)
    if info is None:
        return None
    host, target, engine, record = info
    xerr, run = _tracker.exec_host_script(host, target, runs_script(engine, record, auto_id), None, AUTO_READ_LIMIT)
    if xerr:
        return handler.json_reply(xerr[0], {'error': xerr[1]})
    if run.returncode != 0:
        msg = _last_error(run, host)
        return handler.json_reply(_error_status(run.returncode, msg, auto_id), {'error': msg})
    data, perr = _parse_json_output(run, host, list)
    if perr:
        return handler.json_reply(502, {'error': perr})
    runs = [enrich_run(x) for x in data if isinstance(x, dict)]
    return handler.json_reply(200, {'repo': repo, 'automationId': auto_id, 'runs': runs},
                              {'Cache-Control': 'no-store'})


def _read_body_reauth(handler, user):
    body = handler.json_body(MAX_AUTO_BODY)
    if body is None:
        return None
    cur = handler.authed()
    if cur != user:
        handler.reply(401, AUTO_LOGIN_MSG)
        return None
    if not _auth.is_admin(user):
        handler.reply(403, AUTO_ADMIN_MSG)
        return None
    return body


def _handle_save(handler):
    user = _require_admin(handler)
    if not user:
        return None
    body = _read_body_reauth(handler, user)
    if body is None:
        return None
    repo, defn, verr = validate_automation_body(body)
    if verr:
        return handler.json_reply(400, {'error': verr})
    info = _resolve_repo(handler, repo)
    if info is None:
        return None
    host, target, engine, record = info
    stdin_text = json.dumps(defn, ensure_ascii=False, separators=(',', ':')) + '\n'
    xerr, run = _tracker.exec_host_script(host, target, save_script(engine, record, defn['id']), stdin_text, AUTO_WRITE_LIMIT)
    if xerr:
        return handler.json_reply(xerr[0], {'error': xerr[1]})
    if run.returncode != 0:
        msg = _last_error(run, host)
        return handler.json_reply(_error_status(run.returncode, msg, defn['id']), {'error': msg})
    data, perr = _parse_json_output(run, host, dict)
    if perr or not isinstance(data.get('automation'), dict) or data.get('mode') not in ('created', 'updated'):
        return handler.json_reply(502, {'error': perr or f'{host} returned an unexpected automation save shape'})
    _invalidate(handler)
    mode = data['mode']
    auto = enrich_automation(data['automation'])
    _record_ruling(f'Board automation {mode}: {defn["id"]}', mode, user, repo)
    return handler.json_reply(201 if mode == 'created' else 200, {'repo': repo, 'mode': mode, 'automation': auto},
                              {'Cache-Control': 'no-store'})


def _handle_run(handler, auto_id):
    user = _require_admin(handler)
    if not user:
        return None
    body = _read_body_reauth(handler, user)
    if body is None:
        return None
    id_err = validate_automation_id(auto_id)
    if id_err:
        return handler.json_reply(400, {'error': id_err})
    repo, rerr = validate_run_body(body)
    if rerr:
        return handler.json_reply(400, {'error': rerr})
    info = _resolve_repo(handler, repo)
    if info is None:
        return None
    host, target, engine, record = info
    xerr, run = _tracker.exec_host_script(host, target, run_script_cmd(engine, record, auto_id), None, AUTO_RUN_LIMIT)
    if xerr:
        return handler.json_reply(xerr[0], {'error': xerr[1]})
    if run.returncode != 0:
        # Manual `automation run` exits 1 while still printing the persisted failed run record JSON on stdout.
        if (run.stdout or '').strip():
            rec, perr = _parse_json_output(run, host, dict)
            if perr is None and rec.get('automationId') == auto_id and rec.get('status') == 'failed':
                _invalidate(handler)
                enriched = enrich_run(rec)
                _record_ruling(f'Board automation run: {auto_id}', 'failed', user, repo)
                return handler.json_reply(502, {'repo': repo, 'status': 'failed', 'badge': enriched['badge'],
                                                'error': rec.get('error') or 'automation run failed', 'run': enriched},
                                          {'Cache-Control': 'no-store'})
        msg = _last_error(run, host)
        return handler.json_reply(_error_status(run.returncode, msg, auto_id), {'error': msg})
    rec, perr = _parse_json_output(run, host, dict)
    if perr:
        return handler.json_reply(502, {'error': perr})
    _invalidate(handler)
    enriched = enrich_run(rec)
    status = enriched.get('status')
    _record_ruling(f'Board automation run: {auto_id}', status or 'done', user, repo)
    return handler.json_reply(200, {'repo': repo, 'status': status, 'badge': enriched['badge'], 'run': enriched},
                              {'Cache-Control': 'no-store'})


def _handle_toggle(handler, auto_id):
    user = _require_admin(handler)
    if not user:
        return None
    body = _read_body_reauth(handler, user)
    if body is None:
        return None
    id_err = validate_automation_id(auto_id)
    if id_err:
        return handler.json_reply(400, {'error': id_err})
    repo, enabled, verr = validate_toggle_body(body)
    if verr:
        return handler.json_reply(400, {'error': verr})
    info = _resolve_repo(handler, repo)
    if info is None:
        return None
    host, target, engine, record = info
    xerr, run = _tracker.exec_host_script(host, target, toggle_script(engine, record, auto_id, enabled), None, AUTO_WRITE_LIMIT)
    if xerr:
        return handler.json_reply(xerr[0], {'error': xerr[1]})
    if run.returncode != 0:
        msg = _last_error(run, host)
        return handler.json_reply(_error_status(run.returncode, msg, auto_id), {'error': msg})
    data, perr = _parse_json_output(run, host, dict)
    if perr:
        return handler.json_reply(502, {'error': perr})
    _invalidate(handler)
    verb = 'resume' if enabled else 'pause'
    _record_ruling(f'Board automation {verb}: {auto_id}', 'enabled' if enabled else 'paused', user, repo)
    return handler.json_reply(200, {'repo': repo, 'automation': enrich_automation(data)},
                              {'Cache-Control': 'no-store'})


def handle_get(handler, path):
    """Dispatch GET /api/automations and GET /api/automations/<id>/runs."""
    if path == AUTO_LIST_PATH:
        return _handle_list(handler)
    if (m := AUTO_RUNS_PATH.fullmatch(path)) is not None:
        return _handle_runs(handler, urllib.parse.unquote(m.group(1)))
    return handler.send_error(404)


def handle_post(handler, path):
    """Dispatch POST /api/automations, /<id>/run, and /<id>/toggle."""
    if path == AUTO_LIST_PATH:
        return _handle_save(handler)
    if (m := AUTO_RUN_PATH.fullmatch(path)) is not None:
        return _handle_run(handler, urllib.parse.unquote(m.group(1)))
    if (m := AUTO_TOGGLE_PATH.fullmatch(path)) is not None:
        return _handle_toggle(handler, urllib.parse.unquote(m.group(1)))
    return handler.send_error(404)


def handle_delete(handler, path):
    """Dispatch DELETE /api/automations/<id>?repo=<repo>."""
    m = AUTO_ITEM_PATH.fullmatch(path)
    if m is None:
        return handler.send_error(404)
    user = _require_admin(handler)
    if not user:
        return None
    auto_id = urllib.parse.unquote(m.group(1))
    id_err = validate_automation_id(auto_id)
    if id_err:
        return handler.json_reply(400, {'error': id_err})
    qs, qerr = _tracker._parse_query(handler.path, ('repo',), required=('repo',))
    if qerr:
        return handler.json_reply(400, {'error': qerr})
    repo, rerr = _validate_repo(qs['repo'])
    if rerr:
        return handler.json_reply(400, {'error': rerr})
    info = _resolve_repo(handler, repo)
    if info is None:
        return None
    host, target, engine, record = info
    xerr, run = _tracker.exec_host_script(host, target, delete_script(engine, record, auto_id), None, AUTO_WRITE_LIMIT)
    if xerr:
        return handler.json_reply(xerr[0], {'error': xerr[1]})
    if run.returncode != 0:
        msg = _last_error(run, host)
        return handler.json_reply(_error_status(run.returncode, msg, auto_id), {'error': msg})
    _invalidate(handler)
    _record_ruling(f'Board automation delete: {auto_id}', 'deleted', user, repo)
    return handler.json_reply(200, {'repo': repo, 'deleted': auto_id}, {'Cache-Control': 'no-store'})
