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

# Remove the temporary branch conveyor/push-test from $REMOTE. Returns 0 when deleted or already absent, 1 on failure.
pushactions_delete_branch() { # [<worktree>]
  local w=${1:-$MAIN} out rc=0
  out=$(git -C "$w" push --no-verify --delete "$REMOTE" "$PUSH_ACTIONS_BRANCH" 2>&1) || rc=$?
  if [ "$rc" = 0 ] || [[ $out == *"remote ref does not exist"* ]]; then
    return 0
  fi
  echo "conveyor: could not delete temporary branch $PUSH_ACTIONS_BRANCH on $REMOTE: $(sa_err_line "$out")" >&2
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

# Update $PUSHING with GitHub Actions metadata (called directly and via SA_REC_FN from sa_relrec()).
pa_push_patch() { # <jq filter> [<jq args>...]
  local t=$PUSHING.$BASHPID f=$1
  shift
  [ -s "$PUSHING" ] && [ "$(jq -r '.pid' "$PUSHING" 2>/dev/null)" = "${pproc:-$BASHPID}" ] || return 0
  jq -c "$@" "$f" "$PUSHING" > "$t" && mv -f "$t" "$PUSHING" \
    || { echo "conveyor: could not update $PUSHING for GitHub Actions push tests" >&2; rm -f "$t"; }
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
  local pushed_branch=0 retry_files=() f PA_CANCEL_SLUG='' cov_err='' del_err=''
  PA_RECORDED=0
  PA_CHOSEN=${#fs[@]}

  pa_cleanup() {
    local d_rc=0 d_out=''
    [ -z "${flist:-}" ] || rm -f "$flist"
    if [ "${pushed_branch:-0}" != 0 ]; then
      d_out=$(pushactions_delete_branch "$MAIN" 2>&1) || d_rc=$?
      [ -z "$d_out" ] || printf '%s\n' "$d_out" >&2
      pushed_branch=0
    fi
    trap - EXIT TERM INT
    [ "$d_rc" = 0 ] || del_err=$(sa_err_line "$d_out")
    return "$d_rc"
  }

  cr=$(ctl 2>/dev/null) || { pa_wait_fail "could not read control record"; return 1; }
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
  tip=$(prfetch 2>/dev/null) || tip=''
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
  push_out=$(git -C "$wt" push --no-verify --force "$REMOTE" "$sha:refs/heads/$PUSH_ACTIONS_BRANCH" 2>&1) || push_rc=$?
  if [ "$push_rc" != 0 ]; then
    pa_wait_fail "could not push ${sha:0:12} to $PUSH_ACTIONS_BRANCH: $(sa_err_line "$push_out")"
    return 1
  fi
  pushed_branch=1
  pa_push_patch '.actions = true | .actionsMachines = $m | .actionsSlug = $s | .actionsBranch = $b' \
    --argjson m "$([ "$machines" -lt "${#fs[@]}" ] && echo "$machines" || echo "${#fs[@]}")" \
    --arg s "$slug" --arg b "$PUSH_ACTIONS_BRANCH"
  PA_CANCEL_SLUG=$slug
  trap 'if [ -n "${PA_RUN:-}" ]; then sa_cancel_run "$PA_CANCEL_SLUG" "$PA_RUN" >/dev/null 2>&1 || :; elif [ -n "${PA_RUN_ID:-}" ]; then sa_cancel_run_id "$PA_CANCEL_SLUG" "$PA_RUN_ID" >/dev/null 2>&1 || :; fi; pushactions_delete_branch "$MAIN" || :; trap - EXIT TERM INT; exit 143' TERM
  trap 'if [ -n "${PA_RUN:-}" ]; then sa_cancel_run "$PA_CANCEL_SLUG" "$PA_RUN" >/dev/null 2>&1 || :; elif [ -n "${PA_RUN_ID:-}" ]; then sa_cancel_run_id "$PA_CANCEL_SLUG" "$PA_RUN_ID" >/dev/null 2>&1 || :; fi; pushactions_delete_branch "$MAIN" || :; trap - EXIT TERM INT; exit 130' INT

  # 4. Run exact selected files through sa_tests().
  flist="$wt.actions.files"
  printf '%s\n' "${fs[@]}" > "$flist" || {
    pa_cleanup || :
    pa_wait_fail "could not write test file list for GitHub Actions${del_err:+; $del_err}"
    return 1
  }
  pushprog "$(printf '%s\n' "${fs[@]}")" '' '' ''
  CONVEYOR_SUITE_MODE=$mode CONVEYOR_SUITE_AT_ONCE=$at_once CONVEYOR_SUITE_FILES=$flist \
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
    CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=1 \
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
