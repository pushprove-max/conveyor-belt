#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card in flight that meets a new Conveyor commit which changes no engine file (switchcode(),
# lib/card.sh). Its cases call serveeng(), from helpers/serve.sh, and coderepo(), from helpers/install.sh. A card
# that meets a commit which changes an engine file, and loads it: t_switchcode, t_switchstale and t_switchback
# (adopt.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh"

# Bug it catches: a card on $B that met commit $L, which changes only a file outside the engine, still archived $B's
# files and compared them with $L's (codediff()) at its next step: a reload of the whole engine that can change
# nothing. Here codediff() fails if it is called, so a card that reloads keeps $B and says so. The card must move to
# $L with no git archive and no codediff(): its start line names $L, as prune() and a restart read it.
# issue and vrule stand for card()'s own, as in t_switchstale.
# Bug it catches too: the move skipped cardrules() and cardsettings(), so the card kept the project's rules and hooks
# from before the switch: here a rule the project's .conveyor/card-rules.md gained and a hook its .conveyor/hooks.json
# gained must reach the card's rules (and the text a prompt swaps, SWAPNEW) and its settings file.
t_switchlight() {
  local out l
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$T/$CASE/cards" "$R/.conveyor"; coderepo
  echo 'A note outside the engine.' > "$D/notes.md" && git -C "$D" add notes.md && git -C "$D" commit -qm L && l=$(git -C "$D" rev-parse HEAD) \
    || fail "the commit with no engine file was not made"
  printf '\nA rule the project added.\n' >> "$R/.conveyor/card-rules.md" \
    && echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo lighthook"}]}]}}' > "$R/.conveyor/hooks.json" \
    || fail "the project's new rule and hook were not written"
  out=$(serveeng "$D/conveyor" "RAN=$B CODESEEN=$B self=x issue=5 vrule='' rules='the old rules' hdr=''
    codediff() { echo codediff >> \"\$STUB/calls\"; return 1; }
    git() { [ \"\${3:-}\" != archive ] || echo \"git \$*\" >> \"\$STUB/calls\"; command git \"\$@\" 8>&-; }
    sayself '$l' '$D/conveyor' && began c-5 5 build && echo \"seen \$CODESEEN ran \$RAN\"
    [[ \$rules == *'A rule the project added.'* ]] && [[ \${SWAPNEW[*]-} == *'A rule the project added.'* ]] && echo 'new rules'" 2>&1)
  grep -qxF 'new rules' <<<"$out" || fail "c-5's move to $l, a commit with no engine file, kept its old rules, not the project's new rule: $out"
  grep -qF lighthook "$T/$CASE/cards/c-5.settings" 2>/dev/null \
    || fail "c-5's move to $l, a commit with no engine file, kept its old settings, not the project's new hook: $(cat "$T/$CASE/cards/c-5.settings" 2>&1) $out"
  grep -qxF "conveyor: card c-5: Conveyor took commit $l, which changes no engine file; the card goes on from its build step with no reload" <<<"$out" \
    && grep -qxF "seen $l ran $l" <<<"$out" || fail "c-5 on $B did not move to $l, a commit with no engine file, at its build step: $out"
  [ ! -e "$STUB/calls" ] || fail "c-5's move to $l, a commit with no engine file, reloaded the engine: $(cat "$STUB/calls") $out"
  [ "$(st 'select(.step == "start" and .of == "build") | .engine // ""')" = "$l" ] \
    || fail "c-5's build start line does not name $l, the commit it moved to: $(st 'select(.step == "start")' 2>&1) $out"
}
