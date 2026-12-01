# SPDX-License-Identifier: Apache-2.0
# CODE, an awk program (lang: sh, py, yml, js, css or html): the lines of a file that are not comment or blank lines, as
# they are. Read by .conveyor/test-changed.sh (commentonly, codehunks) and by the engine (lib/testlines.sh codesame(),
# for rerunsince()). A comment line: in shell, Python and YAML a line that starts with `#` (never the #! first
# line, nor a shell file's `# shellcheck` directive, which changes what the shellcheck of the run checks, nor its
# `# timeout: <seconds>` line, the file's time limit that fileeach() (FILELIMIT) and conveyor.test.sh read); in JS and TS
# a line that starts with `//` (not in CSS, where `//` is no comment and drops the next rule); in JS, TS and CSS a line
# inside `/* */`, and in HTML inside `<!-- -->`, with nothing else on it. A line of a shell heredoc, of a Python triple-quoted string or of a JS template string
# is data, and counted as code, though it starts with `#` or `//` or is blank. A block comment that opens after code on
# a line is not followed: its next lines count as code. With keep, a comment or blank line is printed as one \001
# character, so each line keeps its number (codehunks).
function heredoc(x) {
  x = $0; gsub(/<<</, "", x)
  if (match(x, /<<-?[ \t]*[\047"\\]?[A-Za-z_0-9.-]+/)) { x = substr(x, RSTART, RLENGTH); hdt = (x ~ /^<<-/); sub(/^<<-?[ \t]*[\047"\\]?/, "", x); hd = x }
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
lang == "sh" && hd != "" { print; x = $0; if (hdt) sub(/^\t+/, "", x); if (x == hd) hd = ""; next }
q != "" { print; x = $0; gsub(/\\./, "", x); if (gsub(q, "", x) % 2) q = ""; next }
NR == 1 && /^#!/ { print; next }
lang == "sh" && /^[ \t]*#[ \t]*shellcheck[ \t]/ { print; next }
lang == "sh" && /^#[ \t]*timeout:[ \t]*[0-9]/ { print; next }
lang ~ /^(sh|py|yml)$/ && /^[ \t]*(#|$)/ { if (keep) print "\001"; next }
lang ~ /^(js|css)$/ && blk("/*", "*/") { if (keep) print "\001"; next }
lang == "html" && blk("<!--", "-->") { if (keep) print "\001"; next }
{ print; x = $0; gsub(/\\./, "", x)
  if (lang == "sh") heredoc()
  else if (lang == "py") { if (gsub(/"""/, "", x) % 2) q = "\"\"\""; else if (gsub(/\047\047\047/, "", x) % 2) q = "\047\047\047" }
  else if (lang == "js" && gsub(/`/, "", x) % 2) q = "`" }
