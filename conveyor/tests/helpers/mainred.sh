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

# Issue 2724. A push block's entry alone (pushred() on main's commit, no case), its fix card cfix's session making no
# change and ending with an ALREADY-DONE line. Land as is pr, and push.env alone sets the remote's two push URLs,
# ../../pushed.git then ../../second.git (from the card's worktree): the first holds LANDING at main's commit before it
# moves (land), the second has no LANDING, and origin's copy of LANDING here is a commit of its own (track). The card's
# worktree is made, then main moves a commit on. Main's pre-push hook, a stand-in, adds a line of its stdin to
# $STUB/hookin, and to $STUB/hookat its folder, that folder's commit, its arguments and whether the card's live record
# is there, at each run; then, with $STUB/hook-sleep, it sleeps that many seconds times the load factor it is given; it
# names 4 tests, of which 2 fail and it exits 1 when its second argument is <the URL that fails> ($STUB/hook-fails),
# else none fail and it exits 0. Sets sha, main's commit, land and track.
pushnochangeset() { # [the URL that fails]
  local nap='[ ! -e "$STUB/hook-sleep" ] || sleep "$(awk -v s="$(cat "$STUB/hook-sleep")" -v f="${CONVEYOR_LOAD_FACTOR:-1}" "BEGIN { print s * f }")"' # sleep: the check's own time, which a time limit cuts
  setup '[]'
  [ -z "${1:-}" ] || echo "$1" > "$STUB/hook-fails"
  tune '.push.landAs = "pr" | .push.env = {GIT_CONFIG_COUNT: "2", GIT_CONFIG_KEY_0: "remote.origin.pushurl", GIT_CONFIG_VALUE_0: "../../pushed.git", GIT_CONFIG_KEY_1: "remote.origin.pushurl", GIT_CONFIG_VALUE_1: "../../second.git"}'
  git init -q --bare "$T/$CASE/pushed.git" && git init -q --bare "$T/$CASE/second.git" && land=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q --no-verify "$T/$CASE/pushed.git" "$land:refs/heads/conveyor/landing" || fail "the push URLs' repositories could not be made"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >> "$STUB/hookin"; f=PASSED; [ "$2" != "$(cat "$STUB/hook-fails" 2>/dev/null)" ] || f=FAILED' \
    'printf "%s\n" "$(pwd -P)" "$(git rev-parse HEAD)" "$1 $2" "$([ -e "$PWD.live" ] && echo live || echo none)" >> "$STUB/hookat"' \
    "$nap" \
    'printf "%s\n" "PASSED tests/a_test.py::test_one" "$f tests/b_test.py::test_two" "PASSED tests/c_test.py::test_three" "$f tests/d_test.py::test_four"' \
    '[ "$f" = PASSED ]' > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" \
    && track=$(git -C "$R" commit-tree 'HEAD^{tree}' -m landing) && git -C "$R" update-ref refs/remotes/origin/conveyor/landing "$track" \
    && git -C "$R" worktree add -q --detach "$T/$CASE/cards/cfix" HEAD && echo '{"type":"result","result":"ALREADY-DONE: main fixes it"}' > "$T/$CASE/cards/cfix.out" \
    && git -C "$R" commit -q --allow-empty -m 'main moves' && sha=$(git -C "$R" rev-parse HEAD) \
    && eng "pushred $sha typecheck-web c1 1" && jq -c '.reds[0].card = "cfix"' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" \
    || fail "the push block's entry, its hook or the fix card's worktree could not be made"
}
