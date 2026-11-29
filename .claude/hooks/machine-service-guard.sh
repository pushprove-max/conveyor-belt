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
[[ $CMD == *systemctl* && $CMD == *conveyor-machine* ]] || exit 0

. "${BASH_SOURCE[0]%/*}/lib/shell-words.sh" 2>/dev/null
type seg_words >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load .claude/hooks/lib/shell-words.sh, so it cannot tell a restart of conveyor-machine.service from a mention of one.
Instead: git checkout .claude/hooks/lib/shell-words.sh, then run the command again." >&2; exit 2; }

# runs <text>: 0 when one command of the text is systemctl, then a restart or stop verb, then (after other words or
# units) the unit, with or without .service. Each command is cut at ; & | and line ends, and read as bash reads its
# words, quotes removed: `systemctl --user 'restart' conveyor-machine` runs a restart. A word that is a command line of
# its own is read the same way: one given to ssh, to a shell's -c or to eval (run there), and one with $( ) or
# backticks (run here) when the command has a live one (live_sub). Any other word is data, so a search for the text
# (git grep 'systemctl restart ...', or git grep -F '`systemctl restart ...`') passes.
runs() {
  local seg w sys verb shell live
  local -a words
  while IFS= read -r -d '' seg; do
    mapfile -t words < <(seg_words "${seg:1}")
    sys=0 verb=0 shell=0 live=0
    live_sub "${seg:1}" && live=1
    for w in "${words[@]}"; do
      if [[ $w == *[[:space:]]* ]] && { [ "$shell" = 1 ] || { [ "$live" = 1 ] && [[ $w == *'$('* || $w == *'`'* ]]; }; }; then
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
  done < <(split_search_segments "$1" '\0')
  return 1
}
# live_sub <command>: 0 when bash runs a $( ) or backtick substitution of the command as written: one outside single
# quotes and $'...' with no backslash before it (one in double quotes runs). seg_words takes the quotes off, so a word
# alone cannot tell `\`` or '`' (data that bash passes on) from a live backtick.
live_sub() {
  local t=$1 q="" i c n
  for ((i = 0; i < ${#t}; i++)); do
    c=${t:i:1} n=${t:i+1:1}
    if [ "$q" = "'" ]; then [ "$c" != "'" ] || q=""; continue; fi
    if [ "$q" = "\$'" ]; then if [ "$c" = '\' ]; then i=$((i + 1)); elif [ "$c" = "'" ]; then q=""; fi; continue; fi
    case $c in
      '\') i=$((i + 1)) ;;
      '`') return 0 ;;
      '$') if [ "$n" = '(' ]; then return 0; elif [ "$n" = "'" ] && [ -z "$q" ]; then q="\$'" i=$((i + 1)); fi ;;
      '"') if [ "$q" = '"' ]; then q=""; else q='"'; fi ;;
      "'") [ -n "$q" ] || q="'" ;;
    esac
  done
  return 1
}
runs "$CMD" || exit 0

printf '%s\n' \
  "BLOCKED: do not restart or stop conveyor-machine.service with systemctl. It ends every project's card sessions mid-step." \
  "Instead: run conveyor.sh machine-restart on that machine. It waits until each project's cards are done, then restarts the service." >&2
exit 2
