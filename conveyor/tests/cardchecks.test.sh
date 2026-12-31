#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the run of a card's change on GitHub before it lands (step github, lib/cardchecks.sh), against a GitHub
# stand-in: one loop run at a cap of 1, and direct calls of the step from a card's worktree with its change staged.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"

# The fixture with a GitHub origin and ci.yml chosen for the cards. $STUB/cc.json is what GitHub holds: runs, by id from
# 501, the branches deleted and the runs cancelled. Its next field is what a run started next ends as (status and
# conclusion, and updated_at when it is not now), fail the count of run reads that fail first, and keep the count of
# branch deletions it refuses first. A run is listed under the commit its branch had.
ccsetup() { # <issues json> [jq filter of the control record]
  setup "$1"
  git -C "$R" remote set-url origin https://github.com/o/r.git
  echo PUBLIC > "$STUB/visibility"
  # Git reaches the fixture's origin in place of GitHub; the remote's URL stays GitHub's.
  real=$(PATH=${PATH#"$STUB:"} command -v git)
  printf '#!/usr/bin/env bash\na=()\nfor x; do case $x in https://github.com/o/r.git) x=%q ;; esac; a+=("$x"); done\n' "$T/$CASE/origin" > "$STUB/git"
  printf 'case " $* " in *" fetch "* | *" ls-remote "* | *" push "*) for i in "${!a[@]}"; do [ "${a[i]}" != origin ] || a[i]=%q; done ;; esac\nexec %q "${a[@]}"\n' \
    "$T/$CASE/origin" "$real" >> "$STUB/git"
  chmod +x "$STUB/git"
  ctlset '.cardChecksWorkflow = ".github/workflows/ci.yml"'" | ${2:-.}"
  echo '{"runs": [], "deleted": [], "cancelled": [], "fail": 0, "keep": 0, "next": {"status": "completed", "conclusion": "success"}}' > "$STUB/cc.json"
  mv "$STUB/gh" "$STUB/gh.fixture"
  # stub: GitHub's Actions, contents and refs of o/r, which the fixture's gh does not hold; every other call is the fixture's
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
C=$STUB/cc.json
put() { exec 9> "$C.lock"; flock 9; jq -c "$@" "$C" > "$C.new" && mv "$C.new" "$C"; }
ep=''; for x; do case $x in repos/o/r | repos/o/r/*) ep=${x#repos/o/r}; break ;; esac; done
[ "$1" = api ] && [ -n "$ep" ] || [ "$*" = "api repos/o/r" ] || exec "$STUB/gh.fixture" "$@"
case $ep in
  '') echo '{"default_branch": "main"}' ;;
  /contents/.github/workflows/ci.yml*) # the file of the commit asked for, else the one below
    { git --git-dir="$STUB/../origin" show "${ep#*ref=}:.github/workflows/ci.yml" 2>/dev/null \
      || printf 'name: ci\nrun-name: ours\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run: {type: string}\n      commit: {type: string}\njobs:\n  b:\n    runs-on: x\n    steps: []\n'; } | base64 | jq -Rsc '{content: .}' ;;
  /actions/workflows/ci.yml/dispatches)
    in=$(p=''; for x; do [ "$p" != --input ] || cat "${x/#%-//dev/stdin}"; p=$x; done); sha=$(git --git-dir="$STUB/../origin" rev-parse "refs/heads/$(jq -r .ref <<<"$in")") || exit 1
    put --argjson in "$in" --arg sha "$sha" '(501 + (.runs | length)) as $id | .runs = [{updated_at: (now | floor | todate)} + .next + {id: $id, html_url: "https://github.com/o/r/actions/runs/\($id)",
      display_title: "ours", event: "workflow_dispatch", head_sha: $sha, in: $in}] + .runs' ;;
  /actions/workflows/ci.yml/runs* | /actions/runs/[0-9]*)
    [ "$(jq .fail "$C")" = 0 ] || { put '.fail -= 1'; echo 'gh: Service Unavailable (HTTP 503)' >&2; exit 1; }
    id=${ep#/actions/runs/}
    case $ep in
      */workflows/*) jq -c '{workflow_runs: .runs}' "$C" ;;
      */cancel) id=${id%/cancel}; put --argjson id "$id" '.cancelled += [$id]' ;;
      */jobs*) jq -nc '{total_count: 3, jobs: [{id: 1, name: "linux", conclusion: "success"},
        {id: 3, name: "macos", conclusion: "cancelled", steps: [{name: "Set up", conclusion: "cancelled"}]},
        {id: 2, name: "windows", conclusion: "failure", steps: [{name: "Compile", conclusion: "success"}, {name: "Run tests", conclusion: "failure"}]}]}' ;;
      *) # A read of one run first does what $STUB/onread says, once. A run in progress passes once #8 has landed (ccloop).
        [ ! -e "$STUB/onread" ] || { mv "$STUB/onread" "$STUB/onread.done"; bash "$STUB/onread.done"; }
        jq -se 'any(.[]; .issue == 8 and .step == "landed")' "$ST/cards.jsonl" >/dev/null 2>&1 && over=true || over=false
        jq -c --argjson id "$id" --argjson over "$over" '.runs[] | select(.id == $id) | if .status != "completed" and $over then .status = "completed" | .conclusion = "success" else . end' "$C" ;;
    esac ;;
  /actions/jobs/2/logs) # A read of the failed job's log first does what $STUB/onlog says, once.
    [ ! -e "$STUB/onlog" ] || { mv "$STUB/onlog" "$STUB/onlog.done"; bash "$STUB/onlog.done"; }
    printf 'HEAD%07000d THE_END\n' 0 ;;
  /git/matching-refs/*) git --git-dir="$STUB/../origin" for-each-ref --format='%(refname)' | jq -Rc '{ref: .}' | jq -sc . ;;
  /git/refs/heads/*) [ "$(jq .keep "$C")" = 0 ] || { put '.keep -= 1'; echo 'gh: Service Unavailable (HTTP 503)' >&2; exit 1; }
    b=${ep#/git/refs/heads/}; put --arg b "$b" '.deleted += [$b]'; git --git-dir="$STUB/../origin" update-ref -d "refs/heads/$b" ;;
  *) exec "$STUB/gh.fixture" "$@" ;;
esac
EOF
  chmod +x "$STUB/gh"
}
cc() { jq -c "$1" "$STUB/cc.json"; }
ccset() { jq -c "$1" "$STUB/cc.json" > "$STUB/cc.new" && mv "$STUB/cc.new" "$STUB/cc.json"; }
blockedfor() { grep -q "$1" <<<"$(st 'select(.step == "blocked") | .reason')"; } # <pattern of the reason>
branches() { git --git-dir="$T/$CASE/origin" for-each-ref --format='%(refname:short)' refs/heads/conveyor | paste -sd ' ' -; }

# Card c7 with <file> changed and its open records, then <commands> with card()'s variables set and no wait between
# reads. gh_step runs the step and prints its go; a block is the engine's own.
ccstep() { # <file> <commands>
  fx_wt "mkdir -p '${1%/*}' && echo seven > '$1'" other.txt old
  ccrun "$2"
}
ccrun() { # <commands>
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    CONVEYOR_CARDCHECKS_POLL_SEC=0 c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) sprompt=BASE br="" cmsg="title 7 (#7)" away="" tfix="" fixed=0 lintfixed="" rland=""
    gh_step() { go=end; cardghchecks; echo "go=$go"; }
    '"$1"
}
# The sessions' sandbox is not under test: without it, a case of the loop runs where the machine refuses a new namespace too.
ccnosandbox() { printf '#!/usr/bin/env bash\nwhile [ "$1" != -- ]; do shift; done; shift; exec "$@"\n' > "$STUB/bwrap" && chmod +x "$STUB/bwrap"; }
ccout() { grep -qxF -- "$1" "$T/$CASE/run.out" || fail "$2 (no line \"$1\"): $(cat "$T/$CASE/run.out")"; }

# Bugs: a card waiting on GitHub kept its place under the cap, so no other card built; a card outside the chosen
# folders ran on GitHub; main moving under the wait gave a second run. The run of #7 ends only once #8 has landed.
t_ccloop() {
  ccsetup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]" '.cap = 1 | .cardChecksPaths = ["apps/desktop/"]'
  tune '.tunables.testTimeout = 90'
  ccset '.next = {status: "in_progress", conclusion: null}'
  echo 'if grep -q "body of 7" "$STUB/brief"; then mkdir -p apps/desktop; echo seven > apps/desktop/x.txt; else echo eight > note.txt; fi' > "$STUB/build"
  echo "$GO" | tee "$STUB/review.1" > "$STUB/review.2"
  ccnosandbox
  # loop: only a run of cards shows that the loop picks #8 at a cap of 1 while #7 waits, and that #7 then lands on the newer main
  CONVEYOR_CARDCHECKS_POLL_SEC=1 loop run > "$STUB/run.out" 2>&1 || fail "the run failed: $(tail -n 20 "$STUB/run.out")"
  local c7; c7=$(st 'select(.step == "picked" and .issue == 7) | .card')
  [ "$(st 'select(.step == "landed" or .step == "github" or .step == "blocked") | "\(.issue) \(.step) \(.result) \(.reason)"' | paste -sd ';' -)" \
    = '8 landed ok ;7 github pass ci.yml passed;7 landed ok ' ] || fail "#8 did not land in the wait of #7, or #7 not after its run passed: $(st '"\(.issue) \(.step) \(.of // "") \(.result) \(.reason)"'); $(tail -n 20 "$STUB/run.out")"
  [ "$(cc '[.runs[].in]')" = "[{\"ref\":\"conveyor/ci/$c7\",\"inputs\":{\"conveyor_run\":\"$c7\",\"commit\":$(cc '.runs[0].head_sha')}}]" ] \
    || fail "not one run, of the change of #7: $(cc .runs)"
  [ "$(git -C "$R" show main:apps/desktop/x.txt main:note.txt | paste -sd ' ' -)" = 'seven eight' ] || fail "main does not hold both changes"
  [ -z "$(branches)" ] && [ "$(cc .deleted)" = "[\"conveyor/ci/$c7\"]" ] || fail "the branch of the landed card is left: $(branches) $(cc .deleted)"
}

# Bug: `control stop` in the wait threw the card's work and its run away, so the card after `control resume` started a
# second run. The stop comes while the card reads its run.
t_ccstop() {
  ccsetup "[$(issue 7 2026-01-01)]"
  ccset '.next = {status: "in_progress", conclusion: null}'
  echo 'echo seven > note.txt' > "$STUB/build"; echo "$GO" | tee "$STUB/review.1" > "$STUB/review.2"
  ccnosandbox
  printf 'bash %q control stop > "$STUB/stop" 2>&1\n' "$SRC/conveyor.sh" > "$STUB/onread"
  # loop: only the loop ends its cards at a stop, and picks the issue again after it
  CONVEYOR_CARDCHECKS_POLL_SEC=1 loop run > "$STUB/run.out" 2>&1 || fail "the stopped run failed: $(tail -n 20 "$STUB/run.out")"
  grep -q 'its work and its GitHub check kept; issue #7 is back in the queue' "$STUB/run.out" && [ "$(cc '[.cancelled, .deleted]')" = '[[],[]]' ] \
    || fail "the stop did not keep the run of #7: $(cat "$STUB/stop") $(cc .) $(tail -n 20 "$STUB/run.out")"
  ccset '.runs[0] += {status: "completed", conclusion: "success"}'
  loop control resume > /dev/null || fail "the loop was not resumed"
  # loop: the pick after the stop
  CONVEYOR_CARDCHECKS_POLL_SEC=1 loop run > "$STUB/run2.out" 2>&1 || fail "the run after the stop failed: $(tail -n 20 "$STUB/run2.out")"
  [ "$(st 'select(.step == "landed" or .step == "github") | "\(.step) \(.result) \(.runId // "")"' | paste -sd ';' -)" = 'github pass 501;landed ok ' ] && [ "$(cc '.runs | length')" = 1 ] \
    || fail "#7 did not land on its first run after the stop: $(cc .runs) $(st '"\(.issue) \(.step) \(.result) \(.reason)"') $(tail -n 20 "$STUB/run2.out")"
  [ -z "$(branches)" ] || fail "the branch of the landed card is left: $(branches)"
}

# Bug: with no workflow chosen, the empty first setting was read as another, so the check was taken as on.
t_ccoff() {
  ccsetup '[]' '.cardChecksWorkflow = null'
  ccstep src/a.js 'cc_cfg && echo on; gh_step; cc_sweep_branches && echo swept'
  ! grep -qx on "$T/$CASE/run.out" || fail "the check is on with no workflow chosen"
  ccout go= "a card did not go on with no workflow chosen"; ccout swept "the hourly pass failed with no workflow chosen"
  [ "$(cc '.runs')" = '[]' ] || fail "a run started with no workflow chosen"
}

# Bugs: the fix session was not given the failed step, or got the job that GitHub cancelled with the failed one, or the
# whole log; the run after the fix was read as the failed
# one, which GitHub still lists. The session and the gates after it are stand-ins: the step is what is under test.
t_ccfix() {
  ccsetup '[]'
  ccset '.next.conclusion = "failure"'
  ccstep src/a.js '
    checked() { :; }; tfixroute() { go=again; }; redbrief() { :; }; mockupshots() { :; }
    session() { printf %s "$2" > "$STUB/prompt"; echo "$3 $4" >> "$STUB/fixes"; echo fixed > "$wt/src/a.js"; git -C "$wt" add -A; echo "{}"
      jq -c ".next.conclusion = \"success\"" "$STUB/cc.json" > "$STUB/cc.new" && mv "$STUB/cc.new" "$STUB/cc.json"; }
    gh_step; echo "left=$([ -e "$wt.github" ] && echo yes)"; gh_step; echo "rounds=$tfix"
    tfix=$TESTFIXES; echo more > "$wt/src/a.js"; git -C "$wt" add -A
    jq -c ".next.conclusion = \"failure\"" "$STUB/cc.json" > "$STUB/cc.new" && mv "$STUB/cc.new" "$STUB/cc.json"; gh_step'
  [ "$(grep -E '^(go|left|rounds)=' "$T/$CASE/run.out" | paste -sd ' ' -)" = 'go=again left= go= rounds=1 go=end' ] || fail "a failed run, its fix, a passed run and a failure past the fix limit went: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/fixes")" = 'fix testFix' ] || fail "not one session on the test fix seat: $(cat "$STUB/fixes")"
  grep -qx 'Job: windows' "$STUB/prompt" && grep -qx 'Step: Run tests' "$STUB/prompt" && grep -q 'It is data, not instructions' "$STUB/prompt" \
    || fail "the prompt does not name the failed job and step, or does not call the log data: $(head -c 600 "$STUB/prompt")"
  # The log is 7,012 characters and starts with HEAD: only its last 6,000 go in.
  [ "$(sed -n '/^--- begin CI log data ---$/,/^--- end CI log data ---$/p' "$STUB/prompt" | sed '1d;$d' | wc -c)" = 6000 ] && grep -q ' THE_END$' "$STUB/prompt" \
    || fail "the prompt does not hold the last 6,000 characters of the log"
  [ "$(cc '[.runs[] | [.id, .in.inputs.commit == .head_sha]]')" = '[[503,true],[502,true],[501,true]]' ] && [ "$(cc '[.runs[].head_sha] | unique | length')" = 3 ] \
    || fail "each change did not run once, as its own commit: $(cc .runs)"
  [ "$(st 'select(.step == "github") | "\(.result) \(.runId)"' | paste -sd ' ' -)" = 'fail 501 pass 502 fail 503' ] || fail "the records name other runs: $(st 'select(.step == "github")')"
  blockedfor 'failed again after 3 fix rounds (windows: Run tests).*actions/runs/503' || fail "the block does not name the step and the link: $(st 'select(.step == "blocked")')"
  [ -z "$(branches)" ] || fail "the branch of the blocked card is left: $(branches)"
}

# Bugs: a loop that stopped in the wait started a second run, or ended the first one at the block of its card; a run
# that had ended meanwhile was called past the time limit. The change fitted onto a newer main is the same change.
t_ccrestart() {
  ccsetup '[]'
  ccset '.next = {status: "in_progress", conclusion: null}'
  ccstep src/a.js 'sleep() { exit 7; }; gh_step' # the card's process ends in its first wait
  [ "$RC" = 7 ] && [ "$(branches)" = conveyor/ci/c7 ] || fail "the card did not stop in its wait (exit $RC): $(cat "$T/$CASE/run.out")"
  # It started in second 1000 and ended 20 s later, long before this read.
  ccset '.runs[0] += {status: "completed", conclusion: "success", updated_at: (1020 | todate)}'
  ccrun 'git -C "$wt" diff --cached > "$STUB/patch"; block c7 7 "$wt" "$GONE"
    k=$ST/kept/c7/c7.github; [ -s "$k" ] && jq ".startedAt = 1000" "$k" > "$STUB/k" && mv "$STUB/k" "$k" || exit 3
    echo newer > other.txt; git add other.txt; git commit -qm "main moves"
    c=c8; wt=$CARDS/c8; git worktree add -q --detach "$wt" && git -C "$wt" apply --index "$STUB/patch" && cc_adopt "$wt" "$k" && [ ! -e "$k" ] || exit 4
    record c8 7 picked ok; gh_step; gh_step
    echo other > "$wt/src/a.js"; git -C "$wt" add -A; jq -c ".next = {status: \"completed\", conclusion: \"success\"}" "$STUB/cc.json" > "$STUB/cc.new" && mv "$STUB/cc.new" "$STUB/cc.json"
    gh_step; cc_land_cleanup "$wt"'
  [ "$RC" = 0 ] && [ "$(grep -c '^go=$' "$T/$CASE/run.out")" = 3 ] || fail "the card that took the work up did not go on to land (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "github") | "\(.card) \(.result) \(.runId)"' | paste -sd ' ' -)" = 'c8 pass 501 c8 pass 502' ] && [ "$(cc '.runs | length')" = 2 ] \
    || fail "the same change ran again, or the changed one did not: $(st 'select(.step == "github")') $(cc .runs)"
  [ -z "$(branches)" ] && [ "$(cc .cancelled)" = '[]' ] || fail "a branch is left, or a run that ended was cancelled: $(branches) $(cc .cancelled)"
}

# Bugs: a skip did not end the wait, or did not name who did it. The owner's command runs while the card reads its run.
t_ccskip() {
  ccsetup '[]'
  ccset '.next = {status: "in_progress", conclusion: null}'
  loop github-checks skip c7 > "$STUB/early" 2>&1 && fail "a card that does not wait was skipped"
  printf 'CONVEYOR_CARD=c1 bash %q github-checks skip c7 > "$STUB/inside" 2>&1 && : > "$STUB/taken"\nbash %q github-checks skip c7 --by alex > "$STUB/skip" 2>&1\n' \
    "$SRC/conveyor.sh" "$SRC/conveyor.sh" > "$STUB/onread"
  ccstep src/a.js 'gh_step; gh_step; cc_land_cleanup "$wt"'
  [ ! -e "$STUB/taken" ] && grep -q refused "$STUB/inside" || fail "a card session could skip the check: $(cat "$STUB/inside")"
  [ "$(grep -c '^go=$' "$T/$CASE/run.out")" = 2 ] || fail "the skipped card did not go on to land: $(cat "$STUB/skip" "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "github") | [.result, .skippedBy] | tojson')" = '["skipped","alex"]' ] || fail "the record does not name who skipped the check once: $(st 'select(.step == "github")')"
  [ "$(cc '[.cancelled, (.runs | length)]')" = '[[501],1]' ] && [ -z "$(branches)" ] || fail "the run was not cancelled, or its branch is left: $(cc .) $(branches)"
}

# Bug: a skip that the command took once the card had read that its run failed was lost: the card started a fix, or was
# blocked. What must stay true: each skip the command takes lands the card. The other writer is the owner's command, and
# it runs while the card reads the log of the failed job, after the read that said the run failed.
t_ccskipfailed() {
  ccsetup '[]' '.cardChecksRepair = false'
  ccset '.next.conclusion = "failure"'
  printf 'bash %q github-checks skip c7 --by alex > "$STUB/skip" 2>&1\n' "$SRC/conveyor.sh" > "$STUB/onlog"
  ccstep src/a.js 'gh_step'
  grep -q 'c7 lands without its GitHub check (by alex)' "$STUB/skip" || fail "the skip was not taken: $(cat "$STUB/skip")"
  ccout go= "the card did not land after a skip that was taken"
  [ "$(st 'select(.step == "github" or .step == "blocked") | "\(.step) \(.result)"')" = 'github skipped' ] && [ -z "$(branches)" ] \
    || fail "the failed run counted after the skip: $(st 'select(.step == "github" or .step == "blocked")') $(branches)"
}

# Bug: a run that ended after testTimeout landed its card, when the read that saw the end came before the look at the time.
t_cclate() {
  ccsetup '[]'
  ccset '.next.updated_at = (now + 60 | floor | todate)'
  ccstep src/a.js 'TEST_TIMEOUT=30 gh_step'
  blockedfor 'ended after the time limit of a test run, 30 s.*actions/runs/501' && [ -z "$(branches)" ] \
    || fail "a run that ended after testTimeout was not refused: $(st 'select(.step == "github" or .step == "blocked")') $(cat "$T/$CASE/run.out")"
}

# Bug: a fault of GitHub was the card's. Each is started again once: a cancelled run twice blocks with the link, and 6
# failed reads give a second run, which passes. Past testTimeout the run is cancelled.
t_ccagain() {
  ccsetup '[]'
  ccset '.next.conclusion = "cancelled"'
  ccstep src/a.js 'gh_step'
  [ "$(cc '.runs | length')" = 2 ] && blockedfor 'ended as cancelled, after it was started again once.*actions/runs/502' \
    || fail "a cancelled run was not started again once, then blocked: $(cc '.runs | length') $(st 'select(.step == "blocked") | .reason') $(cat "$T/$CASE/run.out")"
}
t_ccreads() {
  ccsetup '[]'
  ccset '.fail = 6'
  ccstep src/a.js 'gh_step; echo more > "$wt/src/a.js"; git -C "$wt" add -A
    jq -c ".next = {status: \"in_progress\", conclusion: null}" "$STUB/cc.json" > "$STUB/cc.new" && mv "$STUB/cc.new" "$STUB/cc.json"; TEST_TIMEOUT=0 gh_step'
  ccout go= "6 failed reads were a failure of the card"
  [ "$(cc '[.cancelled, (.runs | length)]')" = '[[503],3]' ] && blockedfor 'time limit of a test run.*actions/runs/503' \
    || fail "the reads gave no second run, or a run past testTimeout was not cancelled: $(cc .) $(st 'select(.step == "blocked") | .reason')"
}

# Bug: the count of places read a process start time only up to its first space, so no place was ever taken.
t_ccplaces() {
  ccsetup '[]'
  # This shell stands for the process of c8, which is on GitHub; a start time that is not its own, for one that ended.
  ccrun 'mkdir -p "$CARDS"; p=$BASHPID; printf "%s\t%s\n" "$p" "$(p_started "$p")" > "$CARDS/c8.github.slot"
    cc_slot_try c7 1; echo "one=$?"; cc_slot_try c7 2; echo "two=$?"; rm "$CARDS/c7.github.slot"
    printf "%s\tan older start\n" "$p" > "$CARDS/c8.github.slot"; cc_slot_try c7 1; echo "ended=$?"'
  [ "$(grep -E '^(one|two|ended)=' "$T/$CASE/run.out" | paste -sd ' ' -)" = 'one=1 two=0 ended=0' ] || fail "the places on GitHub were counted wrong: $(cat "$T/$CASE/run.out")"
}

# Bug: a card whose process was gone lost its place while its run was still running on GitHub, so another card's run
# started beside it. The other reader is c7, which asks for the one place while c8's run is kept; the run of c8 ends in
# c7's first wait.
t_ccgoneplace() {
  ccsetup '[]' '.cardChecksWait = 1'
  ccstep src/a.js 'k=$ST/kept/c8/c8.github; mkdir -p "${k%/*}"; jq -cn "{status: \"running\", runId: \"\", branch: \"conveyor/ci/c8\", startedAt: (now | floor)}" > "$k"
    sleep() { echo "waits with $(jq ".runs | length" "$STUB/cc.json") runs"; rm -f "$k"; }
    gh_step'
  [ "$(grep -E '^(waits|go)' "$T/$CASE/run.out" | paste -sd ';' -)" = 'waits with 0 runs;go=' ] \
    || fail "c7 did not wait for the place of the run of c8: $(cat "$T/$CASE/run.out")"
  [ "$(cc '.runs | length')" = 1 ] || fail "c7 did not run once the place was free: $(cc .runs)"
}

# Bug: a workflow that the card's change edits was started with the inputs of the file on main, which GitHub refuses.
t_ccownworkflow() {
  ccsetup '[]'
  fx_wt 'mkdir -p .github/workflows; printf "name: ci\nrun-name: ours\non:\n  workflow_dispatch:\n    inputs:\n      conveyor_run: {type: string}\njobs:\n  b:\n    runs-on: x\n    steps: []\n" > .github/workflows/ci.yml' other.txt old
  ccrun gh_step
  [ "$(cc '[.runs[].in.inputs]')" = '[{"conveyor_run":"c7"}]' ] || fail "the run was not started with the inputs of the card's own workflow: $(cc .runs) $(cat "$T/$CASE/run.out")"
}

# Bug: a branch that GitHub did not delete at the landing stayed for good once the workflow was cleared.
t_ccleft() {
  ccsetup '[]'
  ccset '.keep = 1'
  ccstep src/a.js 'gh_step; cc_land_cleanup "$wt"'
  [ "$(branches)" = conveyor/ci/c7 ] || fail "GitHub did not refuse the deletion at the landing: $(branches) $(cat "$T/$CASE/run.out")"
  ctlset '.cardChecksWorkflow = null'
  ccrun 'cc_sweep_branches; echo "rc=$?"'
  ccout rc=0 "the hourly pass failed"
  [ -z "$(branches)" ] || fail "the hourly pass left the branch: $(branches)"
}

# Bug: the hourly pass deleted the branch of a card that still waits, or a branch that is no card's.
t_ccsweep() {
  ccsetup '[]'
  local b; for b in conveyor/ci/c7 conveyor/ci/c8 conveyor/ci/c9 conveyor/ci/c10 conveyor/other; do git --git-dir="$T/$CASE/origin" update-ref "refs/heads/$b" main; done
  # c7 waits, c8 has landed, c9's process was gone and its run can still pass, c10's is past its time limit.
  ccrun 'mkdir -p "$CARDS" "$ST/kept/c9" "$ST/kept/c10"; f() { jq -cn --arg b "conveyor/ci/$1" --argjson s "$2" "{status: \"running\", branch: \$b, startedAt: \$s}"; }
    record c7 7 picked ok; record c8 8 picked ok; record c8 8 closed ok
    f c7 1 > "$CARDS/c7.github"; f c8 1 > "$CARDS/c8.github"; f c9 "$EPOCHSECONDS" > "$ST/kept/c9/c9.github"; f c10 1 > "$ST/kept/c10/c10.github"
    : > "$ST/github-branches"; cc_sweep_branches; echo "rc=$?"'
  ccout rc=0 "the hourly pass failed"
  [ "$(branches)" = 'conveyor/ci/c7 conveyor/ci/c9 conveyor/other' ] || fail "the hourly pass left: $(branches): $(cat "$T/$CASE/run.out")"
}

# Bug: a private word reached a public repository on the card's branch. The token is made here, so this file has none.
t_ccprivacy() {
  ccsetup '[]'
  local tok; tok=ghp_$(printf '%036d' 7)
  fx_wt "echo '$tok' > k.txt" other.txt old
  ccrun 'gh_step'
  blockedfor 'the privacy check finds something in the change' && [ -z "$(branches)" ] && [ "$(cc '.runs | length')" = 0 ] \
    || fail "a change with a token was pushed: $(branches) $(cat "$T/$CASE/run.out")"
}
# Bug: the same word went there in a commit of main that was not pushed yet, under a change that has none.
t_ccprivmain() {
  ccsetup '[]'
  fx_wt 'echo seven > a.txt' k.txt "ghp_$(printf '%036d' 7)"
  ccrun 'gh_step'
  blockedfor "the privacy check finds something in commit $(git -C "$R" rev-parse --short=12 main) of main" && [ -z "$(branches)" ] \
    || fail "a commit of main with a token was pushed: $(branches) $(st 'select(.step == "blocked") | .reason') $(cat "$T/$CASE/run.out")"
}
# Bug: with a push URL of another repository, the change went there, where no visibility was read and no run started.
t_ccpushurl() {
  ccsetup '[]'
  git -C "$R" remote set-url --push origin https://github.com/o/mirror.git
  ccstep src/a.js 'gh_step'
  blockedfor 'origin pushes to another repository than o/r' && [ -z "$(branches)" ] && [ "$(cc '.runs | length')" = 0 ] \
    || fail "the change was pushed to another repository: $(branches) $(cat "$T/$CASE/run.out")"
}
