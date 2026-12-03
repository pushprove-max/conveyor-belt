#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) of a snapshot read that works and gives a note on its stderr. Apart
# from status.test.sh, which is at its 600 lines, with the same fixture as status-relskip.test.sh.
# Bug caught: the note a snapshot gives once (a set-aside record whose card's lines moved: qsay(), lib/views.sh, which
# marks it said) went to a temporary file the status deleted unread, and no later read, `conveyor.sh check` too, said it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [status-note]: $*" >&2; exit 1; }
M=$T/alpha
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-12-01T04:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && jq -n '{belt: [], queue: {next: [], waiting: []}, open: {held: []}, suites: [],
    health: {time: "2026-12-01T04:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null}}' > "$T/snap" \
  || fail "the fixture was not made"
N='conveyor: a set-aside record of card c9 passes the record check now, but it stays in q.jsonl'
# stub: not a claude, codex, opencode or gh stub: CONVEYOR_FOREMAN_ASK (foreman/lib.sh ask) is the seam for a Conveyor command.
export CONVEYOR_FOREMAN_ASK="cat $T/snap; echo '$N' >&2"
OUT=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>/dev/null) || fail "the status failed: $OUT"
grep -qxF "alpha: $N" <<<"$OUT" || fail "the status of a snapshot that read with the note '$N' on its stderr does not show it on its output: $OUT"
grep -q 'a new one failed' <<<"$OUT" && fail "the status of a snapshot that read says it failed: $OUT"
# A snapshot with a stuck card, which recheck() (common_wake.py) reads health again for, and that health read says the note
# (over ssh its stderr is a channel, so qsay() marks it said). Bug caught: recheck() sent health's stderr to /dev/null,
# so the status, the one later read that could, did not show the note.
jq '.health.stuck = [{card: "c5", issue: 5, step: "build", since: "2026-12-01T03:00:00Z"}]' "$T/snap" > "$T/snap5" \
  && jq '.health' "$T/snap5" > "$T/health5" || fail "the stuck fixture was not made"
export CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in snapshot) cat $T/snap5 ;; health) echo '$N' >&2; cat $T/health5 ;; *) exit 3 ;; esac"
OUT=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>/dev/null) || fail "the status failed: $OUT"
[ "$(grep -cxF "alpha: $N" <<<"$OUT")" = 1 ] || fail "the status of a snapshot with stuck card c5, whose health read gave the note '$N' on its stderr, does not show it once: $OUT"
# The same health read says the note, then hangs past the status's stop, as `foreman.sh ask alpha foreman status` over
# ssh is stopped at the ask's limit. Bug caught: the status printed the health read's notes only from its temporary
# file once the read ended, so a status stopped mid-read lost a note said once. The status's output is a FIFO read line
# by line until the note, while the health read still runs: a direct call of recheck() cannot show the status's order.
. "$SRC/../lib/portable.sh" # p_execsid
mkfifo "$T/out" && exec 4<> "$T/out" || fail "the status's output FIFO was not made"
hung="case \$CONVEYOR_CMD in snapshot) cat $T/snap5 ;; health) echo '$N' >&2; exec sleep 60 ;; *) exit 3 ;; esac" # sleep: the slow health read the stop comes in
mkdir -p "$T/tmp" || fail "no temporary folder for the status"
TMPDIR=$T/tmp CONVEYOR_FOREMAN_ASK=$hung CONVEYOR_MAIN=$M p_execsid bash "$SRC/watch-conveyor.sh" --status >&4 2>/dev/null & w=$!
OUT='' got=''
while IFS= read -r -t 30 -u 4 l; do OUT+=$l$'\n'; [ "$l" != "alpha: $N" ] || { got=1; break; }; done
kill -TERM -- "-$w" 2>/dev/null; wait "$w" 2>/dev/null; exec 4<&-
[ -n "$got" ] || fail "a status whose health read said the note '$N' and then hung did not print it before its stop; output: $OUT"
# Bug caught: the status's TERM handler ended it with os._exit, which runs no finally, so its error file stayed behind.
left=$(ls -A "$T/tmp") && [ -z "$left" ] || fail "a status stopped by TERM during its health read left in its TMPDIR: $left"
echo "ok [status-note]"
