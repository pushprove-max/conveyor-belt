#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# test-changed.sh selects spdx.test.sh for a source file the change adds, with no pass of it on record. Bug it catches:
# a full-suite run (test-full.sh) runs spdx.test.sh with no trace, so no pass names its inputs, and no map, link or
# name selected it for a new file: a staged hooks/new.sh with no SPDX line ran no test that fails on it.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# The scratch test-changed.sh runs the engine's pylib.testsel (tsel): the scratch checkout holds no pylib/.
export CONVEYOR_TESTSEL_CODE=${HERE%/*}/conveyor
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
unset CONVEYOR_TEST_LOG CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_FILE CONVEYOR_TEST_FILELIST BASH_ENV CONVEYOR_TEST_RERUN
fails=0

# A scratch repo: the real script, an empty engine map, a tracked tool/s.sh with a test named after it, and a
# spdx.test.sh stub; each test writes its name to ran. No test log folder: no pass is on record.
R=$T/r; mkdir -p "$R/.conveyor" "$R/tool"
cp "$HERE/test-changed.sh" "$HERE/funcs.awk" "$HERE/test-share.sh" "$HERE/lint-shell.sh" "$R/.conveyor/"
: > "$R/.conveyor/test-lint.sh"; : > "$R/.conveyor/no-browser-tests.sh"; : > "$R/.conveyor/no-records-split.sh"
mkdir -p "$R/conveyor/lib" && cp "$HERE/../conveyor/lib/code.awk" "$R/conveyor/lib/"
printf '%s\n' '{"outside": "conveyor/README.md"}' '{"outside": "conveyor/lib/code.awk"}' > "$R/.conveyor/engine-areas.json"
printf '#!/usr/bin/env bash\n# SPDX-License-Identifier: Apache-2.0\necho s\n' > "$R/tool/s.sh"
echo 'echo s >> "$(dirname "$0")/../ran"' > "$R/tool/s.test.sh"
echo 'echo spdx >> "$(dirname "$0")/ran"' > "$R/spdx.test.sh"
echo ran > "$R/.gitignore"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init
# ran: what one run ran, sorted (its output in $T/out).
ran() { rm -f "$R/ran"; (cd "$R" && bash .conveyor/test-changed.sh) > "$T/out" 2>&1; sort "$R/ran" 2>/dev/null | paste -sd' ' -; }

# A new shell file with no SPDX line, staged: spdx.test.sh.
mkdir -p "$R/hooks"; echo 'echo new' > "$R/hooks/new.sh"; git -C "$R" add hooks/new.sh
got=$(ran)
[ "$got" = spdx ] && echo "ok - a staged new shell file selects spdx.test.sh with no pass on record" \
  || { echo "not ok - staged hooks/new.sh: ran '$got', not 'spdx': $(cat "$T/out")"; fails=1; }
# The list mode hands the loop the same test (CONVEYOR_TEST_ALSO). Bug it catches: the loop takes a file the list
# mode selects into a card's list only from that file, a map or a link, so a card's Test step ran no spdx.test.sh.
rm -f "$T/also"; (cd "$R" && CONVEYOR_TEST_LIST=$T/list CONVEYOR_TEST_ALSO=$T/also bash .conveyor/test-changed.sh) > "$T/out" 2>&1
got=$(cat "$T/also" 2>/dev/null)
[ "$got" = spdx.test.sh ] && echo "ok - the list mode hands the loop spdx.test.sh for a staged new shell file" \
  || { echo "not ok - staged hooks/new.sh, CONVEYOR_TEST_LIST and CONVEYOR_TEST_ALSO set: the file of CONVEYOR_TEST_ALSO holds '$got', want 'spdx.test.sh': $(cat "$T/out")"; fails=1; }

# A new file with no extension that starts with a shebang, staged alone: spdx.test.sh (bug it catches: a script
# with no extension is a source file spdx.test.sh checks, found by its first line).
git -C "$R" rm -rq --cached hooks && rm -rf "${R:?}/hooks"
mkdir -p "$R/bin"; printf '#!/bin/sh\necho t\n' > "$R/bin/tool"; git -C "$R" add bin/tool
got=$(ran)
[ "$got" = spdx ] && echo "ok - a staged new script with no extension selects spdx.test.sh" \
  || { echo "not ok - staged bin/tool alone: ran '$got', not 'spdx': $(cat "$T/out")"; fails=1; }

# A change to a tracked source file and a new page alone: no spdx.test.sh (a file that is not new, or not source).
git -C "$R" rm -rq --cached bin && rm -rf "${R:?}/bin"
echo more >> "$R/tool/s.sh"; echo '# Notes' > "$R/notes.md"; git -C "$R" add notes.md
got=$(ran)
[ "$got" = s ] && echo "ok - a changed tracked source file and a new page do not select spdx.test.sh" \
  || { echo "not ok - tool/s.sh changed and notes.md added: ran '$got', not 's': $(cat "$T/out")"; fails=1; }
exit $fails
