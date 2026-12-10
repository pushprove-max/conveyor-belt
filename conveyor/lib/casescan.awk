# SPDX-License-Identifier: Apache-2.0
# The case scan of test files (CASESCAN, lib/testfiles.sh, which names the files to load: lib/shscan.awk, then this
# one), an awk program: a line for each case, <file><TAB><case><TAB><first line><TAB><last line>. A case is a
# `t_<case>() {` line the runner selects (conveyor/conveyor.test.sh: a case name of a-z and 0-9 only, so a t_left_stays
# helper is no case), outside a heredoc (a fixture's cases, written into a scratch file, are not the file's own). Only
# a << outside quotes and comments starts a heredoc. A case's lines are the comment lines right above its first line
# and every line to its end: the next line outside a heredoc and quotes that starts with `}`, or its first line when it
# ends there (`t_<case>() { ...; }`); for one that closes inline on a later line (`  ...; }`), the line that ends with
# `}` right before (but for blank and comment lines) the first line at the first column after it, or before the next
# case or the file's end (shut(), below); a line inside a quoted string of many lines is neither. A case with no end
# has last line 0.

# The end word of the first heredoc opener on line s, or "" (sets dash for a <<- opener), by the shell line scan
# (shscan(), lib/shscan.awk), which keeps the quote it is in and stops at a comment, so a << inside quotes is text,
# not an opener (#370). The quotes still open at the line end (QS, QT) are where the next line starts, so a line inside
# a quoted string of many lines is text (inq()); a stack with no quote in it starts the next line empty, as does a
# heredoc opener.
function inq(   j) { for (j = 1; j <= QT; j++) if (QS[j] != "P") return 1; return 0 }
function opener(s) {
  if (!inq()) QT = 0
  hd = ""; shscan(s); dash = hdt; if (hd != "") QT = 0
  return hd
}
# The open case (open: its name c, its first line at), printed with its inline end (pe), else its last line that is
# not blank and no comment (lb) when that line ends with `}` outside quotes (lz), else with no end. pe is lb as it
# was at the first line at the first column (not blank, `#` or `}`) and outside quotes (q0: the line starts outside
# them) after a line that ends with `}`: a top-level line after an inline close, or a line of the case itself, which
# ends it early, so a changed line after it counts as one outside all cases. A case line resets the quotes (QT): a
# quote the scan read wrong leaves at most one case unended.
function shut() { if (open) print pf "\t" c "\t" at "\t" (pe ? pe : lz ? lb : 0); open = 0 }
FNR == 1 { shut(); end = ""; cm = 0; QT = 0; pf = FILENAME }
end != "" { l = $0; if (dash) sub(/^\t+/, "", l); if (l == end) end = ""; cm = 0; next }
{ q0 = inq() }
open && !q0 && /^\}/ { print pf "\t" c "\t" at "\t" (pe ? pe : FNR); open = 0 }
open && !q0 && /^[^ \t#}]/ && !pe && lz { pe = lb }
/^t_[a-z0-9]+\(\) \{/ { shut(); c = $0; sub(/^t_/, "", c); sub(/\(.*/, "", c); at = cm ? cm : FNR; open = 1; pe = 0; lz = 0; QT = 0
  if (substr($0, index($0, "{") + 1) ~ /\}[ \t]*(#.*)?$/) { print pf "\t" c "\t" at "\t" FNR; open = 0 } }
# cm: the first of the comment lines right above this line, 0 when the line above is no comment.
{ if ($0 ~ /^#/) { if (!cm) cm = FNR } else cm = 0; end = opener($0) }
open && !/^[ \t]*(#.*)?$/ { lb = FNR; lz = !inq() && /\}[ \t]*(#.*)?$/ }
END { shut() }
