# SPDX-License-Identifier: Apache-2.0
# The deployment test of a release: the workflow the control record names (deployChecksWorkflow) runs on GitHub on the
# commit to release, once the suite passed there, and only its pass lets release() (commands/release-prep.sh) go on.
# reldeploy() starts it, or takes the kept pass of that commit, or goes on with a run that a killed release left. Its
# wait lets the release hold go (relholdlet(), lib/push.sh): cards land and pushes run. A commit that landed meanwhile
# has no pass, so the release is then refused. It keeps the release lock, as the suite does: an engine restart waits for
# it (relunder(), lib/pick.sh), and a second release is refused. A release-prep is not: it runs beside the wait
# (relbeside(), below).
# The test's record: $CARDS/release/deploy.json, which keeps a pass for its commit, and a copy as deploy in the run's
# record (run.json), which the Board shows: {workflow, repo, sha, conveyorRun (the release run's id, which the workflow
# gets as conveyor_run), runId, url, status: running, passed, failed, cancelled, timed out or unverified (no result that
# counts), done and of (its jobs), job and step (the one that runs, or that failed), reason, startedAt (epoch), ended,
# by, anyway and allow (the owner's choices of that release, which its retry keeps: who made them, else "", whether it
# went over a red suite, and the full ids of the commits of --allow-commit), reused (true on a release that took a kept
# pass)}.
# A test that did not pass leaves the release refused: nothing starts it again by itself, as relfixes()
# (lib/fulltest.sh) restarts a failed suite alone. `release-run deploy again` does (reldeployagain(), below).
# Sourced by commands/release-prep.sh.

declare -F cc_gh >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/cardchecks.sh" || return 1

# The test's record RD made what jq gives of it, in both places.
rd_put() { # <jq arguments and the filter>
  local f=$CARDS/release/deploy.json d
  d=$(jq -c "$@" <<<"$RD") && printf '%s\n' "$d" > "$f.new" && mv -f "$f.new" "$f" && relrec --argjson d "$d" '.deploy = $d' && RD=$d
}
rd_no() { echo "conveyor: release: refused, nothing tagged or released: the deployment test $1" >&2; return 1; } # <why>
# The end of the test, with a status that is no pass: kept, and said with the run's link.
rd_fail() { # <status> <reason> [job] [step]
  local why=$2${3:+ (job $3${4:+, step $4})}
  rd_put --arg st "$1" --arg r "$2" --arg j "${3:-}" --arg s "${4:-}" --arg t "$(clock)" \
    '.status = $st | .reason = $r | .ended = $t | .job = $j | .step = $s' || why+="; this result could not be written to its record"
  rd_no "$why$(jq -r 'if .url == "" then "" else ": \(.url)" end' <<<"$RD")"
}

# The run of RD on GitHub, as GitHub gives it: by its id, which GitHub gave at the start, else (a release killed before it
# wrote that id) by the release's id in the run's title. {} when GitHub lists none. Never by the commit alone: a run
# that a person started on it would then be judged, or cancelled, as the release's.
rd_run() {
  local repo ep resp
  repo=$(jq -r .repo <<<"$RD") && ep=$(jq -r 'if .runId != "" then "runs/\(.runId)" else "workflows/\(.workflow | split("/") | last)/runs?event=workflow_dispatch&per_page=100" end' <<<"$RD") || return 1
  resp=$(</dev/null cc_gh gh_run --timeout 20 api "repos/$repo/actions/$ep" 2>&1) || { printf '%s\n' "$resp"; return 1; }
  jq -ce --slurpfile d <(printf '%s' "$RD") '$d[0] as $d | if has("workflow_runs") | not then select(.id | numbers)
    else [.workflow_runs[] | select((.display_title // "") | contains($d.conveyorRun))] | first // {} end' <<<"$resp" 2>&1
}

# Cancels the run of RD. 1, with why in RDERR, when it can go on; 2, with why too, when GitHub lists no run of it.
rd_cancel() {
  local rid run='' slug i
  rid=$(jq -r .runId <<<"$RD") && slug=$(jq -r .repo <<<"$RD") || { RDERR='its record could not be read'; return 1; }
  for ((i = 0; i < CC_START_TRIES; i++)); do
    [ -z "$rid" ] || break
    [ $i = 0 ] || sleep 1 # sleep: GitHub lists a run a moment after its start, and gives no event
    run=$(rd_run) && rid=$(jq -r '.id // ""' <<<"$run") || rid=''
  done
  if [ "$run" = '{}' ]; then RDERR='could not be cancelled: GitHub lists no run of it'; return 2; fi
  [ -n "$rid" ] || { RDERR="could not be cancelled: $(sa_err_line "$run")"; return 1; }
  RDERR=$(cc_gh sa_cancel_run "$slug" "$rid") && return 0
  # GitHub refuses the cancel of a run that has ended.
  RD=$(jq -c --arg r "$rid" '.runId = $r' <<<"$RD")
  run=$(rd_run) && jq -e '.status == "completed"' <<<"$run" > /dev/null 2>&1
}

# `release-run stop` (releasestop(), lib/fulltest.sh), holding the release lock: cancels the deployment test of the run
# it stopped. 1 when the run on GitHub can go on: its record then stays running, and the next release goes on with it or
# cancels it.
relstopdeploy() { # <the run's pid> <its since>
  local RD RDERR=''
  RD=$(jq -ce --argjson p "$1" --arg s "$2" 'select(.pid == $p and .since == $s) | .deploy | objects | select(.status == "running")' "$RELRUN" 2>/dev/null) || return 0
  rd_cancel || { echo "conveyor: release-run stop: the release run is stopped, but not its deployment test on GitHub, which $RDERR$(jq -r 'if .url == "" then "" else ": \(.url)" end' <<<"$RD")" >&2; return 1; }
  rd_put --arg t "$(clock)" '.status = "cancelled" | .reason = "stopped by the owner" | .ended = $t' \
    || { echo "conveyor: release-run stop: the deployment test is cancelled on GitHub, but its record could not be written" >&2; return 1; }
  echo "conveyor: release-run: the deployment test is cancelled on GitHub"
}

# For release-prep, refused the release lock (rellock(), releasego(), commands/release-prep.sh): the lock of a
# release-prep that runs beside a release, release/prep.lock, its descriptor in RELPREPLK. 1: the run that holds the
# release lock does not wait on its deployment test, or a release-prep runs beside it already. What must stay true: the
# two never write one record (relbesiderec()), nor use the checkout or release/wt at the same time. Each works only
# holding RELHOLD, which the release lets go for its wait alone (reldeploy()): a wait that ends after the look here makes
# this release-prep wait for the release's end (relhold(), lib/push.sh), and one that ends later waits for this one's.
RELPREPLK=''
relbeside() {
  local p
  p=$(jq -er 'select(.step == "release" and .ended == null and .deploy.status == "running") | .pid | numbers' "$RELRUN" 2>/dev/null) && relalive "$p" && ! relheld || return 1
  { exec {RELPREPLK}>>"$CARDS/release/prep.lock"; } 2>/dev/null || return 1
  flock -n "$RELPREPLK" || { exec {RELPREPLK}>&-; return 1; }
}
# This process's run record is that of the release-prep beside a release, not the release's.
relbesiderec() { RELBESIDE=$CARDS/release/prep.json RELRUN=$CARDS/release/prep.json; }
# For releasestop() (lib/fulltest.sh): the run to stop is the release-prep beside a release: no live run of <version>
# (any, with none given) has the release's record, and that release-prep is one.
relstopbeside() { # [<version>]
  local p q='select((.ended == null or .coverage == "running") and ($v == "" or .version == $v)) | .pid | numbers'
  ! { p=$(jq -er --arg v "${1:-}" "$q" "$RELRUN" 2>/dev/null) && relalive "$p"; } \
    && p=$(jq -er --arg v "${1:-}" "$q" "$CARDS/release/prep.json" 2>/dev/null) && relalive "$p" && relbesiderec
}

# A jq filter: the record of a `release` that ended with a deployment test that did not pass, else nothing.
RDFAILED='objects | select(.kind == "release" and .step == "release" and (.ended | type) == "string" and (.deploy | type) == "object"
  and (.deploy.status | IN("failed", "cancelled", "timed out", "unverified")))'
# `release-run deploy again [<version>]`, the Board's Run it again: the release that its deployment test stopped, run
# again, which starts one new test. With no <version>, the last release run's. Each fact is read under the release lock
# (releasego(), commands/release-prep.sh), so a second press while the first one's run goes on is refused there.
reldeployagain() { # [<version>]
  local v=${1:-}
  [ -n "$v" ] || v=$(jq -er 'objects | select(.kind == "release") | .version | strings' "$RELRUN" 2>/dev/null) \
    || { echo "conveyor: release-run deploy again: no release has run; nothing started" >&2; return 1; }
  releasego "$v" again
}
# For releasego(), holding the release lock: how that release runs again. RDSHA: the commit tested, when $BRANCH, here
# and at the remote, is still there: release runs alone on it, over its red suite again when RDBY names who released over
# it. '' when a card landed since, as its fix does: the new commit needs its own suite, then its own test. RDOWN: the
# --allow-commit arguments of that release with their --by, on either commit, as they name pushed commits.
rd_again() { # <version>
  local r wf at own
  RDSHA='' RDBY='' RDOWN=()
  r=$(jq -ce --arg v "$1" "$RDFAILED"' | select(.version == $v)' "$RELRUN" 2>/dev/null) \
    || { echo "conveyor: release-run deploy again: the last release run is not one of $1 that its deployment test stopped; nothing started: \`conveyor.sh release-run $1\` starts a release" >&2; return 1; }
  own=$(jq -r '.deploy | (.by | strings) as $by | [.allow[] | "--allow-commit", .] | if . == [] then empty else (.[], "--by", $by) end' <<<"$r" 2>/dev/null) \
    || { echo "conveyor: release-run deploy again: the record of $1 does not have the owner's choices for that release (by, allow); nothing started: \`conveyor.sh release-run $1\` starts a release" >&2; return 1; }
  [ -z "$own" ] || mapfile -t RDOWN <<<"$own"
  # Said here at once; one cleared after this read is refused by reldeploy().
  wf=$(ctl) && wf=$(jq -r '.deployChecksWorkflow // ""' <<<"$wf") || { echo "conveyor: release-run deploy again: the control record could not be read; nothing started" >&2; return 1; }
  [ -n "$wf" ] || { echo "conveyor: release-run deploy again: no deployment workflow is chosen now, so there is no test to run; nothing started: \`conveyor.sh control deploy-checks workflow\` chooses one" >&2; return 1; }
  at=$(relhead) || return 1 # it said why
  RDSHA=$(jq -r .deploy.sha <<<"$r")
  if [ "$RDSHA" = "$at" ] && [ "$at" = "$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}")" ]; then RDBY=$(jq -r '.deploy | if .anyway then .by else "" end' <<<"$r"); else RDSHA=''; fi
}

# The gate, after the suite and before anything is merged or tagged (release-run skip bypasses it). 0: no workflow is
# chosen, or its run passed on <commit>, which is still the checkout's. In a retry of the test, no workflow is a refusal:
# the owner can clear it while the retry's suite runs, and the release would then go out with no test.
reldeploy() { # <commit> <its branch on GitHub> [1: a retry, `release-run deploy again`]
  local sha=$1 ref=$2 wf raw slug yml='' info id rc f=$CARDS/release/deploy.json RD='' RDERR='' was=new now own
  [ -z "${RELSKIP:-}" ] || return 0
  raw=$(ctl) && wf=$(jq -r '.deployChecksWorkflow // ""' <<<"$raw") || { rd_no "could not start: the control record could not be read"; return 1; }
  if [ -z "$wf" ]; then
    [ -n "${3:-}" ] || return 0
    rd_no "could not run again: no deployment workflow is chosen now. \`conveyor.sh release-run $(jq -r .version "$RELRUN")\` releases without the test"; return 1
  fi
  slug=$(sa_repo_slug 2>&1) || { rd_no "could not start: $(sa_err_line "$slug")"; return 1; }
  if [ -e "$f" ]; then
    RD=$(cat "$f") && was=$(jq -er --arg s "$sha" --arg w "$wf" --arg r "$slug" 'if .status != "running" and .status != "passed" then "new"
      elif .sha == $s and .workflow == $w and .repo == $r then .status elif .status == "running" then "other" else "new" end' <<<"$RD" 2>/dev/null) \
      || { rd_no "could not start: the record of the last one, $f, could not be read; remove it to run a new test"; return 1; }
  fi
  if [ "$was" = passed ]; then
    rd_put '.reused = true' || { rd_no "passed on ${sha:0:12} before, but the run's record could not be written"; return 1; }
    echo "conveyor: release: the deployment test passed on ${sha:0:12} already ($(jq -r .url <<<"$RD")); it is not run again"; return 0
  fi
  # One that GitHub lists no run of most likely never started (its release was killed first): said, and passed over.
  if [ "$was" = other ]; then
    rd_cancel; rc=$?; id=$(jq -r '.sha[0:12]' <<<"$RD")
    [ $rc != 1 ] || { rd_no "could not start: the one an earlier release left on $id $RDERR"; return 1; }
    [ $rc != 2 ] || echo "conveyor: release: the deployment test an earlier release left on $id $RDERR" >&2
  fi
  yml=$(cc_gh ghc_fetch_file "$slug" "$sha" "$wf" 2>&1) || { rd_no "could not start: $(sa_err_line "${yml#conveyor: github-checks: }")"; return 1; }
  # allow: release()'s full ids, not the short ones the owner typed, which a later commit can make ambiguous for a retry.
  own=(--arg by "$RELBY" --argjson any "$([ -n "$RELANY" ] && echo true || echo false)" --argjson allow "$(jq -nc '$ARGS.positional' --args "${allow[@]}")")
  if [ "$was" = running ]; then # an earlier release started it: the owner's choices are this one's
    rd_put "${own[@]}" '. + {by: $by, anyway: $any, allow: $allow}' || { rd_no "still runs, but its record could not be written"; return 1; }
  else
    info=$(printf '%s' "$yml" | ghc_yaml inspect "${wf##*/}" 2>&1) || { rd_no "could not start: $wf on ${sha:0:12} could not be read: $(sa_err_line "$info")"; return 1; }
    jq -e '.needsChange == false' <<<"$info" > /dev/null \
      || { rd_no "could not start: $wf on ${sha:0:12} has no workflow_dispatch with the input conveyor_run, or no run-name; \`conveyor.sh github-checks setup deploy use ${wf##*/}\` adds them"; return 1; }
    id=$(jq -er '"release-\(.version)-\(.pid)-\(.since | gsub("[-:]"; ""))"' "$RELRUN") || { rd_no "could not start: the run's record could not be read"; return 1; }
    # Written before the start, so a stop, or the next release, finds the run whenever this process ends.
    RD='{}'
    rd_put --arg w "$wf" --arg r "$slug" --arg s "$sha" --arg id "$id" "${own[@]}" \
      '{workflow: $w, repo: $r, sha: $s, conveyorRun: $id, runId: "", url: "", status: "running", done: 0, of: 0, job: "", step: "", reason: "", startedAt: (now | floor), ended: null, by: $by, anyway: $any, allow: $allow}' \
      || { rd_no "could not start: its record could not be written"; return 1; }
    # GitHub starts a workflow on a branch, never on a commit, so the branch must still be at the commit: a pull request
    # merged on GitHub during the suite would else be deployed. The release hold still stands, so no push of ours moves
    # it between this read and the start; rd_wait() cancels a run on another commit.
    now=$(sa_uri "$ref" 2>&1) && now=$(</dev/null cc_gh gh_run --timeout 20 api "repos/$slug/git/ref/heads/$now" 2>&1) && now=$(jq -er '.object.sha | strings' <<<"$now" 2>&1) \
      || { rd_fail unverified "could not start: the head of $ref on GitHub could not be read: $(sa_err_line "$now")"; return 1; }
    [ "$now" = "$sha" ] || { rd_fail unverified "could not start: $ref on GitHub is at ${now:0:12} now, not at ${sha:0:12}, which the suite tested: run the release again"; return 1; }
    now=$(cc_gh ghc_dispatch "$slug" "$wf" "$yml" "$ref" "$id" "$sha" details 2>&1) || { rd_fail unverified "could not start: $(sa_err_line "${now#conveyor: github-checks: }")"; return 1; }
    # With no id in the answer (an older GitHub server), rd_run() finds the run by its title, or the wait refuses.
    if id=$(jq -er '.workflow_run_id | numbers' <<<"$now" 2>/dev/null); then
      rd_put --arg i "$id" --argjson r "$now" '.runId = $i | .url = ($r.html_url // "")' \
        || { cc_gh sa_cancel_run "$slug" "$id" >&2; rd_no "was stopped: its record could not be written"; return 1; }
    fi
  fi
  echo "conveyor: release: the deployment test, ${wf##*/}, $([ "$was" = running ] && echo 'still runs' || echo 'runs') on GitHub on ${sha:0:12}; cards land meanwhile"
  relholdlet || { rd_no "runs, but the release hold could not be let go for its wait"; return 1; }
  rd_wait || return 1
  ! relpreps || echo "conveyor: release: the deployment test passed; the release goes on once the release-prep beside it ends"
  relholdtake release || { rd_no "passed on ${sha:0:12}, but the release hold could not be taken again"; return 1; }
  now=$(git rev-parse -q --verify HEAD) || now=''
  [ "$now" = "$sha" ] || { relrec '.moved = true'; rd_no "passed on ${sha:0:12}, but $BRANCH is now at ${now:0:12}: a card landed, and that commit has no pass; press Run again on the new main"; return 1; }
  # A release-prep beside the wait posts its suite's result on this commit too, before it lets the hold go: the status is
  # read again under the hold. --anyway goes over a failed suite, so it needs no pass.
  if [ -z "$RELANY" ]; then
    now=$(relsuitestate "$sha") && [ -n "$now" ] || { rd_no "passed on ${sha:0:12}, but the conveyor/release-suite status of that commit could not be read again after the wait: run the release again"; return 1; }
    [ "$now" = success ] || { rd_no "passed on ${sha:0:12}, but the newest conveyor/release-suite status of that commit is $now, not success: run the release again, which runs the suite"; return 1; }
  fi
  echo "conveyor: release: the deployment test passed on ${sha:0:12} ($(jq -r .url <<<"$RD"))"
}

# Reads the run of RD until it ends, or until the time limit of a test run (testTimeout) since its start. 0 only for a
# pass that counts. Uses reldeploy()'s sha, slug, yml and wf.
rd_wait() {
  local lim=${TEST_TIMEOUT:-3600} poll=${CONVEYOR_RELDEPLOY_POLL_SEC:-20} fails=0 unseen=0 from left run jobs rid head
  from=$(jq .startedAt <<<"$RD")
  while :; do
    jobs='[]' rid=''
    if run=$(rd_run) && { [ "$run" = '{}' ] || { rid=$(jq -r .id <<<"$run") && head=$(jq -r .head_sha <<<"$run") && jobs=$(cc_gh sa_api_pages "repos/$slug/actions/runs/$rid/jobs?per_page=100" jobs 2>&1) \
      || { run=$jobs; false; }; }; }; then
      fails=0
      if [ -z "$rid" ]; then
        unseen=$((unseen + 1))
        [ "$unseen" -lt "$CC_START_TRIES" ] || { rd_fail unverified "cannot be followed: GitHub gave no id of its run, and lists no run of ${wf##*/} with this release's id in its name (run-name: \${{ inputs.conveyor_run }})"; return 1; }
      else
        rd_put --slurpfile r <(printf '%s' "$run") --slurpfile j <(printf '%s' "$jobs") '$r[0] as $r | $j[0] as $j | ($j | map(select(.status == "in_progress")) | first) as $n
          | .runId = ($r.id | tostring) | .url = ($r.html_url // "") | .done = ($j | map(select(.status == "completed")) | length) | .of = ($j | length)
          | .job = ($n.name // "") | .step = (($n.steps // []) | map(select(.status == "in_progress")) | first | .name // "")' \
          || { cc_gh sa_cancel_run "$slug" "$rid" >&2; rd_no "was stopped: its record could not be written"; return 1; }
        [ "$head" = "$sha" ] || { rd_cut unverified "ran on ${head:0:12}, not on ${sha:0:12}: the branch moved on GitHub"; return 1; }
        if [ "$(jq -r .status <<<"$run")" = completed ]; then rd_judge; return; fi
      fi
    else
      fails=$((fails + 1))
      [ "$fails" -lt "$CC_READ_FAIL_LIMIT" ] || { rd_cut unverified "could not be read $fails times in a row: $(sa_err_line "$run")"; return 1; }
    fi
    left=$((from + lim - EPOCHSECONDS))
    [ "$left" -gt 0 ] || { rd_cut 'timed out' "went past the time limit of a test run, $lim s (testTimeout)"; return 1; }
    sleep "$((poll < left ? poll : left))" # sleep: GitHub gives no event to wait for; the last read is at the time limit
  done
}
# The failed job and step of the run <rid>, into the caller's job and step, which stay as they are when GitHub gives none.
rd_where() {
  cc_fetch_failure "$slug" "$rid"
  [ "$CC_FAIL_JOB" != 'unknown job' ] || return 0
  job=$CC_FAIL_JOB step=$CC_FAIL_STEP
  [ "$step" != 'unknown step' ] || step=''
}
# Cancels the run and ends the test: what became of the cancel is said with the reason. A job that failed before is
# named, else the one that ran.
rd_cut() { # <status> <reason>
  local job step
  { IFS= read -r job; IFS= read -r step; } < <(jq -r '.job, .step' <<<"$RD")
  [ -z "$rid" ] || rd_where
  rd_cancel || { rd_fail "$1" "$2, and it $RDERR" "$job" "$step"; return; }
  rd_fail "$1" "$2" "$job" "$step"
}
# The end of the run <run> with its <jobs> (rd_wait()'s). A green run counts only when no job or step of it was passed
# over that can be the deployment (pylib/ghchecks_skips.py).
rd_judge() {
  local concl ended out st job='' step=''
  concl=$(jq -r '.conclusion // "no result"' <<<"$run") && ended=$(jq -er '.updated_at | fromdateiso8601' <<<"$run") \
    || { rd_fail unverified "ended, but its end could not be read"; return 1; }
  [ "$concl" = success ] || rd_where
  [ $((ended - from)) -le "$lim" ] || { rd_fail 'timed out' "ended as $concl after the time limit of a test run, $lim s (testTimeout)" "$job" "$step"; return 1; }
  if [ "$concl" = success ]; then
    out=$(jq -cn --rawfile w <(printf '%s' "$yml") --slurpfile j <(printf '%s' "$jobs") '{workflow: $w, jobs: $j[0]}' | PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.ghchecks_skips 2>&1) \
      && st=$(jq -r .ok <<<"$out" 2>/dev/null) || { rd_fail unverified "ended green, but its jobs could not be checked: $(sa_err_line "$out")"; return 1; }
    { IFS= read -r concl; IFS= read -r job; IFS= read -r step; } < <(jq -r '.reason, .job, .step | gsub("[\r\n]+"; " ")' <<<"$out")
    [ "$st" = true ] || { rd_fail unverified "ended green on ${sha:0:12}, but it does not show that the deployment ran: $concl" "$job" "$step"; return 1; }
    rd_put --arg t "$(clock)" '.status = "passed" | .ended = $t' || { rd_no "passed, but its record could not be written"; return 1; }
    return 0
  fi
  case $concl in
    failure | startup_failure) rd_fail failed "failed on ${sha:0:12}" "$job" "$step" ;;
    cancelled) rd_fail cancelled "was cancelled on GitHub on ${sha:0:12}" "$job" "$step" ;;
    timed_out) rd_fail 'timed out' "went past its time limit on GitHub on ${sha:0:12}" "$job" "$step" ;;
    *) rd_fail unverified "ended as $concl on ${sha:0:12}" "$job" "$step" ;;
  esac
}
