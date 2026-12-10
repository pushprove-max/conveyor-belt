# SPDX-License-Identifier: Apache-2.0
# shscan(s), an awk function the engine loads with -f beside the program that calls it: the one scan of a shell line
# for the case scan (opener(), lib/casescan.awk) and for CODE (lib/code.awk). It reads the line from where the line
# before left it, and leaves: the quotes still open at its end (QS, QT: S single, A dollar-single, D double, P a $( or
# a parenthesis), the end word of its first heredoc opener outside quotes and comments (hd, set only while hd is "";
# hdt for a <<- opener), and the column where a comment begins (shc; 0 for none). A << inside an open (( is a shift,
# no opener (shshift(), which the test lint's here() calls too, .conveyor/test-lint.sh). Bug: each caller kept a copy
# of this scan, and the copies drifted.
function shscan(s,   i, n, c, t, h) {
  n = length(s); shc = 0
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
    else if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[ \t;|&(]/)) { shc = i; return }
    else if (substr(s, i, 3) == "<<<") i += 2
    else if (c == "<" && hd == "" && !shshift(s, i) && match(substr(s, i), /^<<-?[ \t]*[\047"\\]?[A-Za-z_][A-Za-z_0-9.-]*[\047"]?/)) {
      h = substr(s, i, RLENGTH); i += RLENGTH - 1; hdt = (h ~ /^<<-/); sub(/^<<-?[ \t]*[\047"\\]?/, "", h); sub(/[\047"]$/, "", h); hd = h }
  }
}
# Whether the << at <i> of <s> is inside a (( that the line opens before it and has not closed: a shift.
function shshift(s, i,   a, b) { a = b = substr(s, 1, i - 1); return gsub(/[(][(]/, "", a) > gsub(/[)][)]/, "", b) }
