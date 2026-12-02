#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the landing pull request's state brought to GitHub's (lib/push.sh prsync), as health reads it, when the
# one $LANDPR names was closed and another from LANDING merged on GitHub before Conveyor saw it open; and the snapshot's
# pushedCards (lib/snapshot.sh) for the cards of the open one, as /units draws them. Its cases call
# la_prstub(), la_land(), la_eng() and la_prset(), from helpers/landas.sh, which this file sources.
# .conveyor/test-links.json links landas.test.sh to this file, so a change to those helpers runs these cases too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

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
  # Each health at its own clock (CONVEYOR_NOW), an hour apart: in the same second, a sync that reset the closing time
  # to its own clock still matched. Bug it catches: every sync wrote its own time as the closing time.
  out=$(CONVEYOR_NOW=1767430800 loop health | jq -c '[.landingMerged, .landingPr]')
  [ "$out" = '[null,null]' ] || fail "with #8 closed and no merge yet, health names a pull request: $out"
  c=$(jq -r '.closed // empty' "$f"); [ "$c" = 2026-01-03T09:00:00Z ] || fail "with #8 closed and no merge yet, health at 2026-01-03T09:00:00Z did not record #8 closed then: $(cat "$f")"
  CONVEYOR_NOW=1767434400 loop health > /dev/null
  [ "$(jq -c '[.number, .closed, .merged]' "$f")" = "[8,\"$c\",null]" ] || fail "a second health an hour later with #8 still closed unmerged did not keep #8 closed at $c: $(cat "$f")"
  la_prset 7 MERGED 2026-01-04T00:00:00Z
  out=$(loop health | jq -c '[.landingMerged.number, .landingMerged.merged, .landingMerged.issues]')
  [ "$out" = '[7,"2026-01-04T00:00:00Z",[1,2]]' ] \
    || fail "with #8 recorded closed, then #7 reopened and merged on GitHub, the next health does not name #7 merged with issues 1 and 2: $out"
}
# Bug it catches: a snapshot with no `watch` feed asked GitHub into SNAPGH (snapask()) without prsync(), and its
# health, which skips prsync() under a feed, read $LANDPR as the last health left it: a Foreman that polls snapshots
# with the Board closed never saw #7 reopened and merged after #8 closed.
t_prmergedsnap() {
  local out
  ps_twoprs
  la_prset 8 CLOSED 2026-01-03T00:00:00Z
  out=$(loop health | jq -c '[.landingMerged, .landingPr]')
  [ "$out" = '[null,null]' ] || fail "with #8 closed and no merge yet, health names a pull request: $out"
  la_prset 7 MERGED 2026-01-04T00:00:00Z
  out=$(loop snapshot --fresh | jq -c '[.health.landingMerged.number, .health.landingMerged.issues]')
  [ "$out" = '[7,[1,2]]' ] \
    || fail "with #8 recorded closed, then #7 reopened and merged on GitHub, a snapshot with no feed does not name #7 merged with issues 1 and 2: $out"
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
# The lines of cards <first> to <last>, each landed and pushed into pull request <pr> at <time>, in one append.
ps_pushes() { # <first> <last> <pr> <time>
  local q l=''
  for ((q = $1; q <= $2; q++)); do
    l+=$(line "c$q" "$q" picked ok "{\"title\":\"T$q\"}" && line "c$q" "$q" landed ok "{\"sha\":\"$(printf %040d "$q")\",\"product\":false}" \
      && line "c$q" "$q" pushed ok "{\"sha\":\"$(printf %040d "$q")\",\"pr\":$3,\"time\":\"$4\"}")$'\n' || return 1
  done
  locked append "${l%$'\n'}"
}
# Bug it catches: /units did not find a card of the open landing pull request whose push was over 7 days old, or
# not among the newest PUSHKEEP pushes: the snapshot's pushedCards (prCardsOf() reads it)
# kept only the pushes of the 7 days and then cut them to the newest PUSHKEEP. Cards 1 and 2, pushed first, wait in
# #8 behind 100 later pushes into it; then the snapshot is made 8 days after the pushes.
t_prrowsold() {
  local out q
  ps_twoprs
  la_rec ps_pushes 101 200 8 "$(jq -rn 'now + 60 | todate')" || fail "the 100 later pushes into #8 could not be written"
  q='[.health.landingPr.number, .health.landingPr.cards, ([.pushedCards[] | select(.landed != null)] | length),
    ([.pushedCards[] | select(.landed != null and (.card | IN("c1", "c2"))) | .card] | sort)]'
  out=$(loop snapshot --fresh | jq -c "$q")
  [ "$out" = '[8,102,102,["c1","c2"]]' ] || fail "with 102 cards in #8, the snapshot drops cards 1 and 2, pushed before the newest 100: $out"
  out=$(CONVEYOR_NOW=$(($(date +%s) + 8 * 86400)) loop snapshot --fresh | jq -c "$q")
  [ "$out" = '[8,102,102,["c1","c2"]]' ] || fail "8 days after the pushes into the open #8, the snapshot drops its cards: $out"
}
# Bug it catches: /units did not find the cards of the open landing pull request that its header counts:
# the snapshot it reads is cut first, by the host fetch (hooks/units-fetch.sh) or by the Board's feed
# (.claude/scripts/dashboard_stream.py units_snap), and both cuts kept health.landingPr but dropped pushedCards, the
# list prCardsOf() (hooks/sources.ts) reads. The input is t_prclosed's: #8 closed unmerged, #7 reopened and card 3
# pushed into it, so #7 carries card 2; then both cuts read the snapshot made 8 days later.
t_prrowscut() {
  local snap out q want
  ps_twoprs
  la_prset 8 CLOSED; la_prset 7 OPEN; la_land 3; la_eng push c3 3 || fail "the push of card 3 failed"
  q='[.health.landingPr.number, .health.landingPr.carried, ([.pushedCards[]? | select(.landed != null) | [.card, .pr, .landed.card]] | sort)]'
  want='[7,["c2"],[["c1",7,"c1"],["c2",8,"c2"],["c3",7,"c3"]]]'
  export CONVEYOR_NOW=$(($(date +%s) + 8 * 86400))
  snap=$(loop snapshot --fresh) && [ "$(jq -c "$q" <<<"$snap")" = "$want" ] \
    || fail "8 days after, the snapshot does not give cards 1, 2 and 3 as the cards of the reopened #7: $(jq -c "$q" <<<"$snap" 2>&1)"
  out=$(python3 -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import dashboard_stream as s; print(json.dumps(s.units_snap(json.load(sys.stdin))))' \
    "$SRC/../.claude/scripts" <<<"$snap" | jq -c "$q")
  [ "$out" = "$want" ] || fail "the Board's feed (units_snap) cut the cards of the reopened #7 from the snapshot: $out"
  # The fetch is run whole, as its cut is a jq program inside it that no command runs alone; it reads the snapshot just
  # made through the host file of this machine, whose one record is this checkout.
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n --arg m "$R" '{records: [{repo: "r", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  out=$(cd "$R" && timeout "$(loadlimit 120)" bash "$SRC/../hooks/units-fetch.sh" 2>&1) || fail "units-fetch.sh failed: $out"
  out=$(sed -n 's/^r\t//p' <<<"$out" | jq -c "$q") || fail "the fetch printed no snapshot of the record: $out"
  [ "$out" = "$want" ] || fail "the host fetch (units-fetch.sh) cut the cards of the reopened #7 from the snapshot: $out"
}
# Bug it catches: landingprs() read the open pull request from LANDING through `gh pr list` in place of REST's
# pulls?head=; and a pull request from a fork of the owner's own (head
# label {owner}:conveyor/landing, its head repository not this one), or from a fork since deleted (no head repository),
# taken for Conveyor's own.
t_prlistrest() {
  local out
  setup '[]'; la_prstub
  jq -n '{number: 7, head: "conveyor/landing", base: "main", title: "ours", body: "ours", state: "OPEN"}' > "$STUB/pr.7"
  jq -n '{number: 8, head: "conveyor/landing", base: "main", title: "fork", body: "fork", state: "OPEN", cross: true}' > "$STUB/pr.8"
  jq -n '{number: 9, head: "conveyor/landing", base: "main", title: "gone", body: "gone", state: "OPEN", cross: "gone"}' > "$STUB/pr.9"
  out=$(la_eng landingprs) || fail "landingprs failed: $out"
  [ "$out" = '[{"number":7,"url":"https://github.com/o/r/pull/7"}]' ] || fail "landingprs did not give #7 alone, with the fork's #8 and the deleted fork's #9 left out: $out"
  grep -qxF 'api repos/{owner}/{repo}/pulls?head={owner}:conveyor/landing&base=main&state=open&per_page=100' "$STUB/pr-calls" \
    || fail "landingprs did not ask REST's pulls?head= for the open pull requests from conveyor/landing: $(cat "$STUB/pr-calls")"
  ! grep -q '^pr list' "$STUB/pr-calls" || fail "landingprs still calls gh pr list: $(cat "$STUB/pr-calls")"
  # Bug it catches: the pack's default branch went into the REST query as it is, so a branch named release#next cut
  # the query off at # (no state, no per_page). It is escaped (%23).
  rm -f "$STUB/pr-calls"; tune '.defaultBranch = "release#next"'
  out=$(la_eng landingprs) || fail "landingprs with the default branch release#next failed: $out"
  grep -qxF 'api repos/{owner}/{repo}/pulls?head={owner}:conveyor/landing&base=release%23next&state=open&per_page=100' "$STUB/pr-calls" \
    || fail "landingprs with the default branch release#next did not escape it in REST's pulls?head= query: $(cat "$STUB/pr-calls")"
}
