#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Board's folder, named as the plugin's dashboard.sh names its OUT, from the Board job installed on this
# machine (`dashboard.sh --install`: the Mac's launchd plist, else the systemd user unit): the job's script and the
# overrides the job keeps, never this session's. The job's CONVEYOR_DASHBOARD_DIR; else the external Board folder
# that the engine beside the Board's files (`conveyor.sh state-dir --dashboard`, or `dashboard/` from `state-dir` on
# an older engine) gives for the Board's primary checkout: the job's CONVEYOR_MAIN, else the git common dir of the
# Board's scripts folder. Not this session's checkout: a Board run from the plugin's checkout keeps its feed in that
# checkout's Board folder. Prints the folder; exits 4 when it cannot be named.
# Keep in step with dashboard.sh's PP_MAIN, OUT and install.
# Invoked by hooks/units.tsx, desktop/units-mcp/server.py (bundled into conveyor-units.mcpb by desktopbundle()), and
# board_feed_ in conveyor/guards/lib/board-open.sh.
# With the argument service it prints the job's script (its dashboard.sh) in place of the folder, exit 4 with none:
# board_service_ in conveyor/guards/lib/board-open.sh, for shotsboards in conveyor/commands/shots.sh.
cfg=${XDG_CONFIG_HOME-}
[ -n "$cfg" ] || cfg=$HOME/.config
unset CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN XDG_CONFIG_HOME XDG_DATA_HOME
keys='CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN XDG_CONFIG_HOME XDG_DATA_HOME'
if [ "$(uname -s)" = Darwin ]; then
  j=$HOME/Library/LaunchAgents/com.conveyor.dashboard.plist
  s=$(plutil -extract ProgramArguments.1 raw -o - "$j" 2>/dev/null) || exit 4
  for k in $keys; do v=$(plutil -extract "EnvironmentVariables.$k" raw -o - "$j" 2>/dev/null) && export "$k=$v"; done
else
  j=$cfg/systemd/user/dashboard.service
  s=$(sed -n 's/^ExecStart="[^"]*" "\(.*\)" --loop$/\1/p' "$j" 2>/dev/null)
  for k in $keys; do v=$(sed -n "s/^Environment=\"$k=\(.*\)\"\$/\1/p" "$j" 2>/dev/null) && [ -n "$v" ] && export "$k=$v"; done
fi
[ "${1-}" != service ] || { [ -n "$s" ] || exit 4; printf '%s\n' "$s"; exit 0; }
[ -z "${CONVEYOR_DASHBOARD_DIR-}" ] || { printf '%s\n' "$CONVEYOR_DASHBOARD_DIR"; exit 0; }
case $s in /*/scripts/dashboard.sh) h=$(dirname "$s") ;; *) exit 4 ;; esac
m=${CONVEYOR_MAIN-}
if [ -z "$m" ]; then
  m=$(git -C "$h" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  case $m in */.git) m=$(dirname "$m") ;; *) exit 4 ;; esac
fi
eng=$(dirname "$(dirname "$h")")/conveyor
if grep -q -- --dashboard "$eng/commands/state-dir.sh" 2>/dev/null; then
  d=$(CONVEYOR_MAIN=$m bash "$eng/conveyor.sh" state-dir --dashboard 2>/dev/null) && [ -n "$d" ] || exit 4
  printf '%s\n' "$d"
else
  d=$(CONVEYOR_MAIN=$m bash "$eng/conveyor.sh" state-dir 2>/dev/null) && [ -n "$d" ] || exit 4
  printf '%s/dashboard\n' "$d"
fi
