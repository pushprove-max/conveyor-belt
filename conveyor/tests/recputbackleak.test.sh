#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (F3): qputback() (conveyor/lib/views.sh) must remove $STATE.qput.* when no stdb rewrite failed,
# must not name a missing recovery file, and must keep only the oldest recovery folder per target across repeated
# failed rewrites. Kept in its own file because recwriters.test.sh is at 595/600 lines.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # qrec()

qput_dirs() {
  local d found=()
  for d in "$ST"/cards.jsonl.qput.*; do [ ! -d "$d" ] || found+=("$d"); done
  [ ${#found[@]} = 0 ] || printf '%s\n' "${found[@]}"
}

# Bug it catches (F3): a failed awk split, flock, stdb ask (read), or repeated qarchput leaked a new $STATE.qput.*
# folder on every retry and falsely named $t/all even when no rewrite failed.
t_qputbacknonrewrite() {
  local r1 r2 a dirs
  setup '[]'
  r1=$(qrec 1); r2=$(qrec 2)
  printf '%s\n' "$r1" > "$ST/cards.jsonl"
  jq -cn --arg r "$r2" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  # Failed awk split inside qputback()
  fx_in 'awk() { case "$*" in *t=*.qput.*) return 1 ;; esac; command awk "$@"; }
    check 2> "$T/$CASE/awk.err"'
  [ "$RC" = 1 ] || fail "awk failure check should exit 1, got $RC"
  dirs=$(qput_dirs)
  [ -z "$dirs" ] || fail "awk failure leaked qput dir(s): $dirs"
  ! grep -qE '\.qput\.|/all|/rall' "$T/$CASE/awk.err" || fail "awk failure named recovery file: $(cat "$T/$CASE/awk.err")"
  # Failed flock on $STATE.checked.lock (fd 5)
  fx_in 'flock() { [ "${1:-}" = 5 ] && return 1; command flock "$@"; }
    check 2> "$T/$CASE/flock.err"'
  [ "$RC" = 1 ] || fail "flock failure check should exit 1, got $RC"
  dirs=$(qput_dirs)
  [ -z "$dirs" ] || fail "flock failure leaked qput dir(s): $dirs"
  ! grep -qE '\.qput\.|/all|/rall' "$T/$CASE/flock.err" || fail "flock failure named recovery file: $(cat "$T/$CASE/flock.err")"
  # Failed stdb ask (read)
  fx_in 'eval "real_$(declare -f stdb)"
    stdb() { [ "${1:-}" = ask ] && [ "${2:-}" = -o ] && [[ ${3:-} == *.qput.*/all ]] && return 1; real_stdb "$@"; }
    check 2> "$T/$CASE/ask.err"'
  [ "$RC" = 1 ] || fail "stdb ask failure check should exit 1, got $RC"
  dirs=$(qput_dirs)
  [ -z "$dirs" ] || fail "stdb ask failure leaked qput dir(s): $dirs"
  ! grep -qE '\.qput\.|/all|/rall' "$T/$CASE/ask.err" || fail "stdb ask failure named recovery file: $(cat "$T/$CASE/ask.err")"
  # Repeated qarchput failure
  a=$ST/archive; mkdir -p "$a"
  printf '%s\n' "$(sed 's/T02/T08/; s/picked/landed/' <<<"$r2")" > "$a/ended.jsonl"
  printf '%s\n' "$r2" "$(sed 's/T02/T08/; s/picked/landed/' <<<"$r2")" | gzip -c > "$a/cards-2026-10.jsonl.gz"
  jq -cn --arg r "${r2/picked/deps}" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  fx_in 'qarchput() { return 1; }
    check 2> "$T/$CASE/arch1.err" && exit 9
    check 2> "$T/$CASE/arch2.err" && exit 9
    exit 1'
  [ "$RC" = 1 ] || fail "qarchput failures should exit 1, got $RC"
  dirs=$(qput_dirs)
  [ -z "$dirs" ] || fail "repeated qarchput failure leaked qput dir(s): $dirs"
  ! grep -qE '\.qput\.|/all|/rall' "$T/$CASE/arch1.err" "$T/$CASE/arch2.err" \
    || fail "qarchput failure named recovery file: $(cat "$T/$CASE/arch1.err" "$T/$CASE/arch2.err")"
}

# Bug it catches (F3): repeated failed stdb rewrite calls created a new $STATE.qput.* folder on every retry instead of
# keeping only the oldest recovery folder and naming the surviving file (all for cards, rall for retried).
t_qputbackrewrite() {
  local r1 r2 r5 d first count err1 err2 err3
  setup '[]'
  r1=$(qrec 1); r2=$(qrec 2); r5=$(qrec 5)
  printf '%s\n' "$r1" > "$ST/cards.jsonl"
  jq -cn --arg r "$r2" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  # Three repeated failed rewrites of cards; 2nd/3rd ask returns modified data to verify the 1st copy survives.
  fx_in 'eval "real_$(declare -f stdb)"
    stdb() {
      if [ "${1:-}" = rewrite ] && [ "${2:-}" = cards ]; then return 1; fi
      if [ "${1:-}" = ask ] && [ "${2:-}" = -o ] && [[ ${3:-} == *.qput.*/all ]] && [ -e "$T/$CASE/second" ]; then
        printf "%s\n" "{\"card\":\"changed\",\"issue\":9,\"step\":\"picked\",\"time\":\"2026-11-01T09:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"\",\"reason\":\"\"}" > "$3"
        return 0
      fi
      real_stdb "$@"
    }
    check 2> "$T/$CASE/rw1.err" && exit 9
    : > "$T/$CASE/second"
    check 2> "$T/$CASE/rw2.err" && exit 9
    check 2> "$T/$CASE/rw3.err" && exit 9
    exit 1'
  [ "$RC" = 1 ] || fail "rewrite cards failures should exit 1, got $RC"
  first=$(qput_dirs)
  count=$(printf '%s\n' "$first" | grep -c .)
  [ "$count" = 1 ] || fail "expected 1 kept qput folder after 3 failed cards rewrites, got $count: $first"
  [ -f "$first/all" ] && cmp -s <(printf '%s\n' "$r1") "$first/all" \
    || fail "first cards recovery copy did not survive: $(cat "$first/all" 2>&1)"
  [ -f "$first/rewrite-failed-all" ] && [ ! -s "$first/rewrite-failed-all" ] && [ ! -e "$first/rest" ] \
    || fail "cards recovery folder missing zero-byte marker or kept rest: $(ls -la "$first")"
  for f in rw1.err rw2.err rw3.err; do
    grep -qF "$first/all" "$T/$CASE/$f" || fail "$f did not name surviving $first/all: $(cat "$T/$CASE/$f")"
  done
  rm -rf "$first"
  # Three repeated failed rewrites of retried; verify rall copy is kept and bounded to 1 folder.
  printf '%s\n' "${r5/T05/T04}" "$(sed 's/T05/T07/; s/picked/blocked/' <<<"$r5")" > "$ST/retried.jsonl"
  jq -cn --arg r "${r5/picked/deps}" '{line: 2, field: "rerun", time: "2026-11-02T00:00:00Z", record: $r}' > "$ST/quarantined.jsonl"
  rm -f "$T/$CASE/second"
  fx_in 'eval "real_$(declare -f stdb)"
    stdb() {
      if [ "${1:-}" = rewrite ] && [ "${2:-}" = retried ]; then return 1; fi
      if [ "${1:-}" = ask ] && [ "${2:-}" = -o ] && [[ ${3:-} == *.qput.*/rall ]] && [ -e "$T/$CASE/second" ]; then
        printf "%s\n" "{\"card\":\"changed\",\"issue\":9,\"step\":\"picked\",\"time\":\"2026-11-01T09:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"\",\"reason\":\"\"}" > "$3"
        return 0
      fi
      real_stdb "$@"
    }
    check 2> "$T/$CASE/rrw1.err" && exit 9
    : > "$T/$CASE/second"
    check 2> "$T/$CASE/rrw2.err" && exit 9
    check 2> "$T/$CASE/rrw3.err" && exit 9
    exit 1'
  [ "$RC" = 1 ] || fail "rewrite retried failures should exit 1, got $RC"
  first=$(qput_dirs)
  count=$(printf '%s\n' "$first" | grep -c .)
  [ "$count" = 1 ] || fail "expected 1 kept qput folder after 3 failed retried rewrites, got $count: $first"
  [ -f "$first/rall" ] && cmp -s "$ST/retried.jsonl" "$first/rall" \
    || fail "first retried recovery copy did not survive: $(cat "$first/rall" 2>&1)"
  [ -f "$first/rewrite-failed-rall" ] && [ ! -s "$first/rewrite-failed-rall" ] && [ ! -e "$first/rrest" ] \
    || fail "retried recovery folder missing zero-byte marker or kept rrest: $(ls -la "$first")"
  for f in rrw1.err rrw2.err rrw3.err; do
    grep -qF "$first/rall" "$T/$CASE/$f" || fail "$f did not name surviving $first/rall: $(cat "$T/$CASE/$f")"
  done
}
