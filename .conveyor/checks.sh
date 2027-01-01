#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's checks (the pack's test.checkCommand, .conveyor/project.json): static checks that run no test file.
# The loop runs them at the start of the Test step. `bash .conveyor/checks.sh` runs them by
# hand in the checkout. Git compares against CONVEYOR_CHECKS_BASE (default HEAD): the tracked files it changes and the new files git
# does not ignore. Each check prints what it finds; the script exits 1 when one fails.
# - conveyor/unit/unit.sh: the unit cases of the changed engine files (none when the change touches none).
# - .conveyor/test-lint.sh: no test sleeps a set time and then checks, and no test pipes into a reader that ends early.
# - .conveyor/no-browser-tests.sh: no test starts a browser.
# - .conveyor/no-records-split.sh: no engine code splits a whole records file in jq.
# - conveyor/tools/fnclash.sh: no function name twice in the files the engine's test runner loads into one shell
#   (conveyor/tests/lib.sh, each case file, each helper), nor in the engine's lib/, commands/ and foreman/ files.
# - .conveyor/spdx.sh: the SPDX line in each source file the change adds or changes.
# - conveyor/tools/closure.sh: the release files and the helpers the Card Spine needs.
# - .conveyor/checks/{readme,readme-pages,claude-md,contracts}.sh: the pages and static contracts against the code.
# - `claude plugin validate`, when the change touches hooks/, types/ or .claude-plugin/ (below).
# A scanner that the base has and the change removes fails its check: a change cannot pass a check by deleting it.
set -u
cd "$(dirname "$0")/.." || exit 2
rc=0
BASE=${CONVEYOR_CHECKS_BASE:-HEAD}
if [[ -n ${CONVEYOR_CHECKS_BASE:-} ]]; then
  BASE=$(git rev-parse -q --verify --end-of-options "$BASE^{commit}") || {
    echo "checks.sh: CONVEYOR_CHECKS_BASE is not a valid commit: $CONVEYOR_CHECKS_BASE" >&2
    exit 1
  }
fi
# -z: a path git would quote (a name of other than ASCII letters) is read as the file it names.
mapfile -d '' -t changed < <({ git diff -z --name-only "$BASE"; git ls-files -z --others --exclude-standard; } | sort -zu)
# here <path>: 0 when present, 1 when absent from both trees, 2 when the change removes the scanner.
here() {
  [ ! -f "$1" ] || return 0
  git cat-file -e "$BASE:$1" 2>/dev/null || return 1
  echo "$1: the scanner of a check is at $BASE, but this change removes it, so the check cannot run"; return 2
}
declare -A active=()
buffers=()
cleanup() {
  local p scanners
  trap '' HUP INT TERM
  # jobs also sees a scanner interrupted between launch and recording $!.
  scanners=$(jobs -p)
  if [ -n "$scanners" ]; then
    # Follow children even across sessions. Give all trees the same TERM grace period.
    # Keep TESTACTS bound across sourced helpers when an older read tracer wraps source.
    local TESTACTS='' ST='' # trimtests.sh also builds its paths at load time.
    source conveyor/lib/testaction.sh
    for p in $scanners; do taend "$p" & done
  fi
  wait 2>/dev/null
  rm -rf "$tmp"
}
tmp=$(mktemp -d) || exit 1
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

reap() {
  local p st
  wait -n -p p "${!active[@]}" 2>/dev/null; st=$?
  # Before Bash 5.3 wait -n can miss jobs that have already exited.
  if [ -z "${p:-}" ]; then
    for p in "${!active[@]}"; do break; done
    wait "$p"; st=$?
  fi
  unset "active[$p]"
  [ "$st" = 0 ] || rc=1
}
submit() {
  local out=$tmp/${#buffers[@]}
  if [ "${#active[@]}" = 6 ]; then reap; fi
  buffers+=("$out")
  # One process group per scanner, including any commands it starts.
  set -m
  ( set +m; export TMPDIR="$tmp"; "$@" ) > "$out" 2>&1 </dev/null &
  active[$!]=1
  set +m
}
scan() {
  local s=$1; shift
  here "$s"; case $? in
    0) if [ "$1" = bash ]; then exec "$@"; else "$@"; fi ;;
    2) return 1 ;;
  esac
}
[ ${#changed[@]} = 0 ] || submit scan conveyor/unit/unit.sh bash conveyor/unit/unit.sh "${changed[@]}"
submit scan .conveyor/test-lint.sh bash .conveyor/test-lint.sh
submit scan .conveyor/no-browser-tests.sh bash .conveyor/no-browser-tests.sh
submit scan .conveyor/no-records-split.sh bash .conveyor/no-records-split.sh
fnclash() {
  local out tf=() r=0
  local f all=()
  mapfile -d '' -t all < <(git ls-files -z -co --exclude-standard conveyor/tests \
    | grep -zE '^conveyor/tests/(lib\.sh|[^/]+\.test\.sh|helpers/[^/]+\.sh)$')
  # A file the change deletes and has not staged as deleted is still in git's index: it loads into no shell.
  for f in "${all[@]}"; do [ ! -f "$f" ] || tf+=("$f"); done
  if [ ${#tf[@]} -gt 0 ] && ! out=$(bash conveyor/tools/fnclash.sh "${tf[@]}" 2>&1); then
    echo "a function name defined twice in the files the engine's test runner loads (conveyor/tools/fnclash.sh):"; echo "$out"; r=1
  fi
  if ! out=$(bash conveyor/tools/fnclash.sh --production conveyor 2>&1); then
    echo "a function name defined twice in the engine's lib/, commands/ and foreman/ files (conveyor/tools/fnclash.sh --production; a file that never shares a shell with the other marks its definition \`# fnclash: allow <name>: <why>\`):"
    echo "$out"; r=1
  fi
  return $r
}
submit scan conveyor/tools/fnclash.sh fnclash
spdx() {
  local ff=() f out
  for f in "${changed[@]}"; do [ ! -f "$f" ] || ff+=("$f"); done
  [ ${#ff[@]} -gt 0 ] && ! out=$(bash .conveyor/spdx.sh "${ff[@]}" 2>&1) || return 0
  echo "a source file this change adds or changes does not start with the SPDX-License-Identifier: Apache-2.0 line in its comment form (.conveyor/spdx.sh):"
  echo "$out"; return 1
}
submit scan .conveyor/spdx.sh spdx
submit scan .conveyor/checks/summary_rules.py python3 -S .conveyor/checks/summary_rules.py "$BASE"
submit scan conveyor/lib/pack.sh bash conveyor/lib/pack.sh check .conveyor/project.json
for f in readme readme-pages claude-md contracts; do submit scan ".conveyor/checks/$f.sh" bash ".conveyor/checks/$f.sh"; done
# Check both sides of a move. The release walk reads tracked files only.
mapfile -d '' -t moved < <(git diff -z --name-only --no-renames "$BASE")
for f in "${moved[@]}"; do
  case $f in
    conveyor/*|hooks/*|.claude/hooks/*|.claude/dashboard/*|.claude/scripts/*|.conveyor/project.json)
      submit scan conveyor/tools/closure.sh bash conveyor/tools/closure.sh --check-spine
      break ;;
  esac
done
# Claude Code's own check of the plugin: a change to the mod (hooks/), its types (types/) or its manifest
# (.claude-plugin/), on either side of a move, runs `claude plugin validate` on the checkout. An error fails, printed
# with its error lines; a warning does not, but for a type error the base copy of the plugin does not have (below). With
# no `claude`, the check fails, so a change to the mod never lands unchecked.
pv=
for f in "${changed[@]}" "${moved[@]}"; do
  case $f in hooks/*|types/*|.claude-plugin/*) pv=$f; break ;; esac
done
plugin() {
  local rc=0
  if ! command -v claude > /dev/null; then
    echo "claude plugin validate: could not run, claude is not installed: $pv changed and the plugin is not checked"; return 1
  fi
  if ! pvout=$(claude plugin validate . 2>&1) || grep -q '✘ Validation failed' <<<"$pvout"; then
    echo "claude plugin validate: the plugin fails Claude Code's check ($pv changed):"
    # Each `✘ Found <n> error(s)` block's lines, under the `Validating` line they are of, and the result line; when
    # there is none (the command failed some other way), its last lines.
    new=$(awk '/^Validating / { h = $0 } /^✘ Found [0-9]+ errors?:/ { print h; print; on = 1; s = 0; next }
      on && /^  / { print; s = 1; next } on && s && /^$/ { on = 0 } /^✘ Validation failed/ { print }' <<<"$pvout")
    if [ -n "$new" ]; then echo "$new"; else tail -n 20 <<<"$pvout"; fi
    rc=1
  fi
  # The type errors validate reports as warnings: validate also runs on the whole base tree (the mod imports files
  # outside hooks/ and types/), and a type error the change has that the base copy does not (or has more times) fails,
  # named with its file, line and text. Errors are matched by file, TS code and message, not line and column, so moved
  # lines are not new errors.
  pvhead=$tmp/head
  mkdir "$pvhead" || return 1
  if git archive "$BASE" | tar -x -C "$pvhead"; then
    pvmain=$(claude plugin validate "$pvhead" 2>&1)
    # tserrs <root> <root>: each `❯ line <l>, column <c>: error TS<n>: <text>` line as <file>\t<line>\t<TS<n>: text>,
    # the file relative to the root validate ran on (given as it is and as its physical path).
    tserrs() { awk -v a="$1/" -v b="$2/" '/^Validating / { f = $0; sub(/^Validating [^:]*: /, "", f)
        if (index(f, a) == 1) f = substr(f, length(a) + 1); else if (index(f, b) == 1) f = substr(f, length(b) + 1) }
      match($0, /^  ❯ line [0-9]+, column [0-9]+: error TS[0-9]+: /) { l = $0; sub(/^  ❯ line /, "", l); sub(/,.*/, "", l)
        t = $0; sub(/^  ❯ line [0-9]+, column [0-9]+: error /, "", t); print f "\t" l "\t" t }'; }
    new=$(awk -F'\t' -v base="$BASE" 'NR == FNR { m[$1 "\t" $3]++; next } { k = $1 "\t" $3; c[k]++; line[k] = line[k] $1 ":" $2 ": error " $3 "\n" }
        END { for (k in c) if (c[k] > m[k] + 0) { printf "%s", line[k]; if (m[k]) printf "  (%d of this error here, %d in %s'\''s copy)\n", c[k], m[k], base } }' \
      <(tserrs "$pvhead" "$(cd "$pvhead" && pwd -P)" <<<"$pvmain") <(tserrs "$PWD" "$(pwd -P)" <<<"$pvout"))
    [ -z "$new" ] || { echo "claude plugin validate: a type error this change adds, that $BASE's copy of the plugin does not have:"; echo "$new"; rc=1; }
  else
    echo "claude plugin validate: could not copy $BASE's plugin to compare its type errors ($pv changed)"; rc=1
  fi
  return "$rc"
}
[ -z "$pv" ] || submit plugin
while [ "${#active[@]}" -gt 0 ]; do reap; done
cat "${buffers[@]}" || rc=1
exit $rc
