#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: each snapshot build that ends appends its stage times to snapshot.json.times (snaptimesadd(),
# commands/snapshot.sh), with the Python build's own stages from its snaptimes line (snappytimes; assemble.run()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The writers' pipes (snapkept_pipe, snapkept_ended) are in helpers/snapkept.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapkept.sh"

# snaptimes_shim <program> <bash lines>: a <program> on $T/$CASE/bin that runs the lines (with real, the program on
# PATH, and $@ its arguments), then the real program. Each case puts the folder first on PATH for its snapshot call.
snaptimes_shim() {
  local real; real=$(type -P "$1") || fail "no $1 on PATH"
  mkdir -p "$T/$CASE/bin" && printf '%s\n' '#!/usr/bin/env bash' "real=$(printf '%q' "$real")" "$2" 'exec "$real" "$@"' > "$T/$CASE/bin/$1" \
    && chmod +x "$T/$CASE/bin/$1" || fail "the $1 shim was not made"
}
# snaptimes_line: the last line of snapshot.json.times, in line; fails when there is none or it is not one object.
snaptimes_line() {
  line=$(tail -n 1 "$ST/snapshot.json.times" 2>&1) && jq -e 'objects' <<<"$line" > /dev/null 2>&1 || fail "no times line was appended: $line"
}

# Bug it catches: a build's stages were not timed, timed in the wrong place, or left out of the line, so the times
# could not say where a slow build spends its wait. Each stage is slowed by D seconds where it runs: the lock and the
# GitHub folder's lock (a flock shim, by the lock file on fd 9), the facts (the jq of snapfacts that folds the CLIs
# found), the move into snapshot.json (an mv shim), and in the Python build each of its stages' functions (a python3
# shim that wraps them before it runs the build as snappy asks it). Each stage must take D and under D + 3 s, python
# at least the sum of its own stages, total at least the sum of the shell's stages, and the line is the build's alone.
t_snaptimes() {
  local D=0.3 line k v sum
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"; landed 1 >> "$ST/cards.jsonl" || fail "the card record was not written"
  # p_fdis (lib/portable.sh), not a test of /dev/fd/9 -ef: on macOS /dev/fd/9 is no link to the lock file.
  snaptimes_shim flock ". $(printf '%q' "$SRC/lib/portable.sh"); { p_fdis 9 $(printf '%q' "$ST/snapshot.json.lock") || p_fdis 9 $(printf '%q' "$ST/snapgh.lock"); } && sleep $D" # sleep: the delay the stage is slowed by
  snaptimes_shim mv "[ \"\${!#}\" != $(printf '%q' "$ST/snapshot.json") ] || sleep $D" # sleep: the delay the stage is slowed by
  snaptimes_shim jq "[[ \$* != *'split(\"\\u0000\")'* ]] || sleep $D" # sleep: the delay the stage is slowed by
  snaptimes_shim python3 "[ \"\${4-}\" != pylib.snapshot.__main__ ] || exec \"\$real\" -S -c 'import sys, time
if sys.path[:1] == [\"\"]: del sys.path[0]
from pylib.snapshot import assemble, healthrun, parts, rowsio, snaptail, tests
def slow(m, n):
    g = getattr(m, n)
    setattr(m, n, lambda *a, **k: (time.sleep($D), g(*a, **k))[1])
for m, n in ((assemble, \"copied\"), (rowsio, \"keptrows\"), (rowsio, \"archrows\"), (tests, \"parts\"), (parts, \"priced\"),
             (snaptail, \"history\"), (healthrun, \"health_\"), (assemble, \"enc\")):
    slow(m, n)
import runpy; runpy.run_module(sys.argv.pop(1), run_name=\"__main__\", alter_sys=True)' \"\${@:4}\""
  PATH=$T/$CASE/bin:$PATH loop snapshot --fresh > /dev/null 2> "$T/$CASE/err" || fail "the snapshot exited non-zero: $(head -c 400 "$T/$CASE/err")"
  ! grep -q '^snaptimes ' "$T/$CASE/err" || fail "the Python build's snaptimes line reached the caller's stderr: $(grep '^snaptimes ' "$T/$CASE/err")"
  [ "$(wc -l < "$ST/snapshot.json.times")" = 1 ] || fail "one build appended $(wc -l < "$ST/snapshot.json.times") lines, not one"
  snaptimes_line
  jq -e '(.at | test("^20[0-9-]+T[0-9:]+Z$")) and (.pid | type) == "number" and .fresh == true and .ok == true and .why == null' <<<"$line" > /dev/null \
    || fail "the line is not {at, pid, fresh: true, ok: true, why: null} of a --fresh build that was kept: $line"
  [ "$(jq -r '.s | keys_unsorted | join(" ")' <<<"$line")" = 'lockWait github facts records python rows archive tests pricing history parts write publish total' ] \
    || fail "the stages are not each one that ran, in order (no gap: a --fresh build waits none): $(jq -c .s <<<"$line")"
  for k in lockWait github facts records rows archive tests pricing history parts write publish; do
    v=$(jq -r --arg k "$k" '.s[$k]' <<<"$line")
    [[ $v =~ ^[0-9]+\.[0-9]{3}$ ]] && jq -en --argjson v "$v" "\$v >= $D and \$v < $D + 3" > /dev/null || fail "the stage $k took $v s, not the $D s it was slowed by: $line"
  done
  jq -e '.s as $s | $s.python >= ([$s.records, $s.rows, $s.archive, $s.tests, $s.pricing, $s.history, $s.parts, $s.write] | add)' <<<"$line" > /dev/null \
    || fail "python is under the sum of its own stages: $line"
  sum=$(jq '.s as $s | [$s.lockWait, $s.github, $s.facts, $s.python, $s.publish] | add' <<<"$line")
  jq -e --argjson n "$sum" '.s.total >= $n' <<<"$line" > /dev/null || fail "total is under the sum of the shell's stages ($sum): $line"
}

# Bug it catches: a build that failed appended no line, or one with no reason, so the times showed only the builds
# that worked. The build (a python3 shim for it) fails with a message: the line says ok false, the reason as the
# failure record has it, and no publish (nothing was moved into place).
t_snaptimesfail() {
  local line
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"
  snaptimes_shim python3 '[ "${4-}" != pylib.snapshot.__main__ ] || { echo "conveyor: the build broke here" >&2; exit 1; }'
  PATH=$T/$CASE/bin:$PATH loop snapshot --fresh > /dev/null 2>&1 && fail "the snapshot with its build failing exited 0"
  snaptimes_line
  jq -e '.ok == false and .why == "conveyor: the build broke here" and .fresh == true' <<<"$line" > /dev/null \
    || fail "the failed build's line is not ok false with its reason: $line"
  [ "$(jq -r '.why' <<<"$line")" = "$(jq -r .error "$ST/snapshot.json.failed")" ] || fail "the line's reason is not the failure record's: $line"
  [ "$(jq -r '.s | keys_unsorted | join(" ")' <<<"$line")" = 'lockWait github facts python total' ] \
    || fail "the failed build's stages are not those that ran (no Python stage line, no publish): $(jq -c .s <<<"$line")"
}

# Bug it catches: the file grew with each build for good. 500 lines are there; the build that writes the 501st cuts
# the file to its last 500: the oldest goes, the new one is last.
t_snaptimescut() {
  local line
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"
  jq -cn 'range(1; 501) | {n: .}' > "$ST/snapshot.json.times" || fail "the 500 lines were not written"
  loop snapshot --fresh > /dev/null || fail "the snapshot exited non-zero"
  [ "$(wc -l < "$ST/snapshot.json.times")" = 500 ] || fail "the 501st line left $(wc -l < "$ST/snapshot.json.times") lines, not 500"
  [ "$(head -n 1 "$ST/snapshot.json.times")" = '{"n":2}' ] && [ "$(sed -n 499p "$ST/snapshot.json.times")" = '{"n":500}' ] \
    || fail "the cut did not keep the last 500 lines: first $(head -n 1 "$ST/snapshot.json.times"), 499th $(sed -n 499p "$ST/snapshot.json.times")"
  snaptimes_line; jq -e '.ok == true' <<<"$line" > /dev/null || fail "the new line is not last: $line"
}

# Bug it catches (#2865 review): the line the live feed leaves for a build it killed while another build held the lock
# (snapshot.json.times.<group>.pending, pylib/watch.py) never reached the times, or a pending file of another shape was
# taken in part or kept for good. 499 lines are there, and four pending files: the feed's line, one of another shape,
# an empty one and one of two lines. One build adds the feed's line, then its own: 501 lines cut to the last 500. Each
# odd file is said with its file and line, and no pending file is left.
t_snaptimespending() {
  local line p=$T/$CASE/err ok='{"at":"2026-12-04T19:58:19Z","pid":77,"fresh":false,"ok":false,"why":"timed out after 120 s","s":{"facts":3.000,"total":9.500}}'
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"
  jq -cn 'range(1; 500) | {n: .}' > "$ST/snapshot.json.times" && printf '%s\n' "$ok" > "$ST/snapshot.json.times.77.pending" \
    && echo '{"at":"x","pid":1}' > "$ST/snapshot.json.times.78.pending" && : > "$ST/snapshot.json.times.79.pending" \
    && printf '%s\n' "$ok" "$ok" > "$ST/snapshot.json.times.80.pending" || fail "the times and pending files were not written"
  loop snapshot --fresh > /dev/null 2> "$p" || fail "the snapshot exited non-zero: $(head -c 400 "$p")"
  [ "$(wc -l < "$ST/snapshot.json.times")" = 500 ] && [ "$(head -n 1 "$ST/snapshot.json.times")" = '{"n":2}' ] \
    && [ "$(sed -n 499p "$ST/snapshot.json.times")" = "$ok" ] \
    || fail "the feed's pending line is not before the build's own, in the last 500: $(sed -n '1p;498,499p' "$ST/snapshot.json.times")"
  snaptimes_line; jq -e '.ok == true' <<<"$line" > /dev/null || fail "the build's own line is not last: $line"
  local n at
  for n in 78:1 79:1 80:2; do at=${n#*:} n=${n%%:*}
    grep -qF "conveyor: $ST/snapshot.json.times.$n.pending line $at is not a timed-out build's times line" "$p" \
      || fail "the pending file $n of another shape was not said with its line $at: $(head -c 600 "$p")"
  done
  [ -z "$(find "$ST" -maxdepth 1 -name 'snapshot.json.times.*.pending')" ] || fail "pending files were left: $(ls "$ST")"
  [ "$(grep -c '"pid":77,' "$ST/snapshot.json.times")" = 1 ] || fail "a refused pending line reached the times: $(grep -c '"pid":' "$ST/snapshot.json.times")"
}

# Bug it catches: a snaptimes line of another shape was read in part, so a stage not known or a time not in seconds
# reached the file. The build (real, its own line left out) gives one with a stage not known: it is said with its file
# and line, and the line keeps the shell's stages and none of the Python build's.
t_snaptimesbad() {
  local line
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"
  snaptimes_shim python3 '[ "${4-}" != pylib.snapshot.__main__ ] || { "$real" "${@:1:$#-1}" || exit; echo "snaptimes rows=0.100 bogus=1.000" >&2; exit 0; }'
  PATH=$T/$CASE/bin:$PATH loop snapshot --fresh > /dev/null 2> "$T/$CASE/err" || fail "the snapshot exited non-zero: $(head -c 400 "$T/$CASE/err")"
  grep -q "^conveyor: $ST/snapshot.json.err line [0-9][0-9]* is not snaptimes <stage>=<seconds> .*: bogus=1.000;" "$T/$CASE/err" \
    || fail "the snaptimes line of another shape was not said with its file and line: $(head -c 400 "$T/$CASE/err")"
  snaptimes_line
  [ "$(jq -r '.s | keys_unsorted | join(" ")' <<<"$line")" = 'lockWait github facts python publish total' ] \
    || fail "a refused snaptimes line still gave stages: $(jq -c .s <<<"$line")"
}

# Bug it catches: the background writer, which makes most builds, appended no line, or no gap (the wait of SNAPGAP
# seconds after the last build began). After a kept build, a record line makes the snapshot due; a reader starts the
# writer, and the case waits for it to end on its pipe. Real writer and real SNAPGAP wait: the gap is that writer's own.
# A sleep shim logs the whole seconds of SNAPGAP's sleep (1 to 5) the writer asks for, the known delay: the gap must
# take that and under it + 3 s, and total at least the sum of the writer's shell stages, the gap among them.
t_snaptimesgap() {
  local line g sum
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"
  loop snapshot --fresh > /dev/null || fail "the first snapshot exited non-zero"
  landed 1 >> "$ST/cards.jsonl" || fail "the card record was not written"
  snaptimes_shim sleep "[[ \$* != [1-5] ]] || echo \"\$1\" >> $(printf '%q' "$T/$CASE/gapslept")"
  snapkept_pipe writers; PATH=$T/$CASE/bin:$PATH loop snapshot < /dev/null > /dev/null 7> "$T/$CASE/writers.pipe" || fail "the reader exited non-zero"
  snapkept_ended writers
  [ "$(wc -l < "$ST/snapshot.json.times")" = 2 ] || fail "the writer's build did not append one line after the first: $(cat "$ST/snapshot.json.times")"
  g=$(cat "$T/$CASE/gapslept" 2>&1); [[ $g =~ ^[1-5]$ ]] || fail "the writer did not sleep its gap once: $g"
  snaptimes_line
  jq -e --argjson g "$g" '.fresh == false and .ok == true and .s.gap >= $g and .s.gap < $g + 3 and (.s | has("lockWait") and has("publish"))' <<<"$line" > /dev/null \
    || fail "the writer's line is not a kept build whose gap took the $g s it slept: $line"
  sum=$(jq '.s as $s | [$s.lockWait, $s.gap, $s.github, $s.facts, $s.python, $s.publish] | map(values) | add' <<<"$line")
  jq -e --argjson n "$sum" '.s.total >= $n' <<<"$line" > /dev/null || fail "total is under the sum of the writer's shell stages ($sum): $line"
}

# Bug it catches: `snapshot --times` (snaptimesprint, commands/snapshot.sh) gave a wrong count, p50, p95 or max of a
# stage over the kept lines (unsorted, a stage left out, a line with no such stage counted), left total off the last
# row, printed a row for a stage no line has, started a build, gave no text when no build has ended (no file or an
# empty one), dropped a time under one second, or read a line of another shape in part. The 20 lines are written
# newest first; on line n each of the 15 stages, the i-th in the build's order, takes (n + 100 i) / 1000 seconds, so
# each time of the first ten stages (python among them) is under one second, and python is on the even lines only. No
# snapshot is kept, so a call that built one would leave snapshot.json.
t_snaptimesprint() {
  local out want i=0 k n p50 p95 max stages='lockWait gap github facts records python rows archive tests pricing history parts write publish total'
  setup "[$(issue 1 2026-01-01)]"; mkdir -p "$ST"
  jq -cn --arg st "$stages" '($st | split(" ")) as $o | range(20; 0; -1) as $n | {at: "2026-01-01T00:00:00Z", pid: $n, fresh: false,
    ok: true, why: null, s: ([$o | to_entries[] | select(.value != "python" or $n % 2 == 0) | {key: .value, value: (($n + 100 * .key) / 1000)}] | from_entries)}' \
    > "$ST/snapshot.json.times" || fail "the 20 lines were not written"
  want='stage      count       p50       p95       max'
  for k in $stages; do
    # In milliseconds: python's 10 even values: p50 is the 5th (10), p95 the 10th (20); the others' 20: p50 the 10th,
    # p95 the 19th.
    if [ "$k" = python ]; then n=10 p50=10 p95=20; else n=20 p50=10 p95=19; fi
    p50=$((p50 + 100 * i)) p95=$((p95 + 100 * i)) max=$((20 + 100 * i)) i=$((i + 1))
    want+=$'\n'$(printf '%-9s %6d %5d.%03d %5d.%03d %5d.%03d' "$k" "$n" $((p50 / 1000)) $((p50 % 1000)) $((p95 / 1000)) $((p95 % 1000)) $((max / 1000)) $((max % 1000)))
  done
  out=$(loop snapshot --times 2> "$T/$CASE/err") || fail "snapshot --times exited non-zero: $(head -c 400 "$T/$CASE/err")"
  [ "$out" = "$want" ] || fail "snapshot --times printed, of the 20 lines:"$'\n'"$out"$'\n'"not:"$'\n'"$want"
  [ ! -e "$ST/snapshot.json" ] || fail "snapshot --times started a build: snapshot.json is there"
  # The live feed's line of a build it killed (watch.py) has total alone: no other stage gets a row.
  echo '{"at":"2026-01-01T00:00:00Z","pid":7,"fresh":false,"ok":false,"why":"timed out after 120 s","s":{"total":120.000}}' > "$ST/snapshot.json.times"
  want=$(printf '%s\n' 'stage      count       p50       p95       max' 'total          1   120.000   120.000   120.000')
  out=$(loop snapshot --times) && [ "$out" = "$want" ] || fail "snapshot --times of one total-only line printed:"$'\n'"$out"$'\n'"not:"$'\n'"$want"
  : > "$ST/snapshot.json.times"
  out=$(loop snapshot --times) || fail "snapshot --times with an empty file exited non-zero"
  [ "$out" = 'no snapshot build has ended since the times were kept' ] || fail "snapshot --times with an empty file printed: $out"
  jq -cn 'range(20) | {s: {total: 1}}' > "$ST/snapshot.json.times"
  echo '{"s":{"nope":1}}' >> "$ST/snapshot.json.times"
  out=$(loop snapshot --times 2> "$T/$CASE/err") && fail "snapshot --times took a line with a stage it does not know: $out"
  [ -z "$out" ] && grep -q 'snapshot.json.times line 21 is not' "$T/$CASE/err" \
    || fail "snapshot --times did not refuse line 21 alone, by its number: out $out, err $(head -c 400 "$T/$CASE/err")"
  rm -f "$ST/snapshot.json.times"
  out=$(loop snapshot --times) || fail "snapshot --times with no file exited non-zero"
  [ "$out" = 'no snapshot build has ended since the times were kept' ] || fail "snapshot --times with no file printed: $out"
  [ ! -e "$ST/snapshot.json" ] || fail "snapshot --times with no file started a build: snapshot.json is there"
}
