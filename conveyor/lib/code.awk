# SPDX-License-Identifier: Apache-2.0
# CODE, an awk program (lang: sh, py, yml, js, css or html): the lines of a file that are not comment or blank lines, as
# they are. Read by .conveyor/test-changed.sh (commentonly, codehunks) and by the engine (lib/testlines.sh codesame(),
# for rerunsince()). A comment line: in shell, Python and YAML a line that starts with `#` (never the #! first
# line, nor a shell file's `# shellcheck` directive, which changes what the shellcheck of the run checks, nor its
# `# timeout: <seconds>` line, the file's time limit that fileeach() (FILELIMIT) and conveyor.test.sh read); in JS and TS
# a line that starts with `//` (not in CSS, where `//` is no comment and drops the next rule); in JS, TS and CSS a line
# inside `/* */`, and in HTML inside `<!-- -->`, with nothing else on it. A line that starts inside a shell heredoc or
# quoted string, a Python triple-quoted string or a JS template string is data, and counted as code, though it starts
# with `#` or `//` or is blank. Where such a literal opens is read by a scan of each line that knows the language's
# quotes and comments (shscan, pyscan, jsscan, below): a `<<` in quotes or a comment opens no heredoc, a `"""` in a
# string or a comment opens nothing, and a backtick in a JS string, regex or comment, or a template in a template's
# `${}`, is no template's end (#2891). A block comment that opens after code on a line is not followed: its next lines
# count as code. With keep, a comment or blank line is printed as one \001 character, so each line keeps its number
# (codehunks). With lit (codesame(), never with keep), each line is printed cut of the blanks that are not data, and a
# line left empty is not printed: a line keeps its leading blanks when it starts inside a literal, or is Python code
# (its indentation is syntax), and its trailing blanks when it ends inside a literal.
function out(kl, kt,   s) {
  if (!lit) { print; return }
  s = $0; if (!kl) sub(/^[ \t]+/, "", s); if (!kt) sub(/[ \t]+$/, "", s)
  if (s != "" || (kl && kt)) print s
}
# Inside a literal at this point of the scan: a shell quote (not a `$(` or a parenthesis), a Python triple-quoted
# string, a JS template string (not its `${}`).
function inlit() {
  if (lang == "sh") return QT > 0 && QS[QT] != "P"
  if (lang == "py") return pq != ""
  if (lang == "js") return JT > 0 && JS[JT] == "T"
  return 0
}
function scan(s) { if (lang == "sh") shscan(s); else if (lang == "py") pyscan(s); else if (lang == "js") jsscan(s) }
# A shell line, as opener() of the case scan (CASESCAN, lib/testfiles.sh) reads one: the quotes still open at its end
# (QS, QT: S single, A dollar-single, D double, P a $( or a parenthesis), and the end word of its first heredoc opener
# outside quotes and comments (hd; hdt for a <<- opener). CASESCAN is a string of the engine, which
# .conveyor/test-changed.sh does not load, and its q is this program's quote character.
function shscan(s,   i, n, c, t, h) {
  n = length(s)
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1); t = QT > 0 ? QS[QT] : "N"
    if (t == "S") { if (c == "\047") QT--; continue }
    if (t == "A") { if (c == "\\") i++; else if (c == "\047") QT--; continue }
    if (c == "\\") { i++; continue }
    if (t == "D") { if (c == "\"") QT--; else if (substr(s, i, 2) == "$(") { QS[++QT] = "P"; i++ }; continue }
    if (substr(s, i, 2) == "$\047") { QS[++QT] = "A"; i++ }
    else if (c == "\047") QS[++QT] = "S"
    else if (c == "\"") QS[++QT] = "D"
    else if (c == "(") QS[++QT] = "P"
    else if (c == ")") { if (QT > 0) QT-- }
    else if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t;|&(]/)) return
    else if (substr(s, i, 3) == "<<<") i += 2
    else if (c == "<" && hd == "" && match(substr(s, i), /^<<-?[ \t]*[\047"\\]?[A-Za-z_][A-Za-z_0-9.-]*[\047"]?/)) {
      h = substr(s, i, RLENGTH); i += RLENGTH - 1; hdt = (h ~ /^<<-/); sub(/^<<-?[ \t]*[\047"\\]?/, "", h); sub(/[\047"]$/, "", h); hd = h }
  }
}
# A Python line: the triple-quoted string still open at its end (pq). A one-line string (pp) ends at the line's end.
function pyscan(s,   i, n, c, t, pp) {
  n = length(s); pp = ""
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1)
    if (pq != "") { if (c == "\\") i++; else if (substr(s, i, 3) == pq) { pq = ""; i += 2 }; continue }
    if (pp != "") { if (c == "\\") i++; else if (c == pp) pp = ""; continue }
    if (c == "#") return
    t = substr(s, i, 3)
    if (t == "\"\"\"" || t == "\047\047\047") { pq = t; i += 2 }
    else if (c == "\"" || c == "\047") pp = c
  }
}
# The end of the JS string or regex that opens at <i> of <s> (its last character), or the line's end.
function jsend(s, i, c,   n, k, cls) {
  n = length(s)
  for (i++; i <= n; i++) {
    k = substr(s, i, 1)
    if (k == "\\") i++
    else if (c == "/" && cls) { if (k == "]") cls = 0 }
    else if (c == "/" && k == "[") cls = 1
    else if (k == c) return i
  }
  return n
}
# A JS line: the templates still open at its end (JS, JT: T a template's text, E its `${}`, with JB its open braces).
# A `/` is a regex where an operand comes (after an operator, a `(`, a keyword, or at the line's start), else division.
function jsscan(s,   i, n, c, t, p, j) {
  n = length(s); p = ""
  for (i = 1; i <= n; i++) {
    c = substr(s, i, 1); t = JT > 0 ? JS[JT] : "N"
    if (t == "T") { if (c == "\\") i++; else if (c == "`") JT--; else if (substr(s, i, 2) == "${") { JS[++JT] = "E"; JB[JT] = 0; i++ }; continue }
    if (c == " " || c == "\t") continue
    if (c == "\"" || c == "\047") { i = jsend(s, i, c); p = "a"; continue }
    if (c == "`") { JS[++JT] = "T"; continue }
    if (substr(s, i, 2) == "//") return
    if (substr(s, i, 2) == "/*") { j = index(substr(s, i + 2), "*/"); if (!j) return; i += j + 2; continue }
    if (c == "/" && (p == "" || index("(,=:[!&|?{};+-*%<>~^", p))) { i = jsend(s, i, "/"); p = "a"; continue }
    if (c ~ /[A-Za-z_$0-9]/) {
      match(substr(s, i), /^[A-Za-z_$0-9]+/); j = substr(s, i, RLENGTH); i += RLENGTH - 1
      p = (j ~ /^(return|typeof|case|in|of|delete|void|throw|new|yield|await|instanceof|else|do)$/) ? "(" : "a"; continue
    }
    if (t == "E" && c == "{") JB[JT]++
    else if (t == "E" && c == "}") { if (JB[JT] > 0) JB[JT]--; else { JT--; continue } }
    p = c
  }
}
function blk(o, c, s, i) {
  s = $0
  while (1) {
    if (inb) { i = index(s, c); if (!i) return 1; s = substr(s, i + length(c)); inb = 0; continue }
    sub(/^[ \t]+/, "", s)
    if (s == "" || (lang == "js" && substr(s, 1, 2) == "//")) return 1
    if (substr(s, 1, length(o)) != o) return 0
    s = substr(s, length(o) + 1); inb = 1
  }
}
lang == "sh" && hd != "" { out(1, 1); x = $0; if (hdt) sub(/^\t+/, "", x); if (x == hd) hd = ""; next }
inlit() { scan($0); out(1, inlit()); next }
NR == 1 && /^#!/ { out(0, 0); next }
lang == "sh" && /^[ \t]*#[ \t]*shellcheck[ \t]/ { out(0, 0); next }
# With lit, a timeout line that FILELIMIT reads prints as `# timeout: <seconds>`: FILELIMIT reads only the number, so a
# change to its note or spacing alone is no change. With casefile (an engine case file, conveyor/tests/*.test.sh), a
# line not of the exact form `# timeout: <seconds>` also gets a fixed mark: conveyor.test.sh reads its cases' limit
# from that exact form alone, so a change to or from it is one. Bug: a change to the note alone ran the tests again.
lang == "sh" && /^#[ \t]*timeout:[ \t]*[0-9]/ {
  if (lit && /^#[ \t]*timeout:[ \t]*[0-9]+([ \t].*)?$/) {
    tx = /^# timeout: [0-9]+$/; tl = $0; sub(/^#[ \t]*timeout:[ \t]*/, "", tl)
    $0 = "# timeout: " (tl + 0) (casefile && !tx ? " (a note)" : "")
  }
  out(0, 0); next
}
lang ~ /^(sh|py|yml)$/ && /^[ \t]*(#|$)/ { if (keep) print "\001"; next }
lang ~ /^(js|css)$/ && blk("/*", "*/") { if (keep) print "\001"; next }
lang == "html" && blk("<!--", "-->") { if (keep) print "\001"; next }
{ scan($0); out(lang == "py", inlit()) }
