#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the judge replay study (`conveyor.sh pick replay judge`, lib/replay.sh).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# coderepo(), the engine clone t_replayjqran runs the replay command from.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"

# Bug: the replay judge's brief put the issue under `# The issue` and gave no `# Card record`, so the card rules'
# bounds of the request (from `# Issue` to `# Card record`) named two headings the replay judge never got; and its
# card record ran up to and with the review line under replay, whose rulings the replay judge must not see. The case
# runs replay() itself, with the case list, the rebuilt worktree and the judge call stubbed, and reads the brief
# replay() passed to the judge: the live brief's # Issue part (issuepart()) and the card's lines from before its review
# alone; an issue that cannot be read (#9, not on the stub's GitHub) keeps both headings.
t_replaybrief() {
  setup "[$(issue 5 2026-01-01)]"; local o b5 b9
  printf '%s\n' '{"card":"c5","issue":5,"step":"picked","time":"2026-11-01T00:00:00Z","result":"ok"}' \
    '{"card":"c5","issue":5,"step":"review","time":"2026-11-01T12:00:00Z","result":"ok","judge":{"accepted":[1]}}' \
    '{"card":"c5","issue":5,"step":"landed","time":"2026-11-02T00:00:00Z","result":"ok"}' >> "$ST/cards.jsonl"
  fx_in '. "$SRC/lib/replay.sh" || exit 9
    replaycases() { local f="{\"findings\":[{\"n\":1,\"finding\":\"[P2] x\",\"place\":\"inside\",\"ruling\":\"accept\"}],\"judge\":{}}"
      printf "%s\n" "{\"card\":\"c5\",\"issue\":5,\"time\":\"2026-11-01T12:00:00Z\"}" "{\"card\":\"c9\",\"issue\":9,\"time\":\"2026-11-01T12:00:00Z\"}" | jq -c ". + $f"; }
    replaywt() { mkdir -p "$2/wt"; }
    judgecall() { printf "%s\n" "$3" > "$T/$CASE/brief.$(jq -r .issue "${1%/wt}/case")"
      printf "%s\n" "F1 DECLINE: other: first" "F1 ACCEPT: harm: last. Cost to every card: none" > "$1.judge"; echo "{}"; }
    replay judge "$(seat judge | jq -r .model)"'
  # A repeated finding used to count as unanswered even when its last ruling agreed.
  tail -1 "$T/$CASE/run.out" | jq -e '.agree == 2 and .unanswered == 0' >/dev/null || fail "replay lost the last F1: $(cat "$T/$CASE/run.out")"
  b5=$(cat "$T/$CASE/brief.5" 2>/dev/null); b9=$(cat "$T/$CASE/brief.9" 2>/dev/null)
  o=$(sed -n '/^# Card record$/,/^$/p' <<<"$b5" | sed '1d;/^$/d' | jq -r .step 2>&1 | tr '\n' ' ')
  [ "$(sed -n 1p <<<"$b5")" = "# Issue #5: title 5" ] && grep -qx 'body of 5' <<<"$b5" && [ "$o" = "picked " ] \
    && [ "$(sed -n 1,3p <<<"$b9")" = $'# Issue #9 (its text could not be read)\n\n# Card record' ] \
    || fail "replay judge: the brief given the judge has not the live brief's # Issue and # Card record headings, or holds card lines from the review on (steps: $o; rc $RC): $(cat "$T/$CASE/run.out"); brief 5: $b5; brief 9: $b9"
}

# Bug it catches: jqran() (lib/paths.sh), which the replay judge's judgetry() runs, called ownclone(), which only
# lib/install.sh defined, and `pick replay` sources no install.sh: from a checkout each judge call printed `ownclone:
# command not found` and read jq/judgelines.jq from disk, not at RAN. The case runs the real `conveyor.sh pick replay
# judge` from a clone of the engine (coderepo) whose judgelines.jq on disk is not the one at its HEAD ($B, its RAN):
# only the case list, the case's worktree and the judge's CLI run (judgerun(), which keeps the jq text judgetry()
# read) are stubbed, at the end of the clone's lib/replay.sh, the last file the replay command sources.
t_replayjqran() {
  setup "[$(issue 5 2026-01-01)]"; coderepo; local out m
  fx_in 'seat judge | jq -r .model'; m=$(<"$T/$CASE/run.out")
  printf '%s\n' '# on disk only' >> "$D/conveyor/jq/judgelines.jq"
  # shellcheck disable=SC2016 # expanded in the replay command's shell
  printf '%s\n' 'replaycases() { printf "%s\n" "{\"card\":\"c5\",\"issue\":5,\"time\":\"2026-11-01T12:00:00Z\",\"findings\":[{\"n\":1,\"finding\":\"[P2] x\",\"place\":\"inside\",\"ruling\":\"accept\"}],\"judge\":{}}"; }' \
    'replaywt() { mkdir -p "$2/wt"; }' 'judgerun() { printf "%s" "$jl" > "$JLREAD"; return 1; }' >> "$D/conveyor/lib/replay.sh"
  out=$(cd "$R" && JLREAD=$T/$CASE/jl CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$D/conveyor/conveyor.sh" pick replay judge "$m" 2>&1)
  ! grep -q 'command not found' <<<"$out" && [ -s "$T/$CASE/jl" ] && [ "$(cat "$T/$CASE/jl")" = "$(git -C "$D" show "$B:conveyor/jq/judgelines.jq")" ] \
    || fail "pick replay judge from a checkout did not read judgelines.jq at RAN with no error (read: $(head -c 200 "$T/$CASE/jl" 2>&1)): $out"
}

# Executable check for the replaycases() cleanup (judged() always wrote judge.before with judge.read, so no real record
# differs on main): legacy lines without judge.before fall back to time less judge.sec for declined findings (before),
# lines with judge.before keep it, and OUTSIDE rulings still cut off at judge.read.
t_replaycases() {
  setup '[]'
  printf '%s\n' \
    '{"card":"c1","issue":5,"repo":"main","step":"review","time":"2026-11-01T10:00:00Z","result":"NO-GO","judge":{"sec":10,"accepted":[{"n":1,"finding":"[P2] a","place":"inside","reason":"r"}],"outside":[{"n":2,"finding":"[P2] early-out","place":"outside","effect":"harm","reason":"r1"}]}}' \
    '{"card":"c2","issue":5,"repo":"main","step":"review","time":"2026-11-01T11:30:00Z","result":"NO-GO","judge":{"sec":10,"accepted":[{"n":1,"finding":"[P2] b","place":"inside","reason":"r"}],"outside":[{"n":2,"finding":"[P2] wait-out","place":"outside","effect":"harm","reason":"r2"}]}}' \
    '{"card":"c3","issue":5,"repo":"main","step":"review","time":"2026-11-01T12:00:00Z","result":"NO-GO","judge":{"sec":10,"read":"2026-11-01T11:00:00Z","before":["- kept (declined: w) [kind: other]"],"accepted":[{"n":1,"finding":"[P2] c","place":"inside","reason":"r"}]}}' \
    >> "$ST/cards.jsonl"
  printf '%s\n' \
    '{"card":"c1","issue":5,"repo":"main","time":"2026-11-01T09:00:00Z","finding":"[P2] d1","why":"w1","kind":"claim wrong"}' \
    '{"card":"c1","issue":5,"repo":"main","time":"2026-11-01T09:59:55Z","finding":"[P2] d2","why":"w2","kind":"claim wrong"}' \
    > "$ST/declined.jsonl"
  fx_in '. "$SRC/lib/replay.sh" || exit 9; replaycases 10 | jq -cs "map({card, before, outside})"'
  [ "$RC" = 0 ] \
    && [ "$(jq -c 'map(select(.card == "c1"))[0].before' "$T/$CASE/run.out")" = '["- [P2] d1 (declined: w1) [kind: claim wrong]"]' ] \
    && [ "$(jq -c 'map(select(.card == "c3"))[0] | [.before, .outside]' "$T/$CASE/run.out")" = '[["- kept (declined: w) [kind: other]"],["- [P2] early-out (ruled OUTSIDE: harm: r1)"]]' ] \
    || fail "replaycases did not use judge.before for c3, time-sec for legacy c1, and judge.read for c3 outside (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entries he52d5ce67f08 and h6695b425d9ff. Bug it catches: removing JUDGEINLINE=$(judgeinlined "$fs") from
# replay() (lib/replay.sh) brings back judgediffsay()'s `.rv/staged.diff` read hint in a Claude replay even when
# judgefindings() already inlined the whole small staged diff. Runs real replay() -> judgecall() -> judgeclaude()
# against the shared claude stub for both an inlined diff (hint absent) and a diff over JUDGEDIFFLINES (hint present).
t_replayinline() {
  setup "[$(issue 5 2026-01-01)]"
  printf '%s\n' '{"type":"result","is_error":false,"result":"F1 ACCEPT: harm: ok. Cost to every card: none","usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5}}' > "$STUB/claude-usage"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$SRC/lib/replay.sh" || exit 9
    replaycases() { printf "%s\n" "{\"card\":\"c5\",\"issue\":5,\"time\":\"2026-11-01T12:00:00Z\",\"findings\":[{\"n\":1,\"finding\":\"[P2] x\",\"place\":\"inside\",\"ruling\":\"accept\"}],\"judge\":{}}"; }
    replaywt() { git -C "$MAIN" -c core.hooksPath=/dev/null worktree add -q --detach "$2/wt" HEAD && printf "line1\nline2\n" > "$2/wt/a.txt" && git -C "$2/wt" add a.txt; }
    ( replay judge claude-sonnet-5-5 > /dev/null ) || exit 1
    cp "$STUB/brief" "$T/$CASE/brief.small" || exit 2
    ( JUDGEDIFFLINES=2 replay judge claude-sonnet-5-5 > /dev/null ) || exit 3
    cp "$STUB/brief" "$T/$CASE/brief.large" || exit 4'
  [ "$RC" = 0 ] && [ -s "$T/$CASE/brief.small" ] && [ -s "$T/$CASE/brief.large" ] \
    || fail "Claude replay did not finish both inline and large-diff runs (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qF '# The staged change (git diff --cached)' "$T/$CASE/brief.small" \
    && ! grep -qF '.rv/staged.diff' "$T/$CASE/brief.small" \
    || fail "small inlined diff in Claude replay kept the .rv/staged.diff read hint (or missed the inlined diff): $(grep -E 'staged\.diff|The staged change' "$T/$CASE/brief.small")"
  ! grep -qF '# The staged change (git diff --cached)' "$T/$CASE/brief.large" \
    && grep -qF '.rv/staged.diff' "$T/$CASE/brief.large" \
    || fail "large non-inlined diff in Claude replay lacked the .rv/staged.diff read hint: $(grep -E 'staged\.diff|The staged change' "$T/$CASE/brief.large")"
}
