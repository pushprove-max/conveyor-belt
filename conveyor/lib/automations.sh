# SPDX-License-Identifier: Apache-2.0
# Gate-checked scheduled automations (docs/commands.md, automation): definitions and run records live under
# $ST/automations/<id>/{definition.json,state.json,run.lock,runs/<run-id>.{json,md}}.
# `serve` invokes automationsturn() from turnside() (lib/runjobs.sh) once per UPKEEPGAP.
AUTOMATION_ID_RE='^[a-z0-9][a-z0-9_-]{0,63}$'
AUTOMATION_MODEL_RE='^[A-Za-z0-9][A-Za-z0-9._:/-]*$'
AUTOMATION_TIME_RE='^([01][0-9]|2[0-3]):[0-5][0-9]$'
AUTOMATION_GATE_MAX_BYTES=32768
AUTOMATION_ERR_MAX_BYTES=4096

auto_root() {
  printf '%s/automations\n' "$ST"
}

auto_dir() { # <id>
  printf '%s/%s\n' "$(auto_root)" "$1"
}

auto_def_path() { # <id>
  printf '%s/%s/definition.json\n' "$(auto_root)" "$1"
}

auto_state_path() { # <id>
  printf '%s/%s/state.json\n' "$(auto_root)" "$1"
}

auto_lock_path() { # <id>
  printf '%s/%s/run.lock\n' "$(auto_root)" "$1"
}

auto_runs_dir() { # <id>
  printf '%s/%s/runs\n' "$(auto_root)" "$1"
}

auto_id_ok() { # <id>
  [[ ${1:-} =~ $AUTOMATION_ID_RE ]] || {
    echo "conveyor: invalid automation id '${1:-}'; use lowercase letters, digits, hyphens, or underscores (1-64 chars)" >&2
    return 2
  }
}

auto_day_norm() { # <day> -> mon..sun
  case ${1,,} in
    1|mon|monday) printf 'mon\n' ;;
    2|tue|tues|tuesday) printf 'tue\n' ;;
    3|wed|wednesday) printf 'wed\n' ;;
    4|thu|thur|thurs|thursday) printf 'thu\n' ;;
    5|fri|friday) printf 'fri\n' ;;
    6|sat|saturday) printf 'sat\n' ;;
    7|sun|sunday) printf 'sun\n' ;;
    *)
      echo "conveyor: invalid weekly day '${1:-}'; use mon..sun or 1..7" >&2
      return 2 ;;
  esac
}

auto_tz_check() { # <IANA timezone>
  [ -n "${1:-}" ] || { echo "conveyor: timezone cannot be empty" >&2; return 2; }
  python3 -S -c '
import sys, zoneinfo
tz = sys.argv[1]
try:
    zoneinfo.ZoneInfo(tz)
except Exception as exc:
    print(f"conveyor: invalid timezone {tz!r}: {exc}", file=sys.stderr)
    sys.exit(2)
' "$1"
}

auto_cli_ok() { # <cli>
  case ${1:-} in
    claude|codex|opencode|antigravity) return 0 ;;
    *)
      echo "conveyor: invalid cli '${1:-}'; use claude, codex, opencode, or antigravity" >&2
      return 2 ;;
  esac
}

auto_validate_def() { # <json> -> prints normalized definition JSON or returns 2
  local raw=$1 tz cadence day t cli model effort gto budget action
  jq -e 'type == "object"' <<<"$raw" >/dev/null 2>&1 \
    || { echo "conveyor: automation definition must be a JSON object" >&2; return 2; }
  local id name gate prompt enabled
  id=$(jq -r '.id // "" | strings' <<<"$raw")
  auto_id_ok "$id" || return 2
  name=$(jq -r '.name // "" | strings' <<<"$raw")
  [[ $name =~ [^[:space:]] ]] || { echo "conveyor: automation name cannot be empty" >&2; return 2; }
  cadence=$(jq -r '.cadence // "" | strings' <<<"$raw")
  case $cadence in
    daily|weekly) ;;
    *) echo "conveyor: invalid cadence '$cadence'; use daily or weekly" >&2; return 2 ;;
  esac
  day=$(jq -r 'if .day == null then "" else (.day | tostring) end' <<<"$raw")
  if [ "$cadence" = weekly ]; then
    [ -n "$day" ] || { echo "conveyor: weekly automation requires --day (mon..sun or 1..7)" >&2; return 2; }
    day=$(auto_day_norm "$day") || return 2
  elif [ -n "$day" ]; then
    echo "conveyor: daily automation cannot set --day" >&2; return 2
  fi
  t=$(jq -r '.time // "" | strings' <<<"$raw")
  [[ $t =~ $AUTOMATION_TIME_RE ]] || { echo "conveyor: invalid time '$t'; use HH:MM (00:00-23:59)" >&2; return 2; }
  tz=$(jq -r '.timezone // "UTC" | strings' <<<"$raw")
  auto_tz_check "$tz" || return 2
  cli=$(jq -r '.cli // "" | strings' <<<"$raw")
  auto_cli_ok "$cli" || return 2
  model=$(jq -r 'if .model == null then "" else (.model | strings) end' <<<"$raw")
  if [ -n "$model" ] && [[ ! $model =~ $AUTOMATION_MODEL_RE ]]; then
    echo "conveyor: invalid model '$model'" >&2; return 2
  fi
  effort=$(jq -r 'if .effort == null then "" else (.effort | strings) end' <<<"$raw")
  gate=$(jq -r '.gateCmd // "" | strings' <<<"$raw")
  [[ $gate =~ [^[:space:]] ]] || { echo "conveyor: automation gateCmd cannot be empty" >&2; return 2; }
  gto=$(jq -r 'if .gateTimeoutSec == null then "60" else (.gateTimeoutSec | tostring) end' <<<"$raw")
  [[ $gto =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: invalid gateTimeoutSec '$gto'; use a positive integer" >&2; return 2; }
  budget=$(jq -r 'if .budgetUsd == null then "" else (.budgetUsd | tostring) end' <<<"$raw")
  if [ -n "$budget" ] && ! jq -en --arg b "$budget" '($b | tonumber?) | . != null and . >= 0 and isfinite' >/dev/null 2>&1; then
    echo "conveyor: invalid budgetUsd '$budget'; use a number >= 0" >&2; return 2
  fi
  action=$(jq -r '.action // "plan" | strings' <<<"$raw")
  case $action in
    plan|held-issue) ;;
    *) echo "conveyor: invalid action '$action'; use plan or held-issue" >&2; return 2 ;;
  esac
  prompt=$(jq -r '.prompt // "" | strings' <<<"$raw")
  [[ $prompt =~ [^[:space:]] ]] || { echo "conveyor: automation prompt cannot be empty" >&2; return 2; }
  enabled=$(jq -r 'if has("enabled") then .enabled else true end' <<<"$raw")
  case $enabled in
    true|false) ;;
    *) echo "conveyor: enabled must be true or false" >&2; return 2 ;;
  esac
  jq -cn \
    --arg id "$id" --arg name "$name" --arg cadence "$cadence" --arg day "$day" \
    --arg time "$t" --arg tz "$tz" --arg cli "$cli" --arg model "$model" --arg effort "$effort" \
    --arg gate "$gate" --argjson gto "$gto" --arg budget "$budget" --arg action "$action" \
    --arg prompt "$prompt" --argjson enabled "$enabled" \
    --arg created "$(jq -r '.createdAt // "" | strings' <<<"$raw")" '
    {
      id: $id,
      name: $name,
      cadence: $cadence,
      day: (if $cadence == "weekly" then $day else null end),
      time: $time,
      timezone: $tz,
      cli: $cli,
      model: (if $model == "" then null else $model end),
      effort: (if $effort == "" then null else $effort end),
      gateCmd: $gate,
      gateTimeoutSec: $gto,
      budgetUsd: (if $budget == "" then null else ($budget | tonumber) end),
      action: $action,
      prompt: $prompt,
      enabled: $enabled,
      createdAt: (if $created == "" then null else $created end)
    }'
}

# Print "<due:true|false>\t<periodKey>\t<localDate>" for <def json> at CONVEYOR_NOW (or now).
auto_due_period() { # <def json>
  python3 -S -c '
import datetime, json, os, sys, zoneinfo

d = json.loads(sys.argv[1])
raw_now = os.environ.get("CONVEYOR_NOW", "").strip()
now_ts = float(raw_now) if raw_now else datetime.datetime.now(datetime.timezone.utc).timestamp()
tz = zoneinfo.ZoneInfo(d.get("timezone") or "UTC")
dt = datetime.datetime.fromtimestamp(now_ts, tz)
h, m = map(int, d["time"].split(":"))
cadence = d["cadence"]
if cadence == "daily":
    occ = datetime.datetime(dt.year, dt.month, dt.day, h, m, tzinfo=tz)
    if occ.timestamp() > now_ts:
        prev = dt.date() - datetime.timedelta(days=1)
        occ = datetime.datetime(prev.year, prev.month, prev.day, h, m, tzinfo=tz)
    period = occ.strftime("%Y-%m-%d")
else:
    days = {"mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7}
    target = days[d["day"]]
    back = (dt.isoweekday() - target) % 7
    cand = dt.date() - datetime.timedelta(days=back)
    occ = datetime.datetime(cand.year, cand.month, cand.day, h, m, tzinfo=tz)
    if occ.timestamp() > now_ts:
        cand = cand - datetime.timedelta(days=7)
        occ = datetime.datetime(cand.year, cand.month, cand.day, h, m, tzinfo=tz)
    period = occ.strftime("%G-W%V")

created = d.get("createdAt")
due = True
if created:
    cts = datetime.datetime.fromisoformat(created.replace("Z", "+00:00")).timestamp()
    if occ.timestamp() < cts:
        due = False
due_s = "true" if due else "false"
local_date = dt.strftime("%Y-%m-%d")
print(f"{due_s}\t{period}\t{local_date}")
' "$1"
}

auto_spend_today() { # <id> <timezone>
  local id=$1 tz=$2 rdir
  rdir=$(auto_runs_dir "$id")
  [ -d "$rdir" ] || { printf '0\n'; return 0; }
  python3 -S -c '
import datetime, glob, json, os, sys, zoneinfo

rdir, tz_name = sys.argv[1], sys.argv[2]
raw_now = os.environ.get("CONVEYOR_NOW", "").strip()
now_ts = float(raw_now) if raw_now else datetime.datetime.now(datetime.timezone.utc).timestamp()
tz = zoneinfo.ZoneInfo(tz_name or "UTC")
today = datetime.datetime.fromtimestamp(now_ts, tz).strftime("%Y-%m-%d")
total = 0.0
for path in glob.glob(os.path.join(rdir, "*.json")):
    try:
        with open(path, "r", encoding="utf-8") as f:
            rec = json.load(f)
    except Exception:
        continue
    ts_s = rec.get("startedAt") or ""
    usd = rec.get("usd")
    if not isinstance(ts_s, str) or not ts_s or not isinstance(usd, (int, float)):
        continue
    try:
        ts = datetime.datetime.fromisoformat(ts_s.replace("Z", "+00:00"))
    except ValueError:
        continue
    if ts.astimezone(tz).strftime("%Y-%m-%d") == today:
        total += float(usd)
print(f"{total:.6f}")
' "$rdir" "$tz"
}

auto_fence() { # <text> -> prints a backtick fence (min 3) strictly longer than any backtick run in <text>
  python3 -S -c '
import re, sys
s = sys.stdin.read()
runs = [len(m.group(0)) for m in re.finditer(r"`+", s)]
print("`" * max(3, (max(runs) + 1) if runs else 3))
' <<<"$1"
}

# Print a refusal reason and return 0 when host pause, project pause/stop, or a dollar limit blocks execution.
# Return 1 when allowed to run.
auto_blocked_reason() { # <id> <def json>
  local id=$1 def=$2 mh huntil c pu cmode why budget tz spent
  if ! nohost; then
    if declare -F machinepauseexpire >/dev/null 2>&1; then
      machinepauseexpire >/dev/null 2>&1 || :
    fi
    mh=$(mhost)
    if [ -n "$mh" ]; then
      if [ "$(jq -r '.unread // false' <<<"$mh")" = true ]; then
        printf 'host file could not be read\n'
        return 0
      fi
      if [ "$(jq -r '.paused // false' <<<"$mh")" = true ]; then
        huntil=$(jq -r '.pauseUntil // "" | strings' "$HOST" 2>/dev/null) || huntil=''
        printf 'host is paused%s\n' "${huntil:+ until $huntil}"
        return 0
      fi
    fi
  fi
  if ! c=$(ctl 2>/dev/null); then
    printf 'control record is unreadable\n'
    return 0
  fi
  if [[ $c == *'"pauseUntil"'* ]]; then
    if pu=$(jq -r --arg t "$(clock)" 'select(.mode == "pause" and .signin == null and (.pauseUntil | type) == "string"
      and (try (.pauseUntil | fromdate) catch null) != null
      and (.pauseUntil | fromdate) <= ($t | fromdate)) | .pauseUntil' <<<"$c" 2>/dev/null) && [ -n "$pu" ]; then
      if pu=$(ctllocked pauseexpire) && [ -n "$pu" ]; then
        echo "conveyor: timed pause ended at $pu; resuming" >&2
        if ! c=$(ctl 2>/dev/null); then
          printf 'control record is unreadable\n'
          return 0
        fi
      fi
    fi
  fi
  cmode=$(jq -r '.mode // "run" | strings' <<<"$c")
  case $cmode in
    pause) printf 'project is paused\n'; return 0 ;;
    stop) printf 'project is stopped\n'; return 0 ;;
  esac
  if why=$(daywhy "$c"); then
    printf 'daily dollar limit reached: %s\n' "$why"
    return 0
  fi
  if why=$(machinedaywhy); then
    printf 'all-projects daily dollar limit reached: %s\n' "$why"
    return 0
  fi
  budget=$(jq -r 'if .budgetUsd == null then "" else (.budgetUsd | tostring) end' <<<"$def")
  if [ -n "$budget" ]; then
    tz=$(jq -r '.timezone // "UTC"' <<<"$def")
    spent=$(auto_spend_today "$id" "$tz") || { printf 'automation spend could not be read\n'; return 0; }
    if jq -en --arg s "$spent" --arg b "$budget" '($s | tonumber) >= ($b | tonumber)' >/dev/null 2>&1; then
      LC_ALL=C printf 'automation budget limit reached ($%.2f / $%.2f today)\n' "$spent" "$budget"
      return 0
    fi
  fi
  return 1
}

auto_save_state() { # <id> <periodKey or ""> <runId> <status> <at> <openIssue or "">
  local id=$1 period=$2 rid=$3 status=$4 at=$5 open_issue=$6 sf prev next
  sf=$(auto_state_path "$id")
  prev='{}'
  [ ! -f "$sf" ] || prev=$(jq -c 'objects' "$sf" 2>/dev/null) || prev='{}'
  next=$(jq -cn --argjson prev "$prev" --arg p "$period" --arg r "$rid" --arg s "$status" \
    --arg at "$at" --arg i "$open_issue" '
    $prev + {
      lastRunId: $r,
      lastStatus: $s,
      lastRunAt: $at
    }
    + (if $p != "" then {lastPeriod: $p} else {} end)
    + (if $i != "" then {openIssue: ($i | tonumber)} else {} end)') || return 1
  p_write_atomic "$sf" "automation state" "$next"
}

auto_read_ask_spend() { # <spend file> <byte offset> <cli> -> prints "<usd|null>\t<true|false>"
  local sf=$1 off=$2 cli=$3 row
  if [ ! -f "$sf" ]; then
    printf 'null\tfalse\n'
    return 0
  fi
  row=$(tail -c +"$((off + 1))" "$sf" 2>/dev/null | jq -rs --arg cli "$cli" '
    map(objects | select((.step | objects | .cli // "") == $cli)) | last
    | if . == null then "null\tfalse"
      elif (.usd | type) == "number" then "\(.usd)\ttrue"
      else "null\tfalse" end' 2>/dev/null) || row=''
  [ -n "$row" ] || row=$'null\tfalse'
  printf '%s\n' "$row"
}

auto_file_held_issue() { # <id> <name> <runId> <sha> <reportFile> -> prints "<issueNum>\t<created|existing>"
  local id=$1 name=$2 rid=$3 sha=$4 report=$5 open existing held prio area title report_safe rf body out url n
  open=$(openissues number,title,body,authorAssociation) || {
    echo "conveyor: automation $id could not read open issues to deduplicate held issue" >&2
    return 1
  }
  existing=$(jq -r --arg m "- Automation: \`$id\`" --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'
    map(select(openedby($ow).role != "outside" and (((.body // "") | split("\n") | index($m)) != null)))
    | sort_by(.number) | .[0].number // empty' <<<"$open") || {
    echo "conveyor: automation $id could not inspect open issues" >&2
    return 1
  }
  if [ -n "$existing" ]; then
    printf '%s\texisting\n' "$existing"
    return 0
  fi
  # Fence the report dynamically, normalize CRs, and indent any Done-when heading so issueform() accepts it.
  report_safe=$(python3 -S -c '
import re, sys
s = sys.stdin.read().replace("\r\n", "\n").replace("\r", "\n")
s = re.sub(r"(?im)^(#{1,2}[ \t]+Done when[ \t]*)$", r"  \1", s)
sys.stdout.write(s)
' <"$report") || {
    echo "conveyor: automation $id could not read report $report" >&2
    return 1
  }
  rf=$(auto_fence "$report_safe") || {
    echo "conveyor: automation $id could not build fence for report $report" >&2
    return 1
  }
  title="Automation findings: $name (${sha:0:7})"
  title=${title:0:200}
  body=$(printf 'Benefit: tracks findings from scheduled automation `%s` (%s) so the owner can review before queuing.\n\n## Findings\n\n%smarkdown\n%s\n%s\n\n## Details\n- Automation: `%s`\n- Run: `%s`\n- Investigated SHA: `%s`\n\n## Done when\n- Findings from automation `%s` are resolved or closed.\n' \
    "$id" "$name" "$rf" "$report_safe" "$rf" "$id" "$rid" "$sha" "$id")
  prio=$(jq -r '.[-1] // empty' <<<"${PRIOS:-[]}")
  area=$(cardarea "$title" "$body" 2>/dev/null) || area=''
  out=$(gh_write issue create --title "$title" ${TYPE:+--label "$TYPE"} ${prio:+--label "$prio"} ${area:+--label "$area"} --label "$BUILT" --body "$body" 2>&1) || {
    echo "conveyor: automation $id could not file held issue: ${out:0:300}" >&2
    return 1
  }
  url=$(grep -oE '[^[:space:]]*/issues/[0-9]+' <<<"$out" | tail -n 1)
  n=${url##*/}
  [[ $n =~ ^[1-9][0-9]*$ ]] || {
    echo "conveyor: automation $id filed an issue but could not read its number: ${out:0:300}" >&2
    return 1
  }
  if ! locked control hold "$n" >/dev/null 2>&1; then
    echo "conveyor: automation $id filed #$n with label $BUILT, but could not hold it" >&2
    return 1
  fi
  gh_write issue edit "$n" --remove-label "$BUILT" >/dev/null 2>&1 || \
    echo "conveyor: automation $id held #$n, but could not remove label $BUILT" >&2
  held=$(ctl 2>/dev/null | jq -r --argjson n "$n" 'if (.held | arrays | index($n) != null) then "yes" else "no" end')
  [ "$held" = yes ] || {
    echo "conveyor: automation $id could not verify #$n is held in control record" >&2
    return 1
  }
  printf '%s\tcreated\n' "$n"
}

auto_write_report() { # <md path> <name> <id> <rid> <status> <sha> <started> <dur> <usd_str> <action> <gate_out> <findings>
  local md=$1 name=$2 id=$3 rid=$4 status=$5 sha=$6 started=$7 dur=$8 usd_str=$9 action=${10} gate_out=${11} findings=${12}
  local content gf
  content=$(
    printf '# %s\n\n' "$name"
    printf -- '- Automation: `%s`\n- Run: `%s`\n- Status: `%s`\n- Action: `%s`\n- Investigated SHA: `%s`\n- Started: `%s`\n- Duration: `%ss`\n- Spend: `%s`\n\n' \
      "$id" "$rid" "$status" "$action" "${sha:-unknown}" "$started" "$dur" "$usd_str"
    if [ -n "$findings" ]; then
      printf '## Findings\n\n%s\n\n' "$findings"
    fi
    if [ -n "$gate_out" ]; then
      gf=$(auto_fence "$gate_out") || exit 1
      printf '## Gate evidence\n\n%stext\n%s\n%s\n' "$gf" "$gate_out" "$gf"
    fi
  ) || return 1
  p_write_atomic "$md" "automation report" "$content"
}

auto_execute() { # <id> <trigger: scheduled|manual> [periodKey]
  local id=$1 trigger=$2 period_key=${3:-} def_path def lockfd state_path last_period='' blocked
  auto_id_ok "$id" || return 2
  def_path=$(auto_def_path "$id")
  [ -f "$def_path" ] || { echo "conveyor: automation '$id' not found" >&2; return 1; }
  def=$(jq -c . "$def_path" 2>/dev/null) || { echo "conveyor: automation '$id' definition is unreadable" >&2; return 1; }
  mkdir -p "$(auto_runs_dir "$id")" || return 1
  { exec {lockfd}>>"$(auto_lock_path "$id")"; } 2>/dev/null || { echo "conveyor: cannot open lock for automation '$id'" >&2; return 1; }
  if ! flock -n "$lockfd"; then
    exec {lockfd}>&-
    if [ "$trigger" = manual ]; then
      echo "conveyor: automation '$id' is already running" >&2
      return 1
    fi
    return 0
  fi
  # Re-read definition under lock in case it was paused or deleted while waiting.
  if [ ! -f "$def_path" ]; then
    exec {lockfd}>&-
    return 0
  fi
  def=$(jq -c . "$def_path" 2>/dev/null) || { exec {lockfd}>&-; return 1; }
  if [ "$trigger" = scheduled ]; then
    [ "$(jq -r '.enabled' <<<"$def")" = true ] || { exec {lockfd}>&-; return 0; }
    if [ -z "$period_key" ]; then
      IFS=$'\t' read -r _ period_key _ < <(auto_due_period "$def") || { exec {lockfd}>&-; return 1; }
    fi
    state_path=$(auto_state_path "$id")
    [ ! -f "$state_path" ] || last_period=$(jq -r '.lastPeriod // "" | strings' "$state_path" 2>/dev/null) || last_period=''
    if [ -n "$last_period" ] && [[ ! "$period_key" > "$last_period" ]]; then
      exec {lockfd}>&-
      return 0
    fi
  fi
  if blocked=$(auto_blocked_reason "$id" "$def"); then
    exec {lockfd}>&-
    if [ "$trigger" = manual ]; then
      echo "conveyor: automation '$id' blocked: $blocked" >&2
      return 1
    fi
    return 0
  fi

  local name cli model effort gate_cmd gate_to action prompt rid started t0 wt='' tmp='' sha=''
  local grc=0 gate_timed=false gate_bytes=0 gate_trunc=false gate_capped='' gate_err=''
  local model_calls=0 usd_val=null spend_known=false usd_str='$0.00' status='' arc=0 err_msg=''
  local plan_ready=false plan_brief='' issue_num='' issue_action='' findings=''
  local rdir rjson rmd
  name=$(jq -r '.name' <<<"$def")
  cli=$(jq -r '.cli' <<<"$def")
  model=$(jq -r '.model // ""' <<<"$def")
  effort=$(jq -r '.effort // ""' <<<"$def")
  gate_cmd=$(jq -r '.gateCmd' <<<"$def")
  gate_to=$(jq -r '.gateTimeoutSec // 60' <<<"$def")
  action=$(jq -r '.action // "plan"' <<<"$def")
  prompt=$(jq -r '.prompt' <<<"$def")
  started=$(clock)
  t0=$SECONDS
  rid="r$(jq -rn '(($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | strftime("%Y%m%dT%H%M%SZ")')-$BASHPID-$RANDOM"
  rdir=$(auto_runs_dir "$id")
  rjson=$rdir/$rid.json
  rmd=$rdir/$rid.md

  auto_cleanup() {
    [ -z "$wt" ] || { git -C "$MAIN" worktree remove --force "$wt" >/dev/null 2>&1 || rm -rf "$wt"; }
    [ -z "$tmp" ] || rm -rf "$tmp"
  }
  trap 'auto_cleanup' RETURN
  tmp=$(mktemp -d) || { echo "conveyor: automation '$id' could not create temp dir" >&2; exec {lockfd}>&-; return 1; }
  wt=$tmp/wt
  if ! git -C "$MAIN" worktree add -q --detach "$wt" HEAD >/dev/null 2>&1; then
    echo "conveyor: automation '$id' could not create detached worktree" >&2
    exec {lockfd}>&-
    return 1
  fi
  sha=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || sha=''

  (cd "$wt" && exec timeout --kill-after=10 "$gate_to" bash -c "$gate_cmd" >"$tmp/gate.out" 2>"$tmp/gate.err" 8>&- 9>&- </dev/null) || grc=$?
  gate_bytes=$(wc -c < "$tmp/gate.out" | tr -d '[:space:]')
  [[ $gate_bytes =~ ^[0-9]+$ ]] || gate_bytes=0
  gate_err=$(head -c "$AUTOMATION_ERR_MAX_BYTES" "$tmp/gate.err" | tr -d '\000')
  if [ "$grc" = 124 ] || [ "$grc" = 137 ]; then
    gate_timed=true
  fi

  if [ "$grc" = 1 ]; then
    status=skipped
    spend_known=true
    usd_val=0
    usd_str='$0.00'
    auto_write_report "$rmd" "$name" "$id" "$rid" "$status" "$sha" "$started" "$((SECONDS - t0))" "$usd_str" "$action" "" "" || :
  elif [ "$grc" != 0 ]; then
    status=gate-failed
    spend_known=true
    usd_val=0
    usd_str='$0.00'
    if [ "$gate_timed" = true ]; then
      err_msg="gate timed out after ${gate_to}s"
    else
      err_msg="gate exited $grc${gate_err:+: $gate_err}"
    fi
    auto_write_report "$rmd" "$name" "$id" "$rid" "$status" "$sha" "$started" "$((SECONDS - t0))" "$usd_str" "$action" "" "" || :
  else
    gate_capped=$(head -c "$AUTOMATION_GATE_MAX_BYTES" "$tmp/gate.out" | tr -d '\000')
    if [ "$gate_bytes" -gt "$AUTOMATION_GATE_MAX_BYTES" ]; then
      gate_trunc=true
      gate_capped+=$'\n'"...[truncated to $AUTOMATION_GATE_MAX_BYTES bytes, original $gate_bytes bytes]..."
    fi
    local gf
    gf=$(auto_fence "$gate_capped") || { exec {lockfd}>&-; return 1; }
    {
      printf '%s\n\n' "$prompt"
      printf '## Context\n- Automation: %s (%s)\n- Investigated SHA: %s\n\n' "$name" "$id" "$sha"
      printf '## Gate evidence\n%stext\n%s\n%s\n' "$gf" "$gate_capped" "$gf"
    } > "$tmp/prompt.md"

    local spend_file=$ST/research-spend.jsonl spend_off=0 ask_args=(--cli "$cli")
    [ -z "$model" ] || ask_args+=(--model "$model")
    [ -z "$effort" ] || ask_args+=(--effort "$effort")
    if [ -f "$spend_file" ]; then
      spend_off=$(wc -c < "$spend_file" | tr -d '[:space:]')
      [[ $spend_off =~ ^[0-9]+$ ]] || spend_off=0
    fi
    model_calls=1
    (cd "$wt" && CONVEYOR_MAIN=$MAIN CONVEYOR_STATE_DIR=$ST bash "$HERE/conveyor.sh" lane ask "${ask_args[@]}" <"$tmp/prompt.md" >"$tmp/ask.out" 2>"$tmp/ask.err" 8>&- 9>&-) || arc=$?
    IFS=$'\t' read -r usd_val spend_known < <(auto_read_ask_spend "$spend_file" "$spend_off" "$cli")
    if [ "$spend_known" = true ] && [ "$usd_val" != null ]; then
      usd_str=$(jq -nr --argjson u "$usd_val" '"\u0024" + (($u * 100 | round) / 100 | tostring)')
    else
      usd_str='unknown'
    fi
    if [ "$arc" != 0 ]; then
      status=failed
      err_msg=$(head -c "$AUTOMATION_ERR_MAX_BYTES" "$tmp/ask.err" | tr -d '\000')
      [ -n "$err_msg" ] || err_msg="lane ask exited $arc"
      auto_write_report "$rmd" "$name" "$id" "$rid" "$status" "$sha" "$started" "$((SECONDS - t0))" "$usd_str" "$action" "$gate_capped" "" || :
    else
      findings=$(tr -d '\000' < "$tmp/ask.out")
      if [[ $findings =~ [^[:space:]] ]]; then
        status=findings
      else
        status=clean
      fi
      auto_write_report "$rmd" "$name" "$id" "$rid" "$status" "$sha" "$started" "$((SECONDS - t0))" "$usd_str" "$action" "$gate_capped" "$findings" || {
        exec {lockfd}>&-
        return 1
      }
      if [ "$status" = findings ]; then
        if [ "$action" = plan ]; then
          plan_ready=true
          plan_brief=$rmd
        elif [ "$action" = held-issue ]; then
          local filed_out
          if filed_out=$(auto_file_held_issue "$id" "$name" "$rid" "$sha" "$rmd"); then
            IFS=$'\t' read -r issue_num issue_action <<<"$filed_out"
          else
            status=failed
            err_msg="could not file or hold automation issue"
          fi
        fi
      fi
    fi
  fi

  local dur=$((SECONDS - t0)) finished rec save_period=''
  finished=$(clock)
  [ "$trigger" != scheduled ] || save_period=$period_key
  rec=$(jq -cn \
    --arg id "$rid" --arg aid "$id" --arg name "$name" --arg trigger "$trigger" \
    --arg period "$period_key" --arg status "$status" --argjson grc "$grc" \
    --argjson gtimed "$gate_timed" --argjson gtrunc "$gate_trunc" --argjson gbytes "$gate_bytes" \
    --arg gerr "$gate_err" --argjson mcalls "$model_calls" --argjson usd "$usd_val" \
    --argjson sknown "$spend_known" --argjson dur "$dur" --arg sha "$sha" \
    --arg action "$action" --arg rpath "$rmd" --argjson pready "$plan_ready" \
    --arg pbrief "$plan_brief" --arg inum "$issue_num" --arg iact "$issue_action" \
    --arg err "$err_msg" --arg started "$started" --arg finished "$finished" '
    {
      id: $id,
      automationId: $aid,
      name: $name,
      trigger: $trigger,
      periodKey: (if $period == "" then null else $period end),
      status: $status,
      gateExit: $grc,
      gateTimedOut: $gtimed,
      gateTruncated: $gtrunc,
      gateBytes: $gbytes,
      gateStderr: (if $gerr == "" then null else $gerr end),
      modelCalls: $mcalls,
      usd: $usd,
      spendKnown: $sknown,
      durationSec: $dur,
      sha: (if $sha == "" then null else $sha end),
      action: $action,
      reportPath: $rpath,
      planReady: $pready,
      planBriefPath: (if $pbrief == "" then null else $pbrief end),
      issue: (if $inum == "" then null else ($inum | tonumber) end),
      issueAction: (if $iact == "" then null else $iact end),
      error: (if $err == "" then null else $err end),
      startedAt: $started,
      finishedAt: $finished
    }') || { exec {lockfd}>&-; return 1; }
  p_write_atomic "$rjson" "automation run record" "$rec" || { exec {lockfd}>&-; return 1; }
  auto_save_state "$id" "$save_period" "$rid" "$status" "$finished" "$issue_num" || { exec {lockfd}>&-; return 1; }
  trap - RETURN
  auto_cleanup
  exec {lockfd}>&-
  printf '%s\n' "$rec"
  [ "$status" != failed ] || [ "$trigger" = scheduled ]
}

# Scan enabled automations and run any whose current period key is due and not yet executed.
automationsturn() {
  local root
  root=$(auto_root)
  [ -d "$root" ] || return 0
  local d def id enabled due period sf last_period
  for d in "$root"/*; do
    [ -d "$d" ] && [ -f "$d/definition.json" ] || continue
    def=$(jq -c . "$d/definition.json" 2>/dev/null) || continue
    id=$(jq -r '.id // "" | strings' <<<"$def")
    [[ $id =~ $AUTOMATION_ID_RE ]] || continue
    enabled=$(jq -r '.enabled // false' <<<"$def")
    [ "$enabled" = true ] || continue
    IFS=$'\t' read -r due period _ < <(auto_due_period "$def" 2>/dev/null) || {
      echo "conveyor: automation '$id' schedule could not be evaluated" >&2
      continue
    }
    [ "$due" = true ] || continue
    sf=$(auto_state_path "$id")
    last_period=''
    [ ! -f "$sf" ] || last_period=$(jq -r '.lastPeriod // "" | strings' "$sf" 2>/dev/null) || last_period=''
    [ -z "$last_period" ] || [[ "$period" > "$last_period" ]] || continue
    auto_execute "$id" scheduled "$period" >/dev/null || \
      echo "conveyor: scheduled automation '$id' failed" >&2
  done
}

auto_list_json() {
  local root
  root=$(auto_root)
  if [ ! -d "$root" ]; then
    printf '[]\n'
    return 0
  fi
  local d items=() def id sf st
  for d in "$root"/*; do
    [ -d "$d" ] && [ -f "$d/definition.json" ] || continue
    def=$(jq -c . "$d/definition.json" 2>/dev/null) || continue
    id=$(jq -r '.id // "" | strings' <<<"$def")
    sf=$(auto_state_path "$id")
    st='null'
    [ ! -f "$sf" ] || st=$(jq -c 'objects' "$sf" 2>/dev/null) || st='null'
    items+=("$(jq -cn --argjson d "$def" --argjson s "$st" '$d + {state: $s}')")
  done
  if [ "${#items[@]}" -eq 0 ]; then
    printf '[]\n'
  else
    printf '%s\n' "${items[@]}" | jq -cs 'sort_by(.id)'
  fi
}

auto_history_json() { # [id]
  local target=${1:-} files=() f root
  root=$(auto_root)
  if [ -n "$target" ]; then
    auto_id_ok "$target" || return 2
    [ -d "$(auto_dir "$target")" ] || { echo "conveyor: automation '$target' not found" >&2; return 1; }
    for f in "$(auto_runs_dir "$target")"/*.json; do
      [ -f "$f" ] && files+=("$f")
    done
  elif [ -d "$root" ]; then
    for f in "$root"/*/runs/*.json; do
      [ -f "$f" ] && files+=("$f")
    done
  fi
  if [ "${#files[@]}" -eq 0 ]; then
    printf '[]\n'
  else
    jq -cs 'sort_by(.startedAt, .id) | reverse' "${files[@]}"
  fi
}

auto_set_enabled() { # <id> <true|false>
  local id=$1 enabled=$2 dp def updated
  auto_id_ok "$id" || return 2
  dp=$(auto_def_path "$id")
  [ -f "$dp" ] || { echo "conveyor: automation '$id' not found" >&2; return 1; }
  def=$(jq -c . "$dp" 2>/dev/null) || { echo "conveyor: automation '$id' definition is unreadable" >&2; return 1; }
  updated=$(jq -c --argjson e "$enabled" '.enabled = $e' <<<"$def") || return 1
  p_write_atomic "$dp" "automation definition" "$updated" || return 1
  printf '%s\n' "$updated"
}

auto_delete() { # <id>
  local id=$1 dir lockfd
  auto_id_ok "$id" || return 2
  dir=$(auto_dir "$id")
  [ -d "$dir" ] || { echo "conveyor: automation '$id' not found" >&2; return 1; }
  { exec {lockfd}>>"$(auto_lock_path "$id")"; } 2>/dev/null || return 1
  if ! flock -n "$lockfd"; then
    exec {lockfd}>&-
    echo "conveyor: automation '$id' is running; wait for it to finish before deleting" >&2
    return 1
  fi
  rm -rf "$dir"
  exec {lockfd}>&-
}
