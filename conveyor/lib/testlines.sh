# SPDX-License-Identifier: Apache-2.0
# The lines a test file ran of a file it read, kept with its pass, and the test files a change reaches by them.
# Sourced, never run: by lib/testlist.sh. It reads $STATE (lib/paths.sh), $HERE (conveyor.sh) and $TESTCACHE
# (lib/testcache.sh).

# $TESTLINES, `<test file>\t<source>\t<blob>\t<lines>\t<gaps>[\t<tree>]`: of a test file kept in $TESTCACHE, the lines
# it ran of a source in that pass, as its log names them (`TESTRUN lines`: the lines with code that ran, and the lines
# whose end ran, as ranges, `3-7,12`, `-` for none; the blob is the source's content in that run; the tree is the
# worktree's index in that run, none when it could not be read). cachekeep() writes them
# with the pass, in place of the file's earlier ones (linesmove() moves them onto a tree that kept the pass), and cachereaders() lists the file for a change to that source
# only when the change touches one of those lines (lineshit()). Bug: every page test of the Board reads every script
# of the page, so a change to one function of one script listed each of them (96 test files for card 1798, of which
# none ran a changed line).
TESTLINES=${STATE%/*}/testlines.tsv

# cachekeep()'s part for $TESTLINES, under its lock: of each file kept now (<passes>: `<file>\t<input>...` lines), the
# lines are those its log names in this pass (`TESTRUN lines`, in <log>...), none when its log names none. The kept
# files go to awk as a file: the passes of one step, with their inputs, are longer than one argument, or one variable
# of a program's environment, can be. Each line ends with <tree>, the tree of the run, when it is given: lineshit()
# reads a line on a retest only when the test file and its inputs are the same there as in the tree the card last
# tested.
lineskeep() { # <passes> <tree> <log>...
  local add=$1 tr=$2 ln
  shift 2
  ln=$(cat "$@" 2>/dev/null | awk -F'\t' -v tr="$tr" 'function bad(p) { return p == "" || p ~ /^\// || p ~ /(^|\/)\.\.(\/|$)/ }
    NR == FNR { keep[$1] = 1; next }
    $1 == "TESTRUN lines" && NF == 6 && ($2 in keep) && !bad($3) && $4 ~ /^[0-9a-f]+$/ && $5 ~ /^[0-9,-]+$/ && $6 ~ /^[0-9,-]+$/ && !seen[$2, $3]++ {
      print $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 (tr == "" ? "" : "\t" tr) }' <(cut -f1 <<<"$add") -)
  [ -z "$ln" ] && [ ! -s "$TESTLINES" ] || { { [ ! -f "$TESTLINES" ] || awk -F'\t' 'NR == FNR { keep[$1] = 1; next } !($1 in keep)' <(cut -f1 <<<"$add") "$TESTLINES"
      [ -z "$ln" ] || printf '%s\n' "$ln"; } > "$TESTLINES.new" && mv -f "$TESTLINES.new" "$TESTLINES" || rm -f "$TESTLINES.new"; }
}

# The test files whose last pass in $TESTCACHE read a file of <changes> (`git diff --name-status --no-renames` lines),
# one a line, A to Z: one of its inputs; a folder it listed (an input that ends in /) that a file of it is added to or
# deleted from (status A or D); or a path it looked for that a file is added under (status A: the path made a folder).
# Not for a change to the test file itself: the card's own test files run as before, only the cases the change touches
# when it touches only some (owncases()). readersin() adds them to a card's list; rerunsince() drops what the card's last
# run kept of them.
# An engine case file (conveyor/tests/<name>.test.sh) that changes, or is added or deleted, brings no reader that is an
# engine case file: the runner sources every case file to find its cases (conveyor.test.sh: `. tests/*.test.sh`), so
# the trace of each one names every other one, and its folder, as read, and a change to one case file picked every
# engine case file with a traced pass (34 for a 6-line change to review.test.sh, 2026-11-27). No test file (a path
# the project's tests.patterns match: cachetests(), below) that changes brings another test file as its reader either: a change to
# conveyor/e2e.test.sh picked 16 test files whose traces named it, one of them a case file that failed on main. Only
# the test map and the test links (.conveyor/test-changed.sh) give a card the tests of a test file. A case file's own read of
# another (testcountrunner.test.sh's check of function names) cannot be told from the runner's, so it brings no
# reader either; the full test suite, which does not use the cache, still runs it. A pass that names more inputs than
# cachewhole() allows (lib/testcache.sh: most of the repository) is not read: it would pick its test file for every
# change. The changed case file
# itself still runs: it is the card's own test (listcmd()). An engine library file (conveyor/lib/<name>.sh) that
# changes brings no reader that is an engine case file either: every case starts the engine, which sources every
# library file, so each case file's trace names each of them (a change to bugproof.sh picked budgetkept.test.sh,
# which runs none of its functions, 2026-11-27). The test map gives a card the case files of a library file
# (listcmd()). A file the change adds or deletes marks its own folder alone as touched (./ for a file at the top),
# not each folder above it: those folders hold the same names (bug: adding a case file picked each test that
# listed ./ or conveyor/). Given <worktree>, a test file of which $TESTLINES holds the lines it ran of a file the change
# edits is a reader of that file only when the change touches one of those lines (lineshit(), below: the change as
# staged, which is the tree rerunsince() compares with); without it, each reader. Given <tree> too, only a $TESTLINES
# row of the source as <tree> has it is read (lineshit()). Fails when the pack cannot be read (cachetests()).
cachereaders() { # <changes> [<worktree>] [<tree>]
  [ -s "$TESTCACHE" ] && [ -n "$1" ] || return 0
  local out m lr='' ts
  ts=$(cachetests "$1") || return 1
  [ -z "${2:-}" ] || [ ! -s "$TESTLINES" ] || lr=$TESTLINES
  # ch: what the change touches; cx: the same, less what an engine case file or library file of it touches, for an
  # engine case file. A file whose only reason is a file the change edits (status M) of which $TESTLINES holds the
  # lines it ran is not printed at once: a line `?\t<file>\t<source>\t<blob>\t<lines>\t<gaps>` for each such source,
  # and lineshit() says whether the change touches one of them.
  out=$(C=$1 TS=$ts awk -F'\t' -v LR="$lr" -v W="$(cachewhole "${2:-${MAIN:-.}}")" 'function eng(p) { return p ~ /^conveyor\/tests\/[^\/]+\.test\.sh$/ }
    function src(p) { return eng(p) || p ~ /^conveyor\/lib\/[^\/]+\.sh$/ }
    function tst(p) { return p != "" && (p in ts) }
    function mark(p, e, t) { ch[p] = 1; if (t) return; ct[p] = 1; if (!e) cx[p] = 1 }
    function hit(p, e, t, f) { return e ? (p in cx) : t ? ((p in ct) || (p == f && (p in ch))) : (p in ch) }
    BEGIN { n = split(ENVIRON["TS"], l, "\n"); for (i = 1; i <= n; i++) ts[l[i]] = 1
      n = split(ENVIRON["C"], l, "\n")
      for (i = 1; i <= n; i++) { if (split(l[i], x, "\t") < 2) continue; e = src(x[2]); mark(x[2], e, tst(x[2])); if (x[1] ~ /^M/) ed[x[2]] = 1; if (x[1] !~ /^[AD]/) continue
        q = x[2]; if (sub(/[^\/]+$/, "", q) && q == "") q = "./"; mark(q, e, 0) } }
    LR != "" && FILENAME == LR { rec[$1, $2] = $3 "\t" $4 "\t" $5 (NF > 5 ? "\t" $6 : ""); next }
    { last[$3] = $0 }
    END { for (f in last) { k = split(last[f], a, "\t"); if (k - 3 > W + 0) continue; e = eng(f); t = tst(f); sure = 0; q = ""
        for (i = 4; i <= k && !sure; i++) {
          own = hit(a[i], e, t, f)
          if (!own && !(a[i] !~ /\/$/ && hit(a[i] "/", e, t, f))) continue
          if (own && (a[i] in ed) && ((f, a[i]) in rec)) q = q "?\t" f "\t" a[i] "\t" rec[f, a[i]] "\n"; else sure = 1 }
        if (sure) print f; else printf "%s", q } }' ${lr:+"$lr"} "$TESTCACHE")
  m=$(grep $'^?\t' <<<"$out" | cut -f2-)
  { grep -v $'^?\t' <<<"$out"; [ -z "$m" ] || lineshit "$2" "$m" "${3:-}"; } | awk NF | LC_ALL=C sort -u
}
# The test files (testpaths(), lib/issues.sh: the pack's tests.patterns) among the files of <changes> (`<status>\t<file>`
# lines) and the test files of the passes in $TESTCACHE (none while it is not there), one a line, A to Z: what
# cachereaders() and pylib.testsel's readers (its request's tests: pyreaders(), rerunsince()) take for a test file.
# Fails when the pack, or a $TESTCACHE that is there, cannot be read.
cachetests() { # <changes>
  { cut -f2 <<<"$1"; [ ! -e "$TESTCACHE" ] || cut -f3 "$TESTCACHE"; } | awk NF | LC_ALL=C sort -u | testpaths
}
# Of <rows> (`<test file>\t<source>\t<blob>\t<lines>\t<gaps>[\t<tree>]`, $TESTLINES's), the test files whose lines the
# staged change in <worktree> touches (jq/ranlines.jq, which a project's own selector of the changed tests can read
# too): each source is compared, as the change has it, with the blob the test ran. A blob that is gone, or a rule that
# cannot be read, counts as touched: the file is listed, as with no lines on record. Given <tree> (the tree a card's
# own pass ran on, rerunsince(); the card's HEAD tree, readerssh()), a row whose blob is not the source in <tree>
# counts as touched too: the row is of a run on another tree (another card's, as $TESTLINES keeps one row a test file
# and source), not of the pass it would keep. Bug: a card's fix that put a file back as another card's passing run had it kept the card's own pass, which
# ran another version of the file. So does each row of a test file whose row has no tree, or a tree that differs from
# <tree> in the test file or an input of its last pass in $TESTCACHE (or that cannot be read, or with no pass there):
# another card's version of the test file, or of a helper it reads, can run other lines of the same blob. Bug: a card
# whose test file ran no line of a source kept the row of that source's blob, and another card's edit of that line,
# which its own test file ran, kept its pass.
lineshit() { # <worktree> <rows> [<tree>]
  local rows=$2 off='' p
  if [ -n "${3:-}" ]; then
    off=$(linesoff "$1" "$2" "$3"); [ -z "$off" ] || { printf '%s\n' "$off"; rows=$(rowsless "$2" "$off"); }
  fi
  [ -n "$rows" ] || return 0
  # jq/ranlines.jq at the loop's commit (jqran(), lib/paths.sh), not the checkout's, which a landing moves on.
  jqran p ranlines.jq && jq -Rrn --rawfile d <(cut -f2,3 <<<"$rows" | lineshunks "$1" "${3:-}") "$p" <<<"$rows" 2>/dev/null || cut -f1 <<<"$rows"
}
# Of <rows> ($TESTLINES's), the test files, one a line, whose row has no tree, or a tree other than <tree> that differs
# from it in the test file or an input of the file's last pass in $TESTCACHE (or that cannot be read, or with no pass
# there): the row is of another version of the test file or of a helper it reads (lineshit() above; rerunread() gives
# pylib.testsel $TESTLINES less their rows).
linesoff() { # <worktree> <rows> <tree>
  local t r ip=()
  while IFS=$'\t' read -r t r; do
    [ -n "$t" ] && [ "$r" != "$3" ] || continue
    [[ $r =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] \
      && mapfile -t ip < <(awk -F'\t' -v f="$t" '$3 == f { l = $0 } END { n = split(l, a, "\t"); for (i = 3; i <= n; i++) print a[i] }' "$TESTCACHE" 2>/dev/null) \
      && [ ${#ip[@]} -gt 0 ] && git -C "$1" --literal-pathspecs diff --quiet "$r" "$3" -- "${ip[@]}" 2>/dev/null || printf '%s\n' "$t"
  done < <(cut -f1,6 <<<"$2" | LC_ALL=C sort -u)
}
# <rows> less those of the test files <files> (one a line) names.
rowsless() { O=$2 awk -F'\t' 'BEGIN { n = split(ENVIRON["O"], x, "\n"); for (i = 1; i <= n; i++) o[x[i]] = 1 } !($1 in o)' <<<"$1"; } # <rows> <files>
# Trim each line's leading and trailing horizontal blanks (trailing alone for Python, whose indentation is syntax),
# for lineshunks() when linesmove() compares two blobs.
linestrim() { # <path>
  case $1 in
    *.py) LC_ALL=C awk '{ sub(/[ \t]+$/, ""); print }' ;;
    *) LC_ALL=C awk '{ sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); print }' ;;
  esac
}
# ranlines.jq's $d (lineshit(); pylib.testsel's hunks, rerunsince(), linesmove()) of the `<source>\t<blob>` lines on
# stdin: for each once, a line `K\t<source>\t<blob>`, then the hunks of the staged source (given <to tree>, the source
# in that tree) against that blob, or `!` when the blob cannot be read or, given <tree>, is not the source in <tree>.
# Given <to tree> (linesmove()), each side passes through linestrim() so indenting adjacent uncovered and covered lines
# makes no hunk across them, while any other edit or reorder still makes a hunk that moved_lines() expands whole.
lineshunks() { # <worktree> [<tree>] [<to tree>]
  local p b d=''
  while IFS=$'\t' read -r p b; do
    d+="K"$'\t'"$p"$'\t'"$b"$'\n'
    if [ -n "${2:-}" ] && [ "$(git -C "$1" rev-parse -q --verify "$2:$p" 2>/dev/null)" != "$b" ]; then d+='!'$'\n'
    elif git -C "$1" cat-file -e "$b" 2>/dev/null; then
      if [ -n "${3:-}" ]; then
        d+=$(diff -U0 <(git -C "$1" cat-file -p "$b" 2>/dev/null | linestrim "$p") <(git -C "$1" show "$3:$p" 2>/dev/null | linestrim "$p") | grep '^@@ ' || :)$'\n'
      else
        d+=$(diff -U0 <(git -C "$1" cat-file -p "$b" 2>/dev/null) <(git -C "$1" show ":$p" 2>/dev/null) | grep '^@@ ' || :)$'\n'
      fi
    else d+='!'$'\n'; fi
  done < <(LC_ALL=C sort -u)
  printf '%s' "$d"
}
# Of the files named on stdin (one a line) that differ between <tree a> and <tree b> in <worktree>, those whose change
# is of comments or whitespace alone (#2140), one a line: a .sh, .js, .mjs or .py file on both trees, not the same on
# both, whose lines that are not comment or blank lines (lib/code.awk) are the same once each is cut of a comment after
# its code and of the blanks that are not data, and the blank ones are left out (lib/code.awk
# with lit: a Python line keeps its indentation, a line inside a heredoc, a quoted string, a triple-quoted string or a
# template string keeps the blanks inside it, blank or not; #2891). rerunsince() keeps the passes of the tests that read such a file and names it in no `changed` line. Not printed: a
# file of another type, a file new or gone, one whose mode changed (with its comments too or not: bug, a fix that took
# a hook's execute bit and edited a comment of it kept the passes of its tests), one that is not a plain file (100644
# or 100755) on both trees, or one whose sides or program cannot be read.
codesame() { # <worktree> <tree a> <tree b>
  local f l a b m c
  while IFS= read -r f; do
    case $f in *.sh) l='sh' ;; *.js|*.mjs) l=js ;; *.py) l=py ;; *) continue ;; esac
    # An engine case file: conveyor.test.sh reads its cases' limit from the exact `# timeout:` form (lib/code.awk).
    c=; case $f in conveyor/tests/*/*) ;; conveyor/tests/*.test.sh) c=1 ;; esac
    m=$(git -C "$1" --literal-pathspecs ls-tree "$2" -- "$f" 2>/dev/null | cut -d' ' -f1)
    case $m in 100644|100755) ;; *) continue ;; esac
    [ "$(git -C "$1" --literal-pathspecs ls-tree "$3" -- "$f" 2>/dev/null | cut -d' ' -f1)" = "$m" ] || continue
    a=$(git -C "$1" cat-file blob "$2:$f" 2>/dev/null && echo .) && b=$(git -C "$1" cat-file blob "$3:$f" 2>/dev/null && echo .) \
      && [ "$a" != "$b" ] && a=$(awk -v lang=$l -v lit=1 -v casefile="$c" -f "$HERE/lib/shscan.awk" -f "$HERE/lib/code.awk" <<<"${a%.}") \
      && b=$(awk -v lang=$l -v lit=1 -v casefile="$c" -f "$HERE/lib/shscan.awk" -f "$HERE/lib/code.awk" <<<"${b%.}") \
      && [ "$a" = "$b" ] \
      && printf '%s\n' "$f"
  done
}
# The files the fast resolver merged (<list>: <worktree>.fastfit, fastfit() in lib/claim.sh, which testkeep() reads:
# a line `tree<TAB><id>`, the tree it left, then the files, one a line), that rerunsince() keeps alone of what differs
# on a main that moved: the files printed as given when each names a file of both <the card's files> and <main's
# files>, as a conflict's file is, and no other file differs between that tree and <the tree now>. A file main changed
# that merged with no conflict then drops no pass of its tests (#1777). Bug (#2172): a 1-file fast resolver merge
# dropped the passes of the tests of each file main changed. Else nothing is printed, a line on stderr names the first
# other line, or the file edited after the merge (a fix session's edit outside the files merged, which its tests must
# see), and it fails (1): each file counts, as with no list.
fastfitonly() { # <worktree> <list> <the card's files> <main's files> <the tree now>
  local f fs t x=1
  [[ ${2%%$'\n'*} =~ ^tree$'\t'([0-9a-f]{40}|[0-9a-f]{64})$ ]] && t=${BASH_REMATCH[1]} \
    || { printf "conveyor: %s line 1: '%s' is no line 'tree<TAB><id>', so each file main changed drops passes\n" "$1.fastfit" "${2%%$'\n'*}" >&2; return 1; }
  fs=$(tail -n +2 <<<"$2")
  while IFS= read -r f; do x=$((x + 1))
    [ -n "$f" ] && grep -qxF -- "$f" <<<"$3" && grep -qxF -- "$f" <<<"$4" && continue
    printf "conveyor: %s line %s: '%s' is no file that both the card's change and main changed, so each file main changed drops passes\n" "$1.fastfit" "$x" "$f" >&2; return 1
  done <<<"$fs"
  f=$(treediff "$1" "$t" "$5") || { printf "conveyor: %s line 1: the tree %s cannot be compared with the tree now, so each file main changed drops passes\n" "$1.fastfit" "$t" >&2; return 1; }
  ! f=$(grep -vxF -f <(printf '%s\n' "$fs") <<<"$f" | grep .) \
    || { f=${f%%$'\n'*}; printf "conveyor: %s: '%s' changed after the fast resolver's merge and is no file it merged, so each file main changed drops passes\n" "$1.fastfit" "$f" >&2; return 1; }
  printf '%s\n' "$fs"
}
# The `pass`, `ok` and `fail` lines of <worktree>.rerun that the list for a run after a fix keeps (rerunsince()), given
# <changes> (`<status>\t<file>` a line: the files that differ between <tree a>, the tree last tested, and <tree b>, the
# tree now): none of a test file whose last pass read one of them (cachereaders()). But a test file the fix edited (M)
# only inside some of its cases (owncases() of the two trees), that the list keeps `ok` lines of and no `pass` line,
# and whose pass read no other of the files, keeps its `fail` lines and the `ok` lines of each case the fix left as it
# was: the run again runs the edited cases and the failed ones alone. Bug (#2140): a fix to 1 failing case of a file of
# many cases ran each of its passed cases again. A file edited outside its cases (a helper, its setup) keeps no line.
rerunkeep() { # <worktree> <changes> <tree a> <tree b>
  local f c kc='' rd rx
  while IFS= read -r f; do
    awk -F'\t' -v f="$f" '$2 == f { if ($1 == "ok") o = 1; else if ($1 == "pass") p = 1 } END { exit !(o && !p) }' "$1.rerun" 2>/dev/null \
      && c=$(owncases "$1" "$f" "$3" "$4") && kc+=$(awk -v f="$f" '{ print f "\t" $0 }' <<<"$c")$'\n'
  done < <(awk -F'\t' '$1 ~ /^M/ { print $2 }' <<<"$2")
  rd=$(cachereaders "$2" "$1" "$3") || return 1
  if [ -n "$kc" ]; then # of those files, the ones whose pass read another file of the changes keep no line
    rx=$(awk -F'\t' 'NR == FNR { s[$1] = 1; next } !($2 in s)' <(printf '%s' "$kc") <(printf '%s\n' "$2")) \
      && rx=$(cachereaders "$rx" "$1" "$3") || return 1
    kc=$(awk -F'\t' 'NR == FNR { s[$0] = 1; next } !($1 in s)' <(printf '%s\n' "$rx") <(printf '%s' "$kc"))
  fi
  # awk alone, not grep: a list with no case line (a run that ended before any test file) is no failure under pipefail.
  # rd and kc, a line each, reach awk through the environment: the awk of macOS refuses a newline in a -v value.
  # A case an `off` line names (flakyoff()) keeps no `ok` line, as this list keeps no `off` line: once its flaky entry
  # aged out, that `ok` line alone kept it skipped. flakyoff() adds both again while the entry keeps it off.
  RK_R=$rd RK_K=$kc awk -F'\t' 'BEGIN { n = split(ENVIRON["RK_R"], x, "\n"); for (i = 1; i <= n; i++) d[x[i]] = 1
      n = split(ENVIRON["RK_K"], x, "\n"); for (i = 1; i <= n; i++) { split(x[i], y, "\t"); kf[y[1]] = 1; e[x[i]] = 1 } }
    FNR == NR { if ($1 == "off" && NF == 3) off[$2 "\t" $3] = 1; next }
    $1 != "pass" && $1 != "ok" && $1 != "fail" { next }
    $1 == "ok" && (($2 "\t" $3) in off) { next }
    { if ($2 in kf) { if (!($1 == "ok" && (($2 "\t" $3) in e))) print } else if (!($2 in d)) print }' "$1.rerun" "$1.rerun"
}
# What rerunsince() (lib/testlist.sh) gives pylib.testsel rerun of the files that differ between <tree a>, the tree last
# tested, and <tree b>, the tree now (its rd, `<status>\t<file>` lines), into its locals: those whose change is of
# comments or whitespace alone (co: codesame()), those most tests read (sh: sharedin()), the cases of each test file
# the fix edited of which <worktree>.rerun keeps `ok` lines and no `pass` line ({<file>: [<case>]}: oc, owncases()), and
# in <worktree>.rerun.hunks the hunks of each source it edits that $TESTLINES holds the lines of (lineshunks(), with
# <tree a>: a row not of the tree last tested is `!`).
# shellcheck disable=SC2034,SC2154 # co, sh, oc and rd are rerunsince()'s locals
rerunread() { # <worktree> <tree a> <tree b>
  local f c
  co=$(cut -f2 <<<"$rd" | codesame "$1" "$2" "$3"); sh=$(sharedin "$1" "$rd")
  while IFS= read -r f; do
    awk -F'\t' -v f="$f" '$2 == f { if ($1 == "ok") o = 1; else if ($1 == "pass") p = 1 } END { exit !(o && !p) }' "$1.rerun" 2>/dev/null \
      && c=$(owncases "$1" "$f" "$2" "$3") && oc=$(jq -c --arg f "$f" --arg c "$c" '. + {($f): ($c | split("\n"))}' <<<"$oc")
  done < <(awk -F'\t' '$1 ~ /^M/ { print $2 }' <<<"$rd")
  editedhunks "$1" "$rd" "$2" > "$1.rerun.hunks"
  # And <worktree>.rerun.lines, $TESTLINES less the rows of another version of a test file or of an input of its pass
  # than <tree a> (linesoff()): pylib.testsel takes a test file with no row of a source as a reader of it. Bug: it read
  # each row, so another card's row of a test file whose own version ran another line kept the card's pass.
  local rows; rows=$(cat "$TESTLINES" 2>/dev/null) || rows=''
  if [ -n "$rows" ]; then rowsless "$rows" "$(linesoff "$1" "$rows" "$2")" > "$1.rerun.lines"; else : > "$1.rerun.lines"; fi
}
# Once rerunsince() (lib/testlist.sh) moved <worktree>.rerun on from <tree a>, the tree last tested, to <tree b>, each
# $TESTLINES row of <tree a> of a test file whose pass the list keeps moves onto <tree b>: its blob is the source as
# <tree b> has it, its lines and gaps moved by the hunks of the two blobs (lineshunks() to <tree b>, which
# pylib.testsel move reads as rerunsince() and lineshit() read them: readers.py moved_lines()), and its tree <tree b>.
# A line a hunk changes becomes each line the hunk gives (moved_lines()). A row stays as it is when a blob cannot be
# read or pylib.testsel cannot run. Written as lineskeep() writes, under the lock of $TESTCACHE. Bug: the kept pass's rows stayed of <tree a>
# while the list's tree moved on, so at the next fix linesoff() put them off as another tree's (its source differs),
# and the test ran again though no fix touched a line it ran.
linesmove() { # <worktree> <tree a> <tree b>
  [ -n "$2" ] && [ -n "$3" ] && [ "$2" != "$3" ] && [ -s "$TESTLINES" ] || return 0
  local ps lock t s b l g h i k nb q all=() at=() to=() moved=()
  ps=$(awk -F'\t' '$1 == "pass" { print $2 }' "$1.rerun" 2>/dev/null); [ -n "$ps" ] || return 0
  { exec {lock}>>"$TESTCACHE.lock"; } 2>/dev/null || return 0
  flock "$lock" || { exec {lock}>&-; return 0; }
  mapfile -t all < "$TESTLINES"; : > "$1.lines.move"
  for i in "${!all[@]}"; do
    IFS=$'\t' read -r t s b l g h <<<"${all[i]}"
    [ "$h" = "$2" ] && grep -qxF -- "$t" <<<"$ps" && nb=$(git -C "$1" rev-parse -q --verify "$3:$s" 2>/dev/null) || continue
    if [ "$nb" = "$b" ]; then all[i]=$t$'\t'$s$'\t'$b$'\t'$l$'\t'$g$'\t'$3
    else at+=("$i"); to+=("$nb"); printf '%s\t%s\t%s\t%s\t%s\n' "$t" "$s" "$b" "$l" "$g" >> "$1.lines.move"; fi
  done
  # moved: a line for each row of .lines.move, `<lines>\t<gaps>` on the new blob, or empty for a row that stays.
  if [ "${#at[@]}" -gt 0 ] && cut -f2,3 "$1.lines.move" | lineshunks "$1" "$2" "$3" > "$1.lines.hunks" \
    && q=$(jq -cn --arg r "$1.lines.move" --arg h "$1.lines.hunks" '{rows: $r, hunks: $h}') \
    && mapfile -t moved < <(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.testsel move <<<"$q" 2>/dev/null) \
    && [ "${#moved[@]}" = "${#at[@]}" ]; then
    for k in "${!at[@]}"; do
      [ -n "${moved[k]}" ] || continue
      IFS=$'\t' read -r t s _ <<<"${all[${at[k]}]}"; all[${at[k]}]=$t$'\t'$s$'\t'${to[k]}$'\t'${moved[k]}$'\t'$3
    done
  fi
  rm -f "$1.lines.move" "$1.lines.hunks"
  { printf '%s\n' "${all[@]}" > "$TESTLINES.new" && mv -f "$TESTLINES.new" "$TESTLINES"; } || rm -f "$TESTLINES.new"
  exec {lock}>&-
}
# pylib.testsel's hunks (rerunread(), readersin()) of <changes> (`<status>\t<file>` lines) in <worktree>: lineshunks()
# of each $TESTLINES row of a source the change edits (status M), with [<tree>] as lineshunks() reads it; none when
# $TESTCACHE or $TESTLINES is empty.
editedhunks() { # <worktree> <changes> [<tree>]
  [ -s "$TESTCACHE" ] && [ -s "$TESTLINES" ] || return 0
  awk -F'\t' 'NR == FNR { s[$0] = 1; next } ($2 in s) { print $2 "\t" $3 }' \
    <(awk -F'\t' '$1 ~ /^M/ { print $2 }' <<<"$2") "$TESTLINES" | lineshunks "$1" "${3:-}"
}
# pyreaders <worktree> <changes> (`<status>\t<file>` lines): pylib.testsel readers' answer into READERS
# (conveyor/pylib/testsel/__main__.py readers(), #2193; lib/testlist.sh readersin() and nocaseask()): readers, the test
# files whose last pass read a file of the changes less the test map's shared files (cachereaders()); of them, add,
# those still there that the list (fs, TEST_CASES, NOCASEOFF) does not hold, and whole, those it holds with only some
# cases; shared, those files; from, each of add with the first change whose readers hold it (listreasons()); read
# false when each change is one. It gives it $TESTCACHE, $TESTLINES (its rows of
# HEAD's tree), the hunks of each source the change edits (editedhunks()) and the test files among the paths it reads
# (cachetests()). Fails,
# saying why on stderr, when the pack cannot be read, when pylib.testsel refuses a line of them (exit 3, naming it) or
# cannot run; under CONVEYOR_PY_VERIFY=1, when its bash twin (readerssh()) gives another answer, saying both.
# shellcheck disable=SC2154 # fs is listcmd()'s
pyreaders() { # <worktree> <changes>
  local q t rc=0 tr rows l=$TESTLINES
  READERS=''
  # tr: the card's HEAD tree, which the staged change is cut against. $TESTLINES less the rows of another version of a
  # test file or of an input of its last pass than tr (linesoff(), as rerunread() does): pylib.testsel takes a test
  # file with no row of a source as a reader of it. Bug: a row from another version of a helper the test reads, which
  # ran other lines, left a reader of the edit out of the list.
  tr=$(git -C "$1" rev-parse -q --verify 'HEAD^{tree}' 2>/dev/null) || tr=''
  if [ -n "$tr" ] && rows=$(cat "$TESTLINES" 2>/dev/null) && [ -n "$rows" ]; then
    l=$1.readers.lines; rowsless "$rows" "$(linesoff "$1" "$rows" "$tr")" > "$l"
  fi
  editedhunks "$1" "$2" "$tr" > "$1.readers.hunks"
  t=$(cachetests "$2") && q=$(jq -cn --arg w "$1" --arg c "$2" --arg ts "$t" --arg s "$(mapread "$1" 2>/dev/null | jq -r '.shared // [] | .[] | strings' 2>/dev/null)" \
      --arg fs "$(printf '%s\n' "${fs[@]}")" --arg cs "$(cut -f1 <<<"${TEST_CASES:-}")" --arg n "${NOCASEOFF:-}" --arg p "$TESTCACHE" \
      --arg l "$l" --arg h "$1.readers.hunks" --argjson wh "$(cachewhole "$1")" 'def files: split("\n") | map(select(. != ""));
      {worktree: $w, changes: ($c | files | map(split("\t") | .[0:2])), shared: ($s | files), fs: ($fs | files), cases: ($cs | files | unique),
       nocase: ($n | files), passes: $p, testlines: $l, hunks: $h, whole: $wh, tests: ($ts | files)}') \
    && READERS=$(PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.testsel readers <<<"$q" 2> "$1.readers.why") || rc=$?
  [ "$rc" = 0 ] || echo "conveyor: pylib.testsel readers could not read the readers of the change in $1 (exit $rc), so the list adds none: $(cat "$1.readers.why" 2>/dev/null)" >&2
  if [ "$rc" = 0 ] && [ "${CONVEYOR_PY_VERIFY:-}" = 1 ] && t=$(readerssh "$1" "$2" "$tr") && [ "$t" != "$(jq -c '{readers, shared, add, whole, read}' <<<"$READERS")" ]; then
    echo "conveyor: CONVEYOR_PY_VERIFY: the readers of the change in $1: pylib.testsel readers gives $READERS, its bash twin (readerssh()) $t, so the list adds none" >&2; rc=4
  fi
  rm -f "$1.readers.hunks" "$1.readers.why" "$1.readers.lines"
  [ "$rc" = 0 ]
}
# pyreaders()'s bash twin (#2193): readersin()'s math as it was before pylib.testsel, printed as pylib.testsel readers
# prints it, with the $TESTLINES rows of <tree> alone (cachereaders()). Run under CONVEYOR_PY_VERIFY=1 alone.
# shellcheck disable=SC2154 # fs is listcmd()'s
readerssh() { # <worktree> <changes> [<tree>]
  local f c=$2 s a=() w=() r=() rd=false
  s=$(sharedin "$1" "$c"); [ -z "$s" ] || c=$(lessshared "$1" "$c")
  if [ -n "$c" ]; then rd=true
    while IFS= read -r f; do
      r+=("$f")
      [ -f "$1/$f" ] || continue
      [ -z "${NOCASEOFF:-}" ] || ! grep -qxF -- "$f" <<<"$NOCASEOFF" || continue
      if [ ${#fs[@]} != 0 ] && grep -qxF -- "$f" <<<"$(printf '%s\n' "${fs[@]}")"; then
        ! grep -qxF -- "$f" <<<"$(cut -f1 <<<"${TEST_CASES:-}")" || w+=("$f")
      else a+=("$f"); fi
    done < <(cachereaders "$c" "$1" "${3:-}")
  fi
  jq -cn --arg r "$(printf '%s\n' "${r[@]}")" --arg s "$s" --arg a "$(printf '%s\n' "${a[@]}")" --arg w "$(printf '%s\n' "${w[@]}")" --argjson d "$rd" \
    'def files: split("\n") | map(select(. != "")); {readers: ($r | files), shared: ($s | files), add: ($a | files), whole: ($w | files), read: $d}'
}
# rerunsince()'s bash twin (#2193): its math as it was before pylib.testsel, on the facts rerunsince() read (its ch,
# m, c, rd, co, ff and has, read from its locals), the list into <worktree>.rerun.sh, and its exit (1, 2) as
# rerunsince()'s. Run under CONVEYOR_PY_VERIFY=1 alone, so rerunsince() fails when the two differ.
# shellcheck disable=SC2154 # ch, m, c, rd, co, ff and has are rerunsince()'s locals
rerunsh() { # <worktree> <the staged change's id> <HEAD> <tree> <the tree last tested> <the commit last tested on>
  local ch=$ch m=$m rd=$rd co=$co
  [[ " ${has[*]} " == *" changed "* ]] || return 1
  if [ "$6" != "$3" ]; then
    [[ " ${has[*]} " == *" card "* ]] || return 1
    ch=$(grep -xF -f <(grep . <<<"$c") <<<"$ch")
    [ -z "$(grep -vxF -f <(grep . <<<"$m") <<<"$ch")" ] || return 2; [ -z "$ff" ] || m=$(grep -xF -f <(printf '%s\n' "$ff") <<<"$m")
  fi
  # A test file whose last pass on record read a file that differs between the two trees (cachereaders(), #1619) keeps
  # no `pass`, `ok` or `fail` line, so it runs whole though the command selects none of it (runfiles()): bug, a fix
  # that changed a file a passed test read kept that pass, and runfiles() left the test off. A linked test file keeps
  # its pass: the `changed` lines make the command run the links of each changed file (.conveyor/test-changed.sh).
  # As readersin() reads a change: not for a file most tests read (lessshared()), and a reader of a file the fix edits
  # only when the fix touches a line its pass ran ($TESTLINES, lineshit()). Bug: a 1-line fix to a Board script dropped
  # the pass of each page test that imports it, though none of them ran that line. Only a $TESTLINES row of the source
  # as the tree last tested has it is read: another card's row is of another version of the file.
  [[ " ${has[*]} " == *" status "* ]] || return 1
  # A file whose change between the two trees is of comments or whitespace alone (codesame()) is left out of both: it
  # drops no pass and is no `changed` line. Bug (#2140): a fix that edited only comments ran again each test of the
  # files it touched. On a HEAD that moved, the check for a merge in doubt (2, above) still reads each file. So is each file the fast resolver did not merge (ff).
  co=$([ -z "$co" ] || printf '%s\n' "$co"; [ -z "$ff" ] || cut -f2 <<<"$rd" | grep -vxF -f <(printf '%s\n' "$ff"))
  [ -z "$co" ] || { rd=$(awk -F'\t' 'NR == FNR { s[$0] = 1; next } !($2 in s)' <(printf '%s\n' "$co") <(printf '%s\n' "$rd"))
    ch=$(grep -vxF -f <(printf '%s\n' "$co") <<<"$ch"); }
  # rd: the lines kept (rerunkeep(): a test file edited inside some cases alone keeps its others).
  rd=$(lessshared "$1" "$rd") && rd=$(rerunkeep "$1" "$rd" "$5" "$4") || return 1
  # tested: the tree last tested, from which .conveyor/test-changed.sh (casesof) picks the cases of a changed case file.
  { printf 'change\t%s\nbase\t%s\ntree\t%s\ntested\t%s\n' "$2" "$3" "$4" "$5"; [ "$6" = "$3" ] || printf 'from\t%s\n' "$6"
    awk length <<<"$rd"; awk 'length { print "changed\t" $0 }' <<<"$ch"; awk 'length { print "main\t" $0 }' <<<"$m"; } > "$1.rerun.sh"
}
