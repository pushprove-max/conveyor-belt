#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Branch retention and entry marks after a self-heals landing.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Run through the worker pool and landing. Only the real handoff can show which tree the check saw.
hfl_run() {
  local i
  setup '[]'
  for i in a b c; do
    printf '# old\necho ok\n' > "$R/$i.sh"
    jq -cn --arg i "$i" '{id:("h-"+$i),finding:($i+".sh:1: the comment is wrong"),effect:"cleanup",why:"w",time:"2026-12-01T00:00:00Z"}' >> "$ST/selfheals.jsonl"
  done
  git -C "$R" add a.sh b.sh c.sh && git -C "$R" commit -qm src || fail "no files"
  echo "$1" > "$STUB/mode"
  echo "$ST/healsfix.json" > "$STUB/record"
  mkfifo "$STUB/gate" || fail "no gate"
  cat > "$STUB/check" <<'EOF'
set -e
test -n "$CONVEYOR_TEST_SLOT"
grep -l '^# new' a.sh b.sh c.sh | paste -sd, - >> "$STUB/checked"
case $(cat "$STUB/mode") in
  bad) if grep -q '^# new' b.sh; then echo "b broke the build"; exit 1; fi ;;
  red) if [ -f broken ]; then echo "broken build"; exit 1; fi ;;
  reject) if grep -q '^# new' a.sh b.sh c.sh; then echo "invalid edit"; exit 1; fi ;;
  stopcheck)
    if [ "$(tail -1 "$STUB/checked")" = a.sh ]; then kill -TERM "$(jq -er .pid "$(<"$STUB/record")")"; fi
    if grep -q '^# new' b.sh; then exit 1; fi ;;
esac
EOF
  tune '.test.checkCommand = "bash \"$STUB/check\""'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/healscheck.sh" && . "$HERE/lib/healsproof.sh" && . "$HERE/lib/healsfix.sh" || exit 9
    declare -F treecheck >/dev/null || . "$HERE/lib/donewhen.sh"
    declare -F lintsize >/dev/null || . "$HERE/lib/lint.sh"
    # Read every published record as the Board can, before the last pass restores the totals.
    mv() {
      command mv "$@" || return 1
      if [ "${!#}" = "$HEALSFIX" ]; then jq -c . "$HEALSFIX" >> "$STUB/history"; fi
    }
    healsrun() {
      local i v=FIXED mode
      i=$(jq -r .id "$3.in") mode=$(cat "$STUB/mode")
      if [[ $3 == */judge.* ]]; then
        v=CORRECT
        if [[ $i == h-a && $mode == retry ]]; then
          printf "# moved\necho ok\n" > "$MAIN/a.sh" && git -C "$MAIN" commit -qam moved || exit 1
        elif [[ $i == h-a && $mode == red ]]; then
          touch "$MAIN/broken" && git -C "$MAIN" add broken && git -C "$MAIN" commit -qm broken || exit 1
        fi
        if [[ $mode == slow && $i == h-b ]]; then v=MISSED; fi
      else
        if [[ $mode == stopfix ]]; then
          if [[ $i == h-a ]]; then kill -TERM "$(jq -er .pid "$HEALSFIX")"; fi
          read -rt 20 _ <>"$STUB/gate"
          exit 1
        fi
        if [[ $mode == slow ]]; then
          exec 7<>"$STUB/gate"
          if [[ $3 == */second.* && $i == h-b ]]; then echo ready >&7; fi
          if [[ $i == h-a && $3 != */second.* ]]; then
            read -rt 15 -u 7 && echo early > "$STUB/order"
          fi
        fi
        printf "# new\necho ok\n" > "$2/${i#h-}.sh"
      fi
      echo "$i $v: updated comment" > "$3.ans"
    }
    healsfixstart && flock -w 90 "$HEALSCHECKLOCK" true'
  local state=done
  [[ $1 != stop* ]] || state=stopped
  [ "$RC" = 0 ] && jq -e --arg state "$state" '.state==$state' "$ST/healsfix.json" >/dev/null ||
    fail "run failed: $(cat "$T/$CASE/run.out" "$ST/healsfix.log")"
}
# An empty passing subset must not discard paid fixes as a successful no-op.
hfl_kept() {
  local br
  br=$(jq -er 'select(.counts.open==3) | .landing[0] | select(.landed==false) | .branch' "$ST/healsfix.json") &&
    git -C "$R" grep -q "^# new" "$br" -- a.sh || fail "failed landing lost its branch: $(cat "$ST/healsfix.json")"
}
t_healsfixreject() {
  hfl_run reject
  hfl_kept
  jq -se 'length==3 and all(.[]; .fix.why|contains("invalid edit"))' "$ST/selfheals.jsonl" || fail "lost individual check errors"
}
# A failing main must stop the split before any subset is blamed.
t_healsfixred() {
  hfl_run red
  hfl_kept
  [ "$(wc -l < "$STUB/checked")" -eq 2 ] && [ -z "$(tail -1 "$STUB/checked")" ] &&
    jq -e '.landing[0].reason | contains("on main without the fixes") and contains("broken build")' "$ST/healsfix.json" ||
    fail "split on broken main: $(cat "$STUB/checked" "$ST/healsfix.json")"
}
# TERM during the first half must prevent a check of the other half.
t_healsfixstopcheck() {
  hfl_run stopcheck
  hfl_kept
  [ "$(tail -1 "$STUB/checked")" = a.sh ] || fail "checks continued after stop: $(cat "$STUB/checked")"
}
# A worker stopped inside its first session must still publish the interval.
t_healsfixstopfix() {
  hfl_run stopfix
  jq -e '.steps[0] | .sessionSec>0 and (.started|fromdate)<=(.ended|fromdate)' "$ST/healsfix.json" ||
    fail "stop lost fixer time: $(cat "$ST/healsfix.json")"
}
# The last pass must never publish its local counts over those of earlier steps.
t_healsfixprogress() {
  hfl_run retry
  jq -se '[.[] | select(.state=="running" and .landing[0].landed) | .steps] |
    any(.[]; .[3].done==1) and all(.[]; .[0].done==3 and .[1].done==3 and .[2].done==3 and .[3].done<=.[3].of)' "$STUB/history" ||
    fail "retry reset step counts: $(jq -c .steps "$STUB/history")"
}
t_healsfixcombined() {
  hfl_run good
  [ "$(cat "$STUB/checked")" = a.sh,b.sh,c.sh ] && [ ! -s "$ST/selfheals.jsonl" ] ||
    fail "project checks ran per file or missed the landing: $(cat "$STUB/checked" "$ST/healsfix.json" "$ST/healsfix.log")"
}
t_healsfixsplit() {
  hfl_run bad
  jq -se 'length==1 and .[0].id=="h-b" and .[0].fix.result=="open" and (.[0].fix.why|contains("b broke the build"))' "$ST/selfheals.jsonl" &&
    [ "$(git -C "$R" diff --name-only main^ main)" = $'a.sh\nc.sh' ] && [ "$(tail -1 "$STUB/checked")" = a.sh,c.sh ] ||
    fail "bad file blocked clean files or lost its reason: $(cat "$ST/selfheals.jsonl" "$STUB/checked" "$ST/healsfix.log")"
}
t_healsfixearly() {
  hfl_run slow
  [ -s "$STUB/order" ] && jq -e '.counts.secondLanded==1' "$ST/healsfix.json" >/dev/null ||
    fail "slow fixer blocked another file after its judge: $(cat "$ST/healsfix.json" "$ST/healsfix.log")"
}

# A parser drops tool instructions along with ordinary comments, so code equality alone let them change.
t_healsfixtools() {
  local dir=$T/$CASE token why
  mkdir -p "$dir" || fail "no proof folder"
  . "$SRC/lib/healsproof.sh" || fail "no comment proof"
  for token in @ts- eslint- prettier-ignore biome-ignore 'v8 ignore' 'c8 ignore' 'istanbul ignore' shellcheck noqa 'type: ignore' lint- gitleaks:allow SPDX-; do
    printf '# %s old\n# text\ntrue\n' "$token" > "$dir/old"
    printf '# %s new\n# text\ntrue\n' "$token" > "$dir/new"
    if why=$(healsproof f.sh "$dir/old" "$dir/new") || [[ $why != *'tool instruction'* ]]; then fail "changed $token passed or had the wrong reason: $why"; fi
  done
  printf '# text\ntrue\n' > "$dir/plain"
  ! healsproof f.sh "$dir/new" "$dir/plain" >/dev/null || fail "removed instruction passed"
  ! healsproof f.sh "$dir/plain" "$dir/new" >/dev/null || fail "added instruction passed"
  printf '# SPDX- new\n# better text\ntrue\n' > "$dir/old"
  healsproof f.sh "$dir/old" "$dir/new" || fail "ordinary comment beside a tool instruction failed"
}

# Bug it catches: healsfixland() removed a step's branch whether its landing passed or failed, so the change of a failed
# landing, paid for and graded correct, was in no branch. Run aaaa… lands while its record is not running (land-branch
# refuses it: the landing fails); run bbbb… lands the same change; run cccc… has it again, which main holds now
# (land-branch: nothing to land), so its branch goes too and its entry is fixed, with nothing: true.
# Bug it also catches: run cccc… was recorded with main's tip as its sha, so its entry's why said "landed in" a commit
# this run did not make, and the Board counted a commit on main; now it has no sha and the mark nothing.
t_healsfixkeep() {
  setup '[]'
  mkdir -p "$R/src" && printf '%s\n' '# adds two' 'echo $((1 + 1))' > "$R/src/a.sh" && git -C "$R" add src && git -C "$R" commit -qm 'src' \
    || fail "main's src could not be committed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healsfix.sh" || exit 9
    export CONVEYOR_CARDS=$T/$CASE/cards; exec {HFLOCK}> /dev/null
    w=$T/$CASE/w sha=$(git -C "$MAIN" rev-parse HEAD); mkdir -p "$w/j" && echo src/a.sh > "$w/files" && echo src/a.sh > "$w/judgeok" \
      && git -C "$MAIN" worktree add -q --detach "$w/wt.0" "$sha" && printf "%s\n" "# prints two" "echo \$((1 + 1))" > "$w/wt.0/src/a.sh" \
      && git -C "$w/wt.0" add src/a.sh || exit 8
    for id in aaaaaaaaaaaa bbbbbbbbbbbb cccccccccccc; do
      s=running; [ $id != aaaaaaaaaaaa ] || s=done
      HFREC=$(jq -cn --arg id $id --arg s $s "{id: \$id, state: \$s, landing: []}") && taput "$HEALSFIX" "$HFREC" || exit 8
      healsfixland; echo "$id: $? $(jq -c "[.landing[] | [.landed, .reason, (.sha | type), .nothing]]" "$HEALSFIX") $(git -C "$MAIN" for-each-ref --format="%(refname:short)" "refs/heads/heals-fix/$id/")"
    done
    echo "{\"id\": \"h-1\", \"file\": \"src/a.sh\"}" | tee "$w/entries" > "$SELFHEALS" && healsfixmark && jq -r "[.result, .why, .nothing] | join(\": \")" "$w/result" \
      && jq -c .counts "$HEALSFIX" && jq -c "select(.id == \"h-1\") | .fix.nothing" "$HEALSDROPPED"'
  # Bug it also catches: healsfixmark() counted run cccc…'s entry in judgeLanded, and its mark had no nothing: true, so
  # the Board's tile, summary and chip said it landed.
  [ "$(sed 's/ $//' "$T/$CASE/run.out")" = 'aaaaaaaaaaaa: 0 [[false,"land-branch heals-fix/aaaaaaaaaaaa/judge heals-fix: only the running self-heals fix lands its own branch so; nothing landed; its branch heals-fix/aaaaaaaaaaaa/judge is kept","null",null]] heals-fix/aaaaaaaaaaaa/judge
bbbbbbbbbbbb: 0 [[true,null,"string",null]]
cccccccccccc: 0 [[true,null,"null",true]]
fixed: the judge graded the change correct; main held this change already, so this run landed no commit: true
{"judgeLanded":0,"secondLanded":0,"staleDropped":0,"open":0}
true' ] \
    || fail "a failed landing did not keep its branch and name it, a passed one kept it, or one with nothing to land named a commit or counted as landed: $(head -c 2000 "$T/$CASE/run.out")"
}

# A failed second landing must not reopen a judge entry already on main or count it as landed.
t_healsfixnothingopen() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healsfix.sh" || exit 9
    w=$T/$CASE/w id=dddddddddddd; mkdir -p "$w/j" && echo src/a.sh > "$w/files" && echo src/a.sh > "$w/judgeok" || exit 8
    HFREC=$(jq -cn --arg id $id "{id: \$id, state: \"running\", landing: [{step: \"judge\", branch: \"heals-fix/\(\$id)/judge\", landed: true, nothing: true},
      {step: \"second\", branch: \"heals-fix/\(\$id)/second\", landed: false, reason: \"main is red\"}]}") && taput "$HEALSFIX" "$HFREC" || exit 8
    echo "{\"id\": \"h-1\", \"file\": \"src/a.sh\"}" | tee "$w/entries" > "$SELFHEALS" && healsfixmark && jq -c "[.result, .nothing]" "$w/result" \
      && jq -c .counts "$HEALSFIX" && jq -c ".fix | [.result, .nothing]" "$HEALSDROPPED"'
  [ "$(cat "$T/$CASE/run.out")" = '["fixed",true]
{"judgeLanded":0,"secondLanded":0,"staleDropped":0,"open":0}
["fixed",true]' ] \
    || fail "the other step reopened a no-op entry or counted it as landed: $(head -c 2000 "$T/$CASE/run.out")"
}
