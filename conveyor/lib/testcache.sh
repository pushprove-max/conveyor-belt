# SPDX-License-Identifier: Apache-2.0
# The test results cache of a card's test run (tests(), lib/testrun.sh): the hash of a test file's inputs, the files a
# run passed whole kept in $TESTCACHE, and the files a later run keeps off. Sourced by lib/testrun.sh.
# The test results cache (README.md, Test file times: The test results cache; the owner, 2026-11-14): each test file a run passed whole,
# with the inputs its command's log named for it (`TESTRUN inputs<TAB><file><TAB><input>...`), one a line in
# $TESTCACHE, `<hash>\t<commit>\t<file>\t<input>...` (cachekeep()), the hash of the file's and its inputs' contents
# (cachesums()) and the commit (HEAD) of the run that passed it. A later run, of any card or the whole test on main, keeps off a file whose hash in its worktree is a
# kept one (cacheoff()). A file its log gives no inputs line for is never kept, so never kept off. The last
# TESTCACHE_KEEP lines are kept; one writer at a time, under a lock of its own. Its name is not the one of the cache
# with no commit (testcache.tsv): a line of that form, read as this one, gave a file it read as a test file to run.
TESTCACHE=${STATE%/*}/testpasses.tsv TESTCACHE_KEEP=5000
# Of lines `<file>\t<input>...` on stdin, each as `<hash>\t<the line>`: the hash of the line's paths, in its order,
# each with the hash of its content in the worktree and whether it can run (a path that is no file there counts as
# missing), by two git calls. A symbolic link counts as the path it names, not the file it leads to (#1619): a test
# can read the link itself, and a link made to lead elsewhere changes that. A file whose content stays the same but
# that can run, or no longer can, changes it too (#1619): a test can run it. A path that is a folder there (one a test
# looked for and did not find, made a folder since) counts as a folder, not as missing (#1619). A folder (a path that
# ends in /, ./ for the worktree's root) counts as the names of the tracked files and folders directly in it, each
# folder's name with a / after it (#1619): a test that listed it reads a change that adds a file there or deletes one,
# or that makes a file there a folder of the same name.
cachesums() { # <worktree>
  local d rc=0 p
  d=$(mktemp -d) || return 1
  cat > "$d/lines"
  tr '\t' '\n' < "$d/lines" | sort -u > "$d/all"
  : > "$d/paths"; : > "$d/modes"; : > "$d/links"
  while IFS= read -r p; do
    [[ $p != */ ]] || continue
    if [ -L "$1/$p" ]; then printf '%s\tlink %s\n' "$p" "$(readlink "$1/$p")" >> "$d/links"
    elif [ -f "$1/$p" ]; then printf '%s\n' "$p" >> "$d/paths"; if [ -x "$1/$p" ]; then echo 100755; else echo 100644; fi >> "$d/modes"
    elif [ -d "$1/$p" ]; then printf '%s\tfolder\n' "$p" >> "$d/links"; fi
  done < "$d/all"
  grep '/$' "$d/all" > "$d/dirs" || :
  : > "$d/dirsums"
  [ ! -s "$d/dirs" ] || { git -C "$1" -c core.quotePath=false ls-files | awk -v d="$d" 'FILENAME == D { at[$0] = ++n; next }
      { m = split($0, p, "/"); q = "./"; for (j = 1; j <= m; j++) { e = p[j] (j < m ? "/" : ""); if ((q in at) && !((q, e) in s)) { s[q, e] = 1; ls[q] = ls[q] e "\n" }; q = (j == 1 ? "" : q) p[j] "/" } }
      END { for (k in at) { f = d "/f" at[k]; printf "%s", ls[k] > f; close(f); print k "\t" f } }' D="$d/dirs" "$d/dirs" - > "$d/dirmap" \
    && cut -f2 "$d/dirmap" | git -C "$1" hash-object --no-filters --stdin-paths | paste <(cut -f1 "$d/dirmap") - > "$d/dirsums"; } || rc=1
  [ $rc = 0 ] && { git -C "$1" hash-object --no-filters --stdin-paths < "$d/paths" > "$d/sums" \
    && paste "$d/paths" <(paste -d' ' "$d/modes" "$d/sums") | cat - "$d/links" "$d/dirsums" > "$d/blobs" \
    && awk -F'\t' -v d="$d" 'FILENAME != L { b[$1] = $2; next }
      { f = d "/e" FNR; for (i = 1; i <= NF; i++) printf "%s\t%s\n", $i, ($i in b ? b[$i] : "-") > f; close(f); print f }' \
      L="$d/lines" "$d/blobs" "$d/lines" > "$d/entries" \
    && git -C "$1" hash-object --no-filters --stdin-paths < "$d/entries" > "$d/hashes" && paste "$d/hashes" "$d/lines"; } || rc=1
  rm -rf "$d"; return $rc
}
# After each run of the command (tests()), each file it passed whole, with the inputs its log names, into $TESTCACHE: a
# file its log ends `-- ok` that no `-- FAIL` line, no `TESTRUN case` line (a run of some of its cases: but for an
# engine case file whose case lines name every `t_<case>() {` case it holds, run whole, #1619) and no `ok`, `fail` or
# `off` line of the list the run was given (some of its cases kept or left out) names. A file a path of whose line is
# absolute or climbs out of the worktree (`..`) is not kept, nor is any file of a worktree whose HEAD cannot be read.
# A file its log names in a `TESTRUN reads` line in place of an inputs line (it read a path that is not tracked, such
# as node_modules: .conveyor/test-changed.sh inputsof()) is kept with `-` before its hash, which no hash in a worktree
# matches: cachereaders() picks it for a change to one of its inputs, and cachehits() never keeps it off.
cachekeep() { # <worktree>
  local l=() add sums lock r=/dev/null cs h rf
  mapfile -t l < <(testlogs "$1"); [ ${#l[@]} -gt 0 ] && grep -qhE $'^TESTRUN (inputs|reads)\t' "${l[@]}" 2>/dev/null || return 0
  h=$(git -C "$1" rev-parse -q --verify HEAD 2>/dev/null) && [ -n "$h" ] || return 0
  [ ! -f "$1.rerun" ] || r=$1.rerun
  rf=$(cat "${l[@]}" 2>/dev/null | awk -F'\t' '$1 == "TESTRUN reads" { print $2 }')
  # Each case each file with an inputs line holds, `<file>\t<case>`.
  cs=$(cat "${l[@]}" 2>/dev/null | awk -F'\t' '$1 == "TESTRUN inputs" || $1 == "TESTRUN reads" { print $2 }' | sort -u | while IFS= read -r f; do
    [ ! -f "$1/$f" ] || sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$1/$f" | awk -v f="$f" '{ print f "\t" $0 }'; done | sort -u)
  add=$(C=$cs awk -F'\t' -v L="$r" 'function bad(p) { return p == "" || p ~ /^\// || p ~ /(^|\/)\.\.(\/|$)/ }
    BEGIN { n = split(ENVIRON["C"], x, "\n"); for (i = 1; i <= n; i++) if (split(x[i], y, "\t") == 2) { all[y[1], y[2]] = 1; na[y[1]]++ } }
    FILENAME == L { if ($1 == "ok" || $1 == "fail" || $1 == "off") part[$2] = 1; next }
    /^-- ok / { ok[substr($0, 7)] = 1; next }
    /^-- FAIL / { part[substr($0, 9)] = 1; next }
    $1 == "TESTRUN case" { hc[$2] = 1; if (!(($2, $3) in all)) part[$2] = 1; else if (!(($2, $3) in got)) { got[$2, $3] = 1; ng[$2]++ }; next }
    $1 == "TESTRUN inputs" || $1 == "TESTRUN reads" { if (bad($2)) next; seen[$2] = 1; for (i = 3; i <= NF; i++) { if (bad($i)) part[$2] = 1; inp[$2] = inp[$2] "\t" $i } }
    END { for (f in seen) if ((f in ok) && !(f in part) && (!(f in hc) || ng[f] == na[f])) print f inp[f] }' "$r" "${l[@]}")
  [ -n "$add" ] || return 0
  # Each line `<hash>\t<file>\t<input>...` with the run's commit after its hash, and `-` before the hash of a reads one.
  sums=$(printf '%s\n' "$add" | cachesums "$1" | R=$rf awk -F'\t' -v h="$h" 'BEGIN { n = split(ENVIRON["R"], x, "\n"); for (j = 1; j <= n; j++) rd[x[j]] = 1 }
    { i = index($0, "\t"); print ($2 in rd ? "-" : "") substr($0, 1, i) h substr($0, i) }') && [ -n "$sums" ] || return 1
  { exec {lock}>>"$TESTCACHE.lock"; } 2>/dev/null || return 1
  flock "$lock" || { exec {lock}>&-; return 1; }
  # Each hash once, at its last place; the last TESTCACHE_KEEP lines.
  { cat "$TESTCACHE" 2>/dev/null; printf '%s\n' "$sums"; } | awk -F'\t' 'length { a[++n] = $0; k[n] = $1; at[$1] = n }
    END { for (i = 1; i <= n; i++) if (at[k[i]] == i) print a[i] }' | tail -n "$TESTCACHE_KEEP" > "$TESTCACHE.new" \
    && mv -f "$TESTCACHE.new" "$TESTCACHE" || rm -f "$TESTCACHE.new"
  lineskeep "$add" "${l[@]}"
  exec {lock}>&-
}
# The files of $TESTCACHE whose hash in the worktree is a kept one, one a line: each passed before with the inputs it
# has there (cacheoff(); mainred.sh verdicts(): its inputs did not change since that pass). Given at, each as
# `<file>\t<the commit of the run that passed it>`.
cachehits() { # <worktree> [at]
  [ -s "$TESTCACHE" ] || return 0
  cut -f3- "$TESTCACHE" | sort -u | cachesums "$1" | awk -F'\t' -v a="${2:-}" 'NR == FNR { k[$1] = $2; next } $1 in k { print $2 (a == "" ? "" : "\t" k[$1]) }' "$TESTCACHE" - | sort -u
}
# A run (tests(): a card's, and the whole test on main) is told to keep off each file of $TESTCACHE whose hash in its
# worktree is a kept one: a `pass` and an `off` line for it in its list (the off line keeps it off though
# a `changed` or `main` line selects it, its inputs being the same), unless the list names failed cases of it. Prints
# each such file's line for the run's log, `TESTRUN why<TAB><file><TAB>kept from the run at <commit>`, the commit of
# the run whose pass of it with those inputs is kept, so the card's step line names the run each file it did not run
# again passed in: of a card's
# run, only for a file of its list (TEST_FILES), so its log names no test it never selected as reused. Each other
# file of the card's list (TEST_FILES, listcmd()) that its list does not keep as passed or keep off whole gets a line
# that says why no pass of it is used (#1619): its inputs changed since the last pass on record, or it has no pass on
# record with its inputs (no $TESTCACHE yet, or its runner names none).
cacheoff() { # <worktree>
  local f m at add=''
  at=$(cachehits "$1" at) || return 0; m=$(cut -f1 <<<"$at")
  while IFS= read -r f; do
    [ -n "$f" ] && ! grep -qxF -- "$f" <<<"$m" && ! grep -qxF -e "pass"$'\t'"$f" -e "off"$'\t'"$f" "$1.rerun" 2>/dev/null || continue
    if awk -F'\t' '$1 !~ /^-/ { print $3 }' "$TESTCACHE" 2>/dev/null | grep -qxF -- "$f"; then printf 'TESTRUN why\t%s\tits inputs changed since its last pass, so the test runs again\n' "$f"
    else printf 'TESTRUN why\t%s\tno pass of it is on record with the files it reads, so the test runs\n' "$f"; fi
  done <<<"${TEST_FILES:-}"
  [ -n "$m" ] || return 0
  while IFS= read -r f; do
    grep -qxF "pass"$'\t'"$f" "$1.rerun" 2>/dev/null || add+="pass"$'\t'"$f"$'\n'
    grep -qxF "off"$'\t'"$f" "$1.rerun" 2>/dev/null || add+="off"$'\t'"$f"$'\n'
    [ -z "${TEST_FILES:-}" ] || grep -qxF -- "$f" <<<"$TEST_FILES" || continue
    printf 'TESTRUN why\t%s\tkept from the run at %s\n' "$f" "$(awk -F'\t' -v f="$f" '$1 == f { print $2; exit }' <<<"$at")"
  done < <(cat "$1.rerun" 2>/dev/null | M=$m awk -F'\t' 'BEGIN { n = split(ENVIRON["M"], a, "\n"); for (i = 1; i <= n; i++) w[a[i]] = 1 }
    $1 == "fail" { delete w[$2] } END { for (f in w) print f }' | sort)
  [ -z "$add" ] || printf '%s' "$add" >> "$1.rerun"
}
# The test line of a card that reuses the whole pass its tests had on the change it still holds (testedhere(),
# cardlanding() in lib/cardland.sh): no run, so no cacheoff(). Its why names, as cacheoff() names a file it keeps
# off, each test file that pass kept (<worktree>.ready kept, testlist.sh passlist() and keptadd(): each at the commit
# of the run that passed it, a first run before its run again or a run before the review among them), never the ready head, which a rebuild
# of only documentation sets with no run (docstested()), nor its units, which hold passes of files the card did not
# select (<worktree>.rerun); no why when the pass names no file.
reusedrec() { # <worktree> <sec>
  jq -c --argjson s "$2" '{sec: $s, usage: {input:0,write:0,write1h:0,read:0,output:0}, reused: true}
    + ((.kept | objects | select(. != {}) | {why: .}) // {})' "$1.ready" 2>/dev/null \
    || jq -cn --argjson s "$2" '{sec: $s, usage: {input:0,write:0,write1h:0,read:0,output:0}, reused: true}'
}
# stepwait(): a test step's wait for test slots over all its runs (TEST_STEPWAIT, its test line's slotWait: testrec(),
# lib/testrun.sh), the growth of TEST_SLOTS (tests()) over the step. Its own run's wait counts though a batch's run or
# norun() then clears TEST_WAIT, so the running hours (rates(), jq/metrics.jq) leave it out. `start` as the step's timer
# starts, `end` as it stops; `none` for a step whose time is not its own runs' (an end with no start does the same).
stepwait() { # start|end|none
  # shellcheck disable=SC2034 # TEST_STEPWAIT is read in testrec(), lib/testrun.sh
  if [ "$1" = start ]; then TEST_STEPWAIT=''; TEST_STEPAT=${TEST_SLOTS:-0}
  elif [ "$1" = end ] && [ -n "${TEST_STEPAT:-}" ]; then TEST_STEPWAIT=$((${TEST_SLOTS:-0} - TEST_STEPAT)); TEST_STEPAT=''
  else TEST_STEPWAIT=''; TEST_STEPAT=''; fi
}
# The read-manifest tracer (tools/libconveyor_deps.c, its lines there): the path of its library, built on first use
# to ${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/libconveyor_deps-<arch>-<sha>.so, <sha> the start of the sha256 of the
# source, so a changed source builds a new one. A run sets LD_PRELOAD to it and CONVEYOR_DEPS_OUT to the file the lines
# go to. Exit 1, with the reason on stderr, when it is unavailable: on macOS (no LD_PRELOAD), with no gcc, or when the
# build fails. The build writes a file of its own and renames it, so runs side by side never load a half-written one.
cachedeps() {
  local src=${BASH_SOURCE[0]%/*}/../tools/libconveyor_deps.c dir sha so err
  if p_darwin; then echo "cachedeps: the read-manifest tracer is unavailable on macOS" >&2; return 1; fi
  command -v gcc > /dev/null || { echo "cachedeps: the read-manifest tracer is unavailable: no gcc" >&2; return 1; }
  sha=$(p_sha256 < "$src") && [ -n "$sha" ] || { echo "cachedeps: $src cannot be read" >&2; return 1; }
  dir=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor; so=$dir/libconveyor_deps-$(uname -m)-${sha:0:16}.so
  [ -s "$so" ] && { printf '%s\n' "$so"; return 0; }
  mkdir -p "$dir" || { echo "cachedeps: $dir cannot be made" >&2; return 1; }
  if ! err=$(gcc -shared -fPIC -O2 -o "$so.$$" "$src" -ldl 2>&1) || ! mv -f "$so.$$" "$so"; then
    rm -f "$so.$$"; printf 'cachedeps: the read-manifest tracer did not build: %s\n' "$err" >&2; return 1
  fi
  printf '%s\n' "$so"
}
