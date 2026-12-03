#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-cause-case.sh: FC_CASE, the awk function the filing hook's scanners (filing-cause.sh: uncommented, unquoted,
# toplevel and filing_cmd) read a `case` in a `$(...)` part with, and pipe_start, a scanner that reads it too
# (piped_from, which reads its place).
# filing-cause.sh sources this file. Its name selects its tests (filing-cause-case.test.sh) by its stem.
# FC_CASE: the awk function opencase(t): how many `case` words in the shell text t (a part read from its `(`, each quoted
# character made x) have no `esac` yet. While one is open, a `)` with no `(` ends a pattern (`case x in x) :;; esac`),
# not the part. It reads the text as Bash reads a case: a `case` where a command starts (s "c": after `;`, `&`, `|`,
# `(`, `)`, a line break or a word such as `then`), its word (s "cw"), `in` (s "in"), then the patterns (s "p" before a
# pattern list, "pw" before a pattern after `(` or `|`, "pl" after a pattern) up to `)`, then commands up to `;;`, `;&`
# or `;;&` (two operators, pv: the one before), where the patterns start again, or `esac`. A word in a pattern
# (`z|case)`) opens no case. A line continuation is taken out, as Bash joins the word (`ca\<newline>se` is `case`);
# another backslash pair is xx: in no keyword or operator. A substitution in a word (unsub: a `(` right after a word
# character, as in `$(printf x)` or `$((1 + 2))`, up to its own `)`: subend; or a backquote part) is made x, as it is
# part of one word, so `case $(printf x) in` has its word and then `in`. redirand(q, i): 1 when the `&` at i of q is
# part of a redirection (`2>&1`, `<&0`, `&>x`): the character after it is `>` or the one before it is `<` or `>`, with
# line continuations taken out, as Bash joins `2>\<newline>&1` into `2>&1`. redirbar(q, i): 1 when the `|` at i of q is
# the `|` of a `>|` redirection (`2>|x`, `>\<newline>|x` too), which ends no command: the character before it is `>`.
# In both, that `<` or `>` is no escaped one (unesc: an even run of backslashes before it), as `\>|` and `\>&` are a
# word, then a `|` or `&`, and `x\\>|y` has a literal backslash and then `>|`.
# shellcheck disable=SC2034 # read by the awk programs of filing-cause.sh
FC_CASE='function subend(t, i,  j, n, ch, dp, z) {
  n = length(t); dp = 0
  for (j = i + 1; j <= n; j++) {
    ch = substr(t, j, 1)
    if (ch == "`") { z = index(substr(t, j + 1), "`"); if (!z) return n; j += z }
    else if (ch == "(" && substr(t, j - 1, 1) !~ /[ \t\n;&|()]/) j = subend(t, j)
    else if (ch == "(") dp++
    else if (ch == ")") { if (dp) dp--; else if (!opencase(substr(t, i + 1, j - i - 1))) return j } }
  return n }
function unsub(t,  i, j, n, ch, o, w) {
  n = length(t); o = ""
  for (i = 1; i <= n; i++) {
    ch = substr(t, i, 1)
    if (ch == "`") { j = index(substr(t, i + 1), "`"); j = j ? i + j : n }
    else if (ch == "(" && i > 1 && substr(t, i - 1, 1) !~ /[ \t\n;&|()]/) j = subend(t, i)
    else { o = o ch; continue }
    w = substr(t, i, j - i + 1); gsub(/(.|\n)/, "x", w); o = o w; i = j }
  return o }
function opencase(t,  a, i, n, k, s, x, pv) {
  gsub(/\\\\/, "xx", t); gsub(/\\\n/, "", t); gsub(/\\./, "xx", t); t = unsub(t)
  gsub(/[;&|()\n]/, " & ", t); n = split(t, a, /[ \t]+/); k = 0; s = "c"; pv = ""
  for (i = 1; i <= n; i++) {
    x = a[i]; if (x == "") continue
    if (s == "cw") { if (x != "\n") s = "in" }
    else if (s == "in") { if (x == "in") s = "p"; else if (x != "\n") { k--; s = "w" } }
    else if (s == "p") { if (x == "esac") { k--; s = "w" } else if (x == "(") s = "pw"; else if (x !~ /^[;&\n]$/) s = "pl" }
    else if (s == "pw") s = "pl"
    else if (s == "pl") { if (x == "|") s = "pw"; else if (x == ")") s = "c" }
    else if (k && x ~ /^[;&]$/ && pv == ";") s = "p"
    else if (x ~ /^[;&|()\n]$/) s = "c"
    else if (s == "c" && x == "case") { k++; s = "cw" }
    else if (s == "c" && x == "esac" && k) { k--; s = "w" }
    else if (s != "c" || x !~ /^(if|then|else|elif|do|while|until|!|[{])$/) s = "w"
    pv = x }
  return k }
function redirand(q, i,  j) {
  for (j = i + 1; substr(q, j, 2) == "\\\n"; j += 2); if (substr(q, j, 1) == ">") return 1
  for (j = i - 1; j > 2 && substr(q, j - 1, 2) == "\\\n"; j -= 2); return substr(q, j, 1) ~ /[<>]/ && unesc(q, j) }
function redirbar(q, i,  j) {
  for (j = i - 1; j > 2 && substr(q, j - 1, 2) == "\\\n"; j -= 2); return substr(q, j, 1) == ">" && unesc(q, j) }
function unesc(q, j,  n) {
  for (n = 0; j - n > 1 && substr(q, j - n - 1, 1) == "\\"; n++); return n % 2 == 0 }'
# pipe_start <text> <at>: the place (in bytes) where the command that gives the command at <at> its stdin starts, printed:
# the command right before it in its pipeline, or the command at <at> itself when no command does. The text
# is the command with its here-document bodies and comments made spaces and its quoted text made x (unquoted of
# heredocs 2), so each place is the same place in the command. Only the command that pipes into the filing command
# (`cat <<EOF | gh issue create --body-file -`, `|&` too, also with a line break after the `|`) gives it its stdin: a `;`,
# `&`, `&&`, `||` or a line break before it ends the pipeline, so the here-document or here-string of an earlier
# command (`cat <<EOF; gh issue create ...`) is no body of the issue, nor is one of a command two steps back
# (`cat <<EOF | wc -l | gh ...`). That command gives its output only when its redirections are all `2>file`, `2>>file`
# or `2>&1`: any other `>` (`>x`, `&>x`, `>&2`, `1>x`, also in a part it holds) sends its output away from the pipe, so
# the command at <at> itself is printed (pb[d]). A `&` of a redirection (`2>&1`, `&>`) ends nothing. A `(...)` or a
# backquote part has its own pipelines: the one that holds the command starts no earlier than the part (b[d]: where its
# text starts; a `)` that ends a case pattern ends no part, opencase).
pipe_start() {
  local -x LC_ALL=C
  PS_Q=$1 PS_AT=$2 awk "$FC_CASE"'BEGIN {
    q = ENVIRON["PS_Q"]; at = ENVIRON["PS_AT"] + 0; d = 0; ps[0] = pp[0] = 0; nb = ""
    for (i = 1; i <= at; i++) {
      ch = substr(q, i, 1); nx = substr(q, i + 1, 1)
      if (ch == "\\") { i++; nb = "x"; continue }
      if ((ch == "`" && k[d] == "`") || (ch == ")" && d && k[d] == "(" && !opencase(substr(q, b[d], i - b[d])))) {
        if (ev[d]) bad[d - 1] = ev[d - 1] = 1
        d--; nb = ch; continue }
      if (ch == "(" || ch == "`") { k[++d] = ch; b[d] = i + 1; ps[d] = pp[d] = i; bad[d] = pb[d] = ev[d] = 0; nb = ch; continue }
      if (ch == ">") {
        if (substr(q, i - 1, 1) == "2" && substr(q, i - 2, 1) ~ /^[ \t\n;&|(]?$/ && (nx != "&" || substr(q, i + 1, 3) ~ /^&1([^0-9]|$)/)) { if (nx == ">") i++ }
        else { bad[d] = ev[d] = 1; if (nx == ">" || nx == "|") i++ }
        nb = ch; continue }
      if (ch == "|" && nx != "|") { if (nx == "&") i++; pp[d] = ps[d]; pb[d] = bad[d]; ps[d] = i; bad[d] = 0; nb = "|"; continue }
      if (ch == "&" && redirand(q, i)) { nb = ch; continue }
      if (ch == "\n" && nb == "|") continue
      if (ch == "|" || ch == "&" || ch == ";" || ch == "\n") { if (nx == ch && ch != "\n") i++; ps[d] = pp[d] = i; bad[d] = pb[d] = 0; nb = ch; continue }
      if (ch !~ /[ \t]/) nb = ch }
    print (pb[d] ? ps[d] : pp[d]) }'
}
# piped_from <text> <at> <body file> [<end>]: where the filing command's text is read from, printed: pipe_start's place
# when the command there gives the body as written, else <at>. That command's text is the body only when the filing
# command reads stdin as its body (<body file> is `-`: a `--body-file -` with no `< file`) and has no stdin redirection
# of its own (stdin_reds 0: no `<`, `<<` or `<<<`, nor one it cannot read; stdin_redirs none: `0>&3`, `<&3`, `0<x`; its
# text from <at> to <end>, the text's end by default, outside its `$(...)` and backquote parts: a title's
# `--title "$(cat <<EOF ...)"` gives gh no stdin), and the command is a bare `cat` whose words are all `-`,
# `2>file`, `2>>file`, `2>&1` and at most one here-document or here-string, in a `( )` or not: Bash gives stdin only
# the last one (`cat <<A <<B |` and `cat <<A | gh ... <<B` give B). Any other command (`wc -l <<EOF |`, `cat x.md
# <<EOF |`) or an inline body (`cat <<EOF | gh ... --body "It breaks."`) files other text.
piped_from() {
  local -x LC_ALL=C
  local q=$1 at=$2 ps w='[^][:space:]|;&()<>]+' o i
  o="([[:space:]]+(-|2>>?[[:space:]]*$w|2>&1))*" i="([[:space:]]+(<<-?[[:space:]]*$w|<<<[[:space:]]*$w)$o)?"
  local c="^[[:space:]]*[(]?[[:space:]]*cat$o$i"'[[:space:]]*[)]?[[:space:]]*[|]&?[[:space:]]*$' e=${4:-${#1}}
  ps=$(pipe_start "$q" "$at"); q=${q:ps:at-ps}; q=${q//$'\\\n'/}
  if [[ -z ${q//[[:space:]]/} ]] || { [ "$3" = - ] && [ "$(stdin_reds "$1" "$at" "$e")" = 0 ] && [[ $q =~ $c && -z $(stdin_redirs "$1" "$1" "$at" "$e") ]]; }; then echo "$ps"; else echo "$at"; fi
}
# own_heredoc <text> <at> <end> <body file>: whether gh reads the here-document of the filing command itself (its text
# from <at> to <end>, outside its `$(...)` and backquote parts; the text as piped_from is given it) as its body,
# printed: `none` when it has no `<<WORD` there, `body` when it has one and gh reads it (<body file> is `-`, and it is
# the only stdin redirection there, after a space), else `no`: gh files its inline body (`--body "It breaks." <<EOF`),
# Bash gives stdin only the last one (`<<GOOD <<BAD`, `<<A <<<b`, `< x.md <<A`), or it is not stdin (`3<<A`).
own_heredoc() {
  local -x LC_ALL=C
  local t p k n=0 bad=0
  t=$(toplevel "${1:$2:$3-$2}"); t=${t//$'\\\n'/}
  while [[ $t == *'<'* ]]; do
    p=${t%%'<'*} t=${t#*'<'} k='<'
    while [[ $t == '<'* ]]; do t=${t#'<'} k+='<'; done
    if [ "$k" = '<<' ] && [[ $t =~ ^-?[[:space:]]*[\'\"]?[A-Za-z_] ]]; then
      n=$((n + 1)); [[ $p == '' || $p == *[[:space:]] ]] || bad=1
    elif [[ $k != '<' || $t != '('* ]]; then bad=1; fi
  done
  if [ "$n" = 0 ]; then echo none; elif [ "$n" = 1 ] && [ "$bad" = 0 ] && [ "$4" = - ]; then echo body; else echo no; fi
}
# stdin_redirs <text> <unquoted text> <at> <end>: the redirections of stdin the command from <at> to <end> of the text
# has (outside its `$(...)` and backquote parts; the text with its here-document bodies made spaces, and its unquoted
# form, as own_heredoc is given it), printed one a line, each as written with up to 40 bytes of its word: each `<`,
# `<&`, `<>`, `<<WORD` and `<<<` with no fd number before it, or fd 0, and each `>`, `>>`, `>|` and `>&` of fd 0
# (`0>&3` copies fd 3 to stdin). A `<(...)`, a `>(...)` and a `\<` are no redirection, and one after another fd number
# (`3<<A`) is not stdin; one after a word that is not all digits (`-3<x`, `'3'<x`, `Fix\ 3<x`: an escaped blank is
# part of the word) is. A line continuation is no character (`<\` and `<<` on the next line are one `<<<`).
# filing_part refuses a body read from stdin when this prints two or more (FT_STDIN, unread_refusal).
stdin_redirs() {
  local -x LC_ALL=C
  # fd: a digit word; only a space, a tab, a newline or `;&|()` ends the word before it (a vertical tab does not).
  local h=${1:$3:$4-$3} t m i=0 n c k a w p fd=$'(^|[ \t\n;&|()])([0-9]+)$' wd='^[[:blank:]]*[^[:space:];&|()<>]*'
  t=$(toplevel "${2:$3:$4-$3}"); n=${#t} m=$t
  # m: t with each backslash pair but a line continuation made xx, so an escaped blank ends no word before an fd number.
  if [[ $t == *\\* ]]; then
    m=''
    while [ "$i" -lt "$n" ]; do
      c=${t:i:1}
      if [ "$c" != '\' ]; then m+=$c i=$((i + 1)); elif [ "${t:i+1:1}" = $'\n' ]; then m+=$'\\\n' i=$((i + 2)); else m+=xx i=$((i + 2)); fi
    done
    i=0
  fi
  while [ "$i" -lt "$n" ]; do
    c=${t:i:1}
    if [ "$c" = '\' ]; then i=$((i + 2)); continue; fi
    [[ $c == [\<\>] ]] || { i=$((i + 1)); continue; }
    p=${m:0:i}; p=${p//$'\\\n'/} a=$i k=''
    while [ "$i" -lt "$n" ]; do
      if [ "${t:i:1}" = "$c" ]; then k+=$c i=$((i + 1)); elif [ "${t:i:2}" = $'\\\n' ]; then i=$((i + 2)); else break; fi
    done
    [[ ${#k} == 1 && ${t:i:1} == '(' ]] && continue
    if [[ $p =~ $fd ]]; then w=${BASH_REMATCH[2]}; [[ $w =~ ^0+$ ]] || continue; a=$((a - ${#w})); elif [ "$c" = '>' ]; then continue; fi
    # The word: after the `&` or `>` of `<&` or `<>` (the `&` or `|` of `>&` or `>|`) and blanks, up to a blank or a character that ends a word; it is printed from <text>, with its quotes.
    [[ $k == '<' && ${t:i:1} == [\&\>] || $k == '>' && ${t:i:1} == [\&\|] ]] && i=$((i + 1)); [[ ${t:i} =~ $wd ]]
    i=$((i + ${#BASH_REMATCH[0]})); w=${h:a:i-a}; w=${w//$'\\\n'/}; w=${w//$'\n'/ }
    [ "${#w}" -le 40 ] || w="${w:0:40}..."
    printf '%s\n' "$w"
  done
}
# stdin_reds <text> <at> <end>: how many stdin redirections the filing command has (its text from <at> to <end>, outside
# its `$(...)` and backquote parts; the text as piped_from is given it), printed. It reads only `< file`, `<<WORD`,
# `<<-WORD` and `<<<word`, each at a word start (the text start, after a blank, or after a bare `-` word: `-<<<'x'`); a
# `<(...)` is none, and so is a `<` or `<<<` of another fd (`3< x`, `3<<<x`: Bash gives it no stdin). Any other `<`
# (`3<<A`, `<&3`, `<>x`, `x<y`, `<<$w`, `0<x`, `-3<x`) prints `odd`, as Bash may give stdin a text that
# this reader cannot name. Bash gives stdin only the last redirection, so a reader of the body gh takes from stdin
# reads it only when this prints 1, or 0 for a piped body.
stdin_reds() {
  local -x LC_ALL=C
  # fd: an fd number other than 0 as a word of its own (after the start or an unescaped blank: `Fix\ 3<x` is stdin).
  # Only a space, a tab and a newline end a Bash word; a vertical tab, form feed or carriage return is part of it.
  local t p k n=0 b=$' \t\n' fd
  fd="(^|^[$b]|[^\\\\][$b])0*[1-9][0-9]*\$"
  t=$(toplevel "${1:$2:$3-$2}"); t=${t//$'\\\n'/}
  while [[ $t == *'<'* ]]; do
    p=${t%%'<'*} t=${t#*'<'} k='<'
    while [[ $t == '<'* ]]; do t=${t#'<'} k+='<'; done
    [[ $k != '<' || $t != '('* ]] || continue
    [[ $p =~ $fd && ( $k == '<' && $t != [\&\>]* || $k == '<<<' ) ]] && continue
    if [[ $p == '' || $p == *[[:space:]] || $p == - || $p == *[[:space:]]- ]] \
      && { { [ "$k" = '<' ] && [[ $t != [\&\>]* ]]; } || { [ "$k" = '<<' ] && [[ $t =~ ^-?[[:space:]]*[\'\"]?[A-Za-z_] ]]; } || [ "$k" = '<<<' ]; }; then
      n=$((n + 1))
    else echo odd; return 0; fi
  done
  echo "$n"
}
# stdin_words <text> <unquoted> <at> <end>: the stdin redirections of the filing command as written, printed with `, `
# between them, for the refusal of a stdin body that cannot be read (FT_STDIN): each `<` run outside a `$(...)` part
# (in <unquoted>, the text with its quotes made x, which keeps its length), with the blanks and the word after it, read
# from <text> at the same place. A `<(...)` is none. A word over 40 characters is cut there and ends in `...`, and a
# line break in it is a space, so a long here-string does not hide the others.
stdin_words() {
  local -x LC_ALL=C
  local t i=0 j n m out=''
  t=$(toplevel "${2:$3:$4-$3}")
  while [[ ${t:i} =~ ^([^<]*)(<+[[:blank:]]*[^[:space:]]*) ]]; do
    j=$((i + ${#BASH_REMATCH[1]})) n=${#BASH_REMATCH[2]}; i=$((j + n))
    [[ ${BASH_REMATCH[2]} != '<('* ]] || continue
    m=${1:$3+j:n}; m=${m//$'\n'/ }; [ "${#m}" -le 40 ] || m="${m:0:40}..."
    out+=${out:+, }$m
  done
  printf '%s' "$out"
}
# unread_refusal <what>: prints the refusal for a body that cannot be read, naming <what> (`"## Cause" section`) as the
# part that could not be checked: the body file's path (FT_UNREAD), or the stdin redirections (FT_STDIN) of a command
# that reads its body from stdin and gives stdin more than once (stdin_redirs) or in a form stdin_reds cannot read, or
# the two or more `body=` fields of a `gh api` command (FT_DUP, body_file). 1 when none.
unread_refusal() {
  if [ -n "$FT_UNREAD" ]; then
    printf 'Not run: the body file %s cannot be read, so its %s could not be checked. Write the file there, or name the path of a file that exists, and run the command again.' "$FT_UNREAD" "$1"
  elif [ -n "$FT_STDIN" ]; then
    printf 'Not run: the command reads its body from stdin (--body-file -) and gives stdin with %s. Bash uses only the last one, and this check reads only one < file, <<WORD or <<< word, so its %s could not be checked. Give the body once in one of those forms, or name a file with --body-file <file>, and run the command again.' "$FT_STDIN" "$1"
  elif [ -n "$FT_DUP" ]; then
    printf 'Not run: the command gives the body field more than once: %s. Some gh versions refuse the command, and others send a -F field in place of a -f field, so its %s could not be checked. Give one body= field, and run the command again.' "$FT_DUP" "$1"
  else return 1; fi
}
# heredoc_span <text> <at> <end> <own> <from> <body file>: the span `<from> <to>` (places in bytes in the text, as
# heredocs takes it) that holds the `<<WORD` of each here-document gh reads as the body, printed; 1 when gh reads none.
# The text and the places are as own_heredoc is given them, <own> is what it printed and <from> is piped_from's place.
# Only these are read: the filing command's own `<<WORD` (<own> `body`); with none, the piped command's (<from> before
# <at>), else, with no body file, the ones in the last body word (`--body`, `--body=`, `-b` or the word after an
# `ask ... testissue` title), as gh files the last. A here-document in another word, such as a title's
# `--title "$(cat <<EOF ...)"`, is no text of the body; nor is any with a body file or a stdin that is not piped.
heredoc_span() {
  local -x LC_ALL=C
  # a: one character of a word: a backslash pair (`out\ x` is one word to Bash) or any other character but a blank.
  local t p w='[^][:space:];&|<>]*' nl=$'\n' a='(\\.|[^[:space:]\\])' ti
  ti="^(($a*[[:space:]]+)*(ask[[:space:]]+$a+|$a*conveyor[.]sh)[[:space:]]+[\"']?testissue[\"']?[[:space:]]+$a+[[:space:]]+$a+[[:space:]]+)($w)"
  t=$(toplevel "${1:$2:$3-$2}")
  if [ "$4" = body ]; then
    [[ $t =~ ^(.*)'<'('\'$nl)*'<' ]] || return 1
    p=$(($2 + ${#BASH_REMATCH[1]})); echo "$p $((p + 1))"
  elif [ "$4" != none ]; then return 1
  elif [ "$5" -lt "$2" ]; then echo "$5 $2"
  elif [ -n "$6" ]; then return 1
  else
    t=${t//$'\\\n'/'  '}
    if [[ $t =~ $ti ]]; then
      p=$(($2 + ${#BASH_REMATCH[1]})); echo "$p $((p + ${#BASH_REMATCH[-1]}))"
    else p=$(body_word "$t") || return 1; echo "$(($2 + ${p% *})) $(($2 + ${p#* }))"; fi
  fi
}
# body_word <text>: the span `<from> <to>` (places in the text) of the value of the last body option of a gh filing
# command (`--body X`, `--body=X`, `-b X`, `-bX`, also after `-w`, `-e` or `-h` in one word: `-wbX`), printed; 1 when
# it has none. The text is the command's words, with its quoted text and its `$(...)` parts made x, so a word ends at
# a space that no backslash escapes (`out\ --title` is one word, as to Bash); a lone backslash at the end prints 1. Each option word is read as gh reads it: the value of a value option (`--title -billing`, `-t -b`) is no
# option, and a word after `--` is none. An option this does not know (it cannot tell whether a value follows) prints
# 1, so no here-document is read as the body. So does a word in an option's place that is neither an option nor plain
# (letters, digits and `_./:@%+,=-`, or a `NAME=` assignment): a quote, an expansion or a glob can make it an option to
# gh (`"--title"`, `$o`, `\-b`), so the words after it cannot be read. A redirection (`2>/dev/null`, `>&2`, `< x`) is
# no word gh reads: it and its target (the next word, or plain text joined to it) are skipped; one joined to other text
# (`2>"$f"`) prints 1.
body_word() {
  local -x LC_ALL=C
  local r=$1 o=0 x n v='' b='' m rd='^[0-9]*(>>|>[|&]|<[&>]|[<>])([A-Za-z0-9_./:@%+,=-]*)$' wd='^([[:space:]]*)((\\.|[^[:space:]\\])+)'
  while [[ $r =~ $wd ]]; do
    m=${#BASH_REMATCH[0]} o=$((o + ${#BASH_REMATCH[1]})) x=${BASH_REMATCH[2]} n=${#BASH_REMATCH[2]}
    if [ "$v" = body ]; then b="$o $((o + n))" v=''
    elif [ "$v" = value ]; then v=''
    elif [[ $x =~ $rd ]]; then [ -n "${BASH_REMATCH[2]}" ] || v=value
    elif [ "$v" = end ]; then :
    elif [[ $x != -?* ]]; then [[ $x =~ ^[A-Za-z0-9_./:@%+,=-]+$ || $x =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || return 1
    elif [ "$x" = -- ]; then v=end
    elif [[ $x =~ ^--(title|body|body-file|label|assignee|milestone|project|template|recover|repo)(=.*)?$ ]]; then
      if [ -z "${BASH_REMATCH[2]}" ]; then [ "${BASH_REMATCH[1]}" = body ] && v=body || v=value
      elif [ "${BASH_REMATCH[1]}" = body ]; then b="$((o + 7)) $((o + n))"; fi
    elif [[ $x =~ ^--(web|editor|help)$ ]]; then :
    elif [[ $x =~ ^-[weh]*([btFlampTR])(.*)$ ]]; then
      if [ -z "${BASH_REMATCH[2]}" ]; then [ "${BASH_REMATCH[1]}" = b ] && v=body || v=value
      elif [ "${BASH_REMATCH[1]}" = b ]; then b="$((o + n - ${#BASH_REMATCH[2]})) $((o + n))"; fi
    elif [[ ! $x =~ ^-[weh]+$ ]]; then return 1; fi
    o=$((o + n)) r=${r:m}
  done
  [[ $r =~ ^[[:space:]]*$ ]] || return 1
  [ -n "$b" ] && echo "$b"
}
