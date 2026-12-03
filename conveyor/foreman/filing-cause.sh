#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-cause.sh: the Foreman's filing checks, sourced by foreman.sh, whose filing hook calls them; it uses foreman.sh
# files and lib/issueform.sh ISSUEFORM_WHY (issue_no_donewhen, in filing-donewhen.sh, which it sources, the last of the
# checks; issue_no_exceptions in filing-exceptions.sh). It is a file of its own so that a change to it selects its tests
# and only them. Its name selects them (conveyor/foreman/filing-cause.test.sh, its stem and `.test.sh`) in both the
# engine's selector and .conveyor/test-changed.sh, which finds only a test whose name starts with the source's stem.
# filing_read <hook input> reads a filing command by an allowlist (filing_shape): one plain command, `gh issue create`
# with `--body-file <path>` (or `-F <path>`), or `foreman.sh ask <project> testissue <test file> <title> <body>`. Any
# other shape is refused whole (FT_REFUSE), and its parts are never read. The checks then read the issue's body: the body
# file (body_read), or the testissue body word.
# issue_no_cause: 0 when it is a fix issue with no `## Cause` section: it has a `## What happens now` section or a `bug`
# label (`--label bug`, `-l foo,bug`, `--label=bug`); `testissue` always files with the pack's type label (`bug` in this
# pack), so it counts as a fix issue too.
# issue_no_design: 0 when it has a `## What to build` section and no `## Design` section.
# issue_no_benefit: 0 when it has no line `Benefit: <text>` or `Guards: <text>`, as lib.sh benefit_line asks of
# `ask <project> card` and `testissue`: a direct `gh issue create` goes through no ask.
# check-issue.sh (`conveyor.sh foreman check-issue`) reads a body file with the same body_read and checks.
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
# interrupt the paragraph. With <mark> 1 (the benefit hold, BENEFIT in lib/benefit.sh, and its port) each line is kept: a line
# in a block gets \001 before it and its opening fence \002, and its closing fence stays as it is.
unfenced() { # <inline> <quote> <text> [<mark>]
  awk -v inline="$1" -v bq="$2" -v q="'" -v dq='"' -v mark="${4:-0}" '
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
          if (oq == "" || !(j = qend(substr(c, k + 1), oq))) { if (mark == 1) print "\002" line; next }
          open = ""; line = substr(substr(c, k + 1), j); continue }
        # A closing fence is up to three columns past the item indent, tabs counted to their column.
        c = line; if (col(line) - W < 4) sub(/^[ \t]*/, "", c); k = 0
        while (substr(c, k + 1, 1) == open) k++
        r = substr(c, k + 1); sub(/^[ \t]*/, "", r)
        if (k >= n && r == "") { open = ""; if (mark == 1) print line; next }
        if (k >= n && inline == 1 && isq(substr(r, 1, 1))) { open = ""; print r; next }
        # The quote that the block follows ends its text, so the block ends there too: a title whose written \n became a
        # line break ends at its closing quote, not at its line. The rest of the line is read again from that quote.
        if (oq == "" || !(j = qend(line, oq))) { if (mark == 1) print "\001" line; next }
        open = ""; line = substr(line, j) } }' <<<"$3"
}
# BODY, BODY_WHY: the body body_read read, or why it read none. BODY_MAX: the largest body file it reads, in bytes.
BODY='' BODY_WHY='' BODY_MAX=262144
# body_real <var> <path>: p_realpath's path in <var>, its own trailing newlines kept (the `x`), as $() alone strips them:
# a temp folder "tmp<newline>" was checked as the folder "tmp".
body_real() { local r; r=$(p_realpath "$2" && printf x) && r=${r%x} && printf -v "$1" '%s' "${r%$'\n'}"; }
# body_read <path> <root>: BODY, the issue body in the file (a CRLF line end read as LF, as issueform reads it), and 0;
# else BODY_WHY, why it read none, which starts with the path as given, and 1. The file is opened first, and each check
# is of the file it opened (body_open): after the open, its folder is resolved from inside it (p_devino and p_realpath:
# lib/portable.sh, which the caller sources), and a path, or a symlink, that ends outside $TMPDIR (/tmp when it is not
# set) and outside <root> (the repository; with <root> empty, the temp folder alone) is refused, and so is a file in a
# folder below them that is another user's or writable by another user (body_safe), a file whose
# device and inode are not those of the file open, as named in that folder (a link changed between the open and the
# check) or, after the read, as the path names it then (a link changed during the check: gh opens the path again),
# a file that is no readable regular file, and
# one over BODY_MAX bytes, counted in the one read of the open file, which stops one byte past the limit.
# The checks cover the file only at hook time, not when gh opens the path again after the hook (body_open's last check).
# check-issue.sh and filing_read both read a body file with it, with CONVEYOR_MAIN as <root>.
body_read() {
  local fd rc
  BODY='' BODY_WHY=''
  [ -e "$1" ] || { BODY_WHY="$1: no such file"; return 1; }
  # Checked before the open too: opening a FIFO for read waits for a writer.
  [ -f "$1" ] || { BODY_WHY="$1: not a regular file"; return 1; }
  # The group keeps the 2>/dev/null to the open: on exec alone it would stay on the shell's stderr after it.
  { exec {fd}<"$1"; } 2>/dev/null || { BODY_WHY="$1: the file cannot be read"; return 1; }
  body_open "$1" "$2" "$fd"; rc=$?
  exec {fd}<&-
  return "$rc"
}
# body_at <folder> <name> <allowed folder>...: a line with the device and inode of <name> in <folder> (empty when it is
# not there), a line with the length of its path, the path (the folder it is in, and its name there), then, on exit 3,
# the folder that body_safe refused. A <name> that is a symlink is followed, a folder at a time, up to 40 links. The folder is resolved and
# checked, and the inode read, in one subshell that has changed into it: all name that one folder, whatever a link in
# the path names before or after. Its path is from the external `pwd -P` (getcwd); Bash's own `pwd -P` resolves the
# folder's old path by name again, so a link there can move it. Exit 1 when a folder cannot be entered or the name is no
# file name, 2 when the folder is in no allowed folder, 3 when body_safe refuses one on the way up.
body_at() (
  local name=$2 t n=0 w rc=0
  cd -P -- "$1" 2>/dev/null || exit 1
  while [ -L "$name" ] && ((n++ < 40)); do
    t=$(readlink -- "$name" && printf x) && t=${t%x} && t=${t%$'\n'} && [ -n "$t" ] || exit 1
    [[ $t != */* ]] || { cd -P -- "${t%/*}/" 2>/dev/null || exit 1; }
    name=${t##*/}
  done
  [[ -n $name && $name != . && $name != .. ]] || exit 1
  t=$(env pwd -P && printf x) && t=${t%x} && t=${t%$'\n'} || exit 1
  # Checked before the inode is read: once each folder up to the allowed one is the user's alone, no other user can
  # move it or put a file in it, so the file read by name is one the user put in the allowed folder.
  w=$(body_safe "${@:3}" && printf x) || rc=$?
  ((rc == 0 || rc == 2 || rc == 3)) || exit 1
  w=${w%x} t=${t%/}/$name
  printf '%s\n%s\n%s%s' "$(p_devino "$name")" "${#t}" "$t" "${w%$'\n'}"
  exit "$rc"
)
# body_safe <allowed folder>...: 0 when the folder the shell is in, or one above it, is an allowed folder (by device and
# inode, read as the walk up by `..` reaches it), and each folder below that one is the user's own and writable by no
# other user (no group or other write bit; also not when its group is the user's own, `id -g`, as a umask of 002 makes
# it: that group can have other members, as staff on macOS has): a folder another user can write to, a parent of the
# body path they control, can be moved out of the allowed folder, or be given a file from outside, after the check. 2
# when the walk reaches the root (/) first; 3, with the path of the folder (from the external `pwd -P`), when a folder is another user's or
# writable by one; 1 when a folder cannot be read. Run in a subshell: it changes the folder.
body_safe() (
  local a s up o n=0 ok=" "
  for a; do s=$(p_devino "$a") && ok+="${s/ /:} "; done
  s=$(p_devino .) || exit 1
  while ((n++ < 256)); do
    [[ $ok != *" ${s/ /:} "* ]] || exit 0
    o=$(p_owner .) && [[ $o =~ ^([0-9]+)\ ([0-9]+)\ ([0-7]+)$ ]] || exit 1
    [[ ${BASH_REMATCH[1]} == "$EUID" ]] && (((8#${BASH_REMATCH[3]} & 8#022) == 0)) || { env pwd -P; exit 3; }
    cd -P .. 2>/dev/null && up=$(p_devino .) || exit 1
    [ "$up" != "$s" ] || exit 2
    s=$up
  done
  exit 1
)
# body_open <path> <root> <fd>: body_read's checks of the file open on <fd> as <path> (resolved by body_at), and its read.
body_open() {
  local dir=. path='' root='' tmp='' ino='' at n rc=0 k f size
  [[ $1 != */* ]] || dir=${1%/*}/
  body_real tmp "${TMPDIR:-/tmp}" && { [ -z "$2" ] || body_real root "$2"; } \
    || { BODY_WHY="$1: the path cannot be resolved"; return 1; }
  at=$(body_at "$dir" "${1##*/}" "$tmp" ${root:+"$root"}) || rc=$?
  ((rc != 1)) || { BODY_WHY="$1: the path cannot be resolved"; return 1; }
  ino=${at%%$'\n'*} at=${at#*$'\n'} n=${at%%$'\n'*} at=${at#*$'\n'}
  [[ $n =~ ^[0-9]+$ ]] || { BODY_WHY="$1: the path cannot be resolved"; return 1; }
  path=${at:0:n} at=${at:n}
  # A body file is one the Foreman wrote: in the temp folder or in the repository, never one a link points out of them to.
  [[ $rc != 2 && ($path == "$tmp"/?* || (-n $root && $path == "$root"/?*)) ]] \
    || { BODY_WHY="$1: refused: the file resolves to $path, which is outside the temp folder $tmp${root:+ and the repository $root}"; return 1; }
  ((rc != 3)) || { BODY_WHY="$1: refused: the folder $at, on the way from the file to the temp folder or the repository, is another user's or writable by another user, who could move it or put a file in it"; return 1; }
  k=$(p_devino - <&"$3")
  [ -f "/dev/fd/$3" ] && [ -n "$k" ] && [ "$k" = "$ino" ] \
    || { BODY_WHY="$1: refused: the file changed while it was read (the path no longer names the file opened)"; return 1; }
  f=$(mktemp "$tmp/body.XXXXXX") || { BODY_WHY="$1: no temp file to read it into"; return 1; }
  head -c "$((BODY_MAX + 1))" <&"$3" > "$f" && size=$(wc -c < "$f") || { rm -f -- "$f"; BODY_WHY="$1: the file cannot be read"; return 1; }
  # The read stops one byte past the limit; the size it names is the open file's (p_stat of the descriptor).
  if [ "$((size))" -gt "$BODY_MAX" ]; then
    rm -f -- "$f"; size=$(p_stat - <&"$3"); size=${size%% *}
    [[ $size =~ ^[0-9]+$ ]] && ((size > BODY_MAX)) || size="more than $BODY_MAX"
    BODY_WHY="$1: refused: the file is $size bytes, over the limit of $BODY_MAX bytes"; return 1
  fi
  # Checked last, by the path as given, opened as gh opens it again after the hook (a FIFO is not opened: it waits for a
  # writer): a link in it changed during the check, to point out of the allowed folders, is refused here, not sent to gh.
  # The checks cover the file only at hook time: gh opens the path again after the hook ends, so a swap of the path or a
  # rewrite of the file in place after this line still reaches gh. No check of the path can close that gap; the owner
  # chose to leave it open rather than have the hook change the command to a copy of the checked body.
  k=''; [ -f "$1" ] && k=$(p_devino - 2>/dev/null < "$1")
  [ -n "$k" ] && [ "$k" = "$ino" ] \
    || { rm -f -- "$f"; BODY_WHY="$1: refused: the file changed while it was read (the path no longer names the file opened)"; return 1; }
  BODY=$(cat -- "$f"); rm -f -- "$f"
  BODY=${BODY//$'\r\n'/$'\n'}
}
# SW, SW_BAD: the words strict_words read, or the first shell construct it refused.
SW=() SW_BAD=''
# strict_words <command>: SW, the words of the command as Bash gives them to its program, when it is one plain command:
# words of plain characters, '...' quotes (their text as written, line breaks too) and "..." quotes with no `$`,
# backquote or backslash in them, apart by blanks; a backslash before a line break (a line continuation) is dropped, as
# Bash drops it. Else 1, with SW_BAD naming the first construct of any other kind, in the order written (sw_bad). It
# reads bytes (LC_ALL=C), so a multibyte character is kept whole.
strict_words() {
  local -x LC_ALL=C
  local s=$1 i=0 n=${#1} c w='' on=0 r t
  SW=() SW_BAD=''
  while ((i < n)); do
    c=${s:i:1}
    case $c in
      ' ' | $'\t') ((on)) && SW+=("$w"); w='' on=0 i=$((i + 1)) ;;
      "'") r=${s:i+1}; [[ $r == *"'"* ]] || { SW_BAD="a quote left open (')"; return 1; }
        r=${r%%"'"*} w+=$r on=1 i=$((i + ${#r} + 2)) ;;
      '"') r=${s:i+1}; [[ $r == *'"'* ]] || { SW_BAD='a quote left open (")'; return 1; }
        r=${r%%'"'*} t=${r%%[\$\`\\]*}
        [ "${#t}" = "${#r}" ] || { sw_bad "${r:${#t}:1}" "${r:${#t}+1:1}" ''; return 1; }
        w+=$r on=1 i=$((i + ${#r} + 2)) ;;
      '\') [ "${s:i+1:1}" = $'\n' ] || { sw_bad '\' '' ''; return 1; }; i=$((i + 2)) ;;
      '#') ((on)) || { sw_bad '#' '' ''; return 1; }; w+=$c i=$((i + 1)) ;;
      $'\n' | '|' | ';' | '&' | '<' | '>' | '$' | '`' | '(' | ')' | '{' | '}' | '*' | '?' | '[' | ']' | '~')
        sw_bad "$c" "${s:i+1:1}" "${s:i+2:1}"; return 1 ;;
      *) w+=$c on=1 i=$((i + 1)) ;;
    esac
  done
  ((on)) && SW+=("$w")
  return 0
}
# sw_bad <character> <next> <the one after>: SW_BAD, the construct an unquoted character starts (a `$`, a backquote or
# a backslash in a "..." quote too).
sw_bad() {
  case $1 in
    '|') if [ "$2" = '|' ]; then SW_BAD='a command list (||)'; else SW_BAD='a pipe (|)'; fi ;;
    ';') SW_BAD='a command list (;)' ;;
    $'\n') SW_BAD='a line break, which starts a second command' ;;
    '&') if [ "$2" = '&' ]; then SW_BAD='a command list (&&)'; else SW_BAD='a background job or a redirection (&)'; fi ;;
    '<') case $2$3 in '<<') SW_BAD='a here-string (<<<)' ;; '<'*) SW_BAD='a here-document (<<)' ;; '('*) SW_BAD='a process substitution (<(...))' ;; *) SW_BAD='a redirection (<)' ;; esac ;;
    '>') case $2 in '(') SW_BAD='a process substitution (>(...))' ;; '|') SW_BAD='a redirection (>|)' ;; *) SW_BAD='a redirection (>)' ;; esac ;;
    '$') case $2 in '(') SW_BAD='a command substitution ($(...))' ;; "'") SW_BAD="a \$'...' quote" ;; *) SW_BAD='an expansion ($)' ;; esac ;;
    '`') SW_BAD='a command substitution (`...`)' ;;
    '\') SW_BAD='a backslash (\)' ;;
    '(' | ')') SW_BAD="a subshell or a group ($1)" ;;
    '{' | '}') SW_BAD="a brace ($1)" ;;
    '~') SW_BAD='a tilde (~)' ;;
    '#') SW_BAD='a comment (#)' ;;
    *) SW_BAD="a glob ($1)" ;;
  esac
}
# FS_KIND (gh or testissue), FS_FILE (the --body-file path, as written), FS_REPO (the -R value), FS_PROJECT (testissue's
# project), FS_WHY (why filing_shape refused the command): what filing_shape read. FT_TI and FT_BUG are set there too.
FS_KIND='' FS_FILE='' FS_REPO='' FS_PROJECT='' FS_WHY=''
# filing_shape <command> [<body>]: 0 when the command is, word for word (strict_words), one of the two filing commands
# the hook reads: `gh issue create` with only these options, each as `<option> <value>` or (a long one)
# `<option>=<value>`: --title/-t, --label/-l, --assignee/-a, --milestone/-m, --project/-p, --repo/-R (once, as
# owner/name) and --body-file/-F (once, not `-`, which is stdin); or `[bash] [<path>/]foreman.sh ask <project> testissue
# <test file> <title> <body>`. With <body> 0 (filing_targets, which reads only where it files) a gh command with no
# --body-file is read too. FT_TI is 1 for a testissue, FT_BUG 1 for a label `bug` (one item of a comma list, in any
# letter case, as GitHub reads a label). Else 1, with FS_WHY naming what was
# refused: an inline body (`--body`, `-b`), any other option or word, or a construct strict_words refused.
filing_shape() {
  local i=0 n w o v
  FS_KIND='' FS_FILE='' FS_REPO='' FS_PROJECT='' FS_WHY='' FT_TI=0 FT_BUG=0
  strict_words "$1" || { FS_WHY=$SW_BAD; return 1; }
  n=${#SW[@]}
  if [ "${SW[0]-}" = gh ]; then
    [ "${SW[1]-}" = issue ] && [ "${SW[2]-}" = create ] || { FS_WHY="a gh command that is not gh issue create (gh ${SW[*]:1:2})"; FS_WHY=${FS_WHY:0:200}; return 1; }
    FS_KIND=gh i=3
    while ((i < n)); do
      w=${SW[i]} i=$((i + 1))
      case $w in
        --body | --body=* | -b | -b?*) FS_WHY="an inline body (${w:0:40}), which the hook does not read"; return 1 ;;
        --?*=*) o=${w%%=*} v=${w#*=} ;;
        -[A-Za-z] | --[A-Za-z]*) o=$w; ((i < n)) || { FS_WHY="the option $w with no value"; return 1; }; v=${SW[i]} i=$((i + 1)) ;;
        *) FS_WHY="a word that is no option of gh issue create the hook reads (${w:0:80})"; return 1 ;;
      esac
      case $o in
        --body-file | -F)
          [ -z "$FS_FILE" ] || { FS_WHY='a second --body-file'; return 1; }
          [ "$v" != - ] || { FS_WHY='a body read from stdin (--body-file -)'; return 1; }
          [ -n "$v" ] || { FS_WHY='an empty --body-file'; return 1; }
          FS_FILE=$v ;;
        --repo | -R)
          [ -z "$FS_REPO" ] || { FS_WHY='a second --repo'; return 1; }
          [[ $v =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { FS_WHY="a repository that is not owner/name (${v:0:80})"; return 1; }
          FS_REPO=$v ;;
        --label | -l) v=${v,,}; [[ ,${v// /}, != *,bug,* ]] || FT_BUG=1 ;;
        --title | -t | --assignee | -a | --milestone | -m | --project | -p) ;;
        *) FS_WHY="an option the hook does not read (${o:0:40})"; return 1 ;;
      esac
    done
    [ "${2:-1}" = 0 ] || [ -n "$FS_FILE" ] || { FS_WHY='no --body-file'; return 1; }
    return 0
  fi
  [ "${SW[0]-}" != bash ] || i=1
  w=${SW[i]-}
  [[ $w == foreman.sh || $w == */foreman.sh ]] && [ "${SW[i + 1]-}" = ask ] && [ "${SW[i + 3]-}" = testissue ] \
    || { FS_WHY="a command that is neither gh issue create nor foreman.sh ask <project> testissue (${SW[*]:0:i + 4})"; FS_WHY=${FS_WHY:0:240}; return 1; }
  [[ ${SW[i + 2]} =~ ^[A-Za-z0-9._-]+$ ]] || { FS_WHY="a project name that is not one plain word (${SW[i + 2]:0:80})"; return 1; }
  [ $((n - i - 4)) = 3 ] || { FS_WHY="a testissue with $((n - i - 4)) words after it, not its test file, title and body"; return 1; }
  FS_KIND=testissue FS_PROJECT=${SW[i + 2]} FT_TI=1
}
# FS_REFUSAL: the refusal text of a command filing_shape refuses, with FS_WHY in it. FS_UNREAD: the refusal text of a
# body file body_read does not read, with BODY_WHY in it.
FS_REFUSAL='Not run: the filing hook reads only one plain filing command, and this one has %s. Write the issue body to a temp file first. Then file it with one command, with nothing before or after it: gh issue create --title '"'<title>'"' --body-file <path>. A test file'"'"'s issue is filed as foreman.sh ask <project> testissue <test file> <title> <body>, each word in plain quotes. You can check the body file first with conveyor.sh foreman check-issue <path>.'
FS_UNREAD='Not run: the body file was not read (%s), so its sections could not be checked. Write the body to a file in the temp folder or in the repository, and file it with gh issue create --title '"'<title>'"' --body-file <path>.'
# FILING_TI: a `testissue` word after `ask <project>` or a conveyor.sh word, in a command with its quote marks taken out.
FILING_TI='(^|[[:space:];&|])(ask[[:space:]]+[^[:space:]]+|[^[:space:];&|]*conveyor\.sh)[[:space:]]+testissue([[:space:]]|$)'
# filing_read <hook input>: 1 when its command files no issue (foreman.sh files, and no FILING_TI). Else 0, with either
# FT_REFUSE, the refusal text of a command the hook does not read (filing_shape) or of a body file it cannot read
# (body_read), or FT_DW, the issue's body as gh is given it (the body file, or testissue's body word), FT_TEXT, that body
# with its fenced blocks out (unfenced), and FT_TI and FT_BUG (filing_shape). A relative body file is read from the
# hook input's cwd (the hook's own folder when it gives none). The repository body_read allows is CONVEYOR_MAIN, the
# main checkout, as in check-issue.sh (the temp folder alone when it is not set), never the checkout or folder the
# command runs in: a linked worktree, or a folder outside git, is not the project's repository.
FT_TEXT='' FT_DW='' FT_TI=0 FT_BUG=0 FT_REFUSE=''
filing_read() {
  local cmd t d
  cmd=$(jq -r '.tool_input.command // ""' <<<"$1" 2>/dev/null) || return 1
  t=${cmd//[\"\']/}
  [[ $t =~ $FILING_TI ]] || files "$1" || return 1
  FT_TEXT='' FT_DW='' FT_REFUSE=''
  # shellcheck disable=SC2059 # FS_REFUSAL and FS_UNREAD are the formats, with one %s each
  if ! filing_shape "$cmd"; then printf -v FT_REFUSE "$FS_REFUSAL" "$FS_WHY"; return 0; fi
  if [ "$FS_KIND" = testissue ]; then FT_DW=${SW[-1]}
  else
    d=$(jq -r '.cwd // empty | strings' <<<"$1" 2>/dev/null); [ -n "$d" ] || d=$PWD
    t=$FS_FILE; [[ $t == /* ]] || t=$d/$t
    # shellcheck disable=SC2059
    body_read "$t" "${CONVEYOR_MAIN:-}" || { printf -v FT_REFUSE "$FS_UNREAD" "$BODY_WHY"; return 0; }
    FT_DW=$BODY
  fi
  FT_TEXT=$(unfenced 0 "" "$FT_DW")
}
# has_heading <title>: 0 when FT_TEXT has a `## <title>` heading: the line whole, exactly two hashes, at a line start (up
# to three spaces before them, as Markdown allows), so '### Cause' and a mention of '## What happens now' in a sentence
# are no heading.
has_heading() {
  local hs=$'(^|\n)[ ]{0,3}##[[:space:]]+' he=$'[ \t]*(\n|$)' t=${1// /\\ }
  [[ $FT_TEXT =~ ${hs}${t}${he} ]]
}
# issue_no_cause: 0 when the issue read (FT_TEXT, FT_TI, FT_BUG) is a fix issue with no `## Cause` section.
issue_no_cause() {
  has_heading Cause && return 1
  has_heading 'What happens now' || [ "$FT_TI" = 1 ] || [ "$FT_BUG" = 1 ]
}
# issue_no_design: 0 when the issue read (FT_TEXT) has a `## What to build` section and no `## Design` section.
issue_no_design() {
  has_heading 'What to build' && ! has_heading Design
}
# issue_no_benefit: 0 when FT_TEXT has no line that starts (after spaces) with `Benefit:` or `Guards:` and some text.
issue_no_benefit() {
  local b=$'(^|\n)[ \t]*(Benefit|Guards):[ \t]*[^[:space:]]'
  ! [[ $FT_TEXT =~ $b ]]
}
# issue_no_donewhen: filing-donewhen.sh; issue_no_exceptions, NO_EXCEPTIONS: filing-exceptions.sh.
. "${BASH_SOURCE[0]%/*}/filing-donewhen.sh" && . "${BASH_SOURCE[0]%/*}/filing-exceptions.sh" || return 1
