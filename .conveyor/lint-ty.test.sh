#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This pack's ty lint command (.conveyor/project.json, lint; ty.toml), the type check of the engine's Python modules
# under conveyor/pylib, run by the engine's own gate (lintrun and lintcheck, conveyor/lib/lint.sh) on a card's change
# in a fixture repository that holds this checkout's ty.toml. Bugs it catches: a wrong return type in a pylib module,
# or in a module of a folder under it, lands unread, also when an ignore file names the module or it is under a folder
# ty excludes by default (dist/); a module that imports pylib as conveyor/unit/unit.sh runs it
# reads as an unresolved import, not its types; a run of ty warnings alone (exit 0 without ty.toml's error-on-warning)
# reads as an execution error, not a finding; a card that only deletes a pylib module that another one imports does
# not run ty; a card that changes no pylib file, only a Python file elsewhere, runs ty; a broken ty.toml reads as a
# pass; a change to
# ty.toml lands with no owner's yes; with no ty, the command is an execution error in place of `skipped: missing ty`.
# The cases that need ty are skipped when ty is not on PATH (`uv tool install ty` puts it there); the other cases
# always run.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d); trap 'git -C "$T/main" worktree prune 2>/dev/null; rm -rf "$T"' EXIT
n=0; bad=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
no() { n=$((n + 1)); bad=1; echo "not ok $n - $1"; }
R=$T/main
g() { git -C "$R" "$@"; }
# fn <file> <name> <return type> <returned value>: a module of one function, as main has it or a card changes it.
fn() { printf 'def %s() -> %s:\n    return %s\n' "$2" "$3" "$4" > "$1"; }

# Main: the test pack with this pack's ty command and lint policy, ty.toml, a pylib module m.py, one in a folder under
# pylib (sub/n.py) and tools/x.py outside pylib, each with a function of the right type, and tests/test_m.py, which
# imports m from pylib.
mkdir -p "$R/.conveyor" "$R/conveyor/pylib/sub" "$R/conveyor/pylib/tests" "$R/tools" "$T/cards" && g init -q -b main && g config user.email t@example.com \
  && g config user.name t || exit 1
jq --slurpfile p "$ROOT/.conveyor/project.json" '.lint = ($p[0].lint | .commands |= map(select(.run // "" | test("ty check"))))' \
  "$ROOT/conveyor/lib/test-pack.json" > "$R/.conveyor/project.json" || exit 1
[ "$(jq '.lint.commands | length' "$R/.conveyor/project.json")" = 1 ] || { echo "not ok - the pack has no one ty command"; exit 1; }
cp "$ROOT/ty.toml" "$R/" && : > "$R/conveyor/pylib/__init__.py" || exit 1
fn "$R/conveyor/pylib/m.py" f int 1 && fn "$R/conveyor/pylib/sub/n.py" g str "'a'" && fn "$R/tools/x.py" h int 1 || exit 1
printf 'from pylib import m\n\n\nx: int = m.f()\n' > "$R/conveyor/pylib/tests/test_m.py" || exit 1
g add -A && g commit -qm base || exit 1
base=$(g rev-parse HEAD)
# card <name>: a worktree of main for the card <name>, in $W.
card() { W=$T/cards/$1; g worktree add -q --detach "$W" || exit 1; }

# engine <commands>: <commands> in a shell of the engine as conveyor.sh lint loads it, main being $R; output in
# $T/out.
engine() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/cards
    . "$ROOT/conveyor/conveyor.sh" state-dir > /dev/null && . "$ROOT/conveyor/lib/slots.sh" && . "$ROOT/conveyor/lib/prompts.sh" \
      && . "$ROOT/conveyor/lib/push.sh" && . "$ROOT/conveyor/lib/lint.sh" || exit 9
    eval "$1" ) > "$T/out" 2>&1
}
# result: the ty command's lintcheck result and why, as `<result> <why>`.
result() { jq -r '"\(.result) \(.why // "")"' "$T/out" 2>/dev/null; }
# gate <card>: the gate's run (lintrun) on card <card>'s change, in $W; the findings it reports, as `<file>:<line>
# <code>` each, in $rep. A failure is reported when the gate does not end in findings (exit 1).
gate() {
  # shellcheck disable=SC2016 # expanded by the engine's shell
  engine 'lintrun "$W" '"$base $1"' "$T/run"; echo "exit $?"; cat "$T/run"'
  rep=$(sed 1d "$T/out" | jq -r '.reported[] | "\(.file):\(.line) \(.code)"' 2>/dev/null | paste -sd' ' -)
  head -1 "$T/out" | grep -qx 'exit 1' || no "the gate on $1 did not end in findings: $(cat "$T/out")"
}

# A card that changes only tools/x.py, outside pylib, to a wrong return type: ty is not called.
card c1 && fn "$W/tools/x.py" h int "'one'" && git -C "$W" add -A || exit 1
# shellcheck disable=SC2016 # expanded by the engine's shell
engine 'lintcheck "$W" '"$base"
[ "$(result)" = "no files " ] && ok "a card that changes no pylib file does not run ty" || no "a change outside pylib: $(cat "$T/out")"

# A card that makes m.py return a str and sub/n.py an int, against their return types, and adds tests/test_n.py, which
# imports g from pylib.sub.n and keeps its str as an int. It also names sub/n.py in a .gitignore and adds dist/d.py of
# a wrong return type: ty, left to find files itself, skips a file an ignore file names and one under its default
# excludes (dist/), so a card could hide a module from the check without the owner's yes.
card c2 && fn "$W/conveyor/pylib/m.py" f int "'one'" && fn "$W/conveyor/pylib/sub/n.py" g str 2 || exit 1
mkdir "$W/conveyor/pylib/dist" && fn "$W/conveyor/pylib/dist/d.py" d int "'one'" && echo n.py > "$W/conveyor/pylib/.gitignore" || exit 1
printf 'from pylib.sub.n import g\n\n\nx: int = g()\n' > "$W/conveyor/pylib/tests/test_n.py" && git -C "$W" add -A || exit 1
if command -v ty > /dev/null; then
  gate c2
  [[ " $rep " == *" conveyor/pylib/m.py:2 error[invalid-explicit-return] "* ]] \
    && ok "a wrong return type in a pylib module is ty's finding at the gate" || no "no invalid-explicit-return of m.py: $rep"
  [[ " $rep " == *" conveyor/pylib/sub/n.py:2 error[invalid-explicit-return] "* ]] \
    && ok "a wrong return type in a module of a folder under pylib, one a .gitignore names, is a finding" || no "no invalid-explicit-return of sub/n.py: $rep"
  [[ " $rep " == *" conveyor/pylib/dist/d.py:2 error[invalid-explicit-return] "* ]] \
    && ok "a wrong return type in a module under a folder ty excludes by default is a finding" \
    || no "no invalid-explicit-return of dist/d.py: $rep"
  [[ " $rep " == *" conveyor/pylib/tests/test_n.py:4 error[invalid-assignment] "* ]] \
    && ok "an import of pylib from conveyor/ is resolved and its types checked" || no "no invalid-assignment of test_n.py: $rep"

  # A card that only adds a redundant cast to m.py: a ty warning, and no error. ty ends such a run in exit 0 unless
  # ty.toml's error-on-warning is set, and the gate reads a run that ends in 0 with a finding as an execution error.
  card c4 || exit 1
  printf 'from typing import cast\n\n\ndef f() -> int:\n    return 1\n\n\ndef k(a: int) -> int:\n    return cast(int, a)\n' \
    > "$W/conveyor/pylib/m.py" && git -C "$W" add -A || exit 1
  gate c4
  [ "$rep" = "conveyor/pylib/m.py:9 warning[redundant-cast]" ] \
    && ok "a run of ty warnings alone is a finding, not an execution error" || no "the warning of m.py alone: $rep"

  # A card that only deletes m.py, which tests/test_m.py imports: ty runs, and the broken import is the card's.
  card c5 && git -C "$W" rm -q conveyor/pylib/m.py || exit 1
  gate c5
  [[ " $rep " == *" conveyor/pylib/tests/test_m.py:1 error["* ]] \
    && ok "a card that only deletes a pylib module runs ty on the modules left" || no "no finding of test_m.py: $rep"
else
  for c in "a wrong return type in pylib is a finding" "a wrong return type under pylib is a finding" \
    "an import of pylib from conveyor/ is checked" "a run of ty warnings alone is a finding" \
    "a card that only deletes a pylib module runs ty"; do
    n=$((n + 1)); echo "ok $n - # SKIP $c: ty is not on PATH"
  done
fi

# A card that breaks ty.toml: the change is lint policy, and ty's run on every pylib file is an execution error.
card c3 && echo 'this is = = not toml' > "$W/ty.toml" && git -C "$W" add -A || exit 1
# shellcheck disable=SC2016 # expanded by the engine's shell
engine 'lintpolicy "$W" '"$base"' "$(jq -c .lint "$CONVEYOR_MAIN/.conveyor/project.json")" | sed 1d'
[ "$(cat "$T/out")" = ty.toml ] && ok "a change to ty.toml is lint policy" || no "the policy of a ty.toml change: $(cat "$T/out")"
if command -v ty > /dev/null; then
  # shellcheck disable=SC2016 # expanded by the engine's shell
  engine 'lintcheck "$W" '"$base"
  [ "$(jq -r .result "$T/out" 2>/dev/null)" = error ] && ok "a broken ty.toml gives an execution error" || no "broken ty.toml: $(cat "$T/out")"
else
  n=$((n + 1)); echo "ok $n - # SKIP a broken ty.toml is an execution error: ty is not on PATH"
fi

# No ty: each PATH folder that holds one is replaced by a folder of links to its other programs; card c2's run.
p=''
IFS=: read -ra dirs <<<"$PATH"
for d in "${dirs[@]}"; do
  if [ -e "$d/ty" ]; then s=$T/path$n.${#p}; mkdir "$s" && ln -s "$d"/* "$s"/ && rm "$s/ty" || exit 1; d=$s; fi
  p+=${p:+:}$d
done
W=$T/cards/c2
# shellcheck disable=SC2016 # expanded by the engine's shell
PATH=$p engine 'lintcheck "$W" '"$base"
[ "$(result)" = "skipped ty" ] && ok "with ty absent, the command is skipped as missing ty" || no "no ty: $(cat "$T/out")"

# This checkout: the pack's ty command checks every pylib module on any pylib change, so one module's diagnostic
# (watch.py's import of dashboard_limit, its json.loads of a dict value) failed each run of the ty command, though the
# card gate's ratchet drops a diagnostic main already has. Bug it catches: a pylib module on main with a ty diagnostic.
if command -v ty > /dev/null; then
  cmd=$(jq -r '.lint.commands[0].run' "$R/.conveyor/project.json")
  if out=$(cd "$ROOT" && bash -c "$cmd" 2>&1); then ok "the pack's ty command passes on this checkout's pylib"
  else no "the pack's ty command on this checkout's pylib ($cmd): $out"; fi
else
  n=$((n + 1)); echo "ok $n - # SKIP the pack's ty command passes on this checkout: ty is not on PATH"
fi

echo "1..$n"; exit $bad
