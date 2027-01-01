#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: when a split files its parts, splitoverlap() (lib/slices.sh) and pylib.releaseoverlap --split keep each
# slice's files in the split record and ## Files section. Only explicit waits order siblings. File overlap still
# orders parts against open queued or running parts of other splits and other running cards.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

SAME_ANS='{"verdict":"split","why":"two parts","slices":[{"title":"part one","files":["src/a.sh","src/b.sh"],"doneWhen":["one done"],"covers":[1,2]},{"title":"part two","files":["src/a.sh","src/c.sh"],"doneWhen":["two done"],"covers":[3]}]}'

. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"
overlapcards() {
  slices on "$1" "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck cards failed (exit $RC): $(cat "$T/$CASE/run.out")"
  read -r first second <<<"$(jq -r '[.cards[].id] | join(" ")' "$(nicards)")"
  [ -n "$second" ] && [ -n "$(st 'select(.step == "split")')" ] ||
    fail "split not recorded: $(tail -10 "$T/$CASE/run.out") $(tail -c 900 "$ST/cards.jsonl")"
}

# Sharing half the files used to turn a consumer into a serial build.
t_splitoverlapsamecards() {
  local first second contract='Part 1 owns src/a.sh. read(x) returns text or fails on empty input. Part 2 calls read.'
  overlapcards "$(jq -c --arg c "$contract" '.contract = $c' <<<"$SAME_ANS")"
  st 'select(.step == "split")' | jq -e '.split.slices[0].files == ["src/a.sh","src/b.sh"] and .split.slices[1].files == ["src/a.sh","src/c.sh"] and .split.slices[1].dependsOn == []' >/dev/null \
    || fail "cards split line missing files or dependsOn: $(st 'select(.step == "split")')"
  jq -e --arg c "$contract" '.cards | length == 2
    and (.[0].body | contains("## Files\n- src/a.sh\n- src/b.sh"))
    and (.[1].body | contains("## Files\n- src/a.sh\n- src/c.sh"))
    and all(.[]; .body | contains($c) and (contains("Depends on:") | not))
    and (.[0].id as $id | .[1].body | contains("Beside: \($id)"))' "$(nicards)" >/dev/null \
    || fail "missing files, contract or Beside, or a false build wait: $(cat "$(nicards)")"
  [ "$(nipick)" = "$first 0 false" ] && [ "$(nipick)" = "$second 0 false" ] ||
    fail "the consumer could not be picked while the producer was open: $(cat "$T/$CASE/run.out")"
}

# Removing a queued wait must not change either card after the picker has taken it.
t_splitpartdepends() {
  local first second out
  overlapcards "$(jq -c '.slices[1].dependsOn = []' <<<"$SPLIT2")"
  # A filing at the last write must not slip between the edit's read and write and be lost.
  fx_in 'eval "real_$(declare -f taput)"
    eval "real_$(declare -f stdb)"
    stdb() {
      real_stdb "$@" || return
      if [[ $1 == sync && $2 == "$TACARDS" ]]; then cat "$2" > "$STUB/synced"; fi
    }
    taput() {
      ( exec {lock}>&-
        flock() { command flock -n "$@"; }
        tcadd "" Other "other body" held > "$STUB/other" 2>&1 && exit 4
        grep -q "could not be locked" "$STUB/other"
      ) || return 1
      real_taput "$@"
    }
    depends '"$second"' add '"$first"
  [ "$RC" = 0 ] && [ -s "$STUB/other" ] || fail "a concurrent filing could be overwritten: $(cat "$T/$CASE/run.out" "$STUB/other")"
  jq -e --arg id "$first" '.cards[1].body | contains("Depends on: \($id)\n\n## Done when")' "$STUB/synced" >/dev/null ||
    fail "the added wait was not synced or broke the blank line needed to amend the part"
  [ "$(nipick)" = "$first 0 false" ] && [ -z "$(nipick)" ] || fail "the explicit wait did not hold part two"
  out=$(loop control depends "$second" remove "$first" 2>&1) || fail "cannot remove the sibling wait ($?): $out $(cat "$(nicards)")"
  jq -e '.cards[1].body | (contains("Depends on:") | not) and contains("## Done when\n- two done")' "$(nicards)" >/dev/null ||
    fail "removing the wait left the line or lost the part's work"
  [ "$(nipick | tail -1)" = "$second 0 false" ] || fail "picker ignored the edit: $(cat "$T/$CASE/run.out")"
  out=$(loop control depends "$second" remove "$first" 2>&1) && fail "edited a running part"
  [[ $out == *"already picked"* ]] || fail "wrong running refusal: $out"
  fx_in 'record '"$second"' 0 landed ok "{}"'
  out=$(loop control depends "$second" remove "$first" 2>&1) && fail "edited a landed part"
  [[ $out == *"already picked"* ]] || fail "wrong landed refusal: $out"
}

overlaplanding() {
  overlapcards "$(jq -c '.slices[1].landsAfter = [1]' <<<"$SAME_ANS")"
  G=$STUB sandboxstubs
  printf '%s\n' 'USER-VISIBLE: no' 'DONE-WHEN: D1 holds' 'VERDICT: GO' > "$STUB/codex-answer"
  [ "$(nipick)" = "$first 0 false" ] && [ "$(nipick)" = "$second 0 false" ] || fail "landing wait held the build: $(cat "$T/$CASE/run.out") $(cat "$(nicards)")"
  jq -cn '{type:"result",is_error:false,result:"## Done when\nD1 met: a.txt contains two",usage:{input_tokens:10,output_tokens:5}}' > "$STUB/claude-usage"
}

# Only the real card shows whether review precedes the wait and Test follows the fit on the newer main.
t_splitlandafter() {
  local first second
  overlaplanding
  fx_in 'first='"$first"' second='"$second"'
    cd "$R" || exit 1
    eval "real_$(declare -f pushgatelive)"
    pushgatelive() {
      real_pushgatelive "$@" || return 1
      [[ $2 == "Waiting for $first to land" ]] || return 0
      [[ $(offcap "$$ $second") == "1 1 "* ]] || exit 4
      shutends "$second" land || exit 7
      git -C "$R" commit -qm producer --allow-empty || exit 5
      record "$first" 0 landed ok "{\"sha\":\"$(git -C "$R" rev-parse HEAD)\"}"
    }
    eval "real_$(declare -f cardtest)"
    cardtest() {
      [ "$(git -C "$wt" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ] || exit 6
      real_cardtest "$@"
    }
    card "$second" 0'
  jq -se --arg a "$first" --arg b "$second" '
    [.[] | if .card == $a and .step == "landed" then "producer" elif .card == $b then .step else empty end]
    | index("build") < index("review") and index("review") < index("producer") and index("producer") < rindex("test")
      and rindex("test") < index("landed") and contains(["build","review","producer","test","landed"])' "$ST/cards.jsonl" >/dev/null ||
    fail "landing wait lost review, slot release, Stop or landing order ($RC): $(st '[.step,.result,.reason] | @tsv') $(tail -15 "$T/$CASE/run.out")"
}

t_splitlandfailed() {
  local first second
  overlaplanding
  fx_in 'cd "$R" && record '"$first"' 0 blocked ok "{\"reason\":\"build failed\"}" && card '"$second"' 0'
  grep -qF "$first ended without landing" <<<"$(st 'select(.step == "blocked" and .card == "'"$second"'") | .reason')" ||
    fail "a failed producer did not block the consumer ($RC): $(st '[.step,.result,.reason] | @tsv') $(tail -15 "$T/$CASE/run.out")"
  fx_in 'tcfirst "$(jq -c .cards "$TACARDS")" "$(stdb ask issue cards 0)" null'
  [ "$RC" = 0 ] && ! grep -qF "$second" "$T/$CASE/run.out" || fail "the picker would retry the consumer before the producer was fixed"
}

# A second rewrite of the same function keeps the judge's explicit wait, even on GitHub.
t_splitoverlapsameissues() {
  slices on "$(jq -c '.slices[1] += {dependsOn:[1],doneWhen:["Rewrite read again","Check read"]}' <<<"$SAME_ANS")" "[$(big 8)]"
  fx_in 'splitcheck c1-8 8'
  [ "$RC" = 1 ] || fail "splitcheck issues failed (exit $RC): $(cat "$T/$CASE/run.out")"
  st 'select(.step == "split")' | jq -e '.split.slices[0].files == ["src/a.sh","src/b.sh"] and .split.slices[1].files == ["src/a.sh","src/c.sh"] and .split.slices[1].dependsOn == [1]' >/dev/null \
    || fail "issues split line missing files or dependsOn: $(st 'select(.step == "split")')"
  jq -se 'length == 2
    and (.[0].body | contains("## Files\n- src/a.sh\n- src/b.sh"))
    and (.[1].body | contains("## Files\n- src/a.sh\n- src/c.sh"))
    and (.[0].number as $n | .[1].body | split("\n") | index("Depends on: #\($n)") != null)' "$STUB/filed" >/dev/null \
    || fail "filed issue bodies missing ## Files or Depends on: $(cat "$STUB/filed")"
  : > "$STUB/list-filed"
  fx_in 'growopen 8'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[]' ] \
    || fail "growopen misclassified regular split parts with ## Files: $(cat "$T/$CASE/run.out")"

  # Only the open dependency outside the split warrants a notice, even on an owner's release.
  local part out
  part=$(jq -sr '.[1].number' "$STUB/filed")
  jq -s '.[1].body += "\nEdit a.test.sh and src/app.sh\nDepends on: #9\nDepends on: #10" |
    .[2].body = "Edit src/app.sh and a.test.sh"' "$STUB/filed" <(issue 9 2026-01-01) > "$STUB/issues.json"
  issue 10 2026-01-02 | jq -s '.' > "$STUB/closed-issues.json"
  rm "$STUB/list-filed"
  loop control hold "$part" || fail "hold part"
  out=$(loop control release "$part" 2>&1) || fail "wait stopped release: $out"
  [[ $(grep -c 'waits for #' <<<"$out") == 1 && $out == *"#$part waits for #9."*'Beside: #9 <reason>'*'a.test.sh, src/app.sh.'* ]] \
    || fail "expected only the external open wait with both files: $out"
}

# Bug caught (#4685): a new part overlapping queued parts of another issue's split got no Depends on line and was picked
# side by side; when overlapping multiple parts of one split, it must get at most one Depends on for the last in order.
t_splitoverlapother() {
  local a1='{"verdict":"split","why":"s6","slices":[{"title":"s6p1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1]},{"title":"s6p2","files":["src/b.sh","src/c.sh"],"doneWhen":["d2","d3"],"covers":[2,3],"dependsOn":[1]}]}'
  local a2='{"verdict":"split","why":"s7","slices":[{"title":"s7p1","files":["src/a.sh","src/b.sh","src/c.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"s7p2","files":["src/d.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  slices on "$a1" "[$(big 6), $(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  fx_in 'splitcheck c1-6 6'
  [ "$RC" = 1 ] || fail "splitcheck #6 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  local p1 p2 s1 s2 got
  read -r p1 p2 <<<"$(jq -r '[.cards[].id] | join(" ")' "$ST/testactions/cards.json")"
  printf '%s\n' "$a2" > "$STUB/answer"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck #7 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  read -r s1 s2 <<<"$(jq -r '.cards[2:4] | map(.id) | join(" ")' "$ST/testactions/cards.json")"
  jq -e --arg p1 "$p1" --arg p2 "$p2" --arg s1 "$s1" '
    (.cards[] | select(.id == $s1) | .body) as $b
    | (($b | split("\n") | index("Depends on: \($p2)")) != null)
      and (($b | contains($p1)) | not)' "$ST/testactions/cards.json" >/dev/null \
    || fail "s7p1 should wait only on s6p2 ($p2), not s6p1 ($p1): $(jq --arg s1 "$s1" '.cards[] | select(.id == $s1) | .body' "$ST/testactions/cards.json")"
  fx_in 'LOCKHELD="" TCPROBE=id testpick "[]" | sed -n "s/^c:\([^ ]*\) .*/\1/p" | sort | tr "\n" " "'
  got=$(cat "$T/$CASE/run.out")
  [[ $got == *"$p1"* && $got == *"$s2"* && $got != *"$s1"* ]] \
    || fail "testpick should offer $p1 and $s2 but hold back $s1: '$got'"
}

# Bug caught (#4685): a small overlap (< 50% of smaller set) should add Beside: <ref> both change <files> and allow
# the new part to be picked at once.
t_splitoverlapbeside() {
  local ans='{"verdict":"split","why":"small","slices":[{"title":"p1","files":["src/a.sh","src/b.sh","src/c.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["src/a.sh","src/d.sh","src/e.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  slices on "$ans" "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck #7 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  local p1 p2 got
  read -r p1 p2 <<<"$(jq -r '[.cards[].id] | join(" ")' "$ST/testactions/cards.json")"
  jq -e --arg p1 "$p1" --arg p2 "$p2" '
    (.cards[] | select(.id == $p2) | .body) as $b
    | (($b | split("\n") | index("Beside: \($p1) both change src/a.sh")) != null)
      and (($b | contains("Depends on:")) | not)' "$ST/testactions/cards.json" >/dev/null \
    || fail "p2 should have Beside for src/a.sh and no Depends on: $(cat "$ST/testactions/cards.json")"
  fx_in 'LOCKHELD="" TCPROBE=id testpick "[]" | sed -n "s/^c:\([^ ]*\) .*/\1/p" | sort | tr "\n" " "'
  got=$(cat "$T/$CASE/run.out")
  [[ $got == *"$p1"* && $got == *"$p2"* ]] \
    || fail "both p1 ($p1) and p2 ($p2) should be pickable at once with Beside: '$got'"
}

# Bug caught (#4685): within one split, slice 3 waiting on slice 1 through slice 2 got a redundant line for slice 1.
t_splitoverlaptransitivesame() {
  local same='{"verdict":"split","why":"chain","slices":[{"title":"s1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1]},{"title":"s2","files":["src/c.sh"],"doneWhen":["d2"],"covers":[2],"dependsOn":[1]},{"title":"s3","files":["src/a.sh","src/b.sh"],"doneWhen":["d3"],"covers":[3],"dependsOn":[2]}]}'
  slices on "$same" "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck same chain failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.[0].id as $s1 | .[1].id as $s2 | .[2].body as $b
    | (($b | split("\n") | index("Depends on: \($s2)")) != null)
      and (($b | contains($s1)) | not)
      and (($b | contains("Beside:")) | not)' <<<"$(jq -c .cards "$ST/testactions/cards.json")" >/dev/null \
    || fail "s3 got a redundant line for s1: $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685): across splits, a part already waiting on another split's p1 through s1 and p2 got a second line.
t_splitoverlaptransitivecross() {
  local a6='{"verdict":"split","why":"s6","slices":[{"title":"p1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["src/c.sh"],"doneWhen":["d2"],"covers":[3],"dependsOn":[1]}]}'
  local a7='{"verdict":"split","why":"s7","slices":[{"title":"s1","files":["src/c.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"s2","files":["src/a.sh","src/b.sh"],"doneWhen":["d2"],"covers":[3],"dependsOn":[1]}]}'
  slices on "$a6" "[$(big 6), $(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  fx_in 'splitcheck c1-6 6'
  [ "$RC" = 1 ] || fail "splitcheck #6 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  local p1 p2 s1 s2
  read -r p1 p2 <<<"$(jq -r '[.cards[].id] | join(" ")' "$ST/testactions/cards.json")"
  printf '%s\n' "$a7" > "$STUB/answer"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck #7 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  read -r s1 s2 <<<"$(jq -r '.cards[2:4] | map(.id) | join(" ")' "$ST/testactions/cards.json")"
  jq -e --arg p1 "$p1" --arg p2 "$p2" --arg s1 "$s1" --arg s2 "$s2" '
    (.[] | select(.id == $s1) | .body) as $b1
    | (.[] | select(.id == $s2) | .body) as $b2
    | (($b1 | split("\n") | index("Depends on: \($p2)")) != null)
      and (($b2 | split("\n") | index("Depends on: \($s1)")) != null)
      and (($b2 | contains($p1)) | not)
      and (($b2 | contains("Beside:")) | not)' <<<"$(jq -c .cards "$ST/testactions/cards.json")" >/dev/null \
    || fail "cross-split transitive chain added redundant line: $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685): *.md and test files must not count toward overlap; held, shut and landed parts are left out; an
# unreadable running card logs one line naming the card and the split proceeds.
t_splitoverlapfilters() {
  local h badcard=c20261201T000099-ex-0
  slices on '{"verdict":"split","why":"docs","slices":[{"title":"p1","files":["docs/a.md","conveyor/tests/a.test.sh","src/one.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["docs/a.md","conveyor/tests/a.test.sh","src/two.sh"],"doneWhen":["d2"],"covers":[3]}]}' "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  h=$(git -C "$R" rev-parse HEAD) || fail "head"
  mkdir -p "$ST/testactions"
  jq -cn '{cards: [
    {id: "c20261201T000001-ex-0", card: null, held: true, title: "held", label: "Split part of #6", body: "Follow-up of #6: slice 1 of 3.\n\n## Files\n- src/one.sh"},
    {id: "c20261201T000002-ex-0", card: "c20261201T000002-ex-0", title: "shut", label: "Split part of #6", body: "Follow-up of #6: slice 2 of 3.\n\n## Files\n- src/one.sh"},
    {id: "c20261201T000003-ex-0", card: "c20261201T000003-ex-0", title: "landed", label: "Split part of #6", body: "Follow-up of #6: slice 3 of 3.\n\n## Files\n- src/one.sh"}
  ]}' > "$ST/testactions/cards.json" || fail "cards.json"
  fx_in 'append "$(line c20261201T000002-ex-0 0 closed ok "{\"reason\":\"$OWNSHUT\"}")"
    append "$(line c20261201T000003-ex-0 0 landed ok "{\"sha\":\"'"$h"'\"}")"
    append "$(line '"$badcard"' 0 worktree ok "{}")"
    splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck should proceed despite unreadable card (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qF "$badcard" "$T/$CASE/run.out" || fail "log did not name unreadable card $badcard: $(cat "$T/$CASE/run.out")"
  jq -e '.cards[3:5] | all((.body | contains("Depends on:")) | not) and all((.body | contains("Beside:")) | not)' "$ST/testactions/cards.json" >/dev/null \
    || fail "docs/tests or held/shut/landed parts caused an overlap line: $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685): a running (non-split) card's worktree changes were invisible when a split filed its parts.
t_splitoverlaprunning() {
  local rc_large=c20261201T000010-ex-0 rc_small=c20261201T000011-ex-0
  local ans='{"verdict":"split","why":"run","slices":[{"title":"p1","files":["src/large.sh","src/p1.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["src/small.sh","src/p2.sh","src/p3.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  slices on "$ans" "[$(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  mkdir -p "$R/src" && printf '1\n' > "$R/src/large.sh" && printf '1\n' > "$R/src/small.sh" && printf '1\n' > "$R/src/other1.sh" && printf '1\n' > "$R/src/other2.sh" \
    && git -C "$R" add src && git -C "$R" commit -qm files || fail "commit files"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$rc_large" HEAD || fail "wt large"
  printf 'changed\n' > "$T/$CASE/cards/$rc_large/src/large.sh"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$rc_small" HEAD || fail "wt small"
  printf 'changed\n' > "$T/$CASE/cards/$rc_small/src/small.sh"
  printf 'changed\n' > "$T/$CASE/cards/$rc_small/src/other1.sh"
  printf 'changed\n' > "$T/$CASE/cards/$rc_small/src/other2.sh"
  fx_in 'append "$(line '"$rc_large"' 0 worktree ok "{}")"
    append "$(line '"$rc_small"' 0 worktree ok "{}")"
    splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e --arg rl "$rc_large" --arg rs "$rc_small" '
    (.cards[0].body | split("\n") | index("Depends on: \($rl)")) != null
    and (.cards[1].body | split("\n") | index("Beside: \($rs) both change src/small.sh")) != null' "$ST/testactions/cards.json" >/dev/null \
    || fail "running card worktree overlap lines missing: $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685, E1): across three overlapping splits (#6, #8 waiting on #6, #9 overlapping both), ascending
# parent order added #6's part before #8's without pruning transitive entries from ext_deps.
t_splitoverlaptransitivethree() {
  local a6='{"verdict":"split","why":"s6","slices":[{"title":"p1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["src/x.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  local a8='{"verdict":"split","why":"s8","slices":[{"title":"q1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"q2","files":["src/y.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  local a9='{"verdict":"split","why":"s9","slices":[{"title":"r1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"r2","files":["src/z.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  slices on "$a6" "[$(big 6), $(big 8), $(big 9)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control rule"
  fx_in 'splitcheck c1-6 6'
  [ "$RC" = 1 ] || fail "splitcheck #6 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  printf '%s\n' "$a8" > "$STUB/answer"
  fx_in 'splitcheck c1-8 8'
  [ "$RC" = 1 ] || fail "splitcheck #8 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  printf '%s\n' "$a9" > "$STUB/answer"
  fx_in 'splitcheck c1-9 9'
  [ "$RC" = 1 ] || fail "splitcheck #9 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  local p1 q1 r1
  read -r p1 q1 r1 <<<"$(jq -r '[.cards[0].id, .cards[2].id, .cards[4].id] | join(" ")' "$ST/testactions/cards.json")"
  jq -e --arg p1 "$p1" --arg q1 "$q1" --arg r1 "$r1" '
    (.cards[] | select(.id == $q1) | .body | split("\n") | index("Depends on: \($p1)") != null)
    and ((.cards[] | select(.id == $r1) | .body) as $b
      | ($b | split("\n") | index("Depends on: \($q1)") != null)
        and (($b | contains($p1)) | not))' "$ST/testactions/cards.json" >/dev/null \
    || fail "r1 ($r1) should wait only on q1 ($q1), not transitively on p1 ($p1): $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685, E2): seats-<issue> spend records and ended whole-<parent> review records were treated as running
# cards, making new split parts wait on held or shut issues.
t_splitoverlapnonrunning() {
  local ans='{"verdict":"split","why":"s9","slices":[{"title":"p1","files":["src/a.sh","src/b.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["src/c.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  local i5 i6 i10
  i5=$(jq -cn '{number: 5, title: "held", body: "Change src/a.sh.", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  i6=$(jq -cn '{number: 6, title: "whole done", body: "Change src/b.sh.", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  i10=$(jq -cn '{number: 10, title: "shut part", body: "Follow-up of #8: slice 1 of 2.\n\n## Files\n- src/c.sh", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  slices on "$ans" "[$i5, $i6, $i10, $(big 9)]"
  mkdir -p "$R/src" && printf '1\n' > "$R/src/a.sh" && printf '1\n' > "$R/src/b.sh" && printf '1\n' > "$R/src/c.sh" \
    && git -C "$R" add src && git -C "$R" commit -qm files || fail "commit files"
  jq -c '.rules.splitissues = false | .held = [5]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control"
  fx_in 'append "$(line seats-5 5 seats ok "{}")"
    append "$(line whole-6 6 whole kept "{}")"
    append "$(line c20261201T000010-ex-10 10 closed ok "{\"reason\":\"$OWNSHUT\"}")"
    append "$(line seats-10 10 seats ok "{}")"
    splitcheck c1-9 9'
  [ "$RC" = 1 ] || fail "splitcheck #9 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.cards | length == 2 and all((.body | contains("Depends on:")) | not) and all((.body | contains("Beside:")) | not)' "$ST/testactions/cards.json" >/dev/null \
    || fail "seats/whole/shut records caused an overlap line: $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685, E3): Pool 2 checked only active cards.jsonl, not archive/ended.jsonl, so an archived shut split
# part issue stayed in Pool 2 and blocked new overlapping splits forever.
t_splitoverlaparchivedshut() {
  local ans='{"verdict":"split","why":"s7","slices":[{"title":"p1","files":["src/a.sh"],"doneWhen":["d1"],"covers":[1,2]},{"title":"p2","files":["src/x.sh"],"doneWhen":["d2"],"covers":[3]}]}'
  local i10
  i10=$(jq -cn '{number: 10, title: "archived shut part", body: "Follow-up of #6: slice 1 of 2.\n\n## Files\n- src/a.sh", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  slices on "$ans" "[$i10, $(big 7)]"
  jq -c '.rules.splitissues = false' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "control"
  mkdir -p "$ST/archive"
  fx_in 'line c20261201T000010-ex-10 10 closed ok "{\"reason\":\"$OWNSHUT\"}" >> "$ST/archive/ended.jsonl"
    splitcheck c1-7 7'
  [ "$RC" = 1 ] || fail "splitcheck #7 failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.cards | length == 2 and all((.body | contains("Depends on:")) | not) and all((.body | contains("Beside:")) | not)' "$ST/testactions/cards.json" >/dev/null \
    || fail "archived shut split part #10 caused an overlap line: $(cat "$ST/testactions/cards.json")"
}

# Bug caught (#4685, E4): resuming an interrupted split overwrote graph[my_ref] with only intra-split dependsOn,
# discarding external Depends on lines already on a previously filed slice (#101 -> #200).
t_splitoverlapresumeext() {
  local i101 i200 sl
  i101=$(jq -cn '{number: 101, title: "s1", body: "Follow-up of #7: slice 1 of 2.\n\n## Files\n- src/x.sh\n\nDepends on: #200", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  i200=$(jq -cn '{number: 200, title: "other", body: "Follow-up of #6: slice 1 of 2.\n\n## Files\n- src/a.sh\n- src/b.sh", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  sl='[{"title":"s1","files":["src/x.sh"],"doneWhen":["d1"],"covers":[1],"dependsOn":[]},{"title":"s2","files":["src/a.sh"],"doneWhen":["d2"],"covers":[2],"dependsOn":[1]}]'
  slices on "$SPLIT2" "[$i101, $i200, $(big 7)]"
  fx_in "splitoverlap c2-7 7 issues '$sl' '[101,null]' '[]'"
  [ "$RC" = 0 ] || fail "splitoverlap failed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.lines[1] == {deps: [], beside: []}' "$T/$CASE/run.out" >/dev/null \
    || fail "resumed slice 2 got a redundant line for #200 already on #101: $(cat "$T/$CASE/run.out")"
}

# Bug caught (#4685, E5): empty control dict skipped adopted(), failing open on outsider-opened issues when ctl failed
# (and reading ["held"] directly would KeyError on an owner-only list when adopted() omits held).
t_splitoverlapemptyctl() {
  local out_iss own_iss sl
  out_iss=$(jq -cn '{number: 20, title: "outsider", body: "Follow-up of #6: slice 1 of 2.\n\n## Files\n- src/a.sh", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "CONTRIBUTOR"}')
  own_iss=$(jq -cn '{number: 21, title: "owner", body: "Follow-up of #6: slice 1 of 2.\n\n## Files\n- src/b.sh", milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}')
  sl='[{"title":"s1","files":["src/a.sh"],"doneWhen":["d1"],"covers":[1],"dependsOn":[]}]'
  slices on "$SPLIT2" "[$out_iss]"
  fx_in "ctl() { return 1; }; splitoverlap c1-7 7 issues '$sl' '[]' '[]' 2>'$T/$CASE/err'"
  [ "$RC" = 0 ] || fail "splitoverlap with failing ctl and outsider issue failed (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/err")"
  jq -e '.lines[0] == {deps: [], beside: []}' "$T/$CASE/run.out" >/dev/null \
    || fail "outsider-opened #20 was not held when ctl failed: $(cat "$T/$CASE/run.out")"
  grep -qF "manual holds not excluded" "$T/$CASE/err" \
    || fail "missing warning when ctl failed: $(cat "$T/$CASE/err")"
  printf '[%s]\n' "$own_iss" > "$STUB/issues.json"
  fx_in "ctl() { return 1; }; splitoverlap c1-7 7 issues '$sl' '[]' '[]' 2>'$T/$CASE/err'"
  [ "$RC" = 0 ] || fail "splitoverlap with failing ctl and owner-only issue failed (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/err")"
  jq -e '.lines[0] == {deps: [], beside: []}' "$T/$CASE/run.out" >/dev/null \
    || fail "owner-only splitoverlap with failing ctl returned unexpected result: $(cat "$T/$CASE/run.out")"
}
