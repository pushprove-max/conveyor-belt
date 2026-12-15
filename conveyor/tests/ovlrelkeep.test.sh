#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the same-file check's own Depends on line on a released issue (overlap() and relkeepout(), lib/pick.sh)
# reads the place of the text in the issue's history (gh api graphql) before it takes the records' lock ($STATE), never
# under it (#3201). Each case calls overlap(), the real caller, with the check's answer given by CONVEYOR_OVERLAP_CMD.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"

# #4's card on the belt and #6 queued, which the judgement says changes the file #4's card changes; then overlap() with
# <commands before> it. Each gh call is logged to $STUB/ghcalls, with "locked" first when $STATE was locked then.
ovlkeep() { # <commands before overlap()> [<command during judgement>]
  ctl dep-guard off >/dev/null
  echo '{"card":"c1-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  printf '%s\n' "${2:-:} >/dev/null || exit 1" 'echo "#6 DEPENDS #4: conveyor/lib/pick.sh"' > "$STUB/judge"
  ghedits; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  fx_in "$1"'
    gh() { if flock -n "$STATE" true; then echo "free $*"; else echo "locked $*"; fi >> "$STUB/ghcalls"; command gh "$@"; }
    is=$(asked) && c=$(ctl) && overlap "$is" "" "$c"'
  unset CONVEYOR_OVERLAP_CMD
}
# The kept text of #6 is its body with the check's line, its place was read of GitHub (gh api graphql) and kept, the
# released entry has the new text's sum, and no gh call ran under the lock.
ovlkept() { # <what the case did>
  local b6 s6
  b6=$(jq -r '.[] | select(.number == 6) | .body' "$STUB/issues.json"); s6=$(printf '%s' "$b6" | sha256sum | cut -d' ' -f1)
  [ "$RC" = 0 ] && [ "$b6" = $'body of 6\nDepends on: #4' ] && [ "$(cat "$ST/released-bodies/6.md" 2>/dev/null)" = "$b6" ] \
    && [ -s "$ST/released-bodies/6.rev" ] && [ "$(jq -r '.released["6"].sum' "$C")" = "$s6" ] \
    || fail "overlap() (exit $RC), $1: #6's body '$b6', kept '$(cat "$ST/released-bodies/6.md" 2>/dev/null)' at place '$(cat "$ST/released-bodies/6.rev" 2>/dev/null)', record $(cat "$C"); $(cat "$T/$CASE/run.out")"
  grep -q '^free api graphql' "$STUB/ghcalls" && ! grep -q '^locked' "$STUB/ghcalls" \
    || fail "overlap() $1: the history was not read, or gh ran under the records' lock: $(cat "$STUB/ghcalls" 2>/dev/null)"
}
# A now request during judgement must prevent the check from adding a dependency.
t_ovlnowduring() {
  local now
  startsetup; add "$(issue 6 2000-01-01T00:00:00Z P0)"; readopen
  now=$(printf '%q ' env CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" control now 6)
  ovlkeep : "$now"
  [ "$RC" = 0 ] && jq -e '.now == [6]' "$C" >/dev/null || fail "control now 6 during the check failed: $(cat "$T/$CASE/run.out")"
  jq -e 'any(.[]; .number == 6 and .body == "body of 6")' "$STUB/issues.json" >/dev/null \
    && ! grep -Eq 'issue (edit|comment) 6 ' "$STUB/ghcalls" \
    || fail "the same-file check made #6 wait on #4 after it joined now: $(cat "$STUB/ghcalls")"
}
# #6 opened by n6 and released. Bug: relkeep() read the history under the records' lock, so every card waited on GitHub.
t_ovlrelkeepout() {
  startsetup; add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" NONE n6)"; readopen; ctl release 6 >/dev/null
  ovlkeep :
  ovlkept 'on released #6'
}
# #6 opened by the collaborator c6 while collaborators start in Queue, with no release when relkeepout() reads the
# record; the owner's release of its text, the real `conveyor.sh control release 6` as the Board's "Remove the label
# and queue it" runs it (CONVEYOR_UNLABELED, with the Board's GitHub snapshot, CONVEYOR_GITHUB, read before the check
# wrote its line), ends after that read and before relkeepout() takes the lock for relkeep(): the entry {at, sum} now
# asks for the place, which was not read. Bug: relkeep() then read the history under the lock.
t_ovlrelkeepflip() {
  local rel
  startsetup; ctl start collaborator queue >/dev/null || fail "collaborators cannot start in Queue"
  add "$(out "$(issue 6 2000-01-01T00:00:00Z P0)" COLLABORATOR c6)"; readopen
  mkdir -p "$T/$CASE/boardgh" && loop github "$T/$CASE/boardgh" >/dev/null 2>&1 && [ -s "$T/$CASE/boardgh/issues" ] || fail "no GitHub snapshot for the Board's release"
  rel=$(printf '%q ' env CONVEYOR_UNLABELED=1 CONVEYOR_GITHUB="$T/$CASE/boardgh" CONVEYOR_MAIN="$R" CONVEYOR_CARDS="$T/$CASE/cards" bash "$SRC/conveyor.sh" control release 6)
  ovlkeep 'eval "$(declare -f locked | sed "1s/^locked /lockedreal /")"
    locked() {
      if [ "$1" = relkeep ] && [ ! -e "$STUB/flip" ]; then : > "$STUB/flip"; '"$rel"' >/dev/null || return 1; fi
      lockedreal "$@"; }'
  [ -e "$STUB/flip" ] || fail "the release was not written before relkeep()'s lock: $(cat "$T/$CASE/run.out")"
  ovlkept 'with #6 released between its read of the record and the lock'
}
