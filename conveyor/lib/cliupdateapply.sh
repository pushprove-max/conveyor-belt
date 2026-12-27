# SPDX-License-Identifier: Apache-2.0
# Detached host-locked CLI updater worker (`cu_update()`, `cu_worker()`).
# Sourced statically by commands/clis.sh after lib/cliupdate.sh.

_cu_build_worker_state() { # <job_json> <state> <to_ver> <smoke_ok> <smoke_detail> <models_count> <err> <done_at>
  local job=$1 st=$2 to_v=$3 smoke_ok=$4 smoke_det=$5 mcnt=$6 err=$7 done_at=$8 now
  now=$(_cu_now_utc)
  jq -cn --argjson j "$job" --arg st "$st" --arg tv "$to_v" --argjson so "$smoke_ok" \
    --arg sd "$smoke_det" --argjson mc "$mcnt" --arg e "$err" --arg ua "$now" --arg da "$done_at" '
    def sorn: if . == "" then null else . end;
    {jobId: $j.jobId, cli: $j.cli, state: $st, path: $j.path, fromVersion: ($j.fromVersion | sorn),
     toVersion: ($tv | sorn), method: $j.method, forced: $j.forced,
     smokeOk: $so, smokeDetail: ($sd | sorn), modelsCount: $mc,
     error: ($e | sorn), startedAt: $j.startedAt, updatedAt: $ua, completedAt: ($da | sorn)}'
}

_cu_check_cli_arg() { # <cli>
  [[ ${1:-} =~ ^[a-z]+$ && " $CLINAMES " == *" $1 "* ]]
}

cu_update() {
  local cli='' force=0 as_json=0 bin path rp ver busy busy_unknown bc bp
  local cached='' expected_latest='' job_id started job init wstate
  while [ $# -gt 0 ]; do
    case $1 in
      --force) force=1; shift ;;
      --json) as_json=1; shift ;;
      -*) echo "usage: conveyor.sh clis update <cli> [--force] [--json]" >&2; return 2 ;;
      *) [ -z "$cli" ] || { echo "usage: conveyor.sh clis update <cli> [--force] [--json]" >&2; return 2; }; cli=$1; shift ;;
    esac
  done
  _cu_check_cli_arg "$cli" || { echo "usage: conveyor.sh clis update <cli> [--force] [--json]" >&2; return 2; }
  _cu_effective_path
  bin=${CLIBIN[$cli]:-$cli}
  path=$(_cu_find_bin "$CU_EFF_PATH" "$bin") || path=''
  rp=''; [ -z "$path" ] || rp=$(p_realpath "$path")
  ver=$(_cu_version_of "$CU_EFF_PATH" "$bin" "$path")
  _cu_detect_install "$CU_EFF_PATH" "$cli" "$bin" "$path" "$rp"
  if [ "$CU_CAN_UPDATE" != true ]; then
    if [ "$as_json" = 1 ]; then
      jq -cn --arg c "$cli" --arg m "$CU_METHOD" --arg mr "$CU_MANUAL_REASON" --arg mc "$CU_MANUAL_CMD" \
        '{ok: false, error: "manual", cli: $c, method: $m, manualReason: (if $mr == "" then null else $mr end), manualCommand: (if $mc == "" then null else $mc end)}'
    else
      echo "conveyor: cannot auto-update $cli: $CU_MANUAL_REASON" >&2
    fi
    return 2
  fi
  _cu_no_symlink "$CU_LOCK" lock || return 1
  _cu_no_symlink "$CU_STATE" state || return 1
  _cu_no_symlink "$CU_HIST" history || return 1
  mkdir -p "$MACH" || return 1
  # Hold the lock FD across busy scan, job/state writes, and worker spawn so the lock hands off with zero gap.
  local lfd='' job_file=''
  exec {lfd}>>"$CU_LOCK" || return 1
  if ! flock -n "$lfd"; then
    exec {lfd}>&-
    wstate=$(_cu_state_read 2>/dev/null) || wstate=null
    if [ "$as_json" = 1 ]; then
      jq -cn --arg c "$cli" --arg lf "$CU_LOCK" --argjson w "$wstate" \
        '{ok: false, error: "locked", cli: $c, lockFile: $lf, worker: $w}'
    else
      echo "conveyor: a CLI update is already running ($CU_LOCK)" >&2
    fi
    return 4
  fi
  busy=$(_cu_busy_scan "$(jq -cn --arg c "$cli" --arg b "$bin" --arg p "$path" --arg r "$rp" '{($c): {bin: $b, path: $p, realPath: $r}}')")
  busy_unknown=$(jq -r '.busyUnknown' <<<"$busy")
  bc=$(jq -c --arg c "$cli" '.byCli[$c].busyCards // []' <<<"$busy")
  bp=$(jq -c --arg c "$cli" '.byCli[$c].busyProcesses // []' <<<"$busy")
  if [ "$force" = 0 ] && { [ "$busy_unknown" = true ] || [ "$bc" != '[]' ] || [ "$bp" != '[]' ]; }; then
    exec {lfd}>&-
    if [ "$as_json" = 1 ]; then
      jq -cn --arg c "$cli" --argjson bu "$busy_unknown" --argjson bc "$bc" --argjson bp "$bp" \
        '{ok: false, error: "busy", cli: $c, busyUnknown: $bu, busyCards: $bc, busyProcesses: $bp, requiresForce: true}'
    else
      echo "conveyor: $cli is busy (or process scan failed); pass --force to override" >&2
    fi
    return 3
  fi
  cached=$(_cu_cache_read "$(_cu_cache_path)" 2>/dev/null) || cached=''
  [ -z "$cached" ] || expected_latest=$(jq -r --arg c "$cli" '.entries[$c].latest // ""' <<<"$cached")
  job_id="cu-${EPOCHSECONDS}-$$-${RANDOM}"
  started=$(_cu_now_utc)
  job=$(jq -cn --arg jid "$job_id" --arg c "$cli" --arg b "$bin" --arg p "$path" --arg rp "$rp" \
    --arg fv "$ver" --arg m "$CU_METHOD" --arg px "$CU_PREFIX" --arg pk "$CU_PKG" \
    --arg bn "$CU_BREW_NAME" --arg bk "$CU_BREW_KIND" --arg ep "$CU_EFF_PATH" --arg ps "$CU_PATH_SOURCE" \
    --arg el "$expected_latest" --argjson f "$([ "$force" = 1 ] && echo true || echo false)" --arg sa "$started" \
    --argjson cmd "$(printf '%s\0' "${CU_UPD_CMD[@]}" | jq -Rsc 'split("\u0000") | .[:-1]')" \
    --argjson env "$(if [ ${#CU_UPD_ENV[@]} -gt 0 ]; then printf '%s\0' "${CU_UPD_ENV[@]}" | jq -Rsc 'split("\u0000") | .[:-1]'; else echo '[]'; fi)" \
    '{jobId: $jid, cli: $c, bin: $b, path: $p, realPath: $rp, fromVersion: $fv, method: $m,
      prefix: $px, package: $pk, brewName: $bn, brewKind: $bk, effPath: $ep, pathSource: $ps,
      expectedLatest: $el, forced: $f, startedAt: $sa, updateCmd: $cmd, updateEnv: $env}') || { exec {lfd}>&-; return 1; }
  init=$(_cu_build_worker_state "$job" starting '' null '' null '' '') || { exec {lfd}>&-; return 1; }
  job_file=$(mktemp "$MACH/cli-update.job.XXXXXX") || { exec {lfd}>&-; return 1; }
  chmod 600 "$job_file" || { rm -f "$job_file"; exec {lfd}>&-; return 1; }
  printf '%s\n' "$job" > "$job_file" || { rm -f "$job_file"; exec {lfd}>&-; return 1; }
  _cu_state_write "$init" || { rm -f "$job_file"; exec {lfd}>&-; return 1; }
  (
    exec </dev/null >>"$CU_LOG" 2>&1 8>&-
    [ -z "${LOGFD:-}" ] || eval "exec ${LOGFD}>&-"
    CONVEYOR_MAIN=$MAIN CONVEYOR_CU_LOCK_FD=$lfd p_execsid "$BASH" "$HERE/conveyor.sh" clis _worker "$job_file"
  ) &
  disown $! 2>/dev/null || :
  exec {lfd}>&-
  if [ "$as_json" = 1 ]; then
    jq -cn --arg jid "$job_id" --arg c "$cli" --arg p "$path" --arg fv "$ver" --arg m "$CU_METHOD" \
      --argjson f "$([ "$force" = 1 ] && echo true || echo false)" \
      --arg lf "$CU_LOCK" --arg sf "$CU_STATE" --arg hf "$CU_HIST" \
      '{ok: true, jobId: $jid, cli: $c, state: "starting", path: $p,
        fromVersion: (if $fv == "" then null else $fv end), method: $m, forced: $f,
        lockFile: $lf, stateFile: $sf, historyFile: $hf}'
  else
    echo "conveyor: CLI update started for $cli ($job_id); state in $CU_STATE"
  fi
}

_cu_finish_worker() { # <job_json> <status> <to_ver> <smoke_ok> <smoke_detail> <models_count> <err> <tail>
  local job=$1 st=$2 to_v=$3 smoke_ok=$4 smoke_det=$5 mcnt=$6 err=$7 tail_s=$8 done_at hist_entry state_json
  done_at=$(_cu_now_utc)
  hist_entry=$(jq -cn --argjson j "$job" --arg ts "$done_at" --arg tv "$to_v" --arg st "$st" \
    --argjson so "$smoke_ok" --arg sd "$smoke_det" --argjson mc "$mcnt" --arg ot "$tail_s" --arg err "$err" '
    def sorn: if . == "" then null else . end;
    {jobId: $j.jobId, ts: $ts, cli: $j.cli, path: $j.path, fromVersion: ($j.fromVersion | sorn),
     toVersion: ($tv | sorn), method: $j.method, status: $st, forced: $j.forced,
     smokeOk: $so, smokeDetail: ($sd | sorn), error: ($err | sorn), modelsCount: $mc, outputTail: $ot}') || return 1
  # Record history before publishing the terminal state so readers observing done/failed always see the entry.
  _cu_history_append "$hist_entry" || return 1
  state_json=$(_cu_build_worker_state "$job" "$st" "$to_v" "$smoke_ok" "$smoke_det" "$mcnt" "$err" "$done_at") || return 1
  _cu_state_write "$state_json"
}

cu_worker() { # <job_file>
  local job_file=${1:-} job='' lfd='' out_file='' upd_rc=0 tail_s='' new_path='' to_ver='' from_ver=''
  local cli bin path eff expected_latest smoke_out='' smoke_ok=false smoke_det='' model_err='' mcnt=null
  local -a cmd=() env_arr=()
  _cu_no_symlink "$CU_LOCK" lock || return 1
  _cu_no_symlink "$CU_STATE" state || return 1
  _cu_no_symlink "$CU_HIST" history || return 1
  mkdir -p "$MACH" || return 1
  if [[ ${CONVEYOR_CU_LOCK_FD:-} =~ ^[0-9]+$ ]] && [ "$CONVEYOR_CU_LOCK_FD" -ge 3 ] && flock -n "$CONVEYOR_CU_LOCK_FD" 2>/dev/null; then
    lfd=$CONVEYOR_CU_LOCK_FD
    unset CONVEYOR_CU_LOCK_FD
  else
    unset CONVEYOR_CU_LOCK_FD
    exec {lfd}>>"$CU_LOCK" || return 1
    if ! flock -n "$lfd"; then
      exec {lfd}>&-
      echo "conveyor: a CLI update is already running ($CU_LOCK)" >&2
      return 4
    fi
  fi
  if [ -z "$job_file" ] || [ ! -f "$job_file" ] || [ -L "$job_file" ]; then
    exec {lfd}>&-
    return 1
  fi
  job=$(<"$job_file")
  rm -f "$job_file"
  jq -e 'type == "object" and (.updateCmd | type == "array" and length > 0)' <<<"$job" >/dev/null 2>&1 || { exec {lfd}>&-; return 1; }
  cli=$(jq -r '.cli' <<<"$job")
  bin=$(jq -r '.bin' <<<"$job")
  path=$(jq -r '.path' <<<"$job")
  eff=$(jq -r '.effPath' <<<"$job")
  from_ver=$(jq -r '.fromVersion // ""' <<<"$job")
  expected_latest=$(jq -r '.expectedLatest // ""' <<<"$job")
  mapfile -d '' -t cmd < <(jq -rj '.updateCmd[] + "\u0000"' <<<"$job")
  mapfile -d '' -t env_arr < <(jq -rj '(.updateEnv // [])[] + "\u0000"' <<<"$job")
  _cu_state_write "$(_cu_build_worker_state "$job" updating '' null '' null '' '')" || { exec {lfd}>&-; return 1; }
  out_file=$(mktemp "$MACH/cli-update.out.XXXXXX") || { exec {lfd}>&-; return 1; }
  (
    eval "exec ${lfd}>&-"
    export PATH="$eff"
    if [ ${#env_arr[@]} -gt 0 ]; then
      exec env "${env_arr[@]}" timeout -k 5 "$CU_UPDATE_TIMEOUT" "${cmd[@]}"
    else
      exec timeout -k 5 "$CU_UPDATE_TIMEOUT" "${cmd[@]}"
    fi
  ) >"$out_file" 2>&1 </dev/null || upd_rc=$?
  tail_s=$(_cu_sanitize_text "$CU_TAIL_MAX" <"$out_file")
  rm -f "$out_file"
  if [ "$upd_rc" != 0 ]; then
    local emsg="update command exited $upd_rc"
    [ "$upd_rc" != 124 ] && [ "$upd_rc" != 137 ] || emsg="update timed out after ${CU_UPDATE_TIMEOUT}s"
    _cu_finish_worker "$job" failed '' null '' null "$emsg" "$tail_s"
    exec {lfd}>&-
    return 1
  fi
  _cu_state_write "$(_cu_build_worker_state "$job" verifying '' null '' null '' '')" || { exec {lfd}>&-; return 1; }
  new_path=$(_cu_find_bin "$eff" "$bin") || new_path=''
  if [ -z "$new_path" ] || [ "$new_path" != "$path" ]; then
    _cu_finish_worker "$job" failed '' null '' null \
      "effective PATH resolved ${new_path:-nothing} after update instead of $path" "$tail_s"
    exec {lfd}>&-
    return 1
  fi
  to_ver=$(_cu_version_of "$eff" "$bin" "$new_path")
  if [ -z "$to_ver" ]; then
    _cu_finish_worker "$job" failed '' null '' null "could not read version from $new_path after update" "$tail_s"
    exec {lfd}>&-
    return 1
  fi
  if [ -n "$expected_latest" ]; then
    if ! req_vge "$to_ver" "$expected_latest"; then
      _cu_finish_worker "$job" failed "$to_ver" null '' null \
        "binary at $new_path reported $to_ver after update (expected at least $expected_latest)" "$tail_s"
      exec {lfd}>&-
      return 1
    fi
  elif [ -n "$from_ver" ] && req_vge "$from_ver" "$to_ver"; then
    _cu_finish_worker "$job" failed "$to_ver" null '' null \
      "binary at $new_path reported $to_ver after update (expected newer than $from_ver; no cached latest version)" "$tail_s"
    exec {lfd}>&-
    return 1
  fi
  local smoke_rc=0
  smoke_out=$(eval "exec ${lfd}>&-"; PATH="$eff" CONVEYOR_MAIN="$MAIN" "$BASH" "$HERE/conveyor.sh" clis --smoke "$cli" 2>&1 </dev/null) || smoke_rc=$?
  smoke_det=$(printf '%s' "$smoke_out" | _cu_sanitize_text 1024 | awk 'NR > 1 { printf "; " } { printf "%s", $0 }')
  [ "$smoke_rc" != 0 ] || smoke_ok=true
  if ! mcnt=$(eval "exec ${lfd}>&-"; PATH="$eff" climodels "$cli" count 2>&1 </dev/null); then
    model_err=$(printf '%s' "$mcnt" | _cu_sanitize_text 1024)
    tail_s=$(printf '%s\n%s' "$tail_s" "$model_err" | _cu_sanitize_text "$CU_TAIL_MAX")
    mcnt=null
  fi
  if [ "$smoke_ok" != true ]; then
    tail_s=$(printf '%s\n--- smoke ---\n%s' "$tail_s" "$smoke_out" | _cu_sanitize_text "$CU_TAIL_MAX")
    _cu_finish_worker "$job" failed "$to_ver" false "$smoke_det" "$mcnt" "post-update smoke check failed for $cli" "$tail_s"
    exec {lfd}>&-
    return 1
  fi
  _cu_finish_worker "$job" "done" "$to_ver" true "$smoke_det" "$mcnt" "$model_err" "$tail_s"
  exec {lfd}>&-
}
