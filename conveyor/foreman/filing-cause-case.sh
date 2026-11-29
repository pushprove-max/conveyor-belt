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
# part of one word, so `case $(printf x) in` has its word and then `in`.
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
  return k }'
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
      if (ch == "&" && (nx == ">" || substr(q, i - 1, 1) ~ /[<>]/)) { nb = ch; continue }
      if (ch == "\n" && nb == "|") continue
      if (ch == "|" || ch == "&" || ch == ";" || ch == "\n") { if (nx == ch && ch != "\n") i++; ps[d] = pp[d] = i; bad[d] = pb[d] = 0; nb = ch; continue }
      if (ch !~ /[ \t]/) nb = ch }
    print (pb[d] ? ps[d] : pp[d]) }'
}
# piped_from <text> <at> <body file> [<end>]: where the filing command's text is read from, printed: pipe_start's place
# when the command there gives the body as written, else <at>. That command's text is the body only when the filing
# command reads stdin as its body (<body file> is `-`: a `--body-file -` with no `< file`) and has no `<<` of its own
# (its text from <at> to <end>, the text's end by default), and the command is a bare `cat` whose words are all `-`,
# `2>file`, `2>>file`, `2>&1` and at most one here-document or here-string, in a `( )` or not: Bash gives stdin only
# the last one (`cat <<A <<B |` and `cat <<A | gh ... <<B` give B). Any other command (`wc -l <<EOF |`, `cat x.md
# <<EOF |`) or an inline body (`cat <<EOF | gh ... --body "It breaks."`) files other text.
piped_from() {
  local -x LC_ALL=C
  local q=$1 at=$2 ps w='[^][:space:]|;&()<>]+' o i
  o="([[:space:]]+(-|2>>?[[:space:]]*$w|2>&1))*" i="([[:space:]]+(<<-?[[:space:]]*$w|<<<[[:space:]]*$w)$o)?"
  local c="^[[:space:]]*[(]?[[:space:]]*cat$o$i"'[[:space:]]*[)]?[[:space:]]*[|]&?[[:space:]]*$' e=${4:-${#1}}
  ps=$(pipe_start "$q" "$at"); q=${q:ps:at-ps}; q=${q//$'\\\n'/}
  if [[ -z ${q//[[:space:]]/} ]] || { [ "$3" = - ] && [[ ${1:at:e-at} != *'<<'* && $q =~ $c ]]; }; then echo "$ps"; else echo "$at"; fi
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
