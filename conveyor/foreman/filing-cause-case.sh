#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-cause-case.sh: FC_CASE, the awk function the filing hook's scanners (filing-cause.sh: uncommented, unquoted,
# toplevel and filing_cmd) read a `case` in a `$(...)` part with. filing-cause.sh sources this file. Its name selects its
# tests (filing-cause-case.test.sh) by its stem.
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
