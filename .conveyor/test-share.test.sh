#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The room check of the test files' share of the temp space (.conveyor/test-share.sh share_free, share_noroom, and the
# reason share_take gives when the room missing is the user's quota: share_quotanote), which
# the full suite and the card's test step run before each file starts. Bug (#1238 review): the check read only the
# space's free blocks (df), but the build machine's /tmp is mounted with usrquota, so a file started when the build
# user had less quota left than a share, and failed with "Disk quota exceeded" in no fault of its own. The check takes
# the lesser of the space's free blocks and what is left of the user's quota. share_quota is given here: a quota
# cannot be set up without root, so the test gives the number that a quota read would give.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# share_run looks for files new in its working folder ($PWD) once its command ends: in the checkout, that look read
# every file of it, and a test run that traces what each test file reads named them all inputs of this file.
cd "$T" || exit 1
fails=0
no() { echo "not ok - $1"; fails=1; }
# shellcheck source=.conveyor/test-share.sh
. "$HERE/test-share.sh"
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
mkdir -p "$T/config/conveyor" && echo '{"testTmpMB": 1}' > "$T/config/conveyor/host.json"
XDG_CONFIG_HOME=$T/config share_init "$T" > "$T/why" || no "share_init failed on a share of 1 MB: $(cat "$T/why")"
df=$(df -Pk "$T" | awk 'NR == 2 { print $4 }')
[ "$df" -ge 4096 ] || { echo "not ok - $T has $df KB free, too little for the checks below"; exit 1; }

# A quota with 2 MB left, the space with more than 3 MB free: one file running, the next needs 3 shares (3 MB).
share_quota() { echo 2048; }
why=$(share_noroom "$T" 1) || no "share_noroom $T 1 found room with 2,048 KB of quota left, 3 MB needed and $df KB free in the space"
[ "$why" = "2 MB is free to this user under $SPACE (its free space, or what is left of the user's quota there when that is less), and it needs 3 MB there: a share (the host file's testTmpMB, 1 MB) for each of the 1 file(s) running, one for it and one kept for the belt" ] \
  || no "share_noroom $T 1, with 2,048 KB of quota left, gave another reason: $why"
# The same quota, no file running: 2 shares (2 MB) fit in it.
share_noroom "$T" 0 > /dev/null && no "share_noroom $T 0 found no room with 2,048 KB of quota left and 2 MB needed"
# freeis <what>: share_free "$T" gives the free blocks of its own df read. Bug it catches (#2142): this check read
# the real df just before and just after share_free and let it be 1 MB off, but the space is shared with the other
# test files running, which write and remove files of MBs there: the free blocks went down and back up between the
# reads, so the two reads agreed and share_free's own was MBs off, and the file failed at random. The df here is a
# stub that forces that: its reads give 2 MB less than the space had and 2 MB more, in turn, share_free's own read the
# one with more, and it keeps the free blocks it gave last in $T/df.kb: the old check fails on it, 4 MB off.
df() {
  local n k
  read -r n < "$T/df.n"; n=$((n + 1)); echo "$n" > "$T/df.n"
  k=$((n % 2 ? df - 2048 : df + 2048)); echo "$k" > "$T/df.kb"
  printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nstub %s 0 %s 0%% %s\n' "$((k * 2))" "$k" "$T"
}
freeis() {
  local f g
  echo 1 > "$T/df.n"; f=$(share_free "$T"); g=$(cat "$T/df.kb")
  [ "$f" = "$g" ] && [ "$g" = $((df + 2048)) ] \
    || no "share_free $T gave '$f' KB with $1, while its own df read gave $g KB (a read just before or after it: $((df - 2048)) KB)"
}
# A quota with more left than the space has free: the space's free blocks stand.
share_quota() { echo $((df * 4)); }
freeis "a quota of $((df * 4)) KB left"
# No quota (share_quota fails): the space's free blocks stand.
share_quota() { return 1; }
freeis "no quota"
unset -f df

# Bug #1662: the build user's own old files (caches, old repo copies) filled the user's quota on /tmp while df still
# showed free space, test files did not start, and the reason named only the free space, so nothing told the owner
# what to clear. A quota with 1 MB left, less than the space's free blocks and than the 2 MB a share needs, and no
# wait for room (SHARE_WAIT 0, the host file's testTmpWaitSec: the note was once given only after a wait): share_take
# fails for want of room (SHARE_NOROOM), and its reason names the quota and the user's biggest folders at the top of
# the space (SPACE, here a folder with two of them).
share_quota() { echo 1024; }
mkdir -p "$T/f" "$T/space/big" "$T/space/small" && head -c 2097152 /dev/zero > "$T/space/big/f" && head -c 1048576 /dev/zero > "$T/space/small/f"
SPACE=$T/space SHARE_DIR='' SHARE_WAIT=0 share_take "$T/f" && no "share_take $T/f took a share with 1,024 KB of quota left and 2 MB needed"
[ "${SHARE_NOROOM:-}" = 1 ] && [[ $SHARE_WHY == "1 MB is free to this user under $T/space "*"and it needs 2 MB there"*"; the room missing is this user's quota on $T/space (1 MB left of it), not the space ("*" MB free): the user's own files there fill it, and the user's biggest folders there are $T/space/big (2 MB), $T/space/small (1 MB)" ]] \
  || no "share_take $T/f, with 1,024 KB of quota left and $df KB free in the space, did not fail for want of room (SHARE_NOROOM '${SHARE_NOROOM:-}') naming the quota and the biggest folders: $SHARE_WHY"

# Bug #1662: a test file run with a time limit of its own (the engine's fileeach(), CONVEYOR_TEST_END) waited for
# room up to the host file's testTmpWaitSec, past that limit, so the limit stopped the wait and the file was a test
# that ran out of time, not a host problem. With 6 s left of the file's limit and a wait for room of 60 s, share_take
# gives up for want of room (SHARE_NOROOM) before the limit ends. The 6 s are times the load factor, under the 60 s.
share_quota() { return 1; }
rm -rf "$T/f" && mkdir -p "$T/f"
e=$((EPOCHSECONDS + $(loadlimit 6 60)))
LIMKB=$((df * 2)) SPACE=$T/space SHARE_DIR='' SHARE_WAIT=60 CONVEYOR_TEST_END=$e share_take "$T/f" && no "share_take $T/f took a share of $((df * 2)) KB with $df KB free"
[ "${SHARE_NOROOM:-}" = 1 ] && [ "$EPOCHSECONDS" -lt "$e" ] \
  || no "share_take $T/f, with no room, a wait for room of 60 s and a file limit ending at $e, did not give up for want of room (SHARE_NOROOM '${SHARE_NOROOM:-}') before that limit (now $EPOCHSECONDS): $SHARE_WHY"

# Bug #1662: the same, while another run held a share on the space the whole time: share_take waited for that share
# to end with no look at the file's limit, so the limit stopped it and the file was a test that ran out of time, with
# no host problem logged. Another run's share (a file of the shares folder that this shell holds an flock on, as a
# running file holds its own) and 6 s left of the file's limit: share_take gives up for want of room before the limit
# ends. It runs under timeout, as without the fix it waits as long as the share is held.
mkdir -p "$T/shares" && printf '%s\t%s\t%s\n' 1024 "$T/space" "$T/other/ft" > "$T/shares/r.other" && exec {hf}>> "$T/shares/r.other" && flock "$hf" \
  || no "another run's share in $T/shares could not be made and held"
e=$((EPOCHSECONDS + $(loadlimit 6 60)))
got=$(LIMKB=$((df * 2)) SHARE=1 SPACE=$T/space SHARE_DIR=$T/shares SHARE_WAIT=60 CONVEYOR_TEST_END=$e timeout "$(loadlimit 15)" bash -c '
  . "$1/test-share.sh"; . "$1/../conveyor/lib/slots.sh"; share_quota() { return 1; }
  share_take "$2"; echo "exit $? noroom ${SHARE_NOROOM:-none} at $EPOCHSECONDS"' _ "$HERE" "$T/f")
[[ $got =~ ^exit\ 1\ noroom\ 1\ at\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" -lt "$e" ] \
  || no "share_take $T/f, with no room, another run's share held in $T/shares and a file limit ending at $e, did not give up for want of room before that limit: '$got'"
exec {hf}>&-

# Bug (review of #1662): a file whose temp folder could not be made (a full /tmp, or one out of inodes) exited 1, as a
# failed test does, and with no .noroom file (none can be written there either) the card's test step logged it as
# failed. share_run exits SHARE_NOSTART (75) with the reason; a folder whose parent is gone stands in for the space.
got=$(SHARE_DIR='' share_run lbl "$T/gone/ft" true 2>/dev/null); rc=$?
[ "$rc" = 75 ] && [ "$got" = "lbl did not start: its temp folder $T/gone/ft could not be made" ] \
  || no "share_run lbl $T/gone/ft true, whose folder cannot be made, exited $rc, not 75, or printed no reason: '$got'"
# Bug (review of #1662): the same when no room was found and its .noroom file could not be written (the space out of
# inodes): share_run exited 1, a failed test to the caller. A folder in the .noroom file's place stands in for that.
mkdir -p "$T/nr.noroom"
got=$(LIMKB=$((df * 2)) SPACE=$T/space SHARE_DIR='' SHARE_WAIT=0 share_run lbl "$T/nr" true 2>/dev/null); rc=$?
[ "$rc" = 75 ] && [[ $got == "lbl did not start: "* ]] && [ ! -e "$T/nr" ] \
  || no "share_run lbl $T/nr true, with no room ($((df * 2)) KB asked, $df KB free) and no $T/nr.noroom to be written, exited $rc, not 75, or printed no reason: '$got'"
# A command's own exit 75 is 1, so no test file that ran is read as one that did not start.
SHARE_DIR='' share_run lbl "$T/ft75" bash -c 'exit 75' > /dev/null 2>&1; rc=$?
[ "$rc" = 1 ] || no "share_run lbl $T/ft75 bash -c 'exit 75' exited $rc, not 1: a test's own 75 reads as a file that did not start"
# Bug it catches: a file still waiting for its share when the run's limit fired was the last file begun in the log,
# so testfails() named it as the file that ran out of time, though its tests never started. share_run logs
# `TESTRUN wait` once it waits for room and `TESTRUN start` only once the command starts: none for a file that got no share.
# Bug it catches too: the wait line was logged before share_take, so a file with no room and no wait (testTmpWaitSec 0,
# no other file holding a share: b) logged one, and the engine's hostwaited() did not count its run, so the test step
# ran again with no wait and no cap. c waits 1 s for room; d did not wait as an earlier file of its run waited for the
# same room (its .noroom), so its run's wait is logged for it too.
rm -f "$T/sl"
SHARE_LOG=$T/sl SHARE_FILE=t/a.test.sh SHARE_DIR='' share_run lbl "$T/sa" true > /dev/null 2>&1
mkdir "$T/b" "$T/w" # their own run folders: $T holds the .noroom of a case above
LIMKB=$((df * 2)) SPACE=$T/space SHARE_LOG=$T/sl SHARE_FILE=t/b.test.sh SHARE_DIR='' SHARE_WAIT=0 share_run lbl "$T/b/sb" true > /dev/null 2>&1
LIMKB=$((df * 2)) SPACE=$T/space SHARE_LOG=$T/sl SHARE_FILE=t/c.test.sh SHARE_DIR='' SHARE_WAIT=1 share_run lbl "$T/w/sc" true > /dev/null 2>&1
LIMKB=$((df * 2)) SPACE=$T/space SHARE_LOG=$T/sl SHARE_FILE=t/d.test.sh SHARE_DIR='' SHARE_WAIT=60 share_run lbl "$T/w/sd" true > /dev/null 2>&1
got=$(paste -sd'|' "$T/sl")
[ "$got" = $'TESTRUN start\tt/a.test.sh|TESTRUN wait\tt/c.test.sh|TESTRUN wait\tt/d.test.sh' ] \
  || no "share_run of t/a.test.sh with room, then with none ($((df * 2)) KB asked, $df KB free) of t/b.test.sh (testTmpWaitSec 0), t/c.test.sh (1 s) and t/d.test.sh (after c's .noroom), did not log a start alone for a, nothing for b and a wait alone for c and d: '$got'"

# Bug it catches: share_guard stopped a file at its share only after `pkill -TERM -P` had read every process, 0.2 s
# and more on a busy machine, and the file wrote on meanwhile: test-full-share.test.sh's surge file, run beside 8
# files, was at 18 of its 64 KB parts at the look and wrote all 32. The pkill here (a function, which the guard's
# subshell inherits) takes 0.3 s more, as that machine's did: the wait in it is the slow scan, not a poll. The file
# writes a part each 15 ms and must write none from the guard's pkill to its end. The guard's 10 s wait before its
# KILL is left out (sleep 10), so it ends with the file; the file ends by itself at 64 parts, past any look.
mkdir "$T/gd"
pkill() { if [ "$1" = -TERM ]; then cat "$T/gd.n" > "$T/gd.at"; command sleep 0.3; cat "$T/gd.n" >> "$T/gd.at"; fi; command pkill "$@"; }
sleep() { [ "$1" = 10 ] || command sleep "$@"; }
bash -c 'echo "$$" > "$1.pid"; i=0; while [ $i -lt 64 ]; do i=$((i + 1)); echo "$i" > "$1.n"; head -c 65536 /dev/zero > "$1/p$i"; sleep 0.015; done' _ "$T/gd" & w=$!
share_guard "$T/gd" "$T/gd.pid" "$T/gd.over" & g=$!
wait "$w"; wr=$?; wait "$g"; unset -f pkill sleep
got=$(paste -sd' ' "$T/gd.at" 2>/dev/null)
[ -s "$T/gd.over" ] && [ -n "$got" ] && [ "${got% *}" = "${got#* }" ] \
  || no "share_guard $T/gd $T/gd.pid $T/gd.over, with a pkill 0.3 s slow, did not stop a file writing 64 KB each 15 ms before its pkill: parts begun at the pkill and after it: '$got', the mark: '$(cat "$T/gd.over" 2>/dev/null)'"
# Bug it catches: a guard that did not let the stopped file go on (CONT) after its TERM left it stopped, so the TERM
# stayed pending, and with the 10 s wait left out here the KILL ended it at once: the counts above still matched,
# while a real run hung 10 s and ended the file by KILL, with no TERM trap run. The file must end by the TERM (143).
[ "$wr" = 143 ] \
  || no "share_guard $T/gd $T/gd.pid $T/gd.over: the file it stopped exited $wr, not 143: it did not end by the guard's TERM (137 is the KILL: the file was not let go on after the TERM)"

[ "$fails" = 0 ] && echo "ok - the room check takes the lesser of the free space and the user's quota left, a want of quota names the biggest folders, and the wait for room ends before the file's own limit; a file whose temp folder cannot be made did not start; a file at its share writes nothing more while the guard stops it"
exit $fails
