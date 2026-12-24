#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Blanket staging could sweep unrelated edits into the Foreman's or Fast lane's commit.
set -eu
HOOK=$(cd "$(dirname "$0")/../../../conveyor/guards" && pwd)/git-safety.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME=$T XDG_CONFIG_HOME=$T/config CONVEYOR_FOREMAN_DIR=$T/foreman CONVEYOR_HOOK_FIRE_LOG=/dev/null
unset CONVEYOR_CARD
mkdir "$CONVEYOR_FOREMAN_DIR"
echo 'marked 123' > "$CONVEYOR_FOREMAN_DIR/session"
git init -q "$T/main"
git -C "$T/main" -c user.name=test -c user.email=test@example.com commit -qm base --allow-empty
git -C "$T/main" worktree add -qb fast-lane "$T/lane"
PASS=0
check() {
  local rc=0 out
  out=$(jq -cn --arg c "$2" --arg cwd "$cwd" --arg s "$sid" \
    '{cwd:$cwd,session_id:$s,tool_input:{command:$c}}' | bash "$HOOK" 2>&1 >/dev/null) || rc=$?
  local reason=${3-'git add -- <file1> <file2>'}
  if [[ $rc != "$1" || ($rc == 2 && $out != *"$reason"*) ]]; then
    echo "FAIL $sid in $cwd: $2 expected $1 ${3-}, got $rc $out"
    exit 1
  fi
  PASS=$((PASS+1))
}
scope() {
  local args
  # Abbreviated options can stage the same unrelated edits as their full names.
  for args in 'add -A' 'add --all' 'add .' 'add :/' 'add -u' 'stage -A' \
    'add --upd' 'add --al' 'stage --no-ignore-rem' \
    'commit -a -m "msg"' 'commit -am "msg"'; do
    check 2 "$1 $args"
  done
  # Explicit paths and prose about dangerous commands must still work.
  check 0 "$1 add -- path/a.sh path/b.sh"
  check 0 "$1 add -f -- path/a.sh"
  check 0 "$1 commit -m \"do not use git add -A or -am\""
}
sid=marked cwd=$T/main
scope git
check 2 'cd "$dir" && git add -A' 'cannot tell which folder'
# Clusters and quoted tree paths can hide the same sweep, even after a separator.
for args in 'stage --update' 'add --no-ignore-removal' 'add -fA' 'add -Au' 'add -- ./' \
  "stage -- ':(top)'" "add '*'" 'commit --all' 'commit -av' 'commit -sa'; do
  check 2 "true; git -c color.ui=false $args"
done
# Flag-like values and filenames are data. A later real flag still counts.
check 0 'git add -- -A'
check 0 'git add -- --upd'
for opt in -m -F -C -c --author; do check 0 "git commit $opt -a -- -a"; done
check 0 'git commit -mdata'
# An attached mode or signing key can contain a without requesting automatic staging.
check 0 'git commit -uall -m msg'
check 0 'git commit -S0xdeadbeef -m msg'
check 2 'git commit -S -a'
check 2 'git commit -m message -a'
check 2 'git commit --allow-empty-message -m "" -a'
check 0 $'cat <<EOF\ngit add -A\nEOF'
# A stale mark cannot restrict an unrelated session. Directory changes can still reach the lane.
sid=other
check 0 'git add -A'
scope "git -C $T/lane"
scope "cd $T/main/../lane && git"
# An unknown folder alone used to put ordinary sessions under the lane staging rule.
check 0 'git -C "$LANE" add . | cat'
check 0 'mkdir -p d && cd d && git init && git add -A'
check 0 'cd "$dir" && git add -A'
# PWD is known, but a push from an unknown folder or a possible lane stays blocked.
check 0 'git -C "$PWD" push'
check 2 'git -C "$dir" push' 'folder the hook cannot tell'
check 2 "cd $T/lane && git -C \"\$PWD\" push" 'never pushes'
cwd=$T/lane
scope git
check 2 'git -C "$dir" add -A' 'cannot tell which folder'
# A plain -C can exist only after the cd or clone, not under the original lane.
mkdir "$T/main/sub"
check 0 "cd $T/main && git -C sub push"
check 0 "cd $T/main && git -C sub add -A"
check 0 "git clone $T/main $T/new && git -C $T/new push"
# A card keeps its own staging rights even with a matching mark, only outside the lane.
export CONVEYOR_CARD=test
sid=marked cwd=$T/main
check 0 'git add -A'
check 0 'git commit -am msg'
check 2 "git -C $T/lane stage -u"
echo "$PASS passed, 0 failed"
