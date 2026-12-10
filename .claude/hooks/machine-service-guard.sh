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

. "${BASH_SOURCE[0]%/*}/lib/shell-words.sh" 2>/dev/null
type seg_words >/dev/null 2>&1 || { echo "BLOCKED: ${BASH_SOURCE[0]##*/} could not load .claude/hooks/lib/shell-words.sh, so it cannot tell a restart of conveyor-machine.service from a mention of one.
Instead: git checkout .claude/hooks/lib/shell-words.sh, then run the command again." >&2; exit 2; }

# runs <text>: 0 when one command of the text is systemctl, then a restart or stop verb, then (after other words or
# units) the unit, with or without .service. Each command is cut at ; & | and line ends, and read as bash reads its
# words, quotes removed: `systemctl --user 'restart' conveyor-machine` runs a restart. A word that is a command line of
# its own is read the same way: one given to ssh, to a shell's -c or to eval (run there), the words after ssh or eval
# joined with spaces (run there as one text; after ssh, only the words after its options and host, which it does not send), and
# one with a
# live $( ) or backtick of its own (run here; live_mask). Any other word is data, so a search for the text
# (git grep 'systemctl restart ...', or git grep -F '`systemctl restart ...`') passes, also beside a live $( ) in
# another word (git -C "$(git rev-parse --show-toplevel)" grep ...).
# The lines of a here-document body are read as commands too (bash <<'EOF' runs them), and heredoc_runs reads the
# text again for the substitutions that bash runs in an unquoted body.
runs() {
  local seg w i k sys verb shell masked
  local -a words live
  heredoc_runs "$1" && return 0
  while IFS= read -r -d '' seg; do
    mapfile -d '' -t words < <(seg_words "${seg:1}")
    # live[i]: word i as bash runs it, with each $ and backtick it does not run made a _ (live_mask).
    masked=$(live_mask "${seg:1}")
    mapfile -d '' -t live < <(seg_words "$masked")
    # live_mask keeps the words seg_words cuts; should the counts still differ, live[i] is not word i: each word is then
    # read as live when the command has a live one anywhere, so the guard refuses more, never less.
    if [ "${#live[@]}" != "${#words[@]}" ]; then
      live=()
      [[ $masked == *'$('* || $masked == *'`'* ]] && live=("${words[@]}")
    fi
    sys=0 verb=0 shell=0
    for i in "${!words[@]}"; do
      w=${words[i]}
      if [[ $w == *[[:space:]]* ]] && { [ "$shell" = 1 ] || [[ ${live[i]-} == *'$('* || ${live[i]-} == *'`'* ]]; }; then
        runs "$w" && return 0
      fi
      # ssh and eval join the words after them with spaces and give that text to a shell, which decodes it again
      # (`ssh devhost systemctl restart "\$'conveyor\x2dmachine.service'"`): that text is read as a command too.
      # Ssh keeps its own options and the host (`-i "/tmp/o'k"`) and sends only the words after them: a quote in a
      # word it keeps would hide the rest if read in the sent text. With an option ssh_kept does not know, the text
      # from each word after ssh to the end is read, so one of them is the text sent: it refuses more, never less.
      case ${w##*/} in
        eval) runs "${words[*]:i+1}" && return 0 ;;
        ssh)
          if k=$(ssh_kept "${words[@]:i+1}"); then runs "${words[*]:i+1+k}" && return 0
          else for ((k = i + 1; k < ${#words[@]}; k++)); do runs "${words[*]:k}" && return 0; done
          fi ;;
      esac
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
# ssh_kept <word>...: given the words after ssh, prints how many of them ssh keeps (its options, their values and the
# host) and does not send. Fails, with nothing printed, on an option that is not one of OpenSSH's. As OpenSSH does, it
# reads options again after the host (`ssh devhost -i "/tmp/o'k" systemctl ...`), unless the word just before the
# host is a -- (one that ends the options, or an option's value); a -- after the host ends them.
ssh_kept() {
  local n=0 o host=0 last=""
  while [ $# -gt 0 ]; do
    case $1 in
      --) if [ "$host" = 1 ]; then echo $((n + 1)); else echo $((n + 2)); fi; return 0 ;;
      -?*)
        o=${1#-}
        while [ -n "$o" ]; do
          case ${o:0:1} in
            [46AaCfGgKkMNnqsTtVvXxYy]) o=${o:1} ;;
            # An option with a value takes the rest of its word, or the next word when its word ends with it.
            [BbcDEeFIiJLlmOoPpQRSWw]) [ -n "${o:1}" ] || { shift; n=$((n + 1)); }; o="" ;;
            *) return 1 ;;
          esac
        done ;;
      # OpenSSH ends its options at the host when the last word it read before the host is --, also when that --
      # was an option's value (`ssh -i -- devhost -V` sends -V).
      *) [ "$host" = 0 ] || { echo "$n"; return 0; }
         [ "$last" != -- ] || { echo $((n + 1)); return 0; }
         host=1 ;;
    esac
    last=${1-}; shift; n=$((n + 1))
  done
  echo "$n"
}
# heredoc_runs <text>: 0 when the text may hold an unquoted here-document, has a $( ) or backtick, and runs a restart
# or stop (runs) when read with each $'...' decoded and every ' and " taken off. In an unquoted body bash runs $( ) and
# backticks with quotes round them as plain text, so the quotes cannot be trusted there. The guard does not find where
# a body starts or ends (bash joins a line that ends in \ to the next one, and a ) can end a case pattern, not the
# $( )): any << whose end word has no quote or \, also one in quotes or a comment, makes the guard read the whole text
# this way. It refuses more, never less: a search for the restart text next to such a here-document is refused too.
heredoc_runs() {
  # Bash joins a line that ends in \ to the next one before it reads an opener, so `<\` then `<EOF` opens one too. In a
  # comment it joins nothing, so `# <\` then `<<EOF` opens one as written, and `# <\`, `<\`, `<EOF` opens one too, as
  # the lines after the comment join: the guard reads the text as written, with every line joined, and with the lines
  # joined except where the line has a # at the start of a word (it may be a comment).
  local j=${1//$'\\\n'/} c="" cur="" line s t rest d open re
  local -a texts=("$1") lines
  mapfile -t lines <<<"$1"
  for line in "${lines[@]}"; do
    cur+=$line
    if [[ $cur == *\\ && ! $cur =~ (^|[[:space:]\;\&\|\(\)])\# ]]; then cur=${cur%\\}; continue; fi
    c+=$cur$'\n' cur=""
  done
  c+=$cur
  [ "$j" = "$1" ] || texts+=("$j")
  [ "$c" = "$1" ] || [ "$c" = "$j" ] || [ "$c" = "$1"$'\n' ] || texts+=("$c")
  for s in "${texts[@]}"; do
    [[ $s == *'<<'* && ($s == *'$('* || $s == *'`'*) ]] || continue
    rest=$s open=0
    while [[ $rest =~ (^|[^\<])\<\<-?[[:space:]]*([^[:space:]\<\>\;\&\|\(\)]+)(.*)$ ]]; do
      rest=${BASH_REMATCH[3]}
      [[ ${BASH_REMATCH[2]} == *[\'\"\\]* ]] || { open=1; break; }
    done
    [ "$open" = 1 ] || continue
    # The last $'...' first; each pass makes the text shorter, so the loop ends.
    t=$s re="^(.*)\\\$'(([^'\\\\]|\\\\.)*)'(.*)\$"
    while [[ $t =~ $re ]]; do printf -v d '%b' "${BASH_REMATCH[2]}"; t=${BASH_REMATCH[1]}$d${BASH_REMATCH[4]}; done
    t=${t//[\'\"]/}
    # A text with no quotes to take off and no lines to join reads the same both ways, and runs has read it already.
    [ "$t" != "$1" ] && runs "$t" && return 0
  done
  return 1
}
# live_mask <command>: prints the command with each $ and backtick that bash does not run as written made a _: one in
# single quotes, one after a backslash, and one in the text of a $'...' (its escapes can make a backtick), which is
# written as that text decoded (as seg_words decodes it), in single quotes. A $( ) or backtick outside those runs (one
# in double quotes too) and stays. seg_words takes the quotes off, so a word alone cannot tell `\`` or '`' (data that
# bash passes on) from a live backtick; each change keeps one byte that is no quote, space, \, digit, & or > (none of
# which seg_words cuts a word by), so seg_words cuts the masked text into the same words, and word i holds a live one
# only when bash runs one there: a live $( ) in one word makes no other word a command.
live_mask() {
  local t=$1 q="" i c d out="" SW_RAW SW_END
  for ((i = 0; i < ${#t}; i++)); do
    c=${t:i:1}
    if [ "$q" = "'" ]; then [ "$c" != "'" ] || q=""
    elif [ "$c" = '\' ]; then out+=$c; i=$((i + 1)); c=${t:i:1}
    else
      case $c in
        '"') if [ "$q" = '"' ]; then q=""; else q='"'; fi ;;
        "'") [ -n "$q" ] || q="'" ;;
        # The $'...' text up to its closing quote, as seg_words reads it (sw_ansi, lib/shell-words.sh).
        '$') if [ "${t:i+1:1}" = "'" ] && [ -z "$q" ]; then
               sw_ansi "$t" "$i"; d=${SW_RAW@E}; out+=$(shq "${d//[\$\`]/_}"); i=$SW_END; continue
             fi ;;
      esac
      out+=$c; continue
    fi
    case $c in '`'|'$') c=_ ;; esac
    out+=$c
  done
  printf '%s' "$out"
}
# Bash joins a line that ends in \ to the next one (`conveyor-\` then `machine.service`), here and in a command it
# runs, but not in single quotes: the guard reads the text both as written and with each such join made, so it refuses
# more, never less.
JOINED=${CMD//$'\\\n'/}
runs "$CMD" || { [ "$JOINED" != "$CMD" ] && runs "$JOINED"; } || exit 0

printf '%s\n' \
  "BLOCKED: do not restart or stop conveyor-machine.service with systemctl. It ends every project's card sessions mid-step." \
  "Instead: run conveyor.sh machine-restart on that machine. It waits until each project's cards are done, then restarts the service." >&2
exit 2
