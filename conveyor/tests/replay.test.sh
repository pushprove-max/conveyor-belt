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
