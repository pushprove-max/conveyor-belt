#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the proof with no model that a change of a file altered only its comment or doc text (healsproof(),
# lib/healsproof.sh). A fix of a self-heals entry that passes it may land with no review, so a change of code that
# passes the proof would land unreviewed code on main.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$SRC/lib/healsproof.sh" || exit 1

# The helpers are named hp*: every case file is sourced into one shell, so a name another file uses would replace its.
# hpcheck <want: pass|fail> <name> <before text> <after text> [<why>]: healsproof on the two texts as the file <name>
# gives <want>, and a fail's line holds <why> (by default, that the code differs); a fail names the file and the texts.
# HPCODE is the engine folder (CODE) it runs, $SRC by default; HPDIR the folder it runs in, this one by default.
hpcheck() {
  local d=$T/$CASE/$RANDOM out rc
  mkdir -p "$d" && printf '%s' "$3" > "$d/old" && printf '%s' "$4" > "$d/new" || fail "cannot write the texts under $d"
  out=$(cd "${HPDIR:-.}" && CODE=${HPCODE:-$SRC} healsproof "$2" "$d/old" "$d/new"); rc=$?
  case $1 in
    pass) [ "$rc" = 0 ] && [ -z "$out" ] || fail "healsproof $2 failed a change that should pass (exit $rc: $out): before <<$3>> after <<$4>>" ;;
    fail) [ "$rc" = 1 ] && [[ $out == "$2: "*"${5:-the code differs}"* ]] \
      || fail "healsproof $2 did not fail a change with '${5:-the code differs}' (exit $rc: $out): before <<$3>> after <<$4>>" ;;
  esac
}

# The parsers' own cases are in-process: conveyor/tools/healsproof.test.py and healsproof.test.mjs. This one CLI smoke
# case runs the real caller, as only it shows how healsproof() starts the tools and reads their exit.
# Bug caught: healsproof() ran tools/healsproof.mjs from an installed engine (install(), lib/install.sh), which has no
# node_modules, and the tool looked for typescript only beside itself, so every .ts change failed; and a fail of a
# tool must reach the caller as exit 1 with the tool's reason.
t_hproofcli() {
  local -x HPCODE=$T/$CASE/code HPDIR=$SRC # the engine as installed: tools/ with no node_modules; run in the project
  local ts=$'export const a: number = 1; // the first\n' py=$'x = 1  # one\n'
  mkdir -p "$HPCODE/tools" && cp "$SRC/tools/healsproof.mjs" "$SRC/tools/healsproof.py" "$HPCODE/tools/" || fail "cannot copy the tools to $HPCODE"
  hpcheck pass a.ts "$ts" "${ts/the first/the first row}"
  hpcheck fail a.py "$py" "${py/x = 1/x = 2}"
  HPDIR=$T/$CASE hpcheck fail a.ts "$ts" "$ts" 'no proof: the package typescript is not found' # a folder with no node_modules
}

# Bug caught: a shell proof that dropped every line starting with `#` passed a change of text inside a quoted string
# or a here-document, which is data the script prints or writes; one that compared text failed a comment fix.
t_hproofsh() {
  local sh=$'#!/usr/bin/env bash\n# Prints the list.\nf() {\n  # one a line\n  echo "a\n# b"\n  cat <<EOF\n# c\nEOF\n}\n'
  hpcheck pass a.sh "$sh" "${sh/Prints the list./Prints the open list.}"
  hpcheck pass a.sh "$sh" "${sh/one a line/one entry a line}"
  hpcheck fail a.sh "$sh" "${sh/\# b/# B}" # a # line inside quoted text
  hpcheck fail a.sh "$sh" "${sh/\# c/# C}" # a # line inside a here-document
  hpcheck fail a.sh "$sh" "${sh/echo/printf}"
  hpcheck fail a.sh "$sh" "${sh/bash/sh}" '#! first line'
  # A text that would close the wrapping function early does not parse alone, so it fails and none of it runs.
  local -x HPRAN=$T/$CASE/ran evil=$'}\ntouch "$HPRAN"'
  hpcheck fail a.sh "$sh" "${sh/\# Prints the list./$evil}" 'the text does not parse'
  [ ! -e "$T/$CASE/ran" ] || fail "healsproof ran a command of the text it checked: $T/$CASE/ran exists"
}

# Bug caught: a file of a type with no proof passed, so a change of its code could land unreviewed; a .md file, which
# is all doc text, failed. A changed #! line fails whatever the type.
t_hprooftype() {
  hpcheck pass a.md $'# Title\n\nOld text.\n' $'# Title\n\nNew text.\n'
  hpcheck fail a.md $'#!x\nOld text.\n' $'#!y\nOld text.\n' '#! first line'
  hpcheck fail a.txt $'old\n' $'old\n' 'no proof'
  hpcheck fail Makefile $'# a\nall:\n' $'# b\nall:\n' 'no proof'
  hpcheck fail a.py $'#!/usr/bin/python3\nx = 1\n' $'#!/usr/bin/python3 -I\nx = 1\n' '#! first line'
}
