# SPDX-License-Identifier: Apache-2.0
# Running pre-push tests on GitHub Actions by reusing conveyor/lib/suiteactions.sh and .github/workflows/conveyor-suite.yml.
# Sourced by lib/pushrun.sh.
declare -F sa_tests >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/suiteactions.sh" || return 1

PUSH_ACTIONS_BRANCH='conveyor/push-test'

# Whether pre-push tests run on GitHub Actions (control push-tests-on actions) or this machine (local, the default).
pushtestson() {
  local v
  v=$(ctl 2>/dev/null | jq -r '.pushTestsOn // "local"' 2>/dev/null) || v=local
  case $v in actions) echo actions ;; *) echo local ;; esac
}

# Append a one-shot stand-in insteadOf entry to env array <name> so git pushes/fetches/deletes to <target> verbatim,
# ignoring url.<new>.insteadOf and url.<new>.pushInsteadOf rules added after validation, and keeping <target>
# off git's command line. For http(s) URLs with embedded userinfo, strip userinfo from the URL passed to git
# (so git remote-http/remote-https never sees credentials in argv): username-only URLs delegate get/store/erase to
# `git credential` with the original URL so username-scoped helpers still match; URLs with a password (or explicit
# empty password after ':') pass them via a URL-scoped credential helper reading CONVEYOR_PA_USER and CONVEYOR_PA_PASS
# from the environment. Sets PA_PLACE in caller.
pa_target_env() { # <env array name> <target url>
  local -n _pa_e=$1
  local _pa_t=$2 _pa_n=0 _pa_has_count=0 _pa_orig_count='' _pa_i _pa_parts=() _pa_url='' _pa_u='' _pa_p=''
  if [ -z "$_pa_t" ] || [[ $_pa_t == *$'\n'* || $_pa_t == *$'\r'* ]]; then
    echo "conveyor: invalid repository address for $PUSH_ACTIONS_BRANCH" >&2
    return 1
  fi
  for _pa_i in "${_pa_e[@]}"; do
    [[ $_pa_i != GIT_CONFIG_COUNT=* ]] || { _pa_n=${_pa_i#*=}; _pa_has_count=1; }
  done
  if [ "$_pa_has_count" = 0 ] && [ -n "${GIT_CONFIG_COUNT+x}" ]; then
    _pa_n=$GIT_CONFIG_COUNT
    _pa_has_count=1
  fi
  _pa_n=${_pa_n:-0}
  [[ $_pa_n =~ ^(0|[1-9][0-9]{0,5})$ ]] || { echo "conveyor: GIT_CONFIG_COUNT=$_pa_n is not a count" >&2; return 1; }
  [ "$_pa_has_count" = 0 ] || _pa_orig_count=$_pa_n
  mapfile -d '' -t _pa_parts < <(printf '%s' "$_pa_t" | python3 -c '
import re, sys, urllib.parse
url = sys.stdin.read()
m = re.match(r"^(https?)://([^/?#]+)([/?#].*)?$", url, re.IGNORECASE)
if not m or "@" not in m.group(2):
    sys.stdout.buffer.write(b"PLAIN\0")
    sys.exit(0)
scheme, auth, rest = m.group(1), m.group(2), m.group(3) or ""
userinfo, hostport = auth.rsplit("@", 1)
if not hostport:
    sys.stdout.buffer.write(b"ERR\0invalid repository address\0")
    sys.exit(0)
has_colon = ":" in userinfo
u_raw, p_raw = userinfo.split(":", 1) if has_colon else (userinfo, "")
u = urllib.parse.unquote(u_raw)
p = urllib.parse.unquote(p_raw)
if any(c in val for val in (u, p) for c in ("\n", "\r", "\0")):
    sys.stdout.buffer.write(b"ERR\0repository credentials contain a control character\0")
    sys.exit(0)
if not u and p:
    sys.stdout.buffer.write(b"ERR\0HTTPS URL with an empty username and password cannot be sent safely; use a username or credential helper\0")
    sys.exit(0)
clean = f"{scheme}://{hostport}{rest}"
if not u and not p:
    sys.stdout.buffer.write(b"CLEAN\0" + clean.encode() + b"\0")
    sys.exit(0)
if not has_colon:
    sys.stdout.buffer.write(b"USER\0" + clean.encode() + b"\0" + u.encode() + b"\0")
    sys.exit(0)
sys.stdout.buffer.write(b"CRED\0" + clean.encode() + b"\0" + u.encode() + b"\0" + p.encode() + b"\0")
')
  PA_PLACE="conveyor-pa-${BASHPID}-${RANDOM}://push-actions-url"
  case ${_pa_parts[0]:-} in
    PLAIN) _pa_url=$_pa_t ;;
    CLEAN) _pa_url=${_pa_parts[1]} ;;
    USER)
      _pa_url=${_pa_parts[1]}
      _pa_e+=(
        "GIT_TERMINAL_PROMPT=0"
        "CONVEYOR_PA_URL=${_pa_t}"
        "CONVEYOR_PA_ORIG_CFG_COUNT=${_pa_orig_count}"
        "CONVEYOR_PA_CRED_ACTIVE="
        "GIT_CONFIG_COUNT=$((_pa_n + 4))"
        "GIT_CONFIG_KEY_${_pa_n}=url.${_pa_url}.insteadOf"
        "GIT_CONFIG_VALUE_${_pa_n}=${PA_PLACE}"
        "GIT_CONFIG_KEY_$((_pa_n + 1))=credential.helper"
        "GIT_CONFIG_VALUE_$((_pa_n + 1))="
        "GIT_CONFIG_KEY_$((_pa_n + 2))=credential.${_pa_url}.helper"
        'GIT_CONFIG_VALUE_'"$((_pa_n + 2))"'=!f() { [ -z "${CONVEYOR_PA_CRED_ACTIVE:-}" ] || return 0; case "$1" in get) op=fill ;; store) op=approve ;; erase) op=reject ;; *) return 0 ;; esac; if [ -n "${CONVEYOR_PA_ORIG_CFG_COUNT:-}" ]; then export GIT_CONFIG_COUNT="$CONVEYOR_PA_ORIG_CFG_COUNT"; else unset GIT_CONFIG_COUNT; fi; export CONVEYOR_PA_CRED_ACTIVE=1; if [ "$op" = fill ]; then cat >/dev/null; out=$(printf "url=%s\n\n" "$CONVEYOR_PA_URL" | git credential fill) || exit $?; printf "%s\n" "$out" | grep -Ev "^(protocol|host|path|url)=" || :; else { printf "url=%s\n" "$CONVEYOR_PA_URL"; grep -Ev "^(protocol|host|path|url)=" || :; } | git credential "$op"; fi; }; f'
        "GIT_CONFIG_KEY_$((_pa_n + 3))=credential.useHttpPath"
        "GIT_CONFIG_VALUE_$((_pa_n + 3))=true"
      )
      return 0 ;;
    CRED)
      _pa_url=${_pa_parts[1]}
      _pa_u=${_pa_parts[2]:-}
      _pa_p=${_pa_parts[3]:-}
      _pa_e+=(
        "GIT_TERMINAL_PROMPT=0"
        "CONVEYOR_PA_USER=${_pa_u}"
        "CONVEYOR_PA_PASS=${_pa_p}"
        "GIT_CONFIG_COUNT=$((_pa_n + 4))"
        "GIT_CONFIG_KEY_${_pa_n}=url.${_pa_url}.insteadOf"
        "GIT_CONFIG_VALUE_${_pa_n}=${PA_PLACE}"
        "GIT_CONFIG_KEY_$((_pa_n + 1))=credential.helper"
        "GIT_CONFIG_VALUE_$((_pa_n + 1))="
        "GIT_CONFIG_KEY_$((_pa_n + 2))=credential.${_pa_url}.helper"
        'GIT_CONFIG_VALUE_'"$((_pa_n + 2))"'=!f() { [ "$1" != get ] || printf "username=%s\npassword=%s\n" "$CONVEYOR_PA_USER" "$CONVEYOR_PA_PASS"; }; f'
        "GIT_CONFIG_KEY_$((_pa_n + 3))=credential.useHttpPath"
        "GIT_CONFIG_VALUE_$((_pa_n + 3))=true"
      )
      return 0 ;;
    ERR)
      echo "conveyor: ${_pa_parts[1]:-invalid repository address} for $PUSH_ACTIONS_BRANCH" >&2
      return 1 ;;
    *)
      echo "conveyor: could not parse repository address for $PUSH_ACTIONS_BRANCH" >&2
      return 1 ;;
  esac
  _pa_e+=(
    "GIT_CONFIG_COUNT=$((_pa_n + 1))"
    "GIT_CONFIG_KEY_${_pa_n}=url.${_pa_url}.insteadOf"
    "GIT_CONFIG_VALUE_${_pa_n}=${PA_PLACE}"
  )
}

# Run git against <target url> in <worktree> through push.env, pa_target_env and a synthetic remote carrying
# remote.$REMOTE.* settings (except url/pushurl) via GIT_CONFIG_* so proxy and transport settings apply while
# <target url> and any embedded HTTP(S) credentials stay off argv. Sets PA_PLACE.
pa_git() { # <worktree> <target url> <timeout s or ""> <git args...>
  local _pg_w=$1 _pg_t=$2 _pg_lim=$3 _pg_e=() _pg_a=() _pg_x _pg_cmd=()
  local _pg_rcfg=() _pg_n _pg_i=0 _pg_has=0 _pg_kv _pg_k _pg_v
  shift 3
  pushenv _pg_e || return 1
  pa_target_env _pg_e "$_pg_t" || return 1
  _pg_n="conveyor-pa-${BASHPID}-${RANDOM}"
  remotecfg "$_pg_w" _pg_e _pg_n _pg_rcfg
  for _pg_x in "${_pg_e[@]}"; do
    [[ $_pg_x != GIT_CONFIG_COUNT=* ]] || { _pg_i=${_pg_x#*=}; _pg_has=1; }
  done
  if [ "$_pg_has" = 0 ] && [ -n "${GIT_CONFIG_COUNT+x}" ]; then
    _pg_i=$GIT_CONFIG_COUNT
  fi
  _pg_i=${_pg_i:-0}
  _pg_e+=("GIT_CONFIG_KEY_${_pg_i}=remote.${_pg_n}.url" "GIT_CONFIG_VALUE_${_pg_i}=${PA_PLACE}")
  _pg_i=$((_pg_i + 1))
  for _pg_kv in "${_pg_rcfg[@]}"; do
    _pg_k=${_pg_kv%%$'\n'*}
    [[ $_pg_kv == *$'\n'* ]] && _pg_v=${_pg_kv#*$'\n'} || _pg_v=true
    _pg_e+=("GIT_CONFIG_KEY_${_pg_i}=remote.${_pg_n}.${_pg_k}" "GIT_CONFIG_VALUE_${_pg_i}=${_pg_v}")
    _pg_i=$((_pg_i + 1))
  done
  _pg_e+=("GIT_CONFIG_COUNT=${_pg_i}")
  for _pg_x in "$@"; do
    [ "$_pg_x" = "@PA_PLACE@" ] && _pg_a+=("$_pg_n") || _pg_a+=("$_pg_x")
  done
  [ -z "$_pg_lim" ] || _pg_cmd=(timeout --kill-after=30 "$_pg_lim")
  _pg_cmd+=(git "${_pg_a[@]}")
  (cd "$_pg_w" && { [ "${#_pg_e[@]}" = 0 ] || export "${_pg_e[@]}"; } && "${_pg_cmd[@]}")
}

# Fetch origin's default branch tip from the validated <target url> without exposing credentials in argv.
pa_fetch_tip() { # <target url>
  local PA_PLACE=''
  GIT_TERMINAL_PROMPT=0 pa_git "$MAIN" "$1" "${PUSH_TIMEOUT:-}" fetch -q @PA_PLACE@ "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" < /dev/null 8>&- || return 1
  git -C "$MAIN" rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}"
}

# Validate push.env and <target url> via pa_target_env before calling pa_git or recording branch metadata.
pa_check_target() { # <target url>
  local _ct_e=() _ct_ef _ct_err='' PA_PLACE=''
  pushenv _ct_e || { echo "could not read push.env"; return 1; }
  _ct_ef=$(mktemp) || { echo "could not create temporary file for repository address check"; return 1; }
  if ! pa_target_env _ct_e "$1" 2>"$_ct_ef"; then
    _ct_err=$(sa_err_line "$(cat "$_ct_ef")")
    rm -f "$_ct_ef"
    echo "${_ct_err:-invalid repository address for $PUSH_ACTIONS_BRANCH}"
    return 1
  fi
  rm -f "$_ct_ef"
}

# Redact any stand-in remote name or URL (conveyor-pa-<pid>-<rand>[://push-actions-url]) from git error text.
pa_redact() {
  sed -E 's#conveyor-pa-[0-9]+-[0-9]+(-[0-9]+)*(://push-actions-url)?#<remote>#g'
}

# Remove the temporary branch conveyor/push-test from <target url> (the validated address it was pushed to).
# Returns 0 when deleted or already absent, 1 on failure. Never prints <target url> (it may hold a password).
pushactions_delete_branch() { # <worktree> <target url>
  local w=${1:-$MAIN} target=${2:-} out rc=0 err
  if [ -z "$target" ]; then
    echo "conveyor: could not delete temporary branch $PUSH_ACTIONS_BRANCH: original repository address is missing" >&2
    return 1
  fi
  out=$(pa_git "$w" "$target" '' push --no-verify --delete @PA_PLACE@ "$PUSH_ACTIONS_BRANCH" 2>&1) || rc=$?
  if [ "$rc" = 0 ] || [[ $out == *"remote ref does not exist"* ]]; then
    return 0
  fi
  err=$(sa_err_line "$out")
  err=${err//"$target"/<remote>}
  err=$(printf '%s' "$err" | pa_redact)
  echo "conveyor: could not delete temporary branch $PUSH_ACTIONS_BRANCH on $REMOTE: $err" >&2
  return 1
}

# Collect finished and failed file lists from shard outputs downloaded so far during sa_tests().
pa_shard_files() { # <worktree>
  [ -d "$1.shards" ] || return 0
  awk '/^-- (ok|FAIL|timeout|notrun) .+$/ {
    kind = $2; f = $0; sub(/^-- (ok|FAIL|timeout|notrun) /, "", f)
    if (f == "") next
    if (!seen[f]++) print "D\t" f
    if (kind != "ok" && !bad[f]++) print "F\t" f
  }' "$1.shards"/*.out/wt.test 2>/dev/null || :
}

# Verify that sa_tests() outcome lines cover exactly the expected test files (no missing, no unselected extra files).
pa_check_coverage() { # <wt.test> <label> <expected file>...
  local tfile=$1 label=$2 seen_txt exp_txt missing extra
  shift 2
  seen_txt=$(awk '/^-- (ok|FAIL|timeout|notrun) .+$/ {
    f = $0; sub(/^-- (ok|FAIL|timeout|notrun) /, "", f); if (f != "" && !seen[f]++) print f
  }' "$tfile" 2>/dev/null | sort -u)
  exp_txt=$(printf '%s\n' "$@" | awk 'NF && !seen[$0]++' | sort -u)
  missing=$(comm -23 <(printf '%s\n' "$exp_txt" | grep .) <(printf '%s\n' "$seen_txt" | grep .) | paste -sd ', ' -)
  extra=$(comm -13 <(printf '%s\n' "$exp_txt" | grep .) <(printf '%s\n' "$seen_txt" | grep .) | paste -sd ', ' -)
  [ -z "$missing" ] && [ -z "$extra" ] && return 0
  printf '%s results did not match the selected files' "$label"
  [ -z "$missing" ] || printf ' (missing: %s)' "$missing"
  [ -z "$extra" ] || printf ' (unexpected: %s)' "$extra"
  printf '\n'
  return 1
}

# True when $PUSHING exists and matches <owner pid>, <owner start> and <owner job>.
pa_pushing_match() { # <owner pid> <owner start> <owner job>
  [ -s "$PUSHING" ] && [[ ${1:-} =~ ^[1-9][0-9]*$ ]] && [ -n "${2:-}" ] && [ -n "${3:-}" ] || return 1
  jq -e --argjson p "$1" --arg ps "$2" --arg j "$3" \
    'type == "object" and .pid == $p and .procStarted == $ps and .job == $j' \
    "$PUSHING" >/dev/null 2>&1
}

# Update $PUSHING with GitHub Actions metadata (called directly and via SA_REC_FN from sa_relrec()).
pa_push_patch() { # <jq filter> [<jq args>...]
  local t=$PUSHING.$BASHPID f=$1 owner=${PA_OWNER_PID:-${pproc:-$BASHPID}} ps=${PA_OWNER_START:-} job=${PA_OWNER_JOB:-${CONVEYOR_PUSH_JOB:-}}
  shift
  if [ -z "$ps" ]; then
    ps=$(p_started "$owner") || ps=''
  fi
  if ! pa_pushing_match "$owner" "$ps" "$job"; then
    echo "conveyor: cannot update $PUSHING for GitHub Actions push tests: no matching push record" >&2
    return 1
  fi
  rm -f "$t" && (umask 077 && jq -c "$@" "$f" "$PUSHING" > "$t") && mv -f "$t" "$PUSHING" \
    || { echo "conveyor: could not update $PUSHING for GitHub Actions push tests" >&2; rm -f "$t"; return 1; }
}

# Ensure $PUSHING exists and belongs to this push job (so push-stop can always stop an Actions push, including
# idleone() and relbranch(), which call pushtests() outside push()). Matches pid, procStarted and job so a stale
# record left by a dead process whose PID was reused is replaced instead of reused. Sets PA_OWNS_PUSHING=1 if created here.
pa_ensure_pushing() { # <machines> <slug> <branch> <remote url file>
  local m=$1 s=$2 b=$3 rmfile=$4 owner=${pproc:-$BASHPID} job=${CONVEYOR_PUSH_JOB:-} t=$PUSHING.$BASHPID
  local meta='' cur_pid='' cur_start='' cur_job='' ps='' now='' issue_n=${n:-0}
  [ -n "$job" ] || { echo "conveyor: missing push job id for $PUSHING" >&2; return 1; }
  ps=$(p_started "$owner") || { echo "conveyor: could not read start time of process $owner for $PUSHING" >&2; return 1; }
  [ -n "$ps" ] || { echo "conveyor: empty start time of process $owner for $PUSHING" >&2; return 1; }
  if [ -e "$PUSHING" ]; then
    meta=$(jq -er 'if type == "object" then
        [(if (.pid | type) == "number" then (.pid | tostring) else "" end),
         (if (.procStarted | type) == "string" then .procStarted else "" end),
         (if (.job | type) == "string" then .job else "" end)] | join("\u001f")
      else error("not object") end' "$PUSHING" 2>/dev/null) \
      || { echo "conveyor: cannot read existing push record $PUSHING" >&2; return 1; }
    IFS=$'\x1f' read -r cur_pid cur_start cur_job <<<"$meta"
    if [ "$cur_pid" = "$owner" ] && [ "$cur_start" = "$ps" ] && [ "$cur_job" = "$job" ]; then
      PA_OWNER_PID=$owner
      PA_OWNER_START=$ps
      PA_OWNER_JOB=$job
      pa_push_patch '.actions = true | .actionsMachines = $m | .actionsSlug = $s | .actionsBranch = $b | .actionsRemote = $rm' \
        --argjson m "$m" --arg s "$s" --arg b "$b" --rawfile rm "$rmfile"
      return $?
    fi
    if ! [[ $cur_pid =~ ^[1-9][0-9]*$ ]] || [ -z "$cur_start" ]; then
      echo "conveyor: $PUSHING is missing pid or procStarted; cannot tell if another push runs" >&2
      return 1
    fi
    if p_alive "$cur_pid" "$cur_start"; then
      echo "conveyor: another push record is active in $PUSHING (pid $cur_pid)" >&2
      return 1
    fi
  fi
  now=$(date -u +%FT%TZ)
  [[ $issue_n =~ ^[0-9]+$ ]] || issue_n=0
  rm -f "$t" && (umask 077 && jq -cn \
    --argjson p "$owner" --arg ps "$ps" --arg j "$job" \
    --arg c "${c:-}" --argjson i "$issue_n" --arg by "${PUSHBY:-loop}" \
    --arg st "${pstart:-$now}" --arg now "$now" --arg sha "${sha:-}" \
    --argjson m "$m" --arg s "$s" --arg b "$b" --rawfile rm "$rmfile" \
    '{pid:$p, procStarted:$ps, job:$j, card:$c, issue:$i, by:$by,
      started:$st, since:$now, sha:$sha, stage:"tests", closing:false,
      base:$ARGS.positional,
      actions:true, actionsMachines:$m, actionsSlug:$s, actionsBranch:$b, actionsRemote:$rm}' \
    --args "${before[@]+"${before[@]}"}" > "$t") && mv -f "$t" "$PUSHING" \
    || { echo "conveyor: could not create $PUSHING for GitHub Actions push tests" >&2; rm -f "$t"; return 1; }
  PA_OWNS_PUSHING=1
  PA_OWNER_PID=$owner
  PA_OWNER_START=$ps
  PA_OWNER_JOB=$job
}

pa_remove_pushing() {
  [ "${PA_OWNS_PUSHING:-0}" = 1 ] || return 0
  if pa_pushing_match "${PA_OWNER_PID:-}" "${PA_OWNER_START:-}" "${PA_OWNER_JOB:-}"; then
    rm -f "$PUSHING"
  fi
  PA_OWNS_PUSHING=0
}

pa_rec() { # <jq args...> <filter> (matches sa_relrec() signature)
  local st new_st run run_id has_run url machines done_n running_n failed_n shard_lines s_done='' s_fail=''
  st=${PA_STATE:-'{"machine":{}}'}
  new_st=$(jq -c "$@" <<<"$st") || return 0
  PA_STATE=$new_st
  run=$(jq -r '.machine.run // empty' <<<"$new_st")
  run_id=$(jq -r '.machine.runId // empty' <<<"$new_st")
  has_run=$(jq -r 'if (.machine | has("run")) and .machine.run == null then "clear" else "" end' <<<"$new_st")
  url=$(jq -r '.machine.url // empty' <<<"$new_st")
  machines=$(jq -r '.machine.machines // 0' <<<"$new_st")
  done_n=$(jq -r '.machine.done // 0' <<<"$new_st")
  running_n=$(jq -r '.machine.running // 0' <<<"$new_st")
  failed_n=$(jq -r '.machine.failed // 0' <<<"$new_st")
  if [ "$has_run" = clear ]; then
    PA_RUN='' PA_URL=''
  fi
  [ -z "$url" ] || PA_URL=$url
  [ -z "$run" ] || PA_RUN=$run
  [ -z "$run_id" ] || PA_RUN_ID=$run_id
  if [ -n "${wt:-}" ] && [ -d "$wt.shards" ]; then
    shard_lines=$(pa_shard_files "$wt")
    if [ -n "$shard_lines" ]; then
      s_done=$(sed -n 's/^D\t//p' <<<"$shard_lines")
      s_fail=$(sed -n 's/^F\t//p' <<<"$shard_lines")
    fi
  fi
  pa_push_patch '.actions = true | .actionsMachines = (if $m > 0 then $m else .actionsMachines end)
    | (if $r != "" then .actionsRun = ($r | tonumber) elif $hr == "clear" then del(.actionsRun) else . end)
    | (if $rid != "" then .actionsRunId = $rid else . end)
    | (if $u != "" then .actionsUrl = $u elif $hr == "clear" then del(.actionsUrl) else . end)
    | .actionsDone = $d | .actionsRunning = $rn | .actionsFailed = $fl
    | (if $sd != "" and (.files.chosen | type) == "array" then
        .files.done = (($sd | split("\n") | map(select(. != ""))) | unique)
        | .files.failed = (($sf | split("\n") | map(select(. != ""))) | unique)
      else . end)' \
    --argjson m "$machines" --arg r "$run" --arg rid "$run_id" --arg hr "$has_run" --arg u "$url" \
    --argjson d "$done_n" --argjson rn "$running_n" --argjson fl "$failed_n" \
    --arg sd "$s_done" --arg sf "$s_fail"
}

# Record a push waiting on GitHub Actions (did not start, or result could not be read). Never falls back to local.
pa_wait_fail() { # <github reason>
  local why=$1 retry_s=${PUSH_RETRY:-600} elapsed=$((SECONDS - took)) ps=${pstart:-}
  [[ $retry_s =~ ^[1-9][0-9]*$ ]] || retry_s=600
  [ "$elapsed" -ge 0 ] || elapsed=0
  PA_RECORDED=1
  record "$c" "$n" push fail "$(jq -cn \
    --arg s "$sha" --argjson t "$elapsed" --arg gr "$why" --arg u "${PA_URL:-}" \
    --argjson retry "$retry_s" --argjson el "$elapsed" --arg ps "$ps" --arg owed "$owed" \
    '((if $ps != "" then ($ps | fromdate? // (now - $el)) else (now - $el) end) + $retry) as $rat
     | {sha: $s, reason: ("GitHub Actions did not start the tests: " + $gr), sec: $t, kind: "transport",
        actions: true, actionsWait: true, githubReason: $gr,
        retryAt: ($rat | todate)}
      + (if $u != "" then {actionsUrl: $u} else {} end)
      + (if $owed != "" then {batchChecks: true} else {} end)')"
}

# Collect failed or unrun test files from sa_tests() output ($1).
pa_failed_files() { # <wt.test>
  [ -s "$1" ] || return 0
  awk '/^-- (FAIL|timeout|notrun) .+$/ {
    f = $0; sub(/^-- (FAIL|timeout|notrun) /, "", f); if (f != "" && !seen[f]++) print f
  }' "$1"
}

# Run the selected test files fs[@] on GitHub Actions, with one retry alone for failed files.
# Populates caller's bad, recovered, failed, fat, PA_URL, PA_RECORDED.
# Returns 0 when tests completed (even with failures in bad[@]); returns 1 when waiting/privacy failed and recorded.
pushactions_run() {
  local cr machines mode at_once slug tip last='' quickwhy='' push_out push_rc=0 addr_out
  local flist sa_rc=0 SA_REC_FN=pa_rec PA_STATE='{"machine":{}}' PA_RUN='' PA_RUN_ID=''
  local SH_KIND=actions SH_NAME='GitHub Actions' SH_MACHINES='' SH_MISSING='' SH_WHY=''
  local CONVEYOR_SUITE_MODE CONVEYOR_SUITE_AT_ONCE CONVEYOR_SUITE_FILES
  local pushed_branch=0 retry_files=() f PA_CANCEL_SLUG='' PA_PUSH_URL='' cov_err='' del_err='' t_err='' fc='' rtmp=''
  local PA_OWNS_PUSHING=0 PA_OWNER_PID='' PA_OWNER_START='' PA_OWNER_JOB='' _pa_in_job=${CONVEYOR_PUSH_JOB:-}
  local -x CONVEYOR_PUSH_JOB
  if [ -n "${pproc:-}" ] && [ -n "$_pa_in_job" ]; then
    CONVEYOR_PUSH_JOB=$_pa_in_job
  else
    CONVEYOR_PUSH_JOB=${pproc:-$BASHPID}.${EPOCHREALTIME/[.,]/}
  fi
  PA_RECORDED=0
  PA_CHOSEN=${#fs[@]}

  pa_cleanup() {
    local d_rc=0 d_out=''
    [ -z "${flist:-}" ] || rm -f "$flist"
    [ -z "${rtmp:-}" ] || rm -f "$rtmp"
    if [ "${pushed_branch:-0}" != 0 ]; then
      d_out=$(pushactions_delete_branch "$MAIN" "$PA_PUSH_URL" 2>&1) || d_rc=$?
      [ -z "$d_out" ] || printf '%s\n' "$d_out" >&2
      pushed_branch=0
    fi
    if [ "${PA_OWNS_PUSHING:-0}" = 1 ]; then
      pushshut pa_remove_pushing || :
    fi
    trap - EXIT TERM INT
    [ "$d_rc" = 0 ] || del_err=$(sa_err_line "$d_out")
    return "$d_rc"
  }

  cr=$(ctl 2>/dev/null) || { pa_wait_fail "could not read control record"; return 1; }
  if ! packget test.fileCommand fc 2>/dev/null || [ -z "$fc" ]; then
    pa_wait_fail "test.fileCommand is not set in .conveyor/project.json"
    return 1
  fi
  machines=$(jq -r 'if .suiteMachine.kind == "actions" and (.suiteMachine.machines | type) == "number" and .suiteMachine.machines >= 1 then (.suiteMachine.machines | floor) else empty end' <<<"$cr" 2>/dev/null) || machines=''
  [ -n "$machines" ] || machines=${SUITEMACHINES:-12}
  at_once=$(jq -r 'if (.suiteAtOnce | type) == "number" and .suiteAtOnce >= 1 then (.suiteAtOnce | floor) else 2 end' <<<"$cr" 2>/dev/null) || at_once=2
  mode=parallel; [ "$at_once" -gt 1 ] || mode=serial
  SH_MACHINES=$machines

  # 1. Readiness check (reuses sa_check; never starts a probe or falls back to this machine).
  local chk_out chk_err chk_rc=0 chk_ef
  chk_ef=$(mktemp) || { pa_wait_fail "could not create temporary file for readiness check"; return 1; }
  chk_out=$(sa_check json --no-create 2>"$chk_ef") || chk_rc=$?
  chk_err=$(sa_err_line "$(cat "$chk_ef")")
  rm -f "$chk_ef"
  if [ "$chk_rc" != 0 ] || ! jq -e '.ok == true' <<<"$chk_out" >/dev/null 2>&1; then
    local gr
    gr=$(jq -r '[.needs[]? | select(.ok != true) | "\(.need): \(.detail)"] | join("; ")' <<<"$chk_out" 2>/dev/null) || gr=''
    [ -n "$gr" ] || gr=${chk_err:-"GitHub Actions is not ready"}
    pa_wait_fail "$gr"
    return 1
  fi

  slug=$(sa_repo_slug 2>&1) || { pa_wait_fail "$(sa_err_line "$slug")"; return 1; }

  # 2. Verify fetch and push address match (same guard as pushanyway), then run the privacy check before pushing.
  if ! quickaddr "$sha"; then
    pa_wait_fail "$quickwhy"
    return 1
  fi
  if ! t_err=$(pa_check_target "$ANYWAYADDR"); then
    pa_wait_fail "$t_err"
    return 1
  fi
  tip=$(pa_fetch_tip "$ANYWAYADDR" 2>/dev/null) || tip=''
  [ -z "$tip" ] || last=$(git -C "$wt" merge-base "$sha" "$tip" 2>/dev/null) || last=''
  if ! quickprivacy "$sha" "$wt" "$last"; then
    PA_RECORDED=1
    record "$c" "$n" push fail "$(jq -cn \
      --arg s "$sha" --argjson t $((SECONDS - took)) --arg r "the privacy check refused sending ${sha:0:12} to $PUSH_ACTIONS_BRANCH: $quickwhy" \
      --arg owed "$owed" \
      '{sha: $s, reason: $r, sec: $t, kind: "check", check: "privacy", failedChecks: ["privacy"], actions: true}
        + (if $owed != "" then {batchChecks: true} else {} end)')"
    return 1
  fi

  # 3. Push the tested commit to the temporary branch (no local pre-push hook) after re-verifying the remote address.
  if ! addr_out=$(addrsame "$wt" 2>&1); then
    pa_wait_fail "$(sa_err_line "$addr_out")"
    return 1
  fi
  PA_PUSH_URL=$ANYWAYADDR
  local PA_PLACE=''
  if ! t_err=$(pa_check_target "$PA_PUSH_URL"); then
    pa_wait_fail "$t_err"
    return 1
  fi
  # Record branch metadata under pushshut and install cleanup traps before git push starts, so push-stop during
  # git push always sees .actionsBranch and .actionsRemote. Pass PA_PUSH_URL via a mode-0600 file and exported env
  # (never argv) so credentials never appear in the process list.
  rtmp=$(umask 077 && mktemp) || { pa_wait_fail "could not create temporary file for GitHub Actions push record"; return 1; }
  printf '%s' "$PA_PUSH_URL" > "$rtmp"
  PA_CANCEL_SLUG=$slug
  trap 'if [ -n "${PA_RUN:-}" ]; then sa_cancel_run "$PA_CANCEL_SLUG" "$PA_RUN" >/dev/null 2>&1 || :; elif [ -n "${PA_RUN_ID:-}" ]; then sa_cancel_run_id "$PA_CANCEL_SLUG" "$PA_RUN_ID" >/dev/null 2>&1 || :; fi; pushactions_delete_branch "$MAIN" "$PA_PUSH_URL" || :; [ -z "${rtmp:-}" ] || rm -f "$rtmp"; [ -z "${flist:-}" ] || rm -f "$flist"; trap - EXIT TERM INT; exit 143' TERM
  trap 'if [ -n "${PA_RUN:-}" ]; then sa_cancel_run "$PA_CANCEL_SLUG" "$PA_RUN" >/dev/null 2>&1 || :; elif [ -n "${PA_RUN_ID:-}" ]; then sa_cancel_run_id "$PA_CANCEL_SLUG" "$PA_RUN_ID" >/dev/null 2>&1 || :; fi; pushactions_delete_branch "$MAIN" "$PA_PUSH_URL" || :; [ -z "${rtmp:-}" ] || rm -f "$rtmp"; [ -z "${flist:-}" ] || rm -f "$flist"; trap - EXIT TERM INT; exit 130' INT
  if ! pushshut pa_ensure_pushing \
    "$([ "$machines" -lt "${#fs[@]}" ] && echo "$machines" || echo "${#fs[@]}")" \
    "$slug" "$PUSH_ACTIONS_BRANCH" "$rtmp"; then
    rm -f "$rtmp"; rtmp=''
    trap - EXIT TERM INT
    pa_wait_fail "could not record $PUSH_ACTIONS_BRANCH before pushing"
    return 1
  fi
  rm -f "$rtmp"; rtmp=''
  push_out=$(pa_git "$wt" "$PA_PUSH_URL" '' push --no-verify --force @PA_PLACE@ "$sha:refs/heads/$PUSH_ACTIONS_BRANCH" 2>&1) || push_rc=$?
  if [ "$push_rc" != 0 ]; then
    [ "${PA_OWNS_PUSHING:-0}" != 1 ] || pushshut pa_remove_pushing || :
    trap - EXIT TERM INT
    push_out=${push_out//"$PA_PUSH_URL"/<remote>}
    push_out=$(printf '%s' "$push_out" | pa_redact)
    pa_wait_fail "could not push ${sha:0:12} to $PUSH_ACTIONS_BRANCH: $(sa_err_line "$push_out")"
    return 1
  fi
  pushed_branch=1

  # 4. Run exact selected files through sa_tests().
  flist="$wt.actions.files"
  printf '%s\n' "${fs[@]}" > "$flist" || {
    pa_cleanup || :
    pa_wait_fail "could not write test file list for GitHub Actions${del_err:+; $del_err}"
    return 1
  }
  pushprog "$(printf '%s\n' "${fs[@]}")" '' '' ''
  CONVEYOR_SUITE_FILE_MODE=1 CONVEYOR_SUITE_MODE=$mode CONVEYOR_SUITE_AT_ONCE=$at_once CONVEYOR_SUITE_FILES=$flist \
    sa_tests "$wt" '' || sa_rc=$?

  if [ -z "$PA_RUN" ] && [ "$sa_rc" != 0 ]; then
    local gr
    gr=$(sa_err_line "$(cat "$wt.test" 2>/dev/null)")
    [ -n "$gr" ] || gr="could not start the run on GitHub Actions"
    pa_cleanup || :
    pa_wait_fail "$gr${del_err:+; $del_err}"
    return 1
  fi
  if [ "${SH_MISSING:-}" = 1 ] || [ "$sa_rc" = 124 ]; then
    local gr
    gr=$(sa_err_line "$(cat "$wt.test" 2>/dev/null)")
    [ -n "$gr" ] || gr="could not read GitHub Actions results"
    pa_cleanup || :
    pa_wait_fail "$gr${del_err:+; $del_err}"
    return 1
  fi

  if ! cov_err=$(pa_check_coverage "$wt.test" "GitHub Actions" "${fs[@]}"); then
    pa_cleanup || :
    pa_wait_fail "$cov_err${del_err:+; $del_err}"
    return 1
  fi

  [ ! -f "$wt.test" ] || cat "$wt.test" >> "$wt.log"
  mapfile -t retry_files < <(pa_failed_files "$wt.test")

  # If exit was non-zero with no parsed failed files, treat as unreadable result (wait, never local fallback).
  if [ "$sa_rc" != 0 ] && [ "${#retry_files[@]}" = 0 ]; then
    local gr
    gr=$(sa_err_line "$(cat "$wt.test" 2>/dev/null)")
    [ -n "$gr" ] || gr="GitHub Actions exited $sa_rc with no failed test file named"
    pa_cleanup || :
    pa_wait_fail "$gr${del_err:+; $del_err}"
    return 1
  fi

  # 5. Retry failed files once alone on GitHub Actions.
  if [ "${#retry_files[@]}" != 0 ]; then
    local done_first=() first_bad r_rc=0 still=()
    first_bad=$(printf '%s\n' "${retry_files[@]}")
    for f in "${fs[@]}"; do
      grep -qxF -- "$f" <<<"$first_bad" || done_first+=("$f")
    done
    pushprog "$(printf '%s\n' "${fs[@]}")" "$(printf '%s\n' "${done_first[@]}")" "$first_bad" ''
    rm -rf "$wt.firstlog" && { [ ! -d "$wt.testlog" ] || mv "$wt.testlog" "$wt.firstlog"; }
    : > "$wt.rerun"
    for f in "${retry_files[@]}"; do
      printf 'fail\t%s\t\n' "$f" >> "$wt.rerun"
    done
    pushupdate retry "${retry_files[0]}"
    PA_STATE='{"machine":{}}' PA_RUN='' PA_RUN_ID=''
    r_rc=0
    CONVEYOR_SUITE_FILE_MODE=1 CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=1 \
      sa_tests "$wt" '' alone || r_rc=$?
    if { [ -z "$PA_RUN" ] && [ "$r_rc" != 0 ]; } || [ "${SH_MISSING:-}" = 1 ] || [ "$r_rc" = 124 ]; then
      local gr
      gr=$(sa_err_line "$(cat "$wt.test" 2>/dev/null)")
      [ -n "$gr" ] || gr="could not read GitHub Actions retry results"
      pa_cleanup || :
      pa_wait_fail "$gr${del_err:+; $del_err}"
      return 1
    fi
    if ! cov_err=$(pa_check_coverage "$wt.test" "GitHub Actions retry" "${retry_files[@]}"); then
      pa_cleanup || :
      pa_wait_fail "$cov_err${del_err:+; $del_err}"
      return 1
    fi
    local rstart
    rstart=$(wc -l < "$wt.log" 2>/dev/null || echo 0)
    [ ! -f "$wt.test" ] || cat "$wt.test" >> "$wt.log"
    mapfile -t still < <(pa_failed_files "$wt.test")
    if [ "$r_rc" != 0 ] && [ "${#still[@]}" = 0 ]; then
      local gr
      gr=$(sa_err_line "$(cat "$wt.test" 2>/dev/null)")
      [ -n "$gr" ] || gr="GitHub Actions retry exited $r_rc with no failed test file named"
      pa_cleanup || :
      pa_wait_fail "$gr${del_err:+; $del_err}"
      return 1
    fi
    retry=("${retry_files[@]}")
    bad=()
    recovered=()
    for f in "${retry_files[@]}"; do
      if grep -qxF -- "$f" <<<"$(printf '%s\n' "${still[@]}")"; then
        local fx=1
        ! grep -qxF -- "-- timeout $f" "$wt.test" 2>/dev/null || fx=124
        bad+=("$f")
        failed[$f]=$(pushcases "$wt" "$f" "$fx" "$rstart") \
          || { failed[$f]='[]'; echo "conveyor: cannot read which cases of $f failed on GitHub Actions, so the search matches the whole file" >&2; }
        fat[$f]='failed again when it ran alone on GitHub Actions'
      else
        recovered+=("$f")
      fi
    done
  else
    pushprog "$(printf '%s\n' "${fs[@]}")" "$(printf '%s\n' "${fs[@]}")" '' ''
  fi

  if ! pa_cleanup; then
    pa_wait_fail "${del_err:-could not delete temporary branch $PUSH_ACTIONS_BRANCH on $REMOTE}"
    return 1
  fi
  return 0
}
