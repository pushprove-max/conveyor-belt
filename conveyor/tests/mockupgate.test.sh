#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A missing mockup on the second issue used to let the whole batch through.
t_mockupgate() {
  local before err rc=0
  setup "$(jq -cs '.[0].body = "~~~\nMockup: stored\n~~~\nhttps://example.com/page.html"
    | .[1].body = "Mockup lines: M1\n```\nNo mockup: example\n```"
    | .[2].body = "See reports/ui.png\nNo mockup: old design"' \
    <(issue 7 2026-01-01) <(issue 8 2026-01-01) <(issue 9 2026-01-01))"
  loop control hold 7 8 9 >/dev/null || fail "could not hold the batch"
  before=$(cat "$ST/control.json")
  # Start now used to drop #8 from held and queue it without its mockup.
  err=$(loop control now 8 2>&1) || rc=$?
  [[ $rc == 2 && $err == *"conveyor.sh mockup 8 <file>"* ]] || fail "now 8 exited $rc: $err"
  [ "$before" = "$(cat "$ST/control.json")" ] || fail "refused now changed control"
  rc=0
  err=$(loop control release 7 8 2>&1) || rc=$?
  [[ $rc == 2 && $err == *"conveyor.sh mockup 8 <file>"* ]] || fail "release 7 8 exited $rc: $err"
  [ "$before" = "$(cat "$ST/control.json")" ] || fail "refused release changed control"
  loop mockup 8 - <<<'<html></html>' || fail "could not store #8's mockup"
  loop control release 7 8 9 >/dev/null || fail "stored, fenced or waived mockup blocked release"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "batch still held"
}

# A reference in the cached body must also stop release unless explicitly waived.
t_mockupcache() {
  local err rc=0
  setup "[$(issue 7 2026-01-01)]"
  loop control hold 7 >/dev/null || fail "hold 7 failed"
  echo '[{"number":7,"body":"See reports/ui.png"}]' > "$ST/issues.json"
  err=$(loop control release 7 2>&1) || rc=$?
  [[ $rc == 2 && $err == *"conveyor.sh mockup 7 <file>"* ]] || fail "cached release exited $rc: $err"
  rc=0
  err=$(loop control release 7 c20261201T000001-x-0 2>&1) || rc=$?
  [[ $rc == 2 && $err == *"conveyor.sh mockup 7 <file>"* ]] || fail "mixed release reached card first: $err"
  loop control release --no-mockup 7 >/dev/null || fail "explicit waiver refused"
  jq -e '.held == []' "$ST/control.json" >/dev/null || fail "waived issue still held"
}

# Template paths used to block issues that only described the mockup mechanism.
t_mockupplaceholders() {
  setup '[]'
  fx_in '. "$HERE/lib/mockup.sh" || exit 2
    for body in "See <worktree>.mockup.html" "See \$wt.mockup.html"; do
      rc=0
      mockupmissing 7 "$body" || rc=$?
      [ "$rc" = 1 ] || exit 1
    done'
  [ "$RC" = 0 ] || fail "template path triggered the missing mockup check"
}

# A template must not hide a real file or an explicit marker.
t_mockuprefs() {
  setup '[]'
  fx_in '. "$HERE/lib/mockup.sh" && mockupref "Mockup: stored <file>" &&
    mockupref "Mockup lines: <lines>" && mockupref "See \$wt.mockup.html and reports/foo/mockup.html" &&
    mockupref "See mockup-v1.html" && mockupref "See mockup.png" &&
    mockupref "See mockup-v2.html" && mockupref "Design (/tmp/view.png)"'
  [ "$RC" = 0 ] || fail "missed a stored marker, mockup file or absolute path"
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

# Release demanded a second copy under the slice number and gave the wrong recovery command.
t_mockupslicegate() {
  local err rc=0
  setup "[$(issue 8 2026-01-01 | jq '.body = "Follow-up of #7: slice 1 of 2. Conveyor card c7 split #7 under the rule Split large issues.\n\nMockup: stored (inherited from #7)"')]"
  err=$(loop control release 8 2>&1) || rc=$?
  [[ $rc == 2 && $err == *"conveyor.sh mockup 7 <file>"* ]] || fail "wrong recovery for slice #8 ($rc): $err"
  mkdir -p "$ST/mockups" && echo '<main>Cards</main>' > "$ST/mockups/7.html" || fail "store mockup"
  loop control release 8 || fail "release refused the parent's stored mockup"
}

# An already released issue could reach the build without its promised mockup.
t_mockupopen() {
  setup "[$(issue 7 2026-01-01 | jq '.body = "Mockup: stored"')]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local open='block() { echo "$4"; }
    resumeplan() { echo "reached resume"; exit 0; }
    c=c1-7 n=7 wt=$T/$CASE/nowt br="" tip="" vrule=on rv="" sf="" ib="" inh="" mline="" go=end
    cardopen && [ "$go" = end ]'
  fx_in "$open"
  [ "$RC" = 0 ] && grep -q '^brief: .*conveyor.sh mockup 7 <file>' "$T/$CASE/run.out" \
    || fail "missing mockup did not block #7 before resume: $(cat "$T/$CASE/run.out")"
  # Release used to forget the waiver, so the same body blocked again at card open.
  local err
  err=$(loop control release --no-mockup 7 8 7 2>&1 >/dev/null) || fail "waiver refused: $err"
  [[ $err != *"nothing changed"* ]] || fail "waiver reported as a no-op: $err"
  fx_in "$open"
  [ "$RC" = 0 ] && grep -qx 'reached resume' "$T/$CASE/run.out" \
    || fail "waived issue blocked before resume: $(cat "$T/$CASE/run.out")"
  jq -e '.noMockup == [7,8]' "$ST/control.json" >/dev/null || fail "missing or duplicate waivers"
}

# A mixed release checks mockups before changing cards. That check must not grant a waiver.
t_mockupmixed() {
  local id
  setup "[$(issue 7 2026-01-01)]"
  loop control rules foremanissues=off >/dev/null || fail "could not enable cards without issues"
  loop card 'Make f cheaper' 'Make it cheaper.' >/dev/null || fail "could not create card"
  id=$(jq -er '.cards[0].id' "$ST/testactions/cards.json") || fail "missing card id"
  loop control hold 7 >/dev/null || fail "hold failed"
  loop control release 7 "$id" >/dev/null || fail "mixed release failed"
  jq -e '.held == [] and .noMockup == []' "$ST/control.json" >/dev/null || fail "mixed release waived #7"
}
