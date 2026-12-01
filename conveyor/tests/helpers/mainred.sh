# SPDX-License-Identifier: Apache-2.0
# Case helpers from mainred.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# Card c7's failed test step, as card() takes it, without the card: mainred.sh verdicts() on its worktree, given its last run's
# failures (<failures json>, as testfails() gives them), and its test line as card() writes it (failline()), with
# <jq> applied to mainred.sh verdicts()'s result for that line only. Prints mainred.sh verdicts()'s result.
mrverdicts() { # <failures json> [jq]
  local fl=$1
  eng 'TEST_WAIT=; TEST_RUN=; TEST_FREE=; v=$(verdicts c7 "$CONVEYOR_CARDS/c7" "$fl") \
    && record c7 7 test fail "$(failline "$CONVEYOR_CARDS/c7" 1 0 "$fl" "$(jq -c '"'${2:-.}'"' <<<"$v")" "{}")" && printf "%s\n" "$v"'
}

# Where card()'s Test step goes (card.sh testroute()) given <arguments>, card()'s repaired, tmain and tfix as the
# caller's environment sets them ('' when unset). mrroute is the subshell form of apiroute.test.sh: no card runs.
mrroute() { # <testroute's arguments>...
  local a; printf -v a ' %q' "$@"
  eng 'repaired=${repaired:-} tmain=${tmain:-} tfix=${tfix:-}; testroute'"$a"
}

# A main-red fix card's worktree $T/$CASE/fix, main's .conveyor/test-links.json in it holding <main's links>, its entry
# (cfix, $T/$CASE/mainred.json) a case b linking lib/a.sh to tests/b.test.sh, and a file $T/$CASE/out/file outside it.
linkfix() { # <main's links>
  local w=$T/$CASE
  mkdir -p "$w/fix/.conveyor" "$w/out" && git -C "$w/fix" init -q && echo keep > "$w/out/file" || fail "the fixture could not be made"
  printf '%s\n' "$1" > "$w/fix/.conveyor/test-links.json"; git -C "$w/fix" add -A; git -C "$w/fix" commit -qm links || fail "main's links could not be committed"
  jq -n '{reds: [{sha: "s", card: "cfix", cases: [{case: "b", links: {"lib/a.sh": ["tests/b.test.sh"]}}]}]}' > "$w/mainred.json"
}
linkfns() { sed -n '/^testlinks() {/,/^}/p; /^linkput() {/,/^}/p; /^linksonly() {/,/^}/p' "$SRC/lib/mainred.sh"; }

# The engine's own functions, sourced as `run` sources them, in main's checkout: what a card's mainred.sh verdicts() and the
# loop's pick call, without a card run (#597's cases call mainred.sh mainred() and pick() themselves).
eng() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && eval "$1" ); }
