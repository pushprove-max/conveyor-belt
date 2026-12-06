#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Approve and Decline run their script in a bare ssh shell on the host: on macOS that shell can lack Homebrew's
# folders on PATH, where the jq the waiting gate reads health with and the gh that approve reads the issue with are.
# Each script takes the engine's PATH (p_path in conveyor/lib/portable.sh) first. Here the host's p_path is a stub that
# adds the one folder with jq and gh (Homebrew's, on a Linux test machine), and the script runs with a PATH that has
# neither. Bug each case catches: a waiting issue or card said not to be waiting, and nothing done, as the bare jq
# was not found; or a gate that, with jq found, lets through an issue that is not waiting.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
CARD=c20261130T101010-sample-0
# The host's main: a conveyor.sh that records its calls and answers health, the pack reader, and the stub p_path.
mkdir -p "$T/main/conveyor/lib" "$T/sys" "$T/brew"
cat > "$T/main/conveyor/conveyor.sh" <<EOF
[ "\$1" != health ] || { printf '%s\n' '{"waiting":[{"issue":12,"card":"c1"},{"issue":0,"card":"$CARD"}],"before":[]}'; exit 0; }
[ "\$1" != gh-write ] || while read -r _; do :; done
# The owner's shut lands while the approval line's edit (gh-write, or cardyes for a card with no issue) is in flight:
# the retry that follows gives back nothing when it is told the approved card (CONVEYOR_RETRYYES), as retryagain() of
# retry.sh refuses a card that no longer waits for the yes (its own guard, tested in conveyor/tests/needsyes.test.sh).
case \$1 in gh-write|cardyes) [ ! -e "$T/shutnow" ] || : > "$T/shut" ;; esac
[ "\$1" != retry ] || [ ! -e "$T/shut" ] || [ -z "\${CONVEYOR_RETRYYES:-}" ] || { echo "conveyor: card \$CONVEYOR_RETRYYES no longer waits for your yes" >&2; exit 1; }
printf '%s\n' "\${CONVEYOR_RETRYYES:+yes=\$CONVEYOR_RETRYYES }\$*" >> "$T/calls"
EOF
printf '%s\n' 'echo Quinn' > "$T/main/conveyor/lib/pack.sh"
printf 'p_path() { PATH=%s:$PATH; export PATH; }\n' "$T/brew" > "$T/main/conveyor/lib/portable.sh"
# stub: the issue's body that approve reads with gh; only on the PATH p_path gives.
printf '%s\n' '#!/bin/sh' 'echo "the body"' > "$T/brew/gh"
chmod +x "$T/brew/gh"
ln -s "$(type -P jq)" "$T/brew/jq"
ln -s "$(command -v bash)" "$T/sys/bash"
# script <action> <args...>: the script control_script builds for the host main, one argument a line in.
script() {
  "$PY" -I - "$HERE/.." "$T/main" "$@" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
print(ds.control_script(sys.argv[3], sys.argv[4:], sys.argv[2], '2026-11-30', None, 'u'))
PYEOF
}
fails=0
# run <case> <want exit> <want calls> <action> <args...>: the script under a PATH with bash only (no jq, no gh).
run() {
  local case=$1 want=$2 calls=$3 s rc got
  shift 3
  s=$(script "$@") || { echo "FAIL [$case]: control_script $* failed" >&2; fails=$((fails + 1)); return; }
  rm -f "$T/calls" "$T/shut"
  env -i PATH="$T/sys" "$T/sys/bash" -c "$s" > "$T/out" 2>&1; rc=$?
  got=$(tr '\n' , 2>/dev/null < "$T/calls")
  [ "$rc" = "$want" ] && [ "$got" = "$calls" ] && return 0
  echo "FAIL [$case]: control $*: want exit $want and calls '$calls', got exit $rc and calls '$got'; said: $(cat "$T/out")" >&2
  fails=$((fails + 1))
}
run approve_waiting_issue 0 'gh-write issue edit 12 --body-file -,yes=c1 retry 12,' approve 12
run decline_waiting_issue 0 'retry 12,control hold 12,' decline 12
run approve_waiting_card_by_id 0 "cardyes $CARD Visible change approved: Quinn, 2026-11-30 (Board user u),yes=$CARD retry $CARD," approve "$CARD"
run approve_issue_not_waiting 2 '' approve 13
# Bug each catches (review F2): the approve script ran a plain retry after the approval line's edit, so a card the
# owner shut while that edit was in flight was given back. Now the retry names the approved card and gives back nothing.
: > "$T/shutnow"
run approve_issue_shut_in_edit 1 'gh-write issue edit 12 --body-file -,' approve 12
run approve_card_shut_in_edit 1 "cardyes $CARD Visible change approved: Quinn, 2026-11-30 (Board user u)," approve "$CARD"
rm -f "$T/shutnow"
[ "$fails" = 0 ] || exit 1
echo 'dashboard-server-yespath: 6 passed'
