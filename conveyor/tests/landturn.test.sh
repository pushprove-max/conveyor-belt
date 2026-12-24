#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# A passed card lands on a moved main in the same lock that fits its change.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card B (c7, fx_wt) makes BCHANGE (else: adds line 7 to a.txt) on main at X; card A (c8) makes ACHANGE (else: adds
# b.txt) on X. The pack's lint command is the stub linter $STUB/lint on *.txt, its product check $STUB/check and its
# project's checks (test.checkCommand) $STUB/cc: each notes its run in $STUB/ran as "<lint|check|cc> <fitted|old>"
# (fitted: A's b.txt is in the tree), then runs its body: <linter>, <check>, CC (else exit 0). B's claim is held by
# this shell. A lands at B's release check. PASSMAIN holds extra files and content on X.
passland() { # <linter> <check> <ready> <before> <after>
  local skip='poststart() { :; }'
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02),$(issue 9 2026-01-03)]"
  tune --arg l "bash $STUB/lint {files}" --arg k "$STUB/check" --arg cc "bash $STUB/cc" \
    '.lint = {commands: [{files: ["*.txt"], run: $l}]} | .checks = [$k] | .test.checkCommand = $cc'
  [ -z "${POSTSETUP:-}" ] || git -C "$R" add -f .conveyor/project.json || fail "could not stage the pack for the lint baseline"
  fx_wt "${BCHANGE:-echo seven >> a.txt}" a.txt $'one\ntwo\nthree\nfour\nfive\nsix' ${PASSMAIN[@]+"${PASSMAIN[@]}"}
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" main && (cd "$T/$CASE/cards/c8" && eval "${ACHANGE:-echo eight > b.txt}") \
    && git -C "$T/$CASE/cards/c8" add -A || fail "A's change could not be staged"
  local n body; for n in lint check cc; do
    case $n in lint) body=$1 ;; check) body=$2 ;; cc) body=${CC:-exit 0} ;; esac
    # shellcheck disable=SC2016 # expanded by the stub, which runs with the case's STUB
    printf '%s\n' 'echo "'"$n"' $([ -e b.txt ] && echo fitted || echo old)" >> "$STUB/ran"' "$body" > "$STUB/$n" || fail "the stub $n"
  done
  printf '%s\n' "$3" > "$STUB/ready"
  # cardland()'s variables, as card() sets them (lib/card.sh); its waits, the reading and the room under the cap are
  # stand-ins. A lands just before B takes the lock.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    releasewait() { [ "$c" = c7 ] && [ ! -e "$STUB/a-landed" ] || return 0; : > "$STUB/a-landed"
      ( c=c8 n=8 wt=${FXWT%/*}/c8 cmsg=$'"'"'title 8 (#8)\n\nCloses #8'"'"'; cardland; echo "c8 $go" ); }
    go="" br="" sprompt="" issue="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    echo "{\"pid\":$me,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" && echo "{\"issue\": 7, \"msg\": \"title 7 (#7)\", \"extra\": {}}" > "$FXWT.ready" || exit 3
    [ "$(cat "$STUB/ready")" = untested ] || { tested "$FXWT" && readyput "$FXWT" "$(cat "$STUB/ready")"; } || exit 3
    '"${POSTSETUP:-$skip}"'
    '"$4"'
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'; '"${BSTEP:-cardland}"'; echo "c7 $go: $t"
    '"$5"
  [ "$RC" = 0 ] || fail "the landings could not run (exit $RC): $(cat "$T/$CASE/run.out")"
}
# The worker signals its exit after the last look at main. The other cases measure only pre-landing calls.
postland() { # <check command body> <before> <after>
  # shellcheck disable=SC2016 # expanded in fx_in
  local POSTSETUP='mkfifo "$STUB/finished" || exit 2
    eval "real$(declare -f postworker)"
    postworker() { realpostworker "$@"; echo "$?" > "$STUB/finished"; }
    finished() { read -r status < "$STUB/finished" && [ "$status" = "$1" ]; }
    later() {
      local w=$CARDS/c$1
      git worktree add -q --detach "$w" main && echo "$1" > "$w/$1.txt" && git -C "$w" add -A &&
        locked land "c$1" "$1" "$w" "title $1 (#$1)" "{}" || exit 7
    }
    tests() { echo tests >> "$STUB/ran"; }
    roomwait() { :; }'
  # shellcheck disable=SC2016 # expanded by the lint and product check stubs
  CC=$1 passland 'echo "$*" >> "$STUB/linted"
    '"${POSTLINT:-}" 'git diff --name-only "$1" "$2" | paste -sd, >> "$STUB/checked"' . "$2" "$3"
}

# A and B pass separately. The failed combination needs one real fix card and must not hold C.
t_postred() {
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'if [ -e b.txt ] && grep -qx seven a.txt; then echo incompatible; exit 1; fi' \
    'treecheck "$FXWT" && treecheck "$CARDS/c8" || exit 4' \
    'finished 0 && pick=$(locked redpick) && [ -n "$pick" ] && redissue "${pick%% *}" > "$STUB/fix" || exit 5
     mainredhold; [ $? = 9 ] || exit 6
     later 9'
  jq -e '.body | contains("incompatible") and contains("card c7") and contains("card c8")' "$STUB/fix" >/dev/null &&
    [ "$(st 'select(.mainRed and .step == "picked") | .card' | wc -l)" -eq 1 ] &&
    [ "$(st 'select(.step == "landed") | .card' | paste -sd,)" = c8,c7,c9 ] &&
    [ "$(passruns)" = 'cc old,cc fitted,lint fitted,check fitted,cc fitted,' ] ||
    fail "the combined failure did not get one fix or held C: $(passruns) $(cat "$T/$CASE/run.out")"
}

# While the first run waits, three real landings must produce one follow-up with only their files.
t_postlatest() {
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'git rev-parse HEAD >> "$STUB/tips"
    if [ ! -e 9.txt ]; then echo started > "$STUB/start"; read -r _ < "$STUB/go"; fi' \
    'mkfifo "$STUB/start" "$STUB/go" || exit 3' \
    'read -r _ < "$STUB/start"
     later 9; later 10; later 11
     echo go > "$STUB/go"; finished 0'
  [ "$(cat "$STUB/tips")" = "$(git -C "$R" rev-parse main~3 main)" ] &&
    [ "$(cat "$STUB/linted")" = $'a.txt b.txt\n10.txt 11.txt 9.txt' ] &&
    [ "$(cat "$STUB/checked")" = $'a.txt,b.txt\n10.txt,11.txt,9.txt' ] ||
    fail "checks missed a tip, overlapped or repeated old files: $(passruns) $(cat "$T/$CASE/run.out")"
}

# A disappearing lint finding must not give the same project failure a second fix card.
t_postretry() {
  local POSTLINT='if [ ! -e 10.txt ]; then echo "a.txt:7: E1 first-tip"; exit 1; fi'
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'if [ ! -e 10.txt ]; then echo started > "$STUB/start"; read -r _ < "$STUB/go"; fi
    echo "$PWD/a.txt: same-failure"; exit 1' \
    'mkfifo "$STUB/start" "$STUB/go" || exit 3
     deps() { [ -e "$1/9.txt" ] || { echo "setup failed"; return 1; }; }' \
    'finished 1 && [ -s "${STATE%/*}/postcheck.error" ] || exit 4
     later 9
     read -r _ < "$STUB/start"
     later 10
     echo go > "$STUB/go"
     finished 0 && pick=$(locked redpick) && [ -n "$pick" ] && redissue "${pick%% *}" > "$STUB/fix" &&
       [ -z "$(locked redpick)" ] && [ ! -e "${STATE%/*}/postcheck.error" ]'
  grep -q "setup failed" "$T/$CASE/run.out" &&
    jq -e '.body | contains("first-tip") and contains("/tree/a.txt: same-failure") and contains("card c8") and contains("card c7") and contains("card c9")' "$STUB/fix" >/dev/null &&
    [ "$(cat "$STUB/checked")" = $'9.txt,a.txt,b.txt\n10.txt' ] ||
    fail "the retry lost landings or queued two fixes: $(passruns) $(cat "$T/$CASE/run.out")"
}

postadded() { # <check command> <covered check> <new check> <covered text> <new text>
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'echo started > "$STUB/start"; read -r _ < "$STUB/go"
    '"$1" \
    'mkfifo "$STUB/start" "$STUB/go" || exit 3' \
    'read -r _ < "$STUB/start"
     later 9
     echo go > "$STUB/go"
     read -r _ < "$STUB/start"
     pick=$(locked redpick) && [ -n "$pick" ] || exit 4
     echo go > "$STUB/go"
     finished 0 && pick=$(locked redpick) && [ -n "$pick" ] && redissue "${pick%% *}" > "$STUB/fix"'
  jq -e --arg held "$2" --arg new "$3" '[.reds[].post.checks] == [[$held], [$new]]' "$ST/mainred.json" >/dev/null &&
    jq -e --arg held "$4" --arg new "$5" --slurpfile fix "$STUB/fix" '
      ($fix[0].body | contains("card c9")) and
      all(.reds[1].post.output, $fix[0].body; contains($new) and (contains($held) | not))' "$ST/mainred.json" >/dev/null ||
    fail "the $3 fix lost its failure or repeated $2: $(cat "$STUB/fix")"
}

# An open lint fix must not hide a new project failure or claim lint twice.
t_postadded() {
  local POSTLINT='if [ -e 9.txt ]; then echo "9.txt:1: E1 later"; else echo "a.txt:7: E1 first"; fi; exit 1'
  postadded 'if [ -e 9.txt ]; then echo new-failure; exit 1; fi' lint test.checkCommand 'E1 later' new-failure
}

# The new lint brief must not assign the same project failure to a second card.
t_postaddedlint() {
  local POSTLINT='if [ -e 9.txt ]; then echo "9.txt:1: E1 later"; exit 1; fi'
  postadded 'echo same-failure; exit 1' test.checkCommand lint same-failure 'E1 later'
}

# A concurrent fix must not delete the worker's lint base. Both linters report the same old line.
t_postoverlap() {
  # shellcheck disable=SC2016 # expanded by the lint stub
  local POSTLINT='if [[ $PWD == */postcheck.lint && ! -e "$STUB/paused" ]]; then
      touch "$STUB/paused"; echo ready > "$STUB/start"; read -r _ < "$STUB/go"
      [ -f a.txt ] || exit 127
    fi
    echo "a.txt:1: E1 old"; exit 1'
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'if [[ $PWD != */tree ]]; then echo still-red; exit 1; fi' \
    'mkfifo "$STUB/start" "$STUB/go" || exit 3' \
    'read -r _ < "$STUB/start"
     base=$(git rev-parse main~2)
     checkred "$base" test.checkCommand post "{\"base\":\"$base\",\"checks\":[\"test.checkCommand\"],\"output\":{\"test.checkCommand\":\"still-red\"}}" || exit 4
     pick=$(locked redpick); fix=${pick%% *}
     git worktree add -q --detach "$CARDS/$fix" main || exit 5
     block() { echo "$4" > "$STUB/block"; }
     nochange "$fix" 0 "$CARDS/$fix" brief
     echo go > "$STUB/go"; finished 0'
  grep -q still-red "$STUB/block" && [ "$(grep -c "^lint " "$STUB/ran")" = 4 ] ||
    fail "the fix missed the failure or disturbed the worker: $(cat "$T/$CASE/run.out")"
}

# A landing during a passing recheck keeps the fix open and must not be reported as a push check.
t_postmoved() {
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'if [[ $PWD == */tree ]]; then echo broken; exit 1; fi
    echo ready > "$STUB/start"; read -r _ < "$STUB/go"' \
    'mkfifo "$STUB/start" "$STUB/go" || exit 3' \
    'finished 0 && pick=$(locked redpick) && fix=${pick%% *} && git worktree add -q --detach "$CARDS/$fix" main || exit 4
     block() { echo "$4" > "$STUB/block"; }
     nochange "$fix" 0 "$CARDS/$fix" brief & job=$!
     read -r _ < "$STUB/start"; later 9; echo go > "$STUB/go"; wait "$job"'
  grep -q "main moved.*checks after landing" "$STUB/block" && ! grep -q "push check" "$STUB/block" ||
    fail "the fix closed or named the wrong check: $(cat "$STUB/block")"
}

# Killing the run after checkout must not leak a registered worktree on retry.
t_postabandoned() {
  # shellcheck disable=SC2016 # expanded in fx_in
  postland 'exit 0' 'deps() { [ -e "$1/9.txt" ] || { echo "$1" > "$STUB/abandoned"; kill -KILL "$BASHPID"; }; }' \
    'finished 1 && old=$(cat "$STUB/abandoned") && [ -e "$old/.git" ] || exit 4
     later 9; finished 0 && [ ! -e "$old" ] && ! git worktree list --porcelain | grep -Fx "worktree $old"'
}

# A killed command must leave the original range for a retry even on a landing on its tested parent.
t_postkilled() {
  # shellcheck disable=SC2016 # expanded in the check and fx_in
  postland 'if [ ! -e 9.txt ]; then kill -KILL $$; fi' '' \
    'finished 1 && grep -q stopped "${STATE%/*}/postcheck.error" && [ ! -s "$MAINRED" ] || exit 6
     later 9; finished 0 && [ ! -e "${STATE%/*}/postcheck.error" ]'
  grep -q "stopped before it finished" "$T/$CASE/run.out" &&
    [ "$(tail -n 1 "$STUB/checked")" = '9.txt,a.txt,b.txt' ] ||
    fail "the killed check was silent or counted as a pass: $(cat "$T/$CASE/run.out")"
}

# The land refused and fit lines of card <card>, "<step> <result> <reason or kind>" each, joined by commas.
landfits() { st "select(.card == \"$1\" and ((.step == \"land\" and .result == \"refused\") or .step == \"fit\")) | \"\(.step) \(.result) \(if .step == \"fit\" then .fitKind else .reason end)\"" | tr '\n' ,; }
# The runs of the stub checks and tests ($STUB/ran), joined by commas.
passruns() { tr '\n' , < "$STUB/ran" 2>/dev/null; }

# A lands after B passed. If settle() fits B first, landone() used to lose B's original pass commit.
t_landpasssettled() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE='printf "%s\n" eight two three four five six > a.txt' passland 'exit 0' 'exit 0' . \
    'c=c7; releasewait
     caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""
     settle c7 7 "$FXWT" "Build the issue." land "{}" && testedhere "$FXWT" &&
       [ "$(git -C "$FXWT" rev-parse HEAD)" = "$(git rev-parse main)" ] || exit 4' ''
  [ "$(st 'select(.card == "c7" and .step == "landed") | .passedOn')" = "$(git -C "$R" rev-parse main~2)" ] \
    || fail "B's landing after settle did not name the commit it passed on: $(cat "$T/$CASE/run.out")"
}

# A repeated lint, product or project check would wait forever after A lands.
t_landpassone() {
  # shellcheck disable=SC2016 # expanded by the commands in B's worktree
  local hang='if [ -e b.txt ]; then read -r _ < "$STUB/never"; fi'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  CC=$hang BSTEP=cardlanding passland "$hang" "$hang" untested \
    'mkfifo "$STUB/never" || exit 3
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }
    stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }; tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }
    caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl="" docpass="" away="" apart="" queued="" tmain="" mk="" pfix="" kept=""' ''
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = "c8 landed c7 landed:  " ] \
    || fail "B did not land immediately after A: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = seven ] && [ "$(git -C "$R" show main:b.txt)" = eight ] \
    || fail "main does not hold both changes: $(git -C "$R" log --oneline)"
  [ "$(landfits c7)" = "fit ok clean," ] || fail "B's records do not hold one fit line and no land refused line: $(landfits c7)"
  [ "$(passruns)" = "check old,cc old,tests old," ] || fail "B repeated checks after A landed: $(passruns)"
  [ "$(st 'select(.step == "landed") | .passedOn // "-"' | paste -sd,)" = "-,$(git -C "$R" rev-parse main~2)" ] \
    || fail "B did not name its original pass base or A named its own parent"
  [ "$(st 'select(.card == "c7" and .step == "test") | .result' | paste -sd,)" = pass ] || fail "B's records hold more than its one test line: $(st 'select(.card == "c7" and .step == "test")')"
}

# A failed landed append after main moved must not lose the last NO-GO's follow-up.
t_landpassfile() {
  # shellcheck disable=SC2016 # expanded after A lands in fx_in
  local BSTEP='releasewait
    last=1 isfu="" merged="" earlier="" res=NO-GO ended="{}" rebased="" ported=""
    printf "%s\n" "[P2] a.txt:7 wrong value" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    eval "real$(declare -f append)"
    append() { [ "$(jq -r .step <<<"$1")" != landed ] && realappend "$@"; }
    followups() { grep -qF "[P2] a.txt:7 wrong value" "$3" && echo "[101]"; }
    block() { echo "$4"; }
    cardland'
  passland 'exit 0' 'exit 0' . '' 'landconflict'
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = seven ] &&
    grep -qxF "landed as $(git -C "$R" rev-parse main) but the record line failed" "$T/$CASE/run.out" ||
    fail "B did not block after moving main: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.card == "c7" and .step == "filed") | .followups[]')" = 101 ] ||
    fail "B lost its P2 follow-up after the landed line failed"
}

# A parse fix after a clean merge must not carry a NO-GO's follow-ups into the next review.
t_landpassparse() {
  local PASSMAIN=(a.json $'[\n1,\n2,\n3\n]')
  # shellcheck disable=SC2016 # expanded after A lands in fx_in
  local BSTEP='releasewait
    last=1 isfu="" merged="" earlier="" res=NO-GO
    printf "%s\n" "[P2] a.json:4 wrong value" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$wt.review"
    cardland'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE='sed -i "2s/1/4/" a.json' BCHANGE='sed -i "4s/3/invalid/" a.json' passland 'exit 0' 'exit 0' . \
    'pfix=""; session() { echo "$2" > "$STUB/fix"; echo "{}"; }; checkedgate() { :; }' \
    '[ -z "$left$dec$fileup" ] || { echo "B kept follow-ups after the parse failure"; exit 4; }'
  grep -q '^c7 next:' "$T/$CASE/run.out" && grep -q 'a.json: .*jq empty' "$STUB/fix" \
    && [ "$(landfits c7)" = 'fit ok threeway,' ] && [ -s "$T/$CASE/cards/c7.whole" ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "landed")')" ] \
    || fail "B landed or missed its parse fix: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: when cardtest() returned trc=1 on a tmain=1 product-check failure before setting own, cardlanding()
# entered cardfailed() with own unset under set -u (nounset), crashing with an unbound-variable error instead of setting
# own='' and routing into fix handling.
t_landpasstmain() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo'
  printf '%s\n' 'echo "product check failed on tmain"; exit 1' > "$STUB/check" || fail "the stub check"
  tune --arg k "$STUB/check" '.checks = [$k]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    set -u; unset own
    c=c7 n=7 wt=$FXWT br="" issue="{\"number\":7,\"title\":\"title 7\",\"body\":\"\",\"labels\":[]}" sprompt="Build the issue."
    tmain=1 tfix="" fixed=0 voids=0 repaired="" docpass="" mk="" tbefore="" from="" lintfixed="" parsecheck=""
    echo "{\"pid\":$BASHPID,\"paths\":[\"a.txt\"],\"held\":true}" > "$FXWT.claim" && echo "{\"issue\":7,\"msg\":\"title 7 (#7)\",\"extra\":{}}" > "$FXWT.ready" || exit 3
    settle() { return 0; }; redbrief() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }
    carriedrec() { echo "carriedrec called" >&2; exit 7; }
    testrulespass() { :; }; mutsession() { printf "%s" "$7"; }; checked() { return 0; }
    session() { printf "%s %s\n" "$3" "$4" > "$STUB/fixcall"; printf "%s\n" "$2" > "$STUB/fixprompt"; echo "{}"; }
    block() { echo "blocked: $4"; go=end; }
    go=end; cardlanding; echo "after go=$go tmain=$tmain tfix=$tfix fixed=$fixed"'
  [ "$RC" = 0 ] && ! grep -qi 'unbound variable' "$T/$CASE/run.out" \
    || fail "tmain=1 retry crashed under set -u (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qx 'after go=next tmain= tfix=1 fixed=1' "$T/$CASE/run.out" && ! grep -q '^blocked:' "$T/$CASE/run.out" \
    || fail "tmain=1 retry did not route into fix handling: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/fixcall" 2>&1)" = "fix testFix" ] \
    && grep -q 'a product check failed on the change of c7 on main as it is now:' "$STUB/fixprompt" \
    && grep -q 'product check failed on tmain' "$STUB/fixprompt" \
    || fail "fix session did not get the testFix seat and product-check failure output: $(cat "$STUB/fixcall" 2>&1)"
  jq -e '.away == true and .fixing == true' "$FXWT.claim" > /dev/null 2>&1 \
    && [ "$(st 'select(.card == "c7" and .step == "start" and .of == "fix") | .of' | paste -sd,)" = fix ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] \
    || fail "card did not give way and start its fix step: $(cat "$FXWT.claim" 2>&1); $(st 'select(.card == "c7")')"
}

# D3. Bug it catches: a change whose fit onto main gives another patch-id landed at landing with no test run. A has
# added B's line 7 to a.txt already, so B's change on main is only its c.txt. land() refuses it as a conflict (its
# three-way merge does not leave the card's own change): no repeat check. Its fit (landconflict(), as
# card() calls it next; the session that fits it a stand-in) and its Test step (cardtest(), its gates stand-ins, the
# real testedhere()) run its tests again.
t_landpassfit() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE='echo seven >> a.txt && echo eight > b.txt' BCHANGE='echo seven >> a.txt && echo nine > c.txt' passland 'exit 0' 'exit 0' '.' '' \
    'session() { (cd "$1" && echo nine > c.txt && git add -A) && echo "{}"; }; checked() { :; }; rebased="" ported="" docpass=""
    landconflict; echo "fit $go $(git -C "$FXWT" diff --cached --name-only HEAD | paste -sd,)"
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
  [[ $(sed -n 2p "$T/$CASE/run.out") == "c7 out: rebase onto main conflicts: "* ]] && grep -q "does not leave the card's own change" "$T/$CASE/run.out" \
    && [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = "fit next c.txt test rc 0 " ] || fail "B was not refused as a conflict, then fitted and tested: $(cat "$T/$CASE/run.out")"
  [ "$(passruns)" = "tests fitted," ] || fail "B's tests did not run again on its fitted change, or a check ran at landing: $(passruns)"
  [ -z "$(landfits c7)" ] || fail "B's records hold a fit or land refused line at landing: $(landfits c7)"
}

# Bug it catches: a change whose patch-id is not the one that passed its tests (a session changed it since) landed in
# a landing with no test run. B's ready file names another change as the one that passed. B takes the refusal as
# before: land refused stale, no repeated check; then settle() fits it, as card() calls it next, and its Test
# step (cardtest(), its gates stand-ins, the real testedhere()) runs its tests again.
t_landpassother() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  passland 'exit 0' 'exit 0' '.patch = "another change"' '' \
    'caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""; settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
  [ "$(sed -n '2,4p' "$T/$CASE/run.out" | tr '\n' ' ')" = "c7 again: main moved since its checks and tests ran; nothing was landed settle 0 test rc 0 " ] \
    || fail "B was not refused as STALE, then fitted and tested: $(cat "$T/$CASE/run.out")"
  [[ $(landfits c7) =~ ^'land refused stale,fit ok '(clean|threeway),$ ]] || fail "B's records do not hold land refused stale, then its fit: $(landfits c7)"
  [ "$(passruns)" = "tests fitted," ] || fail "B's tests did not run again, or a check ran at landing: $(passruns)"
}

# The finding's proof input for the two cases below: main at X holds README.md and NOTES.md; B adds a README.md line
# beside the one A adds, so B's change clashes in documentation alone, and a NOTES.md line under '# One'. The session
# that brings B onto main keeps both README.md lines and moves B's NOTES.md line under '# Two', outside the conflict.
# The patch-id has no line numbers, so B's new change has the same one as the change whose tests passed.
docsclash() { # <B's step after its refusal> [<a step before B's Test step>]: runs passland with B's ready file tested, then B's Test step (cardtest())
  local PASSMAIN=(README.md $'top\nbottom' NOTES.md $'# One\n\n# Two')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE="printf '%s\n' top main bottom > README.md" \
    BCHANGE="echo seven >> a.txt && printf '%s\n' top card bottom > README.md && printf '%s\n' '# One' note '' '# Two' > NOTES.md" \
    passland 'exit 0' 'exit 0' '.' '' \
    'session() { (cd "$1" && echo seven >> a.txt && printf "%s\n" top main card bottom > README.md && printf "%s\n" "# One" "" "# Two" note > NOTES.md && git add -A) && echo "{}"; }
    checked() { :; }; '"$1"'
    echo "whole $([ -s "$FXWT.whole" ] && echo yes || echo no)"
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    '"${2:-}"'
    tests() { echo tests >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
}

# Bug it catches: settle() took the docs-only fit whose session moved the NOTES.md line as a merge in doubt
# (<worktree>.whole), yet B's test pass stood (testedhere(): the same patch-id on a main that moved), so cardtest()
# skipped the Test step. Also: settle() ran the push hook (pushgaterun(), logged) on that docs-only fit, before the
# parse check of the merge; the landing gate (pushgate(), stubbed after settle()) runs it.
t_landpassdocssettle() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  docsclash 'pushgaterun() { echo push >> "$STUB/ran"; }; caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""; settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"'
  [ "$(tail -n 3 "$T/$CASE/run.out" | tr '\n' ' ')" = "settle 0 whole yes test rc 0 " ] \
    || fail "settle() did not take B's fit as a merge in doubt, or B's Test step failed: $(cat "$T/$CASE/run.out")"
  [ "$(passruns)" = "tests," ] || fail "settle() ran the push hook, or B's Test step kept the pass from before the fit and ran no test: $(passruns)"
}

# Bug it catches (E2): tests() takes <worktree>.whole away as its run starts. B's first Test step after the fit in doubt
# gave no result (its slot pool cannot be read, in the real tests()), and settle() had written a pass on the new tree,
# so the retry's testedhere() kept that pass and skipped the tests. No pass of a merge in doubt stands (indoubt()).
t_landpassdocsretry() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  docsclash 'caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""; settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"' \
    'slot_pool() { return 1; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "first rc $rc $([ -e "$FXWT.whole" ] && echo whole || echo gone)"'
  [ "$(tail -n 4 "$T/$CASE/run.out" | tr '\n' ' ')" = "settle 0 whole yes first rc 1 gone test rc 0 " ] \
    || fail "B's first Test step did not end with no result and .whole gone, or its retry failed: $(cat "$T/$CASE/run.out")"
  [ "$(passruns)" = "tests," ] || fail "B's retried Test step kept the pass settle() wrote on the merge in doubt and ran no test: $(passruns)"
}

# Bug it catches: the landing rebuild (landconflict()) of the same clash kept B's review and test pass (kept), and the
# pass from before the rebuild stood (testedhere()), so cardtest() skipped the Test step.
t_landpassdocsfit() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  docsclash 'rebased="" ported="" docpass=""; landconflict; echo "fit $go kept ${kept:-no}"'
  [ "$(tail -n 3 "$T/$CASE/run.out" | tr '\n' ' ')" = "fit next kept no whole yes test rc 0 " ] \
    || fail "the rebuild kept the review despite doubt, missed the doubt, or B's Test step failed: $(cat "$T/$CASE/run.out")"
  [ "$(passruns)" = "tests," ] || fail "B's Test step kept the pass from before the rebuild and ran no test: $(passruns)"
}

# Bug it catches (self-heals list): main and the card conflict in README.md and edit different paragraphs of
# docs/cards.md (clean three-way merge). When the rebuild session resolves README.md and keeps the clean merge of
# docs/cards.md, docsdoubt() still marked doubt because main changed docs/cards.md, rerunning tests whole.
# Keeping the pass must also keep its original commit when cardlanding restores it after review.
t_landpassdocsclean() {
  local PASSMAIN=(README.md $'top\nbottom' CARDS.md $'p1\n\np2\n\np3')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE="printf '%s\n' top main bottom > README.md && printf '%s\n' p1-main '' p2 '' p3 > CARDS.md" \
    BCHANGE="echo seven >> a.txt && printf '%s\n' top card bottom > README.md && printf '%s\n' p1 '' p2 '' p3-card > CARDS.md" \
    passland 'exit 0' 'exit 0' '.' '' \
    'session() { (cd "$1" && echo seven >> a.txt && printf "%s\n" top main card bottom > README.md && printf "%s\n" p1-main "" p2 "" p3-card > CARDS.md && git add -A) && echo "{}"; }
    checked() { :; }; rebased="" ported="" docpass=""; landconflict
    echo "fit $go kept ${kept:-no} whole $([ -s "$FXWT.whole" ] && echo yes || echo no) docpass $([ -n "$docpass" ] && echo yes || echo no)"
    readyput "$FXWT" "{issue, msg, extra}" || exit 4
    claimflag() { return 2; }; cardlanding
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    tests() { echo tests >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = "fit next kept no whole no docpass yes test rc 0 " ] \
    || fail "docsdoubt() marked doubt on a clean three-way merge of CARDS.md, or cardtest() failed: $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/ran" ] || fail "B's Test step reran tests even though the rebuild changed only the README.md conflict: $(passruns)"
  [ "$(jq -r .passedOn "$FXWT.ready")" = "$(git -C "$R" rev-parse main~1)" ] || fail "B's rebuild lost the original test commit"
}

# Two commits arrive before B gets the lock. Neither should cost B a retry or change its pass base.
t_landpassdouble() {
  # shellcheck disable=SC2016 # A also has a pass before the first move.
  passland 'exit 0' 'exit 0' . 'echo "{}" > "$CARDS/c8.ready" && tested "$CARDS/c8" &&
    echo nine > c.txt && git add c.txt && git commit -qm "first move" || exit 3' ''
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = "c8 landed c7 landed:  " ] \
    || fail "B retried after two moves: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = seven ] && [ "$(git -C "$R" show main:b.txt)" = eight ] && [ "$(git -C "$R" show main:c.txt)" = nine ] \
    || fail "main does not hold A, the second move, and B: $(git -C "$R" log --oneline)"
  [ -z "$(git -C "$R" status --porcelain)" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ] \
    || fail "main checkout is not clean at main after double-move landing: $(git -C "$R" status --porcelain)"
  [ "$(landfits c7)" = "fit ok clean," ] || fail "B retried: $(landfits c7)"
  [ "$(st 'select(.card == "c7" and (.step == "fit" or .of == "fit")) | "\(.step) \(.of // .fitKind)"' | paste -sd,)" = 'start fit,fit clean' ] \
    || fail "B's fit records are not paired with start fit lines: $(st 'select(.card == "c7") | "\(.step) \(.of // .fitKind // .result)"' | paste -sd,)"
  [ "$(st 'select(.card == "c7" and .step == "landed") | .result' | paste -sd,)" = ok ] \
    || fail "B did not record one clean landed line: $(st 'select(.card == "c7" and .step == "landed")')"
  [ "$(st 'select(.card == "c7" and .step == "landed") | .passedOn')" = "$(git -C "$R" rev-parse main~3)" ] \
    || fail "B lost the base from before both moves"
}

# Bug it catches: when main's checkout has conflicting local edits to the card's file before apply, landone() could
# clobber the user's staged index or worktree or write a false landed record.
t_landpassdirty() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  passland 'exit 0' 'exit 0' '.' \
    'echo owner-staged >> "$R/a.txt" && git -C "$R" add a.txt && echo owner-worktree >> "$R/a.txt" \
      && echo keep-staged > "$R/user.txt" && git -C "$R" add user.txt || exit 3' ''
  [ "$(sed -n '1,2p' "$T/$CASE/run.out" | tr '\n' ' ')" = "c8 landed c7 out: main checkout has changes of its own to the card's files " ] \
    || fail "B was not refused pre-apply when main checkout had local edits: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = six ] && [ "$(git -C "$R" show main:b.txt)" = eight ] \
    || fail "main moved for B or lost A despite pre-apply checkout refusal: $(git -C "$R" log --oneline)"
  [ "$(git -C "$R" show :a.txt)" = $'one\ntwo\nthree\nfour\nfive\nsix\nowner-staged' ] \
    && [ "$(git -C "$R" show :user.txt)" = keep-staged ] \
    || fail "the user's staged index was not preserved: a.txt=$(git -C "$R" show :a.txt) user.txt=$(git -C "$R" show :user.txt 2>&1)"
  [ "$(cat "$R/a.txt")" = $'one\ntwo\nthree\nfour\nfive\nsix\nowner-staged\nowner-worktree' ] \
    && [ "$(cat "$R/user.txt")" = keep-staged ] \
    || fail "the user's worktree was not preserved: a.txt=$(cat "$R/a.txt") user.txt=$(cat "$R/user.txt" 2>&1)"
  [ -z "$(st 'select(.card == "c7" and .step == "landed")')" ] && [ "$(landfits c7)" = "fit ok clean," ] \
    || fail "B wrote a landed or refused record despite pre-apply checkout refusal: landed=$(st 'select(.card == "c7" and .step == "landed")') fits=$(landfits c7)"
}

# Bug it catches: releasewait() (lib/push.sh) noted no wait, so the land step's start
# line gave none of the time the card waited for a release. A release holds RELHOLD for the first look and 30 s pass
# before the next one finds it gone: the card's waits note a release wait of 30 s.
t_releasewaitnote() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in 'mkdir -p "$CARDS"; n=0; relheld() { n=$((n + 1)); [ $n = 1 ] && return 0; SECONDS=$((SECONDS + 30)); return 1; }; record() { :; }
    releasewait c7 7 "$CARDS/c7"; cat "$CARDS/c7.waits"'
  [ "$(jq -c 'select(.name == "release") | .sec' "$T/$CASE/run.out" 2>/dev/null)" = 30 ] \
    || fail "the wait for the release was not noted as 30 s (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: claim.sh swallowed claim read errors,
# letting a symlink, FIFO, or corrupt ownership record fall through as missing and permit landing.
t_claimunsafe() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo\nthree'
  local before; before=$(git -C "$R" rev-parse main)
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    echo "{\"pid\":$BASHPID,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" || exit 3
    check_case() {
      local label=$1
      land c7 7 "$FXWT" "title 7 (#7)" "{}" >"$FXWT.land.out" 2>&1
      [ $? = 1 ] || { echo "FAIL $label: land succeeded"; return 1; }
      cat "$FXWT.land.out"
    }
    printf "{bad\n" > "$FXWT.claim"
    echo "claim-corrupt: $(check_case claim-corrupt)"
    claim c7 "$FXWT" "$BASHPID" >/dev/null 2>&1 && echo "FAIL claim-corrupt-allowed" || echo "claim-corrupt-blocked"
    rm -f "$FXWT.claim"; ln -s "$R/a.txt" "$FXWT.claim"
    echo "claim-symlink: $(check_case claim-symlink)"
    claim c7 "$FXWT" "$BASHPID" >/dev/null 2>&1 && echo "FAIL claim-symlink-allowed" || echo "claim-symlink-blocked"
    rm -f "$FXWT.claim"; mkfifo "$FXWT.claim"
    echo "claim-fifo: $(check_case claim-fifo)"
    claim c7 "$FXWT" "$BASHPID" >/dev/null 2>&1 && echo "FAIL claim-fifo-allowed" || echo "claim-fifo-blocked"
    rm -f "$FXWT.land.out"'
  [ "$RC" = 0 ] || fail "unsafe claim check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -q '^FAIL ' "$T/$CASE/run.out" || fail "unsafe ownership record was allowed: $(cat "$T/$CASE/run.out")"
  grep -q "claim-corrupt: .*invalid JSON" "$T/$CASE/run.out" \
    && grep -q "claim-symlink: .*symlink" "$T/$CASE/run.out" \
    && grep -q "claim-fifo: .*FIFO" "$T/$CASE/run.out" \
    && [ "$(grep -cx "cannot read the card's claim; nothing was landed" "$T/$CASE/run.out")" = 3 ] \
    && grep -q '^claim-corrupt-blocked$' "$T/$CASE/run.out" \
    && grep -q '^claim-symlink-blocked$' "$T/$CASE/run.out" \
    && grep -q '^claim-fifo-blocked$' "$T/$CASE/run.out" \
    || fail "unexpected output: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse main)" = "$before" ] || fail "main moved despite unsafe ownership records"
}

# Bug it catches: cardland.sh read $wt.claim with plain jq at :114, :290, :506 and :624 before calling land(), so a
# FIFO claim blocked forever and a symlink or corrupt claim fell through instead of failing closed.
t_claimunsafeland() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo\nthree'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br=main sprompt=p issue="{}" docpass="" last="" fileup="" dec="" tskip="" yesfrom="" ro="[]" cwaived="" merged=""
    block() { echo "BLOCKED:$4"; }
    releasewait() { :; }; redbrief() { :; }
    land() { echo "FAIL reached land"; return 1; }
    settle() { echo "FAIL reached settle"; return 1; }
    run_bounded() {
      local label=$1 df; shift
      mkfifo "$FXWT.done" || exit 3
      exec {df}<>"$FXWT.done"
      ( "$@" >"$FXWT.case.out" 2>&1; rc=$?; printf "%s\n" "$rc" >&"$df" ) &
      local pid=$!
      local res=""
      if read -r -t 5 res <&"$df"; then
        wait "$pid" 2>/dev/null
        echo "$label(rc=$res): $(tr "\n" " " <"$FXWT.case.out")"
      else
        python3 -c "import os,sys; fd=os.open(sys.argv[1], os.O_WRONLY|os.O_NONBLOCK); os.close(fd)" "$FXWT.claim" 2>/dev/null || :
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        echo "FAIL $label: blocked on claim: $(tr "\n" " " <"$FXWT.case.out")"
      fi
      exec {df}>&-
      rm -f "$FXWT.done" "$FXWT.case.out"
    }
    mkfifo "$FXWT.claim" || exit 3
    run_bounded cardland-fifo cardland
    run_bounded cardlanding-fifo cardlanding
    redhere() { printf "deadbeef\na.test: one\n"; }
    locked() { return 1; }
    run_bounded mainredhold-fifo mainredhold
    depsblame() { :; }; voidrun() { return 1; }; testfails() { echo "{}"; }; verdicts() { echo "{\"verdicts\":[]}" ; }
    testroute() { echo moved; }; locked() { return 0; }; settle() { return 0; }; out="{}" rc=1 own="" voids=0 MUTWHY="" tmain=""
    run_bounded cardfailed-fifo cardfailed
    settle() { echo "FAIL reached settle"; return 1; }
    rm -f "$FXWT.claim"; printf "{bad\n" > "$FXWT.claim"
    run_bounded cardland-corrupt cardland
    rm -f "$FXWT.claim"; ln -s "$R/a.txt" "$FXWT.claim"
    run_bounded cardland-symlink cardland'
  [ "$RC" = 0 ] || fail "cardland unsafe claim check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -q '^FAIL ' "$T/$CASE/run.out" || fail "cardland did not fail closed on unsafe claim: $(cat "$T/$CASE/run.out")"
  grep -q 'cardland-fifo.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardlanding-fifo.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'mainredhold-fifo(rc=1): .*BLOCKED:test: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardfailed-fifo.*BLOCKED:test: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardland-corrupt.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardland-symlink.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    || fail "unexpected cardland output: $(cat "$T/$CASE/run.out")"
}

# A push gate used to send B back to Test. The hook still rejects the combined change at push.
t_landpasspushgate() {
  local h
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  fx_wt 'sed -i "1s/one/ONE/" a.txt' a.txt $'one\ntwo\nthree\nfour'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" main \
    && sed -i '4s/four/FOUR/' "$T/$CASE/cards/c8/a.txt" \
    && git -C "$T/$CASE/cards/c8" add -A || fail "A's change could not be staged"
  h=$(cd "$R" && git rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "the pre-push hook's path"
  mkdir -p "${h%/*}" && printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE' \
    'while read -r _ ls _ _; do' \
    '  [ "$ls" = 0000000000000000000000000000000000000000 ] && continue' \
    "  git show \"\$ls:a.txt\" > \"$STUB/hook-a.txt\"" \
    '  if grep -qx ONE "$STUB/hook-a.txt" && grep -qx FOUR "$STUB/hook-a.txt"; then echo "FAILED merge-gate" >&2; exit 1; fi' \
    'done; exit 0' > "$h" && chmod +x "$h" || fail "the pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    poststart() { :; }
    lintgate() { :; }; contractgate() { :; }; checks() { :; }; treecheck() { :; }; parses() { flock -n "$STATE" true && echo unlocked > "$STUB/unlocked"; return 0; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; mutstep() { return 0; }
    orderfix() { :; }; testrulespass() { :; }; stepwait() { :; }; slowtests() { :; }; tests() { :; }
    block() { printf "%s" "$4" > "$T/$CASE/block"; go=end; }
    releasewait() { [ "$c" = c7 ] && [ ! -e "$STUB/a-landed" ] || return 0; : > "$STUB/a-landed"
      ( c=c8 n=8 wt=${FXWT%/*}/c8 cmsg=$'"'"'title 8 (#8)\n\nCloses #8'"'"'; cardland; echo "c8 $go" ); }
    go="" br="" sprompt="" issue="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" away="" docpass="" mk=""
    echo "{\"pid\":$me,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" && echo "{}" > "$FXWT.ready" || exit 3
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'; cardlanding; echo "c7 $go"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'c8 landed\nc7 landed' ] \
    && [ "$(landfits c7)" = "fit ok threeway," ] && [ ! -e "$STUB/unlocked" ] \
    || fail "B did not merge and land under the lock: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt)" = $'ONE\ntwo\nthree\nFOUR' ] && ! grep -qx FOUR "$STUB/hook-a.txt" \
    || fail "B missed an edit or ran the hook again before landing"
  git -C "$R" init -q --bare "$T/$CASE/upstream" || fail "push target"
  ! git -C "$R" push "$T/$CASE/upstream" main > "$T/$CASE/push" 2>&1 && grep -q 'FAILED merge-gate' "$T/$CASE/push" \
    || fail "the push did not run the hook on the combined change: $(cat "$T/$CASE/push")"
}
