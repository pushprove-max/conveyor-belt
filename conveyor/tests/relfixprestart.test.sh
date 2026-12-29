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

# Issue 4517 (F1, E1). Bug it catches: relfixlist() dropped a pre-start split fix (#30) on the first look when one part
# landed after .since under a new land-branch card ID (p1l in TACARDS) and the other was shut after retry under a new
# card ID (p2r in picked entry/TACARDS), with umbrella closed at split and no previous fixes entry, so relfixes()
# restarted on another landed fix (#31).
t_relfixsplitprestartshut() {
  local go one two
  setup "$(jq -cs . \
    <(issue 30 2026-11-19T08:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 31 2026-11-19T09:10:00Z P1 | jq -c '.body = "Other fix.\n\nRelease fix: 1.1.0" | .state = "CLOSED"'))"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'other fix' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  mkdir -p "$ST/testactions" && jq -n '{cards: [
    {id: "p1", card: "p1l", was: ["p1"], file: null, label: "part 1", labels: [], parent: 30, title: "part 1", body: "Part 1.", time: "2026-11-19T08:02:00Z", held: false},
    {id: "p2", card: "p2r", was: ["p2"], file: null, label: "part 2", labels: [], parent: 30, title: "part 2", body: "Part 2.", time: "2026-11-19T08:02:00Z", held: false}]}' > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "p1l", issue: 0, step: "landed", time: "2026-11-19T09:30:00Z", sha: $one, product: false},
     {card: "p2r", issue: 0, step: "picked", entry: "p2", time: "2026-11-19T09:20:00Z"},
     {card: "p2r", issue: 0, step: "closed", time: "2026-11-19T09:31:00Z"},
     {card: "c31", issue: 31, step: "landed", time: "2026-11-19T09:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun .
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}, {issue: 31, state: "landed"}]' "$RUN" > /dev/null \
    || fail "pre-existing split with one part shut was dropped or restarted on #31 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 4517 (E5). Bug it catches: relkept() dropped a pre-start released split fix (#30) when its live body lost
# `Release fix: 1.1.0` before the first look and only its parts had post-.since records (p1l landed via TACARDS, p2r
# shut via picked entry), letting another landed fix (#31) restart the release. Pre-start split #32 (all parts landed
# before .since) must not be asked of GitHub.
t_relkeptsplitprestart() {
  local go one two three
  setup "$(jq -cs . \
    <(issue 30 2026-11-19T08:00:00Z P1 | jq -c '.body = "Fix it." | .state = "CLOSED"') \
    <(issue 31 2026-11-19T09:10:00Z P1 | jq -c '.body = "Other fix.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 32 2026-11-19T07:00:00Z P1 | jq -c '.body = "Old split." | .state = "CLOSED"'))"
  rlyes 30 $'Fix it.\n\nRelease fix: 1.1.0'
  rlyes 32 $'Old split.\n\nRelease fix: 1.1.0'
  jq -c '.released |= with_entries(.value.at = "2026-11-19T08:00:00Z")' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'other fix' && two=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'old part' && three=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  mkdir -p "$ST/testactions" && jq -n '{cards: [
    {id: "p1", card: "p1l", was: ["p1"], file: null, label: "part 1", labels: [], parent: 30, title: "part 1", body: "Part 1.", time: "2026-11-19T08:02:00Z", held: false},
    {id: "p2", card: "p2r", was: ["p2"], file: null, label: "part 2", labels: [], parent: 30, title: "part 2", body: "Part 2.", time: "2026-11-19T08:02:00Z", held: false}]}' > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  jq -cn --arg one "$one" --arg two "$two" --arg three "$three" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "p1l", issue: 0, step: "landed", time: "2026-11-19T09:30:00Z", sha: $one, product: false},
     {card: "p2r", issue: 0, step: "picked", entry: "p2", time: "2026-11-19T09:20:00Z"},
     {card: "p2r", issue: 0, step: "closed", time: "2026-11-19T09:31:00Z"},
     {card: "c31", issue: 31, step: "landed", time: "2026-11-19T09:40:00Z", sha: $two, product: false},
     {card: "c32", issue: 32, step: "picked", time: "2026-11-19T07:01:00Z"},
     {card: "c32", issue: 32, step: "split", result: "split", time: "2026-11-19T07:02:00Z", split: {verdict: "split", cards: ["o1"], filed: []}},
     {card: "c32", issue: 32, step: "closed", time: "2026-11-19T07:03:00Z"},
     {card: "o1", issue: 0, step: "landed", time: "2026-11-19T07:10:00Z", sha: $three, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun .
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && [ "$(sed 's/.*issues\///' "$STUB/issue-asked" 2>/dev/null | sort -u | tr '\n' ' ')" = '30 ' ] \
    && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}, {issue: 31, state: "landed"}]' "$RUN" > /dev/null \
    || fail "relkept dropped pre-start split #30 without Release fix line, asked #32 ($(sed 's/.*issues\///' "$STUB/issue-asked" 2>/dev/null | sort -u | tr '\n' ' ')), or restarted on #31 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 4517 (E7). Invariant: relfixes() must see a local fix card filed via `card --release` while relkept() waits
# on GitHub, so an unpicked card in TACARDS holds the restart instead of restarting on the stale pre-relkept() snapshot.
t_relkeptnewcard() {
  local go one nid
  setup "[$(issue 30 2026-11-19T09:10:00Z P1 | jq -c '.body = "Fix it." | .state = "CLOSED"')]"
  rlyes 30 $'Fix it.\n\nRelease fix: 1.1.0'
  jq -c '.rules.releaseissues = false | .released["30"].at = "2026-11-19T09:10:00Z"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control fixture could not be made"
  git -C "$R" commit -q --allow-empty -m 'fix 30' && one=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commit could not be made"
  jq -cn --arg one "$one" '{card: "c30", issue: 30, step: "landed", time: "2026-11-19T09:30:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $one, reason: "", product: false}' >> "$ST/cards.jsonl"
  rlrun .
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }
    eval "real_$(declare -f relissue)"
    relissue() {
      if [ "$1" = 30 ] && [ ! -e "$STUB/filed" ]; then
        touch "$STUB/filed"
        command bash "$HERE/conveyor.sh" card --release 1.1.0 "New fix" "Fix body." > "$STUB/card.out" 2>&1 || return 1
      fi
      real_relissue "$@"
    }
    cd "$R" && relfixes'
  fx_in "$go"
  nid=$(jq -r '.cards[0].id // empty' "$ST/testactions/cards.json" 2>/dev/null)
  [ "$RC" = 0 ] && [ -n "$nid" ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg id "$nid" '.restarted == null and .fixes == [{issue: 30, state: "landed"}, {issue: null, card: $id, ids: [$id], state: "open"}]' "$RUN" > /dev/null \
    || fail "relfixes restarted or missed fix card filed during relkept() (exit $RC, id '$nid'): $(cat "$RUN" "$STUB/card.out" "$ST/testactions/cards.json" "$T/$CASE/run.out" "$STUB/release-run" 2>/dev/null)"
}

# Issue 4517 (E4). Bug it catches: splitlanded() required landed records under the original split card IDs (p1, p2)
# instead of the expanded slice card IDs from SPLITIDS (p1l via TACARDS, p2l via picked entry), so a pre-start split
# fix whose parts both landed under new card IDs after .since stayed closed and blocked the release from restarting.
t_relfixsplitnewids() {
  local go one two
  setup "[$(issue 30 2026-11-19T08:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) || fail "the commits could not be made"
  mkdir -p "$ST/testactions" && jq -n '{cards: [
    {id: "p1", card: "p1l", was: ["p1"], file: null, label: "part 1", labels: [], parent: 30, title: "part 1", body: "Part 1.", time: "2026-11-19T08:02:00Z", held: false}]}' > "$ST/testactions/cards.json" || fail "the fixture could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "p1l", issue: 0, step: "landed", time: "2026-11-19T09:30:00Z", sha: $one, product: false},
     {card: "p2l", issue: 0, step: "picked", entry: "p2", time: "2026-11-19T09:20:00Z"},
     {card: "p2l", issue: 0, step: "landed", time: "2026-11-19T09:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun .
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg two "$two" '.restarted == null and .fixes == [{issue: 30, ids: ["p1l", "p2l"], state: "landed"}] and .held.missing == [$two]' "$RUN" > /dev/null \
    || fail "pre-existing split whose parts landed under new card IDs did not promote or wait for part 2 commit (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  git -C "$R" push -q origin main || fail "main could not be pushed"
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    && jq -e '.restarted != null and .fixes == [{issue: 30, ids: ["p1l", "p2l"], state: "landed"}]' "$RUN" > /dev/null \
    || fail "release-prep did not start after both new-ID parts reached origin (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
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

# Self-heals (fulltest.sh:775). Bug it catches: splitlanded() required the original slice card id on the landed line,
# so an unpicked split part landed via land-branch (whose picked line records the slice id in .entry) left the fix
# closed instead of promoting it to landed; also verifies a retried land-branch slice (by .entry in retried.jsonl) stays closed.
t_relfixsplitlandbranch() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "clb", issue: 0, step: "picked", time: "2026-11-19T11:20:00Z", branch: "p1", entry: "p1"},
     {card: "clb", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg two "$two" '.restarted == null and .fixes == [{issue: 30, ids: ["clb", "p2"], state: "landed"}] and .held.missing == [$two]' "$RUN" > /dev/null \
    || fail "land-branch split part did not promote #30 and wait for part 2 push (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  git -C "$R" push -q origin main || fail "main could not be pushed"
  fx_in "$go"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/release-run" 2>/dev/null)" = 'release-run prep 1.1.0' ] \
    || fail "release-prep did not start after both parts pushed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  # A retried land-branch slice (entry: "p1" in retried.jsonl) must not promote #30.
  rm -f "$STUB/release-run"
  jq -cn 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "clb0", issue: 0, step: "picked", time: "2026-11-19T11:10:00Z", branch: "p1", entry: "p1"},
     {card: "clb0", issue: 0, step: "blocked", time: "2026-11-19T11:12:00Z", retriedAt: "2026-11-19T11:15:00Z"}) | line' > "$ST/retried.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}] | .restarted = null'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "retried land-branch slice part promoted #30 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Self-heals (fulltest.sh:774). Bug it catches: a shut GitHub split part followed by a land-branch landing (which leaves
# the shut card in cards.jsonl rather than retried.jsonl) still counted as landed and restarted; also checks a landed
# line with an empty sha keeps the split fix closed.
t_relfixsplitfiledshut() {
  local go one two
  setup "[$(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')]"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: [], filed: [31, 32]}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "c1-31", issue: 31, step: "picked", time: "2026-11-19T11:05:00Z"},
     {card: "c1-31", issue: 31, step: "blocked", time: "2026-11-19T11:10:00Z"},
     {card: "c1-31", issue: 31, step: "closed", time: "2026-11-19T11:12:00Z", reason: "shut by the owner"},
     {card: "c2-31", issue: 31, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "c1-32", issue: 32, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "shut GitHub split part landed via land-branch still promoted #30 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  # A landed line without a sha before a second landing with a sha must also keep #30 closed.
  jq -c 'if .card == "c1-31" and .step == "closed" then .step = "landed" | .sha = "" | .reason = "" else . end' "$ST/cards.jsonl" > "$ST/cards.new" \
    && mv -f "$ST/cards.new" "$ST/cards.jsonl" || fail "could not rewrite cards.jsonl"
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] && jq -e '.restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "split part with empty-sha landed line still promoted #30 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Self-heals (fulltest.sh:880, relfix.sh:142). Bug it catches: relkept() returned a deleted issue's saved body with no
# marker, so relfixes() treated it as live and promoted the split fix to landed even though the live body was gone.
t_relfixsplitdeleted() {
  local go one two
  setup '[]'
  rlyes 30 $'Fix it.\n\nRelease fix: 1.1.0'
  echo 30 > "$STUB/deleted"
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
    || fail "deleted split fix issue promoted #30 using saved body (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# Self-heals (fulltest.sh:852, 724, 931). Bug it catches: stopping a release wait while a split fix was waiting for a
# push (held.reason == "commit") left the split fix marked landed and held set, and the next relfixes() look hit
# done) return 0 ;; before demoting it to closed.
t_relfixsplitstoppush() {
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
    || fail "first look did not record commit hold for #30 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  loop release-run stop 1.1.0 > /dev/null || fail "release-run stop failed"
  jq -e '.waitStopped != null and .held == null and .restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "release-run stop left split fix #30 landed or held set: $(cat "$RUN")"
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.waitStopped != null and .held == null and .restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "next look after release-run stop did not keep #30 closed (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  # Also verify relfixes() heals an already-stopped record left with held.reason == "commit" and a landed split fix.
  jq -c --arg one "$one" --arg two "$two" '.fixes = [{issue: 30, ids: ["p1", "p2"], state: "landed"}] | .held = {reason: "commit", head: $one, missing: [$two], looks: 1} | .fixesRead = 1' "$RUN" > "$RUN.new" \
    && mv -f "$RUN.new" "$RUN" || fail "could not write stopped commit-held record"
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.waitStopped != null and .held == null and .restarted == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "relfixes did not demote commit-held split fix on already-stopped record (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
}

# E1 (c20261229T203804). Bug it catches: relstopwaiting() and relfixgo() applied a release-wide held.reason == "commit"
# check to every landed split fix, closing fully pushed split fix #30 when only a separate fix's commit was missing.
t_relfixsplitstopother() {
  local go one two three four
  setup "$(jq -cs . \
    <(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Split 30.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 35 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix 35.\n\nRelease fix: 1.1.0" | .state = "CLOSED"'))"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main \
    && git -C "$R" commit -q --allow-empty -m 'fix 35' && three=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 31-2' && four=$(git -C "$R" rev-parse HEAD) || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" --arg three "$three" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false},
     {card: "c35", issue: 35, step: "landed", time: "2026-11-19T11:45:00Z", sha: $three, product: false}) | line' >> "$ST/cards.jsonl"
  rlrun '.fixes = [{issue: 30, state: "open"}, {issue: 35, state: "open"}]'
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }; cd "$R" && relfixes'
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e --arg three "$three" '.restarted == null and .fixes == [{issue: 30, ids: ["p1", "p2"], state: "landed"}, {issue: 35, state: "landed"}] and .held.missing == [$three]' "$RUN" > /dev/null \
    || fail "first look did not record only #35 missing commit (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  loop release-run stop 1.1.0 > /dev/null || fail "release-run stop failed"
  jq -e '.waitStopped != null and .held == null and .restarted == null and .fixes == [{issue: 30, ids: ["p1", "p2"], state: "landed"}, {issue: 35, state: "landed"}]' "$RUN" > /dev/null \
    || fail "release-run stop closed fully pushed split fix #30 when only #35 was unpushed: $(cat "$RUN")"
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.waitStopped != null and .held == null and .fixes == [{issue: 30, ids: ["p1", "p2"], state: "landed"}, {issue: 35, state: "landed"}]' "$RUN" > /dev/null \
    || fail "next look after stop changed pushed split fix #30 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  # Already-stopped record with pushed #30, unpushed #31 and unpushed #35: only #31 is demoted to closed.
  jq -c --argjson i31 "$(issue 31 2026-11-19T11:00:00Z P1 | jq -c '.body = "Split 31.\n\nRelease fix: 1.1.0" | .state = "CLOSED"')" '. + [$i31]' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv -f "$STUB/issues.new" "$STUB/issues.json" || fail "could not add #31 to issues.json"
  jq -cn --arg one "$one" --arg four "$four" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c31", issue: 31, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c31", issue: 31, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["q1", "q2"], filed: []}},
     {card: "c31", issue: 31, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "q1", issue: 0, step: "landed", time: "2026-11-19T11:31:00Z", sha: $one, product: false},
     {card: "q2", issue: 0, step: "landed", time: "2026-11-19T11:41:00Z", sha: $four, product: false}) | line' >> "$ST/cards.jsonl"
  jq -c --arg two "$two" --arg three "$three" --arg four "$four" \
    '.fixes = [{issue: 30, ids: ["p1", "p2"], state: "landed"}, {issue: 31, ids: ["q1", "q2"], state: "landed"}, {issue: 35, state: "landed"}]
     | .held = {reason: "commit", head: $two, missing: [$three, $four], looks: 1} | .fixesRead = 1' "$RUN" > "$RUN.new" \
    && mv -f "$RUN.new" "$RUN" || fail "could not write stopped commit-held record"
  fx_in "$go"
  [ "$RC" = 0 ] && [ ! -e "$STUB/release-run" ] \
    && jq -e '.waitStopped != null and .held == null and .fixes == [{issue: 30, ids: ["p1", "p2"], state: "landed"}, {issue: 31, state: "closed"}, {issue: 35, state: "landed"}]' "$RUN" > /dev/null \
    || fail "relfixes demoted pushed #30 or failed to demote unpushed #31 (exit $RC): $(cat "$RUN" "$T/$CASE/run.out")"
  # Unread remote head (.held.head == null) cannot prove #30 is pushed, so stop closes #30.
  jq -c '.waitStopped = null | .fixes = [{issue: 30, ids: ["p1", "p2"], state: "landed"}] | .held = {reason: "commit", head: null, missing: [], looks: 1}' "$RUN" > "$RUN.new" \
    && mv -f "$RUN.new" "$RUN" || fail "could not write unread-head record"
  loop release-run stop 1.1.0 > /dev/null || fail "release-run stop failed for unread head"
  jq -e '.waitStopped != null and .held == null and .fixes == [{issue: 30, state: "closed"}]' "$RUN" > /dev/null \
    || fail "release-run stop kept #30 landed when held.head was null: $(cat "$RUN")"
}

# Self-heals (fulltest.sh:817, E3). Bug it catches: classifying split landings in relfixentries() must keep
# TACARDS.filed #30 excluded, keep rejected pre-start #31 closed (its parts landed after .since, so splitafter() keeps
# it per #4517 F1), keep listed rejected pre-start #34 closed (.split.keep true), and promote eligible pre-start split
# #35, with no duplicate filter in relfixsplit() or another function called by relfixes() (shadowing relfixentries()
# proves both additions and drops flow through it alone).
t_relfixsplitelig() {
  local go one two
  setup "$(jq -cs . \
    <(issue 30 2026-11-19T11:00:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 31 2026-11-19T08:00:00Z P1 | jq -c '.body = "Old split.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 34 2026-11-19T08:00:00Z P1 | jq -c '.body = "Listed split.\n\nRelease fix: 1.1.0" | .state = "CLOSED"') \
    <(issue 35 2026-11-19T08:00:00Z P1 | jq -c '.body = "Good split.\n\nRelease fix: 1.1.0" | .state = "CLOSED"'))"
  mkdir -p "$ST/testactions" \
    && jq -n '{cards: [{id: "ct30", filed: 30, title: "Filed card", body: "Local card", time: "2026-11-19T10:50:00Z", card: "ct30"}]}' > "$ST/testactions/cards.json" \
    || fail "could not write TACARDS"
  git -C "$R" commit -q --allow-empty -m 'part 1' && one=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit -q --allow-empty -m 'part 2' && two=$(git -C "$R" rev-parse HEAD) && git -C "$R" push -q origin main || fail "the commits could not be made"
  jq -cn --arg one "$one" --arg two "$two" 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c30", issue: 30, step: "picked", time: "2026-11-19T11:01:00Z"},
     {card: "c30", issue: 30, step: "split", result: "split", time: "2026-11-19T11:02:00Z", split: {verdict: "split", cards: ["p1", "p2"], filed: []}},
     {card: "c30", issue: 30, step: "closed", time: "2026-11-19T11:03:00Z"},
     {card: "p1", issue: 0, step: "landed", time: "2026-11-19T11:30:00Z", sha: $one, product: false},
     {card: "p2", issue: 0, step: "landed", time: "2026-11-19T11:40:00Z", sha: $two, product: false},
     {card: "c31", issue: 31, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c31", issue: 31, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: [], filed: [32, 33]}},
     {card: "c31", issue: 31, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "c2-32", issue: 32, step: "landed", time: "2026-11-19T09:30:00Z", sha: $one, product: false},
     {card: "c1-33", issue: 33, step: "landed", time: "2026-11-19T09:40:00Z", sha: $two, product: false},
     {card: "c34", issue: 34, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c34", issue: 34, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: [], filed: [38, 39]}},
     {card: "c34", issue: 34, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "c2-38", issue: 38, step: "landed", time: "2026-11-19T09:30:00Z", sha: $one, product: false},
     {card: "c1-39", issue: 39, step: "landed", time: "2026-11-19T09:40:00Z", sha: $two, product: false},
     {card: "c35", issue: 35, step: "picked", time: "2026-11-19T08:01:00Z"},
     {card: "c35", issue: 35, step: "split", result: "split", time: "2026-11-19T08:02:00Z", split: {verdict: "split", cards: [], filed: [36, 37]}},
     {card: "c35", issue: 35, step: "closed", time: "2026-11-19T08:03:00Z"},
     {card: "c1-36", issue: 36, step: "landed", time: "2026-11-19T09:30:00Z", sha: $one, product: false},
     {card: "c1-37", issue: 37, step: "landed", time: "2026-11-19T09:40:00Z", sha: $two, product: false}) | line' >> "$ST/cards.jsonl"
  jq -cn 'def line: {tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .;
    ({card: "c1-32", issue: 32, step: "picked", time: "2026-11-19T08:05:00Z"},
     {card: "c1-32", issue: 32, step: "blocked", time: "2026-11-19T08:10:00Z", retriedAt: "2026-11-19T08:15:00Z"},
     {card: "c1-38", issue: 38, step: "picked", time: "2026-11-19T08:05:00Z"},
     {card: "c1-38", issue: 38, step: "blocked", time: "2026-11-19T08:10:00Z", retriedAt: "2026-11-19T08:15:00Z"}) | line' > "$ST/retried.jsonl"
  rlrun '.fixes = [{issue: 34, state: "open"}]'
  # Run the proof input, then shadow relfixentries() in RELFIXJQ so any duplicate filter (before relfixentries(), in
  # relfixsplit(), or in another function called by relfixes()) fails behaviorally by adding #34/#35 when empty, or by
  # dropping #30/#99 when the allow-through probe requires #30/#31/#34/#35 in its input/live list and #30 in TACARDS.
  go='IDLE=60; bash() { if [ "${2:-}" = release-run ]; then printf "%s\n" "${*:2}" >> "$STUB/release-run"; return 0; fi; command bash "$@"; }
    seed=$(cat "$RUN") && basejq=$RELFIXJQ && cd "$R" || exit 1
    relfixes || { echo "proof run failed" >&2; exit 1; }
    [ ! -e "$STUB/release-run" ] && jq -e ".restarted == null and .fixes == [{issue: 31, state: \"closed\"}, {issue: 34, state: \"closed\"}, {issue: 35, ids: [\"c1-36\", \"c1-37\"], state: \"landed\"}]" "$RUN" > /dev/null \
      || { echo "proof run eligibility mismatch: $(cat "$RUN")" >&2; exit 1; }
    RELFIXJQ=$basejq" def relfixentries(\$v; \$s; \$n; \$c; \$t; \$p; \$live; \$off; sp): [];"
    printf "%s\n" "$seed" > "$RUN" && relfixes || { echo "empty-filter probe failed" >&2; exit 1; }
    [ ! -e "$STUB/release-run" ] && jq -e ".restarted == null and .fixes == []" "$RUN" > /dev/null \
      || { echo "duplicate filter added entries when relfixentries returned []: $(cat "$RUN")" >&2; exit 1; }
    RELFIXJQ=$basejq" def relfixentries(\$v; \$s; \$n; \$c; \$t; \$p; \$live; \$off; sp): . as \$in | relfixre(\$v) as \$re | (\$t | map(.filed | numbers)) as \$filed | (if all([30, 31, 34, 35][]; . as \$i | any(\$in[]; .number == \$i and .state == \"CLOSED\" and ((.body // \"\") | test(\$re))) and (\$i | IN(\$live[]))) and (30 | IN(\$filed[])) then [{issue: 30, state: \"landed\", split: {ids: [\"p1\", \"p2\"], time: \"2026-11-19T11:02:00Z\", filed: [], cards: [\"p1\", \"p2\"], keep: false}}] else [] end) + [{issue: 99, state: \"landed\", split: {ids: [\"p1\", \"p2\"], time: \"2026-11-19T11:02:00Z\", filed: [], cards: [\"p1\", \"p2\"], keep: false}}];"
    printf "%s\n" "$seed" > "$RUN" && relfixes || { echo "allow-through probe failed" >&2; exit 1; }
    jq -e ".fixes == [{issue: 30, ids: [\"p1\", \"p2\"], state: \"landed\"}, {issue: 99, ids: [\"p1\", \"p2\"], state: \"landed\"}]" "$RUN" > /dev/null \
      || { echo "duplicate filter altered relfixentries input or dropped its output: $(cat "$RUN")" >&2; exit 1; }'
  fx_in "$go"
  [ "$RC" = 0 ] || fail "relfixes split eligibility or single-filter check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
