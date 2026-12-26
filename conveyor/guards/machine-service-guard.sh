#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Outside Research and Fast lanes, this Bash hook refuses a restart or stop of conveyor-machine.service by
# systemctl, here or in a command sent to another machine (ssh <host> '...'). Such a restart ends every project's card
# sessions mid-step; conveyor.sh machine-restart waits until each project's cards are done, then restarts it.
# A look at the service (systemctl --user is-active or status) passes.
#
# Self-test: bash .claude/hooks/__tests__/machine-service-guard.test.sh
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
CMD=$(jq -r '.tool_input.command // empty' <<<"$INPUT" 2>/dev/null)
# The quick check (shared with guard-dispatch.sh in lib/fast-screen.sh) lets a command pass before it is read only when
# no shell, here or over ssh, can make either name from it. Missing, fall through to the full check below.
. "${BASH_SOURCE[0]%/*}/lib/fast-screen.sh" 2>/dev/null
if type fast_machine_service >/dev/null 2>&1; then
  fast_machine_service "$CMD" && exit 0
  [ -z "$FAST_PLAIN" ] || [[ $FAST_PLAIN == *conveyor-machine* ]] || exit 0
fi
if [[ -z ${CONVEYOR_CARD:-} ]]; then
  case ${CONVEYOR_LANE:-} in research|fast) exit 0 ;; esac
  root=${CONVEYOR_PROJECT_DIR:-${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}}
  [[ -n $root && ${CONVEYOR_RESEARCH_REPORTS:-} == "$root/"* ]] && exit 0
  . "${BASH_SOURCE[0]%/*}/../foreman/lanefast.sh" || exit 2
  lanefastmain "$root" >/dev/null && exit 0
fi
. "${BASH_SOURCE[0]%/*}/lib/cmd-reader.sh" || exit 2

refuse() {
  printf '%s\n' \
    "BLOCKED: do not restart or stop conveyor-machine.service with systemctl. It ends every project's card sessions mid-step." \
    "Instead: run conveyor.sh machine-restart on that machine. It waits until each project's cards are done, then restarts the service." >&2
  exit 2
}

runs() {
  local kind argc w sys verb
  local -a argv
  local action='(restart|try-restart|reload-or-restart|try-reload-or-restart|stop)'
  local CMD_INVOKE_RE
  local args='[^;)]*'
  while IFS= read -r -d '' kind && IFS= read -r -d '' argc; do
    mapfile -d '' -n "$argc" -t argv
    case $kind in
      raw)
        printf 'BLOCKED: cannot check the machine service command: %s\n' "${argv[0]}" >&2
        return 2 ;;
      code)
        # Check process calls, not searches, print statements or unrelated lines.
        cmd_invoke_re "${argv[0]}"
        while IFS= read -r w; do
          [[ $w =~ ($CMD_INVOKE_RE)${args}systemctl[^[:alnum:]_]${args}${action}[^[:alnum:]_]${args}conveyor-machine(\.service)?([^[:alnum:]_.-]|$) ]] && refuse
        done <<<"${argv[1]}"
        continue ;;
    esac
    # A wrapper or an ssh option the reader does not know can precede systemctl.
    sys=0 verb=0
    for w in "${argv[@]}"; do
      if ((verb)) && [[ $w == conveyor-machine || $w == conveyor-machine.service ]]; then refuse
      elif ((sys)) && [[ $w =~ ^$action$ ]]; then verb=1
      elif [[ ${w##*/} == systemctl ]]; then sys=1 verb=0
      fi
    done
  done
  return 0
}

cmd_read "$CMD" | runs || exit 2
