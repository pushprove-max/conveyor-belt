#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# PreToolUse hook on Bash: refuses a restart or stop of the machine's Conveyor service (conveyor-machine.service) by
# systemctl, here or in a command sent to another machine (ssh <host> '...'). Such a restart ends every project's card
# sessions mid-step; conveyor.sh machine-restart waits until each project's cards are done, then restarts it.
# A look at the service (systemctl --user is-active or status) passes.
#
# Self-test: bash .claude/hooks/__tests__/machine-service-guard.test.sh
set -uo pipefail

INPUT=$(cat)
. "${BASH_SOURCE[0]%/*}/lib/hook-fire-log.sh" 2>/dev/null && hook_fire_log_arm "$INPUT"
CMD=$(jq -r '.tool_input.command // empty' <<<"$INPUT" 2>/dev/null)
# The quick check lets a command pass before it is read only when no shell, here or over ssh, can make either name
# from it. A text with a $ and a \ can hold a $'...' escape at any depth (`\$'conveyor\x2dmachine.service'` sent by
# ssh), so it is always read in full below. In any other text each quote, $, \ and line end is taken off, which joins
# `system'ctl'`, `conveyor"-"machine` and a name cut by \ and a line end; taking off a character only adds matches.
if [[ $CMD != *'$'* || $CMD != *'\'* ]]; then
  PLAIN=${CMD//[\'\"\$\\$'\n']/}
  [[ $PLAIN == *systemctl* && $PLAIN == *conveyor-machine* ]] || exit 0
fi
. "${BASH_SOURCE[0]%/*}/lib/shell-words.sh" || exit 2
. "${BASH_SOURCE[0]%/*}/lib/strip-quoted.sh" || exit 2

# Read command words separately in each segment. Only shell arguments are commands in their own right.
runs() {
  local seg w sys verb shell joined i
  local -a SEG_WORDS
  joined=${1//$'\\\n'/}
  while IFS= read -r -d '' seg; do
    seg_words_into "${seg:1}"
    sys=0 verb=0 shell=0
    for i in "${!SEG_WORDS[@]}"; do
      w=${SEG_WORDS[i]}
      # ssh and eval give their remaining words to another shell. A quote in an ssh option
      # value must not hide the command.
      if [[ $shell == 1 && $w == *systemctl* ]]; then
        runs "${SEG_WORDS[*]:i}" && return 0
      fi
      if [[ $shell == 1 && $w == *[[:space:]]* ]]; then
        runs "$w" && return 0
      fi
      case ${w##*/} in ssh|bash|sh|dash|zsh|ksh|eval|su) shell=1 ;; esac
      # seg_words keeps an input redirect in the word (`conveyor-machine.service</dev/null`), and bash still passes
      # the unit before it, so a `<` or `>` ends the unit here.
      if [ "$verb" = 1 ] && [[ $w =~ ^conveyor-machine(\.service)?[\)\`]*([\<\>].*)?$ ]]; then return 0
      elif [ "$sys" = 1 ] && [[ $w =~ ^(restart|try-restart|reload-or-restart|try-reload-or-restart|stop)$ ]]; then verb=1
      elif [[ $w =~ (^|[/\(\`{])systemctl$ ]]; then sys=1 verb=0
      fi
    done
  done < <(split_search_segments "$joined" '\0')
  return 1
}

# A comment ends at a newline even when its last character is a backslash.
if ! runs "$CMD"; then
  [[ $CMD == *'$('* || $CMD == *'`'* ]] || exit 0
  joined=$(sed -e '/^[[:blank:]]*#/d' <<<"$CMD")
  runs "$(strip_quoted "${joined//$'\\\n'/}" '' commands)" || exit 0
fi

printf '%s\n' \
  "BLOCKED: do not restart or stop conveyor-machine.service with systemctl. It ends every project's card sessions mid-step." \
  "Instead: run conveyor.sh machine-restart on that machine. It waits until each project's cards are done, then restarts the service." >&2
exit 2
