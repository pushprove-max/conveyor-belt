# SPDX-License-Identifier: Apache-2.0
# Retry inputs for rerunsince() in lib/testlist.sh.
# Bash verification uses the same manifest export and test paths as pylib.testsel.
retryreaders() { # <changes> <worktree>
  [ -s "$2.rerun.reads" ] || return 0
  C=$1 TS=$ts awk -F'\t' -v W="$(cachewhole "$2")" 'function eng(p) { return p ~ /^conveyor\/tests\/[^\/]+\.test\.sh$/ }
    function src(p) { return eng(p) || p ~ /^conveyor\/lib\/[^\/]+\.sh$/ }
    function tst(p) { return p != "" && (p in ts) }
    function mark(p, e, t) { ch[p] = 1; if (t) return; ct[p] = 1; if (!e) cx[p] = 1 }
    function hit(p, e, t, f) { return e ? (p in cx) : t ? ((p in ct) || (p == f && (p in ch))) : (p in ch) }
    BEGIN { n = split(ENVIRON["TS"], l, "\n"); for (i = 1; i <= n; i++) ts[l[i]] = 1
      n = split(ENVIRON["C"], l, "\n")
      for (i = 1; i <= n; i++) { if (split(l[i], x, "\t") < 2) continue; e = src(x[2]); mark(x[2], e, tst(x[2])); if (x[1] !~ /^[AD]/) continue
        q = x[2]; if (sub(/[^\/]+$/, "", q) && q == "") q = "./"; mark(q, e, 0) } }
    NF - 3 <= W { f = $3; e = eng(f); t = tst(f)
      for (i = 4; i <= NF; i++)
        if (hit($i, e, t, f) || ($i !~ /\/$/ && hit($i "/", e, t, f))) { print f; break }
    }' "$2.rerun.reads"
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
# tree now): none of a test file whose last pass read one of them (retryreaders()). But a test file the fix edited (M)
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
  rd=$(retryreaders "$2" "$1") || return 1
  if [ -n "$kc" ]; then # of those files, the ones whose pass read another file of the changes keep no line
    rx=$(awk -F'\t' 'NR == FNR { s[$1] = 1; next } !($2 in s)' <(printf '%s' "$kc") <(printf '%s\n' "$2")) \
      && rx=$(retryreaders "$rx" "$1") || return 1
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
# the fix edited of which <worktree>.rerun keeps `ok` lines and no `pass` line ({<file>: [<case>]}: oc, owncases()).
# shellcheck disable=SC2034,SC2154 # co, sh, oc and rd are rerunsince()'s locals
rerunread() { # <worktree> <tree a> <tree b>
  local f c
  co=$(cut -f2 <<<"$rd" | codesame "$1" "$2" "$3"); sh=$(sharedin "$1" "$rd")
  while IFS= read -r f; do
    awk -F'\t' -v f="$f" '$2 == f { if ($1 == "ok") o = 1; else if ($1 == "pass") p = 1 } END { exit !(o && !p) }' "$1.rerun" 2>/dev/null \
      && c=$(owncases "$1" "$f" "$2" "$3") && oc=$(jq -c --arg f "$f" --arg c "$c" '. + {($f): ($c | split("\n"))}' <<<"$oc")
  done < <(awk -F'\t' '$1 ~ /^M/ { print $2 }' <<<"$rd")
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
  # A test file whose last pass on record read a file that differs between the two trees (retryreaders(), #1619) keeps
  # no `pass`, `ok` or `fail` line, so it runs whole though the command selects none of it (runfiles()): bug, a fix
  # that changed a file a passed test read kept that pass, and runfiles() left the test off. A linked test file keeps
  # its pass: the `changed` lines make the command run the links of each changed file (.conveyor/test-changed.sh).
  # A shared input alone does not cancel the pass (lessshared()).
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
