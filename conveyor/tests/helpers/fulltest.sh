# SPDX-License-Identifier: Apache-2.0
# Case helpers from fulltest.test.sh that other case files use too: each file that uses one sources this file.

ftmain() { git -C "$R" rev-parse refs/heads/main; }
ftorigin() { git -C "$T/$CASE/origin" rev-parse refs/heads/main; }
# The helpers are named ft*: every case file is sourced into one shell, so a name another file uses would replace its.
ftl() { jq -c "$1" "$ST/fulltest.jsonl" 2>/dev/null; }                                    # <jq filter>: of each line of the full test's record
ftlines() { cat "$ST/fulltest.jsonl" 2>/dev/null | wc -l | tr -d ' '; }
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
