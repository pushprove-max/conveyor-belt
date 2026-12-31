# SPDX-License-Identifier: Apache-2.0
# Run a single lane probe without letting a stuck child hold the terminal open.
laneprobe() { # <lane> <step> <command...>
  local reason rc
  reason=$(timeout -k 2 15 "${@:3}" 2>&1) || {
    rc=$?
    case $rc in
      124 | 137) echo "conveyor: $1 self-check $2 timed out after 15 seconds" >&2 ;;
      *) echo "conveyor: $1 self-check $2 failed: ${reason//$'\n'/ } (exit $rc)" >&2 ;;
    esac
    return 1
  }
  [ "$2" = reviewer ] || [ -z "$reason" ] || echo "$reason" >&2
}
# The Conveyor plugin on in a lane of <main checkout> before Claude Code starts there (turn_on(), pylib/claudeplugin.py),
# or 1 with the reason said. The other CLIs do not use the plugin.
laneplugin() { # <cli> <lane> <main checkout>
  [ "$1" = claude ] || return 0
  python3 -IS -c '
import sys
sys.path.insert(0, sys.argv[1])
from pylib import claudeplugin
sys.exit(claudeplugin.main(sys.argv[2:]))
' "${BASH_SOURCE[0]%/*}/.." "$2" "$3"
}
