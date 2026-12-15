#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins how the dependency guard reads a note: the body of a here-document with a quoted end word, given to a command
# that only carries text, is data, so prose in it that names an install is not read as one; while an install beside
# the note, or a note the call runs, is still read. A false block here stops a session writing a plain note.
set -u
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null XDG_DATA_HOME=$T/data TMPDIR=$T/tmp
# The prefix approval is the owner's: a card session gets none, so the cases are run as the owner's session.
unset CONVEYOR_CARD
mkdir -p "$T/tmp" "$T/conveyor/guards" "$T/.claude/scripts"
# The hook as installed, beside a picker log that approves the packages "requests" and "@types/node" (approval.sh is
# the hook's only reader of the owner's picker answers).
ln -s "$SRC/conveyor/guards/dependency-addition-guard.sh" "$T/conveyor/guards/dependency-addition-guard.sh"
ln -s "$SRC/conveyor/guards/lib" "$T/conveyor/guards/lib"
printf '%s\n' '[ "$1" = "Dep requests" ] || [ "$1" = "Dep @types/node" ]' > "$T/.claude/scripts/approval.sh"
HOOK=$T/conveyor/guards/dependency-addition-guard.sh
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the command the hook was given
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (expected $2, got $3)$(said)"; fi }
# run <command>: rc=<the hook's exit status>.
run() { jq -cn --arg c "$1" --arg d "$T" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}' | bash "$HOOK" >/dev/null 2>&1; echo "rc=$?"; }
Q="'"
NOTE="setup${Q}s pip install into the virtualenv"

# Bug: a tab between `<<` and the quoted end word read no end word, so the note was read as code and blocked.
check "a note opened with a tab before its quoted end word passes" rc=0 "$(run "mkdir -p d && cat > d/n.md <<	${Q}EOF${Q}
$NOTE
EOF")"
# Bug: two here-documents on one line kept only the last end word, so the first body ended at the wrong line and the
# second body was read as code.
check "two notes opened on one line both read as data" rc=0 "$(run "cat <<${Q}A${Q} <<${Q}B${Q}
B
A
$NOTE
B")"
# The two bodies end where bash ends them: an install on the line after the second end word is still read.
check "an install after two notes on one line is still refused" rc=2 "$(run "cat <<${Q}A${Q} <<${Q}B${Q}
A
B
pip install flask")"
# Bug: tee was no sender, so a note it writes was read whole and blocked.
check "a note written with tee passes" rc=0 "$(run "tee d/n.md <<${Q}EOF${Q}
$NOTE
EOF")"
check "a note piped into tee passes" rc=0 "$(run "cat <<${Q}EOF${Q} | tee d/n.md
$NOTE
EOF")"
# Bug: the approval prefix joined the lines with `;`, so the note lost its end line and was read as code.
check "a note after an approved install passes" rc=0 "$(run "CONVEYOR_DEP_APPROVED=1 npm install lodash && cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF")"
check "a second install on the next line after an approved one is still refused" rc=2 \
  "$(run "CONVEYOR_DEP_APPROVED=1 npm install lodash
pip install flask")"
# Bug: an install beside the note made the whole call read, so the owner's yes to "Dep requests" did not clear it:
# the note's "into" was read as a package too.
check "a note beside an install the owner approved passes" rc=0 "$(run "mkdir -p d && cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF
pip install requests")"
# Bug: the `/` of a scoped package made the whole call read, so the note's "into" was read as a package and the
# owner's yes to "Dep @types/node" did not clear it.
check "a note beside an approved scoped package install passes" rc=0 "$(run "mkdir -p d && cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF
npm install @types/node")"
check "a note beside an install the owner did not approve is refused" rc=2 "$(run "cat > d/n.md <<${Q}EOF${Q}
$NOTE
EOF
pip install flask")"
# A note the call then runs is a script: its install is read.
check "a script written as a note and run in the same call is refused" rc=2 "$(run "cat > d/s.sh <<${Q}EOF${Q}
pip install flask
EOF
bash d/s.sh")"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
