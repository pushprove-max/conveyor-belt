#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the declined list (lib/followups.sh) when it cannot be read, when its lock is held, and given a list of
# findings at once.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# One line of the declined list that is not JSON. Bug: `declined dismiss` said the list has no line of an id it has
# (every id named was "missing"), and `declined build` filed the issue, then could not mark the line; each now says
# the list could not be read, and changes and files nothing.
t_declinedbad() {
  local id out
  setup '[]'
  loop declined add c1-7 7 code 'follow-up of a follow-up' '[P2] a.txt:1 wrong word' || fail "a declined finding was not taken"
  id=$(jq -r .id "$ST/declined.jsonl")
  echo 'not json' >> "$ST/declined.jsonl"
  out=$(loop declined dismiss "$id" 2>&1) && fail "dismiss of an unreadable list passed: $out"
  [[ $out == *'the declined list could not be read; nothing dismissed'* && $out != *'has no line'* ]] \
    || fail "dismiss did not say the list could not be read: $out"
  out=$(loop declined build "$id" 2>&1) && fail "build of an unreadable list passed: $out"
  [[ $out == *'the declined list could not be read; nothing filed'* ]] || fail "build did not say the list could not be read: $out"
  [ ! -s "$STUB/filed" ] && [ "$(head -n 1 "$ST/declined.jsonl" | jq -c '[.dismissed, .built]')" = '[null,null]' ] \
    || fail "an unreadable list was changed, or an issue was filed: $(cat "$ST/declined.jsonl" "$STUB/filed" 2>&1)"
}

# Bug caught: declined() read the clock before it waited for the list's lock, so a ruling made while another writer
# (a `declined build` on its GitHub calls) held the lock was dated before it was saved, and a replay gave a judge
# that read the list in that wait the ruling it never saw. The clock here says 00:00:20 while the test holds the lock
# and 00:03:00 once it lets go; flock() marks that declined() reached its wait. The poll waits on that mark: what is
# checked is the order of a running declined()'s clock and its wait on a held lock, which a call alone cannot show.
t_declinedwait() {
  setup '[]'
  fx_in 'clock() { cat "$T/$CASE/now"; }
    flock() { : > "$T/$CASE/waits"; command flock "$@"; }
    echo 2026-11-01T00:00:20Z > "$T/$CASE/now"; exec 8>>"$DECLINED.lock"; command flock 8 || exit 3
    declined c1-7 7 owner "claim wrong: guarded" "[P2] a.txt:4 F-lk" "claim wrong" 8>&- & p=$!
    wait_until "[ -e \"$T/$CASE/waits\" ]" || exit 4
    echo 2026-11-01T00:03:00Z > "$T/$CASE/now"; command flock -u 8; exec 8>&-; wait "$p"'
  [ "$RC" = 0 ] && [ "$(jq -r 'select(.finding == "[P2] a.txt:4 F-lk") | .time' "$ST/declined.jsonl")" = 2026-11-01T00:03:00Z ] \
    || fail "declined c1-7 7 owner 'claim wrong: guarded' '[P2] a.txt:4 F-lk' 'claim wrong', run while the lock was held until 00:03:00: the line is not dated 00:03:00: $RC $(cat "$T/$CASE/run.out" "$ST/declined.jsonl" 2>&1)"
}

# Bug caught: each declined finding of a review took the declined lock, and read the whole list, once a finding.
# Three findings in one list take the lock once, read the list once and are appended in one write, each its own line.
# Then a list that gives one of them a later kind, names a new one twice and keeps one as it was rewrites the list
# once: the later kind replaces the earlier (kept in was), the new finding is one line. A list with a line not of the
# form <why> TAB <finding> TAB <kind> is refused whole, naming the line; an empty list takes no lock.
t_declinedlist() {
  setup '[]'
  fx_in 'eval "real_$(declare -f stdb)"; tab=$(printf "\t")
    stdb() { echo "stdb $1 ${2:-} ${3:-}" >> "$T/$CASE/calls"; real_stdb "$@"; }
    flock() { echo "flock $*" >> "$T/$CASE/calls"; command flock "$@"; }
    printf "%s\n" "why a${tab}[P2] a.txt:1 A${tab}rare case" "why b${tab}[P2] a.txt:2 B${tab}" "why c${tab}[P3] a.txt:3 C${tab}fixed" \
      | declined c1-7 7 judge - || exit 3
    mv "$T/$CASE/calls" "$T/$CASE/calls.1"
    printf "%s\n" "why a2${tab}[P2] a.txt:1 A${tab}claim wrong" "why d${tab}[P2] a.txt:4 D${tab}" "why d${tab}[P2] a.txt:4 D${tab}" "why b${tab}[P2] a.txt:2 B${tab}" \
      | declined c1-7 7 judge - || exit 4
    mv "$T/$CASE/calls" "$T/$CASE/calls.2"
    printf "%s\n" "why e${tab}[P2] a.txt:5 E${tab}" "why f only" | declined c1-7 7 judge - 2> "$T/$CASE/bad.err" && exit 5
    declined c1-7 7 judge - < /dev/null || exit 6'
  [ "$RC" = 0 ] || fail "a list of declined findings was not taken: $RC $(cat "$T/$CASE/run.out")"
  [ "$(grep -c '^flock' "$T/$CASE/calls.1")" = 1 ] && [ "$(grep -c '^stdb ask lines declined' "$T/$CASE/calls.1")" = 1 ] \
    && [ "$(grep -c '^stdb append declined' "$T/$CASE/calls.1")" = 1 ] && ! grep -q '^stdb rewrite' "$T/$CASE/calls.1" \
    || fail "declined c1-7 7 judge - given findings A, B and C did not take the lock once, read once and append once: $(cat "$T/$CASE/calls.1")"
  [ "$(grep -c '^flock' "$T/$CASE/calls.2")" = 1 ] && [ "$(grep -c '^stdb ask lines declined' "$T/$CASE/calls.2")" = 1 ] \
    && [ "$(grep -c '^stdb rewrite declined' "$T/$CASE/calls.2")" = 1 ] && ! grep -q '^stdb append' "$T/$CASE/calls.2" \
    || fail "declined c1-7 7 judge - given a later kind for A, D twice and B again did not take the lock once and rewrite once: $(cat "$T/$CASE/calls.2")"
  [ "$(jq -sc 'map([.finding, .kind, .why, ([.was[]?.kind] | join(",")), (.id | length)])' "$ST/declined.jsonl")" \
    = '[["[P2] a.txt:1 A","claim wrong","why a2","rare case",13],["[P2] a.txt:2 B",null,"why b","",13],["[P3] a.txt:3 C","fixed","why c","",13],["[P2] a.txt:4 D",null,"why d","",13]]' ] \
    || fail "the declined list does not hold A with its later kind, B and C as given and D once: $(cat "$ST/declined.jsonl")"
  grep -qF 'line 2 of the declined findings' "$T/$CASE/bad.err" && ! grep -qF 'a.txt:5 E' "$ST/declined.jsonl" \
    || fail "a list whose line 2 is 'why f only' was not refused whole with its line named: $(cat "$T/$CASE/bad.err" "$ST/declined.jsonl")"
  [ ! -e "$T/$CASE/calls" ] || fail "a refused or empty list took the lock or read the list: $(cat "$T/$CASE/calls")"
}
