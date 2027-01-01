#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the review's findings on one self-heals batch of area:engine, each by a direct call of the function
# that had the fault: the pin of an issue whose card still files its follow-ups or whose issue closed (adopt()), the
# turn's read of the open issues when the minute's sample is due (nowclosed()), a failed pick's return to now
# (pickedput()) and closing inherited descriptors when fileeach.sh is sourced alone (fe_clock(), fileeach()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()

# Bug it catches: between #20's landed line with filing and its filed line, no entry of TACARDS names its review
# follow-up yet, so an adopt then (a turn, or a Board refresh) saved the control record without the pin of #20, and the
# follow-up, once filed, started behind an older unpinned card. The pin stays while the card files, and goes after the
# filed line when no entry follows #20 up.
t_h19bpinfiling() {
  setup "$(jq -cs . <(issue 21 2026-01-01 P2))"
  landed 20 | jq -c '.filing = true' >> "$ST/cards.jsonl"
  ctlset '.order = [20]'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'i=$(cat "$STUB/issues.json"); lockedfor "the test adopt" adopt "$i" || exit 9; jq -c "{filing: .order}" "$CONTROL"
    append "{\"card\":\"c0-20\",\"issue\":20,\"step\":\"filed\",\"followups\":[]}" || exit 9
    lockedfor "the test adopt" adopt "$i" || exit 9; jq -c "{filed: .order}" "$CONTROL"'
  [ "$(cat "$T/$CASE/run.out")" = $'{"filing":[20]}\n{"filed":[]}' ] \
    || fail "adopt with #20 landed and closed did not keep its pin while its card filed its follow-ups, or kept it after the filed line (want [20] then []): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h89d25ea57606. Bug it catches: on a no-pick turn when the minute sample is due, turnask() passed
# share to nowclosed(), which called asked() and ran farstates() (serial gh issue view lookups) in the foreground,
# though adopted() reads no far state and sample() runs in the background. Here the cap and all 3 extra now slots are
# full, #5 is closed in now, #6 depends on two other repositories' issues and sample() is due: #5 leaves now and no
# far issue lookup runs in the foreground.
t_h19bnowshare() {
  setup "$(jq -cs '.[0].body = "Depends on: other/repo#3, other/repo#4" | .' <(issue 6 2026-01-01 P2))"
  ctlset '.now = [5]'
  for i in 1 2 3; do
    jq -cn --arg c "c-now-$i" --argjson n $((20 + i)) '{card: $c, issue: $n, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", beyond: "control now"}' >> "$ST/cards.jsonl"
  done
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'NOWMAX=3; cd "$R" || exit 8; sample() { :; }; reading() { :; }
    declare -A shuts=() took=() mine=([101]="c-now-1 21" [102]="c-now-2 22" [103]="c-now-3 23")
    asking="" urgent="" building=3 others=0 cap=3 left=-1 pct="" now=running inuse=3 running=3 sampled=$((SECONDS - SAMPLE - 1)) old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    NOFAR=1 asked >/dev/null || exit 1
    # A saved list predates a new request for #4. Only the older request for #5 may leave now.
    jq -c ".now += [4] | .nowAsked = 1 | .nowAt = {\"4\":1}" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL" || exit 1
    ctl=$(ctl)
    turnask; wait; echo "asking=$asking"'
  [ "$RC" = 0 ] && grep -qx 'asking=' "$T/$CASE/run.out" && [ "$(jq -c .now "$ST/control.json")" = '[4]' ] \
    || fail "expected a full turn to drop closed #5 and keep the later now request for #4 (exit $RC): $(cat "$ST/control.json" "$T/$CASE/run.out")"
  [ ! -e "$STUB/far-viewed" ] || fail "nowclosed ran farstates() in the foreground when the sample was due: $(cat "$STUB/far-viewed")"
}

# Self-heals entry h78fa4ede9267. Bug it catches: on a no-pick turn with a stale ISSUES file where SAMPLE elapses during
# nowclosed() (or is already due), nowclosed() discarded its NOFAR=1 open-issue read, so sample() saw the stale ISSUES
# file and called openissues (gh issue list) a second time. Here SECONDS crosses SAMPLE during nowclosed(): #5 leaves
# now, no far lookup runs in the turn, sample() reuses the reader's list with its far states, and
# gh issue list is called once.
t_h19bnowdeadline() {
  setup "$(jq -cs '.[0].body = "Depends on: other/repo#3" | .' <(issue 6 2026-01-01 P2))"
  ctlset '.now = [5]'
  for i in 1 2 3; do
    jq -cn --arg c "c-now-$i" --argjson n $((20 + i)) '{card: $c, issue: $n, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", beyond: "control now"}' >> "$ST/cards.jsonl"
  done
  # shellcheck disable=SC2016 # expanded by the gh stub
  echo 'echo list >> "$STUB/listed"' > "$STUB/list-cmd"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'NOWMAX=3; cd "$R" || exit 8; cp "$STUB/issues.json" "$ISSUES" && touch -t 202001010000 "$ISSUES"; reading() { :; }
    eval "real_$(declare -f nowclosed)"; nowclosed() { real_nowclosed "$@"; [ ! -e "$STUB/far-viewed" ] || echo "fg-far=yes"; SECONDS=$((SECONDS + SAMPLE)); }
    eval "real_$(declare -f sample)"; sample() { real_sample "$@"; ev_signal sampled; }
    declare -A shuts=() took=() mine=([101]="c-now-1 21" [102]="c-now-2 22" [103]="c-now-3 23")
    asking="" urgent="" building=3 others=0 cap=3 left=-1 pct="" now=running inuse=3 running=3 SAMPLE=600 sampled=$SECONDS sampled0=$sampled ktried=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    asked >/dev/null || exit 1
    rm -f "$STUB/far-viewed"
    turnask
    if [ "$sampled" != "$sampled0" ]; then ev_wait sampled 15; echo "sampled=yes asking=$asking"; else echo "sampled=no asking=$asking"; fi
    stdb ask samples | jq -sc "last | {queued}"'
  [ "$RC" = 0 ] && grep -qx 'sampled=yes asking=' "$T/$CASE/run.out" && ! grep -qx 'fg-far=yes' "$T/$CASE/run.out" \
    && [ "$(jq -c .now "$ST/control.json")" = '[]' ] && [ "$(wc -l < "$STUB/listed" 2>/dev/null)" = 1 ] \
    && grep -qx '{"queued":1}' "$T/$CASE/run.out" \
    || fail "no-pick turn crossing SAMPLE during nowclosed() read open issues $(wc -l < "$STUB/listed" 2>/dev/null) times, ran foreground far lookup, or wrote wrong sample (rc $RC): $(cat "$ST/control.json" "$T/$CASE/run.out")"
}

# Self-heals entry hb9f0e5e4f43f. Bug it catches: on a full-cap no-pick turn with a non-empty now list, no free now
# slot, a ready umbrella (#4) and sample() due with stale ISSUES, nowclosed() read the open issues, then turnask()'s
# umbrella path called asked() for a second open-issue read (and sample() could read a third time). Here #2 leaves
# now, #4 closes, #3 stays open (new part #6), sample() runs without counting closed #4, and gh issue list runs once.
t_umbrellanowshare() {
  setup "[$(issue 3 2026-01-01),$(issue 4 2026-01-02),$(issue 6 2026-01-03)]"
  printf '3 6\n4 8\n' > "$STUB/subs"
  jq -cs '.[1].parts = [{ref: "#8", number: 8, open: false}]' <(issue 3 2026-01-01) <(issue 4 2026-01-02) > "$STUB/kept.json"
  { landed 5; jq -cn '{card: "c1-3", issue: 3, step: "split", time: "2026-11-01T00:00:01Z", tokens: {claude: 0, codex: 0}, result: "split", sha: "", reason: "",
    split: {hash: "h", mode: "on", size: {areas: 1, chars: 1, doneWhen: 1, files: 1}, verdict: "split", why: "two parts", filed: [5]}}'; } >> "$ST/cards.jsonl"
  ctlset '.now = [2]'
  for i in 1 2 3; do
    jq -cn --arg c "c-now-$i" --argjson n $((20 + i)) '{card: $c, issue: $n, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", beyond: "control now"}' >> "$ST/cards.jsonl"
  done
  # shellcheck disable=SC2016 # expanded by the gh stub
  echo 'echo list >> "$STUB/listed"' > "$STUB/list-cmd"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'NOWMAX=3; cd "$R" || exit 8; cp "$STUB/kept.json" "$ISSUES" && touch -t 202001010000 "$ISSUES"; reading() { :; }
    eval "real_$(declare -f sample)"; sample() { real_sample "$@"; ev_signal sampled; }
    declare -A shuts=() took=() mine=([101]="c-now-1 21" [102]="c-now-2 22" [103]="c-now-3 23")
    asking="" urgent="" building=3 others=0 cap=3 left=-1 pct="" now=running inuse=3 running=3 sampled=$((SECONDS - SAMPLE - 1)) ktried=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    asked >/dev/null || exit 1
    turnask; ev_wait sampled 15; echo "asking=$asking"; stdb ask samples | jq -sc "last | {queued, wait}"'
  [ "$RC" = 0 ] && grep -qx 'asking=' "$T/$CASE/run.out" && [ "$(jq -c .now "$ST/control.json")" = '[]' ] \
    && [ "$(sort "$STUB/closed" 2>/dev/null)" = 4 ] && [ "$(wc -l < "$STUB/listed" 2>/dev/null)" = 1 ] \
    && grep -qx '{"queued":1,"wait":{"6":"cap"}}' "$T/$CASE/run.out" \
    || fail "full-cap turn with now list, ready umbrella #4 and sample due called gh issue list $(wc -l < "$STUB/listed" 2>/dev/null) times or mis-closed/sampled (rc $RC): $(cat "$STUB/closed" "$ST/control.json" "$T/$CASE/run.out" 2>/dev/null)"
}

# Self-heals entry heae6ab7e7c4d. Bug it catches: adopted() kept a pin numbered above every open issue even on a fresh
# list read after order was set, so pinning #1 and #2 and then closing #2 on GitHub without a landed card left [1,2]
# in order forever. A pin added after <seen> was read (#9) still stays, while closed #2 (already in <seen>.order) drops,
# and an empty fresh list drops remaining pins too.
t_h19badoptpinclosed() {
  setup "$(jq -cs . <(issue 1 2026-01-01 P1))"
  ctlset '.order = [1, 2]'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'seen=$(ctl); i=$(cat "$STUB/issues.json")
    lockedfor "test adopt 1" adopt "$i" "$seen" || exit 9; jq -c "{closed: .order}" "$CONTROL"
    ctlput "$(ctl)" "$(ctl | jq -c ".order = [1, 9]")" || exit 9
    lockedfor "test adopt 2" adopt "$i" "$seen" || exit 9; jq -c "{newer: .order}" "$CONTROL"
    seen2=$(ctl); lockedfor "test adopt 3" adopt "[]" "$seen2" || exit 9; jq -c "{empty: .order}" "$CONTROL"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'{"closed":[1]}\n{"newer":[1,9]}\n{"empty":[]}' ] \
    || fail "adopt with <seen> did not drop closed newest pin #2, keep post-read pin #9, or clear on empty fresh list (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: pickedput() took #5 out of now and nowAt, and when its picked line could not be appended put #5 back
# in now with no nowAt, so adopted() took the request as older than every read and a list read before it dropped it.
# A failed write must also keep #5 ahead of #6 with both request times intact.
t_h19bpickrestore() {
  setup '[]'
  ctlset '.now = [5, 6] | .nowAsked = 2 | .nowAt = {"5": 1, "6": 2} | .nowSince = {"5":"2026-01-01T00:00:00Z","6":"2026-01-01T00:00:01Z"}'
  local before
  before=$(jq -cS '[.now, .nowAt, .nowSince]' "$ST/control.json")
  touch "$ST/cards.jsonl" && chmod a-w "$ST/cards.jsonl" || fail "the card records could not be made read-only"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'pickedput "{\"card\":\"c5-5\",\"issue\":5,\"step\":\"picked\"}" 5 c5-5; echo "rc=$?"'
  chmod u+w "$ST/cards.jsonl"
  grep -qx 'rc=1' "$T/$CASE/run.out" && [ "$(jq -cS '[.now, .nowAt, .nowSince]' "$ST/control.json")" = "$before" ] \
    || fail "pickedput of #5 with the records not writable did not restore request order and times (want $before): $(cat "$ST/control.json" "$T/$CASE/run.out")"
}

# Bug it catches: filingissues() read only each issue's newest card through landstate() instead of the issue's last
# landed, filed or blocked line, so adopt kept #20 (whose last such line is c1-20's blocked) and dropped #22 (whose
# last such line is c1-22's landed with filing).
t_h19bpinfilingcards() {
  setup "$(jq -cs . <(issue 21 2026-01-01 P2))"
  printf '%s\n' \
    '{"card":"c1-20","issue":20,"step":"picked","time":"2026-11-01T00:00:00Z","result":"ok"}' \
    '{"card":"c2-20","issue":20,"step":"picked","time":"2026-11-01T00:01:00Z","result":"ok"}' \
    '{"card":"c2-20","issue":20,"step":"landed","time":"2026-11-01T00:02:00Z","result":"ok","filing":true}' \
    '{"card":"c1-20","issue":20,"step":"blocked","time":"2026-11-01T00:03:00Z","result":"blocked"}' \
    '{"card":"c1-22","issue":22,"step":"landed","time":"2026-11-01T00:00:00Z","result":"ok","filing":true}' \
    '{"card":"c2-22","issue":22,"step":"picked","time":"2026-11-01T00:01:00Z","result":"ok"}' >> "$ST/cards.jsonl"
  ctlset '.order = [20, 22]'
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'i=$(cat "$STUB/issues.json"); lockedfor "the test adopt" adopt "$i" || exit 9; jq -c .order "$CONTROL"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[22]' ] \
    || fail "adopt did not drop #20 (last landed/filed/blocked is c1-20 blocked) and keep #22 (last is c1-22 landed with filing) (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: sourcing lib/fileeach.sh without lib/slots.sh (as commands/tests-reset.sh does) left closefds
# undefined, so fe_clock() and fileeach()'s waiter closed no inherited descriptors.
t_fileeachclosefds() {
  local d=$T/$CASE rc
  mkdir -p "$d" && mkfifo "$d/p" && printf 'exit 0\n' > "$d/one.sh" || fail "setup"
  # shellcheck disable=SC2016 # expanded in the inner bash
  bash -c '
    . "$1/lib/fileeach.sh" || exit 9
    ( exec 9>"$2/p"; fe_clock $$ 30 "$2/w" 30 "$2/g" ) </dev/null >/dev/null 2>&1 & c=$!
    timeout "$3" cat "$2/p" >/dev/null; rc=$?
    kill "$c" 2>/dev/null; wait "$c" 2>/dev/null
    [ "$rc" = 0 ] || exit "$rc"
    fileeach one bash "BEGIN { print 30; exit }" "BEGIN { print n }" "$2/log" "$2/one.sh" >/dev/null
  ' _ "$SRC" "$d" "$(loadlimit 5)"
  rc=$?
  [ "$rc" = 0 ] && grep -qxF -- "-- ok $d/one.sh" "$d/log" \
    || fail "fileeach.sh sourced alone did not close inherited fd 9 in fe_clock or failed fileeach one (rc $rc): $(cat "$d/log" 2>&1)"
}

# Bug it catches: fileeach() replaced HOME with a missing /tmp/conveyor-path.*.home under tracing without exporting
# CARGO_HOME and RUSTUP_HOME, so a Rust test failed to find cargo installed under ~/.cargo/bin on the Test step.
t_fileeachcargo() {
  local d=$T/$CASE rc out
  mkdir -p "$d/h1/.cargo" "$d/h1/.rustup" "$d/h2" "$d/deps" "$d/custom-c" "$d/custom-r" || fail "setup"
  printf 'printf "HOME=%%s|CARGO=%%s|RUSTUP=%%s\\n" "$HOME" "${CARGO_HOME:-<unset>}" "${RUSTUP_HOME:-<unset>}" > "$1"\n' > "$d/show.sh"
  # 1. Existing ~/.cargo and ~/.rustup are exposed when unset while HOME moves.
  # shellcheck disable=SC2016 # expanded in the inner bash
  out=$(env -u CARGO_HOME -u RUSTUP_HOME HOME="$d/h1" CONVEYOR_DEPS_DIR="$d/deps" CONVEYOR_DEPS_LIB="$d/no.so" \
    bash -c '. "$1/lib/fileeach.sh" && fileeach one "bash \"\$CONVEYOR_TEST_FILE\" \"$2/o1\"" "BEGIN { print 30; exit }" "BEGIN { print n }" "$2/l1" "$2/show.sh"' _ "$SRC" "$d" 2>&1)
  rc=$?
  [ "$rc" = 0 ] && [ -s "$d/o1" ] || fail "fileeach traced run 1 failed (rc $rc): $out"
  out=$(cat "$d/o1")
  [[ $out == "HOME=/tmp/conveyor-path."*".home|CARGO=$d/h1/.cargo|RUSTUP=$d/h1/.rustup" ]] \
    || fail "fileeach did not preserve CARGO_HOME/RUSTUP_HOME when HOME moved: $out"
  # 2. Missing ~/.cargo and ~/.rustup stay unset.
  # shellcheck disable=SC2016 # expanded in the inner bash
  env -u CARGO_HOME -u RUSTUP_HOME HOME="$d/h2" CONVEYOR_DEPS_DIR="$d/deps" CONVEYOR_DEPS_LIB="$d/no.so" \
    bash -c '. "$1/lib/fileeach.sh" && fileeach one "bash \"\$CONVEYOR_TEST_FILE\" \"$2/o2\"" "BEGIN { print 30; exit }" "BEGIN { print n }" "$2/l2" "$2/show.sh"' _ "$SRC" "$d" >/dev/null 2>&1 \
    || fail "fileeach traced run 2 failed"
  out=$(cat "$d/o2")
  [[ $out == "HOME=/tmp/conveyor-path."*".home|CARGO=<unset>|RUSTUP=<unset>" ]] \
    || fail "fileeach set CARGO_HOME/RUSTUP_HOME though ~/.cargo and ~/.rustup were absent: $out"
  # 3. Caller-supplied CARGO_HOME and RUSTUP_HOME are not overwritten.
  # shellcheck disable=SC2016 # expanded in the inner bash
  env HOME="$d/h1" CARGO_HOME="$d/custom-c" RUSTUP_HOME="$d/custom-r" CONVEYOR_DEPS_DIR="$d/deps" CONVEYOR_DEPS_LIB="$d/no.so" \
    bash -c '. "$1/lib/fileeach.sh" && fileeach one "bash \"\$CONVEYOR_TEST_FILE\" \"$2/o3\"" "BEGIN { print 30; exit }" "BEGIN { print n }" "$2/l3" "$2/show.sh"' _ "$SRC" "$d" >/dev/null 2>&1 \
    || fail "fileeach traced run 3 failed"
  out=$(cat "$d/o3")
  [[ $out == "HOME=/tmp/conveyor-path."*".home|CARGO=$d/custom-c|RUSTUP=$d/custom-r" ]] \
    || fail "fileeach overwrote caller CARGO_HOME/RUSTUP_HOME: $out"
}

# Self-heals entries ha3f4588b0c4c and hbc578447924e. Bug it catches: sample() checked passed NOWISSUES before
# p_newer "$ISSUES" "$SAMPLE", so on a full-cap no-pick turn with a non-empty now list while ISSUES was still fresh,
# sample() ran farstates() and made extra gh issue view calls instead of reading fresh ISSUES.
t_h19bnowfresh() {
  setup "$(jq -cs '.[0].body = "Depends on: other/repo#3" | .' <(issue 6 2026-01-01 P2))"
  ctlset '.now = [5]'
  for i in 1 2 3; do
    jq -cn --arg c "c-now-$i" --argjson n $((20 + i)) '{card: $c, issue: $n, step: "picked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main", beyond: "control now"}' >> "$ST/cards.jsonl"
  done
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'NOWMAX=3; cd "$R" || exit 8; asked > /dev/null && rm -f "$STUB/far-viewed"; reading() { :; }
    eval "real_$(declare -f sample)"; sample() { real_sample "$@"; ev_signal sampled; }
    declare -A shuts=() took=() mine=([101]="c-now-1 21" [102]="c-now-2 22" [103]="c-now-3 23")
    asking="" urgent="" building=3 others=0 cap=3 left=-1 pct="" now=running inuse=3 running=3 sampled=$((SECONDS - SAMPLE - 1)) ktried=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    turnask; ev_wait sampled 15; echo "asking=$asking"; stdb ask samples | jq -sc "last | {queued}"'
  [ "$RC" = 0 ] && grep -qx 'asking=' "$T/$CASE/run.out" && [ "$(jq -c .now "$ST/control.json")" = '[]' ] \
    && grep -qx '{"queued":1}' "$T/$CASE/run.out" \
    || fail "full-cap turn with fresh ISSUES and now list did not drop #5 or write sample (rc $RC): $(cat "$ST/control.json" "$T/$CASE/run.out")"
  [ ! -e "$STUB/far-viewed" ] || fail "sample() ran farstates() (gh issue view) though ISSUES was fresh: $(cat "$STUB/far-viewed")"
}
