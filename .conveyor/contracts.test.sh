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

# Copy contracts.sh and sibling helper modules into a temp repo tree.
copy_contracts_fixture() { # <dir>
  local d=$1 mod
  mkdir -p "$d/.conveyor/checks" || return 1
  cp "$HERE/checks/contracts.sh" "$d/.conveyor/checks/" || return 1
  for mod in "$HERE"/checks/contracts_*.py; do
    [ -f "$mod" ] || continue
    cp "$mod" "$d/.conveyor/checks/" || return 1
  done
}

# Copy contracts.sh (plus sibling helper modules when present) and a mutated dashboard_server_term_foreman.py
# into a temp repo tree, then assert contracts.sh rejects the added tool on the exact mutated line.
run_proof() { # <num> <name> <snippet> <tool>
  local num=$1 name=$2 snippet=$3 tool=$4
  local d="$T/case-$num" ln out rc want
  mkdir -p "$d/.claude/scripts" && copy_contracts_fixture "$d" || {
    bad=1; echo "not ok $num - $name"; echo "# could not create fixture"; return
  }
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

# Write a synthetic Python or shell records[].main local-fs mutation into a temp repo tree
# and assert contracts.sh rejects it with the exact expected diagnostic.
run_records_proof() { # <num> <name> <rel> <want> <body>
  local num=$1 name=$2 rel=$3 want=$4 body=$5
  local d="$T/case-$num" out rc
  copy_contracts_fixture "$d" && mkdir -p "$(dirname "$d/$rel")" || {
    bad=1; echo "not ok $num - $name"; echo "# could not create fixture"; return
  }
  printf '%s\n' "$body" > "$d/$rel" || {
    bad=1; echo "not ok $num - $name"; echo "# could not write mutated fixture"; return
  }
  out=$(bash "$d/.conveyor/checks/contracts.sh" 2>&1); rc=$?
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
# Bug it catches: an over-broad Python prefilter skipping files that reference records[].main.
run_records_proof 3 "python records[].main local-fs mutation fails on its line" \
  "conveyor/pylib/mutated_rec.py" \
  "conveyor/pylib/mutated_rec.py:5: direct records[].main local-fs check in mutated_records() (use local_checkout.py)" \
  'import os
def mutated_records(host):
    recs = host.get("records")
    for r in recs:
        if os.path.isdir(r["main"]):
            return r["main"]'
# Bug it catches: Python prefilter checking only 'records' and missing conveyor_host()-only files.
run_records_proof 4 "python conveyor_host() local-fs mutation without 'records' fails on its line" \
  "conveyor/pylib/mutated_host.py" \
  "conveyor/pylib/mutated_host.py:4: direct records[].main local-fs check in mutated_conveyor_host() (use local_checkout.py)" \
  'import os
def mutated_conveyor_host(repo):
    _, _, _, rec_map = conveyor_host()
    if os.path.isdir(rec_map[repo]):
        return rec_map[repo]'
# Bug it catches: an over-broad shell prefilter skipping files with jq '.records[].main'.
run_records_proof 5 "shell .records[].main local-fs mutation fails on its line" \
  "conveyor/lib/mutated_rec.sh" \
  "conveyor/lib/mutated_rec.sh:4: direct records[].main local-fs check in mutated_fn (use hostlocal.sh)" \
  'mutated_fn() {
  local m
  while IFS= read -r m; do
    [ -d "$m" ] && echo "$m"
  done < <(jq -r '\''.records[].main'\'' "$HOST")
}'
# Bug it catches: Python prefilter returning before ast.parse() and hiding syntax errors
# in files without 'records' or 'conveyor_host'.
run_records_proof 6 "python syntax error without 'records' or 'conveyor_host' still fails" \
  "conveyor/pylib/bad_syntax.py" \
  "conveyor/pylib/bad_syntax.py:1: syntax error:" \
  'def f(:'

exit "$bad"
