#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# decision.sh digest (#3552): --no-picks omits the picker section and skips reading $RULINGS while preserving
# identical ledger output; default and --picks modes preserve picker output, ET date rollover, missing-ledger and
# error reporting. Bug caught: --no-picks still parsed $RULINGS into a temp file and discarded the result.
set -euo pipefail
# This file's own timeout is a GNU call: on macOS it runs Homebrew's, as Conveyor's do (portable.sh).
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$(dirname "$0")/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor

SOURCE=$(git rev-parse --show-toplevel)
DECIDE=$SOURCE/.claude/scripts/decision.sh
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/decision-digest-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
# The host file is XDG_CONFIG_HOME's when it is set, ahead of the test's HOME: an inherited one is the owner's real host.
unset XDG_CONFIG_HOME
fail() { echo "FAIL: $*" >&2; exit 1; }
MAIN=$T/main PPL=$T/decisions.jsonl RL=$T/rulings.jsonl
mkdir -p "$MAIN" "$T/userhome"
cat > "$PPL" <<'EOF'
{"id":"open-1","askedAt":"2026-01-01T15:00:00Z","question":"Ship v2?","proposedDefault":"yes","source":"test","answeredAt":null,"answer":null}
{"id":"roll-1","askedAt":"2026-01-02T03:00:00Z","question":"Keep cache?","proposedDefault":"yes","source":"test","answeredAt":"2026-01-02T03:30:00Z","answer":"yes"}
{"id":"corr-1","askedAt":"2026-01-01T13:00:00Z","question":"Use dark theme?","proposedDefault":"no","source":"test","answeredAt":"2026-01-01T14:00:00Z","answer":"yes","history":[{"who":"owner","at":"2026-01-01T16:00:00Z","answer":"no"}]}
{"id":"next-1","askedAt":"2026-01-02T05:10:00Z","question":"Next day ask?","proposedDefault":"no","source":"test","answeredAt":"2026-01-02T05:30:00Z","answer":"no"}
EOF
cat > "$RL" <<'EOF'
{"id":"r-pick-1","source":"ask","utc":"2026-01-02T03:45:00Z","question":"Pick cache size?","answer":"Large"}
{"id":"r-dup","source":"ask","utc":"2026-01-01T18:00:00Z","question":"ship v2","answer":"yes"}
{"id":"r-void","source":"ask","void":true,"utc":"2026-01-01T18:30:00Z","question":"Void pick?","answer":"no"}
{"id":"r-stand","source":"standing","utc":"2026-01-01T19:00:00Z","question":"Standing rule?","answer":"yes"}
{"id":"r-next","source":"ask","utc":"2026-01-02T05:45:00Z","question":"Next day pick?","answer":"Small"}
EOF
dec() {
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" CONVEYOR_MAIN="$MAIN" CONVEYOR_LEDGER="$PPL" CONVEYOR_RULING_LOG="$RL" \
    timeout "$(loadlimit 10)" bash "$DECIDE" "$@"
}
full=$(dec digest 2026-01-01) || fail "decision.sh digest 2026-01-01 exited non-zero"
nopicks=$(dec digest 2026-01-01 --no-picks) || fail "decision.sh digest 2026-01-01 --no-picks exited non-zero"
picks_only=$(dec digest 2026-01-01 --picks "$PPL") || fail "decision.sh digest 2026-01-01 --picks exited non-zero"
[ "$full" = "$nopicks"$'\n'"$picks_only" ] \
  || fail "digest --no-picks plus --picks did not match full digest output (full: $full)"
want_ledger=$'# The owner\'s decisions, 2026-01-01 (ET)\n## Open (1)\n- open-1, asked 2026-01-01 10:00 ET: Ship v2? (default: yes)\n## Answered 2026-01-01 (2)\n- 11:00 corr-1: Use dark theme? -> yes (corrected; earlier: no)\n- 22:30 roll-1: Keep cache? -> yes'
want_picks=$'## Other picker answers 2026-01-01 (1)\n- 22:45 r-pick-1: Pick cache size? -> Large'
[ "$nopicks" = "$want_ledger" ] || fail "digest --no-picks output mismatch: $nopicks"
[ "$picks_only" = "$want_picks" ] || fail "digest --picks output mismatch: $picks_only"
# Bug caught (#3552): --no-picks read $RULINGS even though the picker section is omitted; a FIFO with no writer blocks
# open(O_RDONLY) until timeout if $RULINGS is opened or read.
mkfifo "$T/rulings.fifo"
nopicks_fifo=$(RL="$T/rulings.fifo" dec digest 2026-01-01 --no-picks) \
  || fail "digest --no-picks attempted to read \$RULINGS (blocked on FIFO or exited non-zero)"
[ "$nopicks_fifo" = "$nopicks" ] || fail "digest --no-picks with FIFO \$RULINGS differed from normal --no-picks: $nopicks_fifo"
# ET date rollover: 2026-01-02T05:30Z/05:45Z fall on 2026-01-02 ET; 03:30Z/03:45Z stayed on 2026-01-01 ET.
day2=$(dec digest 2026-01-02) || fail "decision.sh digest 2026-01-02 exited non-zero"
day2_np=$(dec digest 2026-01-02 --no-picks) || fail "decision.sh digest 2026-01-02 --no-picks exited non-zero"
want_day2_ledger=$'# The owner\'s decisions, 2026-01-02 (ET)\n## Open (1)\n- open-1, asked 2026-01-01 10:00 ET: Ship v2? (default: yes)\n## Answered 2026-01-02 (1)\n- 00:30 next-1: Next day ask? -> no'
want_day2_picks=$'## Other picker answers 2026-01-02 (1)\n- 00:45 r-next: Next day pick? -> Small'
[ "$day2_np" = "$want_day2_ledger" ] || fail "digest 2026-01-02 --no-picks rollover mismatch: $day2_np"
[ "$day2" = "$want_day2_ledger"$'\n'"$want_day2_picks" ] || fail "digest 2026-01-02 rollover mismatch: $day2"
# Missing ruling log without --no-picks reports NOT READ; --no-picks still succeeds with ledger output only.
missing_rl=$T/no-such-rulings.jsonl
unreadable=$(RL="$missing_rl" dec digest 2026-01-01) || fail "digest with missing \$RULINGS exited non-zero"
[ "$unreadable" = "$want_ledger"$'\n'"## Other picker answers 2026-01-01 (not read)"$'\n'"- NOT READ: $missing_rl" ] \
  || fail "digest with missing \$RULINGS did not report NOT READ: $unreadable"
nopicks_missing=$(RL="$missing_rl" dec digest 2026-01-01 --no-picks) || fail "digest --no-picks with missing \$RULINGS exited non-zero"
[ "$nopicks_missing" = "$want_ledger" ] || fail "digest --no-picks with missing \$RULINGS mismatch: $nopicks_missing"
# Missing ledger, invalid date, bad usage and malformed ledger still report errors.
rc=0; err=$(PPL="$T/missing.jsonl" dec digest 2026-01-01 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "no ledger at $T/missing.jsonl" <<<"$err" || fail "missing ledger (default) gave rc=$rc err=$err"
rc=0; err=$(PPL="$T/missing.jsonl" dec digest 2026-01-01 --no-picks 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "no ledger at $T/missing.jsonl" <<<"$err" || fail "missing ledger (--no-picks) gave rc=$rc err=$err"
rc=0; err=$(dec digest 2026-02-30 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 2 ] && grep -qF "is not a date" <<<"$err" || fail "bad date (default) gave rc=$rc err=$err"
rc=0; err=$(dec digest 2026-01-01 --no-picks extra 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 2 ] && grep -qF "usage:" <<<"$err" || fail "extra arg after --no-picks gave rc=$rc err=$err"
printf '%s\nnot-json\n' "$(head -n 1 "$PPL")" > "$T/bad.jsonl"
rc=0; err=$(PPL="$T/bad.jsonl" dec digest 2026-01-01 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "malformed ledger (line 2)" <<<"$err" || fail "malformed ledger (default) gave rc=$rc err=$err"
rc=0; err=$(PPL="$T/bad.jsonl" dec digest 2026-01-01 --no-picks 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "malformed ledger (line 2)" <<<"$err" || fail "malformed ledger (--no-picks) gave rc=$rc err=$err"
# Bug caught (F2): failing to record an unread ruling log exited before rm "$pf" and leaked decision-digest.*.
DTMP=$T/digest-tmp
mkdir -p "$DTMP" "$T/failbin"
REAL_JQ=$(type -P jq)
REAL_UNAME=$(type -P uname)
# Report Linux for uname -s so decision.sh does not prepend /opt/homebrew ahead of $T/failbin/jq on macOS.
cat > "$T/failbin/uname" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -s ]; then echo Linux; exit 0; fi
exec "$REAL_UNAME" "\$@"
EOF
cat > "$T/failbin/jq" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -cn ] && [ "\${2:-}" = --arg ] && [ "\${3:-}" = log ]; then
  exit 1
fi
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$T/failbin/uname" "$T/failbin/jq"
TMPDIR="$DTMP" dec digest 2026-01-01 >/dev/null || fail "digest with TMPDIR failed"
[ -z "$(find "$DTMP" -maxdepth 1 -name 'decision-digest.*')" ] \
  || fail "successful digest left decision-digest.* in $DTMP"
TMPDIR="$DTMP" dec digest 2026-01-01 --no-picks >/dev/null || fail "digest --no-picks with TMPDIR failed"
[ -z "$(find "$DTMP" -maxdepth 1 -name 'decision-digest.*')" ] \
  || fail "digest --no-picks created decision-digest.* in $DTMP"
rc=0; err=$(TMPDIR="$DTMP" RL="$missing_rl" PATH="$T/failbin:$PATH" dec digest 2026-01-01 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "cannot record unread ruling log $missing_rl" <<<"$err" \
  || fail "failed unread-log record gave rc=$rc err=$err"
[ -z "$(find "$DTMP" -maxdepth 1 -name 'decision-digest.*')" ] \
  || fail "failed digest leaked decision-digest.* in $DTMP: $(find "$DTMP" -maxdepth 1 -name 'decision-digest.*')"
echo "ok: decision-digest"
