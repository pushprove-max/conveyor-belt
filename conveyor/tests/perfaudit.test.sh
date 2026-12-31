#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Helper: run Python assertions directly against perfaudit_scan.scan() in one process per case.
perf_py() {
  PERFAUDIT_TOOLS="$SRC/tools" python3 "$SRC/tests/helpers/perfaudit_check.py" "$@"
}

# Bug it catches: quadratic-lookup missing linear scans/growing-prefix rescans (one-line loops, comprehensions and some/find callbacks too), hiding them behind another file's or function's
# Set of the same name, taking modes.js for the folder import './modes/', or flagging Set/Map/enums/paginated slices/strings/chained calls/loop item self-searches.
t_perfquadratic() { perf_py quadratic || fail "quadratic-lookup checks failed"; }

# Bug it catches: growing-copy missing repeated copy/spread/rebuild in loops or flagging in-place append/push/fixed-base/non-loop copies.
t_perfgrowingcopy() { perf_py growingcopy || fail "growing-copy checks failed"; }

# Bug it catches: db-n-plus-one missing loop DB queries (a closed transaction above the loop too) or flagging open transactions, double-emitting nested loops, executemany/batch, dirty worklists, or await-in-loop.
t_perfdbnplusone() { perf_py dbnplusone || fail "db-n-plus-one checks failed"; }

# Bug it catches: repeated-full-read missing invariant-source/refresh reads (an offset or mtime that no test uses, or a saved mtime that the loop never updates, too) or flagging per-item reads or reads that a seek, an mtime test or a lazy load guards.
t_perfrepeatedread() { perf_py repeatedread || fail "repeated-full-read checks failed"; }

# Bug it catches: late-limit missing full materialization with bounded escape (a cap held in a constant of any name too) or flagging generators, LIMIT, bare SELECT *, or a stored array that each write already cuts to the same limit.
t_perflatelimit() { perf_py latelimit || fail "late-limit checks failed"; }

# Bug it catches: process-fanout missing per-item spawns or flagging Go/Rust commands that never start, commands after a one-line loop, regex exec(), builtins, small lists, early-return probes, backoff loops, or user commands.
t_perfprocessfanout() { perf_py fanout || fail "process-fanout checks failed"; }

# Bug it catches: eager-startup missing single-branch startup loads or flagging multi-branch, unconditional, or deferred loads.
t_perfeagerstartup() { perf_py eager || fail "eager-startup checks failed"; }

# Bug it catches: scanner reading working-tree/untracked/excluded paths, reading doc and test blobs, running detectors outside --area, taking an unimported name as a bound, dropping whole-tree bounds under --area, or doing host reads/external spawns during scan().
t_perfpinned() {
  perf_py runtime_audit || fail "perfaudit_scan.py violated pure-stdlib / zero-binary / zero-read invariants"
  local repo=$T/$CASE/repo sha out1 out2 area_out bad_py
  mkdir -p "$repo/app" "$repo/shared" "$repo/node_modules/pkg" "$repo/vendor/lib" "$repo/docs" "$repo/tests" "$repo/fixtures"
  git -C "$repo" init -q && git -C "$repo" config user.email test@example.com && git -C "$repo" config user.name Test
  bad_py=$'def f(items):\n    seen = []\n    for x in items:\n        if x in seen:\n            continue\n        seen.append(x)\n    return seen\n'
  printf "SHARED_MODES = ('fast', 'slow', 'safe')\n" > "$repo/shared/enums.py"
  # Flagged when the scan does not know that SHARED_MODES, outside --area app, is a small fixed enum.
  printf 'from shared.enums import SHARED_MODES\ndef check_modes(items):\n    for x in items:\n        if any(m == x for m in SHARED_MODES):\n            pass\n' > "$repo/app/clean.py"
  # The same loop with no import: the enum of an unrelated file is no bound.
  sed 1d "$repo/app/clean.py" > "$repo/app/unlinked.py"
  printf '%s' "$bad_py" > "$repo/app/bad.py"
  printf 'export function f(a, b) { return a.map(x => b.includes(x)); }\n' > "$repo/node_modules/pkg/bad.js"
  printf 'function f(a,b){return a.map(x=>b.includes(x));}\n' > "$repo/app/bad.min.js"
  echo '{}' > "$repo/package-lock.json"
  # Each a blob of its own: the check of the blobs the scan reads tells files apart by their content.
  printf '%s# vendor\n' "$bad_py" > "$repo/vendor/lib/bad.py"
  printf '%s# area\n' "$bad_py" > "$repo/shared/bad.py"
  printf '%s# docs\n' "$bad_py" > "$repo/docs/bad.py"
  printf '%s# tests\n' "$bad_py" > "$repo/tests/test_bad.py"
  printf '%s# fixtures\n' "$bad_py" > "$repo/fixtures/bad.py"
  printf '\x00\x01\x02\x03' > "$repo/app/blob.bin"
  git -C "$repo" add -A && git -C "$repo" commit -qm 'pinned commit' || fail "commit failed"
  sha=$(git -C "$repo" rev-parse HEAD)
  # Mutate working tree and add untracked file after scanSha.
  echo 'def extra(items): return [x for x in items]' > "$repo/app/bad.py"
  printf '%s' "$bad_py" > "$repo/app/untracked.py"
  out1=$(python3 "$SRC/tools/perfaudit_scan.py" --repo "$repo" --sha "$sha" --project demo) || fail "cli scan failed"
  out2=$(python3 "$SRC/tools/perfaudit_scan.py" --repo "$repo" --sha "$sha" --project demo) || fail "cli rescan failed"
  [ "$out1" = "$out2" ] || fail "scanner output was not deterministic"
  jq -e '
    ([.candidates[].path] == ["app/bad.py", "app/unlinked.py", "shared/bad.py"]) and
    .candidates[0].detector == "quadratic-lookup" and
    (.candidates[0].pairIds[0] | test("^quadratic-lookup:[0-9a-f]{16}$")) and
    .candidates[0].resource == "CPU" and .candidates[0].condition == "Repeated work" and
    .candidates[0].fix == "INDEX" and .candidates[0].site.path == "app/bad.py" and
    (.skipped.vendored >= 3) and (.skipped.generated >= 1) and
    (.skipped.fixtures >= 1) and (.skipped.binary >= 1)
  ' <<<"$out1" >/dev/null || fail "unexpected pinned scan output: $out1"
  area_out=$(python3 "$SRC/tools/perfaudit_scan.py" --repo "$repo" --sha "$sha" --project demo --area app) || fail "area scan failed"
  jq -e '([.candidates[].path] == ["app/bad.py", "app/unlinked.py"]) and (.wholeTreeEnums >= 1)' <<<"$area_out" >/dev/null \
    || fail "--area lost whole-tree facts or included wrong paths: $area_out"
  perf_py pinned "$repo" "$sha" || fail "the scan read a doc or test blob, or ran a detector outside --area"
}
