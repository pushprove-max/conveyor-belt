#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# bash-guardrails.sh's search rule resolves $HOME once per hook run (root_like, SEARCH_HOME). Bug it catches: a
# root_like() that resolved $HOME again on each call started one more realpath for each path and glob match of a
# search, and no case counted them. A realpath on PATH that logs each call stands in for the real one and hands on to
# it: no direct call can count the resolutions a hook run makes.
set -u
HOOK=$(cd "$(dirname "$0")/../../../conveyor/guards" && pwd)/bash-guardrails.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/bin" "$T/p/a" "$T/p/b" "$T/p/c"
git init -q "$T/p"
REAL=$(command -v realpath) || { echo "FAIL no realpath on PATH to hand on to"; exit 1; }
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\nexec "%s" "$@"\n' "$T" "$REAL" > "$T/bin/realpath"
chmod +x "$T/bin/realpath"
CMD='rg -n foo a b c'
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the hook's last input
jq -cn --arg c "$CMD" --arg d "$T/p" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' | said_tee \
  | (cd "$T/p" && HOME=$T/home PATH=$T/bin:$PATH CONVEYOR_HOOK_FIRE_LOG=/dev/null bash "$HOOK") > /dev/null 2>&1
rc=$?
n=$(grep -cxF -- "-m -- $T/home" "$T/calls" 2>/dev/null)
# rc 0: the three folders are bounded, so the hook judged each (root_like once a folder) and let the search run.
if [ "$rc" = 0 ] && [ "${n:-0}" = 1 ]; then echo "ok   one \$HOME resolution for $CMD"
else echo "FAIL $CMD: exit $rc (wanted 0), \$HOME resolved ${n:-0} times (wanted 1)$(said)"; exit 1; fi
