# SPDX-License-Identifier: Apache-2.0
# Case helpers from mutate.test.sh that other case files use too: each file that uses one sources this file.

# The helpers are named mu*: every case file is sourced into one shell, so a name another file uses would replace its.
# The setup of a check: a pool of one test slot of the case's own; main holds src.sh, whose line 3 is
# `if [ "$a" -lt 3 ]`, k.test.sh, which checks the boundary (2 is small, 3 is big), and s.test.sh, which calls the
# function and asserts nothing. Each sources src.sh by a path that starts with $(dirname "$0"). The test command, in a
# check's worktree (cards/mutate/<id>, or a card's Test step check's cards/<card>.mut), runs the file its list names, after it writes the line the mutant changed (base with none) to $STUB/mut-runs, and, as a
# runner that selects tests by the change does, with a change every other test file its list does not name as passed;
# with $STUB/mut-hold, its third run is a card of another project that asks for a slot: it holds an ask in the shared
# pool (slot_ask()), then runs until it is ended ($STUB/mut-pid). A card's own test run writes to $STUB/asks a line
# for each ask the pool holds.
musetup() {
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not written"
  setup "${1:-[]}"
  printf '%s\n' 'small() {' '  local a=$1' '  if [ "$a" -lt 3 ]; then echo small; else echo big; fi' '}' > "$R/src.sh"
  printf '%s\n' '. "$(dirname "$0")/src.sh"' '[ "$(small 2)" = small ] && [ "$(small 3)" = big ]' > "$R/k.test.sh"
  printf '%s\n' '. "$(dirname "$0")/src.sh"' 'small 2 > /dev/null' > "$R/s.test.sh"
  git -C "$R" add src.sh k.test.sh s.test.sh && git -C "$R" commit -qm 'a source and its tests' || fail "main's files"
  cat > "$STUB/mut-cmd" <<'EOF'
f=$(sed -n 's/^fail\t//p' "$CONVEYOR_TEST_RERUN")
d=$(git diff -U0 | grep '^+' | grep -v '^+++' | cut -c2-); echo "${d:-base}" >> "$STUB/mut-runs"
if [ -e "$STUB/mut-hold" ] && [ "$(wc -l < "$STUB/mut-runs")" -ge 3 ]; then
  rm -f "$STUB/mut-hold"; echo $$ > "$STUB/mut-pid"; mkdir -p "$STUB/../slots/asks"; exec 7>> "$STUB/../slots/asks/$$"; flock 7
  while :; do sleep 0.1; done # sleep: a card's test run, which runs until the check ends it
fi
rc=0; bash "$f" || rc=1
if [ -n "$d" ]; then for t in $(git ls-files '*.test.sh'); do
  [ "$t" != "$f" ] && ! grep -qxF $'pass\t'"$t" "$CONVEYOR_TEST_RERUN" || continue; bash "$t" || rc=1
done; fi
exit $rc
EOF
  echo 'case $PWD in */cards/mutate/* | */cards/*.mut) . "$STUB/mut-cmd" ;; *) echo x >> "$STUB/tests"
    for a in "$STUB"/../slots/asks/[0-9]*; do [ -e "$a" ] && ! flock -n "$a" true && echo asked; done >> "$STUB/asks"; : ;; esac' > "$STUB/test-cmd"
  mkdir -p "$T/$CASE/cards"
}
