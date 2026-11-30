#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-escape.sh: breaks, how the filing hook (filing-cause.sh inline_bodies) reads the escapes written in a command's
# body quotes. filing-cause.sh sources this file. Its name selects its tests (filing-escape.test.sh) by its stem.
# breaks <command>: the command with each written `\n` read as bash reads it. In a `$'...'` quote bash makes it a line
# break, so it is one here. Elsewhere (a plain or double quote, or no quote) it stays a backslash and an n, and is
# marked with a \002 byte: no fence starts or ends at it, and no heading starts after it, as the body is one line of
# text to gh. `\\` is a backslash and the next character, so `\\n` is no break and no mark. In a `$'...'` quote a `\t`,
# and a `\x`, octal, `\u`, `\U` or `\c` code of a tab, a line break or a space, is that character too, as a fence or a
# list item is read with it (`$'-\t~~~'` opens a fence); a code of any other character stays as written. As in bash, an
# octal code keeps its low 8 bits (`\411` is a tab), and `\c` makes the control character of the next one (`\cI`, `\ci`
# and `\c)` are a tab).
breaks() {
  awk 'function val(t, b,   k, v) { v = 0; for (k = 1; k <= length(t); k++) v = v * b + index("0123456789abcdef", tolower(substr(t, k, 1))) - 1; return v }
    # upto: a regex for 1 to n of <c>, longest first. Not c c? c?: mawk 1.3.4 20240123 (Ubuntu 24.04) matches a run of
    # `?` at the end of a regex at its shortest, so `\101` read as `\1`.
    function upto(c, n,   a, t, k) { for (; n > 0; n--) { t = ""; for (k = 0; k < n; k++) t = t c; a = a (a == "" ? "" : "|") t } return "(" a ")" }
    { s = s (NR > 1 ? "\n" : "") $0 }
    END {
      h = "[0-9A-Fa-f]"; hx = "^x" upto(h, 2); ho = "^" upto("[0-7]", 3); hu = "^u" upto(h, 4); hU = "^U" upto(h, 8)
      for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (ch == "\\" && nx == "n") { o = o (m == "a" ? "\n" : "\002"); i++; continue }
        if (ch == "\\" && m == "a") {
          r = substr(s, i + 1, 9); v = -1
          if (nx == "t") { v = 9; RLENGTH = 1 }
          else if (nx == "c") { c2 = substr(s, i + 2, 1); RLENGTH = 2
            if (c2 != "" && index("Ii)\t", c2)) v = 9; else if (c2 != "" && index("Jj*\n", c2)) v = 10 }
          else if (match(r, hx)) v = val(substr(r, 2, RLENGTH - 1), 16)
          else if (match(r, ho)) v = val(substr(r, 1, RLENGTH), 8) % 256
          else if (match(r, hu) || match(r, hU)) v = val(substr(r, 2, RLENGTH - 1), 16)
          if (v == 9 || v == 10 || v == 32) { o = o sprintf("%c", v); i += RLENGTH; continue } }
        # In a plain single quote only `\\` is a pair: a backslash before the closing quote leaves the quote to end it.
        if (ch == "\\" && (m != "s" || nx == "\\")) { o = o ch nx; i++; continue }
        o = o ch
        if (m == "") { if (ch == "\"") m = "d"; else if (ch == q) m = (substr(s, i - 1, 1) == "$" ? "a" : "s") }
        else if ((m == "d" && ch == "\"") || (m != "d" && ch == q)) m = "" }
      printf "%s", o }' q="'" <<<"$1"
}
