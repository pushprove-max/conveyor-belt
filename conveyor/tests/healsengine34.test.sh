#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (34), each by a direct call of the function that had the fault,
# or by the command that runs it: decide on a land-branch card and on an unknown card id (carddecide(),
# lib/testcardact.sh), the pick after the same-file check (overlap(), lib/pick.sh; ovlrel(), lib/relfix.sh) and the
# count of the owner's yes lines on a released issue (relbody(), lib/pick.sh; relyes(), lib/relfix.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branchretry.sh" # brsetup(): a blocked land-branch card BRC with a kept patch
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()

# Self-heals entry h61c7c6624b59. Bug it catches: decide on a land-branch card whose picked line names no tip and whose
# branch is gone said that `retry --fresh` lands the branch's tip, which branchback() refuses with no branch. It now
# says to put the branch back first.
t_h34gonedecide() {
  local out
  brsetup keep
  fx_in 'stdb ask lines cards | jq -c "if .card == \"'"$BRC"'\" and .step == \"picked\" then del(.tip) else . end" | stdb rewrite cards'
  [ "$RC" = 0 ] || fail "the tip of the picked line of $BRC could not be dropped: $(cat "$T/$CASE/run.out")"
  git -C "$R" worktree remove --force "$T/$CASE/lane-lb" && git -C "$R" branch -D lb > /dev/null || fail "branch lb could not be removed"
  out=$(loop decide "$BRC" 'Use the current branch tip.' 2>&1)
  [[ $out == *"put the branch back, then \`retry $BRC --fresh\`"* ]] && [[ $out != *"\`retry $BRC --fresh\` lands the branch's tip with the decision"* ]] \
    || fail "decide $BRC 'Use the current branch tip.', its picked line naming no tip and branch lb gone, did not say to put the branch back before retry --fresh: $out"
}

# Self-heals entries hc2af3f60be41 and he907af9627fc. Bug it catches: decide on an id of the shape of a card with no
# GitHub issue that names no card said the id is in no entry of the record, not that it is no card id.
t_h34nocard() {
  local out rc
  setup '[]'
  out=$(loop decide c20261101T000000-r-0 'Use the left panel' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"c20261101T000000-r-0 is no card id; nothing changed"* ]] \
    || fail "decide c20261101T000000-r-0 'Use the left panel', with no such card, did not refuse it as no card id (exit $rc): $out"
}

# h34rel: issues #6, #7 and #8, #8 held and released, the control record then kept in $STUB/before.json; the caller's ctl
# is the real control command of the case.
h34rel() {
  setup "[$(issue 6 2026-01-01 P1),$(issue 7 2026-01-02 P1),$(issue 8 2026-01-03 P1 | jq -c '.authorAssociation = "NONE" | .author = {login: "o8"}')]" # #8 an outsider's: a release keeps its text
  loop control hold 8 > /dev/null && CONVEYOR_NOW=1764470580 loop control release 8 > /dev/null && cp "$ST/control.json" "$STUB/before.json" \
    || fail "control hold 8, then release 8, was refused"
  ctl=$(printf 'CONVEYOR_MAIN=%q CONVEYOR_CARDS=%q bash %q control' "$R" "$T/$CASE/cards" "$SRC/conveyor.sh")
}
# h34same: #8's release in the control record now has the text of the one in $STUB/before.json, at a new time.
h34same() {
  [ "$(jq -c '.released["8"] | [.sum, .at]' "$STUB/before.json")" != "$(jq -c '.released["8"] | [.sum, .at]' "$ST/control.json")" ] \
    && [ "$(jq -r '.released["8"].sum' "$STUB/before.json")" = "$(jq -r '.released["8"].sum' "$ST/control.json")" ]
}

# Self-heals entry h6150c4c65721. Bug it catches: #8, released already in the record the same-file check was given, was
# held and released again with the same text while the check ran (only its release time is new). The check did not
# queue it (only #6 and #7 fit the free slots), and ovlrel() set OVLN to 0 for it, so neither #6 nor #7 started. The
# pick reads the same text as the check, so the picks go on. The check's model (CONVEYOR_OVERLAP_CMD) makes the second
# release, so it lands between overlap()'s read of the record and ovlrel()'s, through the real control command.
t_h34ovlsame() {
  local ctl
  h34rel
  printf '%s\n' 'cat > /dev/null' "$ctl hold 8 > /dev/null && CONVEYOR_NOW=1764470700 $ctl release 8 > /dev/null || exit 1" 'echo NONE' > "$STUB/judge"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    CONVEYOR_OVERLAP_CMD=". \"$STUB/judge\"" overlap "$is" "" "$c" 2; echo "picks: ${OVLN:-none}"'
  h34same || fail "the release of #8 during the check did not keep the same text at a new time: $(jq -c .released "$STUB/before.json") $(jq -c .released "$ST/control.json"): $(cat "$T/$CASE/run.out")"
  grep -qx 'picks: 2' "$T/$CASE/run.out" \
    || fail "#8 released again with the same text while the check of #6 and #7 ran stopped the turn's picks (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hd6724375f7e1. Bug it catches: relyes() asked GitHub for the issue's edit history (gh api graphql)
# when the kept place is empty (more than 100 versions) or missing, though no line can count then.
t_h34relnohist() {
  setup "[$(issue 8 2026-01-03 P1 | jq -c '.authorAssociation = "NONE" | .author = {login: "o8"}')]" # an outsider's: a release keeps its text
  loop control hold 8 > /dev/null && loop control release 8 > /dev/null || fail "control hold 8, then release 8, was refused"
  # Through relbody(), relyes()'s caller as a card reads its issue: the body changed since the yes by an approval line.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'i=$(ghissue 8 | jq -c ".body += \"\nVisible change approved: x\"") && : > "$RELBODIES/8.rev" && : > "$STUB/repo-used" || exit 8
    relbody 8 "$i" | jq -r .body; rm -f "$RELBODIES/8.rev"
    relbody 8 "$i" | jq -r .body
    echo "calls: $(grep -c api "$STUB/repo-used")"'
  [ "$(grep -cx 'body of 8' "$T/$CASE/run.out")" = 2 ] && grep -qx 'calls: 0' "$T/$CASE/run.out" && ! grep -q '^Visible change approved' "$T/$CASE/run.out" \
    || fail "relbody 8, its body changed by an approval line, with an empty, then no, kept place asked GitHub for the history, or added the line (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A timeout left #6 and #7 marked as judged, so the pick refused the new first issue, #8.
t_h34ordertimeout() {
  local ctl
  h34rel
  printf '%s\n' 'cat > /dev/null' "$ctl order 8 6 7 > /dev/null || exit 1" 'exit 124' > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $2"; }
    asking=1 urgent= red= building=0 cap=2 left=-1 pct= running=0 serve=1 pusher= started=0 ctl=$(ctl) issues=$(asked)
    waits= picked=; turnpick; wait'
  unset CONVEYOR_OVERLAP_CMD
  grep -q 'same-file check of #6, #7 failed.*picked without it' "$T/$CASE/run.out" && grep -qx 'started 8' "$T/$CASE/run.out" \
    || fail "control order 8 6 7 during a timed-out check of #6 and #7 did not start #8: $(cat "$T/$CASE/run.out")"
}

# Review follow-up of h34ovlsame. Bug it catches: while the same-file check judged #6 and #7 for two free slots
# (#4's card on the belt), `control hold 8`, `control release 8` with the same text (so ovlrel() keeps the picks), then
# `control order 8 6 7` put #8 first; the pick read the new order and started #8, which the check never judged, as
# pickjudged() (lib/pick.sh) stopped a pick only when a judged issue was held. The check's own command runs the three
# through the real `conveyor.sh control`, so they land at that point. Now the turn waits.
t_h34ordermoved() {
  local ctl
  h34rel
  cardrecline c1-4 4 picked 2026-11-01T00:00:00Z
  # shellcheck disable=SC2016 # $STUB expanded by the check's command; the order's paths are this case's, expanded here
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/judged"' \
    "$ctl hold 8 > /dev/null && CONVEYOR_NOW=1764470700 $ctl release 8 > /dev/null && $ctl order 8 6 7 > /dev/null || exit 1" 'echo NONE' > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $2"; }
    asking=1 urgent= red= building=1 cap=3 left=-1 pct= running=0 serve=1 pusher= started=0 ctl=$(ctl) issues=$(asked)
    waits= picked=; turnpick; echo "turnpick $? waits=$waits"; wait'
  unset CONVEYOR_OVERLAP_CMD
  [ "$(cat "$STUB/judged" 2>/dev/null)" = '#6 #7 ' ] && [ "$(jq -c .order "$ST/control.json")" = '[8,6,7]' ] && h34same \
    && grep -qx 'turnpick 1 waits=1' "$T/$CASE/run.out" && ! grep -q '^started' "$T/$CASE/run.out" \
    || fail "#6 and #7 judged, then control hold 8, release 8 with the same text and order 8 6 7 during the check: the turn did not wait, or started a card (exit $RC, judged '$(cat "$STUB/judged" 2>/dev/null)', order $(jq -c .order "$ST/control.json" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hc3617db20673. Bug it catches: decide on a landed no-issue card whose entry was trimmed read
# cardall() once in carddecideno() and again in tcfixed() inside carddecideon(). It now refuses with the same message
# while reading cardall() once.
t_h34decidetrimmed() {
  local c=c20261101T000000-r-0 out rc
  setup '[]'
  cardrecline "$c" 0 picked 2026-11-01T00:00:00Z
  cardrecline "$c" 0 landed 2026-11-01T00:01:00Z
  out=$(loop decide "$c" 'Use the left panel' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"card $c has landed;"* ]] \
    || fail "decide $c on a landed no-issue card with no entry did not refuse it as landed (exit $rc): $out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/testcardact.sh" || exit 1
    f=$T/$CASE/cardall.n; : > "$f"; orig=$(declare -f cardall); eval "${orig/cardall ()/orig_cardall ()}"
    cardall() { echo x >> "$f"; orig_cardall "$@"; }
    out=$(carddecideno "'"$c"'" "Use the left panel" 2>&1); rc=$?
    printf "rc=%s n=%s out=%s\n" "$rc" "$(wc -l < "$f" | tr -d " ")" "$out"'
  [ "$RC" = 0 ] && grep -q "^rc=2 n=1 out=.*card $c has landed;" "$T/$CASE/run.out" \
    || fail "carddecideno on trimmed landed card $c did not read cardall() once (exit $RC): $(cat "$T/$CASE/run.out")"
}
