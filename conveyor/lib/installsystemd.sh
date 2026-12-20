# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/install.sh: probes a working systemd --user manager and prints foreground commands when absent.

# Probes a working systemd --user manager via dashboard_term_service.sh's shared term_systemd_ok().
# Returns 0 on Darwin (no systemd --user manager) or when available, 1 when absent, or 2 (with an error printed)
# if the helper script is missing. Respects CONVEYOR_HOST_OS like host_os() and term_host_os().
systemd_user_ok() {
  [ "${CONVEYOR_HOST_OS:-$(uname -s)}" != Darwin ] || return 0
  local svc=${HERE%/*}/.claude/scripts/dashboard_term_service.sh
  [ -f "$svc" ] || { echo "conveyor: systemd probe helper missing: $svc" >&2; return 2; }
  # shellcheck source=/dev/null # resolved relative to $HERE at runtime
  (set --; . "$svc" && term_systemd_ok)
}
# Prints the foreground conveyor-term command when terminal mode is enabled, or a policy error note.
nosystemd_term_cmd() { # <dashboard_term_service.sh>
  local svc=$1 tf mode rc=0 qsvc
  declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh" || return 0
  tf=$(termpolicy) || { echo "conveyor: could not resolve terminal policy path; run conveyor.sh doctor before starting conveyor-term" >&2; return 0; }
  mode=$(termmode "$tf") || rc=$?
  if [ "$rc" = 2 ]; then
    echo "conveyor: could not check terminal policy $tf without jq; install jq and run conveyor.sh doctor before starting conveyor-term" >&2
  elif [ "$rc" != 0 ]; then
    echo "conveyor: could not read terminal policy $tf${mode:+ ($mode)}; run conveyor.sh doctor before starting conveyor-term" >&2
  elif [ "$mode" != off ]; then
    printf -v qsvc '%q' "$svc"
    echo "  $(printf %q "$BASH") $qsvc run  # conveyor-term" >&2
  fi
}
# Prints foreground replacement commands when systemd --user is absent.
nosystemd_hint() { # <repo> <machine_code> <board_script> <term_svc>
  local repo=$1 code=$2 board_s=$3 term_s=$4 dash_svc=${HERE%/*}/.claude/scripts/dashboard_service.sh qbash qcode board_cmd
  [ -f "$dash_svc" ] || { echo "conveyor: board foreground helper missing: $dash_svc" >&2; return 2; }
  printf -v qbash '%q' "$BASH"
  # shellcheck source=/dev/null # resolved relative to $HERE at runtime
  board_cmd=$(set --; . "$dash_svc" && board_fg_cmd "$repo" "$board_s") || return 2
  echo "conveyor: systemd --user is not available; no service was stopped or unit written" >&2
  echo "conveyor: run these in the foreground instead:" >&2
  if [ -n "$code" ]; then
    printf -v qcode '%q' "$code"
    echo "  conveyor machine  # or: $qbash $qcode machine" >&2
  fi
  echo "  $board_cmd" >&2
  nosystemd_term_cmd "$term_s"
}
