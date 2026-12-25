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
