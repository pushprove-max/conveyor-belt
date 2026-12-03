#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The coverage map (issue 527): for each function of the shell files below, the test cases that ran it, so that
# .conveyor/test-changed.sh runs those cases on a change to the function (covof), also when the function changed since
# it was traced. Run from the checkout's root,
# `bash .conveyor/coverage.sh`: by hand, or by each release after its whole suite passed, which commits the map (the
# pack's coverageMap; conveyor/lib/relcov.sh); never on a card's test step: it runs every case once, traced (with
# --since, below, only those a change can affect), and writes .conveyor/coverage.jsonl whole, to commit.
# The traced files: the engine's shell files (each .sh file of .conveyor/engine-areas.json), the Board's collector
# (.claude/scripts/dashboard.sh) and the hooks' (.claude/hooks/, its lib/ too), each one test-changed.sh --funcs can
# read (FUNCS).
# The units, run half the machine's cores at once (portable.sh p_ncpu, at least 1; COVERAGE_JOBS sets the number): each case of the engine's runner (conveyor/conveyor.test.sh, CONVEYOR_SHELL_TEST_CASE=<case>);
# each part of a test file under .claude/scripts/__tests__ or .claude/hooks/__tests__ that CONVEYOR_SHELL_TEST_CASE
# runs by parts (test-changed.sh --parts: `) & started <part>` lines, as dashboard.test.sh; a `CASES=" ... "` line, as
# the hooks' case_on files); each check of one that selects its checks by their text (bash-guardrails.test.sh: checks,
# below); each other test file there (shell, node, python) whole.
# The trace: each bash a unit starts reads BASH_ENV, which turns xtrace on into the unit's own log, on a descriptor of
# its own (BASH_XTRACEFD), each line headed by the file and the function it runs (PS4). A bash started with an emptied
# environment (env -i) loses BASH_ENV, so each unit's PATH starts with a folder of its own whose `bash` sets the trace
# again and runs this bash; on macOS this bash's p_tools (below) has put Homebrew's folders on PATH already, so the
# p_tools or p_path a test calls (conveyor/tests/lib.sh) leaves that folder ahead of Homebrew's bash (issue 1723: a
# case that ran a function only under env -i was missing from the map, and a change to that function did not run it).
# A bash started with an emptied environment other than as `bash` on the
# unit's PATH (by its full path, or with no PATH), or given a BASH_ENV of the test's own, is not traced, nor are the
# functions it runs.
# A function a log names belongs to the traced file whose path ends most like the one bash read it from (a case runs a
# copy of the engine from a scratch folder), or to each that defines it when bash names no file (an exported
# function, or one the text of a `bash -c` defined: bash 5.3 names the $0 of that bash, read as no file) or names a
# file that holds no definition of it (a case that loads the function's body with eval: bash
# names the case file; in the engine runner's keeper, which gives each case its functions through a descriptor, bash
# names /dev/fd/<n>, read as the case's own file), and only to a file that defines it.
# The map is one fact a line, sorted (issue 1593: one row a function, each test file and unit named once by its
# number, about a twentieth of the size of a row for each function and unit). Its numbers are this map's own, so two
# maps do not merge by union; it is written whole, and --since (below) keeps the numbers of the map it starts from.
#   {"traced": <UTC time>, "sha": <HEAD at the trace>}   no "sha" when HEAD could not be read
#   {"testfile": <n>, "path": <test file>}   each test file that ran a traced function, numbered from 1
#   {"unit": <n>, "testfile": <n>, "case": <case or part>}   each unit that ran one, numbered from 1; no "case" for a
#                                                            test file run whole
#   {"file": <file>, "fn": <function>, "sum": <sum>, "units": [<n>, ...]}   each function of each traced file, as it
#                                                                           was traced (sumsof), and the units that ran it
#   {"file": <file>, "fn": <function>, "line": <n>, "units": [<n>, ...]}   issue 1830: of each function more than
#        LINEUNITS (50) units ran, each of its lines (as the file was at "sha") and the units that ran it, so a change
#        to one line of a function most cases run (testrun.sh tests()) runs only the cases that ran that line (covof).
#        A unit that ran the function from a text other than a traced file (its body from `declare -f`, eval or the
#        environment: bash's lines are that text's, not the file's) is in each of the function's line rows, as any of
#        its lines it may have run. Bug: fileeach() run from the script filecmd() makes gave rows past the end of
#        fileeach.sh, and a change to one of its lines skipped the units that ran it so.
#        The map stays at most COVMAX bytes (20 MB): over that, the line rows of the functions with the most lines go
#        first, each named in the output, and those functions select by their units alone.
# The trace's line of a command is the line it starts on (bash's LINENO): a line no command starts on (`else`, `fi`, a
# continued line) has no row, and covof reads it as the nearest lines before and after it that have one.
# A unit that fails is named, with the end of its output, and the map is still written (what it ran, it ran); the
# exit is then 1. A trace takes several times the time of the run it traces, and its logs, each removed as its unit
# ends, are under TMPDIR.
# `coverage.sh --write <traced> <sums> <runs> [<lines> <sha>]` prints the map made from a run's lists (covwrite,
# below), and traces nothing.
# `coverage.sh --since <commit> [--inputs <file>]` (issue 1847; a release runs it so, conveyor/lib/relcov.sh, through
# CONVEYOR_COVERAGE_SINCE and CONVEYOR_COVERAGE_INPUTS, read when no option is given): it traces again only the units
# a change since the map committed at <commit> was traced (its "sha") can affect, and keeps each other unit's rows from
# that map. A unit is traced again when it is not in that map (new; each unit traced has its row, one that ran no traced function too); a function it
# ran has another sum now, or is gone; its test file changed (for an engine case, the runner or its case file); or it
# read a file that changed and that the map does not trace, by the inputs record <file> (the engine's test results
# cache, conveyor/lib/testcache.sh: `[-]<hash><TAB><commit><TAB><test file><TAB><input>...`, its last line of each
# test file, keyed by an engine case's case file). Such a file is one that is not traced (a fixture, a data file, node
# or Python code), a traced file whose lines outside its functions changed (a script's top-level code), or one traced
# now that the map did not trace; a folder input (`<folder>/`, `./` for the root) counts a file added there or deleted.
# A unit with no line in the record, or with no record given, is traced again. Rows of units and of functions that are
# gone are dropped; test files and units keep that map's numbers, and new ones take the next. A kept unit's line rows
# follow its function when other lines of the file moved it, and when its function had no line rows in that map (or
# where it went cannot be read: its name starts two functions there) the unit is in each line row of it, as one whose
# lines are not known. A map at <commit> that cannot be read (none there, a line that is not one of the rows above, or
# a sha this checkout does not hold), or one traced before a change to this file or funcs.awk (which make its rows and
# sums) unless SAMEFORM names this file as it was then, is named, and every unit is traced; so is each unit when the
# record cannot be read or has a line of another shape.
set -u
COV=.conveyor/coverage.jsonl
# SAMEFORM: the git blob ids of earlier texts of this file whose maps have the rows and sums this one makes, so --since
# reads a map traced with one of them. Add the blob a change replaces only when the change keeps the rows and sums.
# Issue 2072: the text the v1.16.0 map was traced with, which differs only in its line-0 rows, which oldmap() drops.
SAMEFORM="b962aa3c9337431ce58ccfa236709c026fd15234"
# COVERAGE_LINEUNITS and COVERAGE_MAX_BYTES set them for the tests.
LINEUNITS=${COVERAGE_LINEUNITS:-50} COVMAX=${COVERAGE_MAX_BYTES:-20971520}
# covwrite <traced> <sums> <runs> [<lines> <sha> <numbers>]: the map, from the traced files' functions
# (<file><TAB><function><TAB><sum>), the functions each unit ran (<file><TAB><function><TAB><test file><TAB><case, or
# nothing>; an empty file and function, `<TAB><TAB><test file><TAB><case>`, says only that the unit ran, so a unit
# that ran no traced function still has its U line) and the lines each unit ran (<file><TAB><function><TAB><line, or * when not known><TAB><test file><TAB><case, or nothing>). A
# line of <runs> or <lines> that is not such a fact is dropped: of another shape (a line of a unit's output), of a
# function no traced file defines, or with no test file or an absolute one. It fails when jq or sort does, so a failed
# write is never an empty map. The facts, sorted by test file and case, are numbered in that order (a test file or unit
# that <numbers> names, `T<TAB><n><TAB><path>` and `U<TAB><n><TAB><path><TAB><case>` lines, keeps its number there, and
# the others take the numbers after the highest there): a T line for each
# test file, a U line for each unit, then an F line for each function with its units' numbers, and an L line for each
# line of a function more than LINEUNITS units ran, each line made a row by jq. COVMAX (COVERAGE_MAX_BYTES, for the
# tests) caps the map's bytes: over it, the L rows of the functions with the most of them are dropped until it fits,
# each function named on stderr.
covwrite() (
  set -o pipefail
  w=$(mktemp -d) || exit 1
  trap 'rm -rf "$w"' EXIT
  awk -F'\t' 'NR == FNR { if (NF == 3) has[$1 FS $2] = 1; next }
      NF == 4 && $3 != "" && substr($3, 1, 1) != "/" && ((($1 FS $2) in has) || ($1 == "" && $2 == ""))' "$2" "$3" \
    | LC_ALL=C sort -u | LC_ALL=C sort -t $'\t' -k3,3 -k4,4 \
    | awk -F'\t' -v NUM="${6:-}" 'BEGIN { if (NUM != "") while ((getline l < NUM) > 0) { split(l, a, "\t")
            if (a[1] == "T") { tno[a[3]] = a[2]; if (a[2] + 0 > tm) tm = a[2] + 0 }
            else if (a[1] == "U") { uno[a[3] "\t" a[4]] = a[2]; if (a[2] + 0 > um) um = a[2] + 0 } } }
        NR == FNR { if (NF == 3) fns[++n] = $0; next }
        $3 != t { t = $3; tn = (t in tno) ? tno[t] : ++tm; print "T\t" tn "\t" t }
        ($3 FS $4) != k { k = $3 FS $4; un = (k in uno) ? uno[k] : ++um; print "U\t" un "\t" tn "\t" $4 }
        $1 != "" { x = $1 FS $2; if (x in u) u[x] = u[x] "," un; else u[x] = un }
        END { for (i = 1; i <= n; i++) { split(fns[i], a, FS); x = a[1] FS a[2]; print "F\t" fns[i] "\t" ((x in u) ? u[x] : "") } }' "$2" - \
    > "$w/facts" || exit 1
  # The L lines: each line of a function of more than LINEUNITS units, with the units (by test file and case) that ran
  # it. A unit whose line is `*` (its lines are of another text) is in each L line of the function; so is one whose line
  # is 0 (issue 2072: bash's line in a one-line function, `git() { ...; }`), which is no line of the file.
  : > "$w/lines"
  [ -z "${4:-}" ] || awk -F'\t' -v max="$LINEUNITS" '
      FILENAME == ARGV[1] { if ($1 == "T") tp[$2] = $3; else if ($1 == "U") un[tp[$3] FS $4] = $2
        else if ($1 == "F" && split($5, x, ",") > max) big[$2 FS $3] = 1; next }
      NF == 5 && ($1 FS $2) in big && ($3 == "*" || $3 ~ /^0+$/) && (($4 FS $5) in un) { k = $1 FS $2; v = un[$4 FS $5]
        if (!((k FS v) in sw)) { sw[k FS v] = 1; if (k in st) st[k] = st[k] "," v; else st[k] = v } }
      NF == 5 && ($1 FS $2) in big && $3 ~ /^0*[1-9][0-9]*$/ && (($4 FS $5) in un) { k = $1 FS $2 FS $3; v = un[$4 FS $5]
        if (!((k FS v) in seen)) { seen[k FS v] = 1; if (k in l) l[k] = l[k] "," v; else l[k] = v } }
      END { for (k in l) { split(k, p, FS); f = p[1] FS p[2]; o = l[k]
          if (f in st) { m = split(st[f], s, ","); for (i = 1; i <= m; i++) if (!((k FS s[i]) in seen)) o = o "," s[i] }
          print "L\t" k "\t" o } }' "$w/facts" "$4" > "$w/lines" || exit 1
  { jq -cn --arg t "$1" --arg s "${5:-}" '{traced: $t} + (if $s != "" then {sha: $s} else {} end)' \
    && jq -cR 'split("\t") | if .[0] == "T" then {testfile: (.[1] | tonumber), path: .[2]}
        elif .[0] == "U" then {unit: (.[1] | tonumber), testfile: (.[2] | tonumber)} + (if .[3] != "" then {case: .[3]} else {} end)
        else {file: .[1], fn: .[2], sum: .[3], units: (.[4] | if . == "" then [] else split(",") | map(tonumber) | sort end)} end' "$w/facts"
  } > "$w/rows" || exit 1
  jq -cR 'split("\t") | {file: .[1], fn: .[2], line: (.[3] | tonumber), units: (.[4] | split(",") | map(tonumber) | sort)}' "$w/lines" > "$w/lrows" || exit 1
  # Over COVMAX: the line rows of the functions with the most of them go first, until the map fits.
  r=$(wc -c < "$w/rows") && l=$(wc -c < "$w/lrows") || exit 1
  if [ $((r + l)) -gt "$COVMAX" ]; then
    # <rows of the function><TAB><its bytes><TAB><file><TAB><function>, the most rows first.
    jq -r '[.file, .fn, (tostring | length + 1)] | @tsv' "$w/lrows" \
      | awk -F'\t' '{ k = $1 FS $2; c[k]++; b[k] += $3 } END { for (k in c) print c[k] "\t" b[k] "\t" k }' \
      | LC_ALL=C sort -t $'\t' -k1,1nr -k3,4 > "$w/byfn" || exit 1
    : > "$w/drop"
    while IFS=$'\t' read -r _ b f n; do
      [ $((r + l)) -gt "$COVMAX" ] || break
      l=$((l - b)); printf '%s\t%s\n' "$f" "$n" >> "$w/drop"
      echo "coverage.sh: the map is over $COVMAX bytes: the line rows of $f $n() are dropped; a change to it runs the cases that ran it" >&2
    done < "$w/byfn"
    jq -c --rawfile d "$w/drop" '($d | split("\n")) as $x | select(([.file, .fn] | join("\t")) as $k | any($x[]; . == $k) | not)' \
      "$w/lrows" > "$w/kept" && mv "$w/kept" "$w/lrows" || exit 1
  fi
  cat "$w/rows" "$w/lrows" | LC_ALL=C sort -u
)
if [ "${1:-}" = --write ]; then covwrite "$2" "$3" "$4" "${5:-}" "${6:-}"; exit; fi
# The release's form (relcov()) when no option is given, then unset: a unit that runs a scratch coverage.sh
# (coverage.test.sh) would read them too.
SINCE=${CONVEYOR_COVERAGE_SINCE:-} INPUTS=${CONVEYOR_COVERAGE_INPUTS:-}
unset CONVEYOR_COVERAGE_SINCE CONVEYOR_COVERAGE_INPUTS
[ $# = 0 ] || SINCE='' INPUTS=''
while [ $# -gt 0 ]; do
  case $1 in
    --since | --inputs) [ -n "${2:-}" ] || { echo "coverage.sh: $1 needs a value" >&2; exit 2; }
      if [ "$1" = --since ]; then SINCE=$2; else INPUTS=$2; fi; shift 2 ;;
    *) echo "coverage.sh: not an option: $1 (--since <commit> [--inputs <file>], or --write)" >&2; exit 2 ;;
  esac
done
[ -z "$INPUTS" ] || [ -n "$SINCE" ] || { echo "coverage.sh: --inputs is read only with --since" >&2; exit 2; }
[ -f .conveyor/test-changed.sh ] || { echo "coverage.sh: run it from the checkout's root" >&2; exit 2; }
# timeout, on macOS too.
. conveyor/lib/portable.sh && p_tools && . conveyor/lib/loadfactor.sh || exit 1
# The units at once: half the cores, as the slots read them (portable.sh p_ncpu), at least 1. A fixed 4 left a
# 32-core machine three quarters idle and took two hours on a 16-thread one.
JOBS=${COVERAGE_JOBS:-$(( $(p_ncpu || echo 2) / 2 ))}
[[ $JOBS =~ ^[1-9][0-9]*$ ]] || JOBS=1
TR=$(mktemp -d "${TMPDIR:-/tmp}/coverage.XXXXXX") || exit 1
trap 'rm -rf "$TR"' EXIT
traced=$(date -u +%Y-%m-%dT%H:%M:%SZ)
cat > "$TR/env.sh" <<'EOF'
if [ -n "${COVERAGE_LOG:-}" ]; then
  for COVERAGE_FD in /dev/fd/*; do COVERAGE_FD=${COVERAGE_FD##*/}; [ "/dev/fd/$COVERAGE_FD" -ef "$COVERAGE_LOG" ] && break; COVERAGE_FD=; done
  [ -n "$COVERAGE_FD" ] || exec {COVERAGE_FD}>>"$COVERAGE_LOG" || COVERAGE_FD=
  [ -z "$COVERAGE_FD" ] || { BASH_XTRACEFD=$COVERAGE_FD; PS4=$'\001${BASH_EXECUTION_STRING+$0\003}${BASH_SOURCE[0]-}\t${FUNCNAME[0]-}\t${LINENO}\002'; set -x; }
fi 2>/dev/null
EOF

# The traced files' functions and sums: <file><TAB><function><TAB><sum>.
areas=$(bash .conveyor/test-changed.sh --map) || { echo "coverage.sh: .conveyor/engine-areas.json cannot be read" >&2; exit 1; }
: > "$TR/sums"
while IFS= read -r f; do
  [ -f "$f" ] || continue
  if s=$(bash .conveyor/test-changed.sh --funcs "$f"); then
    [ -z "$s" ] || awk -v f="$f" '{ print f "\t" $0 }' <<<"$s" >> "$TR/sums"
  else echo "coverage.sh: the functions of $f cannot be read; a change to it runs by its area"; fi
done < <({ jq -r '.areas[].files[] | select(endswith(".sh"))' <<<"$areas"
  git ls-files -co --exclude-standard .claude/scripts/dashboard.sh .claude/hooks \
    | grep -E '^[.]claude/(hooks/(lib/)?[^/]+|scripts/dashboard)[.]sh$'; } | LC_ALL=C sort -u)

# checks <test file>: the units of a file that selects its checks by their text (exit 3 of test-changed.sh --parts):
# one a check its whole run, untraced, prints (`ok   <label>`, `FAIL <label> (expected ...`), whose text is the end of
# the label after its last comma, or else the longest run of its words the file holds (the leftmost of equal ones), as
# an expansion at its start or end (`($SEAT)`) leaves words the file does not hold: the text selects that check, maybe
# with others. The text is searched for only in the lines the case filter can select (.claude/hooks/__tests__/lib/
# case-filter.sh): those outside a function whose first word is check or a function that calls check. A text in a
# helper's body or a loop's word list selected no check, and its unit failed. Each <file><TAB><label><TAB><text>
# into $TR/labels, for the proof below. It fails, and the file is traced whole, when that run fails or a label
# leaves no text.
checks() {
  local t=$1 l s src x i k
  local -a w
  env -u CONVEYOR_SHELL_TEST_CASE timeout 900 bash "$t" > "$TR/list" 2>&1 < /dev/null || return 1
  src=$(awk 'function def() { return match($0, /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{/) }
    function one() { return $0 ~ /\}[[:space:]]*(#.*)?$/ }
    function calls() { return $0 ~ /(^|[^A-Za-z0-9_-])check([^A-Za-z0-9_-]|$)/ }
    FNR == NR { if (def()) { f = substr($0, 1, index($0, "(") - 1); in_f = !one(); if (f != "check" && calls()) k[f] = 1; next }
      if (in_f) { if (/^}/) in_f = 0; else if (f != "check" && calls()) k[f] = 1 }; next }
    def() { in_f = !one(); next } in_f { if (/^}/) in_f = 0; next } $1 == "check" || $1 in k' "$t" "$t")
  : > "$TR/these"
  while IFS= read -r l; do
    read -ra w <<<"${l##*,}"; s=
    for ((k = ${#w[@]}; k > 0 && ${#s} == 0; k--)); do
      for ((i = 0; i + k <= ${#w[@]}; i++)); do x="${w[*]:i:k}"; [[ $src == *"$x"* ]] && { s=$x; break; }; done
    done
    [ -n "$s" ] || return 1
    printf '%s\t%s\t%s\n' "$t" "$l" "$s" >> "$TR/these"
  done < <(sed -n 's/^ok   //p; s/^FAIL \(.*\) (expected .*/\1/p' "$TR/list" | LC_ALL=C sort -u)
  [ -s "$TR/these" ] || return 1
  cat "$TR/these" >> "$TR/labels"; cut -f1,3 "$TR/these" | LC_ALL=C sort -u
}
# The units: <test file><TAB><case or part, or nothing for the whole file>.
: > "$TR/labels"
{ sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' conveyor/tests/*.test.sh 2>/dev/null | LC_ALL=C sort -u | sed 's|^|conveyor/conveyor.test.sh\t|'
  git ls-files -co --exclude-standard .claude/scripts/__tests__ .claude/hooks/__tests__ \
    | grep -E '^[.]claude/(scripts|hooks)/__tests__/[^/]+[.]test[.](sh|mjs|py)$' | LC_ALL=C sort | while IFS= read -r t; do
      p=$(bash .conveyor/test-changed.sh --parts "$t"); r=$?
      if [ $r = 0 ]; then while IFS= read -r x; do printf '%s\t%s\n' "$t" "$x"; done <<<"$p"
      elif [ $r = 3 ] && checks "$t"; then :
      else printf '%s\t\n' "$t"; fi
    done; } > "$TR/units"
# Each engine case's file (the last of them that defines it, as the runner sources them in this order).
declare -A CASEF=()
while IFS=: read -r f l; do l=${l#t_}; CASEF[${l%%()*}]=$f; done < <(grep -H '^t_[a-z0-9]*() {' conveyor/tests/*.test.sh 2>/dev/null)

# oldmap <commit>: the map committed at <commit> as facts, in its order, into $TR/old: `H<TAB><sha>`,
# `T<TAB><n><TAB><path>`, `U<TAB><n><TAB><test file's n><TAB><case>`, `F<TAB><file><TAB><function><TAB><sum><TAB><n,...>`
# and `L<TAB><file><TAB><function><TAB><line><TAB><n,...>`; and its numbers, `T<TAB><n><TAB><path>` and
# `U<TAB><n><TAB><path><TAB><case>`, into $TR/num (covwrite). It reads only the rows the head of this file names, each
# with those keys alone and values of those types (a number a whole one from 1, a string not empty and with no tab or
# line break, a sum of digits, a sha of 40 or 64 hex digits), one head row, each number and each test file, unit and
# function once, and a test file or unit the map gives for each number a row names. It fails on any other line,
# printing its line. A line row of line 0 (issue 2072: covwrite made them before; no line of the file) is dropped, its
# units still in the function's F row.
oldmap() {
  local e
  git show "$1:$COV" > "$TR/old.jsonl" 2>/dev/null && [ -s "$TR/old.jsonl" ] || { echo "$1 holds no $COV"; return 1; }
  e=$(jq -rR 'def s: type == "string" and test("^[^\t\n]+$"); def i: type == "number" and . == floor and . >= 1;
    def us: type == "array" and all(.[]; i);
    input_line_number as $n | (try fromjson catch null) as $o | ($o | if type == "object" then keys else null end) as $k
    | if $k == ["traced"] and ($o.traced | s) then "H\t"
      elif $k == ["sha", "traced"] and ($o.traced | s) and ($o.sha | type == "string" and test("^([0-9a-f]{40}|[0-9a-f]{64})$")) then "H\t\($o.sha)"
      elif $k == ["path", "testfile"] and ($o.testfile | i) and ($o.path | s) then "T\t\($o.testfile)\t\($o.path)"
      elif ($k == ["testfile", "unit"] or ($k == ["case", "testfile", "unit"] and ($o.case | s))) and ($o.unit | i) and ($o.testfile | i)
        then "U\t\($o.unit)\t\($o.testfile)\t\($o.case // "")"
      elif $k == ["file", "fn", "sum", "units"] and ($o.file | s) and ($o.fn | s) and ($o.sum | type == "string" and test("^[0-9]+$")) and ($o.units | us)
        then "F\t\($o.file)\t\($o.fn)\t\($o.sum)\t\($o.units | map(tostring) | join(","))"
      elif $k == ["file", "fn", "line", "units"] and ($o.file | s) and ($o.fn | s) and ($o.line | i) and ($o.units | us)
        then "L\t\($o.file)\t\($o.fn)\t\($o.line)\t\($o.units | map(tostring) | join(","))"
      elif $k == ["file", "fn", "line", "units"] and ($o.file | s) and ($o.fn | s) and $o.line == 0 and ($o.units | us) then empty
      else error("line \($n) of the map is not one of its rows: \(. | .[0:200])") end' "$TR/old.jsonl" 2>&1 > "$TR/old") && [ -z "$e" ] \
    || { e=${e%%$'\n'*}; echo "the map at $1: ${e#*): }"; return 1; }
  # Its numbers: the head and the test files first, then the units, then the rows that name them.
  e=$(C=$1 awk -F'\t' -v N="$TR/num" 'function no(w) { print "line " FNR " of the map at " ENVIRON["C"] ": " w; bad = 1; exit 1 }
    FNR == 1 { p++ }
    p == 1 { if ($1 == "H") { if (h++) no("a second head row") }
      else if ($1 == "T") { if (($2 in tp) || ($3 in tn)) no("test file " $2 " twice"); tp[$2] = $3; tn[$3] = 1; print > N }; next }
    p == 2 { if ($1 != "U") next; k = tp[$3] FS $4
      if (($2 in up) || (k in uk) || !($3 in tp)) no("unit " $2 " twice, or of no test file"); up[$2] = 1; uk[k] = 1; print "U\t" $2 "\t" k > N; next }
    $1 == "F" || $1 == "L" { if ($1 == "F" && (($2 FS $3) in fn)) no("function " $3 " of " $2 " twice"); if ($1 == "F") fn[$2 FS $3] = 1
      m = split($5, u, ","); for (j = 1; j <= m; j++) if (!(u[j] in up)) no("unit " u[j] " that the map does not give") }
    END { if (bad) exit 1; if (h != 1) { print "the map at " ENVIRON["C"] " has no head row"; exit 1 } }' "$TR/old" "$TR/old" "$TR/old") \
    || { echo "${e:-the map at $1 cannot be read}"; return 1; }
}
# toplevel: of a bash file on stdin, its lines outside its functions (FUNCS, funcs.awk); fails when FUNCS cannot read it.
toplevel() { awk -f .conveyor/funcs.awk | awk '{ if ($0 == "U") u = 1; else if (substr($0, 1, 2) == "S\t") print } END { exit u }'; }
# since: with --since, the units of $TR/units whose rows the map at $SINCE keeps (the head of this file: who is traced
# again): $TR/keep, `<n><TAB><its number in that map>` for each one not traced again (n its line in $TR/units). Fails,
# printing why, when that map cannot be read. It leaves SINCESHA (the map's sha), $TR/changed (`<git status
# letter><TAB><path>` of each file changed since, untracked ones as added) and $TR/old for keepfacts().
since() {
  local f a b e same
  local -A tr=() of=()
  oldmap "$SINCE" || return 1
  SINCESHA=$(awk -F'\t' '$1 == "H" { print $2 }' "$TR/old")
  [ -n "$SINCESHA" ] && git cat-file -e "$SINCESHA^{commit}" 2>/dev/null \
    || { echo "the map at $SINCE names no commit of this checkout that it was traced on"; return 1; }
  { git -c core.quotePath=false diff --name-status --no-renames "$SINCESHA" -- \
      && git -c core.quotePath=false ls-files -o --exclude-standard | awk '{ print "A\t" $0 }'; } > "$TR/changed" \
    || { echo "the files changed since ${SINCESHA:0:12} cannot be listed"; return 1; }
  same=$(git rev-parse -q --verify "$SINCESHA:.conveyor/coverage.sh" 2>/dev/null) && [[ " $SAMEFORM " == *" $same "* ]] \
    || same=
  ! awk -F'\t' -v same="$same" '($2 == ".conveyor/coverage.sh" && same == "") || $2 == ".conveyor/funcs.awk" { f = 1 }
      END { exit !f }' "$TR/changed" \
    || { echo "coverage.sh or funcs.awk changed since ${SINCESHA:0:12}, so the map's rows may be of another form"; return 1; }
  # The changed files the map does not trace ($TR/untr): each but a traced file with the same lines outside its
  # functions, and each file traced now that the map did not trace.
  while IFS=$'\t' read -r f _; do tr[$f]=1; done < "$TR/sums"
  while IFS= read -r f; do of[$f]=1; done < <(awk -F'\t' '$1 == "F" { print $2 }' "$TR/old")
  : > "$TR/untr"
  while IFS=$'\t' read -r _ f; do
    if [ -n "${tr[$f]-}" ] && [ -n "${of[$f]-}" ] && git show "$SINCESHA:$f" > "$TR/prev" 2>/dev/null \
      && a=$(toplevel < "$f") && b=$(toplevel < "$TR/prev") && [ "$a" = "$b" ]; then continue; fi
    printf '%s\n' "$f" >> "$TR/untr"
  done < "$TR/changed"
  for f in "${!tr[@]}"; do [ -n "${of[$f]-}" ] || printf '%s\n' "$f" >> "$TR/untr"; done
  # The units of each function whose sum is another now, or that is gone.
  awk -F'\t' 'NR == FNR { s[$1 FS $2] = $3; next } $1 == "F" && s[$2 FS $3] != $4 { m = split($5, u, ","); for (j = 1; j <= m; j++) print u[j] }' \
    "$TR/sums" "$TR/old" > "$TR/fnunits"
  # The record's last line of each test file: `<test file><TAB><input>...`.
  : > "$TR/inputs"
  if [ -z "$INPUTS" ]; then echo "coverage.sh: no inputs record is given (--inputs), so each unit is traced again"
  elif [ ! -f "$INPUTS" ] || [ ! -r "$INPUTS" ]; then echo "coverage.sh: $INPUTS cannot be read, so each unit is traced again"
  elif ! e=$(awk -F'\t' -v R="$TR/inputs" 'function hex(x) { return length(x) == 40 && x ~ /^[0-9a-f]+$/ }
      function path(x) { return x != "" && substr(x, 1, 1) != "/" && index("/" x "/", "/../") == 0 }
      function no() { print "line " FNR " of " FILENAME " is not a line of the inputs record, so each unit is traced again"; bad = 1; exit 1 }
      { h = $1; sub(/^-/, "", h); if (NF < 3 || !hex(h) || !hex($2)) no(); for (j = 3; j <= NF; j++) if (!path($j)) no()
        l = $0; sub(/^[^\t]*\t[^\t]*\t/, "", l); last[$3] = l }
      END { if (bad) exit 1; for (f in last) print last[f] > R }' "$INPUTS" 2>&1); then
    : > "$TR/inputs"; echo "coverage.sh: ${e:-$INPUTS cannot be read, so each unit is traced again}"
  fi
  for f in "${!CASEF[@]}"; do printf '%s\t%s\n' "$f" "${CASEF[$f]}"; done > "$TR/casef"
  # Each unit that map gives, whose functions and test file did not change and whose inputs are known and changed not.
  awk -F'\t' 'FILENAME == ARGV[1] { if ($1 == "U") old[$3 FS $4] = $2; next }
    FILENAME == ARGV[2] { fu[$1] = 1; next }
    FILENAME == ARGV[3] { ch[$2] = 1; if ($1 == "A" || $1 == "D") { d = $2; sub(/[^\/]*$/, "", d); ad[d == "" ? "./" : d] = 1 }; next }
    FILENAME == ARGV[4] { un[$0] = 1; next }
    FILENAME == ARGV[5] { j = index($0, "\t"); f = j ? substr($0, 1, j - 1) : $0; has[f] = 1; inp[f] = j ? substr($0, j + 1) : ""; next }
    FILENAME == ARGV[6] { cf[$1] = $2; next }
    { n++; k = $1 FS $2; if (!(k in old) || (old[k] in fu) || ($1 in ch)) next
      f = ($1 == "conveyor/conveyor.test.sh" && $2 != "") ? cf[$2] : $1
      if (f == "" || (f in ch) || !(f in has)) next
      m = split(inp[f], x, "\t"); for (j = 1; j <= m; j++) if ((x[j] in un) || (x[j] ~ /\/$/ && (x[j] in ad))) break
      if (j > m) print n "\t" old[k] }' "$TR/num" "$TR/fnunits" "$TR/changed" "$TR/untr" "$TR/inputs" "$TR/casef" "$TR/units" > "$TR/keep"
}
# keepfacts: the facts of each kept unit ($TR/kept, `<its number in the map at $SINCE><TAB><test file><TAB><case>`), as
# a traced unit's go to $TR/runs and $TR/lines: a line it ran, moved by as many lines as its function's start moved in
# a file that changed (its name starts one function there, in each), else `*`; and `*` for a function it ran that had
# no line rows of it.
keepfacts() {
  local f
  # starts: of a bash file on stdin, `<function><TAB><the line it starts on>` of each name that starts one function.
  starts() { awk 'match($0, /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)[ \t]*[{(]/) { x = substr($0, 1, RLENGTH)
      sub(/^function[ \t]+/, "", x); sub(/[ \t]*\(.*/, "", x); c[x]++; at[x] = NR } END { for (x in c) if (c[x] == 1) print x "\t" at[x] }'; }
  : > "$TR/off"
  while IFS= read -r f; do
    [ -f "$f" ] && git show "$SINCESHA:$f" > "$TR/prev" 2>/dev/null || continue
    starts < "$TR/prev" > "$TR/s0" && starts < "$f" > "$TR/s1" || continue
    F=$f awk -F'\t' 'NR == FNR { a[$1] = $2; next } $1 in a { print ENVIRON["F"] "\t" $1 "\t" ($2 - a[$1]) }' "$TR/s0" "$TR/s1" >> "$TR/off"
  done < <(awk -F'\t' 'NR == FNR { ch[$2] = 1; next } $1 == "L" && ($2 in ch) { print $2 }' "$TR/changed" "$TR/old" | LC_ALL=C sort -u)
  awk -F'\t' -v LF="$TR/lines" 'FILENAME == ARGV[1] { k[$1] = $2 FS $3; next }
    FILENAME == ARGV[2] { ch[$2] = 1; next }
    FILENAME == ARGV[3] { off[$1 FS $2] = $3; next }
    $1 == "L" { x = $2 FS $3; o = (x in off) ? off[x] : (($2 in ch) ? "*" : 0); m = split($5, u, ",")
      for (j = 1; j <= m; j++) if (u[j] in k) { print x FS (o == "*" ? "*" : $4 + o) FS k[u[j]] >> LF; ln[x FS u[j]] = 1 }; next }
    $1 == "F" { fr[++nf] = $2 FS $3 FS $5 }
    END { for (x in k) print FS FS k[x]; for (i = 1; i <= nf; i++) { split(fr[i], a, FS); x = a[1] FS a[2]; m = split(a[3], u, ",")
        for (j = 1; j <= m; j++) if (u[j] in k) { print x FS k[u[j]]; if (!((x FS u[j]) in ln)) print x FS "*" FS k[u[j]] >> LF } } }' \
    "$TR/kept" "$TR/changed" "$TR/off" "$TR/old" >> "$TR/runs"
}
declare -A KEPT=()
: > "$TR/num"; : > "$TR/kept"
if [ -n "$SINCE" ]; then
  if since; then
    while IFS=$'\t' read -r n u; do KEPT[$n]=$u; done < "$TR/keep"
    echo "coverage.sh: the rows of ${#KEPT[@]} of $(wc -l < "$TR/units") units are kept from the map at $SINCE; the others are traced again"
  else
    echo "coverage.sh: the map at $SINCE cannot be read, so every unit is traced"; : > "$TR/num"
  fi
fi

# unit <n> <test file> <case>: runs it traced; the lines of its functions it ran, <bash's file><TAB><function><TAB><line>,
# in $TR/<n>.fn, its exit in $TR/<n>.rc.
unit() {
  local n=$1 t=$2 c=$3
  local -a cmd
  case $t in
    *.mjs) cmd=(node --max-old-space-size=4096 --test "$t") ;;
    *.py) cmd=(python3 "$t") ;;
    *) cmd=(bash "$t") ;;
  esac
  # The trace goes down a pipe ($TR/<n>.fifo), which one reader writes to the unit's log: a size limit a test sets
  # (ulimit -f: test-share.sh, test-full.sh) caps the files a shell writes, the log too, and the first trace line past
  # it killed that shell (SIGXFSZ), but it caps no pipe. This runner holds the pipe open while the unit runs (the unit
  # does not get that descriptor), so the reader ends once the unit and all it started have closed it; one left
  # running (an orphan) holds it, and the reader is stopped 10 s after the unit ends.
  local w r i lf
  mkfifo "$TR/$n.fifo" && { cat "$TR/$n.fifo" > "$TR/$n.log" & r=$!; } && exec {w}> "$TR/$n.fifo" || { echo 1 > "$TR/$n.rc"; return; }
  # The unit's own bash, first on its PATH: it sets the trace again in a bash started with env -i (above), and leaves
  # a BASH_ENV a test set (a case's own hook) as it is. It runs bash under the name it was called by (bash), so a
  # process list shows the command as the test started it (machinestray reads `bash <file> serve`).
  mkdir -p "$TR/$n.bin" && printf '#!%s\n[ -n "${BASH_ENV:-}" ] || export COVERAGE_LOG=%q BASH_ENV=%q\nexec -a bash %q "$@"\n' "$BASH" "$TR/$n.fifo" "$TR/env.sh" "$BASH" \
    > "$TR/$n.bin/bash" && chmod +x "$TR/$n.bin/bash" || { echo 1 > "$TR/$n.rc"; exec {w}>&-; return; }
  # The unit's time limits scale as a loop's test run's do (CONVEYOR_LOAD_FACTOR, lib/loadfactor.sh): the machine's
  # load factor as the unit starts, times the trace's own cost, 1.2 (a case traced alone ran 1.0 to 1.2 times as long
  # as untraced, 2026-11-27), at most 3. The units run side by side, and 16 at once timed cases out.
  lf=$(awk -v f="$(loadfactor)" 'BEGIN { f *= 1.2; if (f > 3) f = 3; printf "%.2f", f }')
  env PATH="$TR/$n.bin:$PATH" COVERAGE_LOG="$TR/$n.fifo" BASH_ENV="$TR/env.sh" CONVEYOR_LOAD_FACTOR="$lf" ${c:+"CONVEYOR_SHELL_TEST_CASE=$c"} timeout 900 "${cmd[@]}" \
    > "$TR/$n.out" 2>&1 < /dev/null {w}>&-
  echo $? > "$TR/$n.rc"; rm -rf "$TR/$n.bin"
  exec {w}>&-
  for ((i = 0; i < 100; i++)); do kill -0 "$r" 2>/dev/null || break; sleep 0.1; done
  kill "$r" 2>/dev/null; wait "$r" 2>/dev/null; rm -f "$TR/$n.fifo"
  # A `bash -c` shell's line starts with its $0 and \003 (env.sh's PS4): a file bash names that is that $0 is the
  # text of the -c, so no file, as bash before 5.3 named it.
  awk 'substr($0, 1, 1) == "\001" && (i = index($0, "\002")) { x = substr($0, 1, i - 1); sub(/^\001+/, "", x)
    if ((j = index(x, "\003"))) { z = substr(x, 1, j - 1); x = substr(x, j + 1); if (index(x, z "\t") == 1) x = substr(x, length(z) + 1) }
    if (x ~ /\t[^\t]+\t[0-9]+$/) print x }' "$TR/$n.log" 2>/dev/null | LC_ALL=C sort -u > "$TR/$n.fn"
  rm -f "$TR/$n.log"
}
n=0
while IFS=$'\t' read -r t c; do
  n=$((n + 1))
  [ -z "${KEPT[$n]-}" ] || continue
  [ "$(jobs -rp | wc -l)" -lt "$JOBS" ] || wait -n
  unit "$n" "$t" "$c" &
done < "$TR/units"
wait

# A file traced by its checks' texts (checks) keeps them only when each check its whole run printed was printed by its
# own text's unit; else it is traced once more whole, and its units count as the whole file ($TR/whole), as a check
# no unit ran would be missing. A unit kept from the map at --since ran no check here: its rows are proof of it.
: > "$TR/whole"
while IFS=$'\t' read -r t l s; do
  n=$(T=$t S=$s awk -F'\t' '$1 == ENVIRON["T"] && $2 == ENVIRON["S"] { print NR; exit }' "$TR/units")
  [ -z "$n" ] || [ -z "${KEPT[$n]-}" ] || continue
  [ -n "$n" ] && L=$l awk 'index($0, "ok   " ENVIRON["L"]) == 1 && length($0) == length(ENVIRON["L"]) + 5 ||
    index($0, "FAIL " ENVIRON["L"] " (expected ") == 1 { f = 1 } END { exit !f }' "$TR/$n.out" || echo "$t" >> "$TR/whole"
done < "$TR/labels"
n=$(wc -l < "$TR/units")
while IFS= read -r t; do
  echo "coverage.sh: a check of $t is not run by its text alone; the file is traced and mapped whole"
  n=$((n + 1)); printf '%s\t\n' "$t" >> "$TR/units"
  [ "$(jobs -rp | wc -l)" -lt "$JOBS" ] || wait -n
  unit "$n" "$t" "" &
done < <(LC_ALL=C sort -u "$TR/whole")
wait

# Each unit's functions, named by the traced file they belong to: <file><TAB><function><TAB><test><TAB><case>. Only
# the facts go to $TR/runs; a failed unit's lines go to this run's output (issue 1593: they were written to the map).
# A kept unit's facts are the map's at --since (keepfacts), unless its file is now traced whole.
bad=0; n=0; : > "$TR/runs"; : > "$TR/lines"
while IFS=$'\t' read -r t c; do
  n=$((n + 1)); cf=
  if [ -n "${KEPT[$n]-}" ]; then grep -qxF -- "$t" "$TR/whole" || printf '%s\t%s\t%s\n' "${KEPT[$n]}" "$t" "$c" >> "$TR/kept"; continue; fi
  [ "$t" != conveyor/conveyor.test.sh ] || [ -z "$c" ] || cf=${CASEF[$c]-}
  if [ "$(cat "$TR/$n.rc" 2>/dev/null)" != 0 ]; then
    bad=1; echo "coverage.sh: $t${c:+ $c} failed (exit $(cat "$TR/$n.rc" 2>/dev/null)); what it ran is kept. Its last lines:"
    tail -n 15 "$TR/$n.out" | sed 's/^/  /'
  fi
  ! grep -qxF -- "$t" "$TR/whole" || c=
  # The case through ENVIRON: a check's text may hold a backslash, which awk -v would read as an escape. Each line it
  # ran goes to $TR/lines too (LF), for the line rows (issue 1830): its line when bash read the function from a file
  # whose path ends as the traced file's, else `*` (bash's line is of a descriptor, an eval or a script's own text).
  LF=$TR/lines T=$t C=$c CF=$cf awk -F'\t' '
    BEGIN { t = ENVIRON["T"]; c = ENVIRON["C"]; cf = ENVIRON["CF"] }
    function score(a, b, x, y, i, j, k) {
      i = split(a, x, "/"); j = split(b, y, "/"); k = 0
      while (i > 0 && j > 0 && x[i] == y[j]) { k++; i--; j-- }
      return k
    }
    # evald(f, n): bash read n from f, a file that holds no definition of n in its own text: a case loaded the traced
    # body with eval (`eval "$(sed -n "/^n() {/,/^}/p" ...)"`). Not a file that defines a stub of that name, nor one
    # that cannot be read. A descriptor (/dev/fd/<n>, /proc/<pid>/fd/<n>) cannot be read again: the engine runner'\''s
    # keeper (conveyor/tests/lib.sh) gives each case its functions so, and bash names it for each of them. It is read
    # as the case'\''s own file (cf), or for another unit as its test file. In the case'\''s file, the other cases'\'' bodies
    # are left out, as a stub one of them defines is not in this case. A comment (from a `#` at the line'\''s start or
    # after a space) defines nothing: one that names `(n())` made n a stub, and the case was missing from n'\''s rows.
    # A file that defines a stub of n but also loads n'\''s body (its text names `/^n() {/` or `declare -f n`) ran the
    # traced n too: mainred.test.sh'\''s mainredlinksnew runs testlinks(), then stubs it, and was missing from its rows.
    function evald(f, n, l, x, o, y) {
      if (f ~ /^\/(dev|proc\/(self|[0-9]+))\/fd\/[0-9]+$/) f = cf != "" ? cf : t
      if (!(f in rd)) {
        rd[f] = 0; o = 0
        while ((getline l < f) > 0) {
          rd[f] = 1
          if (f == cf && o) { if (l ~ /^}/) o = 0; continue }
          if (f == cf && match(l, /^t_[a-z0-9]+\(\) \{/) && substr(l, 3, RLENGTH - 6) != c) { o = l !~ /}[ \t]*$/; continue }
          sub(/(^|[ \t])#.*/, "", l)
          y = l
          while (match(y, /declare[ \t]+-f[ \t]+[A-Za-z_][A-Za-z0-9_]*|\/\^[A-Za-z_][A-Za-z0-9_]*\(\) \{/)) {
            x = substr(y, RSTART, RLENGTH); y = substr(y, RSTART + RLENGTH)
            sub(/^declare[ \t]+-f[ \t]+/, "", x); sub(/^\/\^/, "", x); sub(/\(\) \{$/, "", x); ld[f, x] = 1
          }
          while (match(l, /(^|[;{(&|])[ \t]*[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)/)) {
            x = substr(l, RSTART, RLENGTH); sub(/^[;{(&| \t]*/, "", x); sub(/[ \t]*\(\)$/, "", x); def[f, x] = 1
            l = substr(l, RSTART + RLENGTH)
          }
        }
        close(f)
      }
      return rd[f] && (!((f, n) in def) || (f, n) in ld)
    }
    NR == FNR { has[$1, $2] = 1; of[$2] = of[$2] " " $1; next }
    !($2 in of) { next }
    {
      m = split(substr(of[$2], 2), fs, " "); best = 0; got = ""
      for (i = 1; i <= m; i++) { s = score($1, fs[i]); if (s > best) { best = s; got = fs[i] } else if (s == best && s > 0) got = got " " fs[i] }
      if (best == 0 && ($1 == "" || $1 == "environment" || evald($1, $2))) got = substr(of[$2], 2)
      m = split(got, fs, " ")
      for (i = 1; i <= m; i++) if ((fs[i], $2) in has) {
        if (!((fs[i], $2) in done)) { done[fs[i], $2] = 1; print fs[i] "\t" $2 "\t" t "\t" c }
        print fs[i] "\t" $2 "\t" (best ? $3 : "*") "\t" t "\t" c >> ENVIRON["LF"]
      }
    }' "$TR/sums" "$TR/$n.fn" >> "$TR/runs"
  # That it ran, so a unit that ran no traced function has its unit row and --since keeps it (issue 1847).
  printf '\t\t%s\t%s\n' "$t" "$c" >> "$TR/runs"
done < "$TR/units"
[ ! -s "$TR/kept" ] || keepfacts || { echo "coverage.sh: the rows of the map at $SINCE could not be kept" >&2; exit 1; }

# The map, sorted, one fact a line, written whole.
covwrite "$traced" "$TR/sums" "$TR/runs" "$TR/lines" "$(git rev-parse -q --verify HEAD 2>/dev/null)" "$TR/num" > "$TR/map" && mv "$TR/map" "$COV" \
  || { echo "coverage.sh: $COV could not be written" >&2; exit 1; }
echo "coverage.sh: $COV: $(grep -c '"sum"' "$COV") functions, $(($(wc -l < "$TR/units") - ${#KEPT[@]})) units traced${SINCE:+, $(wc -l < "$TR/kept") kept}"
exit $bad
