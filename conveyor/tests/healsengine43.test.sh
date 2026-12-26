#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (43), each by a direct call of the function that had the fault,
# or by the command that runs it: the waits the snapshot shows on a card with no GitHub issue (tcqueue(),
# pylib/snapshot/cards.py, through `conveyor.sh snapshot`) beside the pick's (testpick(), lib/testaction.sh), the kept
# parents' lines of the GitHub folder (queuedfarkeep(), lib/snapshot.sh; parentlines(), lib/partwait.sh), the session
# file of an OpenCode judge call (judgecall()), the light judge's routing (lightok()) and the OpenCode reviewer's
# install text (opencodereview()), each of lib/review.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entries h9f47886d9219 and ha999fe04d264. Bugs they catch: the snapshot's queue.cards showed no wait on D
# (`Depends on: #101`), though card cX of #7 closed #101 and filed #102 in its place and #102 is open, as the pick holds
# D; and it showed E (`Depends on:` the trimmed entry e9) waiting on e9, though card c5, picked with e9 as its entry,
# landed on main, as the pick takes E. The pick's own reading of the same records is asked too: the snapshot is to
# show what the pick does. The snapshot runs as `conveyor.sh snapshot --fresh`: its inputs are read in assemble.py,
# which a direct call of tcqueue() would leave out.
t_h43snapwaits() {
  local h out c5=c20261202T000000-ex-5 e9=c20261201T000000-ex-9
  setup "[$(issue 102 2026-01-01)]"; h=$(git -C "$R" rev-parse HEAD) || fail "main's head could not be read"
  jq -cn --arg h "$h" --arg c "$c5" --arg e "$e9" '({issue: 7, card: "cX", step: "picked", time: "2026-11-01T00:00:00Z"},
      {issue: 7, card: "cX", step: "start", time: "2026-11-01T00:00:01Z", of: "file", replaces: [{n: 101, files: ["a.sh"], open: true}]},
      {issue: 7, card: "cX", step: "grown", result: "split", time: "2026-11-01T00:00:02Z", grown: {verdict: "split", why: "w", files: 2, limit: 1, mode: "on",
        filed: [102], slices: [{files: ["a.sh"], dependsOn: [], doneWhen: ["d"], title: "s"}]}},
      {issue: 7, card: "cX", step: "landed", time: "2026-11-01T00:00:03Z", sha: $h, product: false},
      {issue: 0, card: $c, step: "picked", time: "2026-11-02T00:00:01Z", entry: $e, noIssue: "Foreman order"},
      {issue: 0, card: $c, step: "landed", time: "2026-11-02T00:00:02Z", sha: $h, product: false})
    | {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .' >> "$ST/cards.jsonl" || fail "the card lines could not be written"
  mkdir -p "$ST/testactions" && jq -cn --arg e "$e9" '{cards: [{id: "D", title: "d", body: "Do d.\n\nDepends on: #101"},
      {id: "E", title: "e", body: "Do e.\n\nDepends on: \($e)"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue could not be written"
  # loop: the snapshot's inputs are read by its one process (assemble.py), which no direct call of tcqueue() runs.
  out=$(loop snapshot --fresh) || fail "no snapshot: $out"
  [ "$(jq -c '[.queue.cards[] | {card, waitsFor}]' <<<"$out")" = '[{"card":"D","waitsFor":[102]},{"card":"E","waitsFor":[]}]' ] \
    || fail "the snapshot's waits on D (#102, filed in #101's place) and E (none: $e9 landed as $c5): $(jq -c '.queue.cards' <<<"$out")"
  printf '[%s]' "$(issue 102 2026-01-01)" > "$T/$CASE/iss"
  fx_in 'LOCKHELD="" TCPROBE=id testpick "$(cat "$T/$CASE/iss")" | sed -n "s/^c:\([^ ]*\) .*/\1/p" | tr "\n" " "'
  [ "$(cat "$T/$CASE/run.out")" = "E " ] || fail "the pick did not take E alone, as the snapshot shows: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h0007ae1f5494. Bug it catches: with GitHub's answer to the question of the parents' bodies failed
# (issuesask() printed nothing), parentlines() said #9's lines could not be read ({"9":null}) and exited 0, so
# queuedfarkeep() wrote that over the last good cardparents, and the changed sum built an idle belt again. The last
# good file is kept.
t_h43parentskeep() {
  local g=$T/$CASE/gh
  setup '[]'
  mkdir -p "$ST/testactions" "$g" && echo '[]' > "$g/issues" && echo '{"9":"Depends on: #3"}' > "$g/cardparents" \
    && jq -cn '{cards: [{id: "F", title: "f", body: "Fix f.", label: "Review follow-up of #9", parent: 9}]}' > "$ST/testactions/cards.json" \
    || fail "the GitHub folder or the record of the cards with no GitHub issue could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/snapshot.sh" || exit 9; issuesask() { return 1; }; queuedfarkeep "'"$g"'"; echo "rc=$?"'
  [ "$(cat "$g/cardparents")" = '{"9":"Depends on: #3"}' ] && grep -qx 'rc=0' "$T/$CASE/run.out" \
    || fail "a failed question of the parents' bodies changed the kept cardparents: $(cat "$g/cardparents"); $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hd066285ff837. Bug it catches: an OpenCode judge call of the sort or replay judge wrote the card's
# session file (<worktree>.ocids), which its worktree, removed with no tidy(), leaves for no reader. A review's judge
# keeps it (tidy() deletes the session by it), so the stand-in's session is kept there and not by the sort judge.
t_h43judgeocids() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'echo "VERDICT: GO" > "$STUB/opencode-answer"; w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && echo built > "$w/built.txt" && git -C "$w" add built.txt && export REVIEW_TIMEOUT=60 CALLSEAT="{\"agent\":\"opencode\",\"model\":\"opencode:p/m\",\"effort\":\"low\"}" || exit 1
    CALLSTEP=sort judgecall "$w" instructions findings > /dev/null 2>&1; [ ! -e "$w.ocids" ] || echo sort-kept
    judgecall "$w" instructions findings > /dev/null 2>&1; [ ! -s "$w.ocids" ] || echo review-kept'
  [ "$(cat "$T/$CASE/run.out")" = review-kept ] || fail "the sort judge kept <worktree>.ocids, or the review's judge did not: $(cat "$T/$CASE/run.out")"
}

# Self-heals entries h39b1600a90a2 and h189fcab43acc. lightok() read a finding's level with its own copy of counts()'s
# parser (lib/donewhen.sh); it reads counts() now. The routing stays: a P2 or an unmarked (P1) finding lets the light
# judge take the review, a P0 finding keeps the judge, and pipelineFiles is checked against the staged diff (never the
# finding text): a finding naming a pipeline file still routes to the light judge when only built.txt is staged, and a
# staged pipeline file keeps the full judge even when the finding names only built.txt.
t_h43lightok() {
  setup '[]'
  tune '.pipelineFiles = ["pipe.sh"]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && echo built > "$w/built.txt" && git -C "$w" add built.txt || exit 1
    printf "%s\n" "[P2] a.sh:1 a small slip" "an unmarked finding" "NO-GO" > "$w.review"; lightok "$w" && echo light
    printf "%s\n" "[P2] a.sh:1 a small slip" "[P0] b.sh:2 data lost" "NO-GO" > "$w.review"; lightok "$w" || echo stands
    printf "%s\n" "[P2] pipe.sh:1 finding names pipeline file" "NO-GO" > "$w.review"; lightok "$w" && echo light-finding-pipe
    echo p > "$w/pipe.sh" && git -C "$w" add pipe.sh || exit 1
    printf "%s\n" "[P2] built.txt:1 finding names non-pipeline file" "NO-GO" > "$w.review"; lightok "$w" || echo stands-staged-pipe'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf 'light\nstands\nlight-finding-pipe\nstands-staged-pipe')" ] \
    || fail "lightok() did not route by counts() and staged pipelineFiles rather than finding paths: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h95fb9eb61101. Bug it catches: no check read the install text a review gives when its seat is an
# OpenCode model and opencode is not on PATH (review() stops at seatwait() first), so it could name the old package
# (opencode-ai), which has no 2.x release. It names @opencode/cli, as `conveyor.sh doctor` does (lib/setup.sh).
t_h43ocinstall() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mkdir -p "$T/$CASE/wt" && PATH=/nonexistent opencodereview "$T/$CASE/wt" b i prov/m-1 high; echo "rc=$?"'
  grep -qF 'is not on PATH: install OpenCode 2.x (npm install -g @opencode/cli) and sign in' "$T/$CASE/run.out" && grep -qx 'rc=1' "$T/$CASE/run.out" \
    || fail "opencodereview() with no opencode on PATH did not name @opencode/cli: $(cat "$T/$CASE/run.out")"
}

# Bugs caught (#3917 E4, #3937): a saved judgeLight model with no cli that cannot be resolved (legacy {"model":"sol"})
# was silently dropped by seat judgeLight / judgelight(), letting judged() run the main judge with no message;
# judgelightfor() returned that failure before checking lightok(), blocking P0 and pipelineFiles reviews from the main
# judge; and doctor skipped the unresolved light judge with only a bare stderr line instead of reporting it as missing.
t_h43lightunresolved() {
  local doc doc_rc doc_off clis_msg
  setup '[]'
  tune '.pipelineFiles = ["pipe.sh"]' || fail "pipelineFiles was not set"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && echo x > "$w/a.txt" && git -C "$w" add a.txt || exit 1
    printf "%s\n" "[P2] a.txt:1 a small slip" "VERDICT: NO-GO" > "$w.review"
    jq -c ".model = {cli:\"claude\",model:\"claude-opus-5-6\",effort:\"medium\"} | .reviewer = {cli:\"codex\",model:\"gpt-6.1-sol\",effort:\"medium\"} | .judge = {cli:\"claude\",model:\"claude-opus-5-6\",effort:\"medium\"} | .judgeLight = {model:\"sol\"} | .judgeOn = true" <<<"$CTL0" > "$CONTROL"
    err=$(seat judgeLight 2>&1 >/dev/null); echo "seat_rc=$?:$(grep -qF "judgeLight names sol with no CLI" <<<"$err" && echo named || echo "$err")"
    err=$(judgelight 2>&1 >/dev/null); echo "jl_rc=$?:$(grep -qF "judgeLight names sol with no CLI" <<<"$err" && echo named || echo "$err")"
    out=$(clis 2>"$T/$CASE/clis.err"); echo "clis_rc=$?:$(grep -qF "judgeLight names sol with no CLI" <<<"$out" && echo named || echo "$out")"
    grep -qF "judgeLight names sol with no CLI" <<<"$out" && printf "%s\n" "$out" | grep -F "judgeLight names sol with no CLI" > "$T/$CASE/clis.msg"
    echo "clis_err=$(grep -cF "judgeLight names sol" "$T/$CASE/clis.err" 2>/dev/null || :)"
    jq -c ".judgeOn = false" "$CONTROL" > "$CONTROL.tmp" && mv "$CONTROL.tmp" "$CONTROL"
    out=$(clis 2>/dev/null); echo "clis_off_rc=$?:out=[$out]"
    jq -c ".judgeOn = true | .judgeSkipP01 = false" "$CONTROL" > "$CONTROL.tmp" && mv "$CONTROL.tmp" "$CONTROL"
    judgecall() { printf "CALLED_MAIN:%s" "${CALLSEAT:-empty}" > "$T/$CASE/called"; return 1; }
    res=$(judged c7 7 "$w" brief "{}")
    jf=$(jq -r ".judge.failed // \"\"" <<<"$res")
    echo "judged_called=$([ -e "$T/$CASE/called" ] && echo yes || echo no):$(grep -qF "judgeLight names sol with no CLI" <<<"$jf" && echo named || echo "$res")"
    printf "%s\n" "[P0] a.txt:1 data lost" "VERDICT: NO-GO" > "$w.review"
    rm -f "$T/$CASE/called"
    res=$(judged c7 7 "$w" brief "{}")
    echo "p0_called=$(cat "$T/$CASE/called" 2>/dev/null || echo no):failed=$(jq -r ".judge.failed // \"none\"" <<<"$res")"
    printf "%s\n" "[P2] a.txt:1 a small slip" "VERDICT: NO-GO" > "$w.review"
    echo p > "$w/pipe.sh" && git -C "$w" add pipe.sh || exit 1
    rm -f "$T/$CASE/called"
    res=$(judged c7 7 "$w" brief "{}")
    echo "pipe_called=$(cat "$T/$CASE/called" 2>/dev/null || echo no):failed=$(jq -r ".judge.failed // \"none\"" <<<"$res")"'
  [ "$RC" = 0 ] || fail "t_h43lightunresolved fx_in failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for want in 'seat_rc=2:named' 'jl_rc=2:named' 'clis_rc=1:named' 'clis_err=0' 'clis_off_rc=0:out=[]' 'judged_called=no:named' 'p0_called=CALLED_MAIN:empty:failed=none' 'pipe_called=CALLED_MAIN:empty:failed=none'; do
    grep -qxF "$want" "$T/$CASE/run.out" || fail "missing '$want' in: $(cat "$T/$CASE/run.out")"
  done
  clis_msg=$(head -n 1 "$T/$CASE/clis.msg" 2>/dev/null)
  doc_rc=0; doc=$(cd "$R" && loop doctor 2>"$T/$CASE/doc.err") || doc_rc=$?
  [ "$doc_rc" != 0 ] || fail "doctor passed with unresolved judgeLight: $doc"
  grep -qF "missing: $clis_msg; fix: " <<<"$doc" \
    || fail "doctor did not report unresolved judgeLight as missing with clis() words '$clis_msg': $doc"
  grep -qxF 'build readiness: not ready' <<<"$doc" || fail "doctor did not mark build not ready: $doc"
  ! grep -qF "judgeLight names sol" "$T/$CASE/doc.err" \
    || fail "doctor leaked bare judgeLight error on stderr: $(cat "$T/$CASE/doc.err")"
  jq -c '.judgeOn = false' "$ST/control.json" > "$ST/control.json.tmp" && mv "$ST/control.json.tmp" "$ST/control.json"
  doc_off=$(cd "$R" && loop doctor 2>"$T/$CASE/docoff.err") || :
  ! grep -qF "judgeLight names sol" <<<"$doc_off" && ! grep -qF "judgeLight names sol" "$T/$CASE/docoff.err" \
    || fail "doctor reported unresolved judgeLight when judgeOn is false: $doc_off $(cat "$T/$CASE/docoff.err")"
}

# Bug caught (#3937): a builder or reviewer in the control record with a model and no CLI that is in no catalogue
# and has no known prefix ({"model":"some-model"}) fell back to the default seat silently in seatnow(), with no
# warning from the loop or doctor.
t_h43unknownmodel() {
  local doc
  setup '[]'
  # turnopen checks the records before warning. fx_in skips run's record creation.
  : >> "$ST/cards.jsonl" || fail "could not create the card records"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -c ".model = null | .reviewer = {cli:\"codex\",model:\"gpt-6.1-sol\",effort:\"medium\"} | .judge = {cli:\"claude\",model:\"claude-opus-5-6\",effort:\"medium\"}" <<<"$CTL0" > "$CONTROL"
    def_b=$(seat builder)
    modelcatalog cat
    jq -c ".model = {model:\"some-model\"}" "$CONTROL" > "$CONTROL.tmp" && mv "$CONTROL.tmp" "$CONTROL"
    got_b=$(seat builder)
    got_jq=$(jq -c --argjson c "$(cat "$CONTROL")" "${SEATNOW}seatnow(\"builder\"; \$c)" <<<"$cat")
    echo "py_default=$([ "$got_b" = "$def_b" ] && echo yes || echo "$got_b!=$def_b")"
    echo "jq_default=$([ "$got_jq" = "$def_b" ] && echo yes || echo "$got_jq!=$def_b")"
    out=$(clis 2>"$T/$CASE/clis.err"); echo "clis_rc=$?:out=[$out]"
    nopack="" pusher="" FOLLOW="" serve="" lim="" base=6 cap=6 htold="" told="" stold="" ttook=0 rtried=0 atried=0 mhold=""
    pushturn() { :; }; askjob() { :; }; machineheld() { :; }; codexready() { :; }; guardread() { echo "{}"; }; guardtell() { :; }; fullreap() { :; }; relpaused() { :; }; names() { :; }
    turnopen 2>"$T/$CASE/t1.err"
    echo "t1=$(grep -cF "some-model" "$T/$CASE/t1.err" || :):$(grep -qF "builder" "$T/$CASE/t1.err" && grep -qF "name its CLI" "$T/$CASE/t1.err" && echo named || echo bad)"
    turnopen 2>"$T/$CASE/t2.err"
    echo "t2=$(grep -cF "some-model" "$T/$CASE/t2.err" || :)"
    jq -c ".model = null | .reviewer = {model:\"other-model\"}" "$CONTROL" > "$CONTROL.tmp" && mv "$CONTROL.tmp" "$CONTROL"
    turnopen 2>"$T/$CASE/t3.err"
    echo "t3=$(grep -cF "other-model" "$T/$CASE/t3.err" || :):$(grep -qF "reviewer" "$T/$CASE/t3.err" && grep -qF "name its CLI" "$T/$CASE/t3.err" && echo named || echo bad)"
    jq -c ".model = {cli:\"claude\",model:\"some-model\"} | .reviewer = {model:\"gpt-6.1-sol\"}" "$CONTROL" > "$CONTROL.tmp" && mv "$CONTROL.tmp" "$CONTROL"
    turnopen 2>"$T/$CASE/t4.err"
    echo "t4=$(grep -cF "warning:" "$T/$CASE/t4.err" || :)"
    # Restore builder {"model":"some-model"} for the doctor check below, and check known-prefix gpt-6.1-sol warns nothing.
    jq -c ".model = {model:\"some-model\"} | .reviewer = {model:\"gpt-6.1-sol\"}" "$CONTROL" > "$CONTROL.tmp" && mv "$CONTROL.tmp" "$CONTROL"'
  [ "$RC" = 0 ] || fail "t_h43unknownmodel fx_in failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for want in 'py_default=yes' 'jq_default=yes' 'clis_rc=0:out=[]' 't1=1:named' 't2=0' 't3=1:named' 't4=0'; do
    grep -qxF "$want" "$T/$CASE/run.out" || fail "missing '$want' in: $(cat "$T/$CASE/run.out") / t1=$(cat "$T/$CASE/t1.err" 2>/dev/null) / t2=$(cat "$T/$CASE/t2.err" 2>/dev/null) / t3=$(cat "$T/$CASE/t3.err" 2>/dev/null) / t4=$(cat "$T/$CASE/t4.err" 2>/dev/null)"
  done
  doc=$(cd "$R" && loop doctor 2>"$T/$CASE/doc.err") || :
  [ "$(grep -cF 'some-model' <<<"$doc" || :)" = 1 ] \
    && grep -qF 'warning: builder names some-model' <<<"$doc" \
    && grep -qF 'name its CLI' <<<"$doc" \
    && ! grep -qF 'missing: builder names some-model' <<<"$doc" \
    || fail "doctor did not print one warning naming builder and some-model: $doc / err: $(cat "$T/$CASE/doc.err")"
  ! grep -qF 'warning: reviewer names gpt-6.1-sol' <<<"$doc" \
    || fail "doctor warned for known-prefix gpt-6.1-sol: $doc"
}
