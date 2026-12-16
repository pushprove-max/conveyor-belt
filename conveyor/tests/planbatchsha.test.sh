#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the digest of the mockup a plan's batch names, as `conveyor.sh plan list` gives it to the Board's
# Mockup control map (planbatch(), lib/planrun.sh): the stored mockup's for a draft batch, the frozen copy's for a
# filed one.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The case helpers: pf_setup and pf_bodies.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# A rejected edit must not publish either artifact. A crash must not leave a mixed draft or a usable old revision.
t_planedit() {
  local d a old rev input changed bad got
  pf_setup
  d=$ST/plans/$PFID a=$d/artifacts/decision
  old=$(loop plan read-draft "$PFID") && rev=$(jq .rev <<<"$old") && input=$(jq -c '{markdown,issues}' <<<"$old") || fail "read draft"
  loop plan edit "$PFID" --rev "$rev" - <<<"$input" && loop plan preflight "$PFID" || fail "unchanged draft lost review"
  changed=$(jq -c '.markdown |= sub("# Plan";"# Revised") | .issues[1].title += " revised"' <<<"$input")
  bad=$(jq -c '.issues[2].body |= sub("M1-5";"M1-2")' <<<"$changed")
  ! loop plan edit "$PFID" --rev "$rev" - <<<"$bad" > "$T/$CASE/out" 2>&1 &&
    grep -q 'mockup line 3: <button>Start</button>' "$T/$CASE/out" &&
    [ "$(loop plan read-draft "$PFID")" = "$old" ] || fail "uncovered control saved or lost its reason: $(cat "$T/$CASE/out")"
  # Two-byte characters can pass a character limit and still exceed the command argument limit.
  ! jq '.markdown = ("é" * 65536)' <<<"$changed" | loop plan edit "$PFID" --rev "$rev" - > "$T/$CASE/out" 2>&1 &&
    grep -q '131071 bytes' "$T/$CASE/out" || fail "oversized Markdown reached filing validation"
  printf '%s' "$changed" > "$d/input"
  # An edit used to query GitHub to estimate the size of the filed issues.
  echo 'touch "$STUB/looked-up"' > "$STUB/newest-cmd"
  # Stop the command between the two renames. A direct call of the finisher cannot check recovery on the next read.
  fx_in "set -- plan edit $PFID --rev $rev -
    mv() { [[ \${*: -1} != '$a/batch' ]] || exit 77; command mv \"\$@\"; }
    . \"\$HERE/commands/plan.sh\" < '$d/input'"
  rm -f "$STUB/newest-cmd"
  [ ! -e "$STUB/looked-up" ] || fail "edit looked up the newest issue number"
  [ "$RC" = 77 ] && grep -q '^# Revised' "$a/plan" && ! grep -q revised "$a/batch" && [ -f "$d/.edit.pending" ] ||
    fail "save did not stop between replacements: $RC $(cat "$T/$CASE/run.out")"
  got=$(loop plan read-draft "$PFID") && jq -e --slurpfile x "$d/input" --argjson rev "$rev" \
    '. == ($x[0] + {mockup:"ui", rev:($rev+1)})' <<<"$got" >/dev/null && [ ! -e "$d/.edit.pending" ] &&
    jq -e .stale "$d/reviews/1/round.json" >/dev/null || fail "read exposed a partial draft or wrong revision: $got"
  ! loop plan file "$PFID" --rev "$rev" || fail "old revision still usable"
  loop plan preflight "$PFID" || fail "recovered draft blocked despite no open P0"
  pf_nowrite "filing the old revision or checking the recovered draft"
  printf 'broken\n' > "$d/.edit.pending"
  ! loop plan list && ! loop plan edit "$PFID" --rev "$((rev + 1))" - <<<"$input" || fail "damaged edit ignored"
}

# Bug it catches: the editor got the filed footer or a later draft in place of the frozen source.
t_planreaddraft() {
  local d b
  pf_setup
  d=$ST/plans/$PFID
  b=$d/artifacts/decision
  pf_batch "$PFB2" "$PFB3"$'\nDepends on: @2\n'
  loop plan read-draft "$PFID" | jq -e --slurpfile p "$d/plan.json" --rawfile md "$b/plan" --slurpfile b "$b/batch" \
    '. == {rev: $p[0].planRev, markdown: $md, issues: $b[0].issues, mockup: "ui"}' >/dev/null || fail "lost raw Markdown or revision"
  mkdir -p "$d/filing/plan" && cp "$b/plan" "$d/filing/plan/plan" \
    && jq '{plan: {name: .plan}, mockup: {name: .mockup}, issues}' "$b/batch" > "$d/filing/batch.json" || fail "freeze"
  printf 'changed' > "$b/plan"
  printf '{}' > "$b/batch"
  loop plan read-draft "$PFID" | jq -e --rawfile md "$d/filing/plan/plan" --rawfile body "$T/$CASE/b3" \
    '.markdown == $md and .issues[2].body == $body' >/dev/null || fail "read the changed artifacts after filing"
}

# Bug it catches: a filing froze `ui` with Start on M3, then `ui` was saved again with Cancel on M3; plan list gave the
# batch's mockup by name alone, so the Board put the filed issue's chip on Cancel. plan list must give the frozen
# copy's digest, which the newly saved `ui` does not have, and the stored mockup's digest for a draft batch.
# The Board also needs the frozen flag before a filing journal exists, or it can still offer edits.
t_planbatchsha() {
  local d x s
  pf_setup
  d=$ST/plans/$PFID s=$(p_sha256 < "$T/$CASE/ui.html")
  x=$(loop plan list | jq -c --arg s "$s" '.[0] | [.frozen, (.mockups | map(.sha256 == $s)), ([.batch[] | .batchMockupSha] | unique == [$s])]')
  [ "$x" = '[false,[true],true]' ] || fail "expected an unfrozen draft with its stored mockup digest: $x"
  # A filing froze the batch and ui as it was (commands/plan-file.sh pffreeze()), written here, as plan list reads only them.
  mkdir -p "$d/filing" && cp "$T/$CASE/ui.html" "$d/filing/mockup.html" \
    && jq -c --arg s "$s" '{plan: {name: .plan, sha256: "0123456789abcdef"}, mockup: {name: .mockup, sha256: $s}, issues: [.issues | to_entries[] | {at: (.key + 1), title: .value.title, body: .value.body}]}' \
      "$T/$CASE/batch.json" > "$d/filing/batch.json" || fail "the frozen batch could not be written"
  printf '%s\n' '<html>' '<body>' '<button>Cancel</button>' '<p>a plan</p>' '</body></html>' > "$T/$CASE/ui2.html"
  loop plan artifact "$PFID" mockup ui "$T/$CASE/ui2.html" > /dev/null || fail "ui could not be saved again"
  x=$(loop plan list | jq -c --arg s "$s" '.[0] | [.frozen, (.mockups | map(.name, .sha256 == $s)), ([.batch[] | .batchMockup, .batchMockupSha == $s] | unique)]')
  [ "$x" = '[true,["ui",false],[true,"ui"]]' ] || fail "expected a frozen batch with the original digest apart from the newly saved ui: $x"
}

# Self-heals entry h1a8e60964b20. Bug it catches (planlist(), lib/planlist.sh): when a draft batch names a mockup that
# the plan no longer has, plan list gave only batch: "refused", so Stage 5's map could not name the missing mockup.
t_planbatchmissingmockup() {
  local d x
  pf_setup
  d=$ST/plans/$PFID
  rm -f "$d/artifacts/mockup/ui"
  x=$(loop plan list | jq -c '.[0] | [.batch, (.batchMissingMockup // null)]')
  [ "$x" = '["refused","ui"]' ] || fail "expected batch refused with batchMissingMockup ui: $x"
  printf 'not json\n' > "$d/artifacts/decision/batch"
  x=$(loop plan list | jq -c '.[0] | [.batch, (.batchMissingMockup // null)]')
  [ "$x" = '["refused",null]' ] || fail "expected invalid batch JSON to omit batchMissingMockup: $x"
}
