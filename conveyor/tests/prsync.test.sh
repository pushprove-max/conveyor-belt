#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the landing pull request's state brought to GitHub's (lib/push.sh prsync), as health reads it, when the
# one $LANDPR names was closed and another from LANDING merged on GitHub before Conveyor saw it open. Its cases call
# la_prstub(), la_land(), la_eng() and la_prset(), defined in landas.test.sh: the runner sources every area file.
# .conveyor/test-links.json links landas.test.sh to this file, so a change to those helpers runs these cases too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# Cards 1 and 2 pushed with Land as pr: card 1 into #7, closed unmerged, then card 2 into #8, which carries card 1.
# Issue 3 is for t_prmergedreopen's third push.
ps_twoprs() {
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the push of card 1 failed"
  la_prset 7 CLOSED; la_land 2; la_eng push c2 2 || fail "the push of card 2 failed"
}
# Bug it catches: with #9 closed, then #7 reopened and merged on GitHub before the next sync, prsync() asked GitHub of
# #9 alone, found it closed unmerged and gave landingMerged null, so the Foreman never said the fixes merged. Card 2,
# pushed into #8 between them and carried by #9 alone, catches a merge that keeps #9's own cards but drops its carried.
t_prmergedreopen() {
  local out
  ps_twoprs
  la_prset 8 CLOSED 2026-01-03T00:00:00Z; la_land 3; la_eng push c3 3 || fail "the push of card 3 failed"
  out=$(jq -c '[.number, .carried]' "$(la_rec eval 'echo "$LANDPR"')")
  [ "$out" = '[9,["c1","c2"]]' ] || fail "the push of card 3 did not open #9 carrying cards 1 and 2: $out"
  la_prset 9 CLOSED 2026-01-03T12:00:00Z; la_prset 7 MERGED 2026-01-04T00:00:00Z
  out=$(loop health | jq -c '[.landingMerged.number, .landingMerged.merged, .landingMerged.issues, .landingPr]')
  [ "$out" = '[7,"2026-01-04T00:00:00Z",[1,2,3],null]' ] \
    || fail "with #9 closed, then #7 reopened and merged on GitHub with no sync between, health does not name #7 merged with issues 1, 2 and 3: $out"
}
# Bug it catches: a sync that saw #8 closed with no merge yet recorded it closed, and later syncs skipped the merge
# lookup for it, so #7 reopened and merged on GitHub after that sync left landingMerged null for good. Two syncs before
# the merge show the first closing time is kept.
t_prmergedlater() {
  local out f c
  ps_twoprs
  f=$(la_rec eval 'echo "$LANDPR"')
  la_prset 8 CLOSED 2026-01-03T00:00:00Z
  out=$(loop health | jq -c '[.landingMerged, .landingPr]')
  [ "$out" = '[null,null]' ] || fail "with #8 closed and no merge yet, health names a pull request: $out"
  c=$(jq -r '.closed // empty' "$f"); [ -n "$c" ] || fail "with #8 closed and no merge yet, health did not record #8 closed: $(cat "$f")"
  loop health > /dev/null
  [ "$(jq -c '[.number, .closed, .merged]' "$f")" = "[8,\"$c\",null]" ] || fail "a second health with #8 still closed unmerged did not keep #8 closed at $c: $(cat "$f")"
  la_prset 7 MERGED 2026-01-04T00:00:00Z
  out=$(loop health | jq -c '[.landingMerged.number, .landingMerged.merged, .landingMerged.issues]')
  [ "$out" = '[7,"2026-01-04T00:00:00Z",[1,2]]' ] \
    || fail "with #8 recorded closed, then #7 reopened and merged on GitHub, the next health does not name #7 merged with issues 1 and 2: $out"
}
# Bug it catches: when the list of merged ones timed out, prsync() recorded #8 closed unmerged, and no later sync asked
# of it again, so #7's merge was never seen even once GitHub answered.
t_prmergedretry() {
  local out
  ps_twoprs
  la_prset 8 CLOSED 2026-01-03T00:00:00Z; la_prset 7 MERGED 2026-01-04T00:00:00Z
  : > "$STUB/merged-fail"
  out=$(loop health | jq -c '[.landingMerged, .landingPr.number, .landingPr.closed]')
  [ "$out" = '[null,8,null]' ] || fail "with gh pr list --state merged timing out, health did not leave #8 as it was: $out"
  rm -f "$STUB/merged-fail"
  out=$(loop health | jq -c '[.landingMerged.number, .landingMerged.issues]')
  [ "$out" = '[7,[1,2]]' ] || fail "once gh pr list --state merged answered again, health does not name #7 merged with issues 1 and 2: $out"
}
# Bug it catches: when the view of #8 timed out, prsync() recorded #8 closed unmerged, and no later sync found #7's
# merge.
t_prmergedview() {
  local out
  ps_twoprs
  la_prset 8 CLOSED 2026-01-03T00:00:00Z; la_prset 7 MERGED 2026-01-04T00:00:00Z
  : > "$STUB/view-fail"
  out=$(loop health | jq -c '[.landingMerged, .landingPr.number, .landingPr.closed]')
  [ "$out" = '[null,8,null]' ] || fail "with gh pr view 8 timing out, health did not leave #8 as it was: $out"
  rm -f "$STUB/view-fail"
  out=$(loop health | jq -c '[.landingMerged.number, .landingMerged.issues]')
  [ "$out" = '[7,[1,2]]' ] || fail "once gh pr view 8 answered again, health does not name #7 merged with issues 1 and 2: $out"
}
# Bug it catches: when the card records could not be read, prsync() recorded #8 closed unmerged, and no later sync
# found #7's merge. The records are made to fail in prsync()'s own shell, as no file state can make them fail alone.
t_prmergedrecs() {
  local out f
  ps_twoprs
  la_prset 8 CLOSED 2026-01-03T00:00:00Z; la_prset 7 MERGED 2026-01-04T00:00:00Z
  f=$(la_rec eval 'echo "$LANDPR"')
  la_eng eval 'stdb() { return 1; }; prsync'
  out=$(jq -c '[.number, .closed, .merged]' "$f")
  [ "$out" = '[8,null,null]' ] || fail "with the card records failing, prsync() did not leave #8 as it was: $out"
  out=$(loop health | jq -c '[.landingMerged.number, .landingMerged.issues]')
  [ "$out" = '[7,[1,2]]' ] || fail "once the card records were read again, health does not name #7 merged with issues 1 and 2: $out"
}
# Bug it catches: a pull request from LANDING merged before #8 closed (here #5), or a fork's from a branch of that name
# merged after it (#6), taken for #7 reopened and merged, so a plain close of #8 said its cards' fixes had merged.
t_prmergedbefore() {
  local out
  ps_twoprs
  jq -n '{number: 5, head: "conveyor/landing", base: "main", title: "old", body: "", state: "MERGED", mergedAt: "2026-01-02T00:00:00Z"}' > "$STUB/pr.5" \
    && jq -n '{number: 6, head: "conveyor/landing", base: "main", title: "fork", body: "", state: "MERGED", mergedAt: "2026-01-04T00:00:00Z", cross: true}' > "$STUB/pr.6" \
    || fail "#5 and #6 could not be written"
  la_prset 8 CLOSED 2026-01-03T00:00:00Z
  out=$(loop health | jq -c '[.landingMerged, .landingPr]')
  [ "$out" = '[null,null]' ] || fail "with #8 closed unmerged, #5 merged before that and only a fork's #6 after it, health names a merged pull request: $out"
}
