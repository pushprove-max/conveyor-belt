#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-cause-rest.sh: how the filing hook reads a curl or wget post to an issues list (issue_files and filing_part of
# filing-cause.sh, which sources this file). Its name selects its tests (filing-cause-rest.test.sh) by its stem.
# rest_data <command>: the request bodies the first curl or wget command in the text that names an issues list (a word
# `[https://<host>[/api/v3]]/repos/<owner>/<repo>/issues`, as issue_files reads it) sends (RD_C: 1 when there is one,
# and the other values are 0 or empty when there is none). Its words are read as Bash reads them, outside `$(...)`
# (toplevel), up to the unquoted `;`, `&`, `|`, newline or `)` that ends it: a quoted option (`'-d'`) is the option,
# and an option written in a title (`-d '{"title":"Explain the -G flag"}'`) is text. RD_N: how many bodies are written in the command (`-d`, `--data`,
# `--data-raw`, `--data-binary`, `--data-ascii`, `--json`, wget's `--post-data`), RD_F: how many are read from a file or
# stdin (`-d @x.json`, `-d -`) or are empty, RD_G: 1 when `-G` or `--get` sends them as a query (a read), RD_V: the last
# body written in the command, as Bash reads it. Always 0.
RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V=''
rest_data() {
  local -x LC_ALL=C
  local r d k='' u=0
  # A word: parts with no unquoted blank and no unquoted character that ends a word.
  local w="^(\\\$'([^'\\\\]|\\\\.)*'|'[^']*'|\"([^\"\\\\]|\\\\.)*\"|\\\\.|[^[:space:]'\"\\\\;&|<>()\`])+"
  local il='^(https?://[^/[:space:]]+(/api/v3)?)?/?repos/[^/[:space:]]+/[^/[:space:]]+/issues([^/[:alnum:]_.-]|$)'
  RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V=''
  r=$(toplevel "$1")
  while [ -n "$r" ]; do
    if [[ $r =~ ^[[:blank:]]+ ]]; then r=${r:${#BASH_REMATCH[0]}}; continue; fi
    if ! [[ $r =~ $w ]]; then
      # The command ends: when it names no issues list (a post to one issue), the next curl or wget is read.
      if [ "$RD_C" = 1 ] && [[ ${r:0:1} == [$'\n'\;\&\|\)] ]]; then
        [ "$u" = 0 ] || break
        RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V='' k=''
      fi
      r=${r:1}; continue
    fi
    d=${BASH_REMATCH[0]} r=${r:${#BASH_REMATCH[0]}}
    [[ $d != *[\"\'\\]* ]] || d=$(shell_word "$d")
    if [ "$RD_C" = 0 ]; then
      [[ $d == curl || $d == wget || $d == */curl || $d == */wget ]] && RD_C=1
      continue
    fi
    if [ -n "$k" ]; then k=''; rest_word "$d"; continue; fi
    [[ ! $d =~ $il ]] || u=1
    case $d in
      -G | --get) RD_G=1 ;;
      -d | --data | --data-raw | --data-binary | --data-ascii | --json | --post-data) k=1 ;;
      --data=* | --data-raw=* | --data-binary=* | --data-ascii=* | --json=* | --post-data=*) rest_word "${d#*=}" ;;
      -d?*) rest_word "${d#-d}" ;;
    esac
  done
  # A body option with no word after it sends no body written in the command.
  [ -z "$k" ] || RD_F=$((RD_F + 1))
  [ "$u" = 1 ] || RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V=''
  return 0
}
# rest_word <body>: counts one body of rest_data: in RD_F when it is empty or read from a file or stdin, else in RD_N
# (and RD_V).
rest_word() {
  if [ -z "$1" ] || [ "$1" = - ] || [[ $1 == @* ]]; then RD_F=$((RD_F + 1)); else RD_N=$((RD_N + 1)) RD_V=$1; fi
}
# rest_body: prints the issue body of the one body written in the command rest_data read, its JSON `body` string, as
# GitHub reads it; nothing for two bodies (curl joins them with `&`, which is no JSON), for one that is no JSON object,
# and for one with no string `body`: the checks then find no benefit line and no Done-when section.
rest_body() {
  [ "$RD_N" = 1 ] && [ "$RD_F" = 0 ] || return 0
  jq -r 'if type == "object" and (.body | type) == "string" then .body else "" end' <<<"$RD_V" 2>/dev/null || :
}
# rest_post: 0 when the command rest_data read posts a body written in it: one or more bodies, none from a file or stdin,
# and no `-G` or `--get`. issue_files reads a curl or wget command by its body options only (its `-f`, fail, or `-F`,
# form, is no gh api field); the issues list is the path `/issues` with no `/`, word character, `.` or `-` after it, as
# files.jq reads it, so a query (`/issues?per_page=30`) is the list too. A body read from a file or stdin (`-d @x.json`,
# `-d -`) cannot be read, so issue_files holds that command and does not refuse it.
rest_post() { [ "$RD_N" -gt 0 ] && [ "$RD_F" = 0 ] && [ "$RD_G" = 0 ]; }
