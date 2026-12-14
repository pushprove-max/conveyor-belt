#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -eu
bridge=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/codex-hook.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp"
mkdir "$tmp/.conveyor"
echo '{}' > "$tmp/.conveyor/project.json"
export CONVEYOR_FOREMAN_DIR=$tmp/state CONVEYOR_FOREMAN_SESSION_PID=$$

# Record both the claim and waiter dispatch without starting a background waiter.
bash() {
  echo "$2" >> "$tmp/calls"
  if [[ $2 == start ]]; then echo '{"systemMessage":"Foreman"}'; fi
}
ps() { echo "$process"; }
start() (
  process=$1
  # shellcheck source=hooks/codex-hook.sh
  . "$bridge" SessionStart <<<"{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"source\":\"${2:-startup}\"}"
)

# An exec job can inherit a terminal and still steal the interactive session.
for process in 'pts/1 /bin/codex exec review' '?? codex' 'pts/1 codex --non-interactive'; do
  [[ $(start "$process") == '{}' && ! -e $tmp/calls ]] || { echo "unexpected startup for $process"; exit 1; }
done
[[ $(start 'pts/1 codex' subagent) == '{}' && ! -e $tmp/calls ]] || { echo 'subagent claimed'; exit 1; }

# A top-level session must still get instructions and check the waiter.
start 'pts/1 codex' | jq -e '.hookSpecificOutput.additionalContext == "Foreman"'
[[ $(cat "$tmp/calls") == $'start\n--check' ]]
