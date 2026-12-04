#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Bug (issue 1699): under the test step's strace on a loaded machine its cases take up to 110 s, and at a 120 s limit
# a run that passed every case was stopped as timed out.
# Foreman mode's session (foreman.sh, stop.sh, waiter.sh, lib.sh): the stop hooks, every issue the Foreman files held,
# a record command's pin and engine and the role marked by session (a claim, a fork). Claims at once, the waits at
# claim.lock and the start's line on an old engine are in foreman-claims.test.sh; the other Foreman cases are in
# foreman.test.sh and foreman-projects.test.sh.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
# A wait that never ends fails here, with its condition, well before the file's time limit stops it with no word.
export WAIT_CEILING=30
. "$SRC/../tests/wait.sh"
. "$SRC/../lib/portable.sh"; p_tools
# Each case (t_<case>) runs side by side with the others, on a host of its own made by fixture in $B/<case> (T); a
# case that goes on from what another left (the Foreman set up, a name, a mark) makes that itself first.
B=$(mktemp -d)
# A waiter that delivers a wake leaves a waiter listening (waiter.sh handoff), which ends with the session's process:
# here a stand-in, ended with the test, and no child of it, so the wait for the cases below does not wait for it.
# unheld ends that waiter at once, where its stand-in watcher would go on putting wakes.
export CONVEYOR_FOREMAN_SESSION_PID; CONVEYOR_FOREMAN_SESSION_PID=$(sleep 600 > /dev/null 2>&1 & echo $!) # sleep: the stand-in for the session's process
trap 'kill $CONVEYOR_FOREMAN_SESSION_PID; rm -rf "$B"' EXIT
unheld() { kill "$(cut -d' ' -f1 "$FD/waiter.pid")" 2>/dev/null; flock -w 10 "$FD/waiter.lock" true; }
# Bug (issue 452): with no CONVEYOR_MAIN, the engine runs for the checkout of the folder it runs in (foreman/lib.sh,
# the git common dir). A draft of t_auto ran `foreman.sh claim a3a3a3a3-0000` in the folder the test was started
# from, a card's worktree, so the claim went to the real main checkout's conveyor/state/foreman. Every case runs
# from this temporary folder, in no checkout: an engine call that names no fixture checkout runs for none.
cd "$B" || exit 1
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# What the Foreman's launcher exports (foreman.sh launch), and Claude Code's CLAUDE_PROJECT_DIR, name the real main
# checkout and its Foreman; the loop also runs with CONVEYOR_MAIN set (machine.sh), so its cards inherit it. A case
# that sets none of its own would run for that checkout: t_setup's launch (conveyor.sh foreman) would launch for it.
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CLAUDE_CODE_PROMPT_CACHE_TTL
# A claim opens the Board in the browser (board-open.test.sh, with a stub opener); here no claim may open a real one.
export CLAUDE_PLUGIN_OPTION_boardAutoOpen=false
export CLAUDE_PLUGIN_ROOT=$SRC/../.. PLUGIN=$SRC/../..
PIN=0123456789abcdef0123456789abcdef01234567 PIN2=89abcdef0123456789abcdef0123456789abcdef
fixture() { # <case>
T=$B/$1
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate HOME=$T/home
# Bug: made by mkdir -p alone, $T took the host's umask; under umask 0002 it was group-writable, and the filing check
# (filing_cause.py _safe) refused t_filing's body file below it. Mode 755 whatever the umask.
mkdir -m 755 "$T" && mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" || fail "the case folder $T was not made"
# Two project checkouts: alpha is the main checkout the Foreman runs in, beta another record of the same host. Each
# case writes to its own copy of the pair made once below (REPOS), not a git init and a pin of its own.
cp -a "$REPOS/alpha" "$REPOS/beta" "$T/" || fail "the checkouts alpha and beta were not copied"
# alpha and beta are linked (one group, foreman.groups), so they share one Foreman, whose folder (FD: its mark, state
# and wakes) is in alpha's state folder; the case projects (foreman-projects.test.sh) has a Foreman per project.
M=$T/alpha ST=$T/state FD=$T/state/foreman FH=$XDG_CONFIG_HOME/conveyor/filing/held
jq -n --arg s "$ST" --arg a "$M" --arg b "$T/beta" '{stateDir: $s, records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}],
  foreman: {groups: [["alpha", "beta"]]}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
# The pinned install is this checkout, so the hooks setup writes run through the real shim.
mkdir -p "$XDG_DATA_HOME/conveyor/versions" && ln -s "$(cd "$SRC/../.." && pwd -P)" "$XDG_DATA_HOME/conveyor/versions/$PIN"
}
# REPOS: alpha and beta as each case starts them, an empty git checkout pinned to PIN, copied by fixture. Made by
# tpl_init, with no global git config, as no case has set its scratch HOME yet.
REPOS=$B/.repos
. "$SRC/tests/tplgit-helper.sh"
for r in alpha beta; do
  tpl_init "$REPOS/$r" && mkdir -p "$REPOS/$r/.conveyor" && jq -n --arg p "$PIN" '{plugin: {commit: $p}}' > "$REPOS/$r/.conveyor/project.json" \
    || { echo "FAIL: the checkout $r was not made" >&2; exit 1; }
done
# ready: the Foreman set up, and run as its launcher runs it (as the cases setup and launch, in foreman.test.sh, leave it).
ready() {
  CONVEYOR_MAIN=$M bash "$SRC/foreman.sh" setup > "$T/setup.out" 2>&1 || fail "setup failed: $(cat "$T/setup.out")"
  export CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M CONVEYOR_FOREMAN_ASK="cat $T/ask/\$CONVEYOR_REPO"
}
# fileask: each record command is noted in $T/calls, and control says new issues start in the queue.
# The judge of a filing in a host project (plugin-issue --judge, pylib/foreman/plugin_issue.py) answers the project's own.
fileask() { export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; [ \"\$CONVEYOR_CMD\" != control ] || echo '{\"start\":\"queue\"}'; [ \"\$CONVEYOR_CMD\" != 'plugin-issue --judge' ] || echo 'project: it is about the project code'"; }

# A health record and a snapshot holding it, with the waiting and blocked issues given.
health() { # <waiting issues> <blocked issues> [<reason>]
  jq -cn --argjson w "$1" --argjson b "$2" --arg r "${3:-it changes the sign-in page}" '{time: "2026-11-11T12:00:00Z", loop: true, gh: true,
    state: "running", reason: null, stuck: [], pushError: null, pushFailingSince: null,
    waiting: [$w[] | {card: "c\(.)", issue: ., since: "2026-11-11T11:00:00Z", reason: $r}],
    blocked: [$b[] | {card: "c\(.)", issue: ., since: "2026-11-11T10:00:00Z", reason: $r}]}'
}
snap() { jq -cn --argjson h "$(health "$@")" '{health: $h, belt: [{card: "x"}], queue: {next: []}}'; }
# A hook's input for the session given: its id, how it started (startup) and its transcript.
ctx() { jq -r '.hookSpecificOutput.additionalContext // empty'; } # the text a start's JSON output gives the session
sess() { jq -cn --arg s "$1" --arg src "${2:-startup}" --arg t "${3:-}" '{session_id: $s, source: $src, transcript_path: $t, stop_hook_active: false}'; }

# Bug (#2042): at a 5,000-byte cap a busy Foreman was refused stop after stop, and trimmed only just under the cap. The
# cap is 8,000 bytes, and the block asks to cut to 5,500, so the next turns have room. A missing state.md passes.
t_state_stop() {
CASE=state-stop
ready
lines 7000 '- open' > "$FD/state.md"
out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "7000 open bytes, under the 8000-byte cap, blocked the input {\"stop_hook_active\": false}: $out"
lines 8100 '- open' > "$FD/state.md"
out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
jq -e '.decision == "block" and (.reason | test("8100 bytes of open lines, over its 8000-byte cap: cut them to 5500 bytes"))' <<<"$out" >/dev/null \
  || fail "8100 open bytes did not block the input {\"stop_hook_active\": false} with a request to cut to 5500 bytes: $out"
jq -e '.reason | test("begin the line of a finished item with .- DONE.")' <<<"$out" >/dev/null || fail "the block text for the input {\"stop_hook_active\": false} does not say the line must begin with - DONE: $out"
# The second stop archives too (bug caught: a retry that skipped the archive left the DONE item in the open lines).
printf -- '- DONE 2026-11-21 08:20 ET: finished on the retry\n' >> "$FD/state.md"
out=$(echo '{"stop_hook_active": true}' | bash "$SRC/stop.sh" state)
[ -z "$out" ] || fail "the second stop was blocked again; the input was {\"stop_hook_active\": true}: $out"
! grep -qF 'finished on the retry' "$FD/state.md" || fail "the second stop, input {\"stop_hook_active\": true}, did not archive the DONE item of state.md"
grep -qF 'finished on the retry' "$FD"/state-archive-*.md 2>/dev/null || fail "the second stop, input {\"stop_hook_active\": true}, did not write the DONE item to the archive: $(ls "$FD")"
rm "$FD/state.md"
out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "a missing state.md blocked the input {\"stop_hook_active\": false}: $out"
out=$(echo '{"stop_hook_active": false}' | CONVEYOR_FOREMAN='' bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "another session was checked"
}

# Bug (#2042): the '- DONE' items stayed in state.md until the next start, so a long session filled the cap with
# finished work. Each stop archives them, with their indented lines, beside state.md, and only the open lines stay.
# An archive that fails (a write kept from an earlier run) blocks the stop once with its error, so it is not lost.
t_state_stop_done() {
  local out open a
  ready
  open=$(lines 4000 '- open')
  { echo "$open"; printf -- '- DONE 2026-11-21 08:20 ET: first\n  its indented line\n'; lines 3000 '- DONE'; } > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "4000 open bytes and two DONE items blocked the input {\"stop_hook_active\": false}: $out"
  [ "$(cat "$FD/state.md")" = "$open" ] || fail "state.md does not hold only its open lines after a stop: $(grep -c DONE "$FD/state.md") DONE lines left"
  a=$(cat "$FD"/state-archive-*.md 2>/dev/null)
  grep -qF -- '- DONE 2026-11-21 08:20 ET: first' <<<"$a" && grep -qxF '  its indented line' <<<"$a" && [ "$(grep -c '^- DONE' <<<"$a")" -gt 50 ] \
    || fail "the archive beside state.md does not hold both DONE items with the indented line: $(ls "$FD")"
  echo held > "$FD/.state.md.archiving.0.0.x"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  jq -e '.decision == "block" and (.reason | test("not archived: .*state.md.archiving.0.0.x was written"))' <<<"$out" >/dev/null \
    || fail "an archive that failed on a kept write did not block the input {\"stop_hook_active\": false} with its error: $out"
}
# Bug (issue 1218): finished items whose line ENDS with ' - DONE' were counted as open, so the cap blocked a stop for lines the
# stop archives.
t_state_stop_done_end() {
  local out
  ready
  local open
  # The whole file is over the 8,000-byte cap, so a stop that counted these items as open would block.
  open=$(lines 4000 '- open')
  { echo "$open"; lines 5000 '- shipped item' | sed 's/$/ - DONE/'; printf '  an indented line of it\n'; } > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "4000 open bytes and 5000 bytes of items ending ' - DONE' blocked the stop; the input was {\"stop_hook_active\": false}: $out"
  [ "$(cat "$FD/state.md")" = "$open" ] || fail "the stop, input {\"stop_hook_active\": false}, left items ending ' - DONE' in state.md: $(grep -c ' - DONE' "$FD/state.md") left"
}
# Bug: the stop kept its own copy of the cap, so a change of CAP (pylib/foreman/run.py, which the start reads too) left
# the stop on the old one. The stop runs from a copy of the plugin with a changed CAP; the copy holds pylib.
t_state_stop_cap() {
  local out
  ready
  mkdir -p "$T/copy/conveyor" && cp -R "$SRC" "$T/copy/conveyor/foreman" && cp -R "$SRC/../lib" "$T/copy/conveyor/lib" \
    && cp -R "$SRC/../pylib" "$T/copy/conveyor/pylib"
  sed -i.bak 's/^CAP = 8000$/CAP = 10000/' "$T/copy/conveyor/pylib/foreman/run.py"
  grep -qx 'CAP = 10000' "$T/copy/conveyor/pylib/foreman/run.py" || fail "the copy of pylib/foreman/run.py has no CAP = 10000"
  lines 9000 '- open' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  jq -e '.decision == "block" and (.reason | test("8000-byte cap"))' <<<"$out" >/dev/null || fail "9000 open bytes under CAP=8000 did not block the input {\"stop_hook_active\": false}: $out"
  out=$(echo '{"stop_hook_active": false}' | bash "$T/copy/conveyor/foreman/stop.sh" state); [ -z "$out" ] || fail "9000 open bytes blocked the input {\"stop_hook_active\": false} under CAP=10000: $out"
  lines 11000 '- open' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$T/copy/conveyor/foreman/stop.sh" state)
  jq -e '.decision == "block" and (.reason | test("10000-byte cap"))' <<<"$out" >/dev/null || fail "11000 open bytes under CAP=10000 did not block the input {\"stop_hook_active\": false} with that cap: $out"
}
# Bug (the owner, 2026-11-27): only the size of state.md was checked, so finished items stayed open until it filled its cap
# again. A line that waits on an issue no snapshot holds open, or says to remove a path that is gone, refuses the stop
# once, naming the line and why; one whose wait still holds, a DONE item, and an issue with no snapshot to read, do not.
# A snapshot whose open list is empty holds no issue open: the last issue to close was missed when it was read as none.
# Each project's snapshot is read: #6 is open only in beta's, so a hook that read the first snapshot alone named it.
# Bug: the highest number of the whole group was the limit, so beta's #20 made alpha's #13 (filed after alpha's
# snapshot of 10:20 ET, whose highest is #10; the line is of 10:21 ET) "no longer open". Each snapshot is its own limit,
# with its own time: beta's is of 10:00 ET, so with the oldest time as alpha's too, #12 (above alpha's #10, on a line of
# 10:11 ET, before alpha's snapshot) was let through. gamma is not of the group, so its snapshot holding #8 open is not read.
t_state_stop_over() {
  local out r gone close
  CASE=state-stop-over
  ready
  mkdir -p "$T/keep"
  jq -n '{snapshotAt: "2026-11-27T15:20:00Z", open: {issues: [{issue: 7}]}, landed: [{issue: 10}]}' > "$FD/conveyor-snapshot-alpha.json"
  # beta names #20, so #8 and #9 are within both alpha's and beta's numbers: neither can be a new issue of either.
  jq -n '{snapshotAt: "2026-11-27T15:00:00Z", open: {issues: [{issue: 6}, {issue: 20}]}}' > "$FD/conveyor-snapshot-beta.json"
  jq -n '{snapshotAt: "2026-11-27T16:00:00Z", open: {issues: [{issue: 8}]}}' > "$FD/conveyor-snapshot-gamma.json"
  gone="- 2026-11-27 10:03 ET: OWED: remove $T/gone." close='- 2026-11-27 10:04 ET: OWED: close #9 once its fix is out.'
  printf '%s\n' '- 2026-11-27 10:00 ET: OWED after #7 lands: tell its readers.' '- 2026-11-27 10:01 ET: OWED after #8 lands: prune the archive.' \
    '- 2026-11-27 09:59 ET: OWED after #6 lands: fix the beta pages.' '- 2026-11-27 10:21 ET: OWED: close #13 once it is fixed.' \
    '- 2026-11-27 10:11 ET: OWED: close #12 by hand.' \
    "- 2026-11-27 10:02 ET: OWED: remove worktree $T/keep once it lands." "$gone" "$close" '- DONE 2026-11-27 10:05 ET: close #10.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  r=$(jq -r 'select(.decision == "block") | .reason' <<<"$out" 2>/dev/null)
  grep -qF '"- 2026-11-27 10:01 ET: OWED after #8 lands: prune ": #8 is no longer open' <<<"$r" \
    || fail "state.md line [after #8 lands], #8 open only in gamma's snapshot (not of the group), did not refuse the stop with the line and why: $out"
  grep -qF '"- 2026-11-27 10:11 ET: OWED: close #12 by hand.": #12 is no longer open' <<<"$r" \
    || fail "state.md line [10:11 ET: close #12], before alpha's snapshot of 10:20 ET and under beta's #20, did not refuse the stop: $out"
  grep -qF "\"${gone:0:50}\": $T/gone is gone" <<<"$r" || fail "state.md line [$gone], the path gone, did not refuse the stop with the line and why: $out"
  grep -qF "\"${close:0:50}\": #9 is no longer open" <<<"$r" || fail "state.md line [$close], #9 in no snapshot, did not refuse the stop with the line and why: $out"
  ! grep -qE "#6|#7|#10|#13|$T/keep" <<<"$r" || fail "state.md lines [after #6 lands] (#6 open in the beta snapshot only), [after #7 lands] (#7 open), [10:21 ET: close #13] (above alpha's #10, after its snapshot; beta's #20 is no limit for it), [remove worktree $T/keep] (it is there) or [- DONE ... close #10] were named: $r"
  out=$(echo '{"stop_hook_active": true}' | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "the second stop was refused again: $out"
  # Bug: the snapshot files were the list of projects, so with alpha's not kept yet, beta's #20 was the only limit and
  # alpha's new #13 was named "no longer open". alpha, of the group, has no snapshot, so no issue is judged.
  rm -f "$FD/conveyor-snapshot-alpha.json"
  echo '- 2026-11-27 10:21 ET: OWED: close #13 once it is fixed.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  [ -z "$out" ] || fail "state.md line [10:21 ET: close #13], with beta's snapshot (open 6, 20) and none of alpha's, refused the stop: $out"
  # beta's snapshot, built after every line below, holds none of their issues open, so it lets alpha's snapshot decide.
  jq -n '{snapshotAt: "2026-11-27T16:00:00Z", open: {issues: [{issue: 6}]}}' > "$FD/conveyor-snapshot-beta.json"
  # Bug: with a snapshot that names no issue (none open, none landed), the limit was empty, so #13, filed after the
  # snapshot of 10:05 ET and on a line of 10:06 ET, was named "no longer open". #7, on a line of 10:00 ET, is still judged.
  jq -n '{snapshotAt: "2026-11-27T15:05:00Z", open: {issues: []}}' > "$FD/conveyor-snapshot-alpha.json"
  printf '%s\n' '- 2026-11-27 10:00 ET: OWED after #7 lands: tell its readers.' '- 2026-11-27 10:06 ET: OWED: close #13 once it is fixed.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  r=$(jq -r 'select(.decision == "block") | .reason' <<<"$out" 2>/dev/null)
  grep -qF '#7 is no longer open' <<<"$r" \
    || fail "state.md line [10:00 ET: after #7 lands], with a snapshot of 10:05 ET of {open: {issues: []}}, did not refuse the stop: $out"
  ! grep -qF '#13' <<<"$r" || fail "state.md line [10:06 ET: close #13], with a snapshot of 10:05 ET that names no issue, was named: $r"
  # Bug: a snapshot that names no number (none open, none landed) has no highest number, and the stop then judged every
  # issue, so one filed after the snapshot was named "no longer open".
  echo '- 2026-11-27 10:06 ET: OWED: close #1840 once its fix is out.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  [ -z "$out" ] || fail "state.md line [10:06 ET: close #1840], written after the snapshot of 10:05 ET of {open: {issues: []}}, refused the stop: $out"
  # Bug: an issue filed after the snapshot was built (above every number it names) was named "no longer open". The
  # snapshot (10:05 ET) holds #12 open, so the limit is 12 and the line's #13, written after it, is not judged; its #11
  # is. With no landed card above, a limit read from the landed list alone would let #11 through.
  jq -n '{snapshotAt: "2026-11-27T15:05:00Z", open: {issues: [{issue: 7}, {issue: 12}]}, landed: [{issue: 5}]}' > "$FD/conveyor-snapshot-alpha.json"
  echo '- 2026-11-27 10:06 ET: OWED: close #13 once it is fixed by hand, and after #11 lands.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  r=$(jq -r 'select(.decision == "block") | .reason' <<<"$out" 2>/dev/null)
  grep -qF '#11 is no longer open' <<<"$r" || fail "state.md line [close #13 ... after #11 lands], snapshot open [7, 12], did not refuse the stop for #11: $out"
  ! grep -qF '#13 is no longer open' <<<"$r" || fail "state.md line [10:06 ET: close #13], #13 above every issue the snapshot of 10:05 ET names (7, 12, 5), was named: $r"
  # Bug: #12, the highest open issue, was closed by hand; the next snapshot names nothing above 7, so a line written
  # before that snapshot about #12 was let through as if #12 were filed after it. #12 is on an indented continuation,
  # which has the dated item's time (bug: such a line had no time, so #12 was let through). The item's first line is an
  # owed-check line, which is never named itself (common.py owed_is) but still gives its time to the line under it.
  jq -n '{snapshotAt: "2026-11-27T15:10:00Z", open: {issues: [{issue: 7}]}, landed: [{issue: 5}]}' > "$FD/conveyor-snapshot-alpha.json"
  printf '%s\n' '- 2026-11-27 10:06 ET: OWED: check its readers' '  after #12 lands.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  jq -e '.decision == "block" and (.reason | contains("\"  after #12 lands.\": #12 is no longer open"))' <<<"$out" >/dev/null \
    || fail "state.md item [10:06 ET: ... / (indented) after #12 lands], snapshot of 10:10 ET with open [7], did not refuse the stop for #12: $out"
  # Bug: a newer item whose time does not read kept the older item's time for its continuation, so #13, above the
  # snapshot's top and perhaps filed after it, was named "no longer open" under it.
  printf '%s\n' '- 2026-11-27 10:06 ET: OWED: check its readers' '  after #12 lands.' '- OWED: tell the readers' '  after #13 lands.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  ! grep -qF '#13 is no longer open' <<<"$out" \
    || fail "state.md items [10:06 ET: ... / (indented) after #12 lands / (no time) ... / (indented) after #13 lands], snapshot of 10:10 ET with open [7], named #13: $out"
  rm "$FD/conveyor-snapshot-alpha.json" "$FD/conveyor-snapshot-beta.json"
  echo '- 2026-11-27 10:00 ET: OWED after #7 lands: tell its readers.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "state.md line [after #7 lands] was judged with no snapshot to read: $out"
}
# Each project of the group (alpha, beta) has its own snapshot, so each is a limit of its own, with its own time.
t_state_stop_over_group() {
  local out r
  CASE=state-stop-over-group
  ready
  # Bug: every record's snapshot went into one limit, so beta's #20 let alpha's #12, filed after alpha's snapshot (10:05
  # ET, up to #7), be named "no longer open". #3 is under both records' numbers, so it is still judged. beta's snapshot
  # (10:10 ET) is newer than the line: a stop that held alpha's issues to the newest time would judge #12.
  jq -n '{snapshotAt: "2026-11-27T15:05:00Z", open: {issues: [{issue: 7}]}}' > "$FD/conveyor-snapshot-alpha.json"
  jq -n '{snapshotAt: "2026-11-27T15:10:00Z", open: {issues: [{issue: 20}]}}' > "$FD/conveyor-snapshot-beta.json"
  echo '- 2026-11-27 10:06 ET: OWED: close #12 once fixed, and after #3 lands.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  r=$(jq -r 'select(.decision == "block") | .reason' <<<"$out" 2>/dev/null)
  grep -qF '#3 is no longer open' <<<"$r" || fail "state.md line [10:06 ET: close #12 ... after #3 lands], snapshots alpha [7] of 10:05 ET and beta [20] of 10:10 ET, did not refuse the stop for #3: $out"
  ! grep -qF '#12 is no longer open' <<<"$r" || fail "state.md line [10:06 ET: close #12], above alpha's snapshot of 10:05 ET (up to #7) though under beta's #20 of 10:10 ET, was named: $r"
  # Bug: alpha's snapshot (10:10 ET, up to #7) is newer than the line, so #12 was there then and is judged; a stop that
  # held both snapshots to the oldest time (beta's 10:05 ET) let it through.
  jq -n '{snapshotAt: "2026-11-27T15:10:00Z", open: {issues: [{issue: 7}]}}' > "$FD/conveyor-snapshot-alpha.json"
  jq -n '{snapshotAt: "2026-11-27T15:05:00Z", open: {issues: [{issue: 20}]}}' > "$FD/conveyor-snapshot-beta.json"
  echo '- 2026-11-27 10:06 ET: OWED: close #12 once fixed.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  jq -e '.decision == "block" and (.reason | contains("#12 is no longer open"))' <<<"$out" >/dev/null \
    || fail "state.md line [10:06 ET: close #12], snapshots alpha [7] of 10:10 ET and beta [20] of 10:05 ET, did not refuse the stop for #12: $out"
  # Bug: a snapshot that names no issue has no limit, so alpha's empty one (10:05 ET) let its #12, filed after it, be
  # named "no longer open" under beta's #20.
  jq -n '{snapshotAt: "2026-11-27T15:05:00Z", open: {issues: []}}' > "$FD/conveyor-snapshot-alpha.json"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  ! grep -qF '#12 is no longer open' <<<"$out" || fail "state.md line [10:06 ET: close #12], snapshots alpha [] and beta [20] of 10:05 ET, was named: $out"
  # Bug: alpha's snapshot without its list (open null: gh did not list them) was dropped, so beta's alone (10:10 ET,
  # newer than the line, open [7]) named alpha's #12, which may be open, "no longer open". #3 is under every number too:
  # no issue is judged while one record's open issues are not known. A file that does not read is not known either.
  jq -n '{snapshotAt: "2026-11-27T15:05:00Z", open: null}' > "$FD/conveyor-snapshot-alpha.json"
  jq -n '{snapshotAt: "2026-11-27T15:10:00Z", open: {issues: [{issue: 7}]}}' > "$FD/conveyor-snapshot-beta.json"
  echo '- 2026-11-27 10:06 ET: OWED: close #12 once fixed, and after #3 lands.' > "$FD/state.md"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  [ -z "$out" ] || fail "state.md line [10:06 ET: close #12 ... after #3 lands], snapshots alpha {open: null} of 10:05 ET and beta [7] of 10:10 ET, was judged: $out"
  # beta is read after alpha, so its parse error comes after alpha's entry: a stop that kept what jq printed judged #12.
  mv "$FD/conveyor-snapshot-beta.json" "$FD/conveyor-snapshot-alpha.json"
  echo '{"open": ' > "$FD/conveyor-snapshot-beta.json"
  out=$(echo '{"stop_hook_active": false}' | bash "$SRC/stop.sh" state)
  [ -z "$out" ] || fail "state.md line [10:06 ET: close #12 ... after #3 lands], snapshots alpha [7] of 10:10 ET and beta (not JSON), was judged: $out"
}
# Bug: a path to remove is on the build host (askrun runs there over ssh), so one gone only here is not gone; and when
# the host does not answer, the stop cannot know, so it judges no path. The ssh stub stands in for the host: it has
# every path (no output), does not answer (255), or runs the check here, where the path is gone.
t_state_stop_over_host() {
  local out line
  CASE=state-stop-over-host
  ready
  jq '.ssh = "example-host"' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json"
  # With an ssh target the records are on a host, so each stop sends them the owner's profile (auto send) through ask: here it is sent.
  mkdir -p "$T/bin" "$T/ask" && : > "$T/ask/alpha" && : > "$T/ask/beta"
  printf '#!/usr/bin/env bash\ncase $(cat %q) in all) exit 0 ;; down) exit 255 ;; *) exec bash -c "${*: -1}" ;; esac\n' "$T/hostmode" > "$T/bin/ssh" && chmod +x "$T/bin/ssh"
  # The path is under /usr, a top folder this machine has and not a temporary one: a fallback that judged the path
  # here by its top folder (skipping /tmp, /private and /var, where $T is) would refuse the stop with the host down.
  local p=/usr/conveyor-gone-$$-onhost
  [ ! -e "$p" ] || fail "$p is there, so the case cannot show a path gone here"
  line="- 2026-11-27 10:03 ET: OWED: remove worktree $p."
  echo "$line" > "$FD/state.md"
  echo all > "$T/hostmode"
  out=$(echo '{"stop_hook_active": false}' | PATH="$T/bin:$PATH" bash "$SRC/stop.sh" state)
  [ -z "$out" ] || fail "state.md line [$line], the path gone here but on the build host, refused the stop: $out"
  echo down > "$T/hostmode"
  out=$(echo '{"stop_hook_active": false}' | PATH="$T/bin:$PATH" bash "$SRC/stop.sh" state)
  [ -z "$out" ] || fail "state.md line [$line], the build host not answering, refused the stop: $out"
  echo here > "$T/hostmode"
  out=$(echo '{"stop_hook_active": false}' | PATH="$T/bin:$PATH" bash "$SRC/stop.sh" state)
  jq -e --arg w "\"${line:0:50}\": $p is gone" '.decision == "block" and (.reason | contains($w))' <<<"$out" >/dev/null \
    || fail "state.md line [$line], the path gone on the build host too, did not refuse the stop with the line and why: $out"
}
# lines <bytes> <prefix>: that many bytes of 50-byte lines (49 characters and a newline), each starting with prefix.
# The padding is cut from one string in the shell, with no process started for each line (a run writes about 1,000).
lines() { local i l x; printf -v x '%49s' ''; x=${x// /x}; for ((i = 0; i < $1 / 50; i++)); do l="$2 $i"; printf '%s%s\n' "$l" "${x:0:49 - ${#l}}"; done; }

t_reply_stop() {
CASE=reply-stop
ready
turn() { # <uuid> <opening text> <reply>
  jq -cn --arg u "$1" --arg o "$2" --arg r "$3" '{type: "user", uuid: $u, message: {content: $o}}, {type: "assistant", message: {content: [{type: "text", text: $r}]}}' > "$T/t.jsonl"
  jq -cn --arg t "$T/t.jsonl" '{transcript_path: $t, stop_hook_active: true}' | bash "$SRC/stop.sh" reply
}
# Bug (#1292): any reply with a question mark was refused as a question to the owner, though a question mark also
# stands in a quote, a checklist or a code span. A question mark at a line's end, or in a line's middle with a space
# after it (what the old check refused), passes.
for r in 'Why is #7 red?' $'- Is #7 red?\n- Is #8 green?' 'The owner asked how do we get you to think better? Here is the answer: #7 is filed.' 'Run `grep a? file` to find #7.'; do
  out=$(turn "u1 $r" 'what now' "$r"); [ -z "$out" ] || fail "a reply with a question mark was refused (reply: $r): $out"
done
out=$(turn u2 'what now' 'Filed #9 and held it.'); [ -z "$out" ] || fail "a plain report was refused: $out"
out=$(turn u3 'what now' 'Want me to file it.'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "undone work passed: $out"
out=$(turn u3b 'what now' 'I still need to file #9.'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "work left undone passed: $out"
out=$(turn u3b 'what now' 'I still need to file #9.'); [ -z "$out" ] || fail "the same turn was refused twice (reply: I still need to file #9.): $out"
out=$(turn u3d 'what now' 'You still need to approve #7 because it changes the sign-in page.'); [ -z "$out" ] || fail "the owner's own decision was refused as unfinished work: $out"
# Bug (#362): an "I'll <verb>" tied to a later event or a standing rule was refused as undone work, costing a turn;
# a bare deferral is still refused.
for r in "When Conveyor sends its idle wake, I'll: pause the belt; write the 1.6.0 notes; run release-prep and the release" \
  "Until #361 lands, I'll check the health record directly for blocked cards on every wake" "When the queue empties, I'll release 1.6.0."; do
  out=$(turn "u3l $r" 'what now' "$r"); [ -z "$out" ] || fail "a future action tied to a later event was refused: $r: $out"
done
for r in "I'll file it." "I haven't filed it yet." "Released #9. I'll fix that next."; do
  out=$(turn "u3n $r" 'what now' "$r"); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "a bare deferral passed: $r: $out"
done
# A later event in one list item does not hide a bare deferral in the next item.
out=$(turn u3m 'what now' $'- When the queue empties, I\'ll release 1.6.0\n- I\'ll file it'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "a deferral in the next list item passed: $out"
# The whole final reply is checked, not only its last text block.
jq -cn '{type: "user", uuid: "u3e", message: {content: "what now"}}, {type: "assistant", message: {content: [{type: "text", text: "I still need to file #9."}, {type: "text", text: "Idle"}]}}' > "$T/t.jsonl"
out=$(jq -cn --arg t "$T/t.jsonl" '{transcript_path: $t}' | bash "$SRC/stop.sh" reply)
jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "undone work in an earlier text block passed (replies: I still need to file #9. / Idle): $out"
# A long turn is still checked when its opening entry is over a thousand entries back.
{ jq -cn '{type: "user", uuid: "u3f", message: {content: "what now"}}'
  for _ in $(seq 1000); do echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}]}}'; done
  jq -cn '{type: "assistant", message: {content: [{type: "text", text: "I still need to file #9."}]}}'; } > "$T/t.jsonl"
out=$(jq -cn --arg t "$T/t.jsonl" '{transcript_path: $t}' | bash "$SRC/stop.sh" reply)
jq -e '.decision == "block"' <<<"$out" >/dev/null && [ "$(cat "$FD/reply-mark")" = u3f ] || fail "a long turn whose opening left the last thousand entries passed: $out"
printf 'Conveyor: alpha: blocked: #7\nalpha: #7 is blocked\n' > "$FD/last-wake.txt"
out=$(turn u4 'Stop hook feedback: Conveyor: alpha: blocked: #7' '#5 is still running, nothing needs you.'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "play-by-play in a wake reply passed: $out"
out=$(turn u5 'Stop hook feedback: Conveyor: alpha: blocked: #7' 'Idle'); [ -z "$out" ] || fail "a one-word wake reply was refused: $out"
# Bug (#1228): the standing-yes rule needs the "Done without asking" line in the next reply, and a wake reply was
# refused for it as a report, so the Foreman kept one rule or the other. The line passes alone and beside a line that
# needs the owner; a report beside it is still refused; a line without the id is no such line.
done_line='Done without asking (review-followup): released #926 so its review could finish; logged as c20261121T1-s-1.'
out=$(turn u5a 'Stop hook feedback: Conveyor: alpha: blocked: #7' "$done_line"); [ -z "$out" ] || fail "wake reply [$done_line] was refused: $out"
owner_line='#7 needs your call: its fix changes the sign-in page.'
out=$(turn u5b 'Stop hook feedback: Conveyor: alpha: blocked: #7' "$done_line"$'\n'"$owner_line"); [ -z "$out" ] || fail "wake reply [$done_line + $owner_line] was refused: $out"
out=$(turn u5c 'Stop hook feedback: Conveyor: alpha: blocked: #7' "$done_line"$'\n''#12 landed successfully.'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "wake reply [$done_line + '#12 landed successfully.'] passed: $out"
out=$(turn u5d 'Stop hook feedback: Conveyor: alpha: blocked: #7' 'Done without asking: #12 landed successfully.'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "wake reply [Done without asking: #12 landed successfully.] passed: $out"
out=$(turn u6 'Stop hook feedback: Conveyor: alpha: blocked: #7' '#12 landed successfully.'); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "a report in a wake reply passed: $out"
out=$(turn u7 'Stop hook feedback: Conveyor: alpha: blocked: #7' '#7 needs your call: its fix changes the sign-in page.'); [ -z "$out" ] || fail "a wake reply naming what needs the owner was refused: $out"
# Bug (#139): a wake reply reporting a defect in Conveyor itself was refused as a status note, so the Foreman wrote
# Idle and the owner never saw it. A plugin-problem line passes, and is noted in plugin-bugs.md once.
bug='Plugin problem (for the conveyor-belt repo): setup never sets linkFromMain, so card c20261116T101500-alpha-7 has no packages; evidence ~/cards/c20261116T101500-alpha-7/test.log.'
out=$(turn u10 'Stop hook feedback: Conveyor: alpha: blocked: #7' "$bug"); [ -z "$out" ] || fail "a plugin-problem line in a wake reply was refused: $out"
[ "$(grep -c '^- ' "$FD/plugin-bugs.md" 2>/dev/null)" = 1 ] && grep -qE '^- [0-9T:-]+Z · card c20261116T101500-alpha-7 · setup never sets linkFromMain.* · evidence: ~/cards/c20261116T101500-alpha-7/test\.log$' "$FD/plugin-bugs.md" \
  || fail "the plugin problem was not noted with its time, card, finding and evidence: $(cat "$FD/plugin-bugs.md" 2>&1)"
# A status note beside it is still refused, the form named; the line said again is not noted twice.
out=$(turn u11 'Stop hook feedback: Conveyor: alpha: blocked: #7' "Released #926 so its review could finish."$'\n'"$bug")
jq -e '.decision == "block" and (.reason | contains("Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>"))' <<<"$out" >/dev/null || fail "a status note beside a plugin problem passed: $out"
[ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 1 ] || fail "a plugin problem said again was noted twice: $(cat "$FD/plugin-bugs.md")"
# A finding in other words is refused, and told the form that keeps it.
out=$(turn u12 'Stop hook feedback: Conveyor: alpha: blocked: #7' 'The tests likely failed because Conveyor does not install packages in card worktrees, another plugin problem.')
jq -e '.decision == "block" and (.reason | contains("Plugin problem (for the conveyor-belt repo): <the command or step>, <what it did>, <what you expected>[, cause not checked: <what you think the cause is>], card <card>, evidence <path>"))' <<<"$out" >/dev/null \
  || fail "the plugin finding reply 'The tests likely failed because Conveyor does not install packages in card worktrees, another plugin problem.' was not told the form to use: $out"
# Only the owner can file a plugin problem, so "not filed yet" on its line is no unfinished work of the Foreman's; a
# finding that is part of one noted before is noted on its own.
out=$(turn u13 'what now' 'Plugin problem (for the conveyor-belt repo): setup never sets linkFromMain, not filed yet.'); [ -z "$out" ] || fail "a plugin problem not filed yet was refused as unfinished work: $out"
[ "$(grep -c '^- ' "$FD/plugin-bugs.md")" = 2 ] || fail "a shorter plugin problem was taken for one noted before: $(cat "$FD/plugin-bugs.md")"
# A wake delivered as a meta entry opens its own turn: its reply is checked as a wake reply, not as the owner's last message.
jq -cn '{type: "user", uuid: "u8", message: {content: "watch"}}, {type: "assistant", message: {content: [{type: "text", text: "Watching."}]}},
  {type: "user", uuid: "u8w", isMeta: true, message: {content: "Stop hook feedback: Conveyor: alpha: blocked: #7"}},
  {type: "assistant", message: {content: [{type: "text", text: "#12 landed successfully."}]}}' > "$T/t.jsonl"
out=$(jq -cn --arg t "$T/t.jsonl" '{transcript_path: $t}' | bash "$SRC/stop.sh" reply)
jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "a report replying to a meta wake passed: $out"
# Bug (#243): the owner typed a request during a turn that began with a wake, and the report answering it was refused
# as a wake reply, so the Foreman wrote it twice. A message the owner types mid-turn (a queued_command entry of human
# origin) makes the reply an answer to the owner; a task notification queued mid-turn does not.
midturn() { # <uuid> <origin kind>
  jq -cn --arg u "$1" --arg k "$2" '{type: "user", uuid: $u, isMeta: true, message: {content: "Stop hook feedback: Conveyor: alpha: blocked: #7"}},
    {type: "assistant", message: {content: [{type: "tool_use", name: "Bash"}]}},
    {type: "attachment", attachment: {type: "queued_command", prompt: "file the bugs you found", origin: {kind: $k}}},
    {type: "user", message: {content: [{type: "tool_result", content: "ok"}]}},
    {type: "assistant", message: {content: [{type: "text", text: "Filed #31 and #32 in the conveyor-belt repo."}]}}' > "$T/t.jsonl"
  jq -cn --arg t "$T/t.jsonl" '{transcript_path: $t}' | bash "$SRC/stop.sh" reply
}
out=$(midturn u14 human); [ -z "$out" ] || fail "the reply to the owner's mid-turn request was judged as a wake reply: $out"
out=$(midturn u15 task-notification); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "a report replying to a wake passed after a task notification: $out"
# Other meta entries still do not open a turn.
jq -cn '{type: "user", uuid: "u9", message: {content: "what now"}}, {type: "user", uuid: "u9m", isMeta: true, message: {content: "Caveat: example"}},
  {type: "assistant", message: {content: [{type: "text", text: "Should I file #9?"}]}}' > "$T/t.jsonl"
out=$(jq -cn --arg t "$T/t.jsonl" '{transcript_path: $t}' | bash "$SRC/stop.sh" reply)
jq -e '.decision == "block"' <<<"$out" >/dev/null && [ "$(cat "$FD/reply-mark")" = u9 ] || fail "a meta entry that is not a wake opened the turn: $out"
}

t_filing() {
CASE=filing
ready
# The session's transcript (TR) is empty: it opened no plan, so the plan gate (filing_plan.py) lets each filing through.
export TR=$T/transcript.jsonl; : > "$TR"
# An issue the Foreman files is held from its first sight: before the command runs, the record it files in starts new
# issues held (beta by -R, alpha as the checkout it runs in, the hook input's cwd); after it, each issue linked is held
# in its own record, and the records start new issues in the queue again. The filing hook reads one plain command, so
# each record's issue is filed by a command of its own.
: > "$T/calls"
fileask; printf 'Benefit: example\n## Done when\n- It shows.\n' > "$T/body.md" || fail "the body file was not written"
b=$T/body.md # b: a body file the filing checks let through
# Each Bash call's filing is its own (tool_use_id): beta's call is fb, alpha's has none, as the filed hooks below.
for cmd in "fb|gh issue create -R example/beta --title example --body-file $b" "|gh issue create --title example --body-file $b"; do
  out=$(jq -cn --arg c "${cmd#*|}" --arg t "${cmd%%|*}" --arg d "$M" '{transcript_path: $ENV.TR, hook_event_name: "PreToolUse",cwd: $d, tool_input: {command: $c}} + (if $t == "" then {} else {tool_use_id: $t} end)' | bash "$SRC/foreman.sh" filing)
  [ -z "$out" ] || fail "the filing command was refused (command: $cmd): $out"
done
cmd=${cmd#*|}
grep -qx 'alpha control start held' "$T/calls" && grep -qx 'beta control start held' "$T/calls" \
  || fail "a record a command files in does not start new issues held before it runs (command: $cmd): $(cat "$T/calls")"
: > "$T/calls"
# beta's call ends first, while alpha's runs on: its issues are held, and no record starts new issues in the queue yet.
jq -cn --arg c "gh issue create -R example/beta --title example --body-file $b" '{hook_event_name: "PostToolUse", tool_use_id: "fb", tool_input: {command: $c},
  tool_response: {stdout: "https://github.com/example/beta/issues/12\nhttps://github.com/example/beta/issues/15\n", stderr: ""}}' | bash "$SRC/foreman.sh" filed > /dev/null
! grep -q 'control start queue' "$T/calls" || fail "a record started new issues in the queue while another filing ran: $(cat "$T/calls")"
# Issue 330: three issues filed in one command are all held, and each by `control adopt`, which leaves one the owner
# released before this hook ran released (startrule.test.sh t_startadopt), where `control hold` held it again.
out=$(jq -cn --arg c "$cmd" '{hook_event_name: "PostToolUse", tool_input: {command: $c},
  tool_response: {stdout: "https://github.com/example/beta/issues/12\nhttps://github.com/example/beta/issues/15\nhttps://github.com/example/alpha/issues/30\n", stderr: ""}}' \
  | bash "$SRC/foreman.sh" filed)
grep -qx 'beta control adopt 12 15' "$T/calls" && grep -qx 'alpha control adopt 30' "$T/calls" || fail "each issue filed is not held in its own record: $(cat "$T/calls")"
[ "$(grep -c 'control start queue' "$T/calls")" = 2 ] || fail "the records do not start new issues in the queue again: $(cat "$T/calls")"
[ "$(sed -n '$p' "$T/calls" | cut -d' ' -f2-)" = 'control start queue filed' ] || fail "the queue was set back before every issue was held: $(cat "$T/calls")"
jq -e '.hookSpecificOutput.additionalContext | test("#?12") and test("15") and test("30")' <<<"$out" >/dev/null || fail "the Foreman is not told what was held: $out"
# Issue 330: the Foreman is told as held only the issues the record holds after the adopt: one released already
# (#15) is named apart, not as held with a word to release it again. The adopt prints its one line: the record is
# `control`'s, read after it. Bug it catches too: the Foreman read the adopt's line as the record and told #15 as held.
in=$(jq -cn --arg c "$cmd" '{hook_event_name: "PostToolUse", tool_input: {command: $c}, tool_response: {stdout: "https://github.com/example/beta/issues/12\nhttps://github.com/example/beta/issues/15\n"}}')
out=$(CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in 'control adopt 12 15') echo 'conveyor: control adopt 12 15: saved' ;; control) echo '{\"held\":[3,12],\"startSeen\":[3,12,15]}' ;; esac" bash "$SRC/foreman.sh" filed <<<"$in")
jq -e '.hookSpecificOutput.additionalContext | test("Held in Conveyor \\(beta: 12\\)") and test("released already \\(beta: 15\\)")' <<<"$out" >/dev/null \
  || fail "a released issue was told to the Foreman as held: $out"
# Issue 330: a record whose engine has no `control adopt` (it pins an older one) refuses it as a usage error: the
# issues are held with `control hold` there, not reported as not held after GitHub filed them.
: > "$T/calls"
out=$(CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in 'control adopt'*) echo 'usage: conveyor.sh control [hold <issue>...]' >&2; exit 2 ;; 'control hold'*) echo '{\"held\":[12,15]}' ;; esac" \
  bash "$SRC/foreman.sh" filed <<<"$in")
grep -qx 'control hold 12 15' "$T/calls" && jq -e '.hookSpecificOutput.additionalContext | test("Held in Conveyor \\(beta: 12, 15\\)")' <<<"$out" >/dev/null \
  || fail "an older engine's record did not hold the issues filed: $out $(cat "$T/calls")"
# Nor does the Foreman start new issues in the queue again while the research lane's filer holds its turn: the filer,
# seeing them set held by the Foreman's filing, set nothing, and its issue is not yet held.
printf 'alpha\n' > "$FH"; : > "$T/calls"; mkdir -p "$T/state/lanes/research-filer"; mkfifo "$T/turn"
flock "$T/state/lanes/research-filer/filing.lock" sh -c "read x < '$T/turn'" & turn=$!
until flock -n "$T/state/lanes/research-filer/filing.lock" true; [ $? = 1 ]; do sleep 0.1; done
jq -cn --arg c "$cmd" '{hook_event_name: "PostToolUse", tool_input: {command: $c}, tool_response: {stdout: "", stderr: ""}}' \
  | LOCKAT=$T/state/lanes/research-filer/filing.lock LOCKED=$T/filed.at PYTHONPATH=$SRC/.. pylockat filed > "$T/filed" 2>&1 & filed=$!
wait_until '[ -e "$T/filed.at" ] || ! kill -0 "$filed" 2>/dev/null' # it waits at the turn's lock (pylockat), or has ended
! grep -q 'start queue' "$T/calls" || { echo go > "$T/turn"; fail "the Foreman started new issues in the queue again while the lane's filer held its turn: $(cat "$T/calls")"; }
echo go > "$T/turn"; wait "$turn"; wait "$filed"
[ "$(cat "$T/calls")" = 'alpha control start queue filed' ] && [ ! -s "$FH" ] \
  || fail "the Foreman did not start new issues in the queue again once the filer's turn was free: $(cat "$T/calls" "$T/filed")"
# A quoted subcommand files an issue just the same: it is held before and after.
cmd="gh issue 'create' --repo example/alpha --title example --body-file $b"
: > "$T/calls"
out=$(jq -cn --arg c "$cmd" '{transcript_path: $ENV.TR, hook_event_name: "PreToolUse",tool_input: {command: $c}}' | bash "$SRC/foreman.sh" filing)
grep -q 'control start held' "$T/calls" || fail "a quoted filing command was not seen before it ran: $(cat "$T/calls")"
: > "$T/calls"
out=$(jq -cn --arg c "$cmd" '{hook_event_name: "PostToolUse", tool_input: {command: $c}, tool_response: {stdout: "https://github.com/example/alpha/issues/31\n"}}' \
  | bash "$SRC/foreman.sh" filed)
grep -qx 'alpha control adopt 31' "$T/calls" || fail "a quoted filing command's issue was not held: $(cat "$T/calls")"
# A subcommand made by an expansion cannot be read, so it is taken as filing (held, or refused when where it files
# cannot be read); flags before the subcommand do not hide it.
# Another HTTP client (curl, wget, a script) files an issue on the issues list or GraphQL endpoint just as gh does, and
# whether it writes cannot be read: a script POSTs whenever it sends a body, a quoted `;` is no command break, and an
# escape (\u, \x, %) spells the endpoint or createIssue all the same. So naming either endpoint is held, and so is a
# request read from a file (a curl config, a wget input file) or made by an expansion. A plain curl or wget GET of one
# URL (no body, no method) files nothing: bug caught (follow-up F3 of #2034), a `curl --netrc` read of the issues
# list was held as a filing.
bs='\'
# Each is no plain `gh issue create ... --body-file <path>`, so the Foreman's filing hook refuses it before it runs
# (conveyor/pylib/tests/foreman/test_filing_cause.py Shapes).
for cmd in "sub=create; gh issue \"\$sub\" --title example --body-file $b" 'gh issue ${sub} --title example' 'gh issue $(echo create) --title example' 'gh issue `echo new` --title example' \
  'sub=create; gh issue --repo example/alpha "$sub" --title example' 'gh issue -R example/alpha $sub' 'gh issue --repo=example/alpha $sub' \
  "gh issue --repo example/alpha create --title example --body-file $b" "gh issue -R example/alpha new --body-file $b" \
  "noun=issue; sub=create; gh \"\$noun\" \"\$sub\" --title example --body-file $b" 'gh -R example/alpha $noun $sub' 'conveyor.sh gh-write "$noun" create' \
  'repo=example/alpha; gh issue --repo "$repo" "$sub"' "sub=create; gh issue -Rexample/alpha \"\$sub\" --title example --body-file $b" \
  'gh -Rexample/alpha issue $sub' 'gh -Rexample/alpha $noun create' "gh api repos/example/alpha/issues -f title=example -f \$'body=Benefit: example\n## Done when\n- It shows.'" \
  "gh api graphql -f query='mutation { createIssue(input: {repositoryId: \"x\", title: \"example\"}) { issue { url } } }'" \
  'gh api graphql -F query=@reports/create.graphql' 'gh api graphql --input reports/create.json' 'gh api graphql -f query="$q"' \
  'wget --post-data=title=example "https://api.github.com/repos/$repo/issues"' 'curl -d @reports/create.json https://api.github.com/graphql' \
  "python3 -c 'import urllib.request as u; u.urlopen(u.Request(\"https://api.github.com/repos/example/alpha/issues\", b\"{}\", method=\"POST\"))'" \
  'curl --netrc --config reports/create.curl' 'curl --netrc -Kreports/create.curl' 'wget -i reports/urls.txt' 'curl -X POST "$url" -d @reports/create.json' \
  "python3 -c 'import urllib.request as u; u.urlopen(u.Request(\"https://api.github.com/repos/example/alpha/issues\", b\"{}\", headers={\"Authorization\":\"Bearer TOKEN\"}))'" \
  "curl --netrc https://api.github.com/graphql --json '{\"query\":\"mutation { create${bs}u0049ssue(input:{repositoryId:\\\"ID\\\",title:\\\"example\\\"}) { issue { id } } }\"}'" \
  "gh api graphql -f query='mutation { create${bs}u0049ssue(input: {repositoryId: \"x\", title: \"example\"}) { issue { url } } }'" \
  "python3 -c 'u.urlopen(\"https://api.github.com/repos/example/alpha/${bs}x69ssues\", b\"{}\")'" 'curl -d x https://api.github.com/repos/example/alpha/%69ssues' \
  "curl --netrc https://api.github.com/graphql -d '{\"query\":\"{ viewer { login } }\"}'"; do
  : > "$T/calls"; : > "$FH"
  out=$(jq -cn --arg c "$cmd" '{transcript_path: $ENV.TR, hook_event_name: "PreToolUse",tool_input: {command: $c}}' | bash "$SRC/foreman.sh" filing)
  # The Foreman's filing hook refuses a command it does not read (filing-cause.sh: filing_cause.py filing_read) before it runs, and it
  # sets no record. Either way it never runs unheld.
  { jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("reads only one plain filing command"))' <<<"$out" >/dev/null && [ ! -s "$T/calls" ]; } \
    || fail "a filing command the hook does not read was not refused before it ran ($cmd): $out $(cat "$T/calls")"
done
for cmd in 'gh issue view 7 --json "$f"' 'gh issue -R example/alpha view 7 --json "$f"' 'repo=example/alpha; gh issue --repo "$repo" view 7' \
  'gh issue -R $repo view 7' 'gh issue --repo=$repo view 7' 'gh --repo "$repo" issue view 7' 'gh issue -Rexample/alpha view 7' \
  'gh api repos/example/alpha/issues/7/comments' 'curl https://api.github.com/repos/example/alpha/issues/7' \
  'curl --netrc https://api.github.com/repos/example/alpha/issues' \
  'gh api graphql -f query="{ viewer { login } }"' 'cat docs/graphql.md' 'printf "%s\n" example'; do
  : > "$T/calls"; : > "$FH"
  out=$(jq -cn --arg c "$cmd" '{transcript_path: $ENV.TR, hook_event_name: "PreToolUse",tool_input: {command: $c}}' | bash "$SRC/foreman.sh" filing)
  [ ! -s "$T/calls" ] || fail "reading an issue was taken for filing ($cmd): $(cat "$T/calls")"
done
cmd="gh issue 'create' --repo example/alpha --title example --body-file $b"
# Records that cannot be read hold nothing, so the filing command is refused, not run.
jq '.records = []' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" && cp "$XDG_CONFIG_HOME/conveyor/host.json" "$T/h0" && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json"
out=$(jq -cn --arg c "$cmd" '{transcript_path: $ENV.TR, hook_event_name: "PreToolUse",tool_input: {command: $c}}' | bash "$SRC/foreman.sh" filing)
jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "filing ran with no record to hold its issue in: $out"
out=$(jq -cn --arg c "$cmd" '{hook_event_name: "PostToolUse", tool_input: {command: $c}, tool_response: {stdout: "https://github.com/example/alpha/issues/32\n"}}' \
  | bash "$SRC/foreman.sh" filed)
jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "an issue filed with no record to hold it in was let pass: $out"
mv "$T/h0" "$XDG_CONFIG_HOME/conveyor/host.json"
# Issue 330: a filing command run in the background has its filed hook as it starts, so the records went back to the
# queue before its issues were filed, and its output linked none: none was held. It is refused, with nothing set.
: > "$T/calls"
out=$(jq -cn --arg c "$cmd" '{transcript_path: $ENV.TR, hook_event_name: "PreToolUse",tool_input: {command: $c, run_in_background: true}}' | bash "$SRC/foreman.sh" filing)
jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null && [ ! -s "$T/calls" ] \
  || fail "a filing command run in the background was not refused, or set records: $out $(cat "$T/calls")"
}

t_ask_pin() {
CASE=ask-pin
ready
# A record command runs the pinned install only when the pin is a full commit id: a pin that is a path (../escape)
# would run a conveyor.sh outside the versions folder.
mkdir -p "$T/gamma/.conveyor" "$XDG_DATA_HOME/conveyor/escape/conveyor" "$XDG_DATA_HOME/conveyor/versions/$PIN2/conveyor"
for d in escape "versions/$PIN2"; do printf '#!/usr/bin/env bash\necho "ran %s $*"\n' "$d" > "$XDG_DATA_HOME/conveyor/$d/conveyor/conveyor.sh"; done
jq -n --arg p "$PIN2" '{plugin: {commit: $p}}' > "$T/gamma/.conveyor/project.json"
askg() { env -u CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_DIR="$FD" bash -c '. "$1/lib.sh" && ask gamma "$2" health' _ "$SRC" "$T/gamma"; }
out=$(askg 2>&1)
[ "$out" = "ran versions/$PIN2 health" ] || fail "a full commit pin did not run its install: $out"
# Bug caught (#961): testissue run over ssh, or for another project of the group, could not see the Foreman's mark
# file, so the issue it filed was queued at once. ask adds the mark to testissue alone (the case clears the inherited
# one first): a card session would claim the role.
printf '#!/usr/bin/env bash\necho "$1 mark=${CONVEYOR_FOREMAN:-}"\n' > "$XDG_DATA_HOME/conveyor/versions/$PIN2/conveyor/conveyor.sh"
for c in testissue health; do out=$(env -u CONVEYOR_FOREMAN -u CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_DIR="$FD" bash -c '. "$1/lib.sh" && ask gamma "$2" "$3" "$4"' _ "$SRC" "$T/gamma" "$c" $'Benefit: x\n## Done when\n- It is marked.' 2>&1); echo "$out"; done > "$T/marks"
[ "$(cat "$T/marks")" = $'testissue mark=1\nhealth mark=' ] || fail "the Foreman's mark did not reach testissue alone: $(cat "$T/marks")"
# Bug caught (#1589): over ssh the host's command has none of this machine's environment, so the watcher's
# CONVEYOR_REVIEWRETRY must be in the command itself, or the host's retry is not marked as review-retry's and the
# issue is given back again with no end. Its value is the card review-retry gives back (#1601: the host's retry tells
# that card, already given back by the engine, from a failure), so it reaches the host whole. A Foreman's own retry (a standing rule's, fixed-block) reaches the host as
# the Foreman's (CONVEYOR_RETRYBY): with no mark the host takes it for the owner's own retry, which lets review-retry give
# the issue back once more. The host file names an ssh target; the ssh stub runs the command here in an
# empty environment, as the host would.
cp "$XDG_CONFIG_HOME/conveyor/host.json" "$T/h0" && jq '.ssh = "example-host"' "$T/h0" > "$XDG_CONFIG_HOME/conveyor/host.json" && mkdir -p "$T/bin" \
  && printf '#!/usr/bin/env bash\nexec env -i PATH="$PATH" HOME="$HOME" XDG_DATA_HOME="$XDG_DATA_HOME" bash -c "${*: -1}"\n' > "$T/bin/ssh" && chmod +x "$T/bin/ssh" \
  && printf '#!/usr/bin/env bash\necho "$1 reviewretry=${CONVEYOR_REVIEWRETRY:-} by=${CONVEYOR_RETRYBY:-}"\n' > "$XDG_DATA_HOME/conveyor/versions/$PIN2/conveyor/conveyor.sh" || fail "the ssh fixture was not made"
for rr in c7 ''; do env -u CONVEYOR_FOREMAN_ASK PATH="$T/bin:$PATH" CONVEYOR_REVIEWRETRY=$rr CONVEYOR_FOREMAN_DIR="$FD" bash -c '. "$1/lib.sh" && ask gamma "$2" retry 7' _ "$SRC" "$T/gamma" 2>&1; done > "$T/marks"
mv "$T/h0" "$XDG_CONFIG_HOME/conveyor/host.json"
[ "$(cat "$T/marks")" = $'retry reviewretry=c7 by=foreman\nretry reviewretry= by=foreman' ] \
  || fail "ask gamma retry 7 over ssh, run with CONVEYOR_REVIEWRETRY=c7 and then with none, did not reach the host marked as review-retry's and the Foreman's: $(cat "$T/marks")"
for pin in ../escape "../escape/../versions/$PIN2" "${PIN2^^}" 7; do
  jq -n --arg p "$pin" '{plugin: {commit: $p}}' > "$T/gamma/.conveyor/project.json"
  out=$(askg 2>&1) \
    && fail "the pin $pin was accepted: $out"
  [[ $out != *ran* ]] || fail "the pin $pin ran a conveyor.sh: $out"
done
jq -n '{plugin: {commit: 7}}' > "$T/gamma/.conveyor/project.json"
askg > /dev/null 2>&1 && fail "a numeric pin was accepted"
}

t_ask_self() {
CASE=ask-self
ready
unset CONVEYOR_FOREMAN_ASK
# Bug caught (issue 40): a record whose pack has no plugin key (the plugin's own checkout, which runs the engine from
# itself) had no engine the Foreman could run, so it read as unreachable and its cards never woke the Foreman. alpha
# follows an install here; beta runs its own conveyor/conveyor.sh, with card 7 blocked.
mkdir -p "$XDG_DATA_HOME/conveyor/versions/$PIN2/conveyor" "$T/beta/conveyor"
jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" && jq -n --arg c "$PIN2" '{commit: $c}' > "$M/.git/conveyor-engine.json"
jq 'del(.plugin)' "$T/beta/.conveyor/project.json" > "$T/p" && mv "$T/p" "$T/beta/.conveyor/project.json"
belt() { jq -c --argjson i "$1" --arg t "$2" '.belt = [{card: "c\($i)", issue: $i, step: "build", title: $t}]'; }
snap '[]' '[]' | belt 5 "an alpha page" > "$T/snap-alpha"; snap '[]' '[7]' | belt 8 "a beta page" > "$T/snap-beta"
for e in "$XDG_DATA_HOME/conveyor/versions/$PIN2:alpha" "$T/beta:beta"; do
  printf '#!/usr/bin/env bash\n[ "$1" = snapshot ] && cat %q\n' "$T/snap-${e##*:}" > "${e%:*}/conveyor/conveyor.sh"
done
out=$(cd "$M" && bash "$SRC/../conveyor.sh" foreman status 2>&1)
grep -qxF "alpha: 1 on the belt" <<<"$out" && grep -qF "#5 build" <<<"$out" || fail "status did not read the record that follows an install: $out"
grep -qxF "beta: 1 on the belt" <<<"$out" && grep -qF "#8 build" <<<"$out" || fail "status did not read the record that runs its own engine: $out"
bash "$SRC/watch-conveyor.sh" --once || fail "no wake for the blocked card of the record that runs its own engine"
grep -qF "beta: #7 is blocked" "$FD"/pending/*.wake || fail "the wake does not name beta's blocked card: $(cat "$FD"/pending/*.wake)"
}

# ada: the Foreman named Ada (as launch names it), each record command noted, and no CONVEYOR_FOREMAN. The cases session
# and session_fork start from it and run side by side.
ada() {
ready; fileask
jq '.foreman.name = "Ada"' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json"
unset CONVEYOR_FOREMAN
rm -f "$FD"/pending/*.wake
}
# Over the 8,000-byte cap (CAP in pylib/foreman/run.py), so a stop that runs the Foreman's hook is blocked.
big() { head -c 9000 /dev/zero | tr '\0' x > "$FD/state.md"; }
t_session() {
CASE=session
# The Foreman is marked by session, not by environment: a session started with no CONVEYOR_FOREMAN (claude
# --continue, an IDE) is the Foreman when /conveyor-belt:foreman marked it, and only then. Losing the mark silently
# left a Foreman running for hours with no alert.
ada
big; out=$(sess s1 | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "an unmarked session ran the Foreman's stop hook: $out"
out=$(bash "$SRC/foreman.sh" claim s1) || fail "the claim failed: $out"
[ "$(head -n 1 <<<"$out")" = "This session is now the Foreman (Ada): its watchers start at the end of this turn." ] || fail "the claim does not say so in one line: $out"
grep -qF 'Foreman mode: you are Ada' <<<"$out" || fail "the claiming session got no Foreman rules: $out"
out=$(sess s1 | bash "$SRC/stop.sh" state); jq -e '.decision == "block"' <<<"$out" >/dev/null || fail "the marked session did not run the Foreman's stop hook: $out"
out=$(sess s2 | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "a session that is not marked ran the Foreman's stop hook: $out"
echo small > "$FD/state.md"
# Continued or resumed with the same id, it is still the Foreman: its start gives it its rules.
out=$(sess s1 resume | bash "$SRC/foreman.sh" start | ctx); grep -qF 'Foreman mode: you are Ada' <<<"$out" || fail "the resumed Foreman got no Foreman start: $out"
# Bugs: an issue the Foreman files carries no benefit or guarded-risk line, so the benefit hold cannot read why it is
# worth building; the Foreman's question on an issue held by `no live benefit` hides that no live case is known or the
# gain was never measured, and does not recommend closing or measuring first. The Foreman's Claude session writes both
# texts, steered only by the rules its start and `foreman.sh procedures` give it, so no command makes them: the check is
# that the start sends the Foreman to the procedures before it files an issue and on that hold, and they give both rules.
# (The start's room is full: the size cases in foreman-size.test.sh fail when the rules themselves go in it.)
grep -qE 'run [^ ]*foreman\.sh procedures "<section>" \(the section for that step\) and follow what it prints .*, before you file an issue, and on a "no live benefit" hold\.' <<<"$out" \
  || fail "the start of the resumed Foreman (session s1, source resume) does not send it to the procedures before it files an issue and on a \"no live benefit\" hold: $(grep -F 'Procedures:' <<<"$out")"
p=$(bash "$SRC/foreman.sh" procedures)
for r in 'Each issue you file has a line `Benefit: <the live case it fixes, or the gain as measured>`, or `Guards: <the risk>`' \
  'An issue skipped by the rule `no live benefit` waits for the owner'"'"'s yes. Ask the owner by the picker.' \
  'says plainly that no live case is known or the gain was never measured' \
  '"Recommended" goes on closing the issue or measuring first' 'add a comment with a line `Benefit approved: <date>'; do
  grep -qF -- "$r" <<<"$p" || fail "foreman.sh procedures does not print \"$r\": ${p: -800}"
done
out=$(sess s2 startup | bash "$SRC/foreman.sh" start); [ -z "$out" ] || fail "another session got the Foreman's start: $out"
# A claim from a second session moves the mark, and the first session's waiter and its watchers exit at once.
# The waiter's output goes through cat, which ends only once nothing the waiter started holds it open.
rm -f "$FD/waiter.pid"
# The watcher is slow to stop on TERM: the claim still returns only once it is gone.
sess s1 | CONVEYOR_FOREMAN_WATCHERS="trap 'sleep 1; exit' TERM; echo \$\$ > $T/w1; while :; do sleep 1; done" bash "$SRC/waiter.sh" 2>&1 | cat > "$T/wout" & cp=$! # sleep: the 1 s the stand-in watcher takes to stop, ten of the waiter's 0.1 s checks
wait_until '[ -s "$FD/waiter.pid" ] && [ -s "$T/w1" ] || ! kill -0 "$cp" 2>/dev/null'
[ -s "$T/w1" ] || fail "the Foreman's waiter did not start its watchers"
wp=$(cut -d' ' -f1 "$FD/waiter.pid")
bash "$SRC/foreman.sh" claim s2 > /dev/null || fail "the second claim failed"
[ "$(cut -d' ' -f1 "$FD/session")" = s2 ] || fail "the second claim did not move the mark: $(cat "$FD/session")"
kill -0 "$wp" 2>/dev/null && { kill "$wp"; fail "the first session's waiter still runs after the role moved"; }
kill -0 "$(cat "$T/w1")" 2>/dev/null && fail "the first session's watcher still ran when the claim returned"
wait_until '! kill -0 "$cp" 2>/dev/null'
kill -0 "$cp" 2>/dev/null && fail "something the first session's waiter started still runs after the role moved"
[ ! -s "$T/wout" ] || fail "the first session's waiter woke its session when the role moved: $(cat "$T/wout")"
kill -0 "$(cat "$T/w1")" 2>/dev/null && fail "the first session's watcher still runs after the role moved"
rm -f "$T/w1"; out=$(sess s1 | CONVEYOR_FOREMAN_WATCHERS="echo \$\$ > $T/w1" bash "$SRC/waiter.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/w1" ] || fail "the first session's waiter started watchers at its next stop (exit $rc): $out"
out=$(sess s2 | CONVEYOR_FOREMAN_WATCHERS=". $SRC/lib.sh && echo 'Alert: moved' | pending_put" bash "$SRC/waiter.sh" 2>&1 >/dev/null); rc=$?
[ "$rc" = 2 ] && [ "$out" = 'Alert: moved' ] || fail "the new Foreman's waiter did not run its watchers (exit $rc): $out"
unheld
out=$(sess s1 resume | bash "$SRC/foreman.sh" start)
# Plain stdout at SessionStart reaches only Claude: the owner sees the line only as the systemMessage.
[ "$(wc -l <<<"$out")" = 1 ] && jq -e '.systemMessage | contains("no longer the Foreman")' <<<"$out" >/dev/null \
  || fail "the former Foreman's owner was not shown one line at its start: $out"
out=$(sess s1 resume | bash "$SRC/foreman.sh" start); [ -z "$out" ] || fail "the former Foreman was told twice: $out"
}

t_session_fork() {
CASE=session-fork
ada
bash "$SRC/foreman.sh" claim s2 > /dev/null || fail "the claim for s2 failed"
# A fork (--fork-session: source fork, a new id) keeps the role when its transcript is the Foreman's.
jq -cn '{type: "user", sessionId: "s3", forkedFrom: {sessionId: "s2", messageUuid: "u1"}, message: {content: "watch"}}' > "$T/fork.jsonl"
out=$(sess s3 fork "$T/fork.jsonl" | bash "$SRC/foreman.sh" start | ctx)
[ "$(cut -d' ' -f1 "$FD/session")" = s3 ] && grep -qF 'Foreman mode: you are Ada' <<<"$out" || fail "a fork of the Foreman lost the role: $(cat "$FD/session") $out"
jq -cn '{type: "user", sessionId: "s4", message: {content: "watch"}}' > "$T/other.jsonl"
jq -cn '{type: "user", sessionId: "s5", forkedFrom: {sessionId: "s3", messageUuid: "u2"}, message: {content: "watch"}}' > "$T/fork2.jsonl"
sess s4 resume "$T/other.jsonl" | bash "$SRC/foreman.sh" start > /dev/null
[ "$(cut -d' ' -f1 "$FD/session")" = s3 ] || fail "resuming another session took the role"
# A fork that lost the role gets it back only by a claim: resuming it, its transcript still copied from the claimant,
# tells it the role moved, or two sessions would each take the role from the other.
bash "$SRC/foreman.sh" claim s2 > /dev/null || fail "the claim back to s2 failed"
out=$(sess s3 resume "$T/fork.jsonl" | bash "$SRC/foreman.sh" start)
[ "$(cut -d' ' -f1 "$FD/session")" = s2 ] && jq -e '.systemMessage | contains("no longer the Foreman")' <<<"$out" >/dev/null \
  || fail "a displaced fork took the role back by a resume: $(cat "$FD/session") $out"
out=$(sess s3 resume "$T/fork.jsonl" | bash "$SRC/foreman.sh" start)
[ "$(cut -d' ' -f1 "$FD/session")" = s2 ] && [ -z "$out" ] || fail "a displaced fork, once told, took the role back by a resume: $(cat "$FD/session") $out"
bash "$SRC/foreman.sh" claim s3 > /dev/null || fail "the claim back to s3 failed"
# A resume that waits on the claim lock while off runs reads the mark only once it holds the lock: it never undoes off.
exec 8>>"$FD/claim.lock"; flock 8
sess s5 fork "$T/fork2.jsonl" | LOCKAT=$FD/claim.lock LOCKED=$T/rp.at PYTHONPATH=$SRC/.. pylockat start > /dev/null & rp=$!
wait_until '[ -e "$T/rp.at" ] || ! kill -0 "$rp" 2>/dev/null' # it waits at the claim lock (pylockat), or has ended
# Bug: a start that ended at the busy lock (with no wait, or an error) passed, as the case cleared the mark itself.
[ -e "$T/rp.at" ] || { flock -u 8; exec 8>&-; wait "$rp"; fail "the fork's start ended ($?) without a wait at the held claim lock"; }
: > "$FD/session"; flock -u 8; exec 8>&-
wait "$rp" || fail "the fork's start that waited at the claim lock failed ($?)"
[ ! -s "$FD/session" ] || fail "a resume that waited on the lock undid off: $(cat "$FD/session")"
bash "$SRC/foreman.sh" claim s3 > /dev/null || fail "the claim back to s3 after the resume failed"
# off clears the mark, and the launcher's environment does not bring it back.
out=$(bash "$SRC/foreman.sh" off) && [ ! -s "$FD/session" ] || fail "off did not clear the mark: $out"
big
out=$(sess s3 | bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "the Foreman's hooks ran after off: $out"
out=$(sess s3 | CONVEYOR_FOREMAN=1 bash "$SRC/stop.sh" state); [ -z "$out" ] || fail "the launcher's environment overrode off: $out"
# Nor does the launcher's session start again by /clear or a compaction: only a fresh launch marks it.
for src in clear compact resume; do
  sess s3 "$src" | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" start > /dev/null
  [ ! -s "$FD/session" ] || fail "the launcher's session took the role back on a $src start after off: $(cat "$FD/session")"
done
# The launcher marks its own session at its start.
echo small > "$FD/state.md"
out=$(sess s5 startup | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" start | ctx)
[ "$(cut -d' ' -f1 "$FD/session")" = s5 ] && grep -qF 'Foreman mode: you are Ada' <<<"$out" || fail "the launcher did not mark its session: $(cat "$FD/session")"
# One Foreman per group: a claim in the checkout of another project of the group (its own state folder) moves the
# group's mark, kept in the first-named project's folder.
out=$(cd "$T/beta" && env -u CONVEYOR_FOREMAN_DIR -u CONVEYOR_MAIN bash "$SRC/foreman.sh" claim s6) || fail "the claim in beta failed: $out"
[ "$(cut -d' ' -f1 "$FD/session")" = s6 ] || fail "a claim in another checkout of the group did not move the group's mark: $(cat "$FD/session")"
[ ! -e "$T/beta/conveyor/state/foreman/session" ] || fail "a claim in beta kept a mark of its own outside the group's folder"
out=$(sess s5 | CONVEYOR_FOREMAN_WATCHERS="echo \$\$ > $T/w5" bash "$SRC/waiter.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/w5" ] || fail "a Foreman in another checkout still started its watchers (exit $rc): $out"
}

# Every case side by side (cases_side, at most 8 at a time), each in a subshell on its own fixture; each one's output
# is shown once all have ended, and the test passes only when each case ran to its end.
cases=(state_stop state_stop_done state_stop_done_end state_stop_cap state_stop_over state_stop_over_group state_stop_over_host reply_stop filing ask_pin ask_self session session_fork)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for one_case in $SEL; do case " ${cases[*]} " in *" $one_case "*) ;; *) echo "unknown case $one_case" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
# side_<case>: the case on its own fixture, its output in $B/<case>.out, and $B/<case>.passed once it ran to its end.
# Each name is one of the cases above, checked, so the eval runs no text from outside. Each case runs under umask 0002
# whatever the host's, so t_filing always runs the input of the fixture bug (fixture: a group-writable $T).
for one_case in "${cases[@]}"; do
  eval "side_$one_case() { (umask 0002; CASE=${one_case//_/-}; fixture $one_case; t_$one_case; : > \"\$B/$one_case.passed\") > \"\$B/$one_case.out\" 2>&1; }"
done
cases_side side_ "${cases[@]}"
bad=0
for one_case in "${cases[@]}"; do
  cat "$B/$one_case.out" >&2
  # A passing case prints `ok <case>`, named as its FAIL line names it: the main-red proof reads a case's pass from that line.
  if [ -e "$B/$one_case.passed" ]; then echo "ok ${one_case//_/-}"; else bad=1; [ -s "$B/$one_case.out" ] || echo "FAIL [${one_case//_/-}]: ended with no word" >&2; fi
done
[ "$bad" = 0 ] || exit 1
echo ok
