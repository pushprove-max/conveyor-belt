# SPDX-License-Identifier: Apache-2.0
# Case helpers from fulltest.test.sh that other case files use too: each file that uses one sources this file.

ftmain() { git -C "$R" rev-parse refs/heads/main; }
ftorigin() { git -C "$T/$CASE/origin" rev-parse refs/heads/main; }
# The helpers are named ft*: every case file is sourced into one shell, so a name another file uses would replace its.
ftl() { jq -c "$1" "$ST/fulltest.jsonl" 2>/dev/null; }                                    # <jq filter>: of each line of the full test's record
ftlines() { cat "$ST/fulltest.jsonl" 2>/dev/null | wc -l | tr -d ' '; }
# ftengine <checkout>: the real suite (.conveyor/test-full.sh, test-share.sh) and the engine as it is in <checkout>, with
# no case file in its tests/ but the files lib.sh sources from there and the stub CLIs its setup copies, and no test
# file of its own but the runner: the case adds the case files it runs.
ftengine() {
  local f
  mkdir -p "$1/conveyor/tests" "$1/.conveyor" && cp "$SRC/../.conveyor/test-full.sh" "$SRC/../.conveyor/test-share.sh" "$1/.conveyor/" || return 1
  for f in "$SRC"/*; do case ${f##*/} in conveyor.test.sh) ;; tests | *.test.sh | conveyor.slowest) continue ;; esac; ln -s "$f" "$1/conveyor/" || return 1; done
  ln -s "$SRC/tests/lib.sh" "$SRC/tests/wait.sh" "$SRC/tests/zygcall.sh" "$SRC/tests/casemarks.sh" "$SRC/tests/zygote.sh" "$SRC/tests/ckpt.sh" "$SRC/tests/stubs" "$1/conveyor/tests/"
}
# Issue 7's card has landed with the push rule off, as a card run lands it (t_landonly runs one whole): main gains its
# commit (the build stub's line in a.txt) and the card record its landed line naming that commit; origin lacks it.
# A whole card run here only paid for the loop, its sessions and waits before what these cases test.
ftland() {
  loop control rules push=off > /dev/null || fail "the push rule could not be turned off"
  echo two >> "$R/a.txt"; git -C "$R" commit -qam 'Card of issue 7 (#7)' || fail "the landing could not be committed"
  landed 7 | jq -c --arg s "$(ftmain)" '.sha = $s' >> "$ST/cards.jsonl"
  [ "$(ftorigin)" != "$(ftmain)" ] || fail "the landing is at origin already"
}
ftended() { wait_until "[ \"\$(ftlines)\" = $1 ] && [ ! -e \"\$ST/fulltest.jsonl.running\" ]" 'cat "$ST/fulltest.jsonl.log" "$ST/fulltest.jsonl" 2>&1'; } # <lines>: the run or push asked for has ended
