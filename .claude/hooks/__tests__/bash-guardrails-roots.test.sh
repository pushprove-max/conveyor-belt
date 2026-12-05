#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh takes its code folders from the checkout's own tracked top-level folders, not from one host
# project's folder names (issue #1804). The fixture checkout tracks only app/ and lib/, and ignores app/gen/; a
# fixed list of another project's folders (src, web, lambdas ...) gives each case below the wrong answer.
set -u
export CONVEYOR_REVIEWER=0

HOOK="$(cd "$(dirname "$0")/.." && pwd)/bash-guardrails.sh"
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
PASS=0 FAIL=0
BOX=$(mktemp -d) HUNT_HOME=$(mktemp -d) SID="guardrails-roots-$$"
trap 'rm -rf "$BOX" "${CARD_MCP:-}" "$HUNT_HOME" /tmp/claude-caller-hunt-$SID* /tmp/claude-serena-tracker-$SID*' EXIT
git -C "$BOX" init -q
CARD_MCP=$(git -C "$BOX" rev-parse --show-toplevel).mcp.json # a card's MCP config, beside its worktree
mkdir -p "$BOX/app/gen" "$BOX/lib" "$BOX/src"
printf 'gen/\n' > "$BOX/app/.gitignore"
: > "$BOX/app/x.ts"; : > "$BOX/lib/y.ts"; : > "$BOX/app/gen/z.ts"; : > "$BOX/src/w.ts"
ln -s gen/z.ts "$BOX/app/link.ts" # a tracked symlink into the ignored folder
git -C "$BOX" add app lib
git -C "$BOX" check-ignore -q app/gen/z.ts || { echo "FAIL fixture: app/gen/z.ts is not ignored"; exit 1; }
# The caller-hunt hint is given only where serena is configured.
printf '{"mcpServers":{"serena":{}}}\n' > "$HUNT_HOME/.claude.json"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL$(said) $1 (expected $2, got $3)"; fi }
payload() { jq -cn --arg cmd "$1" --arg sid "$SID-$2" '{session_id:$sid,tool_input:{command:$cmd}}' | said_tee; }
run_rc() { (cd "$BOX" && payload "$1" x | "$HOOK" >/dev/null 2>&1); echo $?; }
hunt() { # <session suffix> <command> [<card>]: prints hint, quiet, or rc=<n>; with <card>, a card's session
  local OUT RC
  OUT=$(cd "$BOX" && payload "$2" "$1" | env -u CLAUDE_CONFIG_DIR -u CONVEYOR_CARD ${3:+CONVEYOR_CARD=$3} HOME="$HUNT_HOME" "$HOOK" 2>/dev/null); RC=$?
  [ "$RC" = 0 ] || { echo "rc=$RC"; return; }
  jq -e '.hookSpecificOutput.additionalContext | contains("find_referencing_symbols")' <<<"$OUT" >/dev/null 2>&1 && echo hint || echo quiet
}

# D1. Catches: a Try line that names another project's folders, which do not exist here.
# A lone search is rewritten, not refused; one in a pipe is refused.
REFUSAL=$(cd "$BOX" && payload 'rg foo | head' x | "$HOOK" 2>&1 >/dev/null)
check "the Try line of an unbounded rg searches app lib only, for: rg foo | head" "rg -n -e 'foo' app lib" \
  "$(sed -n 's/^Try: //p' <<<"$REFUSAL")"
check "the Whole repo line names app lib only, for: rg foo | head" 1 \
  "$(grep -c 'name the roots: rg \.\.\. app lib$' <<<"$REFUSAL")"

# Catches: outside a checkout, a Try line with no folder in it (`rg -n -e 'foo' `), which searches the cwd again.
mkdir "$HUNT_HOME/nogit"
OUTSIDE=$(cd "$HUNT_HOME/nogit" && payload 'rg foo | head' x | "$HOOK" 2>&1 >/dev/null)
check "outside a checkout the refusal has no Try line and keeps the serena advice, for: rg foo | head" "0 1" \
  "$(grep -c '^Try:' <<<"$OUTSIDE") $(grep -c '^Whole repo: serena find_symbol.*filesystem walk\.$' <<<"$OUTSIDE")"

# D2. Catches: a write to a tracked folder's file let through because the folder is not on a fixed list, and a
# write to an ignored file (state, logs) refused.
check "a shell write to a tracked folder's file is blocked, for: sed -i s/a/b/ app/x.ts" 2 "$(run_rc 'sed -i s/a/b/ app/x.ts')"
check "a shell write to a new file in a tracked folder is blocked, for: echo x > lib/new.ts" 2 "$(run_rc 'echo x > lib/new.ts')"
check "a shell write to an ignored file in a tracked folder passes, for: sed -i s/a/b/ app/gen/z.ts" 0 \
  "$(run_rc 'sed -i s/a/b/ app/gen/z.ts')"
# Catches: a move onto a tracked symlink judged by the link's ignored target, so the tracked link is replaced.
check "a move onto a tracked symlink into an ignored folder is blocked, for: mv new.ts app/link.ts" 2 \
  "$(run_rc 'mv new.ts app/link.ts')"
check "a shell write under an untracked folder passes, for: sed -i s/a/b/ src/w.ts" 0 "$(run_rc 'sed -i s/a/b/ src/w.ts')"

# D3. Catches: a caller hunt under a tracked folder with no hint, because the folder is not on a fixed list.
check "a PascalCase hunt under lib/ is hinted, for: rg -n 'ForgeryDetector\\b' lib" hint "$(hunt a "rg -n 'ForgeryDetector\\b' lib")"
check "the same session is not hinted twice, for: rg -n 'ForgeryDetector\\b' lib" quiet "$(hunt a "rg -n 'ForgeryDetector\\b' lib")"
check "a hunt under an untracked folder is not hinted, for: rg -n 'ForgeryDetector\\b' src" quiet "$(hunt b "rg -n 'ForgeryDetector\\b' src")"

# Catches (F1 of #2940's review): a card's Claude session starts with --strict-mcp-config and gets serena from
# <worktree>.mcp.json (conveyor/lib/serena.sh serenaargs()), not from the user's .claude.json. The hint read the
# user's file, so it went quiet where serena ran, and spoke where the card had none.
printf '{}\n' > "$HUNT_HOME/.claude.json"
printf '{"mcpServers":{"serena":{"command":"serena","args":[]}}}\n' > "$CARD_MCP"
check "a card session with serena only in <worktree>.mcp.json is hinted, for: rg -n 'ForgeryDetector\\b' lib" hint \
  "$(hunt c "rg -n 'ForgeryDetector\\b' lib" c1)"
printf '{"mcpServers":{"serena":{}}}\n' > "$HUNT_HOME/.claude.json"; rm -f "$CARD_MCP"
check "a card session with no <worktree>.mcp.json is not hinted though the user has serena, for: rg -n 'ForgeryDetector\\b' lib" quiet \
  "$(hunt d "rg -n 'ForgeryDetector\\b' lib" c1)"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
