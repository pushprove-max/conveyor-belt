#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The lint script for three bash traps (lint-traps.sh), each found before only by a model review at P1: a
# space-joined list given to `jq --argjson` as `"[${x# }]"` (invalid JSON for two or more items), a pipe reader that
# exits early under pipefail (the writer dies of SIGPIPE and the pipe fails), and `$BASHPID` inside `$(...)` (it names
# the subshell, which has exited); and five portability traps (raw realpath, sha256sum, GNU stat -c or date -d, a
# bashism in sh code, and a newline in an awk -v value), each found before only on a macOS host or under dash. Each bad line must be a finding the engine reads; its good form, and a bad line
# with `# lint-traps: <why>` above it, must not.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
n=0; bad=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
no() { n=$((n + 1)); bad=1; echo "not ok $n - $1"; }
# shellcheck source=/dev/null
. "$HERE/../conveyor/lib/lint.sh"
# check <name> <want: the finding's rule, or empty for none> <line>...: lint-traps.sh on <name>.sh, a file of the line
# $PRE (default `set -o pipefail`) and the lines, must exit 1 with the one finding <want> on the last line, as the
# engine reads it, or exit 0 with no output. With $FIX set, the finding's text must also name $FIX, the fix it gives.
check() {
  local name=$1 want=$2 rc=0 out found text; shift 2
  mkdir -p "$(dirname "$T/$name.sh")"; printf '%s\n' "${PRE-set -o pipefail}" "$@" > "$T/$name.sh"
  out=$(cd "$T" && bash "$HERE/lint-traps.sh" "$name.sh" 2>&1) || rc=$?
  if [ -z "$want" ]; then
    [ "$rc" = 0 ] && [ -z "$out" ] && ok "$name: no finding" || no "$name: lines $*: want no finding, got exit $rc: $out"
    return
  fi
  printf '%s\n' "$out" > "$T/$name.out"; printf '%s.sh\0' "$name" > "$T/$name.paths"
  found=$(lintfindings "$T/$name.out" "$T/$name.paths" | jq -sc 'map([.line, .code])')
  text=$(lintfindings "$T/$name.out" "$T/$name.paths" | jq -r '.text')
  [ "$rc" = 1 ] && [ "$found" = "[[$(($# + 1)),\"$want:\"]]" ] && [[ "$text" == *"${FIX-}"* ]] \
    && ok "$name: a $want finding${FIX:+ that names $FIX}" \
    || no "$name: lines $*: want one $want finding on line $(($# + 1))${FIX:+ that names $FIX}, got exit $rc, engine read $found: $out"
}

# Bug T1: a space-joined list made into a JSON array passed the lint (two items give `[a b]`, which jq refuses).
# lint-traps: the bad line is the fixture's text, never run
check argjson-bad argjson-list 'jq -n --argjson ch "[${ch# }]" "\$ch"'
check argjson-good '' "jq -n --argjson ch \"\$(jq -cn '\$ARGS.positional' --args a b)\" '\$ch'"
# Bug: a list joined with commas, which is JSON, was a finding.
check argjson-comma '' 'jq -n --argjson ch "[${ch#,}]" --argjson t "[$t1,$t2]" "\$ch + \$t"'
# Bug T2: a reader that exits early on a pipe passed the lint (git show dies of SIGPIPE, and pipefail fails the pipe).
check pipe-bad pipefail-exit "git show \"\$r\" | awk 'NR == 2 { print; exit }'"
check pipe-good '' "awk 'NR == 2 { print }' <(git show \"\$r\")"
# Bug: an exit in awk's END block, which runs after awk has read all, was a finding.
check pipe-end '' "git show \"\$r\" | awk 'NR == 2 { f = 1 } END { exit !f }'"
# Bug: a file that does not set pipefail, where the pipe's status is the reader's, was a finding; a file the engine
# sources (conveyor/lib/), which runs under conveyor.sh's pipefail, must still be one.
PRE='set -u' check pipe-nopipefail '' "git show \"\$r\" | awk 'NR == 2 { print; exit }'"
PRE='set -u' check conveyor/lib/pipe-sourced pipefail-exit "git show \"\$r\" | awk 'NR == 2 { print; exit }'"
# Bug T3: BASHPID inside $(...) passed the lint (it is the PID of the subshell, gone once the value is used).
check bashpid-bad bashpid-subshell 'me=$(f "$BASHPID")'
check bashpid-good '' 'p=$BASHPID; me=$(f "$p")'
# Bug (v1.29.1): a line a time added to a variable reached awk in a -v value, which the awk of macOS refuses (awk:
# newline in string), and the lint passed it; the finding must name the ENVIRON fix.
FIX='ENVIRON[' check awkv-var awk-v-newline 'f() {' "  local r='' l" "  for l in a b; do r+=\$l\$'\\n'; done" \
  "  LC_ALL=C awk -v r=\"\$r\" 'BEGIN { print r }'"
# Bug: a line added from a $( ) with spaces in it (kc+=$(awk ... <<<"$c")$'\n', lib/testlines.sh) was not marked.
check awkv-brace awk-v-newline "r+=\$(printf '%s' \"\$a\")\$'\\n'" "awk -v n=1 -v r=\"\${r}\" 'BEGIN { print r }'"
# Bug: a value of many lines from a command (keep=\$(git diff ...), .conveyor/test-changed.sh) reached awk in a -v
# value the program splits on "\n", and the lint passed it.
check awkv-split awk-v-newline "k=\$(git diff)" "awk -F: -v k=\"\$k\" 'BEGIN { n = split(k, a, \"\\n\") }'"
check awkv-ansi awk-v-newline "awk -v r=\$'a\\nb' 'BEGIN { print r }'"
# Bug (lib/testlist.sh changecases, lib/tuningdocs.sh tn_codextrust): a value of many lines given through a default
# (${x:-}) or a $( ), or joined after a quote with $'\n', passed the lint: only a bare "$x" or "${x}" was read.
check awkv-default awk-v-newline "awk -v off=\"\${NOCASEOFF:-}\" 'BEGIN { n = split(off, a, \"\\n\") }'"
check awkv-cmdsub awk-v-newline "awk -v d=\"\$(printf '%s\\n' \"\$@\")\" 'BEGIN { n = split(d, a, \"\\n\") }'"
check awkv-join awk-v-newline "awk -v d=\"\$a\"\$'\\n'\"\$b\" 'BEGIN { print d }'"
check awkv-mldefault awk-v-newline "r+=\$l\$'\\n'" "awk -v r=\"\${r:-none}\" 'BEGIN { print r }'"
# lint-traps: the bad line is the fixture's text, never run
check awkv-open awk-v-newline 'x=$(awk -v r="a'
# Bug: the ENVIRON form, a value with its newlines changed, a variable of one line, a name another function filled
# with lines, and -v of a command other than awk must not be findings.
# An unquoted $r is split into words at the newline by bash, so awk gets no newline; a split on "\n" of a name of
# another awk call, or not given a quoted expansion, is no finding either.
check awkv-good '' "r=\"\$a\"\$'\\n'" "R=\$r awk 'BEGIN { print ENVIRON[\"R\"] }'" "awk -v r=\$r 1 x" \
  "awk -v k=\"\$k\" 1 x" "awk -v m=1 'BEGIN { split(k, a, \"\\n\") }'" "awk -v k=1 'BEGIN { split(k, a, \"\\n\") }'" \
  "awk -v r=\"\${r//\$'\\n'/ }\" 'BEGIN { print r }'" "grep -v r=\"\$r\" f" 'n=1; awk -v n="$n" -v f="$f" 1 x' \
  "g() { local r; r=\$(cat f); awk -v r=\"\$r\" 1 x; }"
check awkv-optout '' "r=\"\$a\"\$'\\n'" '# lint-traps: the awk is GNU awk in the container' "awk -v r=\"\$r\" 1 x"
# Bug: a line the author kept on purpose, with its why above it, was a finding.
check optout '' '# lint-traps: the list holds one number, so it is JSON' 'jq -n --argjson ch "[${ch# }]" "\$ch"'
# Bug: a marker followed only by a form feed or a vertical tab, which is no why, hid the finding.
check optout-formfeed argjson-list $'# lint-traps:\f' 'jq -n --argjson ch "[${ch# }]" "\$ch"'
check optout-vtab argjson-list $'# lint-traps: \v' 'jq -n --argjson ch "[${ch# }]" "\$ch"'

# Bug: a raw GNU-only call passed the lint and failed only on a stock macOS host, where portable.sh's helper works.
check realpath-bad raw-realpath 'd=$(realpath "$1")'
# Bug: a call after a word that runs the next one, as `command`, passed the lint.
check realpath-command raw-realpath 'cd "$1" && d=$(command /usr/bin/realpath .)'
check realpath-good '' 'd=$(p_realpath "$1"); echo "no realpath here" # realpath in a comment'
check sha256-bad raw-sha256sum 'h=$(sha256sum < "$f" | cut -d" " -f1)'
check sha256-good '' 'h=$(p_sha256 < "$f")'
check conveyor/lib/stat-bad raw-gnu-stat-date 's=$(stat -c %Y "$f")'
check .claude/hooks/date-bad raw-gnu-stat-date 'e=$(date -u -d "$t" +%s)'
check conveyor/commands/stat-good '' 's=$(p_stat "$f"); e=$(p_date "$t" +%s); d=$(date -u +%s)'
# Bug: find -newermt (GNU only; portable.sh wraps it as p_newer) passed the lint, and the rule did not read
# conveyor/foreman/ or conveyor/tools/, so a stat -c or find -newermt there passed too. FIX: a finding that did not
# name p_newer, the wrapper to use in place of find -newermt, passed.
FIX=p_newer check conveyor/lib/newer-bad raw-gnu-stat-date '[ -n "$(find "$f" -newermt "@$t")" ] && echo new'
FIX=p_newer check conveyor/foreman/newer-bad raw-gnu-stat-date 'find "$f" -newermt "@$t" -print'
check conveyor/foreman/stat-bad raw-gnu-stat-date 's=$(stat -c %Y "$f")'
check conveyor/tools/date-bad raw-gnu-stat-date 'e=$(date -d "$t" +%s)'
check conveyor/foreman/newer-good '' 'p_newer "$f" 60 && find "$d" -newer "$f" -name x'
# Bug: the rule is for engine and hook code only; a stat -c outside those folders was a finding. .claude/scripts/
# stays out: dashboard.sh puts the Mac's GNU tools first on its PATH.
check .claude/scripts/newer-outside '' 'find "$f" -newermt "@$t"'
check scripts/stat-outside '' 's=$(stat -c %Y "$f")'
# Bug: a bashism in a /bin/sh file, or in an `sh -c` string, passed the lint; dash fails on it.
PRE='#!/bin/sh' check sh-dbracket sh-bashism 'if [[ -n "$x" ]]; then echo y; fi'
PRE='#!/bin/sh' check sh-epoch sh-bashism 'echo "$EPOCHSECONDS"'
PRE='#!/bin/sh' check sh-mapfile sh-bashism 'mapfile -t a < f'
PRE='#!/bin/sh' check sh-localA sh-bashism 'f() { local -A m; }'
check sh-c-realtime sh-bashism 'sh -c "t=\${EPOCHREALTIME}; echo \$t"'
check sh-c-multiline sh-bashism "sh -c '" 'x=1' "[[ -n \$x ]] && echo y'"
# Bug: POSIX code in a /bin/sh file (a [[:space:]] class is not `[[`) or a bash file's `[[`, was a finding.
PRE='#!/bin/sh' check sh-good '' "[ -n \"\$x\" ] && grep -q '[[:space:]]' f"
check bash-good '' 'if [[ -n "$x" ]]; then mapfile -t a < f; fi; bash -c "[[ -n \$EPOCHSECONDS ]]"'
# Bug: portable.sh, which holds the raw calls, and test files, were findings.
check conveyor/lib/portable '' 'p_realpath() { realpath -m -- "$1"; }' 'p_stat() { stat -c "%s %Y" "$@"; }' \
  'p_newer() { [ -n "$(find "$1" -newermt "@$2")" ]; }'
check conveyor/lib/x.test '' 'h=$(sha256sum < f); d=$(date -d "$t" +%s); find "$f" -newermt "@$t"'
# Bug: a line the author kept on purpose, with its why above it, was a finding for one of the new rules.
PRE='#!/bin/sh' check conveyor/lib/optout-new '' '# lint-traps: runs in a Linux container' 'd=$(realpath "$1")' \
  '# lint-traps: runs in a Linux container' 'h=$(sha256sum < f)' '# lint-traps: runs in a Linux container' \
  's=$(stat -c %Y f)' '# lint-traps: runs under bash in the container' '[[ -n "$x" ]]'

# Bug: a file that cannot be read looked like a pass.
# Bug (lib/testlines.sh rerunkeep): two -v values of many lines, which the program splits on "\n" on the lines after
# the awk call, passed the lint. The awk line splits neither, so a detector that reads only that line finds none; the
# one finding goes on the -v line, the second split adding none.
printf '%s\n' 'set -u' "awk -F'\t' -v R=\"\$rd\" -v K=\"\$kc\" 'BEGIN { n = 0" "  n = split(K, x, \"\\n\")" \
  "  m = split(R, y, \"\\n\") }' f" 'echo done' > "$T/awkv-lines.sh"
rc=0; out=$(cd "$T" && bash "$HERE/lint-traps.sh" awkv-lines.sh 2>&1) || rc=$?
[ "$rc" = 1 ] && [ "$(cut -d: -f1-3 <<<"$out")" = "awkv-lines.sh:2: awk-v-newline" ] \
  && ok "awkv-lines: one awk-v-newline finding on the -v line" || no "awkv-lines: want one finding on line 2, got exit $rc: $out"

rc=0; out=$(cd "$T" && bash "$HERE/lint-traps.sh" gone.sh 2>&1) || rc=$?
[ "$rc" = 2 ] && ok "a file that cannot be read exits 2" || no "gone.sh: exit $rc: $out"

# Bug it catches: one awk reads all the files, so a file could take the state of the file before it. leak-a.sh sets
# pipefail and fills x with a newline; leak-b.sh, after it, does neither, so its pipe and its -v "$x" are no findings;
# its realpath is one, on its own line 3, not the line count of both files.
# lint-traps: the lines are the fixture's text, never run
printf '%s\n' 'set -o pipefail' "x=\$'a\\nb'" > "$T/leak-a.sh"
# lint-traps: as above
printf '%s\n' "seq 3 | head -1" "awk -v v=\"\$x\" '{ print v }' f" 'p=$(realpath x)' > "$T/leak-b.sh"
rc=0; out=$(cd "$T" && bash "$HERE/lint-traps.sh" leak-a.sh leak-b.sh 2>&1) || rc=$?
[ "$rc" = 1 ] && [ "$(cut -d: -f1-3 <<<"$out")" = "leak-b.sh:3: raw-realpath" ] \
  && ok "two files in one call: the second takes none of the state of the first" \
  || no "leak-a.sh then leak-b.sh: want only leak-b.sh:3: raw-realpath, got exit $rc: $out"

echo "1..$n"; exit $bad
