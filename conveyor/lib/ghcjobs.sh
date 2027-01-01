# SPDX-License-Identifier: Apache-2.0
# The background jobs of `conveyor.sh github-checks` that the Board starts, and its reads: `start` sets up a workflow or
# has the agent write the deployment test, and goes on when the Board's page is closed; `state` says how far each is;
# `paths` and `secrets` give the choices and the missing keys of the dialogs. Sourced by commands/github-checks.sh, after
# lib/cardchecks.sh.
# One job a purpose (card, deploy), under the lock <purpose>-job.lock that its process holds until its end. Its record,
# <purpose>-job.json, says running from before the process starts; with that lock free, the process is gone.

ghc_job_file() { # <purpose>
  printf '%s/%s-job.json\n' "$(ghc_state_dir)" "$1"
}

ghc_job_set() { # <jq filter> [jq argument]...: changes the record of the job GHC_JOB
  local f new
  f=$(ghc_job_file "$GHC_JOB")
  new=$(jq -c "${@:2}" "$1" "$f") && ghc_save_state "$f" "$new" \
    || { echo "conveyor: github-checks: could not write $f" >&2; return 1; }
}

# ghc_setup() says each step it takes (ghc_step(), githubchecks.sh). With no file to add, the test run is its one step.
ghc_job_step() { # <pr|merge|wait|dispatch> <1 when this setup adds the file>
  local s
  case $1 in pr) s=add ;; merge | wait) s=merge ;; *) s=test ;; esac
  ghc_job_set '.step = $s | .adds = ($a == "1")' --arg s "$s" --arg a "$2"
}

# The job of <purpose> as it is: null when none was started. A record that says running while the lock is free is of a
# process that is gone. It is read again under the lock: the job can have ended between the two.
ghc_job_state() { # <purpose>
  local f fd out rc=0
  f=$(ghc_job_file "$1")
  [ -e "$f" ] || { printf 'null\n'; return 0; }
  if jq -e '.state == "running"' "$f" >/dev/null 2>&1 && { exec {fd}>>"${f%.json}.lock"; } 2>/dev/null; then
    if flock -n "$fd"; then
      out=$(jq -c 'if .state == "running" then .state = "failed" | .reason = "it stopped before it ended" else . end' "$f") || rc=1
    else
      out=$(jq -c . "$f") || rc=1
    fi
    exec {fd}>&-
  else
    out=$(jq -ce 'objects' "$f") || rc=1
  fi
  [ "$rc" = 0 ] || { echo "conveyor: github-checks: $f cannot be read" >&2; return 1; }
  printf '%s\n' "$out"
}

# The draft's hash is the one that ghc_setup() takes: the setup then adds the draft that the user saw, and no later one.
ghc_state_json() {
  local card deploy draft=null df yml hash
  card=$(ghc_job_state card) && deploy=$(ghc_job_state deploy) || return 1
  df=$(ghc_draft_file)
  if [ -e "$df" ]; then
    draft=$(jq -ce 'objects' "$df" 2>/dev/null) && yml=$(jq -er '.workflow | strings' <<<"$draft") && hash=$(printf '%s' "$yml" | p_sha256) \
      && draft=$(jq -c --arg h "$hash" '.hash = $h' <<<"$draft") || { echo "conveyor: github-checks: $df cannot be read" >&2; return 1; }
  fi
  jq -cn --argjson c "$card" --argjson d "$deploy" --argjson f "$draft" '{card: $c, deploy: $d, draft: $f}'
}

# The folders of the branch, each with a / at its end, and the files at its top, as `control card-checks paths` takes them.
ghc_paths_json() {
  local top dirs rev="refs/heads/$BRANCH"
  dirs=$(git -C "$MAIN" ls-tree -r -d -z --name-only "$rev" | jq -Rsc 'split("\u0000") | map(select(. != "") + "/")') \
    && top=$(git -C "$MAIN" ls-tree -z "$rev" | jq -Rsc 'split("\u0000") | map(select(test("^[0-9]+ blob ")) | sub("^[^\t]*\t"; ""))') \
    || { echo "conveyor: github-checks: could not read the folders of $BRANCH" >&2; return 1; }
  jq -cn --argjson d "$dirs" --argjson t "$top" '{paths: ($d + $t)}'
}

ghc_secrets_json() { # <write | use> [file]
  local slug yml host miss df
  slug=$(sa_repo_slug) || return 1
  if [ "$1" = write ]; then
    df=$(ghc_draft_file)
    yml=$(jq -er '.workflow | strings' "$df" 2>/dev/null) || { echo "conveyor: github-checks: no deploy draft found" >&2; return 1; }
  else
    yml=$(ghc_show_use deploy "$2" json) && yml=$(jq -r .content <<<"$yml") || return 1
  fi
  miss=$(ghc_missing_secrets "$slug" "$yml") || return 1
  ghpackhost host || { echo "conveyor: github-checks: could not read GitHub host from pack" >&2; return 1; }
  jq -cn --argjson m "$miss" --arg u "$(ghc_secrets_url "$host" "$slug")" '{missing: $m, url: $u}'
}

# Waits for the test run that ghc_setup() started, and fails with the reason in GHC_WHY unless it passed. A run that
# ended badly puts the setup back to its last step, so the next start makes a new run and no new pull request. After the
# time limit, the run can still go on or still come, so the next start makes a new one only once it is over
# (ghc_run_over()). After reads that failed or did not show the run, the next start reads the same run again.
# Once found (ghc_run_read()), the run is read by its GitHub id, by the next start too (ghc_run_found()).
# The time limit counts from the time the setup asked for the run (runAt), so the time GitHub takes to make it counts
# too. A success counts only when GitHub's own time of the run's end is in the limit, not the time of a read: a run can
# end late between two reads, or while no job was there to read it.
ghc_job_test() { # <purpose>
  local sf slug file at id gh got rid='' url='' status='' concl='' ended unseen=0 fails=0 poll=${CONVEYOR_GHCHECKS_POLL_SEC:-10} lim=${TEST_TIMEOUT:-3600} end
  sf=$(ghc_setup_file "$1")
  slug=$(sa_repo_slug) || return 1
  file=$(jq -r '.wfPath | split("/") | last' "$sf") && at=$(jq -er '.runAt | numbers' "$sf") && id=$(jq -er '.runId | strings' "$sf") \
    && gh=$(jq -r '.runGh // ""' "$sf") || { GHC_WHY="the test run is not on record"; ghc_job_retest "$sf"; return 1; }
  end=$((at + lim))
  while :; do
    if got=$(ghc_run_read "$slug" "$file" "$id" "$gh"); then
      fails=0
      { IFS= read -r rid; IFS= read -r url; IFS= read -r status; IFS= read -r concl; IFS= read -r ended; } <<<"$got"
      if [ -z "$rid" ]; then
        unseen=$((unseen + 1))
        [ "$unseen" -lt "$GHC_RUN_TRIES" ] || [ "$EPOCHSECONDS" -ge "$end" ] \
          || { GHC_WHY="GitHub took the start of $file but does not show its test run yet; Try again looks for the same run"; return 1; }
      else
        [ "$rid" = "$gh" ] || ghc_run_found "$sf" "$id" "$rid" || return 1
        gh=$rid
        ghc_job_set '.url = $u' --arg u "$url" || return 1
      fi
      if [ "$status" = completed ]; then
        [ "$concl" != success ] || [ "$ended" -gt "$end" ] || return 0
        GHC_WHY="the test run of $file ended as ${concl:-no result}"
        if [ "$concl" = success ]; then
          GHC_WHY="the test run of $file passed, but only after the time limit of a test run, $lim s (testTimeout)"
        elif [ "$concl" = failure ] || [ "$concl" = timed_out ]; then
          cc_fetch_failure "$slug" "$rid"
          GHC_WHY="the test run of $file failed at $CC_FAIL_JOB, $CC_FAIL_STEP"
        fi
        ghc_job_retest "$sf"
        return 1
      fi
    else
      fails=$((fails + 1))
      [ "$fails" -lt "$CC_READ_FAIL_LIMIT" ] || { GHC_WHY="the test run of $file could not be read: $(sa_err_line "$got")"; return 1; }
    fi
    if [ "$EPOCHSECONDS" -ge "$end" ]; then
      GHC_WHY="the test run of $file did not end in $lim s (testTimeout)"
      [ -z "$gh" ] || GHC_WHY+="; it $(sa_cancel_run "$slug" "$gh")"
      ghc_run_void "$sf" || GHC_WHY+="; $sf could not be written"
      return 1
    fi
    sleep "$poll"
  done
}

ghc_job_retest() { # <setup file>
  local new
  new=$(jq -c '.step = "dispatch"' "$1") && ghc_save_state "$1" "$new" || GHC_WHY+="; $1 could not be written"
}

ghc_job_run() { # <purpose> <setup | write> [mode] [arg]
  local GHC_JOB=$1 GHC_WHY='' GHC_NO_TARGET='' err rc=0 state=done why='' wf=''
  err=$(ghc_state_dir)/$1-job.err
  if [ "$2" = write ]; then
    ghc_show_deploy_write 2>"$err" || rc=$?
    [ -z "$GHC_NO_TARGET" ] || { state=no_target why=$GHC_NO_TARGET rc=0; }
  else
    { ghc_setup "$1" "$3" "${4:-}" && ghc_job_test "$1" && wf=$(jq -er '.wfPath' "$(ghc_setup_file "$1")") \
      && bash "$HERE/conveyor.sh" control "$1-checks" workflow "$wf"; } 2>"$err" || rc=$?
  fi
  cat "$err" >&2
  if [ "$rc" != 0 ]; then
    state=failed
    why=${GHC_WHY:-$(sed -n 's/^conveyor: \(github-checks[^:]*: \)\{0,1\}//p' "$err" | tail -n 3 | paste -sd ' ' -)}
    [ -n "$why" ] || why=$(sa_err_line "$(cat "$err")")
    [ -n "$why" ] || why="it ended with exit $rc and gave no reason"
  fi
  rm -f "$err"
  ghc_job_set '.state = $s | .reason = $w | .workflow = (if $f == "" then .workflow else $f end) | .endedAt = $t' \
    --arg s "$state" --arg w "${why:0:600}" --arg f "$wf" --arg t "$(clock)"
}

ghc_job_start() { # <card | deploy> <setup | write> [mode] [arg]
  local f fd r sf step=write
  [ "$2" = write ] || step=add
  f=$(ghc_job_file "$1")
  mkdir -p "${f%/*}" && { exec {fd}>>"${f%.json}.lock"; } 2>/dev/null \
    || { echo "conveyor: github-checks: the lock ${f%.json}.lock could not be opened; nothing started" >&2; return 1; }
  # A read of the state holds the lock for a moment.
  flock -w 3 "$fd" || { echo "conveyor: github-checks: a job for the $1 checks is running already; nothing started" >&2; return 2; }
  # Only the setup that failed, started again as it was, goes on with its test run. The run of a setup before this one
  # tested the code of its day, so its result does not count for this one.
  sf=$(ghc_setup_file "$1")
  if [ "$2" = setup ] && [ -s "$sf" ] \
    && ! jq -e --arg m "${3:-}" --arg a "${4:-}" '.kind == "setup" and .state != "done" and .mode == $m and .arg == $a' "$f" >/dev/null 2>&1; then
    ghc_run_void "$sf" || { echo "conveyor: github-checks: nothing started" >&2; return 1; }
  fi
  r=$(jq -cn --arg p "$1" --arg k "$2" --arg m "${3:-}" --arg a "${4:-}" --arg s "$step" --arg t "$(clock)" \
    '{purpose: $p, kind: $k, mode: $m, arg: $a, state: "running", step: $s, adds: true, reason: "", url: null, workflow: null, startedAt: $t, endedAt: null}') \
    && ghc_save_state "$f" "$r" || { echo "conveyor: github-checks: could not write $f; nothing started" >&2; return 1; }
  # The runner holds no descriptor of this process's but the lock: the Board's ssh ends with this process, not with it.
  ( trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2; cc_gh ghc_job_run "$@" ) > "${f%.json}.log" 2>&1 < /dev/null 8>&- &
  if [ "$2" = write ]; then echo "conveyor: started the agent that writes the deployment test"
  else echo "conveyor: started the setup of the $1 checks"; fi
}

ghc_owner() { # <subcommand>
  owneronly github-checks 2>/dev/null && return 0
  echo "conveyor: github-checks $1 is refused from a card session or Foreman; nothing changed" >&2
  return 2
}
