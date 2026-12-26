# SPDX-License-Identifier: Apache-2.0
# A snapshot case run with the snapshot build, pylib.snapshot's (pylib/snapshot/assemble.py): called directly, as
# `conveyor.sh snapshot` calls it when no daemon runs (snapfresh), or behind `conveyor.sh snapshot` (loop, lib.sh). Each
# case file that uses it sources this file. The name is from when each case ran with the bash build as well.

# snapboth <body>: runs the case's <body> in a subshell, which leaves none of its variables, functions or descriptors
# to the case.
snapboth() {
  ( "$1" ) || exit 1
}
snaplibs() {
  local l
  # shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in that order
  for l in $SNAPLIBS; do . "$SRC/lib/$l.sh" || exit 9; done
  names
}
# snapfresh: a whole snapshot by pylib.snapshot, printed, its notices on stderr: `python3 -S -m pylib.snapshot` on the
# facts the engine gives it (snapfacts(), lib/snapshot.sh), in the engine as `conveyor.sh snapshot` loads it (its
# SNAPLIBS, commands/snapshot.sh).
snapfresh() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && [ -n "${SNAPLIBS:-}" ] \
      || { echo "snapfresh: the engine could not be loaded" >&2; exit 9; }
    snaplibs && snapfacts || { echo "snapfresh: the facts of pylib.snapshot could not be read" >&2; exit 9; }
    # Not exec: a case's python3 function (snapsum_route(), snapsum.test.sh) runs before the program on PATH.
    PYTHONPATH=$SRC python3 -S -m pylib.snapshot "$ST" "${SNAPARGS[@]}" < /dev/null )
}
# snapback: the kept snapshot dated 20 s back, so a line stamped now is one since its build. snapkept: a plain
# `snapshot` read with the kept lock held, so no build replaces the kept snapshot while it is read.
snapback() {
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20))
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
}
snapkept() {
  local lk rc; exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  loop snapshot; rc=$?; exec {lk}>&-; return $rc
}
# snapsamenow: same or due, as snapsame() (commands/snapshot.sh) says of the kept snapshot. It is called as
# `conveyor.sh snapshot` loads it (its EXIT trap, after `snapshot --times` exits): the writer that calls it runs in the
# background, and its one outcome a read could see is a build that did not happen.
snapsamenow() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapsame; then echo same >&3; else echo due >&3; fi' EXIT
  . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1; }

# Bug (#359): `foreman status` failed with "FileNotFoundError: .../T/tmp.XXXXXXXXXX/cardruns.jq" while the loop worked.
# The cause: the Foreman's ask stops a snapshot past its wait with `timeout`, which sends TERM to the snapshot's whole
# process group. When it comes as the snapshot's shell starts cardruns.py, the shell takes it only once the fork is
# made, and the new cardruns.py never gets it. With no TERM trap of its own, the shell then runs its EXIT trap at once
# and removes the scratch folder under cardruns.py, which fails on its first file, as reported. Here two snapshots run
# at once, each a job of its own process group (set -m), as the ask's `timeout` makes one; the first to reach the
# build's pause point cardruns (CONVEYOR_SNAP_HOOK, snaphook(), lib/views.sh), just before the card runs are read,
# sends that TERM to its own group from the hook, which ignores it, as a step started after the TERM was sent: it never
# gets it. The hook stands for that step for 1 s and notes whether the snapshot's scratch folder (in its own TMPDIR)
# was still there all that time (snapboth, helpers/snapboth.sh). Bug it catches: a stopped
# snapshot that removes its folder while the step it runs still reads it, or a stop that ends the snapshot made
# beside it.
snapstopcase() {
  local i stopped='' made='' hook=$T/$CASE/hook
  setup "[]"
  mkdir -p "$T/$CASE/tmp1" "$T/$CASE/tmp2" || fail "the scratch folders could not be made"
  # The first hook at cardruns (the mkdir of stop) stops its group; each later one, and each other point, does nothing.
  # shellcheck disable=SC2016 # the hook's own variables
  local held='a=$(ls -A "$TMPDIR"); kill -TERM 0; sleep 1; b=$(ls -A "$TMPDIR")' # sleep: the hook is the step that runs on for 1 s after the stop
  # shellcheck disable=SC2016 # the hook's own variables
  printf '#!/usr/bin/env bash\n[ "$1" = cardruns ] && mkdir %q 2> /dev/null || exit 0\ntrap "" TERM\n%s\n[ "$a" = "$b" ] && echo 0 > %q || echo "1 (${a:-nothing}, then ${b:-nothing})" > %q\n' \
    "$T/$CASE/stop" "$held" "$T/$CASE/stop.rc" "$T/$CASE/stop.rc" > "$hook" && chmod +x "$hook" || fail "the hook could not be written"
  for i in 1 2; do
    ( set -m; CONVEYOR_SNAP_HOOK=$hook TMPDIR=$T/$CASE/tmp$i snapfresh > "$T/$CASE/out$i" 2>&1 & wait $!; echo $? > "$T/$CASE/rc$i" ) &
  done 2>/dev/null
  wait
  # wait: the stopped snapshot's shell outlives its group's TERM (it ends once the hook it runs ends) and no process of
  # the case is its parent, so the case polls for its end: the hook's note and both scratch folders empty.
  wait_until "[ -e '$T/$CASE/stop.rc' ] && [ -z \"\$(ls -A '$T/$CASE/tmp1')\" ] && [ -z \"\$(ls -A '$T/$CASE/tmp2')\" ]" \
    || fail "the stopped snapshot did not end, or left its scratch folder: $(ls -AR "$T/$CASE/tmp1" "$T/$CASE/tmp2")"
  # Bug (self-heals list): the Python build, stopped by TERM, ended with no cleanup run and left its own link to the
  # kept copy of the card records (cards.jsonl.copy.r<pid>, made before cardruns) in the state folder until the next
  # copy's records.dropended() found its process gone. Both
  # builds have ended here (the case waited for the one made, and the stopped one emptied its scratch folder).
  [ -z "$(find "$ST" -maxdepth 1 -name 'cards.jsonl.copy.r*')" ] \
    || fail "a snapshot left its link to the kept copy of the card records in the state folder: $(find "$ST" -maxdepth 1 -name 'cards.jsonl.copy.r*')"
  for i in 1 2; do
    if [ "$(cat "$T/$CASE/rc$i")" = 143 ]; then stopped+="$i"
    elif [ "$(cat "$T/$CASE/rc$i")" = 0 ] && jq -e '.belt | arrays' "$T/$CASE/out$i" >/dev/null 2>&1; then made+="$i"; fi
  done
  [ ${#stopped} = 1 ] && [ ${#made} = 1 ] \
    || fail "not one snapshot stopped and one made (exits $(cat "$T/$CASE/rc1") and $(cat "$T/$CASE/rc2")): $(cat "$T/$CASE/out1" "$T/$CASE/out2")"
  [ "$(cat "$T/$CASE/stop.rc")" = 0 ] || fail "the stopped snapshot changed its scratch folder while its step ran: $(cat "$T/$CASE/stop.rc")"
}
