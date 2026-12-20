#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Bug it catches: SSH_WRAPPER_BASELINE in .conveyor/checks/contracts.sh exempted the whole
# _term_expected_remote() cmd tuple instead of only its existing jq line, because first_tool_hit()
# stopped at the first tool and attributed the hit to the tuple's start line (191).
# Each case prints one name whether it passes or fails, with its detail on a `#` line after a failure:
# bugpassed() (conveyor/lib/bugcase.sh) credits a case's pass only under the name it failed with.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$HERE/.." && pwd -P)
SRC="$ROOT/.claude/scripts/dashboard_server_term_foreman.py"
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
bad=0

# Copy contracts.sh (plus sibling helper modules when present) and a mutated dashboard_server_term_foreman.py
# into a temp repo tree, then assert contracts.sh rejects the added tool on the exact mutated line.
run_proof() { # <num> <name> <snippet> <tool>
  local num=$1 name=$2 snippet=$3 tool=$4
  local d="$T/case-$num" mod ln out rc want
  mkdir -p "$d/.conveyor/checks" "$d/.claude/scripts" || {
    bad=1; echo "not ok $num - $name"; echo "# could not create fixture dirs"; return
  }
  cp "$HERE/checks/contracts.sh" "$d/.conveyor/checks/" || {
    bad=1; echo "not ok $num - $name"; echo "# could not copy contracts.sh"; return
  }
  for mod in "$HERE"/checks/contracts_*.py; do
    [ -f "$mod" ] || continue
    cp "$mod" "$d/.conveyor/checks/" || {
      bad=1; echo "not ok $num - $name"; echo "# could not copy $mod"; return
    }
  done
  ln=$(awk '
    /^def _term_expected_remote\(/ { inside=1 }
    inside && /git remote get-url -- "\$\{r:-origin\}"/ { print NR; exit }
  ' "$SRC")
  if [ -z "$ln" ]; then
    bad=1; echo "not ok $num - $name"
    echo "# could not locate git remote get-url line in _term_expected_remote()"
    return
  fi
  awk -v ln="$ln" -v add="$snippet" '
    NR == ln { print $0 " " add; next }
    { print }
  ' "$SRC" > "$d/.claude/scripts/dashboard_server_term_foreman.py" || {
    bad=1; echo "not ok $num - $name"; echo "# could not write mutated fixture"; return
  }
  out=$(bash "$d/.conveyor/checks/contracts.sh" 2>&1); rc=$?
  want=".claude/scripts/dashboard_server_term_foreman.py:$ln: SSH wrapper _term_expected_remote() invokes \"$tool\""
  if [ "$rc" = 1 ] && [[ $out == *"$want"* ]]; then
    echo "ok $num - $name"
  else
    bad=1
    echo "not ok $num - $name"
    echo "# expected rc=1 containing '$want', got rc=$rc: $out"
  fi
}

run_proof 1 "gh appended to _term_expected_remote cmd tuple fails on its line" "'; gh issue view 1; '" "gh"
run_proof 2 "second jq appended to _term_expected_remote cmd tuple fails on its line" "'; jq -r .x f; '" "jq"

exit "$bad"
