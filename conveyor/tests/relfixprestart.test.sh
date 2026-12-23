#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for issue 3985: pre-start release fixes closed before `.since` (relfixlist(), lib/fulltest.sh;
# rellimit.py:fixlist(); relfixset(), lib/relfix.sh) and pre-start released issues whose body lost
# `Release fix: <version>` (relkept(), lib/relfix.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaselimit.sh"

# Issue 3985 (E1). Bug it catches: relfixlist() dropped a pre-start fix issue (#24) once the owner closed it on GitHub
# with no card record (and a pre-start card c24 closed before .since), because createdAt/time is before .since and
# there is no closed card line after .since, so relfixes() overwrote fixes and restarted without it. #23 and c25 (same
# shapes, not in fixes) must stay excluded.
t_relfixclosedprestart() {
  local go
  setup "$(jq -cs . \
    <(issue 23 2026-11-19T07:00:00Z P1 | jq -c '.body = "Old closed.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 24 2026-11-19T07:00:00Z P1 | jq -c '.body = "Listed then closed.\n\nRelease fix: 1.1.0" | .state = "CLOSED"'))"
  rlcards \
    'c24|old listed card|Fix.\n\nRelease fix: 1.1.0|c24r|2026-11-19T07:10:00Z' \
    'c25|old unlisted card|Fix.\n\nRelease fix: 1.1.0|c25r|2026-11-19T07:11:00Z'
  jq -cn '
    {card: "c24r", issue: 0, step: "closed", time: "2026-11-19T07:15:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
    {card: "c25r", issue: 0, step: "closed", time: "2026-11-19T07:16:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 24, state: "open"}, {issue: null, card: "c24", ids: ["c24", "c24r"], state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.restarted == null and .fixes == [{issue: 24, state: "closed"}, {issue: null, card: "c24", ids: ["c24", "c24r"], state: "closed"}] and .fixesOwn == [24]' "$RUN" > /dev/null \
    || fail "relfixes dropped pre-start closed #24 or c24 from fixes, included #23 or c25, or restarted (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 3985 (E5). Bug it catches: if rellimit.py:fixlist() drops `t.get("id") in prev_cards` or relfix.sh:relfixset()
# stops passing `$prev` to relfixlist(), a listed Tests page card closed before `.since` (c24, closed at 07:15 with
# `.since` 09:00) falls out of both `old` and `now`, turning the release limit off in the snapshot or pick while the
# release still waits. Only c24 is in fixes so no other entry can hold the limit on.
t_relfixlimitprestart() {
  local snap=$T/$CASE/snap.json got
  setup "[$(issue 5 2026-01-01 P1)]"
  rlcards 'c24|old listed card|Fix.\n\nRelease fix: 1.1.0|c24r|2026-11-19T07:10:00Z'
  jq -cn '{card: "c24r", issue: 0, step: "closed", time: "2026-11-19T07:15:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: null, card: "c24", ids: ["c24", "c24r"], state: "closed"}] | .fixesRead = (now | floor)'
  loop snapshot --fresh > "$snap" || fail "snapshot failed"
  [ "$(jq -c '.queue.order | map([.issue, .release])' "$snap")" = '[[5,"1.1.0"]]' ] \
    || fail "snapshot did not keep release 1.1.0 waiting for pre-start closed c24: $(jq -c '.queue.order' "$snap")"
  got=$(RLPRE='IDLE=60; ' rlpick) || exit 1
  [ -z "$got" ] && grep -q 'the release limit is on: release-prep 1.1.0 waits to run again after its fix cards' "$T/$CASE/run.out" \
    || fail "pick did not keep release 1.1.0 waiting for pre-start closed c24 (picked '$got'): $(cat "$T/$CASE/run.out")"
}

# Issue 3985 (E2). Bug it catches: relkept() skipped every issue released before .since whose body no longer had
# `Release fix: 1.1.0`, even when run.json.fixes listed it (#41), a card landed (#42) or closed (#43) after .since, or a
# card was still active (#44) or blocked (#47). Pre-start #45 (landed before .since) and #46 (no card or entry) must
# not be asked of GitHub.
t_relkeptprestart() {
  local n go
  setup "$(for n in 41 42 43 44 45 46 47; do
    issue "$n" 2026-11-19T08:00:00Z P1 | jq -c --arg s "$(case $n in 44|47) echo OPEN;; *) echo CLOSED;; esac)" '.body = "now" | .state = $s'
  done | jq -cs .)"
  for n in 41 42 43 44 45 46 47; do rlyes "$n" $'Fix it.\n\nRelease fix: 1.1.0'; done
  jq -c '.released |= with_entries(.value.at = "2026-11-19T08:00:00Z")' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
  jq -cn '
    {card: "c42", issue: 42, step: "landed", time: "2026-11-19T09:30:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: "", product: false},
    {card: "c43", issue: 43, step: "closed", time: "2026-11-19T09:35:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
    {card: "c44", issue: 44, step: "picked", time: "2026-11-19T08:20:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
    {card: "c45", issue: 45, step: "landed", time: "2026-11-19T08:30:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc", reason: "", product: false},
    {card: "c47", issue: 47, step: "picked", time: "2026-11-19T08:25:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""},
    {card: "c47", issue: 47, step: "blocked", time: "2026-11-19T08:26:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 41, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && [ "$(sed 's/.*issues\///' "$STUB/issue-asked" | sort -u | tr '\n' ' ')" = '41 42 43 44 47 ' ] \
    && jq -e '.fixes == [{issue: 41, state: "closed"}, {issue: 42, state: "landed"}, {issue: 43, state: "closed"}, {issue: 44, state: "open"}, {issue: 47, state: "open"}]' "$RUN" > /dev/null \
    || fail "relfixes/relkept asked wrong pre-start issues ($(sed 's/.*issues\///' "$STUB/issue-asked" 2>/dev/null | sort -u | tr '\n' ' ')) or wrote wrong fixes (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" 2>/dev/null)"
}
