#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the rule Push when a card lands (rules.push) as the loop's push reads it (lib/push.sh pushturn, owed,
# pushone). Its cases call la_prstub(), la_land() and la_eng(), from helpers/landas.sh, which this file
# sources. .conveyor/test-links.json links landas.test.sh to this file, so a change to those helpers runs these cases too.
# And the purge of a card's Claude transcripts as tidy() (lib/push.sh) removes its worktree (claudepurge(),
# lib/claudelast.sh), by direct calls through fx_in, on fx_wt's card c7 (lib.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh" # kline(), a card's record line

# The Claude project folder name of the worktree at <path>: its real path, each character but a letter or digit made -,
# as Claude Code names it. Written here apart from claudeprojdir(), so a wrong name there fails the purge cases.
pt_enc() { sed 's/[^A-Za-z0-9]/-/g' <<<"$(cd "$1" && pwd -P)"; }
# Card c7's worktree ($FXWT) and card c8's beside it, both on main; PT, the default login's projects folder ($HOME is
# the case's own in each fx_in call: the cases never read the host's).
pt_setup() {
  setup '[]'; fx_wt ':' a.txt a
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" || fail "card c8's worktree could not be made"
  PT=$T/$CASE/home/.claude/projects; mkdir -p "$PT" || fail "the projects folder could not be made"
}
pt_tidy() { fx_in "cd \"$R\" || exit 3; export HOME=$T/$CASE/home; $1"; } # <commands>, in the engine's shell with the case's home

# One loop turn, pushturn(), in the loop's shell, that the Board's saves span: its pushbatch() read waits until push
# off, Land as main and Push after a combined test run off are saved, in that order, as the Board's setup saves them.
# owed() has read push on by then. The turn then waits for the push job it started.
# shellcheck disable=SC2034 # nopack, new, pusher, tried, triedat and PUSH_RETRY are read by pushturn(), lib/push.sh
pr_spanturn() {
  nopack='' new='' pusher='' tried='' triedat=0 PUSH_RETRY=600
  eval "pr_batch() $(declare -f pushbatch | tail -n +2)"
  pushbatch() { loop control rules push=off > /dev/null && loop control land-as main > /dev/null && loop control rules pushbatch=off > /dev/null && pr_batch; }
  pushturn; [ -z "$pusher" ] || wait "$pusher"
}
# One loop turn whose push the Board's saves (push off, then Land as main) reach just after pushone() first reads the
# control record: the turn reads the record again (owed(), pushbatch()) before then, so the saves land between the
# push's read of Push when a card lands and any later read of Land as.
# shellcheck disable=SC2034 # nopack, new, pusher, tried, triedat and PUSH_RETRY are read by pushturn(), lib/push.sh
pr_readturn() {
  nopack='' new='' pusher='' tried='' triedat=0 PUSH_RETRY=600
  eval "pr_ctl() $(declare -f ctl | tail -n +2)"
  ctl() {
    pr_ctl || return 1
    [ -n "${pr_saved:-}" ] || [[ " ${FUNCNAME[*]} " != *" pushone "* ]] \
      || { pr_saved=1; loop control rules push=off > /dev/null && loop control land-as main > /dev/null; }
  }
  pushturn; [ -z "$pusher" ] || wait "$pusher"
}
# Bug it catches: pushone() read Push when a card lands and Land as from two reads of the control record, so a push
# that read push on before the Board's saves read Land as main after them and sent a pull-request landing to origin's
# default branch. One read gives one rule set: here the one from before the saves, so the push goes to conveyor/landing.
t_pushruleread() {
  local o out
  setup '[]'; la_prstub; tune '.push.landAs = "pr"'
  la_land 1
  o=$(git -C "$T/$CASE/origin" rev-parse main)
  out=$(la_eng pr_readturn 2>&1)
  [ "$(loop snapshot --fresh | jq -c '[.control.rules.push, .control.landAs]')" = '[false,"main"]' ] \
    || fail "the saves inside the push did not both hold: $(loop snapshot --fresh | jq -c '.control | [.rules.push, .landAs]')"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$o" ] || fail "a push that read push on with Land as pr pushed to origin's default branch after Land as main was saved: $out"
  git -C "$T/$CASE/origin" rev-parse -q --verify refs/heads/conveyor/landing > /dev/null || fail "the push did not go to conveyor/landing, the Land as it read with push on: $out"
}
# Bug it catches: owed() read the rule Push when a card lands once, at the start of the turn, and nothing read it again,
# so a turn that read push on and then pushbatch off after the Board saved both pushed the waiting landing, and
# pushone() read the new Land as main: the landing went to origin's default branch, not to the pull request, with push off.
t_pushruleturn() {
  local o out
  setup '[]'; la_prstub; tune '.push.landAs = "pr"'
  loop control rules pushbatch=on > /dev/null || fail "control rules pushbatch=on was refused"
  la_land 1
  o=$(git -C "$T/$CASE/origin" rev-parse main)
  out=$(la_eng pr_spanturn 2>&1)
  [ "$(loop snapshot --fresh | jq -c '[.control.rules.push, .control.landAs, .control.rules.pushbatch]')" = '[false,"main",false]' ] \
    || fail "the saves inside the turn did not all hold: $(loop snapshot --fresh | jq -c '.control | [.rules.push, .landAs, .rules.pushbatch]')"
  [ "$(jq -c '[.by, .card, .started, .why]' "$ST/pushlast" 2>/dev/null)" = '["loop","c1",false,"the rule Push when a card lands was turned off after this turn read it"]' ] \
    || fail "the turn's push was not started and refused for the push rule: $(cat "$ST/pushlast" 2>/dev/null); turn: $out"
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$o" ] || fail "a turn that read push on pushed to origin's default branch after push was saved off: $out"
  ! git -C "$T/$CASE/origin" rev-parse -q --verify refs/heads/conveyor/landing > /dev/null || fail "the turn pushed to conveyor/landing after push was saved off: $out"
}
# A card that ends takes its Claude transcripts with it: with none, each card's left gigabytes of them on the host.
# Only its own folder goes: another card's (c8, still running), another project's, and the folder of a worktree outside
# the cards folder stay; c8's folder, a link to a folder outside projects, is not followed, and c8's tidy() still ends.
# Bug it catches: a link in the cards folder (c9, to $linked) is not followed to the folder of the worktree it names.
t_purgetidy() {
  local c7 c8 out=$T/$CASE/outside other=$T/$CASE/other/c7 linked=$T/$CASE/other/c9
  pt_setup; mkdir -p "$other" "$out" "$linked" && ln -s "$linked" "$T/$CASE/cards/c9" || fail "the folders"
  c7=$PT/$(pt_enc "$FXWT") c8=$PT/$(pt_enc "$T/$CASE/cards/c8")
  mkdir -p "$c7/sub" "$c8" "$PT/-elsewhere-project" "$PT/$(pt_enc "$other")" "$PT/$(pt_enc "$linked")" && echo t > "$c7/s.jsonl" && echo t > "$c7/sub/m.jsonl" \
    && for d in "$c8" "$PT/-elsewhere-project" "$PT/$(pt_enc "$other")" "$PT/$(pt_enc "$linked")" "$out"; do echo keep > "$d/s.jsonl"; done || fail "the transcripts"
  pt_tidy "claudepurge \"$other\"; claudepurge \"\$CARDS/c9\"; tidy \"\$CARDS/c7\""
  [ -s "$PT/$(pt_enc "$linked")/s.jsonl" ] || fail "claudepurge \$CARDS/c9, a link to $linked, removed the transcripts of $linked: $(cat "$T/$CASE/run.out")"
  [ ! -e "$c7" ] || fail "tidy left card c7's transcripts in $c7: $(cat "$T/$CASE/run.out")"
  [ -s "$c8/s.jsonl" ] || fail "tidy of card c7 removed card c8's transcripts"
  [ -s "$PT/-elsewhere-project/s.jsonl" ] || fail "tidy of card c7 removed another project's transcripts"
  [ -s "$PT/$(pt_enc "$other")/s.jsonl" ] || fail "claudepurge removed the transcripts of $other, a worktree outside the cards folder"
  rm -rf "$c8" && ln -s "$out" "$c8" || fail "card c8's link"
  pt_tidy "tidy \"\$CARDS/c8\""
  [ -L "$c8" ] && [ -s "$out/s.jsonl" ] || fail "tidy of card c8 followed or removed its project folder's link $c8: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/cards/c8" ] || fail "tidy did not remove card c8's worktree when its project folder was a link"
}
# The transcripts are on the account the card's last worktree line names (an earlier line names the default login):
# that account's folder goes, not the default login's of the same path. An account the host file no longer lists
# (card c8) names no folder: none is removed, not the default login's in its place.
t_purgeacct() {
  local acct=$T/$CASE/acct c7 c8
  pt_setup; mkdir -p "$XDG_CONFIG_HOME/conveyor" || fail "the config folder"
  jq -cn --arg d "$acct" '{accounts: [{name: "second", configDir: $d}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
  { kline c7 1 worktree ok; kline c7 1 worktree ok '{"account": "second"}'; kline c8 2 worktree ok '{"account": "gone"}'; } >> "$ST/cards.jsonl"
  c7=$(pt_enc "$FXWT") c8=$(pt_enc "$T/$CASE/cards/c8")
  mkdir -p "$acct/projects/$c7" "$PT/$c7" "$PT/$c8" && echo t > "$acct/projects/$c7/s.jsonl" && echo keep > "$PT/$c7/s.jsonl" && echo keep > "$PT/$c8/s.jsonl" || fail "the transcripts"
  pt_tidy "tidy \"\$CARDS/c7\"; tidy \"\$CARDS/c8\""
  [ ! -e "$acct/projects/$c7" ] || fail "tidy left card c7's transcripts on the account its worktree line names: $(cat "$T/$CASE/run.out")"
  [ -s "$PT/$c7/s.jsonl" ] || fail "tidy removed the default login's transcripts of card c7, which ran on the account second"
  [ -s "$PT/$c8/s.jsonl" ] || fail "tidy removed the default login's transcripts of card c8, whose account the host file does not list"
  [ ! -e "$T/$CASE/cards/c8" ] || fail "tidy did not remove card c8's worktree when its account was not listed"
}
# A worktree already removed (a tidy() run again after it was stopped half way) is named by its folder's real path:
# its transcripts still go.
t_purgegone() {
  local c7
  pt_setup; c7=$PT/$(pt_enc "$FXWT")
  mkdir -p "$c7" && echo t > "$c7/s.jsonl" && git -C "$R" worktree remove --force "$FXWT" || fail "the transcripts, or the removal of c7's worktree"
  pt_tidy "tidy \"\$CARDS/c7\""
  [ ! -e "$c7" ] || fail "tidy left the transcripts of card c7, whose worktree was gone: $(cat "$T/$CASE/run.out")"
}
# A purge that fails (a projects folder that cannot be written) fails neither claudepurge nor the card's tidy(), which
# still removes the worktree: the card lands or is stopped as it would with no transcripts.
t_purgefail() {
  local c7
  pt_setup; c7=$PT/$(pt_enc "$FXWT")
  mkdir -p "$c7" && echo t > "$c7/s.jsonl" && chmod a-w "$PT" || fail "the transcripts"
  pt_tidy "claudepurge \"\$CARDS/c7\" || echo \"purge failed \$?\"; tidy \"\$CARDS/c7\""
  chmod u+w "$PT"
  [ -d "$c7" ] || fail "the transcripts of card c7 were removed from a projects folder that cannot be written: the case tests no failed purge"
  ! grep -q 'purge failed' "$T/$CASE/run.out" || fail "claudepurge failed when it could not remove the folder: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] || fail "tidy \$CARDS/c7 exited $RC when card c7's transcripts could not be removed: $(cat "$T/$CASE/run.out")"
  [ ! -e "$FXWT" ] || fail "tidy did not remove card c7's worktree when its transcripts could not be removed: $(cat "$T/$CASE/run.out")"
}
