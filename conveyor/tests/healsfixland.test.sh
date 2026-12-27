#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Branch retention and entry marks after a self-heals landing.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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
