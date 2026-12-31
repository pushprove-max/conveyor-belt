#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of a push's failed file that main, or another fix card, deals with before its own fix card starts
# (issue 4793): redpushdrop() and redprune(), lib/redfix.sh, through the pick (redfix(), pick(), redpick()) and the push
# turn (checkheld()); and the search for the landing that broke it (pushsearch(), lib/pushrun.sh). The fixtures are
# pushtests.test.sh's (redbatch, batchlanding, pushnow, PUSHTURN), in helpers/pushtests.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# The record names no fix card but <card>..., and none was picked beyond those.
onlyfixes() { # [<card>]...
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "picked" and .issue == 0) | .card')" = "$*" ] ||
    fail "expected only the fix cards '$*' (exit $RC): $(st 'select(.step == "picked")') $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}
# The loop's look for a fix card names none, and the pick starts none beyond <card>....
nofix() { # [<card>]...
  fx_in 'cd "$R" && [ -z "$(redfix "")" ] && locked redpick'
  onlyfixes "$@"
}
# origin's main is <commit>: the push ran on it and passed.
pushedto() { # <commit>
  [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$1" ] || fail "the push did not run on $1: $(cat "$T/$CASE/push.out")"
}
# A fix card of one case of lib/cart.test.js, picked before the push failed the whole file: another case name.
earlierfix() {
  redbatch
  jq --arg s "$l1" '.reds += [{sha: $s, card: "cf", cases: [{case: "lib/cart.test.js: total", file: "lib/cart.test.js", by: "c9", files: ["lib/cart.test.js"], last: ""}]}]' \
    "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "earlier entry"
  fx_in 'record cf 0 picked ok'
  [ "$RC" = 0 ] || fail "earlier fix card: $(cat "$T/$CASE/run.out")"
}

# Bug these catch: a push failed on c2, main repaired the test file, and the pick still made a fix card for c2's failure.
t_pushfixedsince() {
  local tip
  redbatch
  echo 'grep -qx bad lib/cart.js' > "$R/lib/cart.test.js"
  batchlanding repair 3
  nofix
  pushnow "$PUSHTURN"
  pushedto "$tip"
}
# The fix card changed only lib/cart.js. No pick comes between: the push's own look must drop the old failure.
t_pushfixlanded() {
  local tip
  earlierfix
  echo good > "$R/lib/cart.js"
  batchlanding cf 0
  pushnow "$PUSHTURN"
  onlyfixes cf
  pushedto "$tip"
}
# An unrelated landing repairs nothing: dropping the failure for any newer commit would leave the file with no fix card.
t_pushfixunchanged() {
  local c
  redbatch
  batchlanding other 3
  pickbatchfix
  fx_in 'cd "$R" && locked redpick'
  onlyfixes "$c"
}
# Bug it catches: the pick dropped the failure while cf ran. cf closed as already done for its own case, main did not
# move, and nothing was left to repair the rest of the file.
t_pushfixinflight() {
  local c
  earlierfix
  nofix cf
  fx_in 'record cf 0 closed ok && [ "$(redfix "")" = '"$l2"' ] && locked redpick'
  c=$(cat "$T/$CASE/run.out"); c=${c%% *}
  [[ $c =~ -0$ ]] || fail "the failure got no fix card once cf closed: $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}
# Bug it catches: the failure that waits for cf was still the pick's first choice. redpick() started nothing for it, so
# no queued issue was picked either while cf ran.
t_pushfixqueue() {
  earlierfix
  jq -s . <(issue 7 2026-11-01T00:00:00Z bug P0) > "$STUB/issues.json"
  fx_in 'cd "$R" && locked pick "" "" "$(cat "$STUB/issues.json")"'
  [ "$(st 'select(.step == "picked" and .issue == 7) | .issue')" = 7 ] ||
    fail "the queued issue was not picked: $(cat "$T/$CASE/run.out")"
  onlyfixes cf
}
# Bug it catches: with each landing pushed as it comes, an unrelated landing had the push run again beside cf.
t_pushfixwaits() {
  local tip
  earlierfix
  loop control rules pushbatch=off >/dev/null || fail "batch rule off"
  batchlanding other 3
  expectfixhold
  grep -q 'fix card cf ' "$T/$CASE/push.out" || fail "the hold does not name cf: $(cat "$T/$CASE/push.out")"
  fx_in 'record cf 0 closed ok'
  pushnow "$STUBPUSH$PUSHTURN"
  [ "$(cat "$STUB/pushcalls")" = "other 3" ] || fail "the push still waits after cf closed: $(cat "$T/$CASE/push.out")"
}
# Bug it catches: cf landed its case of lib/cart.test.js and left another file for the next pick, so its entry no
# longer named lib/cart.test.js and the old push failure got a second fix card. The left file changed in that landing
# too, so the entry then holds no case at all, and a push that ends later on c2 must still find cf's landing.
t_pushfixleft() {
  local tip
  earlierfix
  jq '(.reds[] | select(.card == "cf") | .cases) += [{case: "lib/cart-all.test.js", file: "lib/cart-all.test.js", by: "c9", files: ["lib/cart-all.test.js"], last: "", push: true}]' \
    "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "joined case"
  echo good > "$R/lib/cart.js"
  echo ': changed' >> "$R/lib/cart-all.test.js"
  batchlanding cf 0
  fx_in 'cd "$R" && redpending cf "[{\"name\": \"lib/cart.test.js: total\"}]"'
  [ "$RC" = 0 ] || fail "redpending: $(cat "$T/$CASE/run.out")"
  nofix cf
  fx_in 'cd "$R" && PUSHRED=1 mainredbatch c2 '"$l2"' lib/cart.test.js lib/cart.test.js ""'
  [ "$RC" = 0 ] && jq -e --arg s "$l2" 'any(.reds[]; .sha == $s)' "$ST/mainred.json" >/dev/null ||
    fail "the late failure was not filed: $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
  nofix cf
}
# The search for the landing that broke a failed file (pushsearch(), lib/pushrun.sh), through the push itself.
# lib/cart.test.js names its failing case, total, and <case> too. c2 breaks it, and <landings> after c2 change nothing.
# <early> as in pushfix.
searchfix() { # <landings> [<early>] [<case>]
  local i
  pushfix true "${2:-}"
  echo 'grep -qx good lib/cart.js || { printf "FAIL [%s]: cart.js is not good\n" total '"${3:-}"'; exit 1; }' > "$R/lib/cart.test.js"
  git -C "$R" commit -qa --amend -m c2 && tip=$(git -C "$R" rev-parse HEAD) || fail "name the case"
  sed "s/$l2/$tip/" "$ST/cards.jsonl" > "$ST/extra" && mv "$ST/extra" "$ST/cards.jsonl" || fail "landing c2"
  l2=$tip
  for ((i = 3; i < 3 + $1; i++)); do
    git -C "$R" commit -qm "c$i" --allow-empty && tip=$(git -C "$R" rev-parse HEAD) &&
      jq -c --arg s "$tip" --argjson i "$i" 'select(.card == "c2") | .card = "c\($i)" | .issue = $i | .sha = $s' "$ST/cards.jsonl" > "$ST/extra" &&
      cat "$ST/extra" >> "$ST/cards.jsonl" || fail "landing c$i"
  done
}
# Bug it catches: the push looked for the landing that broke a case whose landing and fix card the red-main record had,
# and gave the file a second fix card.
t_pushsearchknown() {
  local tip reason
  searchfix 1
  redcase total
  pushnow 'push c3 3'
  reason=$(st 'select(.step == "push") | .reason')
  [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$tip" "$tip")" ] ||
    fail "a search ran for a known cause: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [[ $reason == *"broken by the landing ${l2:0:12} of c2"*"its fix card is cf"* ]] || fail "the reason lacks the landing or cf: $reason"
  jq -e '[.reds[].card] == ["cf"]' "$ST/mainred.json" >/dev/null || fail "a second fix card is due: $(cat "$ST/mainred.json")"
}
# Bug it catches: a newer entry of the whole file, from another landing, was named for a case that an older entry names.
t_pushsearchnamed() {
  local tip reason
  searchfix 1
  redcase total
  jq --arg s "$tip" '.reds += [{sha: $s, card: "cw", cases: [{case: "lib/cart.test.js", file: "lib/cart.test.js", by: "c3", files: ["lib/cart.test.js"], last: "",
    landing: {sha: $s, card: "c3", issue: 3}, links: {}}]}]' "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "whole-file entry"
  fx_in 'record cw 0 picked ok'
  pushnow 'push c3 3'
  reason=$(st 'select(.step == "push") | .reason')
  [[ $reason == *"broken by the landing ${l2:0:12} of c2"*"its fix card is cf"* && $reason != *cw* ]] || fail "not the entry of the case: $reason $(cat "$T/$CASE/push.out")"
}
# Bug it catches: 21 landings could need 22 runs, as the file ran at each one from the newest back.
t_pushsearchhalves() {
  local tip c0
  searchfix 19 early
  c0=$(git -C "$R" rev-parse "$l1^") || fail "the commit before c1"
  # The file passes at c0, which has no cart.js yet.
  echo 'git rev-parse HEAD >> "$STUB/ran"; [ ! -e lib/cart.js ] || bash "$1"' > "$STUB/one"
  pushnow 'pushstages; push c21 21'
  tail -n +3 "$STUB/ran" > "$STUB/search"
  [ "$(head -n 1 "$STUB/search")" = "$c0" ] && [ "$(wc -l < "$STUB/search")" -le 6 ] ||
    fail "want c0 ($c0) first and at most 6 runs: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${l2:0:12} of c2"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
  # Bug it catches: any later commit, also one that changed no file, took the landing and its link off the fix card.
  jq -e --arg s "$l2" '.reds[0].cases[0] | .landing.sha == $s and .landing.card == "c2" and .links == {"lib/cart.js": ["lib/cart.test.js"]}' "$ST/mainred.json" >/dev/null ||
    fail "the fix card lost landing c2 or its link: $(cat "$ST/mainred.json" "$T/$CASE/push.out")"
  # What the Board shows: the runs in order, each with the commit it is at.
  [ "$(jq -r 'select(.files.commit) | "\(.files.run) \(.files.of <= 6) \(.files.commit)"' "$STUB/stages")" = "$(awk '{ print NR, "true", $0 }' "$STUB/search")" ] ||
    fail "wrong run numbers: $(cat "$STUB/stages")"
}
# Bug it catches: when the search of the first of two failed files ended, the record lost its run numbers, so the Board's
# bar went back to files (1 of 2) until the next run. c3 adds a second test file and c4 breaks it, so each file has a run.
t_pushsearchbetween() {
  local tip
  pushfix true
  echo true > "$R/lib/other.test.js" && git -C "$R" add lib || fail "second test file"
  batchlanding add 3
  echo false > "$R/lib/other.test.js"
  batchlanding break 4
  pushnow 'pushstages; push break 4'
  node -e '
    const assert = require("node:assert/strict");
    global.window = global;
    global.document = {};
    for (const f of ["app-shared.js", "app.js", "parts/units-data.js"]) require(process.argv[1] + "/" + f);
    const search = require("node:fs").readFileSync(0, "utf8").trim().split("\n").map(s => JSON.parse(s)).filter(r => r.stage === "search");
    const last = search.findIndex(r => r.files.done.length === 1) - 2, { run, of } = search[last].files;
    assert.ok(run >= 1 && search[last].files.commit, "the first file had no run");
    const next = search.findIndex((r, i) => i > last && r.files.commit);
    assert.equal(next, last + 4, "want the end of the run, the end of its file and the start of the next file between two runs");
    assert.equal(search[next].files.run, run + 1);
    for (const r of search.slice(last + 1, next)) {
      const { bar } = UNITS.pushProgress(r);
      assert.deepEqual([bar.done, bar.chosen], [run, of]);
    }
    assert.equal(UNITS.pushProgress(search.at(-1)).bar, null);
  ' "$SRC/../.claude/dashboard" < "$STUB/stages" || fail "wrong bar between two files: $(cat "$STUB/stages" "$T/$CASE/push.out")"
}
# Bug it catches: the halving names a neighbour of the landing, or needs a 7th run, for some place of 21. The real push
# above has one place; here each place has an answer from arithmetic in place of a test run.
t_pushsearchany() {
  setup '[]'
  fx_in 'sha=s21; for i in $(seq 1 21); do lands+=("s$i c$i $i"); done
    pushholds() { :; } # each commit has the file
    pushbroken() { searched=$((searched + 1)); place=${2#s}; [ "$place" != 1^ ] || place=0; [ "$place" -ge "$broke" ]; }
    for broke in $(seq 0 21); do
      searched=0; pushsearch f 0 || exit 4
      want="s$broke c$broke $broke"; [ $broke != 0 ] || want=1
      [ "$old$by" = "$want" ] && [ $searched -le 6 ] && { [ $broke != 0 ] || [ $searched = 1 ]; } ||
        { echo "broken at $broke: $old$by after $searched runs"; exit 5; }
    done'
  [ "$RC" = 0 ] || fail "search (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bugs it catches: a run of the search had every case of the file, and a landing from before the case was written failed
# with a runner that refuses a name it does not have, so an older landing was named.
t_pushsearchcases() {
  local tip broke
  pushfix true
  git -C "$R" rm -q lib/cart.test.js && echo 't_old() { :; }' > "$R/lib/cart.test.sh" && git -C "$R" add lib || fail "case file"
  batchlanding old 3
  echo 't_total() { false; }' >> "$R/lib/cart.test.sh"
  batchlanding broke 4
  broke=$tip
  batchlanding later 5
  # The stand-in runner runs the cases of its list, else each case, and fails for a case that the file does not have.
  printf '%s\n' 'want=$(cut -f3 "${CONVEYOR_TEST_RERUN:-/dev/null}" | paste -sd,)' 'echo "$(git rev-parse HEAD) $want" >> "$STUB/ran"' \
    'if grep -q "^t_total" "$1"; then echo "FAIL [total]: no"; exit 1; fi' '[ -z "$want" ]' > "$STUB/one"
  pushnow 'push later 5'
  [ "$(cat "$STUB/ran")" = "$(printf '%s \n%s \n%s total' "$tip" "$tip" "$broke")" ] || fail "wrong runs or cases: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${broke:0:12} of broke"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
}
# c3 takes lib/cart.test.js out, and c4 puts it back failing. Then the push of c4. The search ran once, before c1.
searchgap() {
  git -C "$R" rm -q lib/cart.test.js || fail "take the file out"
  batchlanding gone 3
  git -C "$R" checkout -q "$l2" -- lib/cart.test.js || fail "put the file back"
  batchlanding back 4
  pushnow 'push back 4'
  [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$tip" "$tip" "$(git -C "$R" rev-parse "$l1^")")" ] ||
    fail "want one run of the search, before c1: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# Bug it catches: an older landing was named for a file that a later landing took out, so cleared, and a newer one put
# back failing.
t_pushsearchgap() {
  local tip
  pushfix true early
  # The file passes at c0, which has no cart.js yet.
  echo 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; [ ! -e lib/cart.js ] || bash "$1"' > "$STUB/one"
  searchgap
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${tip:0:12} of back)"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
}
# Bug it catches: with such a gap the commit before the oldest landing did not run, so the landing that put the file back
# was named for a file that failed before all of them.
t_pushsearchgapold() {
  local tip
  pushfix true early
  searchgap
  [[ $(st 'select(.step == "push") | .reason') == *"it failed before the landings since the last push too"* ]] || fail "a landing was named: $(st 'select(.step == "push")')"
}
# Bug it catches: a file that broke, that a fix card repaired and that broke again was put on the first break.
t_pushsearchfixed() {
  local tip
  searchfix 1 early
  redcase total
  echo good > "$R/lib/cart.js"
  batchlanding cf 0
  echo bad > "$R/lib/cart.js"
  batchlanding again 5
  echo 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; [ ! -e lib/cart.js ] || bash "$1"' > "$STUB/one"
  pushnow 'push again 5'
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${tip:0:12} of again"* ]] ||
    fail "wrong landing: $(st 'select(.step == "push")') $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# Bug it catches: a landed fix card of the whole file, which never had the case that fails now, was read as its repair, so
# the search left out the landing that broke it.
t_pushsearchfixedother() {
  local tip
  searchfix 1 early
  redwhole
  batchlanding cf 0
  batchlanding later 5
  echo 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; [ ! -e lib/cart.js ] || bash "$1"' > "$STUB/one"
  pushnow 'push later 5'
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${l2:0:12} of c2"* ]] ||
    fail "wrong landing: $(st 'select(.step == "push")') $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# A repair that no record has, which so few runs cannot see. Bugs it catches: the push line gave the first break as the
# cause without its condition, and the record and the fix card's issue named that landing for the second break.
t_pushsearchtwice() {
  local tip
  searchfix 3 early
  # The repair and the second break are in a file that the test does not name and c2 did not change.
  echo bypass > "$R/lib/cart-mode" && git -C "$R" add lib/cart-mode || fail "the repair"
  batchlanding ordinary 6
  echo off > "$R/lib/cart-mode"
  batchlanding again 7
  echo 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; [ ! -e lib/cart.js ] || grep -sqx bypass lib/cart-mode || bash "$1"' > "$STUB/one"
  pushnow 'push again 7'
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${l2:0:12} of c2, if it broke only once since the last push)"* ]] ||
    fail "want c2 with its condition: $(st 'select(.step == "push")') $(cat "$STUB/ran" "$T/$CASE/push.out")"
  jq -e '.reds[0].cases[0] | (has("landing") | not) and .failed == ["total"] and .links == {"lib/cart.js": ["lib/cart.test.js"]}' "$ST/mainred.json" >/dev/null ||
    fail "the record names a landing, or lacks the failed case or the link: $(cat "$ST/mainred.json")"
  fx_in 'cd "$R" && redissue '"$tip"
  [ "$RC" = 0 ] && [[ $(cat "$T/$CASE/run.out") != *"The landing that broke it"* && $(cat "$T/$CASE/run.out") == *"to the files that a landing which broke it changed"*": lib/cart.js."* ]] ||
    fail "the fix card's issue names a landing, or not its link: $(cat "$T/$CASE/run.out")"
}
# main is red on lib/cart.test.js as a whole at c2, where <failed> failed in it, and its fix card cw is picked. Then the
# push of c3, where total fails.
wholefix() { # <failed, a JSON array>
  searchfix 1
  jq -n --arg s "$l2" --argjson failed "$1" '{reds: [{sha: $s, card: "cw", cases: [{case: "lib/cart.test.js", file: "lib/cart.test.js", by: "c9",
    files: ["lib/cart.test.js"], last: "", push: true, $failed}]}]}' > "$ST/mainred.json" || fail "whole-file entry"
  fx_in 'record cw 0 picked ok'
  [ "$RC" = 0 ] || fail "fix card cw: $(cat "$T/$CASE/run.out")"
  pushnow 'push c3 3'
}
# Bug it catches: the fix card of a whole file was named for a case that had not failed when it was filed, with no search
# run, and no fix card got that case.
t_pushsearchnewcase() {
  local tip
  wholefix '["other"]'
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${l2:0:12} of c2, if"* ]] || fail "no search ran for total: $(st 'select(.step == "push")')"
  jq -e --arg s "$tip" '.reds | length == 2 and (.[1] | .sha == $s and .card == null and ([.cases[].case] == ["lib/cart.test.js: total"]))' "$ST/mainred.json" >/dev/null ||
    fail "total is due for no fix card: $(cat "$ST/mainred.json")"
  # A later card that fails total on main too: its test line names c2, as c3 changed no file.
  fx_in 'cd "$R" && verdicts c9 "$R" "{\"files\":[{\"file\":\"lib/cart.test.js\",\"cases\":[{\"name\":\"total\"}]}]}"'
  jq -se 'last | [.verdicts[].verdict] == ["main"] and .brokeMain == "c2"' "$T/$CASE/run.out" >/dev/null ||
    fail "want the failure as main's, broken by c2: $(cat "$T/$CASE/run.out")"
}
# The other side of the case above. Bug it catches: pushknown() counted a whole file's entry for no case, or only for the
# first one in failed, so the push searched for the landing that broke total, which cw has in failed. The runs show
# the search. When pushunfiled() made the same mistake, total could get a second fix card. Checking that cw stays
# the only card checks the result. The case above catches an entry that counts for every case of its file.
t_pushsearchwholecase() {
  local tip
  wholefix '["other", "total"]'
  [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$tip" "$tip")" ] && jq -e '[.reds[].card] == ["cw"]' "$ST/mainred.json" >/dev/null ||
    fail "a search ran, or a second fix card is due: $(cat "$STUB/ran" "$ST/mainred.json" "$T/$CASE/push.out")"
}
# Bug it catches: a landing raised the file's time limit, so the search gave a case that ran out of time a shorter one at
# the landings before it, and one of those was named.
t_pushsearchcaselimit() {
  local tip
  searchfix 0 early
  echo good > "$R/lib/cart.js"
  sed -i '1i #!/usr/bin/env bash\n# timeout: 60' "$R/lib/cart.test.js" || fail "limit of 60 s"
  batchlanding low 3
  sed -i 's/^# timeout: 60$/# timeout: 120/' "$R/lib/cart.test.js" && echo slow > "$R/lib/cart.js" || fail "limit of 120 s"
  batchlanding high 4
  # A runner with a limit a case: the case needs 90 s, and more once cart.js is slow.
  printf '%s\n' 'n=$(sed -n "s/^# timeout: //p" "$1"); echo "$(git rev-parse HEAD) ${n:-none}" >> "$STUB/ran"' \
    '[ -e lib/cart.js ] || exit 0; ! grep -qx slow lib/cart.js && [ "${n:-0}" -ge 90 ] && exit 0' \
    'mkdir -p "$CONVEYOR_TEST_LOG/cases/timedout" && echo "{\"file\":\"$1\",\"case\":\"total\"}" > "$CONVEYOR_TEST_LOG/cases/timedout/total"; exit 1' > "$STUB/one"
  pushnow 'push high 4'
  [ "$(cut -d' ' -f2 "$STUB/ran" | sort -u)" = 120 ] || fail "a run had another limit: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${tip:0:12} of high"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
}
# Bug it catches: an older landing had the test file as a link, and giving it the time limit of the pushed commit wrote
# that line into the file the link names, outside the search's worktree.
t_pushsearchlimitlink() {
  local tip shared=$T/$CASE/shared.js
  pushfix true
  printf '%s\n' '#!/usr/bin/env bash' '# timeout: 60' true > "$shared"
  cp "$shared" "$STUB/shared.was" && ln -sf "$shared" "$R/lib/cart.test.js" || fail "link"
  batchlanding link 3
  rm "$R/lib/cart.test.js" && printf '%s\n' '#!/usr/bin/env bash' '# timeout: 120' 'exec sleep 30' > "$R/lib/cart.test.js" || fail "own file" # sleep: the time limit of 1 s ends it
  batchlanding own 4
  # The file passes at each landing before own, so the search runs at the landing with the link.
  echo 'echo "$(git rev-parse HEAD) $(sed -n "s/^# timeout: //p" "$1")" >> "$STUB/ran"; ! grep -q "^exec" "$1" || bash "$1"' > "$STUB/one"
  pushnow 'TEST_TIMEOUT=1; push own 4'
  cmp "$shared" "$STUB/shared.was" || fail "the search wrote through the link: $(cat "$shared")"
  grep -qx "$(git -C "$R" rev-parse "$tip^") 120" "$STUB/ran" || fail "the landing with the link did not run with the limit of 120 s: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# Bug it catches: a run that the host kept from starting was read as a failed test, so the push said that the file failed
# before its landings.
t_pushsearchhost() {
  local reason
  pushfix true 1
  printf '%s\n' '[ "$(git rev-parse HEAD)" = "'"$l2"'" ] || { printf "TESTRUN host\t%s\tno room\n" "$1" >> "$CONVEYOR_TEST_LOG/one"; exit 2; }' 'exit 1' > "$STUB/one"
  pushnow 'pushchanged() { echo lib/cart.test.js; }; push c2 2'
  reason=$(st 'select(.step == "push") | .reason')
  [[ $reason == *"the landing that broke it is not known"*"a problem of the host, not of a test: no room"* ]] || fail "wrong reason: $reason $(cat "$T/$CASE/push.out")"
}
# Bug it catches: a machine that got busy gave the retry of a file that ran out of time a longer limit, and the search
# kept that one, or its own, in place of the first run's.
t_pushsearchlimit() {
  pushfix true
  echo 'echo "$CONVEYOR_LOAD_FACTOR" >> "$STUB/ran"; grep -qx good lib/cart.js || exec sleep 30' > "$STUB/one" # sleep: the time limit of 1 s or 2 s ends it
  pushnow 'TEST_TIMEOUT=1
    loadfactor() { if [ -s "$STUB/ran" ]; then echo 2; else echo 1; fi; }
    push c2 2'
  [ "$(paste -sd, "$STUB/ran")" = 1,2,1 ] || fail "the search did not keep the first run's time limit: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# The same for a case of a file that ran side by side with another: its limit had the load as the file started (2), not
# that of the batch (1) or of the retry (3).
t_pushsearchsidelimit() {
  local tip
  pushfix true
  echo true > "$R/lib/b.test.js" && git -C "$R" add lib || fail "second file"
  batchlanding b 3
  printf '%s\n' '[ "$1" = lib/cart.test.js ] || exit 0' 'echo "$CONVEYOR_LOAD_FACTOR" >> "$STUB/ran"; ! grep -qx good lib/cart.js || exit 0' \
    'mkdir -p "$CONVEYOR_TEST_LOG/cases/timedout" && echo "{\"file\":\"$1\",\"case\":\"total\"}" > "$CONVEYOR_TEST_LOG/cases/timedout/total"; exit 1' > "$STUB/one"
  # Report a free slot even on a busy or one-core host so the push runs the files side by side.
  pushnow 'slot_used() { echo 0; }
    loadlive() { echo 1; }
    loadfactor() { if [ -d "$CARDS/pushtest.firstlog" ]; then echo 3; elif [ -s "$CARDS/pushtest.testlog/files" ]; then echo 2; else echo 1; fi; }
    push b 3'
  [ "$(paste -sd, "$STUB/ran")" = 2,3,2,2 ] || fail "the search did not keep the case's first time limit: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# While the search's run at <commit> is under way, <card> lands <change> on main under the records lock.
landsduring() { # <commit> <card> <change>
  printf '%s\n' 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"' "R=$R CARDLINES=$ST/cards.jsonl" \
    'if [ "$(git rev-parse HEAD)" = '"$1"' ] && [ ! -e "$STUB/fixed" ]; then' \
    '  ( flock 9 && cd "$R" && '"$3"' && git commit -qam fix --allow-empty && s=$(git rev-parse HEAD) &&' \
    '    jq -c --arg s "$s" "select(.card == \"c2\") | .card = \"'"$2"'\" | .issue = 0 | .sha = \$s" "$CARDLINES" > "$STUB/line" &&' \
    '    cat "$STUB/line" >> "$CARDLINES" && echo "$s" > "$STUB/fixed" ) 9>> "$CARDLINES"' \
    'fi' 'bash "$1"' > "$STUB/one"
}
# After the search's runs at <commit>..., the last of which a fix landed in, the push ran on that fix and filed nothing.
# An entry of lib/cart-all.test.js alone is one that a case put there: no push here runs that file.
startedagain() { # <commit>...
  local fixed
  fixed=$(cat "$STUB/fixed") || fail "the fix did not land: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$tip" "$tip" "$@" "$fixed")" ] ||
    fail "a run started after the fix landed, or the push did not start again on it: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  pushedto "$fixed"
  [ -z "$(st 'select(.step == "push")')" ] &&
    jq -e 'all(.reds[]?; .card == "cf" or [.cases[].case] == ["lib/cart-all.test.js"])' "$ST/mainred.json" >/dev/null ||
    fail "a search with no use was filed: $(st 'select(.step == "push")') $(cat "$ST/mainred.json")"
}
# What must stay true: no run starts once main dealt with the failure, and the next run is of that main. The other
# writer is the landing of cf, while the first run of the search is under way. cf is the fix card of one of the two
# failed cases, so its record alone gives no answer.
t_pushsearchmoved() {
  local tip
  searchfix 3 '' other
  redcase other
  landsduring "$l2" cf 'echo good > lib/cart.js'
  pushnow 'push c5 5'
  startedagain "$l2"
}
# The same when a suite runner reported the case, so the record has it under the runner, with lib/cart.test.js as the file
# that defines it. Bug it catches: only the runner was compared with the failed file, so the search went on.
t_pushsearchmovedrunner() {
  local tip
  searchfix 3 '' other
  redcase other
  jq '.reds[0].cases[0] |= (.case = "lib/cart-all.test.js: other" | .file = "lib/cart-all.test.js")' "$ST/mainred.json" > "$ST/extra" &&
    mv "$ST/extra" "$ST/mainred.json" || fail "case of the runner"
  landsduring "$l2" cf 'echo good > lib/cart.js'
  pushnow 'push c5 5'
  startedagain "$l2"
}
# What must stay true: a full test run's push (fullpush(), lib/fulltest.sh) pushes the commit of that run and no other,
# while lib/cart.test.js fails there and a fix is on main. Bug it catches: such a push ran the failed file, searched for
# its landing and started again on the newer main, which the full run never tested.
t_pushsearchfullrun() {
  local tip
  redbatch
  rm "$STUB/ran"
  echo good > "$R/lib/cart.js"
  batchlanding repair 3
  pushnow 'fullpush '"$l2"' c2 2'
  pushedto "$l2"
  [ ! -e "$STUB/ran" ] || fail "the push ran a test file: $(cat "$STUB/ran" "$T/$CASE/push.out")"
}
# What must stay true: the push record gives a run of the search its number and start only while its test command runs.
# The other writer is a landing that has the records lock as each run comes to it. Bug it catches: the Board showed the
# run and counted its time while the test still waited for that lock, or kept the run before it on show.
t_pushsearchwaits() {
  local tip
  searchfix 1
  echo 'git rev-parse HEAD >> "$STUB/ran"; jq -c .files "'"$ST"'/pushing" >> "$STUB/runs"; bash "$1"' > "$STUB/one"
  pushnow 'eval "orig_$(declare -f recordslock)"; mkfifo "$STUB/held" && exec {held}<>"$STUB/held" || exit 1
    recordslock() {
      if [ "$PWD" = "$CARDS/pushtest.at" ]; then
        ( flock 9 && echo held >&"$held" && jq -c .files "$PUSHING" >> "$STUB/waits" ) 9>>"$STATE" &
        read -r -t 30 -u "$held" || return 1
      fi
      orig_recordslock
    }
    push c3 3'
  tail -n +3 "$STUB/ran" | awk '{ print NR, $0, "true" }' > "$STUB/search"
  [ "$(wc -l < "$STUB/search")" = 2 ] || fail "want two runs of the search: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [ "$(jq -c '[.now, .run, .of, .commit, .started]' "$STUB/waits")" = "$(printf '["lib/cart.test.js",%s,null,null]\n' null,null 1,2)" ] ||
    fail "a run that waits for the records lock has its number, commit or start: $(cat "$STUB/waits")"
  [ "$(jq -r 'select(.commit) | "\(.run) \(.commit) \(.started != null)"' "$STUB/runs")" = "$(cat "$STUB/search")" ] ||
    fail "a run under way lacks its number, commit or start: $(cat "$STUB/runs")"
}
# The same as t_pushsearchmoved for a landing that ends just before the search's run gets the records lock. Bug it
# catches: main was read before the run had that lock, or with the lock free after it, so a run with no more use started.
t_pushsearchmovedstart() {
  local tip
  searchfix 3
  echo '{"reds":[]}' > "$ST/mainred.json"
  landsduring "$l2" repair 'echo true > lib/cart.test.js'
  # The landing alone, as a writer of its own: the lines of the stand-in runner but its first and last.
  sed '1d;$d' "$STUB/one" > "$STUB/land"
  echo 'echo "$(git rev-parse HEAD) $1" >> "$STUB/ran"; bash "$1"' > "$STUB/one"
  # A landing that gets the lock as the search's run looks at main (it is in the run's worktree) could end before the start.
  pushnow 'eval "orig_$(declare -f recordslock)"; eval "orig_$(declare -f pushmoved)"
    recordslock() { [ "$PWD" != "$CARDS/pushtest.at" ] || bash "$STUB/land"; orig_recordslock; }
    pushmoved() { [ "$PWD" != "$CARDS/pushtest.at" ] || if flock -n "$STATE" true; then echo free; else echo held; fi >> "$STUB/lock"; orig_pushmoved "$@"; }
    push c5 5'
  startedagain
  [ "$(cat "$STUB/lock")" = held ] || fail "a landing could end between the look at main and the start: $(cat "$STUB/lock")"
}
# The same for a landing that changes the failed file while the last run of the search is under way. Bug it catches: main
# was read before each run alone, so the answer of the last run was filed.
t_pushsearchmovedlast() {
  local tip
  searchfix 3
  echo '{"reds":[]}' > "$ST/mainred.json"
  landsduring "$l1" repair 'echo true > lib/cart.test.js'
  pushnow 'push c5 5'
  startedagain "$l2" "$l1"
}
# A fix card that did not fix the case that fails now lands during the first run: the search goes on and names landing c2.
searchwenton() { # [<engine code before the push>]
  landsduring "$l2" cf true
  pushnow "${1:-}"'
    push c5 5'
  [ -e "$STUB/fixed" ] && [ "$(cat "$STUB/ran")" = "$(printf '%s lib/cart.test.js\n' "$tip" "$tip" "$l2" "$l1")" ] ||
    fail "the search did not go on: $(cat "$STUB/ran" "$T/$CASE/push.out")"
  [[ $(st 'select(.step == "push") | .reason') == *"broken by the landing ${l2:0:12} of c2"* ]] || fail "wrong landing: $(st 'select(.step == "push")')"
}
# Bug it catches: the fix card of another case of the file, which did not fail, ended the search when it landed.
t_pushsearchothercase() {
  local tip
  searchfix 3
  redcase other
  searchwenton
}
# The same when total joined the entry after cf's proof, so cf's landing left it for the next pick. The other writer is
# redpending(), before the next run looks at main. Bug it catches: cf, then in was, counted as the fix of total.
t_pushsearchleftcase() {
  local tip
  searchfix 3
  redcase other
  searchwenton 'eval "orig_$(declare -f pushupdate)"
    pushupdate() {
      orig_pushupdate "$@"; [ "$1 ${5:-}" = "search '"$l1"'" ] || return 0
      jq ".reds[0].cases += [.reds[0].cases[0] | .case = \"lib/cart.test.js: total\"]" "$MAINRED" > "$STUB/red" && mv "$STUB/red" "$MAINRED" &&
        redpending cf "[{\"name\": \"lib/cart.test.js: other\"}]" && cp "$MAINRED" "$STUB/left"
    }'
  jq -e '.reds[0] | .card == "" and .was == ["cf"] and [.cases[].case] == ["lib/cart.test.js: total"] and [.fixed[].case] == ["lib/cart.test.js: other"]' \
    "$STUB/left" >/dev/null || fail "cf did not leave the case total: $(cat "$STUB/left" "$T/$CASE/push.out")"
}
# The same for a fix card of the whole file that never had the case that fails now. Its landing changes no test file.
t_pushsearchotherwhole() {
  local tip
  searchfix 3
  redwhole
  searchwenton
}
# Bug it catches: cf landed during the search and had only the case other, but the next pick took its landing for the fix
# of total too and dropped that failure. Had cf had total, the failure is dealt with and gets no card.
t_pushfixothercase() {
  local tip c
  searchfix 3
  redwhole
  searchwenton
  cp "$ST/mainred.json" "$ST/kept"
  jq '(.reds[] | select(.card == "cf") | .cases[0].failed) += ["total"]' "$ST/kept" > "$ST/mainred.json" || fail "total in cf"
  nofix cf
  mv "$ST/kept" "$ST/mainred.json"
  pickbatchfix
  jq -e --arg s "$tip" --arg c "$c" 'any(.reds[]; .sha == $s and .card == $c and ([.cases[].failed] == [["total"]]))' "$ST/mainred.json" >/dev/null ||
    fail "the fix card $c does not have total: $(cat "$ST/mainred.json")"
}
# Bug it catches: total joined cf after cf's proof, so cf landed other alone and its entry kept total for the next card
# (redpending()). The pick read that left case as one cf had fixed, and dropped the push's failure of total.
t_pushfixjoined() {
  local tip pushed c
  searchfix 1
  pushed=$tip
  redcase other
  jq '.reds[0].cases += [.reds[0].cases[0] | .case = "lib/cart.test.js: total"]' "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "joined case"
  batchlanding cf 0
  fx_in 'cd "$R" && redpending cf "[{\"name\": \"lib/cart.test.js: other\"}]" &&
    PUSHRED=1 PUSHNAMES="{\"lib/cart.test.js\":[\"total\"]}" mainredbatch c3 '"$pushed"' lib/cart.test.js lib/cart.test.js ""'
  [ "$RC" = 0 ] || fail "redpending or the push's failure: $(cat "$T/$CASE/run.out")"
  pickbatchfix
  jq -e --arg s "$pushed" 'any(.reds[]; .sha == $s and ([.cases[].failed] == [["total"]]))' "$ST/mainred.json" >/dev/null ||
    fail "the push's failure of total was dropped: $(cat "$T/$CASE/run.out" "$ST/mainred.json")"
}
# The fix card of the whole file does have one of the two cases that fail, and ends the search. Its entry left another
# file for the next pick (redpending()). Bug it catches: the landed case then lost which cases had failed in it.
t_pushsearchmovedwhole() {
  local tip
  searchfix 3 '' other
  redwhole
  jq '.reds[0].cases += [{case: "lib/cart-all.test.js", file: "lib/cart-all.test.js", by: "c9", files: ["lib/cart-all.test.js"], last: ""}]' \
    "$ST/mainred.json" > "$ST/extra" && mv "$ST/extra" "$ST/mainred.json" || fail "second file"
  fx_in 'cd "$R" && redpending cf "[{\"name\": \"lib/cart.test.js\"}]"'
  [ "$RC" = 0 ] || fail "redpending: $(cat "$T/$CASE/run.out")"
  landsduring "$l2" cf 'echo good > lib/cart.js'
  pushnow 'push c5 5'
  startedagain "$l2"
}
# Bug it catches: a failure an engine before issue 4793 filed has no push mark, so the pick did not check it against main.
t_pushfixunmarked() {
  redbatch
  jq -e 'any(.reds[].cases[]; .push)' "$ST/mainred.json" >/dev/null && jq 'del(.reds[].cases[].push)' "$ST/mainred.json" > "$ST/extra" &&
    mv "$ST/extra" "$ST/mainred.json" || fail "unmark the case"
  echo 'grep -qx bad lib/cart.js' > "$R/lib/cart.test.js"
  batchlanding repair 3
  nofix
}
