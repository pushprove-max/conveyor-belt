#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-donewhen.sh: the filing hook's Done-when check (no_donewhen), the last of the five checks of filing-cause.sh,
# which sources this file. It reads the issues filing_read (filing-cause.sh) read, with issueform and ISSUEFORM_WHY of
# lib/issueform.sh. It also holds body_file, the body file filing_part reads for every check. Its name selects its tests (filing-donewhen.test.sh) by its stem.
# dw_bodies <text> <pre> <ask> <word> <cat body> <here>: prints the inline body of the text (us of filing_part: u up to the end of its
# filing command) as gh is given it, for the Done-when check (issue_no_donewhen). A body is the word after `--body`,
# `-b`, the title of `ask <project> testissue` or a `<<<` of stdin (not `3<<<`: otherfd; only when <here> is 1: gh
# reads the here-string, filing_part hs), or the word `body=<text>` after `-f`, `-F`, `--field` or
# `--raw-field`, read as Bash reads it (shell_word): the text after the quote that closes it (`' --title x`) is none of
# it. Only the last body counts, as gh files the last of a repeated `--body` (filing_part refuses two or more `body=`
# fields before this reads them: body_file): an earlier one with a section never stands in for a last one without. A last `body=@<file>` field names a body file, so it prints no text;
# a last `"$(cat <file>)"` body, of the shape filing_part reads (<cat body>, cv) and a whole word (dw_catend), prints
# none and exits 3, so filing_part adds that file's text, and no other; a last `"$(cat` or `"$(<` body of any other
# shape (`"$(cat a.md b.md)"`, `"$(cat a.md)"x`) prints its option word and exits 4.
# The words before the option are matched whole from the text start (pre), as in inline_bodies, so an option written
# inside a quote (a title's `--body "`) is text. A body in any other place (a `printf` piped in) is not read, so the
# check refuses it. A word Bash reads as a body option (`-b<v>`, `--body`, `--body=<v>`) or a field option (`-f<v>`,
# `-F`, `--field`, `--raw-field=<v>`) that is not written bare from its first character (`'-bText'`, `"--body"`, `\-b`,
# `'-f'`) is a shape this reader does not read: it prints that word and
# exits 4, unless the word before it is a bare option of gh's that takes the next word as its value (`--title '-b is a
# flag'`), and that option is no option's value itself.
dw_bodies() {
  local rest=${1//$'\\\n'/} pre=$2 ask=$3 w=$4 cv=$5 fo=$GH_FIELDOPT at n v s m p='' pv='' iv rt='' rc hr=''
  [ "${6-}" != 1 ] || hr="|${w}?<<<[[:space:]]*"
  s=$rest
  while [ -n "$s" ]; do
    s=${s#"${s%%[![:space:];&|]*}"}; [ -n "$s" ] || break
    dw_word "$s" "$w"; m=$DW_WORD
    s=${s:${#m}}
    # A redirect and its target are no argument (dw_redir), as in owned.
    if [ -n "$rt" ]; then rt=''; continue; fi
    rc=0; dw_redir "$m" || rc=$?
    if [ "$rc" = 0 ]; then continue; elif [ "$rc" = 2 ]; then rt=1; continue; fi
    # iv: this word may be the value of the word before it, an option of gh's that takes the next word as its value
    # (`--title`, `-t`: whole, with no value of its own, as `-b<v>` has) and is no value itself (pv): after
    # `--title '-b is a flag'` the next word is no value. Any other word before it (`--web`, `-b<v>`) takes no value.
    iv=''
    [[ $p =~ $GH_VALOPT ]] && [ -z "$pv" ] && iv=1
    if [[ $m == *[\'\"\\]* ]] && [[ $(shell_word "$m") =~ ^(-[bfF]|--(body|field|raw-field)(=|$)) ]] \
      && ! [[ $m =~ ^(-[bfF]|--(body|field|raw-field)(=|$)) ]] \
      && [ -z "$iv" ]; then
      printf '%s\n' "$m"; return 4
    fi
    if [[ $m == *[\'\"\\]* ]]; then p=$(shell_word "$m"); else p=$m; fi
    pv=$iv
  done
  # The longest match finds the last option first; the text before it is searched again only past a field that is no
  # body (`-f title=x`). The option takes its value as gh's flag parser does: `--body <v>`, `--body=<v>`, `-b <v>`,
  # `-b=<v>` or `-b<v>`. A value after `=` starts there, so a `--body=` at the end or before a blank is an empty body.
  while [[ $rest =~ ${pre}(${ask}|--body[[:space:]]+|-b[[:space:]]*|(--body|-b)=${hr}|${fo}) ]]; do
    # n: the length of the text before the option, kept now, as the field match below sets BASH_REMATCH again (and a
    # failed one unsets it, which set -u makes an error).
    at=${#BASH_REMATCH[0]} n=${#BASH_REMATCH[1]}; v=$(shell_word "${rest:at}")
    # An option word that is the value of the option before it (`--title -b'x'`) is no option: search before it.
    if owned "${rest:0:n}" "${rest:n:at-n}" "$w" || otherfd "${rest:n:at-n}"; then rest=${rest:0:n}; continue; fi
    if ! [[ ${rest:0:at} =~ ${fo}$ ]]; then
      # A last body `"$(cat <file>)"` or `"$(< <file>)"` is the file's text, which filing_part reads (exit 3, no text).
      # Only the shape filing_part reads (cv) is one: any other (`"$(cat a.md b.md)"`) prints its option word, exit 4.
      if [[ ${rest:at} =~ ^\"?[\$][\(](cat[[:space:]]|[<]) ]]; then
        [[ ${rest:at} =~ ^${cv} ]] && dw_catend "${BASH_REMATCH[1]}" "${rest:at+${#BASH_REMATCH[0]}}" && return 3
        [[ ${rest:at} =~ ^${w} ]]; printf '%s\n' "${rest:n:at-n}${BASH_REMATCH[0]-}"; return 4
      fi
      printf '%s\n' "$v"; return 0
    elif [[ $v == body=@* ]]; then return 0
    elif [[ $v == body=* ]]; then printf '%s\n' "${v#body=}"; return 0; fi
    rest=${rest:0:n}
  done
}
# GH_VALOPT: a bare option word of gh's that takes the next word as its value (`--title`, `-t`: whole, with no value of
# its own, as `-b<v>` has).
# GH_FIELDOPT: a `gh api` field option and the blank or `=` before its `<name>=<value>` word (`-f body=x`), as the body
# readers find a `body=` field (dw_bodies, inline_bodies). gh's flag parser also takes the field joined to a short
# option (`-fbody=x`, `-Fbody=@x.md`), so `-f` and `-F` need no blank; `--field` and `--raw-field` need one or `=`.
GH_FIELDOPT='(-[fF]|--field[[:space:]=]|--raw-field[[:space:]=])[[:space:]=]*'
GH_VALOPT='^(-[abFfHlmpqRTtX]|--(title|body|body-file|assignee|label|milestone|project|repo|template|recover|field|raw-field|header|method|input|jq))$'
# owned <text> <option> <word>: 0 when the option word found right after the text (a `--body`, `-b<v>` or `-f`, matched
# whole from the text start by a body reader: inline_bodies, the cat bodies of filing_part, dw_bodies) is the value of
# the word before it, an option of GH_VALOPT that is no value itself: `--title -b'x'` gives gh the title `-bx` and no
# body. <word> is filing_part's word pattern. A `<<<` here-string and an `ask ... testissue` title are owned by none.
owned() {
  local s=$1 m p='' pv='' iv='' rt='' rc
  [[ $2 == -* && $2 != *'<<<'* ]] || return 1
  while [ -n "$s" ]; do
    s=${s#"${s%%[![:space:];&|]*}"}; [ -n "$s" ] || break
    dw_word "$s" "$3"; m=$DW_WORD
    s=${s:${#m}}
    # A redirect (`2>/dev/null`, `> x`) and its target are no argument gh is given: `--title 2>/dev/null -bx` gives gh
    # the title `-bx`.
    if [ -n "$rt" ]; then rt=''; continue; fi
    rc=0; dw_redir "$m" || rc=$?
    if [ "$rc" = 0 ]; then continue; elif [ "$rc" = 2 ]; then rt=1; continue; fi
    iv=''; [[ $p =~ $GH_VALOPT ]] && [ -z "$pv" ] && iv=1
    if [[ $m == *[\'\"\\]* ]]; then p=$(shell_word "$m"); else p=$m; fi
    pv=$iv
  done
  [[ $p =~ $GH_VALOPT ]] && [ -z "$pv" ]
}
# body_file <command>: BF the body file the command names, and BF_AT the place in the command where its option starts
# (filing_part reads the `cd` commands before it); 1 when it names none. `--body-file` (and the `-F` of
# `gh issue create`) takes a file name. `gh api`'s `-F` and `--field` take a field (`key=value`): only a `body=@<file>`
# one names a body file, the part after the `@` (a `title=x` field is none, so the next option is read). `-f` and
# `--raw-field` send `@<file>` as text. gh files the last of a repeated `--body-file`, so the last one or `body=`
# field is read: a last field that is no file names none, and the inline readers read it (dw_bodies refuses a quoted
# option word, `'-f' body=x`, by name). gh does not file the last of two or more `body=` fields: one gh refuses them,
# an older one files a `-F` field over any `-f` one. So BF_DUP names them (each cut at 40 bytes), for filing_part to
# refuse; else it is empty. Each word is read as Bash gives it to gh (dw_word, shell_word: quotes taken
# out) and as gh's flag parser reads it: `-F<v>`, `-F=<v>` (one `=` taken off), `-F <v>`, `--field=<v>` or
# `--field <v>`, so no quote or `=` can hide a field (`-F'=body=x'` is the field `body=x`). A word that is the value of
# the word before it (GH_VALOPT, as owned reads it: `--title --body-file=x.md` gives gh the title `--body-file=x.md`),
# a redirect and its target (dw_redir) and a word inside a `$(...)` (toplevel, nested: a title's `$(printf ...)`) are
# no option. The places are counted in bytes (LC_ALL=C), as cd_dir cuts them.
body_file() {
  local -x LC_ALL=C
  local s=$1 tl r=$1 n m w o=0 at p='' pa=0 pv='' iv rt='' rc o2 v ow bf='' ba='' bw='' nb=0 x
  tl=$(toplevel "${s//x/y}")
  while [ -n "$r" ]; do
    n=${r%%[![:space:];&|]*}; o=$((o + ${#n})); r=${r:${#n}}; [ -n "$r" ] || break
    dw_word "$r" "$GH_WORD"; m=$DW_WORD; r=${r:${#m}}; at=$o; o=$((o + ${#m}))
    ! nested "$tl" "${s:0:at}" || continue
    if [ -n "$rt" ]; then rt=''; continue; fi
    rc=0; dw_redir "$m" || rc=$?
    if [ "$rc" = 0 ]; then continue; elif [ "$rc" = 2 ]; then rt=1; continue; fi
    # w: the word as Bash gives it, ended where Bash ends it (`x.md;` and ``x.md` `` are `x.md`).
    w=$m; [[ $m != *[\'\"\\\;\)\`\&\|]* ]] || w=$(shell_word "$m")
    iv=''; [[ $p =~ $GH_VALOPT ]] && [ -z "$pv" ] && iv=1
    # o2, v: the option read here and the value it takes, joined to this word (`-Fx`, `-F=x`, `--field=x`) or this word
    # after a bare option (pa: where that option starts); ow: where the option starts.
    o2='' v='' ow=$at
    if [ -n "$iv" ]; then
      if [[ $p =~ ^(-[fF]|--(body-file|field|raw-field))$ ]]; then o2=$p v=$w ow=$pa; fi
    elif [[ $w =~ ^(-[fF])(.+)$ ]]; then o2=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]} v=${v#=}
    elif [[ $w =~ ^(--(body-file|field|raw-field))=(.*)$ ]]; then o2=${BASH_REMATCH[1]} v=${BASH_REMATCH[3]}
    fi
    p=$w pv=$iv pa=$at
    [ -n "$o2" ] && [ -n "$v" ] || continue
    if [[ $o2 != --body-file && $v == *=* ]]; then
      [[ $v == body=* ]] || continue
      x=${s:ow:at+${#m}-ow} x=${x//$'\n'/ }; [ "${#x}" -le 40 ] || x="${x:0:40}..."; bw+=${bw:+, }$x nb=$((nb + 1))
      if [[ $v == body=@?* && $o2 != -f && $o2 != --raw-field ]]; then bf=${v#body=@} ba=$ow; else bf='' ba=''; fi
    elif [[ $o2 != -f && $o2 != --raw-field ]]; then bf=$v ba=$ow
    fi
  done
  [ "$nb" -gt 1 ] || bw=''
  # shellcheck disable=SC2034 # BF_DUP: read by filing_part (filing-cause.sh), which sources this file
  BF_DUP=$bw
  [ -n "$bf" ] || return 1
  # shellcheck disable=SC2034 # BF, BF_AT: read by filing_part (filing-cause.sh), which sources this file
  BF=$bf BF_AT=$ba
}
# dw_word <text> <word>: sets DW_WORD to the first word of the text, as the word walks of owned and dw_bodies read it:
# filing_part's word pattern (<word>), or the first character when it matches none. That pattern does not end a word at
# an unquoted `<`, `>` or `&>`, but Bash does: `--title>/dev/null` is the word `--title` and a redirect, so the word
# ends there. The target of a redirect (dw_redir: `2>x`) ends there too: `</dev/null>` is `</dev/null` and a `>` whose
# target is the next word. A `<(`/`>(` process substitution joined to the word (`a<(cmd)`) is kept, as Bash keeps it.
dw_word() {
  local b="((\\\$'([^'\\\\]|\\\\.)*'|'[^']*'|\"([^\"\\\\]|\\\\.)*\"|\\\\.|\\\$[^'\"[:space:]\\\\<>&]|[^[:space:]'\"\\\\\$<>&])+)" o='' r rc
  if [[ $1 =~ ^${2} ]]; then DW_WORD=${BASH_REMATCH[0]}; else DW_WORD=${1:0:1}; return 0; fi
  rc=0; dw_redir "$DW_WORD" || rc=$?
  # o: the redirect operator before its target (dw_redir's DW_TGT); none for a word that is no redirect.
  [ "$rc" != 2 ] || return 0; [ "$rc" != 0 ] || o=${DW_WORD:0:${#DW_WORD}-${#DW_TGT}}
  [[ ${DW_WORD:${#o}} =~ ^${b} ]] || return 0
  r=${DW_WORD:${#o}+${#BASH_REMATCH[0]}}
  [[ $r == '&>'* || $r == [\<\>]* ]] && [[ $r != [\<\>]'('* ]] && DW_WORD=$o${BASH_REMATCH[0]}
  return 0
}
# otherfd <option>: 0 when the option word a body reader found (inline_bodies, dw_bodies) is the `<<<` here-string of
# an fd that is not stdin (`3<<<'x'`: a word of digits alone that is not 0), which gh does not read as its body.
otherfd() { [[ $1 =~ ^([0-9]+)'<<<' && ! ${BASH_REMATCH[1]} =~ ^0+$ ]]; }
# nohere <text>: the text with each `<<<` and its word (found outside quotes: unquoted, which keeps the length in bytes)
# made one space, and each other line continuation outside single quotes made two blanks, printed; all other text is
# left as written. inline_bodies reads it when it finds no body word: then no
# here-string is the body (one of another fd, `3<<<'## What to build'`, or of stdin with no `--body-file -`), so gh
# files none of its text. The word ends where Bash ends it (here_end): an escaped blank (`3<<<x\ $'## W'`), a quote or
# a `$(...)`, `${...}` or backquote part is part of it.
nohere() {
  local -x LC_ALL=C
  local s=$1 q i e p='' k=0 at=(); q=$(unquoted "$1")
  # Bash joins a line continuation outside single quotes (`3<\<newline><<x`) first, and a backslash outside quotes makes
  # the character after it word text (`\\` then a newline is no continuation, `\<<<` is no here-string): p is the text
  # with each continuation taken out and each other backslash pair made xx, read left to right. at maps each byte of p to
  # its place in the text, so only the here-strings' bytes are taken out of the text. A continuation elsewhere is made
  # two blanks in the text: it neither joins a `Benefit:` line (`--title "Bene\<newline>fit: x"`) nor starts one
  # (`--title "Fix the cache\<newline>Benefit: x"`, one line to Bash).
  while [ "$k" -lt "${#q}" ]; do
    if [ "${q:k:1}" != '\' ]; then p+=${q:k:1} at+=("$k") k=$((k + 1)); continue; fi
    if [ "${q:k+1:1}" = $'\n' ]; then s=${s:0:k}'  '${s:k+2}; else p+=xx at+=("$k" $((k + 1))); fi; k=$((k + 2))
  done
  while [[ $p =~ ^(.*)'<<<' ]]; do
    i=${#BASH_REMATCH[1]}; e=$(here_end "$p" $((i + 3)))
    e=$((at[e - 1] + 1)); s=${s:0:at[i]}' '${s:e}; p=${p:0:i}
  done
  printf '%s' "$s"
}
# here_end <text> <at>: the place (in bytes) where the word of the here-string whose `<<<` ends at <at> ends, printed. The
# text is as nohere makes it: quoted text and backslash pairs made x, no line continuations. Blanks before the word are
# skipped; the word ends at a blank, a newline, `;&|<>()` or the text's end, but a `$(...)` (to its own `)`), a `${...}`
# or a backquote part in it is part of it, blanks and all.
here_end() {
  local -x LC_ALL=C
  local t=$1 e=$2 n=${#1} d c
  while [ "$e" -lt "$n" ] && [[ ${t:e:1} == [[:blank:]] ]]; do e=$((e + 1)); done
  while [ "$e" -lt "$n" ]; do
    c=${t:e:1}
    if [ "${t:e:2}" = '$(' ]; then
      d=1 e=$((e + 2))
      while [ "$e" -lt "$n" ] && [ "$d" -gt 0 ]; do
        case ${t:e:1} in '(') d=$((d + 1)) ;; ')') d=$((d - 1)) ;; esac; e=$((e + 1))
      done
    elif [ "${t:e:2}" = '${' ]; then
      e=$((e + 2)); while [ "$e" -lt "$n" ] && [ "${t:e:1}" != '}' ]; do e=$((e + 1)); done; e=$((e + 1))
    elif [ "$c" = '`' ]; then
      e=$((e + 1)); while [ "$e" -lt "$n" ] && [ "${t:e:1}" != '`' ]; do e=$((e + 1)); done; e=$((e + 1))
    elif [[ $c == [[:space:]\;\&\|\<\>\(\)] ]]; then break
    else e=$((e + 1)); fi
  done
  [ "$e" -le "$n" ] || e=$n
  printf '%s' "$e"
}
# dw_redir <word>: 0 when the word, as the word walks of owned and dw_bodies cut it, is a Bash redirect with its target
# (`2>/dev/null`, `>>x`, `2>&1`, `&>x`, `{fd}<x`, `<<EOF`), 2 when it is a redirect operator whose target is the next
# word (`2>`, `>`), 1 when it is no redirect (`<(cmd)` is a process substitution, an argument). On 0, DW_TGT is the target.
DW_TGT=''
dw_redir() {
  local t
  [[ $1 =~ ^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})?([<>&].*)$ ]] || return 1
  t=${BASH_REMATCH[2]}
  [[ -n ${BASH_REMATCH[1]} && $t == '&'* ]] && return 1
  case $t in
    '<('* | '>('*) return 1 ;;
    '&>>'* | '<<<'* | '<<-'*) t=${t:3} ;;
    '&>'* | '<<'* | '>>'* | '>|'* | '>&'* | '<&'* | '<>'*) t=${t:2} ;;
    '>'* | '<'*) t=${t:1} ;;
    *) return 1 ;;
  esac
  DW_TGT=$t; [ -n "$t" ] || return 2
}
# dw_catend <quote> <text after>: 0 when a `$(cat <file>)` body word of cv (filing_part) ends at its `)`: the quote
# that opens it (<quote>, `"` or none) closes right there, and a blank, `;`, `&`, `|` or the text end follows, so no
# other text (`"$(cat good.md)"$'\n## Done when'`) is part of the body gh is given.
dw_catend() {
  local t=$2
  if [ -n "$1" ]; then [[ $t == \"* ]] || return 1; t=${t:1}; fi
  [[ -z $t || $t == [[:space:]\;\&\|]* ]]
}
# dw_part <text> <pre> <ask> <word> <cat body> <k> <file> <dir> <before> <before in part> <here> <last cat word>: dw_bodies for
# filing_part (filing-cause.sh), with its k, f, d, bo, ja and jc up to the last `"$(cat <file>)"` word, its hs (<here>,
# dw_bodies) and that word (cats). It sets filing_part's dw, dl (1 for a last `"$(cat <file>)"` body), dc (the last
# file's text, for an earlier entry, which the heading checks read in place of its own file) and FT_DWODD. A body option word
# dw_bodies cannot read (exit 4) leaves no body to check: FT_DWODD names it for the refusal; with a `--body-file`
# (<file>, and no `"$(cat <file>)"` word) the file is the body, so such a word is no body option of gh's. Each entry k
# of a part with a last `"$(cat <file>)"` body checks the file gh files, the last one, not its own: an earlier
# `--body "$(cat old.md)"` is overridden. The last entry reads that file as its own, in filing_part.
dw_part() {
  local rc=0 k=$6 f=$7 lw lb lf lc
  dw=$(dw_bodies "$1" "$2" "$3" "$4" "$5" "${11}") || rc=$?
  [ "$rc" != 3 ] || dl=1
  if [ "$rc" = 4 ]; then { [ "$FT_NCAT" -gt 0 ] || [ -z "$f" ]; } && FT_DWODD=$dw; dw=''; fi
  if [ -n "$dl" ] && [ "$k" -lt $((FT_NCAT - 1)) ]; then
    lw=$(shell_word "${12-}") lb=$(cd_dir "$8" "${10}" '' "$9")
    # A last file that cannot be read is the body gh files, unread: FT_UNREAD names it, as filing_part names its own.
    # shellcheck disable=SC2034 # FT_UNREAD: read by the refusals (filing-cause.sh), which source this file
    if lf=$(at_dir "$lb" "$lw") && [ -f "$lf" ] && lc=$(cat "$lf" 2>/dev/null); then dc=$lc; dw+=$'\n'$dc; else FT_UNREAD=${lf:-$lw}; fi
  fi
  return 0
}
# no_donewhen: 0 when the command filing (read by filing_read) files an issue in a form that can be read (issue_files)
# whose body, as gh is given it (FT_DW: filing_part, dw_bodies), does not pass gh_write's issueform (lib/issueform.sh):
# one `## Done when` line followed, before the next heading, by a line `- <text>`, and no second `# Done when` or
# `## Done when` line, fenced or not, as DONEWHEN reads the first section alone. A heading is read at a line start of
# the body only: one in prose (`See --body "## Done when` in a body file) is none, and the text after the quote that
# closes an inline body (`- ' --title x`) is no bullet text. FT_UNREAD is then that issue's.
no_donewhen() { filing_each issue_no_donewhen; }
issue_no_donewhen() {
  issue_files || return 1
  [ -z "$FT_DWODD" ] || return 0
  ! issueform "$FT_DW" > /dev/null
}
# donewhen_refusal: the refusal text of no_donewhen: ISSUEFORM_WHY (lib/issueform.sh, which lib.sh sources), the text
# gh_write gives, or, when the body the command gives cannot be read, a text that names its file, its stdin
# redirections or its repeated `body=` fields (unread_refusal, filing-cause-case.sh), or, for a body option word dw_bodies cannot read, a text that
# names that word (FT_DWODD).
donewhen_refusal() {
  if unread_refusal '"## Done when" section'; then :
  elif [ -n "$FT_DWODD" ]; then
    printf 'Not run: the body option %s is written with a quote, a backslash or a cat that is not one whole word of one plain file name, so its "## Done when" section could not be checked. Write it as --body <text>, -b <text>, -f body=<text> or --body "$(cat <file>)", and run the command again.' "$FT_DWODD"
  else printf '%s' "$ISSUEFORM_WHY"; fi
}
