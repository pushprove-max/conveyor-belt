#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Prose paths used to block both queue actions without a stored mockup.
t_mockupgate() {
  setup "$(jq -cs '.[0].body = "See reports/ui.png" | .[1].body = "See mockup.html"' \
    <(issue 7 2026-01-01) <(issue 8 2026-01-01))"
  echo '{"noMockup":[9]}' > "$ST/control.json"
  loop control | jq -e 'has("noMockup") | not' >/dev/null || fail "control kept a retired waiver"
  loop control hold 7 8 >/dev/null || fail "could not hold the batch"
  local rc=0
  loop control release --no-mockup 7 >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "release still accepted --no-mockup"
  loop control now 8 >/dev/null || fail "HTML path blocked now"
  loop control release 7 >/dev/null || fail "PNG path blocked release"
  jq -e '.held == [] and .now == [8]' "$ST/control.json" >/dev/null || fail "wrong queue"
}

# Missing files let builders invent layouts and reviewers pass them. The prompts are the engine output.
t_mockupfailloud() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in '
    rules=$(cardrules "{}") || exit 1
    missing="*cannot read*mockup*visual spec*in the worktree*<worktree>.mockup.html*"
    [[ $rules == $missing"stop and ask the owner"*"missing mockup file"*"Name the path"*"Do not invent layout"* ]] || { echo "build/fix"; exit 2; }
    for prompt in REVIEW REVIEWOFF; do
      [[ ${!prompt} == $missing"improvised UI markup"*"report a [P1]"* ]] || { echo "$prompt"; exit 3; }
    done'
  [ "$RC" = 0 ] || fail "missing mockup rule in $(cat "$T/$CASE/run.out") (exit $RC)"
}

# An HTML path in the issue used to block the card before resume.
t_mockupopen() {
  setup "[$(issue 7 2026-01-01 | jq '.body = "See mockup.html"')]"
  fx_in '
    # The engine still loaded the refusal helper after cardopen stopped calling it.
    if declare -F mockupmissing; then exit 1; fi
    block() { echo "$4"; exit 1; }
    resumeplan() { [ -z "$mline" ] && exit 0; exit 1; }
    c=c1-7 n=7 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline="" go=end
    cardopen
    exit 1'
  [ "$RC" = 0 ] || fail "card did not reach resume without a mockup line: $(cat "$T/$CASE/run.out")"
}

# Mixed releases used to check cached mockup references before releasing cards.
t_mockupmixed() {
  local id
  setup "[$(issue 7 2026-01-01)]"
  echo '[{"number":7,"body":"See reports/ui.png"}]' > "$ST/issues.json"
  loop control rules foremanissues=off >/dev/null || fail "could not enable cards without issues"
  loop card 'Make f cheaper' 'Make it cheaper.' >/dev/null || fail "could not create card"
  id=$(jq -er '.cards[0].id' "$ST/testactions/cards.json") || fail "missing card id"
  loop control hold 7 >/dev/null || fail "hold failed"
  loop control release 7 "$id" >/dev/null || fail "mixed release failed"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "mixed release left #7 held"
}
