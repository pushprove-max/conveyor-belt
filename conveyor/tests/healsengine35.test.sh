#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# open slices a failed create left on GitHub (splitlost(), lib/splithelpers.sh, through ghissues()) and the reasons of a card's
# test list (listcmd(), lib/cardlist.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# Bug it catches: the issue list GitHub gives stops at its --limit, so a read that does not ask again past a full page
# misses each issue after it. 1,000 open issues come first, and #1001, slice 1 of card c1's split of #7, is the
# 1,001st: splitlost() (through ghissues(), the paging read) must name it, so splitfile() withdraws it.
t_h35lostpage() {
  setup '[]'
  jq -nc '[range(1; 1001) | {number: ., title: "issue \(.)", body: "", labels: []}]
    + [{number: 1001, title: "slice", labels: [], body: "Follow-up of #7: slice 1 of 2. Conveyor card c1 split #7 under the rule Split large issues."}]' \
    > "$STUB/issues.json" || fail "the open issues could not be written"
  fx_in 'splitlost c1 7 1'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 1001 ] \
    || fail "splitlost c1 7 1, with the slice after 1,000 open issues, did not name #1001 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Cards cA and cB of #7 started filings of their grown changes and stopped. cA planned two slices (a.sh, then b.sh);
# cB's plan has a file that is no string. Open #201 is cA's slice 2 of 2 and #202 cB's slice 1 of 1, neither with a
# file heading. Bug it catches: a plan reader (growplan, GROWPLAN, the one shared by growopen(), growgone() and
# growleft()) that takes a plan of another shape gives #202 the file 1; growopen() must give #201 b.sh, its place in
# cA's plan, and #202 no files.
t_h35plan() {
  setup '[]'
  jq -cn '{card: "cA", step: "start", time: "2026-11-01T00:00:01Z", replaces: [], slices: [{files: ["a.sh"]}, {files: ["b.sh"]}]},
    {card: "cB", step: "start", time: "2026-11-02T00:00:01Z", replaces: [], slices: [{files: [1]}]}
    | {issue: 7, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .' >> "$ST/cards.jsonl" || fail "the lines of #7 could not be written"
  jq -nc '[{number: 201, c: "cA", p: "2 of 2"}, {number: 202, c: "cB", p: "1 of 1"}] | map({number, title: "slice", labels: [],
    body: "Follow-up of #7: slice \(.p). Conveyor card \(.c) moved this part out of its change for #7, which grew."})' > "$STUB/issues.json" \
    || fail "the open issues could not be written"
  fx_in 'growopen 7 | jq -c "map({n, files})"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[{"n":201,"files":["b.sh"]},{"n":202,"files":[]}]' ] \
    || fail "growopen 7 did not give #201 b.sh from cA's plan and #202 no files from cB's plan of another shape (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A saved pass dropped an explicit link to a reader. Unlinked readers still belong on neither list.
t_h35readfrom() {
  setup '[]'
  local w=$T/$CASE/cards/c7
  echo linked > "$R/linked.test.sh"
  echo v > "$R/v.test.sh"
  echo a > "$R/a.txt"
  cachelistsetup linked.test.sh v.test.sh a.txt
  echo '{"a.txt":["linked.test.sh"]}' > "$w/.conveyor/test-links.json"
  echo A > "$w/a.txt"; git -C "$w" add -A || fail "the change could not be staged"
  LASTPASS=$'linked.test.sh\ta.txt\nv.test.sh\ta.txt' \
    cachelistrun 'JQRAN["$RAN:linkslive.jq"]=$(<"$CODE/jq/linkslive.jq") &&
      testsel "$wt" narrow > "$wt.push" && listcmd "$wt" > /dev/null'
  [ "$(tail -n +2 "$w.push")" = linked.test.sh ] || fail "narrow selection should select only the linked reader: $(cat "$w.push")"
  jq -e '.files == 1 and (.reasons | keys) == ["linked.test.sh"]' "$w.testlist" >/dev/null \
    || fail "card should select only the linked reader: $(cat "$w.testlist")"
}

# Self-heals entry h2bee3f28b4ad. Bug it catches: ghissues() (lib/splithelpers.sh) parsed each live openissues() page twice
# with jq (`jq -e 'arrays'` then `jq length`). One `jq -e 'arrays | length'` call must both validate and count each
# page, and still reject non-array or multi-value output.
t_h35ghissuesonejq() {
  setup "[$(issue 5 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq() { echo x >> "$T/$CASE/jqcalls"; command jq "$@"; }
    out=$(ghissues open number) || exit 1
    echo "ok=$(command jq -c "map(.number)" <<<"$out") calls=$(wc -l < "$T/$CASE/jqcalls")"
    gh() { printf "{}\n"; }; ghissues open number >/dev/null 2>&1 && echo "obj=ok" || echo "obj=fail"
    gh() { printf "[]\n[]\n"; }; ghissues open number >/dev/null 2>&1 && echo "two=ok" || echo "two=fail"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'ok=[5] calls=1\nobj=fail\ntwo=fail' ] \
    || fail "ghissues() did not validate and count a page in one jq call or accept only a single JSON array (exit $RC): $(cat "$T/$CASE/run.out")"
}
