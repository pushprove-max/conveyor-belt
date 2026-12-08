#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the filing of a plan (`conveyor.sh plan preflight | plan file`, commands/plan-file.sh): each check of
# planissues and the review gate made with no write to GitHub, then the batch filed held, its children attached to the
# umbrella, the mockup stored for each UI child, and each step kept in a filing journal that a stopped filing is never
# replayed from.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The setup of a filing case: a main with no issue; a plan PFID (its record written here, as no case needs a planning
# run) with the decision plan (three items, and the mockup's file name), the mockup ui (a button on line 3) and the
# batch of pf_batch with the good bodies; and a review round of the plan as it is now with no finding (pf_round).
pf_setup() {
  setup '[]'
  PFID=0123456789ab
  mkdir -p "$ST/plans/$PFID" && jq -cn --arg id "$PFID" '{id: $id, planRev: 1, cli: "codex", model: "gpt-6.1-sol", effort: "low", planusd: 5,
    state: "done", run: 1, pid: null, pstart: null, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z", reason: null}' > "$ST/plans/$PFID/plan.json" \
    || fail "the plan could not be written"
  printf '%s\n' '# Plan' 'Approved mockup: ui.html' '' '## Work items' '' '- Umbrella of the plan stepper.' '- Store the plan batch.' '- Draw the start button.' > "$T/$CASE/plan.md"
  printf '%s\n' '<html>' '<body>' '<button>Start</button>' '<p>a plan</p>' '</body></html>' > "$T/$CASE/ui.html"
  loop plan artifact "$PFID" decision plan "$T/$CASE/plan.md" > /dev/null && loop plan artifact "$PFID" mockup ui "$T/$CASE/ui.html" > /dev/null \
    || fail "the plan's artifacts could not be stored"
  PFB1=$'## Cause\nThe plan needs one parent: Umbrella of the plan stepper.\n\nBenefit: one place to follow the plan.\n\n## Done when\n- Each child is a part of it.'
  PFB2=$'## Cause\nA batch is lost: Store the plan batch.\n\nBenefit: no batch is lost.\n\n## Done when\n- The batch is kept.'
  PFB3=$'## Cause\nNo start: Draw the start button.\n\nBenefit: a plan can start.\n\nMockup lines: M1-5\n\n## Done when\n- The button shows.'
  pf_batch "$PFB2" "$PFB3"
}
# <body 2> <body 3> [<jq filter>]: the plan's batch, @1 with PFB1, given to the filter (each value it makes written, a
# line each), stored as its decision batch, then a review round of the plan as it is now (pf_round).
pf_batch() {
  jq -nc --arg b1 "$PFB1" --arg b2 "$1" --arg b3 "$2" '{plan: "plan", mockup: "ui", issues: [{title: "Plan stepper", body: $b1},
    {title: "Plan batch store", body: $b2}, {title: "Start button", body: $b3}]} | '"${3:-.}" > "$T/$CASE/batch.json" \
    && loop plan artifact "$PFID" decision batch "$T/$CASE/batch.json" > /dev/null || fail "the batch could not be stored"
  pf_round '[]'
}
# The decision plain: the plan's items with no mockup named, for a batch with no mockup (pf_batch's filter
# 'del(.mockup) | .plan = "plain"').
# <title> <body> <labels json> <what it is>: --found refuses #100101 of x/y, with that title, body and labels, as @1 of
# the stopped filing of t_planfileoldrepo, and the journal stays as it was: no repository, @1 ambiguous.
pf_notat1() {
  jq -cn --arg t "$1" --arg b "$2" --argjson l "$3" '[{number: 100101, title: $t, body: $b, labels: $l}]' > "$STUB/issues.json"
  ! loop plan file "$PFID" --found https://github.com/x/y/issues/100101 > "$T/$CASE/out2" 2>&1 \
    && grep -q 'is not @1: it does not have the title of @1, "Plan stepper"' "$T/$CASE/out2" \
    && [ "$(pf_journal '[.repo, [.issues[] | .state]]')" = '[null,["ambiguous","unfiled","unfiled"]]' ] \
    || fail "--found took $4 as @1: $(cat "$T/$CASE/out2"; pf_journal .)"
}
pf_plain() {
  printf '%s\n' '# Plan' '' '## Work items' '' '- Umbrella of the plan stepper.' '- Store the plan batch.' '- Draw the start button.' > "$T/$CASE/plain.md"
  loop plan artifact "$PFID" decision plain "$T/$CASE/plain.md" > /dev/null || fail "the plain plan could not be stored"
}
# <findings json>: review round 1 of the plan, done, of its planRev and artifacts now (its key from the engine's own
# prvmanifest()), with those findings.
pf_round() {
  local m
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && p_sha256 <<<"$(prvmanifest "$PLANS/'"$PFID"'/artifacts")"'
  m=$(tail -n 1 "$T/$CASE/run.out")
  [[ $RC = 0 && $m =~ ^[0-9a-f]{64}$ ]] || fail "the artifacts' manifest could not be read: $(cat "$T/$CASE/run.out")"
  mkdir -p "$ST/plans/$PFID/reviews/1" && jq -cn --argjson r "$(jq .planRev "$ST/plans/$PFID/plan.json")" --arg m "$m" --argjson f "$1" \
    '{round: 1, key: {commitSha: "x", planRev: $r, artifactManifestSha: $m}, state: "done", pid: null, pstart: null, stale: false, staleWhy: null,
      reason: null, seats: [{seat: 1, role: "reviewer", status: "ok"}], consensus: {of: 1, ok: 1, failed: 0}, findings: $f}' \
    > "$ST/plans/$PFID/reviews/1/round.json" || fail "the round could not be written"
}
# <why>: the case fails when anything was written to GitHub (an issue filed, a part attached) or a filing was kept.
pf_nowrite() {
  [ ! -e "$STUB/filed" ] && [ ! -e "$STUB/subs" ] && [ ! -e "$ST/plans/$PFID/filing" ] || fail "$1 wrote to GitHub or kept a filing: $(cat "$STUB/filed" "$STUB/subs" 2>/dev/null)"
}
pf_journal() { jq -c "$1" "$ST/plans/$PFID/filing/journal.json" 2>/dev/null; } # <jq filter>: of the filing journal

# Bug it catches: plan issues were checked only as each was filed, so a batch was refused part way, with its first
# issues on GitHub already: an open P0, a body with no "## Cause", a "Mockup lines:" range that is no M<a>-<b>, or a
# control of the mockup no body builds must each refuse the preflight before any write to GitHub.
t_planpreflight() {
  pf_setup
  pf_round '[{"id": "F1", "seat": 1, "severity": "P0", "title": "no CSP", "disposition": null}]'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'the P0 finding F1 of review round 1 is open' "$T/$CASE/out" \
    || fail "an open P0 did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight with an open P0"
  pf_round '[]'
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q "plan $PFID passes each check of its filing; nothing filed" "$T/$CASE/out" \
    || fail "a good batch did not pass the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a good batch"
  pf_batch "${PFB2/'## Cause'/'## Why'}" "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 2 has no "## Cause" section' "$T/$CASE/out" \
    || fail "an issue with no Cause did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of an issue with no Cause"
  pf_batch "$PFB2" "${PFB3/M1-5/M1-x5}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '"M1-x5" is not M<a>-<b> or M<a>' "$T/$CASE/out" \
    || fail "a Mockup lines range that is not M<a>-<b> did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a bad range"
  pf_batch "$PFB2" "${PFB3/M1-5/M1-2}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'mockup line 3: <button>Start</button>' "$T/$CASE/out" \
    || fail "the button no body builds did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a mockup control no body builds"
  # The umbrella is not built, so a range on @1 alone gave no child the mockup: the Start button's child got none.
  pf_batch "$PFB2" "${PFB3/$'Mockup lines: M1-5\n\n'/}" '.issues[0].body += "\n\nMockup lines: M1-5"'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '@1, the umbrella, has a "Mockup lines:" line' "$T/$CASE/out" \
    || fail "a Mockup lines line on the umbrella alone did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a mockup range on the umbrella"
}

# Bug it catches: the preflight passed a batch that a check made only later, or by the Foreman, refuses: a body with no
# Benefit line (the Foreman's filing check), a home path in a public repository (gh_write's privacy check, which refused
# @2 after @1 was on GitHub), a child at the pack's split threshold (default split.doneWhen 4: its card is split again),
# a "Mockup lines:" range in a batch with no mockup (never checked, and the UI child got no mockup), or a second JSON
# value after the batch (read as the first alone).
t_planpreflightmore() {
  local H=/home # put together here, as privacy.test.sh does, so this file holds no home path itself
  pf_setup
  # A public repository for the whole case: the first visibility read is kept for an hour (privmode()).
  echo PUBLIC > "$STUB/visibility"
  pf_batch "$PFB2"$'\n\nSeen in '"$H/user/notes.txt." "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'privacy: issue 2: the check flags home path' "$T/$CASE/out" \
    || fail "a home path in a public repository did not refuse the preflight: $(cat "$T/$CASE/out")"
  # A title of 201 characters is filed cut to 200: its example.com address ends as user@example.co, which gh_write
  # flags after @1 is on GitHub, so the preflight checks the title as it is filed.
  pf_batch "$PFB2" "$PFB3" ".issues[1].title = \"$(printf 'x%.0s' {1..184}) user@example.com\""
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'privacy: issue 2: the check flags email' "$T/$CASE/out" \
    || fail "a title whose cut to 200 characters leaves an address did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_batch "${PFB2/'Benefit: no batch is lost.'/}" "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 2 has no line "Benefit: ' "$T/$CASE/out" \
    || fail "an issue with no Benefit line did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_batch "$PFB2"$'\n- One.\n- Two.\n- Three.\n- Four.' "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue @2 has 5 Done-when items' "$T/$CASE/out" \
    || fail "a child at the split threshold did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_plain
  pf_batch "$PFB2" "${PFB3/M1-5/M1-x5}" 'del(.mockup) | .plan = "plain"'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 3 has a "Mockup lines:" line, so the plan has a mockup' "$T/$CASE/out" \
    || fail "a Mockup lines line in a batch with no mockup did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_batch "$PFB2" "$PFB3" '., {}'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'is not one JSON object' "$T/$CASE/out" \
    || fail "a batch with a second JSON value did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of these batches"
}

# Bug it catches: a plan's batch was filed flat, with no child attached to the umbrella, no UI child given its approved
# mockup, or no record of what was filed; or a second `plan file` filed the batch again.
t_planfile() {
  local x l
  pf_setup
  # The built label cannot be taken off #100103 (gh_write ended at its time limit): the filing was reported done, and
  # the belt skipped that issue once released. It must stop, then go on when plan file is run again.
  echo '[ "$n" != 100103 ] || [ ! -e "$STUB/edit-fail" ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/edit-cmd" # stub: an edit of #100103 that ends at its time limit
  touch "$STUB/edit-fail"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '@3 (#100103) could not be held with its .* label taken off' "$T/$CASE/out" \
    && [ "$(pf_journal '[.state, [.issues[] | .ready]]')" = '["stopped",[true,true,false]]' ] && [ ! -e "$STUB/subs" ] \
    || fail "a filing with the built label still on #100103 did not stop before it attached a child: $(cat "$T/$CASE/out"; pf_journal .)"
  rm -f "$STUB/edit-fail"
  loop plan file "$PFID" > "$T/$CASE/out" 2>&1 || fail "the batch was not filed: $(cat "$T/$CASE/out")"
  # Each issue was filed with the built label (awaiting-deploy): it is off each one, and the priority label still on.
  [ "$(jq -sc 'map(.labels | map(.name) | [index("awaiting-deploy"), (index("P2") != null)])' "$STUB/filed")" = '[[null,true],[null,true],[null,true]]' ] \
    || fail "the built label is still on an issue, or another label was taken off, after the filing went on: $(cat "$STUB/filed")"
  [ "$(wc -l < "$STUB/filed")" = 3 ] && [ "$(jq -r .title "$STUB/filed" | paste -sd,)" = 'Plan stepper,Plan batch store,Start button' ] \
    || fail "the three issues were not filed in order: $(cat "$STUB/filed")"
  # Held: each is in the control record's held list, so the pick skips it until the owner releases it.
  jq -e '[100101, 100102, 100103] - .held == []' "$ST/control.json" > /dev/null || fail "the filed issues are not held: $(jq -c .held "$ST/control.json" 2>&1)"
  [ "$(sort "$STUB/subs" | paste -sd,)" = '100101 100102,100101 100103' ] || fail "the children were not attached to the umbrella: $(cat "$STUB/subs" 2>/dev/null)"
  cmp -s "$ST/mockups/100103.html" "$T/$CASE/ui.html" && [ ! -e "$ST/mockups/100102.html" ] && [ ! -e "$ST/mockups/100101.html" ] \
    || fail "the UI child alone did not get the mockup: $(ls "$ST/mockups" 2>&1)"
  [ "$(pf_journal '[.state, [.issues[] | .state, .url, .attached, (.mockup | if . then .file else . end)]]')" \
    = "[\"done\",[\"filed\",\"https://github.com/o/r/issues/100101\",null,null,\"filed\",\"https://github.com/o/r/issues/100102\",true,null,\"filed\",\"https://github.com/o/r/issues/100103\",true,\"$ST/mockups/100103.html\"]]" ] \
    || fail "the journal does not hold what was filed: $(pf_journal .)"
  # Each issue's digest is the sha256 of its {title, body} as one JSON line, made here from the batch as stored, so a
  # digest the filing got wrong (the same wrong value in batch.json and the journal) fails; the batch's digest is the
  # sha256 of the frozen file, and the mockup's of the approved ui.html, in the frozen batch and the stored mockup.
  x=$(jq -c '.issues[] | {title, body}' "$T/$CASE/batch.json" | while IFS= read -r l; do sha256sum <<<"$l" | cut -d' ' -f1; done | jq -Rsc 'split("\n")[:-1]')
  [ "$(pf_journal '[.issues[].digest]')" = "$x" ] && [ "$(jq -c '[.issues[].digest]' "$ST/plans/$PFID/filing/batch.json")" = "$x" ] \
    && [ "$(pf_journal .batchDigest)" = "\"$(sha256sum < "$ST/plans/$PFID/filing/batch.json" | cut -d' ' -f1)\"" ] \
    || fail "the digests are not the sha256 of each issue's {title, body} ($x): $(pf_journal .)"
  x=\"$(sha256sum < "$T/$CASE/ui.html" | cut -d' ' -f1)\"
  [ "$(jq -c .mockup.sha256 "$ST/plans/$PFID/filing/batch.json")" = "$x" ] && [ "$(pf_journal '.issues[2].mockup.sha256')" = "$x" ] \
    || fail "the mockup's digest is not the sha256 of ui.html ($x): $(pf_journal .)"
  loop plan file "$PFID" > "$T/$CASE/out2" 2>&1 && grep -q 'is filed already; nothing filed again' "$T/$CASE/out2" && [ "$(wc -l < "$STUB/filed")" = 3 ] \
    || fail "a second plan file did not stop at the journal: $(cat "$T/$CASE/out2")"
}

# Bug it catches: a create that timed out part way left no record of what was on GitHub, so the batch was filed
# again from @1, or its issues were reported as filed or not filed when no one knew; and the way on it named
# (planissues with the bodies left) was refused, as the plan's umbrella item is in @1's body alone. The batch has no
# mockup: its filing printed an error for the mockup file it does not have.
t_planfiletimeout() {
  pf_setup
  pf_plain
  pf_batch "$PFB2" "${PFB3/$'Mockup lines: M1-5\n\n'/}" 'del(.mockup) | .plan = "plain"'
  # stub: the second create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100102 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "Plan batch store", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 || fail "a filing whose second create timed out did not fail: $(cat "$T/$CASE/out")"
  grep -q "@1 reconciled: https://github.com/o/r/issues/100101" "$T/$CASE/out" && grep -q '@2 ambiguous: .*"Plan batch store"' "$T/$CASE/out" \
    && grep -q '@3 not filed' "$T/$CASE/out" || fail "the stop did not report @1 reconciled, @2 ambiguous and @3 not filed: $(cat "$T/$CASE/out")"
  [ "$(pf_journal '[.state, [.issues[] | .state, .url]]')" = '["stopped",["filed","https://github.com/o/r/issues/100101","ambiguous",null,"unfiled",null]]' ] \
    || fail "the journal does not hold the stop: $(pf_journal .)"
  rm -f "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out2" 2>&1 && grep -q 'nothing is filed again' "$T/$CASE/out2" \
    && [ "$(wc -l < "$STUB/filed")" = 2 ] && [ ! -e "$STUB/subs" ] || fail "a second plan file replayed the batch: $(cat "$T/$CASE/out2" "$STUB/filed")"
  # A link of another repository named this repository's issue of that number: it was held, its label taken off and
  # recorded as @2. Only a link of the repository gh filed @1 in (o/r, its link) is taken, though the pack remote
  # (../origin) is not o/r: the check of the pack remote refused the link GitHub gave for @2.
  ! loop plan file "$PFID" --found https://github.com/another/repo/issues/100102 > "$T/$CASE/out3" 2>&1 \
    && grep -q 'takes the link of an issue of https://github.com/o/r' "$T/$CASE/out3" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["filed","ambiguous","unfiled"]' ] && ! jq -e '.held | index(100102)' "$ST/control.json" > /dev/null \
    || fail "a --found link of another repository was taken: $(cat "$T/$CASE/out3"; pf_journal .)"
  # The owner found @2 on GitHub: the filing goes on with @3 alone, and files neither @1 nor @2 again.
  loop plan file "$PFID" --found https://github.com/o/r/issues/100102 > "$T/$CASE/out3" 2>&1 || fail "the filing did not go on after --found: $(cat "$T/$CASE/out3")"
  [ "$(jq -r .title "$STUB/filed" | paste -sd,)" = 'Plan stepper,Plan batch store,Start button' ] && [ "$(sort "$STUB/subs" | paste -sd,)" = '100101 100102,100101 100103' ] \
    || fail "the filing after --found filed an issue again, or did not attach each child: $(cat "$STUB/filed" "$STUB/subs" 2>&1)"
  [ "$(pf_journal '[.state, [.issues[] | .state, .url]]')" = '["done",["filed","https://github.com/o/r/issues/100101","filed","https://github.com/o/r/issues/100102","filed","https://github.com/o/r/issues/100103"]]' ] \
    || fail "the journal does not hold the filing that went on: $(pf_journal .)"
  jq -e '[100101, 100102, 100103] - .held == []' "$ST/control.json" > /dev/null || fail "the issue found by --found, or one filed after it, is not held: $(jq -c .held "$ST/control.json" 2>&1)"
  ! grep -q 'mockup.html' "$T/$CASE/out3" || fail "a batch with no mockup printed an error for its mockup file: $(cat "$T/$CASE/out3")"
}

# Bug it catches: with GH_REPO unset and `gh repo set-default` on a repository other than the pack remote, a first create
# with no link left --found checking the pack remote, so it refused the link of the repository gh filed in; and a
# filing resumed after gh's repository changed created, edited and attached in the new one, not in the journal's.
t_planfilerepo() {
  pf_setup
  pf_plain
  pf_batch "$PFB2" "${PFB3/$'Mockup lines: M1-5\n\n'/}" 'del(.mockup) | .plan = "plain"'
  echo x/y > "$STUB/default-repo"
  : > "$STUB/repo-used"
  # stub: the first and second creates reach GitHub, then end as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" = 100103 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] \
    || fail "a filing whose first create timed out did not stop with @1 ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
  ! loop plan file "$PFID" --found https://github.com/x/y/issues/100101 > "$T/$CASE/out2" 2>&1 \
    && [ "$(pf_journal '[.issues[] | .state, .url]')" = '["filed","https://github.com/x/y/issues/100101","ambiguous",null,"unfiled",null]' ] \
    || fail "--found refused the link of the repository gh filed @1 in (x/y, its default), or did not stop at @2: $(cat "$T/$CASE/out2"; pf_journal .)"
  # gh's default is now o/r: the filing goes on in x/y, the repository of its journal.
  rm -f "$STUB/create-cmd" "$STUB/default-repo"
  loop plan file "$PFID" --found https://github.com/x/y/issues/100102 > "$T/$CASE/out3" 2>&1 || fail "the filing did not go on after --found: $(cat "$T/$CASE/out3")"
  [ "$(pf_journal '[.state, [.issues[] | .url]]')" = '["done",["https://github.com/x/y/issues/100101","https://github.com/x/y/issues/100102","https://github.com/x/y/issues/100103"]]' ] \
    && [ "$(grep -c '^x/y issue create' "$STUB/repo-used")" = 3 ] && [ "$(grep -c '^x/y issue edit' "$STUB/repo-used")" -ge 3 ] \
    && grep -q '^x/y api' "$STUB/repo-used" && ! grep -qv '^x/y ' "$STUB/repo-used" \
    || fail "the resumed filing wrote to a repository other than its journal's (x/y): $(cat "$STUB/repo-used"; pf_journal .)"
}

# Bug it catches: a journal made before its repo was recorded, stopped with @1 ambiguous (no link filed), records no
# repository; once gh's default moved from x/y to o/r, --found checked o/r and refused @1's right link in x/y.
t_planfileoldrepo() {
  pf_setup
  pf_plain
  # @1 names the cards folder, so gh_write() posts it with <cards> in its place.
  pf_batch "$PFB2" "${PFB3/$'Mockup lines: M1-5\n\n'/}" 'del(.mockup) | .plan = "plain" | .issues[0].body |= "See '"$T/$CASE/cards"'/notes.\n\n" + .'
  echo x/y > "$STUB/default-repo"
  : > "$STUB/repo-used"
  # stub: the first create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100101 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] \
    || fail "a filing whose first create timed out did not stop with @1 ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
  # The journal as one made before the upgrade (no repo); gh's default is now o/r. #100101 on GitHub has @1's title.
  jq -c 'del(.repo)' "$ST/plans/$PFID/filing/journal.json" > "$T/$CASE/j" && mv -f "$T/$CASE/j" "$ST/plans/$PFID/filing/journal.json"
  rm -f "$STUB/create-cmd" "$STUB/default-repo"
  # The plan line heldissues() puts last in each body it files, from the frozen batch.
  local pl
  pl=$(jq -r '.plan | "Plan: \(.name) \(.sha256[0:12])"' "$ST/plans/$PFID/filing/batch.json") && [[ $pl =~ ^Plan:\ plain\ [0-9a-f]{12}$ ]] \
    || fail "the frozen batch names no plan: $pl"
  # @1 as gh_write() posted it, and the built label its create left on it. Each issue refused below differs from it
  # in one thing alone, so it is refused for that thing.
  local ok=$'See <cards>/notes.\n\n'"$PFB1"$'\n\n'"$pl" bl='[{"name": "awaiting-deploy"}]'
  # Bug: an issue with @1's plan line but another title (another item of the plan) was taken as @1.
  pf_notat1 "Start button" "$ok" "$bl" "an issue with another title than @1"
  # Bug: an issue with @1's title and body but no plan line (an issue of no plan) was taken as @1.
  pf_notat1 "Plan stepper" $'See <cards>/notes.\n\n'"$PFB1" "$bl" "an issue with @1's title but not this plan's line"
  # Bug: the umbrella of another batch of this plan (same title and plan line, but a `Depends on:` line before @1's
  # body) was taken as @1, as its body only had to end with @1's body and the plan line.
  pf_notat1 "Plan stepper" $'Depends on: #42\n\n'"$ok" "$bl" "the umbrella of another batch (text before @1's body)"
  # Bug: the umbrella of another batch whose children alone differ (title and body the same as @1's) was taken as @1;
  # its filing went on past it, so the built label is off it.
  pf_notat1 "Plan stepper" "$ok" '[]' "the umbrella of another batch whose children alone differ (no built label)"
  # Bug: @1 as gh_write() posted it (a folder of the body named <cards>) differs from the frozen body, and was refused.
  jq -cn --arg b "$ok" --argjson l "$bl" '[{number: 100101, title: "Plan stepper", body: $b, labels: $l}]' > "$STUB/issues.json"
  loop plan file "$PFID" --found https://github.com/x/y/issues/100101 > "$T/$CASE/out3" 2>&1 \
    || fail "--found refused @1's link in x/y, the repository gh filed it in: $(cat "$T/$CASE/out3"; pf_journal .)"
  [ "$(pf_journal '[.state, .repo, [.issues[] | .url]]')" = '["done","https://github.com/x/y",["https://github.com/x/y/issues/100101","https://github.com/x/y/issues/100102","https://github.com/x/y/issues/100103"]]' ] \
    && ! grep -qv '^x/y ' "$STUB/repo-used" || fail "the resumed filing did not go on in x/y, @1's repository: $(cat "$STUB/repo-used"; pf_journal .)"
}
