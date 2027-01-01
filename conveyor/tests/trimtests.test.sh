#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases of Trim Tests (lib/trimtests.sh): the scan through the real queue, the cards, Put back, and the check of
# a card's change through fixproof(). The rules of the answer and the draft are in pylib/tests/test_trimtests.py.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

trimfixture() {
  tcsetup
  printf 't_one() {\n  :\n}\nt_two() {\n  :\n}\n' > "$R/f.test.sh"
  printf 't_three() {\n  :\n}\n' > "$R/g.test.sh"
  git -C "$R" commit -qam cases || fail "the cases' commit"
  loop control tests claude m medium > /dev/null || fail "Tests seat"
}
# The engine with the real queue and records; the session writes the answer the case gives for its file ($STUB/a-<file>).
trimrun() { # <commands>
  fx_in '
    . "$HERE/lib/testdebug.sh" && . "$HERE/lib/suiteplan.sh" && . "$HERE/lib/optimizeplan.sh" && . "$HERE/lib/codeaudit.sh" || exit 1
    tasess() {
      local f; f=$(sed -n "s/^Test file: //p" <<<"$6" | sed -n 1p)
      echo "$f" >> "$STUB/calls"; printf "%s\n" "$6" >> "$STUB/prompts"
      cat "$STUB/a-$f" >> "$7"
    }
    '"$1"
}
trimanswer() { # <file> <case> <verdict json fields>...
  local f=$1; shift
  : > "$STUB/a-$f"
  while [ $# -gt 0 ]; do printf 'TRIM: {"case":"%s",%s}\n' "$1" "$2" >> "$STUB/a-$f"; shift 2; done
}
trimgood() {
  trimanswer f.test.sh one '"verdict":"keep","reason":"It guards a file.","risk":"files","protects":"a file is lost"' \
    two '"verdict":"remove","reason":"The same check as three.","why":"same","other":"three"'
  trimanswer g.test.sh three '"verdict":"direct","reason":"It runs too much.","after":2'
}
trimrecs() { jq -cs 'map(select(.action == "trim")) | sort_by(.asked)' "$ST"/testactions/*.json; }
trimdraft() { # <f's id> <g's id> <picks of f.test.sh>
  jq -cn --arg f "$1" --arg g "$2" --argjson p "$3" '{groups: [{name: "Loop", files: [{file: "f.test.sh", id: $f, sec: 9, picks: $p}, {file: "g.test.sh", id: $g, sec: null, picks: {}}]}]}'
}

# Each press of Find unneeded tests must cost one call a changed file, and never a second one for an unchanged file.
t_trimscan() {
  trimfixture; trimgood
  printf 't_four() {\n  :\n}\n' > "$R/"$'h\ti.test.sh'; git -C "$R" add -A && git -C "$R" commit -qm tab || fail "the file with a tab"
  trimrun 'trimscan f.test.sh g.test.sh; wait'
  [ "$RC" = 0 ] && [ "$(sort "$STUB/calls")" = $'f.test.sh\ng.test.sh' ] || fail "two files did not make two calls (exit $RC): $(cat "$STUB/calls" "$T/$CASE/run.out")"
  jq -e 'map({file, state, cases: [.cases[] | [.case, .verdict, .reason]]}) == [
      {file: "f.test.sh", state: "done", cases: [["one", "keep", "It guards a file."], ["two", "remove", "The same check as three."]]},
      {file: "g.test.sh", state: "done", cases: [["three", "direct", "It runs too much."]]}]' <<<"$(trimrecs)" > /dev/null || fail "the results: $(trimrecs)"
  # The prompt must have the run record and the other file's case, or the model cannot name what makes a case unnecessary.
  grep -q '^g.test.sh: \["three"\]$' "$STUB/prompts" && grep -q 'Its recorded times' "$STUB/prompts" || fail "the prompt: $(cat "$STUB/prompts")"
  # Bug: git's quoted path of a file with a tab was read as its name, so its cases were missing from the prompt.
  grep -qF $'h\ti.test.sh: ["four"]' "$STUB/prompts" || fail "the cases of the file with a tab are missing: $(cat "$STUB/prompts")"
  trimrun 'trimscan f.test.sh g.test.sh; wait'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 2 ] || fail "a second scan of unchanged files made a call: $(cat "$STUB/calls")"
  echo '# changed' >> "$R/f.test.sh"; git -C "$R" commit -qam changed
  trimrun 'trimscan f.test.sh g.test.sh; wait'
  [ "$(tail -n +3 "$STUB/calls")" = f.test.sh ] || fail "only the changed file needs a new call: $(cat "$STUB/calls")"
  # Bug: a library that the command does not load: the other cases call the functions with the libraries loaded for them.
  loop tests trim scan g.test.sh > "$STUB/cmd" 2>&1 && [ "$(cat "$STUB/cmd")" = "Trim Tests: 0 scan(s) started or queued, 1 file(s) with a valid or running scan, 0 that could not start" ] \
    || fail "the command: $(cat "$STUB/cmd")"
  # Bug: the review kept a file that the owner left out of the next scan, so its cases went in a card.
  trimrun 'trimscan g.test.sh; wait'
  jq -e '.files == ["g.test.sh"]' "$ST/teststrim-press.json" > /dev/null || fail "the newest scan's files: $(cat "$ST/teststrim-press.json")"
}

# Bug: a queued file that could not be read, and whose copy of main git could not clean up (so tastart() failed), ended
# the queue: the files after it waited with no runner to start them. What must stay true: while
# an action is queued, a runner is there or the end of the last one starts it. The session of f is held until both
# others are queued, so that its end alone can start them.
t_trimqueue() {
  trimfixture; trimgood; mkfifo "$STUB/go"
  # Each runner holds the lock on $STUB/held from its start to its end, so the lock is free when the queue is at rest.
  trimrun 'TAMAX=2; exec {held}> "$STUB/held"; flock -s "$held"
    git() { [[ $* != *"worktree prune"* ]] || return 1; command git "$@"; }
    eval "said() $(declare -f tasess | tail -n +2)"
    tasess() { [[ $6 != *"Test file: f.test.sh"* ]] || read -r < "$STUB/go"; said "$@"; }
    trimscan f.test.sh gone.test.sh g.test.sh'
  [ "$(trimrecs | jq -c 'map(.state)')" = '["running","queued","queued"]' ] || fail "two files did not wait for the first: $(trimrecs)"
  echo > "$STUB/go"
  timeout "$(loadlimit 60)" flock "$STUB/held" true || fail "the queue did not come to rest: $(trimrecs)"
  [ "$(trimrecs | jq -c 'map([.file, .state])')" = '[["f.test.sh","done"],["gone.test.sh","failed"],["g.test.sh","done"]]' ] \
    || fail "a file that could not be read stopped the queue: $(trimrecs)"
}

# A wrong answer or a file that cannot be read must show as an error on that file, with no verdict.
t_trimbad() {
  trimfixture; trimgood
  trimanswer f.test.sh one '"verdict":"keep","reason":"ok"' ghost '"verdict":"remove","reason":"no","why":"wording"'
  trimrun 'trimscan f.test.sh gone.test.sh; wait'
  jq -e 'map({file, state, cases, reason}) == [
      {file: "f.test.sh", state: "failed", cases: null, reason: "the answer names a case that the file does not have: ghost"},
      {file: "gone.test.sh", state: "failed", cases: null, reason: "gone.test.sh is not a file of main"}]' <<<"$(trimrecs)" > /dev/null \
    || fail "the errors: $(trimrecs) $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/calls")" = f.test.sh ] || fail "a missing file made a call: $(cat "$STUB/calls")"
}

# A card must hold exactly the owner's choices, and one scan must not reach two cards.
t_trimcards() {
  local f g c
  trimfixture; trimgood
  trimrun 'trimscan f.test.sh g.test.sh; wait'
  f=$(trimrecs | jq -r '.[0].id') g=$(trimrecs | jq -r '.[1].id')
  trimrun "trimsave '$(trimdraft "$f" "$g" '{}')' && trimcards '$(trimdraft "$f" "$g" '{"one":"direct"}')'"
  [ "$RC" = 0 ] && [ ! -e "$ST/teststrim.json" ] || fail "the cards (exit $RC): $(cat "$T/$CASE/run.out")"
  c=$(jq -c '.cards' "$(nicards)")
  jq -e 'length == 1 and .[0].title == "Trim the test cases of Loop" and (.[0].body | [scan("TRIM: (\\{.*\\})")[0] | fromjson] == [{files: [
      {file: "f.test.sh", whole: false, remove: ["two"], direct: ["one"], keep: []},
      {file: "g.test.sh", whole: false, remove: [], direct: ["three"], keep: []}]}])' <<<"$c" > /dev/null || fail "the card: $c"
  # Bug: the card left out the other case, so its builder and reviewer could not compare the two.
  jq -e '.[0].body | contains("remove  two: The same check as three. The other case: three.")' <<<"$c" > /dev/null || fail "the card does not name the other case: $c"
  jq -e --arg id "$(jq -r '.[0].id' <<<"$c")" '.event == "card" and .card == $id and .files[0].removed == [{case: "two", reason: "The same check as three."}]
    and .files[0].sec == 9' "$ST/trimcards.jsonl" > /dev/null || fail "the record: $(cat "$ST/trimcards.jsonl")"
  trimrun "trimcards '$(trimdraft "$f" "$g" '{}')'"
  [ "$RC" = 2 ] && [ "$(jq '.cards | length' "$(nicards)")" = 1 ] || fail "one scan is in two cards: $(cat "$T/$CASE/run.out")"
  echo '# changed' >> "$R/f.test.sh"; git -C "$R" commit -qam changed
  trimrun "trimcards '$(trimdraft "$f" "$g" '{}')'"
  [ "$RC" = 2 ] && grep -q 'changed after its scan' "$T/$CASE/run.out" || fail "an old result made a card: $(cat "$T/$CASE/run.out")"
}

# Put back must restore the case from the commit of its own card, only after that card landed, and once.
t_trimback() {
  local f g id sha
  trimfixture; trimgood
  trimrun 'trimscan f.test.sh g.test.sh; wait'
  f=$(trimrecs | jq -r '.[0].id') g=$(trimrecs | jq -r '.[1].id')
  trimrun "trimcards '$(trimdraft "$f" "$g" '{}')'"
  id=$(jq -r .id "$ST/trimcards.jsonl")
  trimrun "trimback $id f.test.sh two"
  [ "$RC" = 2 ] && grep -q 'has not landed' "$T/$CASE/run.out" || fail "Put back before the landing: $(cat "$T/$CASE/run.out")"
  # The card removed the whole file, so main has no f.test.sh to name.
  git -C "$R" rm -q f.test.sh && git -C "$R" commit -qm trimmed; sha=$(git -C "$R" rev-parse HEAD)
  jq -c '.cards[0].card = "c20260101T000000-main-0"' "$(nicards)" > "$T/$CASE/cards.new" && mv "$T/$CASE/cards.new" "$(nicards)"
  jq -cn --arg s "$sha" '{card: "c20260101T000000-main-0", issue: 0, time: "2026-01-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: $s, reason: "", step: "landed"}' >> "$ST/cards.jsonl"
  trimrun "trimback $id f.test.sh two"
  [ "$RC" = 0 ] && jq -e --arg s "$sha" '.cards[1] | .title == "Put back the test case of f.test.sh" and (.body | contains($s)
      and ([scan("TRIM: (\\{.*\\})")[0] | fromjson] == [{back: [{file: "f.test.sh", whole: false, cases: ["two"]}]}]))' "$(nicards)" > /dev/null \
    || fail "the Put back card (exit $RC): $(cat "$T/$CASE/run.out" "$(nicards)")"
  trimrun "trimback $id f.test.sh two"
  [ "$RC" = 2 ] && [ "$(jq '.cards | length' "$(nicards)")" = 2 ] || fail "a case was put back twice: $(cat "$T/$CASE/run.out")"
}

# A card that removes a case the owner keeps, or adds one, must be blocked; the listed change must pass.
t_trimproof() {
  local b
  trimfixture
  b=$(jq -cn '{number: 7, title: "Trim the test cases of Loop", body: ("TRIM: " + ({files: [{file: "f.test.sh", whole: false, remove: ["two"], direct: [], keep: ["one"]}]} | tojson))}')
  printf '%s' "$b" > "$STUB/trimissue"
  # The listed change also takes the removed case's own line out of a list, which the check must let through.
  fx_wt 'printf "t_one() {\n  :\n}\n" > f.test.sh; echo "f.test.sh: one" > slow.list' \
    f.test.sh "$(cat "$R/f.test.sh")"$'\n# a comment' slow.list $'f.test.sh: one\nf.test.sh: two' run.sh 'echo run'
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" Loop "$TRIMFIX"'
  [ "$RC" = 0 ] && [[ $WHY == "The cases match the list: 1 removed"* ]] || fail "the listed change (exit $RC): $WHY"
  printf 't_two() {\n  :\n}\n' > "$FXWT/f.test.sh"; git -C "$FXWT" add -A
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" Loop "$TRIMFIX"'
  [ "$RC" != 0 ] && [[ $WHY == *"removes cases of f.test.sh that the list keeps: one" ]] || fail "a kept case was removed (exit $RC): $WHY"
  printf 't_one() {\n  :\n}\n' > "$FXWT/f.test.sh"; printf 't_three() {\n  :\n}\nt_more() {\n  :\n}\n' > "$FXWT/g.test.sh"; git -C "$FXWT" add -A
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" Loop "$TRIMFIX"'
  [ "$RC" != 0 ] && [[ $WHY == "the change edits g.test.sh, which the list does not name" ]] || fail "another file's cases changed (exit $RC): $WHY"
  # Bug: only case names were compared, so another test file's check, or product code, could change beside the listed case.
  printf 't_three() {\n  true\n}\n' > "$FXWT/g.test.sh"; git -C "$FXWT" add -A
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" Loop "$TRIMFIX"'
  [ "$RC" != 0 ] && [[ $WHY == "the change edits g.test.sh, which the list does not name" ]] || fail "another file's check changed (exit $RC): $WHY"
  git -C "$FXWT" checkout -q HEAD -- g.test.sh; echo 'echo other' > "$FXWT/run.sh"; git -C "$FXWT" add -A
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" Loop "$TRIMFIX"'
  [ "$RC" != 0 ] && [[ $WHY == "the change edits run.sh, which is not a test file of the list" ]] || fail "product code changed (exit $RC): $WHY"
}

# Bug: a Put back card could change product code with the case. It may only give the case and its line of a list back.
t_trimbackproof() {
  trimfixture
  jq -cn '{number: 8, title: "Put back the test case of f.test.sh", body: ("TRIM: " + ({back: [{file: "f.test.sh", whole: false, cases: ["new"]}]} | tojson))}' > "$STUB/trimissue"
  fx_wt 'printf "t_new() {\n  :\n}\n" >> f.test.sh; echo "f.test.sh: new" >> slow.list' slow.list 'f.test.sh: one' run.sh 'echo run'
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" f.test.sh "$TRIMBACK"'
  [ "$RC" = 0 ] && [[ $WHY == "The case is in its file again"* ]] || fail "the case put back (exit $RC): $WHY"
  echo 'echo other' > "$FXWT/run.sh"; git -C "$FXWT" add -A
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" f.test.sh "$TRIMBACK"'
  [ "$RC" != 0 ] && [[ $WHY == "the change edits run.sh, which is not a test file of the list" ]] || fail "product code changed (exit $RC): $WHY"
}

# Bug: a Put back list edited to name a second case of the file was accepted, and so was a change that restored both.
t_trimbacktwo() {
  trimfixture
  jq -cn '{number: 8, title: "Put back the test case of f.test.sh", body: ("TRIM: " + ({back: [{file: "f.test.sh", whole: false, cases: ["new", "more"]}]} | tojson))}' > "$STUB/trimissue"
  fx_wt 'printf "t_new() {\n  :\n}\nt_more() {\n  :\n}\n" >> f.test.sh' run.sh 'echo run'
  trimrun 'fixproof c7 "$FXWT" "$(cat "$STUB/trimissue")" f.test.sh "$TRIMBACK"'
  [ "$RC" != 0 ] && [[ $WHY == "the TRIM line of the issue is not a list that Conveyor makes: TRIM: "* ]] || fail "a list of two cases (exit $RC): $WHY"
}
