# SPDX-License-Identifier: Apache-2.0
# FUNCS (read by .conveyor/where.sh) reads
# a bash file as its functions and the rest: a function starts at a line at
# the left `<name>() {` or `<name>() (` (or `function <name>() ...`), and ends on that line when it closes there, else
# at the next line that starts with the `}` or `)` that closes it, past the heredocs it starts (a heredoc starts at
# `<<<word>` on a line that is not a comment, its word not starting with `-`: `<<123` in a comment and `<<-?` in a
# pattern start none); a line in it may be at the left (a comment, a line of a string). A `{` function with no such `}`
# line before the next function or the end of the file ends at its last indented line that ends with `; }` (or `& }`,
# as a one-line function may end; not a comment), and the lines after it are other lines (issue 1775: `  ...; }` as a
# function's last line). A top-level line (at the left) that ends with `; }` is not such a line, nor is the end of a
# string at the left. A `K<TAB><name><TAB><body>` line for each, its lines joined by \001; `S<TAB><line>` for each
# other line; and `U` when a name is defined twice, a function does not end, or a line in one starts a function before
# such a `; }` line (a function it misread as not ended there).
function heredoc(x) {
  x = $0; gsub(/<<</, "", x)
  if (x !~ /^[ \t]*#/ && match(x, /<<-?[ \t]*[\047"\\]?[A-Za-z_0-9.][A-Za-z_0-9.-]*/)) { x = substr(x, RSTART, RLENGTH); hdt = (x ~ /^<<-/); sub(/^<<-?[ \t]*[\047"\\]?/, "", x); hd = x }
}
function start() { return match($0, /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)[ \t]*[{(]/) }
# where.sh holds matches until the whole file has parsed.
function emit(name, body, i, k, l) {
  if (!lookup) { print "K\t" name "\t" body; return }
  if (name == target) { hits = hits "def " file ":" first "\n"; return }
  k = split(body, l, "\001")
  sub(/^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*\(\)/, "", l[1])
  for (i = 1; i <= k; i++) if (l[i] !~ /^[ \t]*#/ && l[i] ~ re) {
    hits = hits "caller " file ":" (first + i - 1) " " name "\n"
    break
  }
}
function fin(i, k, l) {
  emit(c, cb)
  if (!lookup) { k = split(t, l, "\001"); for (i = 2; i <= k; i++) print "S\t" l[i] }
  c = ""; cb = ""
}
function finish() {
  if (u || (c != "" && cb == "")) {
    if (lookup) print "where: " file " cannot be read as functions; skipped" > "/dev/stderr"
    else print "U"
    return
  }
  if (c != "") fin()
  if (lookup) printf "%s", hits
}
FNR == 1 {
  if (NR > 1) finish()
  file = FILENAME; hits = c = cb = hd = ""; u = 0; delete seen
}
c != "" {
  if (hd != "") { b = b "\001" $0; t = t "\001" $0; x = $0; if (hdt) sub(/^\t+/, "", x); if (x == hd) hd = ""; next }
  if (substr($0, 1, 1) == e) { emit(c, b "\001" $0); c = ""; cb = ""; next }
  if (start()) { if (cb == "") { u = 1; nextfile } fin() }
  else {
    b = b "\001" $0
    if (e == "}" && $0 ~ /^[ \t]+[^ \t#]/ && $0 ~ /[;&] *}([ \t]*[0-9]*>+[ \t]*[^ \t;&|]+)*[ \t]*(#.*)?$/) { cb = b; t = "" } else t = t "\001" $0
    heredoc(); next
  }
}
start() {
  x = substr($0, 1, RLENGTH); e = substr(x, RLENGTH) == "{" ? "}" : ")"; r = substr($0, RLENGTH + 1)
  n = x; sub(/^function[ \t]+/, "", n); sub(/[ \t]*\(.*/, "", n)
  if (n in seen) { u = 1; nextfile }
  seen[n] = 1; first = FNR
  if (r !~ /^[ \t]*(#.*)?$/ && r ~ (e == "}" ? "[;&] *}([ \t]*[0-9]*>+[ \t]*[^ \t;&|]+)*[ \t]*(#.*)?$" : "\\)([ \t]*[0-9]*>+[ \t]*[^ \t;&|]+)*[ \t]*(#.*)?$")) { emit(n, $0); next }
  c = n; b = $0; cb = ""; t = ""; heredoc(); next
}
!lookup { print "S\t" $0 }
END { finish() }
