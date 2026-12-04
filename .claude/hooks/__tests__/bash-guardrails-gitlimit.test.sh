#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh runs each of its git calls under its own time limit (issue #2734). A git call that hangs used the
# hook's whole 30 s limit, and Claude Code then blocked the command with no reason. Here a stub git on PATH hangs on
# one git call; the guard must end well inside 10 s, block the command, and name that git call. Each of the guard's
# git calls gets its own case, so a call that goes back to plain git fails its case.
set -u
export CONVEYOR_REVIEWER=0

HOOK="$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh"
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
PASS=0 FAIL=0
BOX=$(cd "$(mktemp -d)" && pwd -P) STUB=$(mktemp -d) # BOX resolved: git names the checkout by its real path
SID="guardrails-gitlimit-$$" # the caller-hunt hint notes its session under /tmp: removed at exit
trap 'rm -rf "$BOX" "$STUB" /tmp/claude-caller-hunt-$SID*' EXIT
# The hook logs each call it judges, and these cases block on purpose: the log and HOME go to this test's temp folder,
# so no run adds fake block rows to the operator's live hook log (or prunes the old ones next to it).
export HOME=$STUB/home CONVEYOR_HOOK_FIRE_LOG=$STUB/hook-fire-log.jsonl
mkdir -p "$HOME"
REAL_GIT=$(command -v git)
git -C "$BOX" init -q
mkdir -p "$BOX/app"; : > "$BOX/app/x.ts"
git -C "$BOX" add app
# The stub notes each call's words in $CALLS and runs the real git, except for the SLOW_NTH'th call (1st by default)
# that has the word SLOW_GIT, which hangs for 60 s in a child process (not exec'd), as a hung git's own children do:
# the limit must end them too, or the hook waits on their output.
{ echo '#!/usr/bin/env bash'; cat <<'EOF'; echo "exec $(printf %q "$REAL_GIT") \"\$@\""; } > "$STUB/git"
printf '%s\n' "$*" >> "$CALLS"
for a in "$@"; do
  [ "$a" = "${SLOW_GIT:-}" ] || continue
  [ "$(grep -cwF -- "$a" "$CALLS")" = "${SLOW_NTH:-1}" ] && { sleep 60; exit 0; }
  break
done
EOF
chmod +x "$STUB/git"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL$(said) $1 (expected $2, got $3)"; fi }
payload() { jq -cn --arg cmd "$1" --arg sid "$SID" '{session_id:$sid,tool_input:{command:$cmd}}'; }
# A write to a file in a tracked folder makes the guard read the checkout's roots (git rev-parse, then git ls-files),
# then ask git check-ignore whether the file is ignored.
WRITE='sed -i s/a/b/ app/x.ts'
# A search under a tracked folder for a name, from a checkout in scratch space: git rev-parse in search_bounded, then
# in root_like (the top, then the common dir), then the roots, then caller_hunt's own.
HUNT="rg 'fooBar(' app"
# A search of /tmp reads the checkout top in search_bounded first; a search with no path, in the rewrite.
TMPS='rg foo /tmp' BARE='rg foo'
# Untimed, nothing hung: the order of the hunt's git calls, for the hung call's place in it below.
(cd "$BOX" && payload "$HUNT" | CALLS=$STUB/trace PATH="$STUB:$PATH" "$HOOK" >/dev/null 2>&1)
mapfile -t RP < <(grep -wF rev-parse "$STUB/trace")
N_HUNT=${#RP[@]} N_ROOTLIKE=0
for i in "${!RP[@]}"; do [[ ${RP[i]} == *--git-common-dir ]] && N_ROOTLIKE=$i; done # the call before it, counted from 1
said_in "$(payload "$HUNT")"
check "caller_hunt's git call is the hunt's last, for: $HUNT" "rev-parse --show-toplevel" "$(tail -n1 "$STUB/trace")"
check "root_like reads the top just before the common dir, for: $HUNT" "rev-parse --show-toplevel" \
  "$( ((N_ROOTLIKE > 0)) && echo "${RP[N_ROOTLIKE-1]}")"

start() { # <case> <command> <word> [<nth>]: the hook on the command, in the background, with that git call hung
  ( local out rc t0=$SECONDS
    out=$(cd "$BOX" && payload "$2" | CALLS=$STUB/$1.calls SLOW_GIT=$3 SLOW_NTH=${4:-1} PATH="$STUB:$PATH" "$HOOK" 2>&1 >/dev/null); rc=$?
    echo "$rc $((SECONDS - t0)) $(grep -m1 '^BLOCKED' <<<"$out")" > "$STUB/$1.res" ) &
}
fast() { (( $1 < 10 )) && echo yes || echo "no ($1 s)"; }
hung() { # <case> <command> <git subcommand> <what>: the three checks of one case
  local RC SEC LINE
  read -r RC SEC LINE < "$STUB/$1.res"
  said_in "$(payload "$2")"
  check "a hung git $3 ($4) blocks the command, for: $2" 2 "$RC"
  check "a hung git $3 ($4) ends the guard within 10 s, for: $2" yes "$(fast "$SEC")"
  check "the reason names git $3 ($4) and the checkout, for: $2" \
    "BLOCKED: git $3 did not answer in 5 s in $BOX; run the command again, or look at git in that checkout" "$LINE"
}
# The cases run side by side: each waits out the guard's 5 s limit.
start roots-top "$WRITE" rev-parse
start roots-files "$WRITE" ls-files
start ignore "$WRITE" check-ignore
start bounded "$TMPS" rev-parse
start rootlike-top "$HUNT" rev-parse "$N_ROOTLIKE"
start rootlike-common "$HUNT" --git-common-dir
start hunt "$HUNT" rev-parse "$N_HUNT"
start rewrite "$BARE" rev-parse
wait

# D1. Catches: a git rev-parse with no time limit, which holds the hook to its 30 s limit and blocks with no reason.
hung roots-top "$WRITE" rev-parse "roots"
# D2. Catches: a git ls-files with no time limit (it reads the whole checkout, slow on a large one or a busy machine).
hung roots-files "$WRITE" ls-files "roots"
# Catches: src_form's git check-ignore with no time limit.
hung ignore "$WRITE" check-ignore "src_form"
# Catches: search_bounded's git rev-parse, for a path in scratch space, with no time limit.
hung bounded "$TMPS" rev-parse "search_bounded"
# Catches: root_like's git rev-parse of the checkout top, then of its common dir, with no time limit.
hung rootlike-top "$HUNT" rev-parse "root_like top"
hung rootlike-common "$HUNT" rev-parse "root_like common dir"
# Catches: caller_hunt's git rev-parse with no time limit.
hung hunt "$HUNT" rev-parse "caller_hunt"
# Catches: the unbounded-search rewrite's git rev-parse with no time limit.
hung rewrite "$BARE" rev-parse "search rewrite"

# Catches: a run that writes its block rows to the operator's live hook log under HOME (#2734's review): each one
# lands in this test's own log, and nothing in HOME.
said_in "$(payload "$WRITE")"
check "the 8 hung cases log their blocks in the test's own log" 8 \
  "$(jq -s '[.[] | select(.decision == "block")] | length' "$CONVEYOR_HOOK_FIRE_LOG" 2>/dev/null)"
check "no hook log is written under HOME" no "$([ -e "$HOME/.claude/hook-fire-log" ] && echo yes || echo no)"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
