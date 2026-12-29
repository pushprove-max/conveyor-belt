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

# Issue 4509. Bug it catches: a fix issue that Conveyor split read as closed with no landed card, as only its parts have
# landed lines, so the release waited for the owner. With both parts landing on their first attempts, the look waits for
# the commit of part 2 on the remote and only then starts release-prep.
t_relfixsplit() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg two "$two" '.restarted == null and .fixes == [{issue: 30, ids: ["p1", "p2"], state: "landed"}] and .held.missing == [$two]' "$RUN" > /dev/null \
    || fail "the look did not wait for the commit of part 2 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  git -C "$R" push -q origin main || fail "main could not be pushed"
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    || fail "release-prep did not start with both parts on the remote (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (D2). Bug it catches: a split fix issue with one part shut must stay closed and start no run.
t_relfixsplitshut() {
  local go one
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commit could not be made"
  jq -cn --arg one "$one" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "closed", time: "2026-11-19T11:31:00Z"}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "with a part shut, #30 is not closed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (E1). Bug it catches: a split fix created and split before .since whose last part landed after .since was
# dropped on the first look because the umbrella card closed before .since and run.json.fixes had no entry for it.
t_relfixsplitprestart() {
  local go one two
  setup "[$(issue 30 2026-11-19T08:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T08:10:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T09:30:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun .
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '.restarted != null and .fixes == [{issue: 30, ids: ["p1", "p2"], state: "landed"}]' "$RUN" > /dev/null \
    || fail "pre-existing split whose last part landed after .since did not land and restart (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (E1). Bug it catches: a split whose parts all landed before .since was promoted to landed once GitHub
# closed the umbrella after an earlier look recorded it open.
t_relfixsplitallbefore() {
  local go one two
  setup "[$(issue 30 2026-11-19T08:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T08:10:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T08:20:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "split whose parts all landed before .since was promoted to landed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (E2). Bug it catches: a retried GitHub split part kept the part's issue number on its new landed card, so
# the look accepted it and restarted instead of leaving the umbrella closed.
t_relfixsplitretry() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: [], filed: [31, 32]}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "c2-31", issue: 31, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "c1-32", issue: 32, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  jq -cn 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c1-31", issue: 31, step: "picked", time: "2026-11-19T11:05:00Z"},
     {card: "c1-31", issue: 31, step: "blocked", time: "2026-11-19T11:10:00Z", retriedAt: "2026-11-19T11:15:00Z"}) | line' > "$ST/retried.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "retried GitHub split part promoted #30 to landed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (E3). Bug it catches: removing `Release fix:` from a released split fix issue's live body after its parts
# landed still promoted it to landed because relkept() recovered it and relfixtexts() restored the approved body.
t_relfixsplitnolabel() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it." | .state = "CLOSED"')]"
  rlyes 30 $'Fix it.\n\nRelease fix: 1.1.0'
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "split fix whose Release fix line was removed promoted #30 to landed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (E4). Bug it catches: a stopped release wait still recorded a split fix as landed when its parts landed
# after release-run stop, both before the look read run.json and when stop raced between the read and relfixgo()'s lock.
t_relfixsplitstop() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.waitStopped = "2026-11-19T11:20:00Z" | .fixes = [{issue: 30, state: "open"}] | .fixesRead = 1'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "stopped release wait promoted #30 to landed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Issue 4509 (E4 race). Invariant: once release-run stop writes waitStopped, a concurrent relfixes look that already read
# waitStopped: null must write the split fix as closed, leave held null, and never restart.
t_relfixsplitstoprace() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }
    eval "real_$(declare -f relfixgo)"
    relfixgo() { command bash "$HERE/conveyor.sh" release-run stop 1.1.0 > /dev/null || return 1; declare -F relrunjq > /dev/null || . "$HERE/lib/relrun.sh" || return 1; real_relfixgo "$@"; }
    cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.waitStopped != null and .restarted == null and .held == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "release-run stop racing relfixgo still promoted #30 or set held/restarted (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}
