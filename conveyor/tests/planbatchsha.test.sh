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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# Repairing issue 3's benefit must not confirm invalid item numbers in issue 2.
t_planitemrepair() {
  pf_generated
  pl_stubs
  printf '%s\n' '- Write the schema.' > "$T/$CASE/plan.md"
  pf_batch_write "$PFB2" "${PFB3N/Benefit:/Gain:}" '.issues[1].planItems=[1,9]'
  pl_draft "$(jq -c .issues "$T/$CASE/batch.json")"
  loop plan draft "$PFID" || fail "start draft"
  # The detached runner publishes the points after each command returns.
  pl_wait "$PFID" 'done'
  jq -e 'any(.draftPoints[]; .kind == "benefit" and .issue == 3)' "$ST/plans/$PFID/plan.json" >/dev/null ||
    fail "missing benefit point for issue 3"
  jq --arg body "$PFB3N" '[.issues[2] + {at:3, body:$body}]' "$T/$CASE/batch.json" > "$STUB/pl-answer"
  loop plan repair "$PFID" || fail "start repair"
  pl_wait "$PFID" 'done'
  tail -1 "$STUB/pl-prompt" | jq -e '([.draftPoints[].kind] == ["benefit"]) and ([.issues[].at] == [3])' >/dev/null ||
    fail "repair sent the manual check or issue 2 to the planner"
  jq -e '.draftPoints | length == 1 and .[0].kind == "planItems" and .[0].issue == 2' "$ST/plans/$PFID/plan.json" >/dev/null &&
    ! loop plan preflight "$PFID" || fail "repair did not leave only issue 2 blocked"
  # Another paid turn cannot resolve the remaining item-number warning.
  local reason
  reason=$(loop plan repair "$PFID" 2>&1) && fail "started a repair for invalid item numbers alone"
  [[ $reason == *"plan edit"* ]] || fail "missing manual save instructions: $reason"
}

# A JSON parse error used to leave the new batch on disk with the old revision and review.
t_planartifactbadbatch() {
  local d rev bad='{"plan":"plan","issues":['
  pf_setup
  d=$ST/plans/$PFID
  rev=$(jq .planRev "$d/plan.json")
  loop plan artifact "$PFID" decision batch - <<<"$bad" &&
    [ "$(<"$d/artifacts/decision/batch")" = "$bad" ] &&
    jq -e --argjson rev "$rev" '.planRev == $rev + 1 and (.draftPoints | map(.kind)) == ["check"]' "$d/plan.json" >/dev/null &&
    jq -e '.staleBy == "change" and .stale' "$d/reviews/1/round.json" >/dev/null ||
    fail "malformed batch lost its revision, check point or stale review"
  loop plan artifact "$PFID" decision plan - <<<"Revised plan" &&
    jq -e --argjson rev "$rev" '.planRev == $rev + 2 and (.draftPoints | map(.kind)) == ["check"]' "$d/plan.json" >/dev/null ||
    fail "malformed batch blocked the next decision"
}

# A changed pick must stop both commands before a journal or a GitHub write.
t_planstalefiling() {
  local cmd out=$T/$CASE/out
  pf_generated
  loop plan preflight "$PFID" || fail "fresh draft refused"
  loop plan pick "$PFID" D1 B || fail "change the pick"
  for cmd in preflight file; do
    ! loop plan "$cmd" "$PFID" > "$out" 2>&1 && grep -q "plan draft $PFID" "$out" ||
      fail "plan $cmd did not ask for a new draft after a pick: $(cat "$out")"
    pf_nowrite "plan $cmd after a pick"
  done
}

# A rejected edit must not publish either artifact. A crash must not leave a mixed draft or a usable old revision.
t_planedit() {
  local d a old rev input changed bad got
  pf_setup
  d=$ST/plans/$PFID a=$d/artifacts/decision
  old=$(loop plan read-draft "$PFID") && rev=$(jq .rev <<<"$old") && input=$(jq -c '{markdown,issues}' <<<"$old") || fail "read draft"
  loop plan edit "$PFID" --rev "$rev" - <<<"$input" && loop plan preflight "$PFID" || fail "unchanged draft lost review"
  changed=$(jq -c '.markdown |= sub("# Plan";"# Revised") | .issues[1].title += " revised"' <<<"$input")
  bad=$(jq -c '.issues[2].body |= sub("M1-5";"M1-2")' <<<"$input")
  loop plan edit "$PFID" --rev "$rev" - <<<"$bad" &&
    jq -e 'any(.draftPoints[]; .kind == "uncovered" and .line == 3 and (.text | contains("<button>Start</button>")))' "$d/plan.json" >/dev/null ||
    fail "edit lost the uncovered mockup control"
  rev=$((rev + 1))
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
    jq -e '.draftPoints == []' "$d/plan.json" >/dev/null && jq -e .stale "$d/reviews/1/round.json" >/dev/null ||
    fail "read exposed a partial draft, stale points or wrong revision: $got"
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

# Artifact replacements left the old points behind. A missing mockup also broke chmod on edit.
t_planartifactpoints() {
  local d rev
  pf_setup
  d=$ST/plans/$PFID
  printf '%s\n' '- Another item.' > "$T/$CASE/other.md"
  pf_put decision plan "$T/$CASE/other.md"
  jq -e 'any(.draftPoints[]; .kind == "planItem" and .line == 1)' "$d/plan.json" >/dev/null ||
    fail "changed plan did not flag its new item"
  pf_batch_write "$PFB2" "$PFB3" '.mockup = "missing"'
  pf_put decision plan "$T/$CASE/plan.md" decision batch "$T/$CASE/batch.json"
  [ "$(jq -c '.draftPoints | map(.kind)' "$d/plan.json")" = '["mockup"]' ] || fail "replacement batch points are stale"
  rev=$(jq .planRev "$d/plan.json")
  jq --rawfile markdown "$T/$CASE/plan.md" '{$markdown,issues} | .issues[0].title += " revised"' "$d/artifacts/decision/batch" |
    loop plan edit "$PFID" --rev "$rev" - &&
    jq -e --argjson rev "$rev" '.planRev == $rev + 1 and (.draftPoints | map(.kind)) == ["mockup"]' "$d/plan.json" >/dev/null ||
    fail "missing mockup prevented saving an edit"
  ! loop plan preflight "$PFID" || fail "preflight accepted a missing mockup"
  pf_put mockup missing "$T/$CASE/ui.html"
  jq -e '.draftPoints == []' "$d/plan.json" >/dev/null || fail "stored mockup left a stale point"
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

# Self-heals entry h590143dbb905 (B4). Bug it catches (plancmd(), lib/planrun.sh; prvreview(), lib/planreview.sh;
# pfpreflight(), commands/plan-file.sh): plan step, mockup, review and preflight accepted no --rev, so a plan changed
# after a caller read it got a paid turn, review or preflight on the newer revision with no refusal.
t_planrevchecks() {
  local d rev stale out rc
  pf_setup
  d=$ST/plans/$PFID
  rev=$(jq -r .planRev "$d/plan.json") && stale=$((rev - 1)) || fail "could not read planRev"
  printf 'Next step.\n' > "$T/$CASE/msg"
  # Stale --rev must refuse each command with exit 2 under the plan lock and run nothing.
  for cmd in \
    "plan step $PFID --rev $stale $T/$CASE/msg" \
    "plan step $PFID --cli codex --model gpt-6.1-sol --effort low --rev $stale $T/$CASE/msg" \
    "plan mockup $PFID --rev $stale $T/$CASE/msg" \
    "plan review $PFID --rev $stale --seat codex,gpt-6.1-sol,low,arch" \
    "plan preflight $PFID --rev $stale"; do
    rc=0; read -ra args <<<"$cmd"; out=$(loop "${args[@]}" 2>&1) || rc=$?
    [ "$rc" = 2 ] && [[ $out == *"plan $PFID is at planRev $rev, not $stale"* && $out == *"nothing changed"* ]] \
      || fail "$cmd did not refuse stale rev (rc $rc): $out"
  done
  # Malformed --rev values must refuse with exit 2.
  for cmd in \
    "plan step $PFID --rev bad $T/$CASE/msg" \
    "plan mockup $PFID --rev -1 $T/$CASE/msg" \
    "plan review $PFID --rev bad --seat codex,gpt-6.1-sol,low,arch" \
    "plan preflight $PFID --rev bad"; do
    rc=0; read -ra args <<<"$cmd"; out=$(loop "${args[@]}" 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "$cmd did not refuse bad rev (rc $rc): $out"
  done
  [ "$(jq -r .run "$d/plan.json")" = 1 ] && [ ! -e "$d/reviews/2" ] \
    || fail "refused stale/bad --rev started a run or review"
  # Matching --rev passes plan preflight, review, step and mockup through their real callers.
  loop plan preflight "$PFID" --rev "$rev" > "$T/$CASE/out" 2>&1 \
    || fail "plan preflight --rev $rev failed: $(cat "$T/$CASE/out")"
  loop plan review "$PFID" --rev "$rev" --seat codex,gpt-6.1-sol,low,arch > "$T/$CASE/out" 2>&1 \
    || fail "plan review --rev $rev failed: $(cat "$T/$CASE/out")"
  [ -f "$d/reviews/2/round.json" ] && [ "$(jq -r .key.planRev "$d/reviews/2/round.json")" = "$rev" ] \
    || fail "plan review --rev $rev did not freeze round 2 at rev $rev"
  loop plan step "$PFID" --rev "$rev" "$T/$CASE/msg" > "$T/$CASE/out" 2>&1 \
    || fail "plan step --rev $rev failed: $(cat "$T/$CASE/out")"
  # Polled: plan step starts plango()'s detached background runner, which this case cannot join directly; a direct
  # helper call cannot exercise plancmd()'s --rev dispatch under planlocked(), and run 2 must end before resetting state.
  wait_until "[ \"\$(jq -r .state '$d/plan.json')\" != running ]" "cat '$d/plan.json'" || fail "step did not finish"
  [ "$(jq -r .run "$d/plan.json")" = 2 ] || fail "plan step --rev $rev did not start run 2"
  # The shared codex stub is not a planner stub so run 2 ends failed with no answer; reset state to exercise plan mockup --rev on the new rev.
  rm -f "$d/messages.jsonl" && jq '.state = "done"' "$d/plan.json" > "$d/plan.json.new" && mv "$d/plan.json.new" "$d/plan.json" || fail "mark done"
  rev=$(jq -r .planRev "$d/plan.json") || fail "rev after step"
  loop plan mockup "$PFID" --rev "$rev" "$T/$CASE/msg" > "$T/$CASE/out" 2>&1 \
    || fail "plan mockup --rev $rev failed: $(cat "$T/$CASE/out")"
  # Polled: plan mockup starts plango()'s detached background runner, which this case cannot join directly; a direct
  # helper call cannot exercise plancmd()'s --rev dispatch under planlocked(), and run 3 must end before the case returns.
  wait_until "[ \"\$(jq -r .state '$d/plan.json')\" != running ]" "cat '$d/plan.json'" || fail "mockup did not finish"
  [ "$(jq -r '"\(.run) \(.mockupRun)"' "$d/plan.json")" = '3 3' ] \
    || fail "plan mockup --rev $rev did not start mockup run 3: $(cat "$d/plan.json")"
}
