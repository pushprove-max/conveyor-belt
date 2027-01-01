# SPDX-License-Identifier: Apache-2.0
# Background job runner for `conveyor.sh project add|create|status|retry` (sourced by commands/project.sh before
# lib/paths.sh and lib/records.sh). Follows selfupdateapply.sh's lock, private job file, atomic state write,
# and detached worker pattern; uses systemd-run --user --scope on Linux with a user service manager (via
# dashboard_term_service.sh) and p_execsid elsewhere.

PA_HOST=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json
PA_MACH=${PA_HOST%/*}/machine
PA_VERSIONS=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions
PA_DIR=$PA_MACH/project-jobs
PA_LOCK=$PA_MACH/project-add.lock
PA_START_LOCK=$PA_MACH/project-add.start.lock
PA_ACTIVE=$PA_MACH/project-add.active
PA_ID_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$'

_pa_init_commits() {
  local vat up
  PA_OWN='' PA_RAN=''
  vat=$(cd "$PA_VERSIONS" 2>/dev/null && pwd -P) || vat=''
  up=${HERE%/*}
  [ -z "$vat" ] || [ "$vat" != "${up%/*}" ] || [ -z "${up%/*}" ] || PA_OWN=${up##*/}
  PA_RAN=$PA_OWN
  if [ -z "$PA_OWN" ]; then
    if [ -n "${CONVEYOR_HERE_DIR:-}" ] && [ "$HERE" = "$CONVEYOR_HERE_DIR" ]; then
      PA_RAN=${CONVEYOR_HERE_HEAD:-}
    else
      PA_RAN=$(git -C "$HERE" rev-parse -q --verify HEAD 2>/dev/null) || PA_RAN=''
    fi
  fi
}

_pa_now_utc() {
  jq -nr 'now | floor | todate'
}

_pa_state_path() { printf '%s/%s.state.json\n' "$PA_DIR" "$1"; }
_pa_job_path() { printf '%s/%s.job.json\n' "$PA_DIR" "$1"; }
_pa_log_path() { printf '%s/%s.log\n' "$PA_DIR" "$1"; }
_pa_clone_marker_path() { printf '%s/%s.clone-dir\n' "$PA_DIR" "$1"; }

_pa_valid_id() { # <job_id>
  [[ ${1:-} =~ $PA_ID_RE ]] || { echo "conveyor: project: invalid job id '${1:-}'" >&2; return 2; }
}

_pa_write_private() { # <dst> <text>
  local dst=$1 text=$2 tmp=''
  mkdir -p "$PA_DIR" && chmod 700 "$PA_DIR" || return 1
  tmp=$(mktemp "$dst.XXXXXX") || return 1
  if chmod 600 "$tmp" && printf '%s\n' "$text" > "$tmp" && mv -f "$tmp" "$dst"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_pa_state_write() { # <job_id> <json>
  _pa_write_private "$(_pa_state_path "$1")" "$2"
}

_pa_state_step() { # <job_id> <step_name> <state> <last_line> <reason> [job_state] [completed:0|1] [extra_json]
  local id=$1 sname=$2 sst=$3 last=$4 reason=$5 jst=${6:-} comp=${7:-0} extra=${8:-'{}'} dst cur now next
  dst=$(_pa_state_path "$id")
  cur=$(<"$dst") || return 1
  now=$(_pa_now_utc)
  last=$(_pa_redact "$last")
  reason=$(_pa_redact "$reason")
  # The two texts go in as files: a line that names many commits can be longer than one argument may be.
  next=$(jq -c \
    --arg sn "$sname" --arg ss "$sst" --rawfile ll <(printf '%s' "$last") --rawfile rs <(printf '%s' "$reason") \
    --arg js "$jst" --arg ua "$now" --argjson comp "$comp" --argjson ex "$extra" '
    .updatedAt = $ua
    | (if $js != "" then .state = $js else . end)
    | (if $comp == 1 then .completedAt = $ua else . end)
    | .steps |= map(if .name == $sn then
        ({name: .name, state: $ss, lastLine: $ll, reason: (if $rs != "" then $rs else null end)} + $ex)
      else . end)
  ' <<<"$cur") || return 1
  _pa_state_write "$id" "$next"
}

# jq for _pa_step_meta(). agentline: a line of agentfiles() (lib/setup.sh), which doctor() prints as "missing:" without
# failing. todo: the lines that leave the project ready but are still to do, for the wizard's last page.
PA_LINES_JQ='
  def agentline: test("^missing: (CLAUDE|AGENTS)\\.md at the root of .*, the project\u0027s instructions for ");
  def withfix: index("; fix: ") as $i | if $i != null then {issue: .[:$i], fix: .[($i + 7):]} else {issue: ., fix: ""} end;
  def todo: [.[] | select(test("^(conveyor: )?(warning|note): ") or agentline)
    | capture("^(conveyor: )?(?<kind>missing|warning|note): (?<text>.*)$") | {kind} + (.text | withfix)];
  # A line of setup() whose cause doctor() checks too, so doctor says it while it holds: agentfiles(), termdoctor(),
  # eslint_state_note(), the commit-graph of gitspeed(), and the terminal policy and tmux of termservice_ensure(). Only
  # doctor says it, as a retry runs doctor and not setup. Each other line stays: doctor looks for a live conveyor-term
  # socket and not for its service, so it never says that the service was not installed.
  def rechecked: .kind == "missing" or (.issue | test("^no \\.conveyor/card-rules\\.md and ruleFiles is empty"
    + "|^conveyor-term was not installed because (terminal policy file .* is invalid|tmux )"
    + "|^tmux-256color terminfo is missing|does not leave out conveyor/state/\\*\\*"
    + "|^git could not write (core\\.commitGraph|the commit-graph) "));
'

_pa_step_meta() { # <step_name> <out_file> -> JSON patch for step
  local step=$1 f=$2 text=''
  [ -s "$f" ] || { printf '{}\n'; return 0; }
  case $step in
    doctor)
      text=$(_pa_redact "$(<"$f")")
      jq -Rsc "$PA_LINES_JQ"'split("\n") | map(sub("\r$"; "")) | {
        faults: [.[] | select(startswith("missing: ") and (agentline | not)) | ltrimstr("missing: ") | withfix],
        todo: todo,
        buildReadiness: ([.[] | select(startswith("build readiness: ")) | ltrimstr("build readiness: ")] | last // null),
        heldCount: ([.[] | capture("^ok: (?<n>[0-9]+) open issues? held;") | (.n | tonumber)] | last // null)
      }' <<<"$text" ;;
    setup)
      text=$(_pa_redact "$(<"$f")")
      jq -Rsc "$PA_LINES_JQ"'split("\n") | map(sub("\r$"; ""))
        | ([.[] | capture("; (?<n>[0-9]+) open issues? held;") | (.n | tonumber)] | last // null) as $h
        | {todo: (todo | map(select(rechecked | not)))}
        + if $h != null then {heldCount: $h} else {} end' <<<"$text" ;;
    skeleton)
      jq -Rsc '[split("\n")[] | capture("^open issues held: (?<n>[0-9]+)$") | {heldCount: (.n | tonumber)}] | last // {}' "$f" ;;
    *) printf '{}\n' ;;
  esac
}

_pa_backfill_tracker() { # <job_id> <spec_json>
  local id=$1 spec=$2 dir tr dst cur next
  dir=$(jq -r '.targetDir' <<<"$spec")
  tr=$(jq -c '.tracker // empty' "$dir/.conveyor/project.json" 2>/dev/null) || return 0
  [ -n "$tr" ] || return 0
  dst=$(_pa_state_path "$id")
  cur=$(<"$dst") || return 0
  next=$(jq -c --argjson tr "$tr" 'if .tracker == null then .tracker = $tr else . end' <<<"$cur") || return 0
  [ "$next" = "$cur" ] || _pa_state_write "$id" "$next" || :
}

_pa_redact() { # <text>: masks the job's token, and writes the home folder as ~
  local s=${1:-} h=${HOME:-} o='' p
  # What stands before and after a path in a text. A name can hold any other character (/srv/example+work, /mnt/srv/example).
  local before='([[:space:]"'\''`([{<=:,;]|://)$' after='^(/|[]"'\''`)}>,;:.!?]*([[:space:]]|$))'
  if [ -n "${PA_TOKEN:-}" ]; then
    s=${s//"$PA_TOKEN"/[redacted]}
  fi
  h=${h%/}
  # Only the home folder's own path is written as ~: a part of another path stays as it is, or its commands would break.
  while [ -n "$h" ] && [[ $s == *"$h"* ]]; do
    p=${s%%"$h"*} s=${s#*"$h"}
    if [[ -z $o$p || $p =~ $before ]] && [[ $s =~ $after ]]; then o+=$p'~'; else o+=$p$h; fi
  done
  printf '%s' "$o$s"
}

_pa_log_append() { # <log_file> <text>
  local log=$1 text
  [ -n "${2:-}" ] || return 0
  text=$(_pa_redact "$2")
  printf '%s\n' "$text" >> "$log" 2>/dev/null || :
}

_pa_read_token_stdin() {
  local t=''
  IFS= read -r -d '' t || :
  if [[ $t == *$'\r\n' ]]; then t=${t%$'\r\n'}
  elif [[ $t == *$'\n' ]]; then t=${t%$'\n'}; fi
  PA_TOKEN=$t
}

_pa_last_line() { # <file>
  local line=''
  [ -s "$1" ] || { printf '\n'; return 0; }
  line=$(awk 'NF { l = $0 } END { print l }' "$1")
  _pa_redact "$line"
  printf '\n'
}

_pa_initial_state() { # <job_id> <spec_json>
  local id=$1 spec=$2 now steps
  now=$(_pa_now_utc)
  steps=$(jq -c '
    if .kind == "create" then [
      {name: "check", state: "waiting", lastLine: "", reason: null},
      {name: "mkdir", state: "waiting", lastLine: "", reason: null},
      {name: "copy", state: "waiting", lastLine: "", reason: null},
      {name: "first-commit", state: "waiting", lastLine: "", reason: null},
      {name: "repository", state: "waiting", lastLine: "", reason: null},
      {name: "push", state: "waiting", lastLine: "", reason: null},
      (if .authRef != null then {name: "credential", state: "waiting", lastLine: "", reason: null} else empty end),
      {name: "setup", state: "waiting", lastLine: "", reason: null},
      (if .preset != null then {name: "preset", state: "waiting", lastLine: "", reason: null} else empty end),
      {name: "commit", state: "waiting", lastLine: "", reason: null},
      {name: "doctor", state: "waiting", lastLine: "", reason: null},
      (if .starter == "empty" then {name: "skeleton", state: "waiting", lastLine: "", reason: null} else empty end)
    ] else [
      {name: "check", state: "waiting", lastLine: "", reason: null},
      (if .kind == "url" then {name: "clone", state: "waiting", lastLine: "", reason: null} else empty end),
      {name: "credential", state: "waiting", lastLine: "", reason: null},
      {name: "setup", state: "waiting", lastLine: "", reason: null},
      (if .preset != null then {name: "preset", state: "waiting", lastLine: "", reason: null} else empty end),
      {name: "commit", state: "waiting", lastLine: "", reason: null},
      {name: "doctor", state: "waiting", lastLine: "", reason: null}
    ] end
  ' <<<"$spec") || return 1
  jq -cn \
    --arg id "$id" --arg sa "$now" --argjson sp "$spec" --argjson st "$steps" '
    {
      id: $id,
      source: $sp.safeSource,
      repository: $sp.repository,
      kind: $sp.kind,
      name: $sp.name,
      targetDir: $sp.targetDir,
      tracker: ($sp.tracker // (if $sp.kind == "create" and $sp.home == "local" then {type: "local", storage: "state", forge: "none"} else null end)),
      state: "running",
      workerPid: null,
      workerStarted: null,
      startedAt: $sa,
      updatedAt: $sa,
      completedAt: null,
      steps: $st
    }'
}

_pa_use_systemd() {
  local svc=${HERE%/*}/.claude/scripts/dashboard_term_service.sh
  [ -f "$svc" ] && command -v systemd-run >/dev/null 2>&1 || return 1
  # shellcheck source=/dev/null # resolved relative to $HERE at runtime
  (set --; . "$svc" && [ "$(term_host_os)" = Linux ] && term_systemd_ok) >/dev/null 2>&1
}

_pa_launch_worker() { # <job_id> <ack_fifo> <has_tok:0|1>
  local id=$1 ack=$2 has_tok=$3
  local -a cmd=("$BASH" "$HERE/conveyor.sh" project _worker "$id" "$ack" "$has_tok")
  if _pa_use_systemd; then
    systemd-run --user --scope --quiet --collect \
      --description="Conveyor project add worker" \
      -- setsid -w "${cmd[@]}"
    return $?
  fi
  p_execsid "${cmd[@]}"
}

_pa_ack_write() { # <ack_fifo> <msg>
  local ack=${1:-} msg=$2
  [ -n "$ack" ] && [ -p "$ack" ] || return 0
  printf '%s\n' "$msg" > "$ack" 2>/dev/null || :
}

_pa_spawn_worker() { # <job_id> <has_tok:0|1> [start_lock_fd]
  local id=$1 has_tok=$2 sfd=${3:-} log ack afd='' ack_line=''
  log=$(_pa_log_path "$id")
  ack=$PA_DIR/$id.ack
  rm -f "$ack"
  mkfifo -m 600 "$ack" || return 1
  (umask 077 && touch "$log") || { rm -f "$ack"; return 1; }
  exec {afd}<>"$ack" || { rm -f "$ack"; return 1; }
  if [ "$has_tok" = 1 ]; then
    (
      exec >>"$log" 2>&1 8>&-
      [ -z "${LOGFD:-}" ] || eval "exec ${LOGFD}>&-"
      [ -z "$sfd" ] || eval "exec ${sfd}>&-"
      { exec 8>&- {afd}>&-; printf '%s' "$PA_TOKEN"; } | {
        _pa_launch_worker "$id" "$ack" 1 {afd}>&- || eval "printf 'fail\\n' >&${afd}" 2>/dev/null || :
      }
    ) &
    disown $! 2>/dev/null || :
  else
    (
      exec </dev/null >>"$log" 2>&1 8>&-
      [ -z "${LOGFD:-}" ] || eval "exec ${LOGFD}>&-"
      [ -z "$sfd" ] || eval "exec ${sfd}>&-"
      _pa_launch_worker "$id" "$ack" 0 {afd}>&- || eval "printf 'fail\\n' >&${afd}" 2>/dev/null || :
    ) &
    disown $! 2>/dev/null || :
  fi
  IFS= read -r -t 10 ack_line <&"$afd" || ack_line=''
  exec {afd}>&-
  rm -f "$ack"
  if [ "$ack_line" != ok ]; then
    echo "conveyor: project: worker failed to start for job $id${ack_line:+ ($ack_line)}" >&2
    [ ! -s "$log" ] || tail -n 5 "$log" >&2
    return 1
  fi
}

_pa_running_job_msg() {
  local run_id=''
  [ ! -r "$PA_ACTIVE" ] || IFS= read -r run_id < "$PA_ACTIVE" || :
  if [ -n "$run_id" ]; then
    echo "conveyor: project job $run_id is already running" >&2
  else
    echo "conveyor: another project job is already running ($PA_LOCK)" >&2
  fi
}

# Runs <function> <lock fd> <args...> under the lock that starts a worker, with no job running. Returns its exit code.
_pa_with_start_lock() { # <function> [args...]
  local fn=$1 sfd rc=0
  shift
  mkdir -p "$PA_DIR" && chmod 700 "$PA_DIR" || return 1
  exec {sfd}>>"$PA_START_LOCK" || return 1
  if ! flock -w 15 "$sfd"; then
    echo "conveyor: project: could not lock $PA_START_LOCK" >&2
    rc=1
  elif ! ( flock -n 9 ) 9>>"$PA_LOCK"; then
    _pa_running_job_msg
    rc=1
  else
    "$fn" "$sfd" "$@" || rc=$?
  fi
  exec {sfd}>&-
  return "$rc"
}

_pa_claim_and_spawn() { # <start_lock_fd> <job_id> <has_tok:0|1> <next_state_json> [prev_state_json], under the start lock
  local sfd=$1 id=$2 has_tok=$3 next_st=$4 prev_st=${5:-}
  _pa_state_write "$id" "$next_st" || return 1
  printf '%s\n' "$id" > "$PA_ACTIVE.new" && chmod 600 "$PA_ACTIVE.new" && mv -f "$PA_ACTIVE.new" "$PA_ACTIVE" || {
    rm -f "$PA_ACTIVE.new"
    [ -z "$prev_st" ] || _pa_state_write "$id" "$prev_st" || :
    return 1
  }
  if ! _pa_spawn_worker "$id" "$has_tok" "$sfd"; then
    [ "$(cat "$PA_ACTIVE" 2>/dev/null || :)" != "$id" ] || rm -f "$PA_ACTIVE"
    [ -z "$prev_st" ] || _pa_state_write "$id" "$prev_st" || :
    return 1
  fi
}

_pa_check_host_name() { # <name> <target_dir>
  local name=$1 dir=$2 main taken=''
  [ -e "$PA_HOST" ] || return 0
  jq -e 'type == "object" and (.records == null or (.records | type == "array"))' "$PA_HOST" >/dev/null 2>&1 \
    || { echo "the host file $PA_HOST cannot be read as an object with a records list"; return 1; }
  while IFS= read -r -d '' main; do
    if [[ $main == "$dir" || $main -ef $dir ]]; then
      echo "this project is on the Board already"
      return 1
    fi
  done < <(jq -j '.records[]? | objects | .main | strings | . + "\u0000"' "$PA_HOST")
  taken=$(jq -r --arg n "$name" '
    .records // [] | .[] | objects | select(.repo == $n) | .repo
  ' "$PA_HOST" | head -n 1)
  [ -z "$taken" ] || { echo "record name '$taken' is already taken in $PA_HOST"; return 1; }
}

_pa_check_tracker() { # <spec_json> <target_dir> <kind> [planned_remote_url]
  local spec=$1 dir=$2 kind=$3 planned_url=${4:-} cjson='' auth_json='null' remote_url='' tmp='' out='' rc=0 run_dir='' detail=''
  local home='' t_type='' t_repo='' t_host='' p_host='' p_repo='' rest='' auth_only=false
  local -a cargs=()
  cjson=$(jq -c '.checkTracker // empty' <<<"$spec")
  if [ -z "$cjson" ]; then
    # For a URL with no explicit tracker, check after clone when the repo's pack can be read.
    [ "$kind" != url ] || return 0
    if [ -f "$dir/.conveyor/project.json" ]; then
      cjson=$(jq -c '.tracker // empty' "$dir/.conveyor/project.json" 2>/dev/null || :)
    fi
  fi
  home=$(jq -r '.home // ""' <<<"$spec")
  if [ "$kind" = create ] && [ "$home" = github ]; then
    [ -n "$cjson" ] || return 0
    IFS=$'\037' read -r t_type t_repo t_host < <(
      jq -r '[.type // "", .repo // "", .host // ""] | join("\u001f")' <<<"$cjson"
    )
    rest=${planned_url#https://}
    rest=${rest%.git}
    p_host=${rest%%/*}
    p_repo=${rest#*/}
    # The planned GitHub repo does not exist yet during check: validate auth/authRef without reading the repo.
    if [ "$t_type" = github ] \
      && { [ -z "$t_host" ] || [ "${t_host,,}" = "${p_host,,}" ]; } \
      && { [ -z "$t_repo" ] || [ "${t_repo,,}" = "${p_repo,,}" ]; }; then
      auth_only=true
    fi
  fi
  if [ -z "$cjson" ]; then
    if [ "$kind" = create ] && [ "$home" = local ]; then
      return 0
    fi
    if [ -d "$dir" ] && _origin_is_local_dir "$dir"; then
      return 0
    fi
    cjson='{"type":"github"}'
  fi
  if { [ "$kind" = url ] || [ "$kind" = create ]; } && [ "$(jq -r '.type // ""' <<<"$cjson")" = local ]; then
    return 0
  fi
  auth_json=$(jq -c '.authRef // null' <<<"$spec")
  if [ "$kind" = url ] || { [ "$kind" = create ] && [ "$home" = url ]; }; then
    remote_url=$(jq -r '.source // ""' <<<"$spec")
  elif [ "$kind" = create ] && [ "$home" = github ]; then
    remote_url=$planned_url
  fi
  tmp=$(mktemp "$PA_DIR/tracker-check.XXXXXX") || { echo "could not create temporary tracker config"; return 1; }
  chmod 600 "$tmp" && jq -cn --argjson t "$cjson" --argjson a "$auth_json" --arg ru "$remote_url" --argjson ao "$auth_only" \
    '{tracker: $t, authRef: $a} + (if $ru != "" then {remoteUrl: $ru} else {} end) + (if $ao then {authOnly: true} else {} end)' > "$tmp" \
    || { rm -f "$tmp"; echo "could not write temporary tracker config"; return 1; }
  if [ "$kind" = folder ] && [ -d "$dir" ]; then run_dir=$dir; else run_dir=$PA_DIR; fi
  cargs=(_check-tracker --spec "$tmp")
  if [ -n "${PA_TOKEN:-}" ]; then
    cargs+=(--has-token)
    out=$(cd "$run_dir" && unset CONVEYOR_MAIN && printf '%s\n' "$PA_TOKEN" | pymod_run project pylib.project "${cargs[@]}" 2>&1) || rc=$?
  else
    out=$(cd "$run_dir" && unset CONVEYOR_MAIN && pymod_run project pylib.project "${cargs[@]}" 2>&1) || rc=$?
  fi
  rm -f "$tmp"
  if [ "$rc" != 0 ] || ! jq -e '.ok == true' <<<"$out" >/dev/null 2>&1; then
    detail=$(jq -r '[.checks[]? | select(.ok == false) | "\(.name): \(.detail)"] | join("; ")' <<<"$out" 2>/dev/null || :)
    [ -n "$detail" ] || detail=$(_pa_redact "${out##*$'\n'}")
    [ -n "$detail" ] || detail="tracker could not be reached"
    echo "tracker could not be reached: $(_pa_redact "$detail")"
    return 1
  fi
}

_pa_step_check() { # <spec_json>
  local spec=$1 kind source dir name root gn ge msg='' home='' starter='' starter_kind='' safe_starter='' repo_dir='' gh_url=''
  IFS=$'\037' read -r kind source dir name < <(
    jq -r '[.kind, .source, .targetDir, .name] | join("\u001f")' <<<"$spec"
  )
  _pa_check_host_name "$name" "$dir" || return 1
  if [ "$kind" = create ]; then
    IFS=$'\037' read -r home starter starter_kind safe_starter repo_dir < <(
      jq -r '[.home // "", .starter // "", .starterKind // "", .safeStarter // "", .repoDir // ""] | join("\u001f")' <<<"$spec"
    )
    [ "$home" = local ] || [ "$home" = url ] || [ "$home" = github ] || { echo "unsupported home '$home'"; return 1; }
    case $starter_kind in
      builtin) _pa_check_builtin_starter "$starter" || return 1 ;;
      url) _pa_check_template_remote "$starter" "$safe_starter" || return 1 ;;
      *) echo "unsupported starterKind '$starter_kind'"; return 1 ;;
    esac
    _pa_check_empty_dir "$dir" || return 1
    if [ "$home" = local ]; then
      [ ! -e "$repo_dir" ] || { echo "repository $repo_dir already exists"; return 1; }
    elif [ "$home" = github ]; then
      gh_url=$(_pa_check_github_home "$spec" "$name") || { echo "$gh_url"; return 1; }
    else
      _pa_check_empty_remote "$source" || return 1
    fi
    gn=$(git -C "$PA_DIR" config user.name 2>/dev/null || :)
    ge=$(git -C "$PA_DIR" config user.email 2>/dev/null || :)
  elif [ "$kind" = url ]; then
    _pa_check_empty_dir "$dir" || return 1
    gn=$(git -C "$PA_DIR" config user.name 2>/dev/null || :)
    ge=$(git -C "$PA_DIR" config user.email 2>/dev/null || :)
  else
    [ -d "$source" ] || { echo "folder $source does not exist"; return 1; }
    root=$(git -C "$source" rev-parse --show-toplevel 2>/dev/null) || { echo "not a git repository: $source"; return 1; }
    root=$(p_realpath "$root") || root=$source
    [ "$dir" = "$root" ] || { echo "targetDir $dir does not match repository root $root"; return 1; }
    _pa_verify_reviewed "$root" "$spec" || return 1
    local st_out='' st_err='' st_err_f='' st_rc=0
    st_err_f=$(mktemp "$PA_DIR/git-status.XXXXXX") || { echo "could not read git status of $root"; return 1; }
    st_out=$(git -C "$root" status --porcelain 2>"$st_err_f") || st_rc=$?
    st_err=$(<"$st_err_f")
    rm -f "$st_err_f"
    if [ "$st_rc" != 0 ]; then
      st_err=${st_err//$'\n'/; }
      echo "could not read git status of $root: $(_pa_redact "${st_err:-exit $st_rc}")"
      return 1
    fi
    [ -z "$st_out" ] || { echo "folder $root has uncommitted changes"; return 1; }
    gn=$(git -C "$root" config user.name 2>/dev/null || :)
    ge=$(git -C "$root" config user.email 2>/dev/null || :)
  fi
  [ -n "$gn" ] || { echo "git user.name is not set"; return 1; }
  [ -n "$ge" ] || { echo "git user.email is not set"; return 1; }
  msg=$(_pa_check_machine "$dir" "$spec" 2>&1) || { echo "$msg"; return 1; }
  if [ "$kind" = folder ]; then _pa_check_branch "$dir" || return 1; fi
  msg=$(_pa_check_tracker "$spec" "$dir" "$kind" "$gh_url") || { echo "$msg"; return 1; }
  echo "checks passed"
}

_pa_git_remote() { # <timeout_s or ""> <git args...>
  local tout=$1; shift
  local -a cmd=(git -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always -c protocol.ssh.allow=always "$@")
  [ -z "$tout" ] || cmd=(timeout "$tout" "${cmd[@]}")
  GIT_TERMINAL_PROMPT=0 "${cmd[@]}"
}

_pa_git_clone() { # <source> <dst>
  _pa_git_remote "" clone -- "$1" "$2" 2>&1
}

_pa_clone_marker_write() { # <job_id> <target_dir> <real_dir>
  local js=''
  js=$(jq -cn --arg d "$2" --arg r "$3" '{targetDir: $d, realDir: $r}') || return 1
  _pa_write_private "$(_pa_clone_marker_path "$1")" "$js"
}

_pa_clone_marker_matches() { # <job_id> <target_dir> <real_dir>
  local marker
  marker=$(_pa_clone_marker_path "$1")
  [ -r "$marker" ] || return 1
  jq -e --arg d "$2" --arg r "$3" '
    type == "object" and .targetDir == $d and .realDir == $r
  ' "$marker" >/dev/null 2>&1
}

_pa_check_empty_dir() { # <dir>
  local dir=$1 contents=''
  if [ -L "$dir" ] && [ ! -e "$dir" ]; then
    echo "target folder $dir is a broken symlink"
    return 1
  fi
  if [ -e "$dir" ]; then
    [ -d "$dir" ] || { echo "target folder $dir exists and is not a directory"; return 1; }
    contents=$(ls -A "$dir/" 2>/dev/null) || { echo "could not read target folder $dir"; return 1; }
    [ -z "$contents" ] || { echo "target folder $dir is not empty"; return 1; }
  fi
}

_pa_step_clone() { # <spec_json>
  local spec=$1 source dir parent base tmp='' err='' real=''
  source=$(jq -r '.source' <<<"$spec")
  dir=$(jq -r '.targetDir' <<<"$spec")
  base=${dir##*/}
  parent=${dir%/*}
  [ -n "$parent" ] || parent=/
  [ -n "$base" ] && [ "$base" != "/" ] || { echo "invalid target folder $dir"; return 1; }
  if [ -L "$dir" ] && [ ! -e "$dir" ]; then
    echo "target folder $dir is a broken symlink"
    return 1
  fi
  if [ -e "$dir" ]; then
    [ -d "$dir" ] || { echo "target folder $dir exists and is not a directory"; return 1; }
    real=$(p_realpath "$dir") || { echo "could not resolve target folder $dir"; return 1; }
    # Only the private staging folder belongs to this job. A retry can find new work beside it.
    parent=$real
    base=''
  else
    mkdir -p "$parent" || { echo "could not create parent folder $parent"; return 1; }
  fi
  tmp=$parent/${base:+.$base}.conveyor-clone-$PA_W_ID
  if [ -e "$tmp" ] || [ -L "$tmp" ]; then
    if [ -n "$real" ] && ! _pa_clone_marker_matches "$PA_W_ID" "$dir" "$real"; then
      echo "target folder $dir is not empty"
      return 1
    fi
    rm -rf -- "$tmp" || { echo "could not remove partial clone folder $tmp"; return 1; }
  fi
  if [ -n "$real" ]; then
    _pa_check_empty_dir "$dir" || return 1
    _pa_clone_marker_write "$PA_W_ID" "$dir" "$real" || { echo "could not record clone folder $dir"; return 1; }
  fi
  if ! err=$(_pa_git_clone "$source" "$tmp"); then
    rm -rf -- "$tmp" || echo "could not remove partial clone folder $tmp"
    echo "clone failed: $(_pa_redact "${err//$'\n'/; }")"
    return 1
  fi
  if ! err=$(_pa_verify_reviewed "$tmp" "$spec"); then
    rm -rf -- "$tmp" || echo "could not remove partial clone folder $tmp"
    printf '%s\n' "$err"
    return 1
  fi
  if [ -n "$real" ]; then
    # Keep the chosen directory (possibly a symlink or under a read-only parent).
    (
      shopt -s dotglob
      mv -n -- "$tmp"/* "$real/" && rmdir -- "$tmp"
    ) || { echo "could not move cloned files from $tmp into $dir"; return 1; }
  elif [ -e "$dir" ] || [ -L "$dir" ]; then
    rm -rf -- "$tmp" || :
    echo "target folder $dir already exists"
    return 1
  elif ! mv -- "$tmp" "$dir"; then
    rm -rf -- "$tmp" || :
    echo "could not move cloned folder into $dir"
    return 1
  fi
  echo "cloned into $dir"
}

_pa_saved_token_matches() { # <spec_json>
  local ref type method host org user
  IFS=$'\037' read -r ref type method host org user < <(
    jq -r '.authRef | [.ref, .type, .method, (.host // ""), (.org // ""), (.user // "")] | join("\u001f")' <<<"$1"
  ) || return 1
  [ "$method" = token ] || return 1
  env -u CONVEYOR_MAIN "$BASH" "$HERE/conveyor.sh" tracker auth list --json 2>/dev/null | jq -e \
    --arg ref "$ref" --arg t "$type" --arg h "$host" --arg o "$org" --arg u "$user" '
    any(.[]; .ref == $ref and .type == $t and .method == "token"
      and ($h == "" or (.host // "") == $h)
      and ($o == "" or (.org // "") == $o)
      and ($u == "" or (.user // "") == $u))
  ' >/dev/null 2>&1
}

_pa_step_credential() { # <job_id> <spec_json>
  local id=$1 spec=$2 ref type method host org user envvar state owns next
  local -a args=()
  [ "$(jq -r '.authRef != null' <<<"$spec")" = true ] || { echo "no credential to save"; return 0; }
  IFS=$'\037' read -r ref type method host org user envvar < <(
    jq -r '.authRef | [.ref, .type, .method, (.host // ""), (.org // ""), (.user // ""), (.envVar // "")] | join("\u001f")' <<<"$spec"
  )
  args=(tracker auth set "$ref" --type "$type" --method "$method")
  state=$(_pa_state_path "$id")
  owns=$(jq -r --arg ref "$ref" '.savedAuthRef == $ref' "$state") || return 1
  [ "$owns" = true ] || args+=(--new)
  [ -z "$host" ] || args+=(--host "$host")
  [ -z "$org" ] || args+=(--org "$org")
  [ -z "$user" ] || args+=(--user "$user")
  [ -z "$envvar" ] || args+=(--env-var "$envvar")
  if [ "$method" = token ]; then
    if [ -n "${PA_TOKEN:-}" ]; then
      args+=(--token-stdin)
      printf '%s\n' "$PA_TOKEN" | env -u CONVEYOR_MAIN "$BASH" "$HERE/conveyor.sh" "${args[@]}" || return 1
    elif _pa_saved_token_matches "$spec"; then
      echo "using saved credential for authRef '$ref'"
      return 0
    else
      echo "token is required for authRef '$ref': run project retry with --token-stdin"
      return 1
    fi
  else
    env -u CONVEYOR_MAIN "$BASH" "$HERE/conveyor.sh" "${args[@]}" || return 1
  fi
  if [ "$owns" != true ]; then
    next=$(jq -c --arg ref "$ref" '.savedAuthRef = $ref' "$state") && _pa_state_write "$id" "$next" || {
      echo "Saved login '$ref' but could not record it in job $id" >&2
      return 1
    }
  fi
}

_pa_step_preset() { # <spec_json>
  local dir preset kind='' rc=0
  IFS=$'\037' read -r dir preset kind < <(jq -r '[.targetDir, .preset, .kind // ""] | join("\u001f")' <<<"$spec")
  if [ "$kind" = create ]; then _pa_verify_step_state "$dir" "$spec" head-pack-only || return 1
  else _pa_verify_step_state "$dir" "$spec" || return 1; fi
  (cd "$dir" && CONVEYOR_MAIN=$dir "$BASH" "$HERE/conveyor.sh" preset apply "$preset") || rc=$?
  _pa_save_reviewed_state "$dir" "$spec" || return 1
  return "$rc"
}

_pa_step_commit() { # <spec_json>
  local spec=$1 dir cp kind=''
  IFS=$'\037' read -r dir cp kind < <(jq -r '[.targetDir, (if .commitPack == false then "false" else "true" end), .kind // ""] | join("\u001f")' <<<"$spec")
  if [ "$cp" = false ]; then
    echo "skipped (commitPack is false)"
    return 0
  fi
  if [ "$kind" = create ]; then _pa_verify_step_state "$dir" "$spec" head-pack-only || return 1
  else _pa_verify_step_state "$dir" "$spec" || return 1; fi
  _pa_explicitly_approved "$spec" || export CONVEYOR_NO_REPO_EXEC=1
  (cd "$dir" && CONVEYOR_SETUP_JOB=${PA_W_ID:-} CONVEYOR_MAIN=$dir "$BASH" "$HERE/conveyor.sh" setup pack-commit yes --wait)
}

_pa_close_lock() {
  [ -z "${PA_W_FD:-}" ] || eval "exec ${PA_W_FD}>&-"
}

_pa_run_step() { # <job_id> <step_name> <spec_json> <log_file>
  local id=$1 step=$2 spec=$3 log=$4 out='' last='' extra='{}' doc_skip='' rc=0
  out=$(mktemp "$PA_DIR/step.XXXXXX") || return 1
  chmod 600 "$out" || { rm -f "$out"; return 1; }
  _pa_state_step "$id" "$step" running "" "" running 0 || { rm -f "$out"; return 1; }
  case $step in
    check) ( _pa_close_lock; _pa_step_check "$spec" ) >"$out" 2>&1 || rc=$? ;;
    mkdir) ( _pa_close_lock; _pa_step_mkdir "$spec" ) >"$out" 2>&1 || rc=$? ;;
    copy) ( _pa_close_lock; _pa_step_copy "$spec" ) >"$out" 2>&1 || rc=$? ;;
    first-commit) ( _pa_close_lock; _pa_step_first_commit "$spec" ) >"$out" 2>&1 || rc=$? ;;
    repository) ( _pa_close_lock; _pa_step_repository "$spec" ) >"$out" 2>&1 || rc=$? ;;
    push) ( _pa_close_lock; _pa_step_push "$spec" ) >"$out" 2>&1 || rc=$? ;;
    clone) ( _pa_close_lock; _pa_step_clone "$spec" ) >"$out" 2>&1 || rc=$? ;;
    credential) ( _pa_close_lock; _pa_step_credential "$id" "$spec" ) >"$out" 2>&1 || rc=$? ;;
    setup) ( _pa_close_lock; _pa_step_setup "$spec" ) >"$out" 2>&1 || rc=$? ;;
    preset) ( _pa_close_lock; _pa_step_preset "$spec" ) >"$out" 2>&1 || rc=$? ;;
    commit) ( _pa_close_lock; _pa_step_commit "$spec" ) >"$out" 2>&1 || rc=$? ;;
    doctor)
      doc_skip=$(mktemp "$PA_DIR/docskip.XXXXXX") && chmod 600 "$doc_skip" || { rm -f "$out"; return 1; }
      ( _pa_close_lock; PA_DOCTOR_SKIP_FILE=$doc_skip _pa_step_doctor "$spec" ) >"$out" 2>&1 || rc=$? ;;
    skeleton) ( _pa_close_lock; _pa_step_skeleton "$spec" ) >"$out" 2>&1 || rc=$? ;;
    *) echo "unknown step: $step" >"$out"; rc=1 ;;
  esac
  if [ -s "$out" ]; then
    _pa_log_append "$log" "=== $step ==="
    _pa_log_append "$log" "$(<"$out")"
  fi
  last=$(_pa_last_line "$out")
  extra=$(_pa_step_meta "$step" "$out") || extra='{}'
  if [ -n "$doc_skip" ]; then
    [ ! -s "$doc_skip" ] || extra=$(jq -c '. + {commandsNotRun: true}' <<<"$extra") || extra='{"commandsNotRun":true}'
    rm -f "$doc_skip"
  fi
  rm -f "$out"
  if [ "$rc" != 0 ]; then
    _pa_state_step "$id" "$step" failed "$last" "${last:-$step failed (exit $rc)}" failed 1 "$extra" || :
    return "$rc"
  fi
  if [ "$step" = credential ]; then
    PA_TOKEN=''
  fi
  _pa_state_step "$id" "$step" "done" "$last" "" running 0 "$extra" || return $?
  [ "$step" != setup ] || _pa_backfill_tracker "$id" "$spec"
  if [ "$step" = clone ]; then
    rm -f "$(_pa_clone_marker_path "$id")"
  fi
}

_pa_worker_cleanup() {
  PA_TOKEN=''
  if [ -n "${PA_W_ID:-}" ] && [ "$(cat "$PA_ACTIVE" 2>/dev/null || :)" = "$PA_W_ID" ]; then
    rm -f "$PA_ACTIVE"
  fi
  _pa_close_lock
}

project_worker() { # <job_id> <ack_fifo> <has_tok:0|1>
  local id=${1:-} ack=${2:-} has_tok=${3:-0} job state log spec step sst wfd wstart cur rc=0
  local -a steps=()
  PA_TOKEN='' PA_W_ID=$id PA_W_FD=''
  _pa_valid_id "$id" || { _pa_ack_write "$ack" fail; return 2; }
  if [ "$has_tok" = 1 ]; then
    _pa_read_token_stdin
  fi
  exec </dev/null
  mkdir -p "$PA_DIR" && chmod 700 "$PA_DIR" || { _pa_ack_write "$ack" fail; return 1; }
  exec {wfd}>>"$PA_LOCK" || { _pa_ack_write "$ack" fail; return 1; }
  if ! flock -n "$wfd"; then
    exec {wfd}>&-
    _pa_ack_write "$ack" busy
    return 1
  fi
  PA_W_FD=$wfd
  trap _pa_worker_cleanup EXIT
  _pa_ack_write "$ack" ok
  job=$(_pa_job_path "$id")
  state=$(_pa_state_path "$id")
  log=$(_pa_log_path "$id")
  [ -r "$job" ] && [ -r "$state" ] || return 1
  _pa_init_commits
  wstart=$(p_started "$$" 2>/dev/null || :)
  cur=$(jq -c --argjson pid "$$" --arg ws "$wstart" '.workerPid = $pid | .workerStarted = (if $ws != "" then $ws else null end) | .state = "running" | .completedAt = null' "$state") \
    && _pa_state_write "$id" "$cur" || return 1
  spec=$(<"$job") || return 1
  # Both the folder status check and doctor's temporary worktree can run post-index-change.
  if ! _pa_explicitly_approved "$spec"; then
    export "GIT_CONFIG_KEY_$GIT_CONFIG_COUNT=core.hooksPath" "GIT_CONFIG_VALUE_$GIT_CONFIG_COUNT=/dev/null"
    export GIT_CONFIG_COUNT=$((GIT_CONFIG_COUNT + 1))
  fi
  if jq -e '.kind == "create" and .home == "github"' <<<"$spec" >/dev/null 2>&1; then
    export GH_PROMPT_DISABLED=1
  fi
  mapfile -t steps < <(jq -r '.steps[] | "\(.name)\t\(.state)"' "$state") || return 1
  local entry
  for entry in "${steps[@]}"; do
    IFS=$'\t' read -r step sst <<<"$entry"
    [ "$sst" != "done" ] || continue
    _pa_run_step "$id" "$step" "$spec" "$log" || { rc=$?; break; }
  done
  if [ "$rc" = 0 ]; then
    cur=$(jq -c --arg ua "$(_pa_now_utc)" '.state = "done" | .updatedAt = $ua | .completedAt = $ua' "$state") \
      && _pa_state_write "$id" "$cur" || rc=1
  fi
  _pa_worker_cleanup
  trap - EXIT
  unset PA_W_ID PA_W_FD
  return "$rc"
}

_pa_enqueue_job() { # <spec_json> <has_tok:0|1>
  local spec=$1 has_tok=$2 id='' job='' init=''
  id="pa-$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM"
  mkdir -p "$PA_DIR" && chmod 700 "$PA_DIR" || { PA_TOKEN=''; return 1; }
  if ! ( flock -n 9 ) 9>>"$PA_LOCK"; then
    _pa_running_job_msg
    PA_TOKEN=''
    return 1
  fi
  job=$(_pa_job_path "$id")
  init=$(_pa_initial_state "$id" "$spec") || { PA_TOKEN=''; return 1; }
  (umask 077 && printf '%s\n' "$spec" > "$job") || { PA_TOKEN=''; return 1; }
  if ! _pa_with_start_lock _pa_claim_and_spawn "$id" "$has_tok" "$init"; then
    rm -f "$job" "$(_pa_state_path "$id")" "$(_pa_log_path "$id")"
    PA_TOKEN=''
    return 1
  fi
  PA_TOKEN=''
  printf '%s\n' "$id"
}

project_add() { # <folder | address> --answers <file> [--token-stdin]
  local target='' answers='' tok_stdin=0 has_tok=0 spec='' rc=0
  local -a vargs=()
  while [ $# -gt 0 ]; do
    case $1 in
      --answers) [ $# -ge 2 ] || { echo "conveyor: project: --answers requires a file path" >&2; return 2; }; answers=$2; shift 2 ;;
      --token-stdin) [ "$tok_stdin" = 0 ] || { echo "conveyor: project: --token-stdin may be given only once" >&2; return 2; }; tok_stdin=1; shift ;;
      --*) echo "conveyor: project: unknown option '$1'" >&2; return 2 ;;
      *) [ -z "$target" ] || { echo "conveyor: project: unexpected extra argument" >&2; return 2; }; target=$1; shift ;;
    esac
  done
  if [ -z "$target" ] || [ -z "$answers" ]; then
    echo "usage: conveyor.sh project add <folder | address> --answers <file> [--token-stdin]" >&2
    return 2
  fi
  PA_TOKEN=''
  vargs=(_validate-add "$target" --answers "$answers")
  if [ "$tok_stdin" = 1 ]; then
    _pa_read_token_stdin
    has_tok=1
    vargs+=(--has-token)
    spec=$(printf '%s' "$PA_TOKEN" | pymod_run project pylib.project "${vargs[@]}") || { rc=$?; PA_TOKEN=''; return "$rc"; }
  else
    spec=$(pymod_run project pylib.project "${vargs[@]}") || return $?
  fi
  _pa_enqueue_job "$spec" "$has_tok"
}

# shellcheck source=projectreview.sh
. "${BASH_SOURCE[0]%/*}/projectreview.sh"
# shellcheck source=projectcreate.sh
. "${BASH_SOURCE[0]%/*}/projectcreate.sh"

_pa_reconcile_dead_job() { # <job_id> <state_path>
  local id=$1 state=$2 sfd='' wfd='' cur='' jst='' wpid='' wstart='' now='' next=''
  [ -r "$state" ] || return 0
  jst=$(jq -r '.state // ""' "$state" 2>/dev/null) || return 0
  [ "$jst" = running ] || return 0
  mkdir -p "$PA_DIR" 2>/dev/null || return 0
  if [ -e "$PA_START_LOCK" ]; then [ -w "$PA_START_LOCK" ] || return 0; else [ -w "$PA_MACH" ] || return 0; fi
  exec {sfd}>>"$PA_START_LOCK" || return 0
  if ! flock -n "$sfd"; then
    exec {sfd}>&-
    return 0
  fi
  if [ -e "$PA_LOCK" ]; then [ -w "$PA_LOCK" ] || { exec {sfd}>&-; return 0; }; else [ -w "$PA_MACH" ] || { exec {sfd}>&-; return 0; }; fi
  exec {wfd}>>"$PA_LOCK" || { exec {sfd}>&-; return 0; }
  if ! flock -n "$wfd"; then
    exec {wfd}>&-
    exec {sfd}>&-
    return 0
  fi
  [ -r "$state" ] && cur=$(<"$state") || { exec {wfd}>&-; exec {sfd}>&-; return 0; }
  IFS=$'\t' read -r jst wpid wstart < <(
    jq -r '[.state // "", (.workerPid // ""), (.workerStarted // "")] | @tsv' <<<"$cur" 2>/dev/null
  ) || { exec {wfd}>&-; exec {sfd}>&-; return 0; }
  if [ "$jst" != running ]; then
    exec {wfd}>&-
    exec {sfd}>&-
    return 0
  fi
  if [[ $wpid =~ ^[0-9]+$ ]] && [ -n "$wstart" ] && p_alive "$wpid" "$wstart"; then
    exec {wfd}>&-
    exec {sfd}>&-
    return 0
  fi
  now=$(_pa_now_utc)
  next=$(jq -c --arg ua "$now" --arg rs "worker stopped before job finished" '
    .state = "failed"
    | .updatedAt = $ua
    | .completedAt = $ua
    | if any(.steps[]; .state == "running") then
        .steps |= map(if .state == "running" then .state = "failed" | .reason = $rs | (if .lastLine == "" then .lastLine = $rs else . end) else . end)
      else
        (first(.steps[] | select(.state != "done") | .name) // "") as $first
        | if $first != "" then
            .steps |= map(if .name == $first then .state = "failed" | .reason = $rs | (if .lastLine == "" then .lastLine = $rs else . end) else . end)
          else . end
      end
  ' <<<"$cur") && _pa_state_write "$id" "$next" || :
  [ "$(cat "$PA_ACTIVE" 2>/dev/null || :)" != "$id" ] || rm -f "$PA_ACTIVE"
  exec {wfd}>&-
  exec {sfd}>&-
}

project_status() { # <job id> --json
  local id='' as_json=0 state=''
  while [ $# -gt 0 ]; do
    case $1 in
      --json) [ "$as_json" = 0 ] || { echo "conveyor: project: --json may be given only once" >&2; return 2; }; as_json=1; shift ;;
      --*) echo "conveyor: project: unknown option '$1'" >&2; return 2 ;;
      *) [ -z "$id" ] || { echo "conveyor: project: unexpected extra argument" >&2; return 2; }; id=$1; shift ;;
    esac
  done
  if [ -z "$id" ] || [ "$as_json" = 0 ]; then
    echo "usage: conveyor.sh project status <job id> --json" >&2
    return 2
  fi
  _pa_valid_id "$id" || return 2
  state=$(_pa_state_path "$id")
  [ -r "$state" ] || { echo "conveyor: project job $id not found" >&2; return 1; }
  _pa_reconcile_dead_job "$id" "$state"
  jq . "$state"
}

project_inspect_job() { # <job id> --json
  local job=''
  [ $# = 2 ] && [ "$2" = --json ] || { echo "usage: conveyor.sh project inspect --job <job id> --json" >&2; return 2; }
  _pa_valid_id "$1" || return 2
  job=$(_pa_job_path "$1")
  [ -r "$job" ] || { echo "conveyor: project job $1 not found" >&2; return 1; }
  pymod_run project pylib.project _inspect-job --job "$job" --state "$(_pa_state_path "$1")"
}

project_retry() { # <job id> [--answers <file>] [--token-stdin]
  local id='' tok_stdin=0 answers='' job='' method='' rc=0
  while [ $# -gt 0 ]; do
    case $1 in
      --answers) [ -n "${2:-}" ] || { echo "conveyor: project: --answers requires a file path" >&2; return 2; }; answers=$2; shift 2 ;;
      --token-stdin) [ "$tok_stdin" = 0 ] || { echo "conveyor: project: --token-stdin may be given only once" >&2; return 2; }; tok_stdin=1; shift ;;
      --*) echo "conveyor: project: unknown option '$1'" >&2; return 2 ;;
      *) [ -z "$id" ] || { echo "conveyor: project: unexpected extra argument" >&2; return 2; }; id=$1; shift ;;
    esac
  done
  [ -n "$id" ] || { echo "usage: conveyor.sh project retry <job id> [--answers <file>] [--token-stdin]" >&2; return 2; }
  _pa_valid_id "$id" || return 2
  job=$(_pa_job_path "$id")
  [ -r "$(_pa_state_path "$id")" ] && [ -r "$job" ] || { echo "conveyor: project job $id not found" >&2; return 1; }
  method=$(jq -r '.authRef.method // ""' "$job") || return 1
  PA_TOKEN=''
  if [ "$tok_stdin" = 1 ]; then
    [ "$method" = token ] || { echo "conveyor: project: --token-stdin is only valid when authRef.method is 'token'" >&2; return 2; }
    _pa_read_token_stdin
    [ -n "$PA_TOKEN" ] || { echo "conveyor: project: empty token on stdin" >&2; return 2; }
  fi
  _pa_with_start_lock _pa_retry_locked "$id" "$tok_stdin" "$answers" "$method" || rc=$?
  PA_TOKEN=''
  [ "$rc" = 0 ] || return "$rc"
  printf '%s\n' "$id"
}

# Reads the job and its steps under the start lock: another retry can save a login or new answers and stop while this one
# waits for the lock. No worker runs under it, so the job file changes only between two workers.
_pa_retry_locked() { # <start_lock_fd> <job_id> <has_tok:0|1> <answers file, or empty> <auth_method>
  local sfd=$1 id=$2 has_tok=$3 answers=$4 method=$5 job='' old='' spec='' name='' dir='' msg='' prev='' jst='' cred_st='' home='' cur=''
  job=$(_pa_job_path "$id")
  old=$(<"$job") && spec=$old || return 1
  prev=$(<"$(_pa_state_path "$id")") || return 1
  jst=$(jq -r '.state // ""' <<<"$prev") || return 1
  [ "$jst" != "done" ] || { echo "conveyor: project job $id already finished" >&2; return 1; }
  cred_st=$(jq -r '.steps[] | select(.name == "credential") | .state' <<<"$prev") || return 1
  if [ "$has_tok" = 1 ] && [ "$cred_st" = "done" ]; then
    echo "conveyor: project job $id has saved its login already: the retry uses that login, not the token on stdin" >&2
    PA_TOKEN='' has_tok=0
  elif [ "$has_tok" = 0 ] && [ "$cred_st" != "done" ] && [ "$method" = token ]; then
    if ! _pa_saved_token_matches "$spec"; then
      echo "conveyor: project: credential was not saved yet; pass --token-stdin to retry job $id" >&2
      return 2
    fi
  fi
  if [ -n "$answers" ]; then
    spec=$(pymod_run project pylib.project _validate-retry --answers "$answers" --job "$job" --state "$(_pa_state_path "$id")" --host "$PA_HOST") || return $?
    # The step check does not run again when it is done, so a new name is checked here, before setup writes anything.
    IFS=$'\037' read -r name dir < <(jq -r '[.name, .targetDir] | join("\u001f")' <<<"$spec")
    if [ "$name" != "$(jq -r .name <<<"$old")" ]; then
      msg=$(_pa_check_host_name "$name" "$dir") || { echo "conveyor: project: $msg" >&2; return 1; }
    fi
  fi
  home=$(jq -r '.home // ""' <<<"$spec") || return 1
  cur=$(jq -c --arg ua "$(_pa_now_utc)" --arg home "$home" --arg new "$answers" --slurpfile sp <(printf '%s' "$spec") '
    (if $new == "" then . else
      .name = $sp[0].name | .source = $sp[0].safeSource | (if $sp[0].tracker then .tracker = $sp[0].tracker else . end)
    end) |
    ($home == "github" and ((.repositoryState // "") != "created" or (.repositoryId // "") == "") and any(.steps[]; .name == "push" and .state != "done")) as $redo_repo
    | .state = "running" | .workerPid = null | .workerStarted = null | .completedAt = null | .updatedAt = $ua
    | .steps |= map(
        if .state == "done" and (($redo_repo | not) or .name != "repository") then .
        else {name: .name, state: "waiting", lastLine: .lastLine, reason: null}
        end)
  ' <<<"$prev") || return 1
  [ -z "$answers" ] || _pa_write_private "$job" "$spec" || return 1
  if ! _pa_claim_and_spawn "$sfd" "$id" "$has_tok" "$cur" "$prev"; then
    [ -z "$answers" ] || _pa_write_private "$job" "$old" || echo "conveyor: project: could not put back the first answers of job $id in $job" >&2
    return 1
  fi
}
