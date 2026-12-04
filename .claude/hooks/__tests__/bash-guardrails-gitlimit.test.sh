#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh runs each of its git calls under its own time limit (issue #2734). A git call that hangs used the
# hook's whole 30 s limit, and Claude Code then blocked the command with no reason. Here a stub git on PATH hangs on
# one subcommand; the guard must end well inside 10 s, block the command, and name that git call.
set -u
export CONVEYOR_REVIEWER=0

HOOK="$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh"
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
PASS=0 FAIL=0
BOX=$(cd "$(mktemp -d)" && pwd -P) STUB=$(mktemp -d) # BOX resolved: git names the checkout by its real path
trap 'rm -rf "$BOX" "$STUB"' EXIT
REAL_GIT=$(command -v git)
git -C "$BOX" init -q
mkdir -p "$BOX/app"; : > "$BOX/app/x.ts"
git -C "$BOX" add app
# The stub runs the real git, except for the subcommand named in SLOW_GIT, which hangs for 60 s in a child process
# (not exec'd), as a hung git's own children do: the limit must end them too, or the hook waits on their output.
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = "${SLOW_GIT:-}" ] && { sleep 60; exit 0; }; done\nexec %q "$@"\n' \
  "$REAL_GIT" > "$STUB/git"
chmod +x "$STUB/git"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL$(said) $1 (expected $2, got $3)"; fi }
payload() { jq -cn --arg cmd "$1" '{session_id:"guardrails-gitlimit",tool_input:{command:$cmd}}' | said_tee; }
# A write to a file in a tracked folder makes the guard read the checkout's roots: git rev-parse, then git ls-files.
CMD='sed -i s/a/b/ app/x.ts'
hang() { # <subcommand>: prints "<rc> <whole seconds taken> <the BLOCKED line>"
  local out rc t0=$SECONDS
  out=$(cd "$BOX" && payload "$CMD" | SLOW_GIT=$1 PATH="$STUB:$PATH" "$HOOK" 2>&1 >/dev/null); rc=$?
  echo "$rc $((SECONDS - t0)) $(grep -m1 '^BLOCKED' <<<"$out")"
}
fast() { (( $1 < 10 )) && echo yes || echo "no ($1 s)"; }

# D1. Catches: a git rev-parse with no time limit, which holds the hook to its 30 s limit and blocks with no reason.
read -r RC SEC LINE < <(hang rev-parse)
check "a hung git rev-parse blocks the command, for: $CMD" 2 "$RC"
check "a hung git rev-parse ends the guard within 10 s, for: $CMD" yes "$(fast "$SEC")"
check "the reason names git rev-parse and the checkout, for: $CMD" \
  "BLOCKED: git rev-parse did not answer in 5 s in $BOX; run the command again, or look at git in that checkout" "$LINE"

# D2. Catches: a git ls-files with no time limit (it reads the whole checkout, slow on a large one or a busy machine).
read -r RC SEC LINE < <(hang ls-files)
check "a hung git ls-files blocks the command, for: $CMD" 2 "$RC"
check "a hung git ls-files ends the guard within 10 s, for: $CMD" yes "$(fast "$SEC")"
check "the reason names git ls-files and the checkout, for: $CMD" \
  "BLOCKED: git ls-files did not answer in 5 s in $BOX; run the command again, or look at git in that checkout" "$LINE"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
