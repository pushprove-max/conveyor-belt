#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-cause.sh: the Foreman's check that a fix issue it files has a `## Cause` section (no_cause), sourced by
# foreman.sh, whose filing hook calls it; it uses foreman.sh files, lib.sh stdin_file and lib/issueform.sh ISSUEFORM_WHY
# (no_donewhen, in filing-donewhen.sh, which it sources, the last of its five checks; no_exceptions in filing-exceptions.sh). It is a file of its own so that
# a change to it selects its tests and only them: in foreman.sh, they were one of more linked test files than a card's
# Test step runs. Its name selects them (conveyor/foreman/filing-cause.test.sh, its stem and `.test.sh`) in both the
# engine's selector and .conveyor/test-changed.sh, which finds only a test whose name starts with the source's stem.
# filing_read <hook input> then no_cause: 0 when its command files a fix issue with no `## Cause` section: the command files an issue
# (foreman.sh files, or `ask <project> testissue`), and the text it carries (a body file it names, when readable, too, and
# for `--body-file -` the file a `< file` redirect names) has a `## What happens now` section or a `bug` label (`--label bug`, `-l foo,bug`, `--label=bug`); `testissue` always
# files with the pack's type label (`bug` in this pack), so it counts as a fix issue too. The section is read as
# written in the command, as files is: its text is not judged, and a body made by an expansion is not seen, except a body
# word `"$(cat <file>)"` or `"$(< <file>)"`, whose file is read as a body file (a file named by an expansion is not). A command
# that files more than one issue is read one issue at a time (filing_parts), and is refused when one of them is.
# no_design: 0 when that text has a `## What to build` section and no `## Design` section (any issue the Foreman files).
# no_benefit: 0 when that text has no line `Benefit: <text>` or `Guards: <text>` (an issue the Foreman files by gh's or
# gh-write's `issue create`, `ask <project> testissue` or `conveyor.sh testissue`, or by any filing command that carries
# a body or posts fields to an issues list), as lib.sh benefit_line asks of `ask <project> card` and `testissue`: a
# direct `gh issue create` goes through no ask. A `testissue` is `ask <project> testissue` or `<path>conveyor.sh testissue`.
# shellcheck disable=SC2034 # NO_CAUSE, NO_DESIGN and NO_BENEFIT are read in foreman.sh filing
NO_CAUSE='Not run: a fix issue needs a "## Cause" section, and this one has none. Name the source of the problem, not only what the reader sees. The section holds three things. First, where the bad data or behaviour comes from and why it is there at all. Second, a place in the code that already solves the same problem, or that none was found. Third, what the reader sees when the data is stale or missing. Add the section and file it again.'
NO_DESIGN='Not run: an issue with a "## What to build" section needs a "## Design" section, and this one has none. The section decides what "## What to build" leaves open, so the builder does not choose it. It names four things. First, where each new piece of data is kept (the file or record) and its key. Second, each limit as a number with its unit. Third, the one place that reads it. Fourth, each choice made where the text says "for example" or "A or B". Add the section and file the issue again.'
NO_BENEFIT='Not run: each issue you file needs a line "Benefit: <the live case it fixes, or the gain as measured>" or "Guards: <the risk>", and this one has none. The benefit hold reads that line to know why the issue is worth building. Add the line to the body and file it again.'
# unfenced <inline> <quote> <text>: the text without its fenced code blocks. A fence is a line of three or more backticks
# or tildes, up to three spaces before them; an opener of backticks has no backtick after them (Markdown). The block ends
# at a line of that fence character at least as often with nothing after it, or at the end of the text. With <inline> 1
# (text written in a shell quote, as `--body '...'`) a fence may also follow the quote that opens the body (and up to three
# spaces); that block also ends where its quote closes (the next quote of that kind with no backslash before it), and a
# closing fence may be followed by the closing quote, where the text goes on after it: <quote> is that quote, or empty
# for either. With <inline> 0 (a here-document or a body file, whose text is Markdown as written) a quote is no part of
# a fence. A fence may follow list markers (`- `, `* `, `+ `, `1. `, `1) `, nested too); its block then holds the lines
# indented at least as far as the item's text (blank lines too), and a line indented less ends it, as it ends the item.
# Its closing fence is read after that indent. A fence on a later line of the item, indented at least as far as its text,
# is in the item in the same way, and in the outer item when it is indented less than a nested one. A thematic break
# (`***`) ends the list. A tab indents to the next multiple of four columns, after a list marker too. An ordered marker that
# does not start at 1 is no list marker on a line that goes on a paragraph (outside a list), as such a list cannot
# interrupt the paragraph.
unfenced() {
  awk -v inline="$1" -v bq="$2" -v q="'" -v dq='"' '
    # strip: x without up to 3 leading spaces. No run of `?` ends a regex here: mawk 1.3.4 20240123 matches it shortest.
    function strip(x,   i) { for (i = 0; i < 3 && substr(x, 1, 1) == " "; i++) x = substr(x, 2); return x }
    function isq(c) { return bq == "" ? (c == q || c == dq) : c == bq }
    function tab(v, ch) { return ch == " " ? v + 1 : v + 4 - v % 4 }
    # col: the column of the first character of x that is not a space or a tab
    function col(x,   i, v) { for (i = 1; substr(x, i, 1) ~ /^[ \t]$/; i++) v = tab(v, substr(x, i, 1)); return v + 0 }
    # cut: x without w columns of its indent (a tab that goes past them leaves its rest as spaces)
    function cut(x, w,   i, v) {
      for (i = 1; v < w && substr(x, i, 1) ~ /^[ \t]$/; i++) v = tab(v, substr(x, i, 1))
      return substr("   ", 1, v - w) substr(x, i) }
    # item: x without its list markers; W is the width they take (0 when none), the indent of the item text, W1 the
    # width of the first, the indent of the text of the outermost item, and I1 the indent of that first marker. Five
    # spaces or more after a marker start an indented code block, so only the first of them goes on the marker. With
    # <para> 1 x goes on a paragraph, so a first ordered marker that does not start at 1 is none.
    # M[1..nm] is the width each marker takes with those before it (the indent of each nested item text).
    # <b> is the column x starts at in its line, which a tab after a marker is read from.
    function item(x, para, b,   m, r, i, v, g, s) {
      W = nm = 0
      while (match(x, /^[ ]?[ ]?[ ]?([-*+]|[0-9]+[.)])[ \t]/)) {
        r = RLENGTH - 1; m = substr(x, 1, r)
        if (!W && para && m ~ /^[ ]*[0-9]/ && m !~ /^[ ]*0*1[.)]/) break
        # The gap after the marker is read as the spaces it takes: a tab in it goes to the next multiple of four columns.
        v = b + W + r
        for (i = r + 1; substr(x, i, 1) ~ /^[ \t]$/; i++) v = tab(v, substr(x, i, 1))
        s = ""; for (g = v - b - W - r; g > 0; g--) s = s " "
        x = m s substr(x, i)
        match(x, /^[ ]?[ ]?[ ]?([-*+]|[0-9]+[.)])/); r = RLENGTH; match(substr(x, r + 1), /^[ ]+/); r += RLENGTH > 4 ? 1 : RLENGTH
        if (!W) { W1 = r; match(m, /^[ ]*/); I1 = RLENGTH }
        W += r; M[++nm] = W; x = substr(x, r + 1) }
      return W ? x : strip(x) }
    # lazy: 1 when x (a line indented less than the item it would be in, without the indent of the items it is in) goes
    # on the paragraph of the line before: it is no fence, heading, thematic break (`***`, `---`, `___`) or list item.
    function lazy(x,   y) {
      if (!P) return 0
      x = strip(x); y = x; gsub(/[ \t]/, "", y)
      if (x ~ /^([`~]|#[#]?[#]?[#]?[#]?[#]?([ \t]|$))/ || y ~ /^(\*\*\*+|---+|___+)$/) return 0
      item(x, 0); return !W }
    # fence: the line from its fence, or "" when none starts in it; fq is the quote the fence follows, or "" for none; W is
    # the indent of the list item it is in (of the line start when none). S[1..ns] are the indents of the text of the open
    # list items, outer first: a line is in each item it is indented at least as far as, so it is read after the indent of
    # the last of them (a fence on a later line of an item is in the item too). A line indented less than an item that is
    # no paragraph text going on (after a blank line, or a fence, heading, thematic break or list item) ends that item.
    function fence(line,   c, i, k, w, w1, i1) {
      fq = ""; k = ns
      if (line !~ /^[ \t]*$/) {
        while (k > 0 && S[k] > col(line)) k--
        if (k < ns && !lazy(cut(line, S[k] + 0))) ns = k }
      w = k ? S[k] : 0
      c = item(w ? cut(line, w) : line, P && !L, w); W += w
      for (i = 1; i <= nm; i++) S[++ns] = w + M[i]
      w = W; w1 = W1; i1 = I1
      if (c ~ /^[`~]/) return c
      if (inline == 1)
        for (i = 1; i < length(line); i++)
          if (isq(substr(line, i, 1)) && (i == 1 || substr(line, i - 1, 1) ~ /[ \t$<]/) &&(c = item(substr(line, i + 1), 0)) ~ /^[`~]/) {
            fq = substr(line, i, 1); return c }
      W = w; W1 = w1; I1 = i1; return "" }
    # qend: where the first quote <cq> with no backslash before it is in <s>, or 0 when none is
    function qend(s, cq,   i) {
      for (i = 1; i <= length(s); i++)
        if (substr(s, i, 1) == "\\") i++
        else if (substr(s, i, 1) == cq) return i
      return 0 }
    # A line indented less than the list item of an open fence ends the item, and its block with it.
    open != "" && W > 0 && $0 !~ /^[ \t]*$/ && col($0) < W { open = "" }
    {
      line = $0
      while (1) {
        if (open == "") {
          c = fence(line); ch = substr(c, 1, 1); k = 0
          while (ch != "" && substr(c, k + 1, 1) == ch) k++
          if (!(k >= 3 && !(ch == "`" && index(substr(c, k + 1), "`")))) {
            # P: the line before goes on a paragraph; L: that paragraph is in a list, the text of whose last outermost item
            # is at LI. A marker left of LI starts a new outermost item; a paragraph after a blank line that starts left of
            # LI is outside the list.
            if ($0 ~ /^[ \t]*$/ || $0 ~ /^[ ]?[ ]?[ ]?#[#]?[#]?[#]?[#]?[#]?([ \t]|$)/) P = 0
            else if (W) { if (!L || I1 < LI) LI = W1; P = L = 1 }
            else { if (!P && col($0) < LI) L = 0; P = 1 }
            # The line that opens a here-document ends the command text: the body starts a new paragraph.
            if (inline != 1 && $0 ~ /<<-?[ ]*["\047]?[A-Za-z_][A-Za-z_0-9]*["\047]?[ ]*\)*[ ]*$/) P = 0
            print line; next }
          open = ch; n = k; oq = fq; P = 0; if (W) { if (!L || I1 < LI) LI = W1; L = 1 }
          # A block after a quote can end on its own line (a title of ~~~ and a word), at its closing quote: read on from
          # that quote. The rest of the opening line is its info string, never a closing fence (`~~~ ~~~` stays open).
          if (oq == "" || !(j = qend(substr(c, k + 1), oq))) next
          open = ""; line = substr(substr(c, k + 1), j); continue }
        # A closing fence is up to three columns past the item indent, tabs counted to their column.
        c = line; if (col(line) - W < 4) sub(/^[ \t]*/, "", c); k = 0
        while (substr(c, k + 1, 1) == open) k++
        r = substr(c, k + 1); sub(/^[ \t]*/, "", r)
        if (k >= n && r == "") { open = ""; next }
        if (k >= n && inline == 1 && isq(substr(r, 1, 1))) { open = ""; print r; next }
        # The quote that the block follows ends its text, so the block ends there too: a title whose written \n became a
        # line break ends at its closing quote, not at its line. The rest of the line is read again from that quote.
        if (oq == "" || !(j = qend(line, oq))) next
        open = ""; line = substr(line, j) } }' <<<"$3"
}
# breaks (how each escape written in a body quote is read): filing-escape.sh.
. "${BASH_SOURCE[0]%/*}/filing-escape.sh" || return 1
# FC_CASE (the awk function opencase(t) the scanners below read a `case` in a `$(...)` with), pipe_start, piped_from, own_heredoc, stdin_redirs: filing-cause-case.sh.
. "${BASH_SOURCE[0]%/*}/filing-cause-case.sh" || return 1
# uncommented <command>: the command with the text of each shell comment made spaces, as bash reads no word in it: a `#`
# that starts a word outside a quote, up to the end of its line (a backslash there continues no line). A quote in a
# comment then opens no quote, so the quote that opens the body is found after it. A `$(` or a backquote in a double
# quote starts shell text again, as in unquoted (the stack m, depth d; c[d] the open ( in a $(...) part, st[d] where its
# text starts: FC_CASE, read by masked with each character made x that was read in a quote opened inside the part, qd
# the depth of the last quote open at it), so a `#` line in `"$(cat <<EOF` ... `)"` is a comment; a comment there hides
# its `)`, but not the backquote that ends a backquote part (one in a quote or not), as Bash finds that end first; an
# escaped backquote (`\``) in such a comment ends no part. It and unquoted keep the length in bytes (LC_ALL=C, gawk).
uncommented() {
  LC_ALL=C awk "$FC_CASE"'function masked(p, a, z,  r, j) { for (j = a; j <= z; j++) r = r (qd[j] > p ? "x" : substr(o, j, 1)); return r }
    { s = s (NR > 1 ? "\n" : "") $0 }
    END {
      ws = 1; d = 0; m[0] = ""
      for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1); nx = substr(s, i + 1, 1); t = m[d]
        for (qd[i] = d; qd[i] && m[qd[i]] !~ /^[sad]$/; qd[i]--) ;
        # Bash finds the end of a backquote part before it reads a comment in it, and a backslash there skips the next
        # character (`\`` ends no part), so in such a comment the pair is text of the comment.
        if (t == "c" && ch == "\\" && nx != "\n" && m[d - 1] == "b") { o = o "  "; qd[i + 1] = qd[i]; i++; continue }
        if (t == "c" && ch == "`" && m[d - 1] == "b") { d -= 2; o = o ch; ws = 0; continue }
        if (t == "c") { if (ch == "\n") { d--; ws = 1 } else ch = " "; o = o ch; continue }
        # ws: the character before ends a word (a blank or an operator outside a quote, with no backslash before it); a
        # line continuation (a backslash before a newline) is no character, so it keeps ws.
        sh = t == "" || t == "p" || t == "b"
        if (sh && ch == "#" && ws) { m[++d] = "c"; o = o " "; continue }
        if (ch == "\\" && t != "s") { o = o ch nx; qd[i + 1] = qd[i]; i++; if (nx != "\n") ws = 0; continue }
        o = o ch
        if (t == "d" && ch == "$" && nx == "(") { m[++d] = "p"; c[d] = 0; o = o nx; qd[i + 1] = qd[i]; i++; st[d] = i + 1; ws = 1; continue }
        if (t == "d" && ch == "`") { m[++d] = "b"; ws = 1; continue }
        if (sh) {
          ws = ch ~ /[ \t\n;&|()<>]/
          if (ch == "\"") m[++d] = "d"; else if (ch == q) m[++d] = (substr(s, i - 1, 1) == "$" ? "a" : "s")
          else if (t == "b" && ch == "`") d--
          else if (ch == "`") { m[++d] = "b"; ws = 1 }
          else if (t == "p" && ch == "(") c[d]++
          else if (t == "p" && ch == ")") { if (c[d]) c[d]--; else if (!opencase(masked(d, st[d], i - 1))) d-- } }
        else if ((t == "d" && ch == "\"") || (t != "d" && ch == q)) { d--; ws = 0 } }
      printf "%s", o }' q="'" <<<"$1"
}
# unquoted <command>: the command with the text in each quote made x (the quote marks kept), so a `<<WORD` written in a
# quote (`echo 'Use <<EOF'`) is no here-document. A `$(` or a backquote in a double quote starts shell text again, up to
# its own `)` or backquote, so the `<<'EOF'` of `--body "$(cat <<'EOF'` stays. d: the depth of the stack m of what each
# open part is ("" shell text, s '...', a $'...', d "...", p $(...), b `...`); c[d]: the open ( in a $(...) part, st[d]
# where its text starts (FC_CASE). A line continuation (a backslash before a newline) in a double quote is kept as
# written, as Bash drops it there and joins the word (`"crea\<newline>te"` is `create`); in a $'...' it is text, made x.
unquoted() {
  LC_ALL=C awk "$FC_CASE"'{ s = s (NR > 1 ? "\n" : "") $0 }
    END {
      d = 0; m[0] = ""
      for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1); nx = substr(s, i + 1, 1); t = m[d]
        if (t == "s") { if (ch == q) { d--; o = o ch } else o = o "x"; continue }
        if (t == "a" || t == "d") {
          if (t == "d" && ch == "\\" && nx == "\n") { o = o ch nx; i++; continue }
          if (ch == "\\") { o = o "xx"; i++; continue }
          if ((t == "a" && ch == q) || (t == "d" && ch == "\"")) { d--; o = o ch; continue }
          if (t == "d" && ch == "$" && nx == "(") { m[++d] = "p"; c[d] = 0; o = o ch nx; i++; st[d] = i + 1; continue }
          if (t == "d" && ch == "`") { m[++d] = "b"; o = o ch; continue }
          o = o "x"; continue }
        o = o ch
        if (ch == "\\") { o = o nx; i++; continue }
        if (ch == q) m[++d] = (substr(s, i - 1, 1) == "$" ? "a" : "s")
        else if (ch == "\"") m[++d] = "d"
        else if (t == "b" && ch == "`") d--
        else if (t == "p" && ch == "(") c[d]++
        else if (t == "p" && ch == ")") { if (c[d]) c[d]--; else if (!opencase(substr(o, st[d]))) d-- } }
      printf "%s", o }' q="'" <<<"$1"
}
# heredocs <command>: the command as Bash reads its here-documents: each body as written (a `#` line in it is Markdown,
# a quote ends nothing), and the shell text around the bodies with its comments made spaces (uncommented), so a
# `## Cause` comment after a body is no heading. A body starts on the line after the one (with its line continuations)
# that holds its `<<WORD`, and ends at a line that is only WORD (tabs before it taken off for a `<<-`). A blank line goes
# before the bodies and in place of each end word, so a body starts and ends a paragraph. The text after the bodies is
# read again from its start, as Bash reads it. With a second argument `0`, the bodies are left out (each is one blank
# line): only the shell text stays, where the options are read, so a quote or a `#` in a body changes no comment after it.
# With `2`, each body line and end word is made spaces of its own length and no blank line is added, so the text keeps
# the command's length (in bytes) and a place in it is the same place in the command (filing_parts). With a span
# `<from> <to>` (places in bytes in the command, as filing_cmd's `at` prints them) after the mode, only the shell text
# in the span and the bodies of the `<<WORD`s in it are kept: a later command's text and here-document are left out.
heredocs() {
  # LC_ALL=C (exported to the awks): the awk below and Bash's ${u:0:at} and ${s:at} all count bytes. In a UTF-8 locale
  # mawk counts bytes and Bash counts characters, so each multibyte character before a `<<WORD` line moved the cut into
  # the body.
  local -x LC_ALL=C
  local s=$1 nb=${2:-1} from=${3-} to=${4-} o='' r='' u q ru rq at ops op w line raw nl base lo hi p kb
  while [ -n "$s" ]; do
    # r: the shell text read so far, without the bodies. The text after a body is read on from it, not from a new
    # start, so a quote open when the body began (`"$(cat <<EOF` ... `)"`) is still open: its closing `"` opens none,
    # and a `#` after it starts a comment. The part read from r (ru, rq; an x after it keeps its last newline) is cut
    # off the front, not a count of characters, as awk can count bytes where bash counts characters.
    u=$(uncommented "$r$s") at='' ops=''
    q=$(unquoted "$u")
    if [ -n "$r" ]; then
      ru=$(uncommented "${r}x"); ru=${ru%x}; rq=$(unquoted "${ru}x"); rq=${rq%x}
      u=${u#"$ru"}; q=${q#"$rq"}
    fi
    # at: where the first line that holds a `<<WORD` outside quotes ends (its newline); ops: the words of its `<<WORD`s,
    # with a `-` before each one of a `<<-`. A run of `<` is counted across line continuations: three are a here-string.
    read -r at ops < <(U=$u Q=$q awk 'BEGIN {
      q = ENVIRON["Q"]; u = ENVIRON["U"]; n = length(q)
      for (i = 1; i <= n; i++) {
        ch = substr(q, i, 1)
        if (ch == "\\") { i++; continue }
        if (ch == "\n") { if (ops != "") { print i, ops; exit } continue }
        if (ch != "<") continue
        p = i
        for (k = 0; i <= n; )
          if (substr(q, i, 1) == "<") { k++; i++ } else if (substr(q, i, 2) == "\\\n") i += 2; else break
        d = ""; if (substr(q, i, 1) == "-") { d = "-"; i++ }
        while (substr(q, i, 1) ~ /[ \t]/) i++
        if (k == 2 && match(substr(u, i), /^["\047]?[A-Za-z_][A-Za-z_0-9]*/)) {
          w = substr(u, i, RLENGTH); gsub(/["\047]/, "", w); ops = ops " " (p - 1) ":" d w; i += RLENGTH }
        i-- } }')
    # base: where u (and s) starts in the command. With a span, only its shell text is kept (lo and hi: where it starts
    # and ends in u, clipped to u).
    base=$((${#1} - ${#s}))
    if [ -z "$at" ]; then at=${#u}; fi
    lo=0 hi=$at
    if [ -n "$from" ]; then lo=$((from - base)) hi=$((to - base)); ((lo > 0)) || lo=0; ((hi < at)) || hi=$at; ((hi > lo)) || hi=$lo; fi
    o+=${u:lo:hi - lo}
    [ -n "$ops" ] || break
    [ "$nb" = 2 ] || o+=$'\n'
    r+=${s:0:at}; s=${s:at}
    for op in $ops; do
      # A body is kept when its `<<WORD` is in the span (or with no span).
      p=$((base + ${op%%:*})) op=${op#*:} w=${op#-} kb=1
      [ -z "$from" ] || { ((p >= from && p < to)) || kb=0; }
      while [ -n "$s" ]; do
        line=${s%%$'\n'*} raw=${s%%$'\n'*} nl=''
        if [[ $s == *$'\n'* ]]; then s=${s#*$'\n'} nl=$'\n'; else s=''; fi
        if [ "$nb" = 2 ]; then o+=${raw//?/ }$nl; fi
        if [ "$op" != "$w" ]; then while [[ $line == $'\t'* ]]; do line=${line:1}; done; fi
        if [ "$line" = "$w" ]; then [ "$nb" = 2 ] || o+=$'\n'; break; fi
        [ "$nb" != 1 ] || [ "$kb" = 0 ] || o+=$line$'\n'
      done
    done
  done
  printf '%s' "$o"
}
# filing_read <hook input>: reads the issue text of a filing command, once, for no_cause and no_design: 0 when the
# command files an issue, with one entry for each issue it files (filing_parts) in FT_TEXTS, FT_TIS, FT_OS,
# FT_UNREADS, FT_DWS, FT_DWODDS, FT_STDINS and FT_RAWS, each as filing_part reads it; 1 when it files none (the eight are then not set).
FT_TEXTS=() FT_TIS=() FT_OS=() FT_UNREADS=() FT_DWS=() FT_DWODDS=() FT_STDINS=() FT_RAWS=()
filing_read() {
  local cmd t p k n d pre='' bo parts=()
  cmd=$(jq -r '.tool_input.command // ""' <<<"$1" 2>/dev/null) || return 1
  # d: the folder the command runs in, the hook input's cwd (the hook's own folder when it gives none). pre: the text and parts
  # before this one, whose `cd` commands are read with the part's own (cd_dir): a part may start inside an earlier
  # part's `if`, loop or `{ }` group, where a cd may be skipped. bo: pre as filing_part reads its part (o), with the line
  # break it ends in kept (heredocs drops it), so the `cd` that ends a line before the part stays one word:
  # `cd<newline>gh issue create` is no `cdgh`.
  d=$(jq -r '.cwd // empty | strings' <<<"$1" 2>/dev/null); [ -n "$d" ] || d=$PWD
  t=$(heredocs "$cmd" 0); t=${t//$'\\\n'/}; t=${t//[\"\']/}
  [[ $t =~ (^|[[:space:];\&|])(ask[[:space:]]+[^[:space:]]+|[^[:space:];\&|]*conveyor\.sh)[[:space:]]+testissue([[:space:]]|$) ]] || files "$1" || return 1
  FT_TEXTS=() FT_TIS=() FT_OS=() FT_UNREADS=() FT_DWS=() FT_DWODDS=() FT_STDINS=() FT_RAWS=()
  mapfile -d '' parts < <(filing_parts "$cmd"); printf -v t '%s' "${parts[@]}"; pre=${cmd:0:${#cmd} - ${#t}}
  # A part with more than one `"$(cat <file>)"` body word is read once for each, so each file is checked alone.
  for p in "${parts[@]}"; do
    k=0 bo=$(heredocs "$pre" 0); [[ $pre != *$'\n' ]] || bo+=$'\n'
    while :; do
      filing_part "$p" "$k" "$d" "$bo"
      FT_TEXTS+=("$FT_TEXT") FT_TIS+=("$FT_TI") FT_OS+=("$FT_O") FT_UNREADS+=("$FT_UNREAD") FT_DWS+=("$FT_DW") FT_DWODDS+=("$FT_DWODD") FT_STDINS+=("$FT_STDIN") FT_RAWS+=("$FT_RAW")
      n=$FT_NCAT k=$((k + 1))
      [ "$k" -lt "$n" ] || break
    done
    pre+=$p
  done
}
# filing_parts <command>: the command cut into one part for each issue it files, each part ended by a NUL byte. A part
# starts at a `gh issue create` (or `new`, with gh's flags before and after `issue`; `issue` or the subcommand may be a word with a `$` or a backquote,
# as `gh "$noun" "$sub"`; a `$(...)` or backquote part in such a word, as `gh "$(printf %s issue)" create`, is one word
# with its blanks, with one level of parentheses in it (w); but not the value of `-R` or `--repo`: `gh issue --repo "$repo" list` files none), an `ask <project> testissue` or a curl or
# wget command or a `gh api` that names an issues list (each post is an issue), or a curl with an `--expand-url` or `--expand-request-target` (whose `{{name}}` parts can name it), that starts a word outside a quote, a comment and a here-document body; text before the second is the first's. The first starts at the command's start, or, when it is a curl or wget post inside a `(...)` or backquote part, at its own place (rest_data reads toplevel, which would mask it: `cat > >(echo $(curl ...))` starts at `curl`), and the text before it is then no part's. A nested gh or testissue first part still starts at the command's start, as filing_cmd finds its command in the whole text (`u=\`cd x; gh issue create --body "$(cat b.md)"\``). The `&` of a redirection (`&>x`, `2>&1`) and the `|` of `>|x` end no command, and nor does the `)` of a `<(...)` or `>(...)`, at any depth, or of a `case` pattern in it, before the issues list or the `--expand-url` (`> >(cat)`, `> >(cat | (cat))`). No part starts in the rest of the command a part starts (up to its `;`, `&`, `|`, newline, `(` or backquote): `--user-agent curl` is a value, not a curl.
# Each issue's sections and labels are read in its own part, so a `## Cause` or a `## Design` in one issue lets no
# other issue pass. The places are found in the command with its comments made spaces, its bodies made spaces
# (heredocs 2) and its quoted text made x (unquoted), all of which keep its length in bytes (LC_ALL=C, as in heredocs).
# The words are then read as Bash reads them (t): a line continuation and the quote marks are dropped, and a quoted or
# \-escaped character is its own character, or x when it is a space or a character that ends a word, so
# `gh issue 'create'` and `gh \<newline> issue create` start an issue and `--title 'x; gh issue create'` starts none.
# p[k] is the place in the command where the word part of t's character k starts (its first dropped mark).
filing_parts() {
  local -x LC_ALL=C
  local s=$1 at p=0 h y
  h=$(heredocs "$s" 2); y=$(toplevel "${h//x/y}")
  while read -r at; do if [[ $at == f* ]]; then at=${at#f}; [ "${y:at:1}" != x ] || p=$at; continue; fi; printf '%s\0' "${s:p:at - p}"; p=$at; done < <(unquoted "$h" | FP_H=$h awk "$FC_CASE"'
    { s = s (NR > 1 ? "\n" : "") $0 }
    END {
      h = ENVIRON["FP_H"]; q = "\047"; t = ""; n = 0; st = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (!st) st = i
        if (c == "\\" && nx == "\n") { i++; continue }
        if (c == "\"" || c == q || (c == "$" && (nx == "\"" || nx == q))) continue
        if (c == "\\") { i++; c = substr(h, i, 1); if (c ~ /[ \t\n;&|()`<>]/) c = "x" }
        else if (c == "x") { c = substr(h, i, 1); if (c ~ /[ \t\n;&|()`<>]/) c = "x" }
        t = t c; p[++n] = st; st = 0 }
      # In a `>(...)` or `<(...)` each nested `(` and `)` and each `case` pattern `)` (opencase, read in t0) is made M (d: depth, b[d]: its text start),
      # so r reads it whole (`> >(cat | (cat))`, `> >(case x in x) :;; esac)`); the readers below read M as the `(` or `)` it was (`$(curl A) $(curl B)`: two).
      M = sprintf("%c", 1); gsub(M, "x", t); t0 = t; for (i = d = 0; ++i <= n;) { c = substr(t, i, 1); if (d && c == "(") { b[++d] = i + 1; t = substr(t, 1, i - 1) M substr(t, i + 1) }
        else if (d && c == ")") { if (!opencase(substr(t0, b[d], i - b[d]))) d--; if (d) t = substr(t, 1, i - 1) M substr(t, i + 1) }
        else if (c == "(" && i > 1 && substr(t, i - 1, 1) ~ /[<>]/) { d = 1; b[1] = i + 1 } }
      v = "([ \t]+-[^ \t\n]+([ \t]+[^- \t\n;&|][^ \t\n;&|]*)?)*"
      e = "([$][(" M "]([^()" M "]|[(" M "][^()" M "]*[)" M "])*[)" M "]|`[^`]*`|[$])"; w = "([^ \t\n;&|()`$" M "]|" e ")*" e "([^ \t\n;&|()`$" M "]|" e ")*"
      f = "(gh(-write)?" v "[ \t]+(issue|" w ")" v "[ \t]+((create|new)|" w ")|(ask[ \t]+[^ \t\n;&|]+|[^ \t\n;&|]*conveyor[.]sh)[ \t]+testissue)([ \t\n;&|)" M "]|$)"
      r = "([^;&|\n)]|[<>]&|&>|>[|]|[<>][(][^()]*[)])*"; f = f "|([^ \t\n;&|]*/)?((curl|wget)|gh(-write)?" v "[ \t]+api)[ \t]" r "repos/[^/ \t\n;&|]+/[^/ \t\n;&|]+/issues([^/A-Za-z0-9_.-]|$)"; f = f "|([^ \t\n;&|]*/)?curl[ \t]" r "[ \t]--expand-(url|request-target)([ \t\n;&|)<>`" M "]|$)"
      for (o = 0; match(substr(t, o + 1), f); o = j) {
        i = o + RSTART; j = i
        if ((i == 1 || substr(t, i - 1, 1) ~ "[ \t\n;&|(`" M "]") && substr(t, i, RLENGTH) !~ "[ \t](-R|--repo)[ \t]+[^ \t\n;&|]+[ \t\n;&|)" M "]?$") { if (k++) print p[i] - 1; else if (substr(t, i, RLENGTH) ~ "^([^ \t\n;&|]*/)?(curl|wget)[ \t]") print "f" (p[i] - 1); if (match(substr(t, i), "^([^;&|\n()`" M "]|[<>]&|&>|>[|])*") && RLENGTH > 1) j = i + RLENGTH - 1 } } }')
  printf '%s\0' "${s:p}"
}
# shell_word <text>: the shell word that starts the text, printed as Bash reads it, with its quotes and backslashes taken
# out (`body=@"$f"` is `body=@$f`, `'a b.md'` is `a b.md`). In a `$'...'` quote `\n`, `\t` and `\r` are that
# character and `\\`, `\'` and `\"` the character after the backslash; in a double quote a backslash goes only before
# `$`, a backquote, `"` or `\`. It ends at an unquoted blank or a character that ends a word
# (`;`, `|`, `&`, `<`, `>`, `)`, a backquote: `-<<<'text'` is `-`).
shell_word() {
  local s=$1 w='' i=0 c q=''
  while ((i < ${#s})); do
    c=${s:i:1}
    i=$((i + 1))
    if [ "$q" = a ]; then
      if [ "$c" = "'" ]; then q=''
      elif [ "$c" = '\' ]; then
        c=${s:i:1} i=$((i + 1))
        case $c in n) w+=$'\n' ;; t) w+=$'\t' ;; r) w+=$'\r' ;; \\ | \' | \") w+=$c ;; *) w+=\\$c ;; esac
      else w+=$c; fi
      continue
    fi
    if [ -n "$q" ]; then
      if [ "$c" = "$q" ]; then q=''
      elif [ "$q" = '"' ] && [ "$c" = '\' ] && [[ ${s:i:1} == [\$\`\"\\] ]]; then w+=${s:i:1}; i=$((i + 1))
      else w+=$c; fi
      continue
    fi
    case $c in
      "'" | '"') q=$c ;;
      '\') w+=${s:i:1}; i=$((i + 1)) ;;
      '$') if [ "${s:i:1}" = "'" ]; then q=a i=$((i + 1)); elif [ "${s:i:1}" != '"' ]; then w+=$c; fi ;;
      [[:space:]\;\|\&\<\>\)\`]) break ;;
      *) w+=$c ;;
    esac
  done
  printf '%s' "$w"
}
# filing_cmd <text>: the simple command of the text that files the issue (gh's `issue create` or `new`, gh's `issue`
# with a subcommand set at run time, as `gh issue "$sub"`, or with `issue` set at run time too, as `gh "$noun" "$sub"`, which issue_files reads by its body options, or a
# `testissue`; with none, a `gh issue` whose subcommand is made by an expansion and that carries a body option, then
# gh's `api`, but not one that files.jq reads as no filing, such as a PATCH of one issue, so a later post to the list is the filing), printed; with neither at a command's start, the one command that names one in a later word, and nothing
# when more than one does or one beside a match at a start (`... | xargs gh api ...; gh api ...`); the text whole when
# no command does. A command ends at an unquoted `;`, `&`, `|` or newline (a `&` of a redirection, `2>&1`, `<&0` or `&>x`, ends none, nor does the `|` of `>|`, `2>|x`: redirbar), or at the `)` or backquote that closes
# the `(` or backquote it is in; a `$(...)` or a backquote
# part in it (`--body "$(cat x.md)"`, `--title "`printf x`"`) is part of it. The words of a nested part are not read when a command is matched, so `u=$(gh issue create ...)` is
# the command in the `$(`; of two matches the one that starts first is taken, so a `gh issue create` in a title's
# `$(...)` is not. A match starts its command (after `NAME=value` words and wrappers such as `command` or `env`): `gh issue create` in a
# later word (`printf '%s\n' gh issue create`) is an argument, no command. The words are read as Bash reads them: the quote marks are dropped, and a quoted or \-escaped blank
# or character that ends a word is x, so `printf '%s' 'gh issue create'` files nothing and `gh issue 'create'` does.
# The body options are read in this command only: a `--body-file`, a `$(cat <file>)` or a `< file` in a later
# command (`; printf '%s' --body-file good.md`) is no body of the issue. The text has its comments made spaces and its
# line continuations taken out (j of filing_part), or kept (one outside a quote is no character of a word, as Bash reads
# it); the ends are found outside quotes (unquoted, which keeps the length). A `&` of a redirection (`2>&1`, `<&3`, `&>x`) ends nothing, as in pipe_start, and nor does the `|` of `>|` (redirbar): `--body-file - < good.md 2>&1 <<BAD` and `--body-file - < good.md 2>|/dev/null <<BAD` are one command each. With a second argument `at`, the place (in
# bytes) and the length of the command are printed, `<place> <length>`, in place of its text, and a backquote part
# is read as a `$(...)` is, not as an end.
filing_cmd() {
  local -x LC_ALL=C
  local s=$1 a l w xs xl best='' api='' any='' n=0 v='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
  # c: the start of a simple command: its `NAME=value` words, then any wrappers that run the next word as the program,
  # each maybe with a path, with only the options that keep it so: `command -p`, `exec -c -l -a <name>`, `nohup`,
  # `time -p`, `env -i -u <name>`, `sudo -E -H -n -u <user> -g <group>`, `timeout` with `-k`, `-s`, `-v` and
  # `--foreground` or `--preserve-status` before its duration. `command -v gh ...` runs no gh. A `gh issue create` or
  # `gh api` in a later word (`printf '%s\n' gh issue create --body-file x`) is an argument. b: `bash` with no option, only
  # before a bash script `conveyor.sh` or `foreman.sh`, q: the rest of its word, only with a letter, digit, `_`, `.`, `/` or `~` first; any other start, a `$` too (its value is not known), can be an option bash refuses
  # (`bash /usr/bin/gh`, `bash -c ':' gh`, `bash --conveyor.sh`, `bash $'--conveyor.sh'`, `bash +Zconveyor.sh` and `bash "${opt}/conveyor.sh"` run no gh; dash as `sh` stops in them). G: gh or gh-write, maybe with a path, or `conveyor.sh gh-write`.
  local p='([^[:space:]]*/)?' e='[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+' o='[[:space:]]+[^[:space:]]+'
  local r="command([[:space:]]+-p)*|exec([[:space:]]+(-[cl]+|-a${o}))*|nohup|time([[:space:]]+-p)*|env([[:space:]]+(-i|-u${o}))*"
  r+="|sudo([[:space:]]+(-[EHn]+|-[ug]${o}))*"
  r+="|timeout([[:space:]]+(--foreground|--preserve-status|-v|-[ks]${o}))*[[:space:]]+[0-9][^[:space:]]*"
  local c="^[[:space:]]*(${e})*(${p}(${r})[[:space:]]+(${e})*)*" b="(${p}bash[[:space:]]+)?" q='([A-Za-z0-9_./~][^[:space:]]*)?'
  local G="(${p}gh(-write)?|${b}${q}conveyor\\.sh[[:space:]]+gh-write)"
  # I: gh's `issue`, or a word with a `$` or a backquote that can be `issue` (`gh "$noun" "$sub"`, as filing_parts reads it).
  local I='(issue|[^-[:space:]]*[$`][^[:space:]]*)'
  local f="(${G}${v}[[:space:]]+${I}${v}[[:space:]]+(create|new)|(${b}${q}foreman\\.sh[[:space:]]+)?ask[[:space:]]+[^[:space:]]+[[:space:]]+testissue|${b}${q}conveyor\\.sh[[:space:]]+testissue)([[:space:]]|\$)"
  local fl=${f/\)?ask/)ask} g="${G}${v}[[:space:]]+api([[:space:]]|\$)" ex='' loose='' # fl: f in a later word, with `ask` only after a foreman.sh word (`bash $'--foreman.sh' ask ...` runs nothing).
  # gi: gh's `issue` with a `$` in its subcommand word (`"$sub"`, `$(...)`): it can be `create`, so it files the issue, and the one that starts first of it and f's matches is
  # taken; a written subcommand (`gh issue view 7`) files none. Before it only gh's `issue` option is read: `-R <repo>`, `--repo <repo>`, `-R<repo>`, `--repo=<repo>`; any other option matches no gi.
  # x (ex): any options, then a subcommand word with a `$` or backquote, and a body option (xb); xw: a written subcommand after gi's options (`gh issue -R "$r" comment 7 --body x`), which files none, so a later `gh api` is read.
  local ro="([[:space:]]+(-R|--repo)${o}|[[:space:]]+(-R[^[:space:]]+|--repo=[^[:space:]]*))*" xb='(^|[[:space:]])(--body(-file)?|-b|-F)([[:space:]=]|$)'
  local gi="${G}${v}[[:space:]]+${I}${ro}[[:space:]]+([^-[:space:]][^[:space:]]*)?\\\$" x="${G}${v}[[:space:]]+${I}${v}[[:space:]]+[^-[:space:]]*[\$\`]" xw="${G}${v}[[:space:]]+${I}${ro}[[:space:]]+[^-\$\`[:space:]][^\$\`[:space:]]*([[:space:]]|\$)"
  while read -r a l w; do [[ $w =~ ${c}${g} ]] && ! jq -cn --arg c "${s:a:l}" '{tool_input: {command: $c}}' | jq -e -f "${BASH_SOURCE[0]%/*}/files.jq" >/dev/null 2>&1 && continue
    if [[ $w =~ ${c}${f} || $w =~ ${c}${gi} ]] && { [ -z "$best" ] || [ "$a" -lt "${best% *}" ]; }; then best="$a $l"; fi
    # xs: x at the command's start; xl: x in any word (`if gh issue \`echo create\` --body ...`: c takes no `if` as a start).
    xs='' xl=''; [[ $w =~ ${c}${x} && ! $w =~ ${c}${xw} && $w =~ $xb ]] && xs=1; [[ $w =~ (^|[[:space:]])${x} && ! $w =~ (^|[[:space:]])${xw} && $w =~ $xb ]] && xl=1
    if [ -n "$xs" ] && { [ -z "$ex" ] || [ "$a" -lt "${ex% *}" ]; }; then ex="$a $l"; fi
    if [[ $w =~ ${c}${g} ]] && { [ -z "$api" ] || [ "$a" -lt "${api% *}" ]; }; then api="$a $l"; fi
    # any: with no match at a command's start (a wrapper c does not know, `xargs gh api ...`), the one command that names either anywhere in its words, read alone.
    # n: how many commands do. loose: one names it only in a later word, so it can run gh. Of two (`printf '%s\n' gh api -F body=@x.md; ... | xargs gh api ...`), or a loose one
    # beside a match at a start, which one runs gh cannot be told, so no command's body options are read. `sh <file>` runs no gh (gh is no script; dash stops in conveyor.sh).
    [[ $w =~ ${c}${p}sh[[:space:]]+[^-[:space:]] ]] && continue
    if [[ $w =~ (^|[[:space:]])($fl|$gi|$g) || $w =~ ${c}${f} ]] || [ -n "$xl" ]; then n=$((n + 1)) any="$a $l"; [[ $w =~ ${c}($f|$gi|$g) ]] || [ -n "$xs" ] || loose=1; fi
  done < <(unquoted "$s" | FC_S=$s FC_BQ=${2:-} awk "$FC_CASE"'{ q = q (NR > 1 ? "\n" : "") $0 }
    END {
      s = ENVIRON["FC_S"]; n = length(q); d = 0; b[0] = 1; t[0] = ""; e = "[ \t\n;&|()`<>]"
      # With `at`, a backquote part is nested as a `(...)` is (o[d]: what opened depth d), so the place the command
      # ends is not cut at a backquote in its body (`--body "It fails. \`true\`"`). p[d]: where the part starts (FC_CASE).
      bq = ENVIRON["FC_BQ"] == "at"
      for (i = 1; i <= n; i++) {
        ch = substr(q, i, 1); c = substr(s, i, 1); if (c == "\n") c = " "
        if (ch == "\\") { x = substr(s, ++i, 1); if (x == "\n") continue; if (x ~ e) x = "x"; t[d] = t[d] x; continue }
        if (ch == "\"" || ch == "\047") continue
        if (ch == "x" && c ~ e) c = "x"
        if (ch == "`" && k[d] == "`") { print b[d] - 1, i - b[d], t[d]; d--; t[d] = t[d] c; continue }
        if (ch == "(" || ch == "`") { t[d] = t[d] c; b[++d] = i + 1; p[d] = i + 1; t[d] = ""; k[d] = ch; continue }
        if (ch == ")" && k[d] == "(" && !opencase(substr(q, p[d], i - p[d]))) { print b[d] - 1, i - b[d], t[d]; d--; t[d] = t[d] c; continue }
        if (ch ~ /[;&|\n)]/ && !(ch == "&" && substr(q, i - 1, 1) != "&" && redirand(q, i)) && !(ch == "|" && redirbar(q, i))) { print b[d] - 1, i - b[d], t[d]; b[d] = i + 1; t[d] = ""; continue }
        t[d] = t[d] c }
      for (; d >= 0; d--) print b[d] - 1, n + 1 - b[d], t[d] }')
  [ -n "$best" ] || best=$ex
  [ -n "$best" ] || best=$api
  if [ -n "$best" ]; then [ -z "$loose" ] || return 0; elif [ "$n" -gt 1 ]; then return 0; elif [ "$n" -eq 1 ]; then best=$any; fi
  [ -n "$best" ] || best="0 ${#s}"
  if [ "${2:-}" = at ]; then printf '%s' "$best"; else printf '%s' "${s:${best% *}:${best#* }}"; fi
}
# toplevel <command>: the command with each character inside a `(...)` or a backquote part outside quotes (a `$(...)`,
# also one in a double quote: unquoted) made x, which keeps its length: a `--body-file` or a `< file` written in a
# title's `$(printf ...)` or `` `printf ...` `` is none of the command's own. A `)` that ends a case pattern ends no
# part (FC_CASE; b[d]: where the text of the part at depth d starts).
toplevel() {
  local -x LC_ALL=C
  unquoted "$1" | TL_S=$1 awk "$FC_CASE"'{ q = q (NR > 1 ? "\n" : "") $0 }
    END {
      s = ENVIRON["TL_S"]; d = 0; o = ""
      for (i = 1; i <= length(q); i++) {
        ch = substr(q, i, 1)
        if (ch == "\\") { o = o (d ? "xx" : substr(s, i, 2)); i++; continue }
        if ((ch == ")" && k[d] == "(" && !opencase(substr(q, b[d], i - b[d]))) || (ch == "`" && k[d] == "`")) { d--; o = o (d ? "x" : ch); continue }
        o = o (d ? "x" : substr(s, i, 1))
        if (ch == "(" || ch == "`") { k[++d] = ch; b[d] = i + 1 } }
      printf "%s", o }'
}
# nested <toplevel> <prefix>: 0 when the place after <prefix> (counted in bytes, as toplevel counts) is inside a
# `(...)`. <toplevel> is toplevel of the command with each `x` made `y`, so an `x` there is one toplevel made.
nested() {
  local -x LC_ALL=C
  [ "${1:${#2}:1}" = x ]
}
# body_file <command>: BF the body file the command names, and BF_AT the place in the command where its option starts
# (filing_part reads the `cd` commands before it); 1 when it names none. `--body-file` (and the `-F` of
# `gh issue create`) takes a file name. `gh api`'s `-F` and `--field` take a field (`key=value`): only a `body=@<file>`
# one names a body file, the part after the `@` (a `title=x` field is none, so the next option is read). `-f` and
# `--raw-field` send `@<file>` as text. The options are found outside quotes (unquoted), so one written in a quoted body
# (`--body 'Use -F body=@x.md'`) is text, and so is one in a `$(...)` (toplevel: a title's `$(printf ...)`); a value is read as one shell word, so `-F body=@"$f"` and `-Fbody=@x.md` name
# their files. Bash and awk both count bytes (LC_ALL=C): an offset in the unquoted text is the same in the command, as
# mawk counts bytes in any locale, and Bash counts a character such as `é` as one. An option that is the value of the word before it (owned, with GH_WORD, filing_part's word pattern: `--title --body-file=x.md` gives gh the title `--body-file=x.md`) names no file.
BF='' BF_AT=0 GH_WORD="((\\\$'([^'\\\\]|\\\\.)*'|'[^']*'|\"([^\"\\\\]|\\\\.)*\"|\\\\.|\\\$[^'\"[:space:]\\\\]|[^[:space:]'\"\\\\\$])+)"
body_file() {
  local -x LC_ALL=C
  local s=$1 q p=0 at o f m re='(^|[[:space:];&|(])((--body-file|--field)([[:space:]]+|=)|-F[[:space:]=]*)'
  q=$(unquoted "$(toplevel "$s")")
  while [[ ${q:p} =~ $re ]]; do
    at=${q:p}
    at=${at%%"${BASH_REMATCH[0]}"*}
    o=$((p + ${#at})) m=("${BASH_REMATCH[@]}")
    p=$((o + ${#m[0]}))
    f=$(shell_word "${s:p}")
    [ -n "$f" ] && ! owned "${s:0:o + ${#m[1]}}" "${m[2]}" "$GH_WORD" || continue
    if [ "${m[3]}" != --body-file ] && [[ $f == *=* ]]; then
      [[ $f == body=@?* ]] || continue
      f=${f#body=@}
    fi
    BF=$f BF_AT=$o
    return 0
  done
  return 1
}
# cd_dir <dir> <text> [<bytes>] [<before>]: the folder that a command started in <dir> is in at the end of the text (its
# first <bytes> bytes when given and not empty: an offset body_file counts in bytes is cut in bytes, as a character such
# as `é` is more than one), the command text <before> it read first, printed, as a relative body file is read from
# there. A `cd` that surely runs in the hook's shell before the end moves it: one outside quotes and comments, outside
# parentheses (a subshell, or a `$(...)`), at the text start or after `;`, a lone `&` or a line break, or after `&&`
# with only `&&` after it to the end (else it may be skipped while the rest runs), with no compound command word before
# it (`if`, `then`, `do`, `case`, `{`, `}`, `function` or their ends, also one a redirection touches, as in `{>x`: the
# cd may be in a branch, a loop or a body that never runs), and not in a pipe or sent to the background. Its folder must
# exist (a `cd` that fails moves nothing): a relative one from the one before it, and a bare `cd`, `~` or `~/<path>`
# from $HOME. A `cd` inside a backquote part that closes before the text end (`` --title "`cd x; printf y`" ``) runs in a
# subshell and leaves the folder as it was; one in a part still open at the end runs in the shell the end is in, after the
# backquote as after a `;` (unless an escaped backquote nests it deeper). Any other `cd`, `pushd` or `popd` word (`(cd x)`,
# `a || cd x`, `cd x | y`, `then :; cd x`), or a folder that cannot be known from the text (`cd -`, an option, an expansion,
# a redirection in its command), prints nothing, and a later relative `cd` keeps it unknown.
cd_dir() {
  local -x LC_ALL=C
  local d=$1 s q p=0 at a b r n o c e tail cond nl re='(^|[[:space:];&|({`])(cd|pushd|popd)([[:space:];&|)<>`]|$)'
  local kw='(^|[[:space:];&|()])(if|then|else|elif|fi|while|until|for|select|do|done|case|esac|function|\{|\})([[:space:];&|()<>]|$)'
  s=${4-}${2:0:${3:-${#2}}}
  s=$(uncommented "$s"); s=${s//$'\\\n'/}
  q=$(unquoted "$s")
  while [[ ${q:p} =~ $re ]]; do
    at=${q:p}
    at=${at%%"${BASH_REMATCH[0]}"*}
    b=${q:0:p + ${#at} + ${#BASH_REMATCH[1]}}
    p=$((${#b} + ${#BASH_REMATCH[2]}))
    # b: the text before the word, its blanks at the end (nl) taken off; tail: the text from the operator that ends the cd.
    nl=${b##*[![:space:]]} b=${b%"${b##*[![:space:]]}"}
    # cond: 0 the cd surely runs, 1 it runs after an `&&`, 2 it may not run in this shell (the folder is then unknown).
    # A line break in nl ends the command before the cd, unless an operator comes before it (`a &&<newline>cd x`).
    r=${q:p}; n=${r%%[$';&|\n)']*}; tail=${r:${#n}}
    case $b in '' | *';') cond=0 ;; *'&&') cond=1 ;; *'|') cond=2 ;; *'&') cond=0 ;; *) cond=2; [[ $nl != *$'\n'* ]] || cond=0 ;; esac
    # A cd inside a backquote part (an odd count of unescaped backquotes before it, a `\`` one left out, counted after
    # uncommented, which keeps the backquote that ends a part even in a comment) runs in that part's subshell. A part
    # that closes before the text end (``: "`:<newline>cd x<newline>`"``) leaves the folder as it was. A part still
    # open at the end holds the end too (`` u=`cd x; gh issue create --body-file y` ``): its cd moves the folder there,
    # and its backquote starts a command. A cd after an escaped backquote (`\``) may be in a nested part: folder unknown.
    c=${b//\\?/}; c=${c//[^\`]/}; e=${q:p}; e=${e//\\?/}
    if [ $((${#c} % 2)) = 1 ]; then
      [[ $e != *\`* ]] || continue
      [[ $b != *\` ]] || cond=0; [[ ${b//\\\\/} != *'\`'* ]] || cond=2
    fi
    [ "${BASH_REMATCH[2]}" = cd ] || cond=2
    # A compound command (`if`, a loop, `case`, a `{ }` group or a function body) before the cd may skip it while the
    # text after it runs: `if false; then :; cd x; fi` has `;` before the cd, yet Bash never runs that cd.
    [[ ! $b =~ $kw ]] || cond=2
    o=${b//[^(]/} c=${b//[^)]/}; [ "${#o}" = "${#c}" ] || cond=2
    case $tail in '||'* | '&&'*) ;; '|'* | '&'*) cond=2 ;; esac
    [ "$cond" != 1 ] || [[ ${tail//&&/} != *[$';&|\n']* ]] || cond=2
    if [ "$cond" = 2 ]; then d=''; continue; fi
    r=${r%%[!$' \t']*}
    a=$(shell_word "${s:p + ${#r}}")
    # A redirection in the cd's command makes the folder unknown: `cd >x y` goes to y, Bash skips `cd y >/dev/null/out`.
    [[ $n != *[\<\>]* ]] || a='$'
    case $a in
      '' | '~') d=$HOME ;;
      *[\$\`]* | -*) d='' ;;
      \~/*) d=$HOME/${a#\~/} ;;
      /*) d=$a ;;
      *) [ -z "$d" ] || d=$d/$a ;;
    esac
    [ -z "$d" ] || [ -d "$d" ] || d=''
  done
  printf '%s' "$d"
}
# bcut <text> <place> <length>: BCUT, the bytes of the text from the place, as many as the length (filing_cmd and
# heredocs count places in bytes, and Bash counts a character such as `é` as one).
BCUT=''
bcut() {
  local -x LC_ALL=C
  BCUT=${1:$2:$3}
}
# at_dir <dir> <file>: the file as read from the folder (cd_dir), printed; 1 when it is relative and the folder is not
# known.
at_dir() {
  case $2 in /*) printf '%s' "$2" ;; *) [ -n "$1" ] || return 1; printf '%s/%s' "$1" "$2" ;; esac
}
# inline_bodies <text> <pre> <ask> <word> <here>: IB_TEXT, the headings' text of the inline bodies in the text (u of filing_part
# up to the end of its filing command), each body word read as Bash makes it (breaks, shell_word) and then as Markdown
# (unfenced); <pre>, <ask> and <word> are filing_part's patterns. A repeated body option has a body word for each: the
# longest match finds the last body, and the text before it is searched again. The option takes its value as gh's flag
# parser does (`--body <v>`, `--body=<v>`, `-b <v>`, `-b<v>`: `-bText$'\n...'` too), and one that is the value of the
# option before it (owned: `--title -b'x'`) is none. at: where the body word starts in the text, as rest has no line
# continuations (each is two characters fewer in rest). A `<<<` here-string opens a body too when <here> is 1
# (filing_part hs), as it is the stdin of `--body-file -`; one of another fd (`3<<<`: otherfd) opens none. Bash needs
# no space before `<<<` (`-<<<'...'`), so a word may touch it. filing_part does not call it when the body is a file (fb).
IB_TEXT='' IB_RAW=0
inline_bodies() {
  local s=$1 pre=$2 ask=$3 w=$4 rest n at r i ats=() hr='' fv=''
  IB_TEXT=''; [ "${5-}" != 1 ] || hr="|${w}?<<<[[:space:]]*"; rest=${s//$'\\\n'/}
  while [[ $rest =~ ${pre}(${ask}|--body[[:space:]]+|-b[[:space:]]*|(--body|-b)=${hr}|${GH_FIELDOPT}) ]]; do
    n=${#BASH_REMATCH[0]} i=${#BASH_REMATCH[1]}; at=$n; r=${s:0:at}; r=${r//$'\\\n'/}
    while [ "${#r}" -lt "$n" ]; do at=$((at + n - ${#r})); r=${s:0:at}; r=${r//$'\\\n'/}; done
    if owned "${rest:0:i}" "${rest:i:n-i}" "$w" || otherfd "${rest:i:n-i}"; then :; elif [[ ${rest:i:n-i} =~ ^${GH_FIELDOPT}$ ]]; then [ -n "$fv" ] || { r=$(shell_word "$(breaks "${s:at}")"); [[ $r != body=* ]] || fv=$r; }; else ats=("$at" "${ats[@]}"); fi; rest=${rest:0:i}
  done
  # The body is the last body word alone, as gh files the last of a repeated `--body` (an earlier one with a line never
  # stands in), and as Bash joins its quotes (`'-'$'\t~~~'` is `-`, a tab and `~~~`): the text around it (a title's
  # `$'x\nBenefit: y'`) is none of it. With no body option, the last `gh api` field `body=<text>` (fv, read as Bash gives it to gh, as dw_bodies reads it) is the body: a `body=` or a quote in its text (`See body=Benefit: x`) starts no line. With neither (or a `body=@<file>` field), all the text but its here-strings (nohere) is read, and either quote may open the body.
  IB_RAW=0; [ "${#ats[@]}" -gt 0 ] || [[ $fv != body=* || $fv == body=@* ]] || { IB_TEXT=$(unfenced 0 '' "${fv#body=}")$'\n'; return 0; }
  [ "${#ats[@]}" -gt 0 ] || { IB_TEXT=$(unfenced 1 '' "$(breaks "$(nohere "$s")")")$'\n' IB_RAW=1; return 0; }
  IB_TEXT=$(unfenced 0 '' "$(shell_word "$(breaks "${s:ats[-1]}")")")$'\n'
}
# filing_part <part> [<k>] [<dir>] [<before>]: reads one issue's part of a filing command (filing_parts): FT_TEXT the text it carries (see
# no_cause), FT_TI 1 for a `testissue` and FT_O the part without its comments and here-document bodies, FT_UNREAD the
# path of the body file it names when that file cannot be read (else empty), FT_DW the body text the Done-when check
# reads (issue_no_donewhen), FT_DWODD a body option word it cannot read (dw_bodies), FT_STDIN the stdin redirections of a filing command with `--body-file -` that gives stdin more than once or in a form stdin_reds cannot read (stdin_redirs, stdin_words; else empty). FT_NCAT: how many `"$(cat <file>)"` body
# words the part has; the text read carries the file of the one numbered k (from 0, the default). A relative body file
# is read from <dir> (the folder the command starts in, the current one by default) moved by the `cd` commands before
# it (cd_dir), in <before> (the command text before the part, with its comments and here-document bodies left out, as
# in FT_O) and in the part.
FT_TEXT='' FT_TI=0 FT_O='' FT_UNREAD='' FT_NCAT=0 FT_DW='' FT_DWODD='' FT_STDIN='' FT_RAW=0
filing_part() {
  local cmd=$1 k=${2:-0} d=${3-$PWD} f t ti=0 fc='' bd r='' bo=${4-}
  # u: the command with its shell comments made spaces (uncommented), as bash reads no word in them. o: u with its
  # here-document bodies left out (heredocs), so a quote in a body (`It's`) opens no quote that hides a comment after the
  # body. The options (`ask ... testissue`, `--body-file`, its `< file`, `--label`) are read in o: one written in a
  # comment or a body is none.
  local u o sf=''
  u=$(uncommented "$cmd")
  o=$(heredocs "$cmd" 0)
  # j: o with its line continuations (a backslash before a newline) taken out, as Bash reads its words.
  local j=${o//$'\\\n'/}
  FT_UNREAD='' FT_NCAT=0 FT_DWODD='' FT_STDIN='' f=''
  # jc: the command in j that files the issue (filing_cmd): its body options are read there, not in a later command.
  local jc ja
  jc=$(filing_cmd "$j"); ja=${j%%"$jc"*}
  # ti: a testissue in jc, not in a later command (`gh api -X PATCH ...; sh conveyor.sh testissue`), or in j with no jc.
  t=${jc:-$j} t=${t//[\"\']/}
  [[ $t =~ (^|[[:space:];\&|])(ask[[:space:]]+[^[:space:]]+|[^[:space:];\&|]*conveyor\.sh)[[:space:]]+testissue([[:space:]]|$) ]] && ti=1
  # A relative body file is read from the folder the command is in where it names the file (cd_dir), not from the
  # hook's own folder: `cd /tmp/x && gh issue create --body-file body.md` files /tmp/x/body.md. BF_AT is the place in
  # jc; ja, the part of j before jc, makes it the place in j, so the `cd` commands before jc are read.
  # sn: the filing command's stdin redirections (stdin_reds, in q2 up to se). Bash gives stdin only the last, so with two or more (`< good.md <<BAD`, `<<EOF <<<'text'`) or one it cannot read, no stdin text is the body. hs 1: a `<<<` here-string is the body (inline_bodies, dw_bodies) only with `--body-file -` and at most one stdin redirection: gh files an inline body (`--body "It breaks." <<<'text'`).
  local sp se us h2 ps oh q2 sn hs=0 fb=0
  h2=$(heredocs "$cmd" 2); sp=$(filing_cmd "$h2" at); sp=${sp:-0 0}; se=$((${sp% *} + ${sp#* })); q2=$(unquoted "$h2"); sn=$(stdin_reds "$q2" "${sp% *}" "$se")
  if body_file "$jc"; then
    f=$BF bd=$(cd_dir "$d" "$j" "$((${#ja} + BF_AT))" "$bo")
    # `--body-file -` reads the body from stdin: a `< file` redirect names that file (stdin_file in lib.sh) when it is the only stdin redirection (sn 1). It reads jc outside its `$(...)` (toplevel), with its line continuations taken out: `<\` and `<< 'text'` on the next line are one `<<<` here-string, no `< file`.
    [ "$f" != - ] || { sf=1; { [ "$sn" = 1 ] && f=$(stdin_file "$(toplevel "$jc")"); } || f=-; }; [ "$f" = - ] || fb=1
    if [ "$f" != - ] && { ! r=$(at_dir "$bd" "$f") || [ ! -f "$r" ] || ! fc=$(cat "$r" 2>/dev/null); }; then FT_UNREAD=${r:-$f}; fi
  fi
  [ "$f" != - ] || case $sn in 0 | 1) hs=1 ;; *) FT_STDIN=$(stdin_words "$h2" "$q2" "${sp% *}" "$se"); FT_STDIN=${FT_STDIN:-"<"} ;; esac
  # A line inside a fenced code block (``` or ~~~) is no heading: the headings are read from the text without its fences.
  local hc='' raw=0 hd=$'(^|[^<])<<-?[ ]*[\'"]?[A-Za-z_]'
  # A command with a here-document (a `<<WORD`, at its line end or with more after it: `<<EOF; echo done`) holds its body as written: `\n` there is text, and a quote
  # ends nothing; so does a body file (read apart from the command). In an inline body a written `\n` in a `$'...'` quote
  # is a line break; elsewhere it is a backslash and an n, which starts or ends no fence and starts no heading (breaks);
  # `\\n` is a backslash and an n. The quote that opens the body is the one that closes it.
  # In u a quote, a `<<WORD` or a heading in a comment is read as none. An inline body is found and read in u; a here-document body is read from cmd, as a `#` line in it
  # is Markdown, not a comment, and the text around it from u (heredocs). The `<<WORD` is looked for outside quotes (unquoted): one in a quote is text. A `<<<` is
  # a here-string, no here-document: its last two `<` start none. It is looked for in hq (below), the unquoted text with its line continuations
  # taken out after the quotes are made x (one in a quote is text), as Bash joins `<\` at a line end and a next-line `<<` into one `<<<`.
  # The headings are read up to the end of the command that files the issue (se: where it ends in cmd, found by filing_cmd
  # in cmd with its bodies made spaces, as heredocs 2 and uncommented keep the places): a later command's inline text or
  # here-document (`; printf '%s\n' $'## Cause\n...'`) is no text of the issue. They are read from where the command that pipes into it starts (ps, pipe_start): a body piped in
  # (`cat <<EOF | gh issue create --body-file -`) is there; an earlier command's (`cat <<EOF; gh ...`) or one whose output goes away (`cat <<EOF >x |`) is not. No command found (`0 0`) reads no text. A piped command's text is read only when it gives the body as written (piped_from: a bare `cat` into `--body-file -`).
  ps=$(piped_from "$q2" "${sp% *}" "$f" "$se")
  # sf: `--body-file -` with two or more stdin redirections (stdin_redirs: `<<<'x' <<BAD`, `< good.md <<BAD`) files the last alone, as Bash gives stdin only the last: none is read, and the checks refuse it naming them (FT_STDIN, unread_refusal).
  local rs=''; [ -z "$sf" ] || rs=$(stdin_redirs "$h2" "$q2" "${sp% *}" "$se"); if [[ $rs == *$'\n'* ]]; then FT_TEXT='' FT_RAW=0 FT_TI=$ti FT_O=$o FT_UNREAD='' FT_DW='' FT_DWODD='' FT_STDIN=${rs//$'\n'/, }; return 0; fi
  # dw: the body text the Done-when check reads (issue_no_donewhen), as gh is given it: a here-document as written, the inline bodies read as Bash reads them (dw_bodies) and a body file whole,
  # each with its fenced blocks kept. Only the here-documents gh reads as the body are read (heredoc_span: not a title's `--title "$(cat <<EOF ...)"`). With none (a here-document of the filing command itself that gh does not read, own_heredoc `no`), the inline bodies are read in h2, where the bodies are spaces (`--body "It breaks." <<EOF` files `It breaks.`).
  # hsp: the span heredoc_span prints; hs keeps the here-string flag the inline readers below are given. hq: the text of that span in q2 (cut in bytes, bcut, as heredoc_span counts them) without its line continuations: the here-document branch is taken only for a `<<WORD` there (own_heredoc `body` has one), so a title's here-document sends no `--body $'...'` or `"$(cat <file>)"` body to it.
  local dw='' dl='' dc='' hsp hq=''; oh=$(own_heredoc "$q2" "${sp% *}" "$se" "$f"); hsp=$(heredoc_span "$q2" "${sp% *}" "$se" "$oh" "$ps" "$f") || oh=no; [ "$oh" = no ] || { bcut "$q2" "${hsp% *}" $((${hsp#* } - ${hsp% *})); hq=${BCUT//$'\\\n'/}; }
  if [ "$oh" = body ] || { [ "$oh" != no ] && [[ $hq =~ $hd ]]; }; then dw=$(heredocs "$cmd" 1 "${hsp% *}" "${hsp#* }"); hc=$(unfenced 0 "" "$dw")
  else
    if [ "$oh" = no ]; then bcut "$h2" "$ps" $((se - ps)); else bcut "$u" "$ps" $((se - ps)); fi; us=$BCUT
    # `ask <project> testissue <test file> <title> <body>` has no --body (a `--body` in its text is text): its body is
    # the word after the title. A word is parts with no unquoted space: $'...', '...', "...", a \-escaped character
    # or a bare one. The last group is the quote that opens the body. The words before `ask` or `--body` are matched
    # whole from the command start (pre), so an `ask ... testissue` or a `--body "` written inside a quote (a gh title)
    # is text: the body quote comes from the real `--body`.
    local w=$GH_WORD
    local pre="^(([[:space:];&|]|${w})*[[:space:];&|])?" rest
    local ask="(ask[[:space:]]+${w}|[^[:space:]]*conveyor\\.sh[\"\']?)[[:space:]]+[\"\']?testissue[\"\']?[[:space:]]+${w}[[:space:]]+${w}[[:space:]]+"
    rest=${u//$'\\\n'/}
    # A body word `"$(cat <file>)"` or `"$(< <file>)"` (of `ask ... testissue` or `--body`) carries that file's text: it is
    # read as a body file. cw: the file word, with no expansion and no character that ends a word. Each such word is
    # found in the filing command (jc; one in a later command is no body of the issue), as the quotes are (the text
    # before a match is searched again), into cats in command order; this read takes the one numbered k, and FT_NCAT is
    # how many there are, so filing_read reads each one as its own entry: a second one (a later
    # `--body "$(cat good.md)"`) never stands in for the body that lacks a section. cv: the value cb reads, dw_bodies's only cat body.
    local cw="((\\\$'([^'\\\\]|\\\\.)*'|'[^']*'|\"([^\"\\\\\$\`]|\\\\.)*\"|\\\\.|[^][:space:]'\"\\\\\$()<>;&|\`])+)"
    local cv="(\"?)[\$][(](cat[[:space:]]+|<[[:space:]]*)${cw}[[:space:]]*[)]" cb; cb="${pre}(${ask}|--body[[:space:]]+|-b[[:space:]]*|(--body|-b)=)${cv}"
    # cpos: where each one's `ask` or `--body` word starts in jc, as its file is read from the folder of the `cd`
    # commands before it, in ja and in jc up to there. One inside a `(...)` (nested: a title's `$(printf %s --body "$(cat x.md)" | wc -c)`) is none, and so is one that is no whole word (dw_catend: `"$(cat a.md)"x`) or an option's value (owned: `--title -b"$(cat x.md)"`).
    local cats=() cpos=() cr=$jc cf tl cq cl cn cg
    if [ -z "$f" ]; then
      tl=$(toplevel "${jc//x/y}")
      while [[ $cr =~ $cb ]]; do
        cq=${BASH_REMATCH[-6]} cl=${#BASH_REMATCH[0]} cn=${#BASH_REMATCH[1]} cg=${BASH_REMATCH[-4]}
        nested "$tl" "${cr:0:cn}" || owned "${cr:0:cn}" "${cr:cn:cl-cn}" "$w" || ! dw_catend "$cq" "${cr:cl}" || cats=("$cg" "${cats[@]}") cpos=("$cn" "${cpos[@]}")
        cr=${cr:0:cn}
      done
    fi
    FT_NCAT=${#cats[@]}
    if [ "$k" -lt "$FT_NCAT" ]; then
      f=$(shell_word "${cats[k]}") bd=$(cd_dir "$d" "$ja${jc:0:cpos[k]}" '' "$bo")
      if cf=$(at_dir "$bd" "$f") && [ -f "$cf" ] && fc=$(cat "$cf" 2>/dev/null); then :; else FT_UNREAD=${cf:-$f}; fi
    fi
    # The quotes are found and read in us, u up to the end of the filing command. A stdin body that cannot be read (`--body-file -`, hs 0: `<<<'text' <<BAD`) gives no text, as inline_bodies reads all the text when it finds no quote. fb 1: the body is a file (`--body-file good.md`, or `--body-file -` with one `< good.md`), which gh files alone, so no text of the command (a title, `"Benefit: x"` or `"$(printf ' --body ...')"`) is read as a body.
    [ "$fb" = 1 ] || { [ "$f" = - ] && [ "$hs" = 0 ]; } || { inline_bodies "$us" "$pre" "$ask" "$w" "$hs"; hc+=$IB_TEXT raw=$IB_RAW; }
    [ "$fb" = 1 ] || dw_part "$us" "$pre" "$ask" "$w" "$cv" "$k" "$f" "$d" "$bo" "$ja${jc:0:FT_NCAT ? cpos[FT_NCAT - 1] : 0}" "$hs" "${cats[@]: -1}"
  fi
  hc=${hc//$'\002'/\\n} # A `"$(cat <file>)"` body's file is in dw and hc only when it is the last body (dl), as gh files the last: after a later inline body an earlier one's file is in neither (dc is empty), and after a later `"$(cat <file>)"` body the last file (dc, which dw_part adds to dw) is read in its place.
  if [ "$k" -lt "$FT_NCAT" ] && { [ -z "$dl" ] || [ "$k" -lt $((FT_NCAT - 1)) ]; }; then fc=$dc; elif [ -n "$fc" ]; then dw+=$'\n'$fc; fi; [ -z "$fc" ] || hc+=$'\n'$(unfenced 0 "" "$fc")
  # A curl or wget post of a body written in the part gives GitHub its JSON `body` only: the checks read it (rest_body).
  # It is read in j, not jc: filing_cmd takes a later `gh api` read (`curl ... --json ...; gh api .../issues`) over the
  # curl, and a curl or a `gh api` to an issues list starts its own part (filing_parts), so j has no other post to one.
  if rest_data "$j" && rest_post; then dw=$(rest_body) && hc=$(unfenced 0 "" "$dw") raw=0 FT_DWODD='' FT_STDIN=''; fi
  FT_TEXT=$hc FT_RAW=$raw FT_TI=$ti FT_O=$o FT_DW=$dw
}
# has_heading <title>: 0 when FT_TEXT has a `## <title>` heading: the line whole, exactly two hashes, at a line start (up
# to three spaces before them, as Markdown allows), after a newline or the quote that opens the body, so '### Cause' and
# a mention of '## What happens now' in a sentence are no heading.
has_heading() {
  local hs=$'(^|\n|["\'])[ ]{0,3}##[[:space:]]+' he=$'[ \t]*(\n|$)' t=${1// /\\ }
  [[ $FT_TEXT =~ ${hs}${t}${he} ]]
}
# filing_each <check>: 0 when the check is 0 for one issue of the command filing (read by filing_read), with FT_TEXT,
# FT_TI, FT_O, FT_UNREAD, FT_STDIN, FT_DW, FT_DWODD and FT_RAW set to that issue's; 1 when it is 0 for none.
filing_each() {
  local i
  for i in "${!FT_TEXTS[@]}"; do
    FT_TEXT=${FT_TEXTS[i]} FT_TI=${FT_TIS[i]} FT_O=${FT_OS[i]} FT_UNREAD=${FT_UNREADS[i]} FT_DW=${FT_DWS[i]} FT_DWODD=${FT_DWODDS[i]-} FT_STDIN=${FT_STDINS[i]-} FT_RAW=${FT_RAWS[i]-0}
    "$1" && return 0
  done
  return 1
}
# no_cause: 0 when the command filing (read by filing_read) files a fix issue with no `## Cause` section; FT_UNREAD is
# then that issue's.
no_cause() { filing_each issue_no_cause; }
# issue_no_cause: 0 when the issue read into FT_TEXT, FT_TI and FT_O is a fix issue with no `## Cause` section.
issue_no_cause() {
  has_heading Cause && return 1
  if has_heading 'What happens now' || [ "$FT_TI" = 1 ]; then return 0; fi
  grep -qiE "(^|[[:space:]])(--label|-l)(=|[[:space:]]+)?[\"']?([^[:space:]\"']*,)?bug([,\"'[:space:]]|\$)" <<<"$FT_O"
}
# cause_refusal: the refusal text of no_cause: NO_CAUSE, or, when the body the command gives cannot be read, a text that
# names its file or its stdin redirections (unread_refusal), as its Cause section could not be seen.
cause_refusal() { unread_refusal '"## Cause" section' || printf '%s' "$NO_CAUSE"; }
# no_design: 0 when the command filing (read by filing_read) files an issue with a `## What to build` section and no
# `## Design` section.
no_design() { filing_each issue_no_design; }
issue_no_design() {
  has_heading 'What to build' && ! has_heading Design
}
# no_benefit: 0 when the command filing (read by filing_read) files an issue with no benefit line; FT_UNREAD is then that
# issue's.
no_benefit() { filing_each issue_no_benefit; }
# issue_no_benefit: 0 when the part read into FT_O and FT_TI files an issue in a form that can be read (issue_files) and
# FT_TEXT has no line that starts (after spaces) with `Benefit:` or `Guards:` and some text. Other commands taken for
# filing (a curl with no body written in it, a GraphQL mutation, a subcommand made by an expansion with no body) are
# held, not refused: they may only read issues, and their body cannot be read. A body word Bash has read, or a curl or
# wget post's JSON `body` (rest_post), starts a line only at its start or after a newline: a quote or `body=` in its
# text (`See "Benefit: a row".`) starts none; so is a `gh api` `-f body=<text>` field (inline_bodies). Command text read whole (FT_RAW 1: no body
# option or field the readers find, as `-fbody=`) starts one after the quote that opens the body or a field's `body=` too, where a quote closes the body: no text.
issue_no_benefit() {
  local b=$'(^|\n)[ \t]*(Benefit|Guards):[ \t]*[^[:space:]]'
  issue_files || return 1
  [ "$FT_RAW" != 1 ] || b=$'(^|\n|["\']|body=)[ \t]*(Benefit|Guards):[ \t]*[^[:space:]"\']'
  ! [[ $FT_TEXT =~ $b ]]
}
# issue_files: 0 when FT_O (its quotes and line continuations taken out) holds gh's or gh-write's `issue create` or
# `issue new` (flags with their values may come before and after `issue`), or FT_TI is 1 (a `testissue`), or it carries
# an issue body: `--body`, `--body-file`, `-b`, `-F <file>` (a `-F` value with no `=`), or a `body=` field (`gh api`'s
# `-f`, `-F`, `--field`, `--raw-field`), so `gh issue "$sub" --body x` is read too; or it posts fields to an issues
# list (`gh api repos/<owner>/<repo>/issues -f title=x`), which makes an issue with no body, or a curl or wget command
# posts a body written in it to one (rest_post of filing-cause-rest.sh: how it is read, `--expand-url '{{x}}'` too). That
# curl is read in all of FT_O first, as filing_cmd takes a later `gh api` read over it; then the command filing_cmd takes.
issue_files() {
  local t=${FT_O//$'\\\n'/} v='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:];&|][^[:space:];&|]*)?)*'
  local s='(^|[[:space:];&|(`])' e='([[:space:];&|)`]|$)' fl='(-f|-F|--field|--raw-field)([[:space:]]+|=)?'
  local bo='(--body(-file)?|-b)([[:space:]=]|$)' bf='-F[[:space:]]*[^-[:space:]=][^[:space:]=]*' o=$t
  local il='(https?://[^/[:space:]]+)?(/api/v3)?/?repos/[^/[:space:]]+/[^/[:space:]]+/issues([^/[:alnum:]_.-]|$)' xt="${s}--expand-(url|request-target)([[:space:];&|)<>\`]|\$)"
  t=${t//[\"\']/}
  [ "$FT_TI" = 1 ] || [[ $t =~ ${s}gh(-write)?${v}[[:space:]]+issue${v}[[:space:]]+(create|new)${e} ]] \
    || [[ $t =~ ${s}${bo} ]] || [[ $t =~ ${s}${bf}${e} ]] || [[ $t =~ ${s}${fl}body= ]] \
    || { [[ $t =~ ${s}${il} || ( $t =~ $xt && $t == *'{{'* ) ]] && { { rest_data "$o" && rest_post; } || { rest_data "$(filing_cmd "$o")" \
      && if [ "$RD_C" = 1 ]; then rest_post; else [[ $t =~ ${s}${fl}[^[:space:]] ]]; fi; }; }; }
}
# benefit_refusal: the refusal text of no_benefit: NO_BENEFIT, or, when the body the command gives cannot be read, a text
# that names its file or its stdin redirections (unread_refusal).
benefit_refusal() { unread_refusal '"Benefit:" line' || printf '%s' "$NO_BENEFIT"; }
# rest_data, rest_body, rest_post: filing-cause-rest.sh; no_donewhen, nohere, dw_bodies, dw_part, donewhen_refusal: filing-donewhen.sh; no_exceptions, NO_EXCEPTIONS: filing-exceptions.sh.
. "${BASH_SOURCE[0]%/*}/filing-cause-rest.sh" && . "${BASH_SOURCE[0]%/*}/filing-donewhen.sh" || return 1
. "${BASH_SOURCE[0]%/*}/filing-exceptions.sh" || return 1
