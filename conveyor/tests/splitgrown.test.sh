#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"

splitretrywork() {
  slices on "$SPLIT2" "[$(big 7)]"
  portkept 7 c1-7 'build stopped' 'echo paid > src/app.sh'
  if [ "$1" = conflict ]; then
    echo other > "$R/src/app.sh" && git -C "$R" commit -qam other || fail "conflicting main"
  fi
  loop retry 7 >/dev/null || fail "retry of the kept card"
  fx_in 'cd "$R" || exit 1
    cardbuild() { git -C "$wt" show :src/app.sh > "$STUB/staged"; }
    card c2-7 7'
}

# A retry split before it applied the paid-for change, losing that work in every part.
t_splitkeptwork() {
  splitretrywork clean
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] && [ "$(cat "$STUB/staged")" = paid ] &&
    st 'select(.step == "split")' | jq -e '.result == "kept" and .split.why == "starts from the work of c1-7"' >/dev/null ||
    fail "retry split or lost the staged work: $(cat "$T/$CASE/run.out")"
}

# The presence of a patch alone must not suppress a split after a three-way conflict.
t_splitkeptconflict() {
  splitretrywork conflict
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] && [ ! -e "$STUB/staged" ] &&
    st 'select(.step == "split")' | jq -e '.result == "split" and (.split.filed | length) == 2' >/dev/null ||
    fail "unmergeable retry skipped the split: $(cat "$T/$CASE/run.out")"
}

# Each part used to get a fresh budget, ignoring the raised limit and earlier cards.
t_splitsharedusd() {
  local a b out
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off cardusd=2 issueusd=4 >/dev/null || fail "split rules"
  usdline c1-7 7 build 4
  kline c1-7 7 blocked blocked >> "$ST/cards.jsonl"
  loop retry 7 --usd 10 >/dev/null || fail "raise before splitting"
  fx_in 'splitcheck c2-7 7'
  read -r a b <<<"$(st 'select(.step == "split") | .split.cards | join(" ")')"
  [ "$RC" = 1 ] && [ -n "$a" ] && [ -n "$b" ] || fail "missing split cards: $(cat "$T/$CASE/run.out")"
  usdline "$a" 0 build 5
  kline "$b" 0 picked ok '{"noIssue":"Split part of #7"}' >> "$ST/cards.jsonl"
  usdline "$b" 0 build 1
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$b" main || fail "second part worktree"
  usdsession 0 "$b" fix
  [ ! -e "$STUB/sessions" ] && st 'select(.step == "blocked")' |
    jq -e --arg b "$b" '.card == $b and (.reason | contains("stopped at the dollar limit of issue #7 (raised for this issue): its cards spent $10 of $10"))' >/dev/null ||
    fail "part ignored the shared limit: $(cat "$T/$CASE/run.out") $(tail -1 "$ST/cards.jsonl")"
  out=$(loop retry 7 --usd 10 2>&1) && fail "retry ignored the parts' spend"
  [[ $out == *'spent $10 already'* ]] || fail "wrong refusal: $out"
}

# A raise on a filed part went to the part's number while its sessions read the parent's limit.
t_splitfiledusd() {
  local out
  setup '[]'
  kline c1-7 7 split split '{"repo":"main","split":{"filed":[8,9]}}' >> "$ST/cards.jsonl"
  usdline c1-9 9 build 4
  usdline c1-8 8 build 6
  kline c1-8 8 blocked blocked >> "$ST/cards.jsonl"
  out=$(loop retry 8 --usd 10 2>&1) && fail "raise ignored the sibling's spend"
  [[ $out == *'issue #7 spent $10 already'* ]] || fail "wrong refusal: $out"
  out=$(loop retry 8 --usd 12 2>&1) && [[ $out == *'limit of issue #7 is $12'* ]] &&
    jq -e '.usdraise == {"7":12}' "$ST/control.json" >/dev/null || fail "raise missed the parent: $out"
}

# A grown slice read the parent's limit but its own spending never counted toward it.
t_grownfiledusd() {
  setup '[{"number":8,"title":"slice","labels":[],"body":"Follow-up of #7: slice 1 of 2. Conveyor card c1-7 moved this part out of its change for #7, which grew."}]'
  loop control rules cardusd=off issueusd=25 >/dev/null || fail "issue limit"
  usdline c1-7 7 build 5
  kline c1-7 7 grown split '{"repo":"main","grown":{"mode":"on","files":5,"limit":3,"verdict":"split","why":"tests apart","filed":[8]}}' >> "$ST/cards.jsonl"
  usdline c1-8 8 build 20
  fx_in 'cd "$R" || exit 1
    cardbuild() { usdstop "$wt"; }
    card c2-8 8'
  grep -Fq 'limit of issue #7: its cards spent $25 of $25' "$T/$CASE/run.out" ||
    fail "grown slice escaped the parent limit: $(cat "$T/$CASE/run.out")"
}

splitlocalusd() {
  slices on "$SPLIT2" "[$(big 7)]"
  loop control rules splitissues=off >/dev/null || fail "split rules"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] && jq -e '.cards | length == 2' "$ST/testactions/cards.json" >/dev/null || fail "missing queued split"
}

# A sibling refused for lack of a decision reset the limit for the slice already given back.
t_splitpartialusd() {
  local a b c out
  splitlocalusd
  read -r a b <<<"$(st 'select(.step == "split") | .split.cards | join(" ")')"
  for c in "$a" "$b"; do
    kline "$c" 0 picked ok '{"noIssue":"Split part of #7"}' >> "$ST/cards.jsonl"
  done
  kline "$a" 0 blocked blocked >> "$ST/cards.jsonl"
  kline "$b" 0 blocked blocked '{"reason":"build: the session changed nothing and asks the owner: which file?"}' >> "$ST/cards.jsonl"
  out=$(loop retry 7 --usd 88 2>&1) && fail "retry ignored the owner's question"
  [[ $out == *'slice 2'*'--no-decision'*'stays at $88'* ]] &&
    jq -e '.usdraise["7"] == 88' "$ST/control.json" >/dev/null &&
    [ "$(st 'select(.step == "blocked") | .card')" = "$b" ] &&
    jq -se --arg a "$a" 'any(.card == $a and .step == "blocked")' "$ST/retried.jsonl" >/dev/null ||
    fail "partial retry lost the raise or moved the wrong slice: $out"
}

splitfiledactive() {
  local cards out n
  slices on "$SPLIT2" "[$(big 7)]"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] && n=$(st 'select(.step == "split") | .split.filed[0]') && [[ $n =~ ^[1-9][0-9]*$ ]] || fail "missing filed slices"
  if [ "$1" = queued ]; then
    st 'select(.step == "split") | .split.filed | map({number:.})' > "$ST/issues.json"
  else
    kline "c1-$n" "$n" picked ok >> "$ST/cards.jsonl"
  fi
  cards=$(cat "$ST/cards.jsonl")
  out=$(loop retry 7 --usd 88 2>&1) && [[ $out == *'no card was given back'* ]] &&
    jq -e '.usdraise["7"] == 88 and (.held | index(7) != null)' "$ST/control.json" >/dev/null &&
    [ "$cards" = "$(cat "$ST/cards.jsonl")" ] ||
    fail "retry 7 --usd 88 missed the $1 GitHub slice: $out"
}

# The closed umbrella hid a queued GitHub slice from retry --usd.
t_splitfiledqueuedusd() { splitfiledactive queued; }

# Checking only the queue misses a GitHub slice already picked.
t_splitfiledrunningusd() { splitfiledactive running; }

# A queued split used to refuse the raise because no slice was blocked.
t_splitqueuedusd() {
  local cards queue out
  splitlocalusd
  cards=$(cat "$ST/cards.jsonl")
  queue=$(cat "$ST/testactions/cards.json")
  out=$(loop retry 7 --usd 88 2>&1) && [[ $out == *'no card was given back'* ]] &&
    jq -e '.usdraise["7"] == 88 and (.held | index(7) != null)' "$ST/control.json" >/dev/null &&
    [ "$cards" = "$(cat "$ST/cards.jsonl")" ] && [ "$queue" = "$(cat "$ST/testactions/cards.json")" ] ||
    fail "retry 7 --usd 88 failed to raise the limit in place: $out"
}

# A part gone from the queue still spent its share before retry moved its lines.
t_splitlostusd() {
  local a=c20261201T000001-x-0 out
  setup "[$(big 7)]"
  kline c1-7 7 split split "$(jq -cn --arg repo "${R##*/}" --arg a "$a" '{repo:$repo,split:{cards:[$a],filed:[],verdict:"split"}}')" >> "$ST/cards.jsonl"
  usdline "$a" 0 build 5 "$ST/retried.jsonl"
  out=$(loop retry 7 --usd 5 2>&1) && fail "retry ignored the missing part"
  [[ $out == *'spent $5 already'* ]] || fail "missing part omitted from issue spend: $out"
}

# A modest issue that reached all three old limits should build without a judge call.
t_splitmodest() {
  slices on '{"verdict":"keep"}' "[$(big 7 area:a area:b area:c | jq -c '.body = "aa.sh bb.sh cc.sh dd.sh ee.sh ff.sh\n" + .body + "\n- fourth\n- fifth"')]"
  tune 'del(.split)'
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] &&
    st 'select(.step == "split")' | jq -e '.split.verdict == "under" and (.split.size | [.doneWhen,.files,.areas] == [5,7,3])' >/dev/null ||
    fail "splitcheck did not keep a modest issue under the default limits: $(st 'select(.step == "split")')"
}

# A slice over the limit used to go straight to filing. Check which answer reached both filed parts.
splitoversize() {
  local first second
  first=$(jq -c '.slices[1].doneWhen = ["a","b","c","d"]' <<<"$SPLIT2")
  second=$(jq -c --argjson n "$1" '.slices[1].doneWhen = ["red","blue","green","gold"][:$n]' <<<"$SPLIT2")
  splitseq on "$first" "$second"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] && [ "$(judged)" = 2 ] &&
    grep -q 'at most 3 Done-when items' "$STUB/p1" &&
    grep -q 'slice 2 (part two) has 4 Done-when items.*limit is 3' "$STUB/p2" &&
    jq -se --argjson a "$second" '. as $files | length == 2 and all(range(2); . as $i |
      ($a.slices[$i].doneWhen | map("- " + .) | join("\n")) as $items |
      $files[$i].body | contains("## Done when\n" + $items))' "$STUB/filed" ||
    fail "expected the second split after two calls, got $(judged) calls and exit $RC"
}

t_splitoversizefixed() {
  splitoversize 3
  st 'select(.step == "split")' | jq -e '.split.why == "two parts"' >/dev/null || fail "slice at limit flagged"
}

# A second overage must leave the split filed and identify the part in the final reason.
t_splitoversizetwice() {
  splitoversize 4
  st 'select(.step == "split")' | jq -e '.split.why | contains("slice 2 (part two) has 4 Done-when items")' >/dev/null ||
    fail "second overage missing from split reason"
}

# Split on must ask about the issue without asking again about the five staged files.
t_grownoff() {
  slices on '{"verdict":"keep","why":"one change"}' "[$(big 7)]"
  tune '.split.growFiles = 3'
  fx_wt "$FIVE" src/s1.sh 'main s1'
  fx_in 'splitcheck c7 7 && growcheck c7 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] &&
    st 'select(.step == "split" or .step == "grown")' | jq -se 'length == 1 and .[0].split.verdict == "keep"' >/dev/null ||
    fail "expected only the pre-build verdict, got $(judged) calls and exit $RC"
}

# Turning the judge off must not let a patch duplicate an open slice from a stopped filing.
t_grownoffbeside() {
  grownagain "" 'began c6 7 file "{\"replaces\":[],\"slices\":[{\"files\":[\"src/s1.sh\"]}]}" || exit 3
    CARDCTL="{\"rules\":{\"grown\":\"off\"}}"; ' '["src/s1.sh"]'
  [ "$RC" = 1 ] && [ "$(judged)" = 0 ] && grep -q 'Split grown changes' "$STUB/filed" &&
    st 'select(.step == "blocked")' | jq -e '.reason | contains("src/s1.sh")' >/dev/null ||
    fail "expected the earlier slice of src/s1.sh to block the patch with grown off (exit $RC)"
}

# Shadow must record the proposed split even with pre-build splitting off, without removing files.
t_grownshadow() {
  grown shadow
  fx_wt "$FIVE" src/s1.sh 'main s1'
  fx_in 'growcheck c7 7 "$FXWT" "$(big 7)" brief'
  [ "$RC" = 0 ] && [ ! -s "$STUB/filed" ] && [ "$(git -C "$FXWT" diff --cached --name-only | wc -l)" -eq 5 ] &&
    st 'select(.step == "grown")' | jq -e '.grown.mode == "shadow" and .grown.verdict == "split"' >/dev/null ||
    fail "expected a proposed split with the patch intact: $(grownwhy)"
}

# A late split used to drop three files from the patch and file a follow-up.
t_grownthree() {
  grownagain "$(jq -c '.core += [.slices[0].files[0]] | .slices[0].files |= .[1:]' <<<"$GROWN")" ""
  [ "$RC" = 0 ] && [ ! -s "$STUB/filed" ] && [ "$(git -C "$FXWT" diff --cached --name-only | wc -l)" -eq 5 ] &&
    st 'select(.step == "grown")' | jq -e '.result == "kept" and (.grown.why | contains("3 files"))' >/dev/null ||
    fail "three files should stay on the card: $(grownwhy)"
}

# Four files across two small slices must still split and keep the parent mockup.
t_splitmockupgrown() {
  grown on
  tune '.split.partFiles = 3'
  jq -c '.slices[0] as $s | .slices = [($s | .files |= .[:2]), ($s | .title = "second" | .files |= .[2:])]' <<<"$GROWN" > "$STUB/answer"
  fx_wt "$FIVE" src/s1.sh 'main s1'
  mkdir -p "$ST/mockups" && echo '<main>Cards</main>' > "$ST/mockups/7.html" || fail "store mockup"
  fx_in 'append "$(line c7 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"
    session() { echo "{}"; }
    checked() { :; }
    growcheck c7 0 "$FXWT" "$(big 0)" brief'
  [ "$RC" = 2 ] && grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    jq -e '.cards | length == 2 and all(.[]; .body | contains("Mockup: stored (inherited from #7)"))' "$ST/testactions/cards.json" >/dev/null \
    || fail "grown split lost the parent mockup (exit $RC): $(cat "$T/$CASE/run.out")"
}
