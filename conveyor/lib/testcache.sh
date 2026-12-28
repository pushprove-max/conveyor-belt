# SPDX-License-Identifier: Apache-2.0
# The test results cache of a card's test run (tests(), lib/testrun.sh): the hash of a test file's inputs, the files a
# run passed whole kept in $TESTCACHE, and the files a later run keeps off. Sourced by lib/testrun.sh.
# The test results cache (README.md, Test file times: The test results cache; the owner, 2026-11-14): each test file a run passed whole,
# with the inputs its command's log named for it (`TESTRUN inputs<TAB><file><TAB><input>...`), one a line in
# $TESTCACHE, `<hash>\t<commit>\t<file>\t<input>...` (cachekeep()), the hash of the file's and its inputs' contents
# (cachesums()) and the commit (HEAD) of the run that passed it. A later run, of any card or the whole test on main, keeps off a file whose hash in its worktree is a
# kept one (cacheoff()). A file its log gives neither an inputs line nor a `TESTRUN reads` line for is never kept; one
# with a reads line is kept for the choice of tests alone, never kept off (cachekeep()). The last
# TESTCACHE_KEEP lines are kept; one writer at a time, under a lock of its own. Its name is not the one of the cache
# with no commit (testcache.tsv): a line of that form, read as this one, gave a file it read as a test file to run.
TESTCACHE=${STATE%/*}/testpasses.tsv TESTCACHE_KEEP=5000 TESTCACHE_WHOLE=50
# The most inputs a pass of $TESTCACHE can name for cachereaders() to read it: half the files the repository of <dir>
# tracks, and never less than TESTCACHE_WHOLE (TESTCACHE_WHOLE when <dir> is no repository). A pass that names more
# read most of the repository (a test that walks every tracked file): a change to any file picked it, for every card
# (1,560 of 1,561 tracked files named by one pass). cachekeep() notes such a pass in the run's log.
cachewhole() { # <dir>
  local n
  n=$(git -C "$1" ls-files 2>/dev/null | wc -l)
  n=$((n / 2)); [ "$n" -gt "$TESTCACHE_WHOLE" ] || n=$TESTCACHE_WHOLE
  echo "$n"
}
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
# matches: cachereaders() picks it for a change to one of its inputs, and cachehits() never keeps it off. <log>: the
# run's log, which names a pass of too many inputs (below); <worktree>.test, the card's, when not given.
cachekeep() { # <worktree> [<log>]
  local l=() add sums lock r=/dev/null cs h rf tr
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
  # A pass that names more inputs than cachewhole() allows is kept, and cachereaders() does not read it: a line in the
  # run's log (<log>, when the run has one) names it, so a test that starts to walk the repository is seen.
  [ ! -f "${2:-$1.test}" ] || awk -F'\t' -v w="$(cachewhole "$1")" 'NF - 1 > w {
    print "conveyor: " $1 " read " NF - 1 " paths, more than " w " (cachewhole(): half the tracked files, at least TESTCACHE_WHOLE): a change to one of them does not pick it (cachereaders())" }' <<<"$add" >> "${2:-$1.test}"
  # Each line `<hash>\t<file>\t<input>...` with the run's commit after its hash, and `-` before the hash of a reads one.
  sums=$(printf '%s\n' "$add" | cachesums "$1" | R=$rf awk -F'\t' -v h="$h" 'BEGIN { n = split(ENVIRON["R"], x, "\n"); for (j = 1; j <= n; j++) rd[x[j]] = 1 }
    { i = index($0, "\t"); print ($2 in rd ? "-" : "") substr($0, 1, i) h substr($0, i) }') && [ -n "$sums" ] || return 1
  # tr: the tree this run tested, which each line of $TESTLINES it keeps names (lineskeep()); none when it cannot be read.
  tr=$(git -C "$1" write-tree 2>/dev/null) || tr=''
  { exec {lock}>>"$TESTCACHE.lock"; } 2>/dev/null || return 1
  flock "$lock" || { exec {lock}>&-; return 1; }
  # Each hash once, at its last place; the last TESTCACHE_KEEP lines.
  { cat "$TESTCACHE" 2>/dev/null; printf '%s\n' "$sums"; } | awk -F'\t' 'length { a[++n] = $0; k[n] = $1; at[$1] = n }
    END { for (i = 1; i <= n; i++) if (at[k[i]] == i) print a[i] }' | tail -n "$TESTCACHE_KEEP" > "$TESTCACHE.new" \
    && mv -f "$TESTCACHE.new" "$TESTCACHE" || rm -f "$TESTCACHE.new"
  lineskeep "$add" "$tr" "${l[@]}"
  exec {lock}>&-
}
# The files of $TESTCACHE whose hash in the worktree is a kept one, one a line: each passed before with the inputs it
# has there (cacheoff(); mainred.sh verdicts(): its inputs did not change since that pass). A reads line (`-` before
# its hash, cachekeep()) matches no hash, so its files are not hashed. Given at, each as
# `<file>\t<the commit of the run that passed it>`. Given files (one a line) that name one or more, only their rows are
# hashed and named (cacheoff(): the card's TEST_FILES; pushtests(): the files it is to run); with none, every row.
cachehits() { # <worktree> [at] [files]
  [ -s "$TESTCACHE" ] || return 0
  F=${3:-} awk -F'\t' 'BEGIN { n = split(ENVIRON["F"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") { s[a[i]] = 1; k++ } }
    $1 !~ /^-/ && (!k || $3 in s)' "$TESTCACHE" | cut -f3- | sort -u | cachesums "$1" | awk -F'\t' -v a="${2:-}" 'NR == FNR { k[$1] = $2; next } $1 in k { print $2 (a == "" ? "" : "\t" k[$1]) }' "$TESTCACHE" - | sort -u
}
# A run (tests(): a card's, and the whole test on main) is told to keep off each file of $TESTCACHE whose hash in its
# worktree is a kept one: a `pass` and an `off` line for it in its list (the off line keeps it off though
# a `changed` or `main` line selects it, its inputs being the same), unless the list names failed cases of it. Prints
# each such file's line for the run's log, `TESTRUN why<TAB><file><TAB>kept from the run at <commit>`, the commit of
# the run whose pass of it with those inputs is kept, so the card's step line names the run each file it did not run
# again passed in. A card's run looks up only the files of its list (TEST_FILES, cachehits()): it hashes, keeps off
# and names as reused no test it never selected, so passlist() puts none in its units. Each other
# file of the card's list (TEST_FILES, listcmd()) that its list does not keep as passed or keep off whole gets a line
# that says why no pass of it is used (#1619): its inputs changed since the last pass on record, or it has no pass on
# record with its inputs (no $TESTCACHE yet, or its runner names none). A file of the pack's noCache (tc_nocache()) is
# never kept off: it runs, its why says so.
cacheoff() { # <worktree>
  local f m at nc add=''
  at=$(cachehits "$1" at "${TEST_FILES:-}") || return 0; nc=$(tc_nocache)
  m=$(N=$nc awk -F'\t' 'BEGIN { n = split(ENVIRON["N"], a, "\n"); for (i = 1; i <= n; i++) x[a[i]] = 1 } !($1 in x) { print $1 }' <<<"$at")
  while IFS= read -r f; do
    [ -n "$f" ] && ! grep -qxF -- "$f" <<<"$m" && ! grep -qxF -e "pass"$'\t'"$f" -e "off"$'\t'"$f" "$1.rerun" 2>/dev/null || continue
    if grep -qxF -- "$f" <<<"$nc"; then printf 'TESTRUN why\t%s\tits test.files entry sets noCache, so no kept pass of it is used and the test runs\n' "$f"
    elif awk -F'\t' -v f="$f" '$1 !~ /^-/ && $3 == f { e = 1; exit } END { exit !e }' "$TESTCACHE" 2>/dev/null; then printf 'TESTRUN why\t%s\tits inputs changed since its last pass, so the test runs again\n' "$f"
    else printf 'TESTRUN why\t%s\tno pass of it is on record with the files it reads, so the test runs\n' "$f"; fi
  done <<<"${TEST_FILES:-}"
  [ -n "$m" ] || return 0
  while IFS= read -r f; do
    grep -qxF "pass"$'\t'"$f" "$1.rerun" 2>/dev/null || add+="pass"$'\t'"$f"$'\n'
    grep -qxF "off"$'\t'"$f" "$1.rerun" 2>/dev/null || add+="off"$'\t'"$f"$'\n'
    printf 'TESTRUN why\t%s\tkept from the run at %s\n' "$f" "$(awk -F'\t' -v f="$f" '$1 == f { print $2; exit }' <<<"$at")"
  done < <(cat "$1.rerun" 2>/dev/null | M=$m awk -F'\t' 'BEGIN { n = split(ENVIRON["M"], a, "\n"); for (i = 1; i <= n; i++) w[a[i]] = 1 }
    $1 == "fail" { delete w[$2] } END { for (f in w) print f }' | sort)
  [ -z "$add" ] || printf '%s' "$add" >> "$1.rerun"
}
# The test line of a card that reuses the whole pass its tests had on the change it still holds (testedhere(),
# cardlanding() in lib/cardland.sh): no run, so no cacheoff(). Its why names, as cacheoff() names a file it keeps
# off, each test file that pass kept (<worktree>.ready kept, testlist.sh passlist() and keptadd(): each at the commit
# of the run that passed it, a first run before its run again or a run before the review among them), never the ready head, which a rebuild
# of only documentation sets with no run (tested() in settle() or cardlanding()), nor its units, which can hold passes of files this run did not
# select (<worktree>.rerun: an earlier run's list); no why when the pass names no file. Its slotWait is the step's wait for test slots
# (TEST_STEPWAIT, stepwait() below), and its slotWaitAt when those waits were
# (TEST_STEPWAITAT), and its runEnd when its runs ended (TEST_STEPEND), as testrec() writes them.
reusedrec() { # <worktree> <sec>
  local b
  b=$(jq -cn --argjson s "$2" --arg sw "${TEST_STEPWAIT:-}" --arg swa "${TEST_STEPWAITAT:-}" --arg re "${TEST_STEPEND:-}" "$SLOTWAITAT"'
    {sec: $s, slotWait: ($sw | tonumber? // null), usage: {input:0,write:0,write1h:0,read:0,output:0}, reused: true} + ($swa | slotwaitat) + ($re | runend)') || return
  jq -c --argjson b "$b" '$b + ((.kept | objects | select(. != {}) | {why: .}) // {})' "$1.ready" 2>/dev/null || printf '%s\n' "$b"
}
# stepwait(): a test step's wait for test slots over all its runs (TEST_STEPWAIT, its test line's slotWait: testrec(),
# lib/testrun.sh), the growth of TEST_SLOTS (tests()) over the step. Its own run's wait counts though
# norun() then clears TEST_WAIT, so the running hours (rates(), jq/metrics.jq) leave it out. `start` as the step's timer
# starts, `end` as it stops; `none` for a step whose time is not its own runs' (an end with no start does the same).
# TEST_STEPWAITAT: when those waits were, the part of TEST_SLOTSAT (tests()) the step added ("<from>:<to> " each), its
# test line's slotWaitAt, so the running hours leave out the hours it only waited, not the last ones of the step.
# TEST_STEPEND: when the step's runs ended, epoch seconds, its test line's runEnd: the running hours place its seconds
# back from it, as the line is written later (after the check of a failure on main, verdicts()). Bug: they were placed
# back from the line's time, so a run and its waits read as hours later than they were.
TEST_SLOTSAT=${TEST_SLOTSAT-} # tests()'s list, empty till a run waits; a shell that sources this again keeps it
# SLOTWAITAT is the jq defs slotwaitat: of such a list ("<from>:<to> " each), {slotWaitAt: [[<from>, <to>], ...]}, {}
# with none; and runend: of a TEST_STEPEND, {runEnd: <it>}, {} with none.
SLOTWAITAT='def slotwaitat: [splits(" ") | select(test("^[0-9]+:[0-9]+$")) | split(":") | map(tonumber)] | if . == [] then {} else {slotWaitAt: .} end;
  def runend: if test("^[0-9]+$") then {runEnd: tonumber} else {} end;'
stepwait() { # start|end|none
  # shellcheck disable=SC2034 # TEST_STEPWAIT, TEST_STEPWAITAT and TEST_STEPEND are read in testrec(), lib/testrun.sh, and reusedrec() above
  if [ "$1" = start ]; then TEST_STEPWAIT=''; TEST_STEPWAITAT=''; TEST_STEPEND=''; TEST_STEPAT=${TEST_SLOTS:-0}; TEST_STEPATN=${#TEST_SLOTSAT}
  elif [ "$1" = end ] && [ -n "${TEST_STEPAT:-}" ]; then TEST_STEPWAIT=$((${TEST_SLOTS:-0} - TEST_STEPAT)); TEST_STEPWAITAT=${TEST_SLOTSAT:${TEST_STEPATN:-0}}; TEST_STEPEND=$EPOCHSECONDS; TEST_STEPAT=''
  else TEST_STEPWAIT=''; TEST_STEPWAITAT=''; TEST_STEPEND=''; TEST_STEPAT=''; fi
}
# The read-manifest tracer (tools/libconveyor_deps.c of the card's copy of the engine, $CODE, which a later landing
# cannot move, as it can the loaded engine's; the engine's own with no such copy. Its lines there): the path of its
# library, built on first use to ${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/libconveyor_deps-<arch>-<sha>.so, <sha> the
# start of the sha256 of the source, so a changed source builds a new one. A run sets LD_PRELOAD to it and CONVEYOR_DEPS_OUT to the file the lines
# go to. Exit 1, with the reason on stderr, when it is unavailable: on macOS (no LD_PRELOAD), with no gcc, or when the
# build fails. The build writes a file of its own and renames it, so runs side by side never load a half-written one.
cachedeps() {
  local src=$HERE/tools/libconveyor_deps.c dir sha so err
  [ ! -d "${CODE:-}" ] || src=$CODE/tools/libconveyor_deps.c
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
# setup_q_eval_link also uses these groups to warn about tracked lockfiles.
NODE_LOCKFILES=(package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb)
PYTHON_LOCKFILES=(poetry.lock uv.lock Pipfile.lock)
RUBY_LOCKFILES=(Gemfile.lock)
PHP_LOCKFILES=(composer.lock)
RUST_LOCKFILES=(Cargo.lock)
POD_LOCKFILES=(Podfile.lock)

# Only links to the matching main folder qualify. The tracer maps its absolute path back to the link.
tc_links() { # <worktree>
  local links paths p target
  packget linkFromMain links && paths=$(jq -r '.[] | if test("[\\t\\n]") then error("invalid linkFromMain path") else . end' <<<"$links") || return 1
  while IFS= read -r p; do
    [ -n "$p" ] && [ -L "$1/$p" ] && [ -d "$MAIN/$p" ] && [ "$1/$p" -ef "$MAIN/$p" ] || continue
    target=$(p_realpath "$MAIN/$p") || return 1
    [[ $target != / && $target != *[$'\t\n']* && /$p/ != */../* && /$p/ != */./* && /$p/ != *//* ]] || {
      echo "tc: invalid linkFromMain path $p ($target)" >&2; return 1; }
    printf '%s\t%s\n' "$target" "$p"
  done <<<"$paths"
}
# The content-addressed test cache (#2052): each pass of a test file whose run the tracer watched, one file a pass in
# $ST/testcache/v1/, named <key>-<digest> or <key>-<card HEAD>-<digest> (tc_key(), tc_digest()), that holds
# the run's read manifest (cachedeps(), with fingerprints on outside reads). tc_check() keeps a test off when one of its kept
# manifests, hashed again in the worktree, gives the digest it is kept under: each file it read, each path it found
# missing and each folder it listed is as it was at that pass. The TC_KEEP passes used last are kept (tc_prune()). The
# digest holds the test's command (TC_CMD, set by the caller), the values of the environment names in TC_ENV and the
# version of each tool in TC_TOOLS (installed apart from bash and the system, so an update of one changes no other
# input: each tool .conveyor/test-machine.sh installs on its own, as the tracer does not record its paths). The manifest is hashed after the run, so a test that changes a file of the repository that it read is not one to keep.
TC_SCHEMA=6 TC_KEEP=5000 TC_CANDIDATES=8 TC_ENV='LANG LC_ALL LC_CTYPE TZ' TC_TOOLS='git jq node python3 ruff shellcheck'
# No file in the change was read or checked for existence, and no parent folder was listed.
tc_clean() { # <changed paths, one per line>, tc_lines on stdin
  awk 'FILENAME == ARGV[1] { if ($0 != "") { m[$0] = 1
    p = $0; if (!sub(/\/[^\/]*$/, "", p)) p = "."; d[p] = 1 } next }
    (/^[FM] / && (substr($0, 3) in m)) || (/^D / && (substr($0, 3) in d)) { exit 1 }' <(printf '%s\n' "$1") -
}
# Stored passes contain only lines. Live traces also carry a status shared across forks.
tc_complete() {
  local status
  if [ -e "$1.failed" ]; then
    status=1
    [ ! -f "$1.failed" ] || status+=$(< "$1.failed")
  elif [ -e "$1.status" ]; then
    status=$(< "$1.status") || return 1
    [[ $status =~ ^[[:blank:]]+0$ ]] && status=0
  else
    status=0
  fi
  if [ "$status" != 0 ]; then
    read -r status <<<"${status#1}"
    echo "tc: the tracer could not write the complete manifest $1: ${status:-invalid trace status}" >&2
    return 1
  fi
  [ -f "$1" ] && [ -r "$1" ] || { echo "tc: the manifest $1 cannot be read" >&2; return 1; }
}
# Check outside inputs here so a merge cannot reuse a stale pass through tc_clean after a digest miss.
tc_lines() ( # <manifest> [store|check] [worktree]
  tc_complete "$1" || return 1
  local config='' dir
  if [ "${CONVEYOR_TEST_GIT_FSYNC:-}" != 1 ]; then
    if [ "${2:-}" = store ]; then
      [ -z "${3:-}" ] || config=$3.gitconfig
    elif grep -q '^g ' "$1"; then
      dir=$(mktemp -d) || return 1
      trap 'rm -rf "$dir"' EXIT
      config=$dir/gitconfig
      testgit "$config" || return 1
    fi
  fi
  local parser=''
  if grep -Eq '^[LR] .*\.sh(\s|$)' "$1"; then parser=$(cachedeps) || return 1; fi
  python3 -IS "${CODE:-$HERE}/pylib/testdeps.py" "$1" "${2:-check}" "${TC_BATCH:-}" "${3:-}" "$config" "$parser"
)
# sharedtests also reads manifests by filename alone. Exclude earlier tracer generations here.
tc_key() { local s; s=$(printf '%s\t%s' "$TC_SCHEMA" "$1" | p_sha256) && [ -n "$s" ] && printf '%s\n' "${s:0:16}"; } # <test file>
# The test files whose entry in the pack's test.files sets noCache true, one a line: no kept pass of one is used
# (fullcached(), cardstore(), cacheoff(), sharedtests()); nothing for a pack that cannot be read.
tc_nocache() { jq -r '.test.files // {} | to_entries[] | select(.value.noCache == true) | .key' "${PACK:-/dev/null}" 2>/dev/null; }
# The batch inputs (TC_CMD from fullcmdkey, or a single standalone lookup or store): the schema (TC_SCHEMA), the
# system and bash version, each TC_TOOLS name with all that its `--version` prints (shellcheck's version is on its
# second line; or as missing from PATH), the command and each TC_ENV name with its value (or as unset).
tc_inputs() {
  local e p v
  v=$(uname -srm) || return 1
  printf 'schema\t%s\nsystem\t%s\nbash\t%s\ncmd\t%q\n' "$TC_SCHEMA" "$v" "$BASH_VERSION" "$1"
  for e in $(tr ' ' '\n' <<<"$TC_TOOLS" | LC_ALL=C sort -u); do
    [[ $e =~ ^[A-Za-z0-9_][A-Za-z0-9._+-]*$ ]] || { echo "tc: TC_TOOLS names '$e', not a program name" >&2; return 1; }
    # type -P: the file, never the engine's own function of that name (git).
    if p=$(type -P "$e"); then
      v=$("$p" --version 2>&1 < /dev/null) || { echo "tc: $p --version failed: $v" >&2; return 1; }
      printf 'tool\t%s\t%q\n' "$e" "$v"
    else printf 'tool\t%s\tmissing\n' "$e"; fi
  done
  for e in $(tr ' ' '\n' <<<"$TC_ENV" | LC_ALL=C sort -u); do
    [[ $e =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "tc: TC_ENV names '$e', not an environment name" >&2; return 1; }
    if [ -n "${!e+set}" ]; then printf 'env\t%s\t%q\n' "$e" "${!e}"; else printf 'env\t%s\tunset\n' "$e"; fi
  done
}
# Hash those inputs with the current test file and each manifest line in order: an F or M path with its hash (cachesums() of the path alone: its mode and
# blob, its link, folder, or `-` for missing), a D folder with the hash of its listing (each name in it, with a / after
# a folder, the hidden ones too; untracked files count, as a glob sees them). Outside and R lines already carry their
# hash, checked by tc_lines before either a digest lookup or a changed-path check.
tc_digest() { # <worktree> <test file> <checked lines>
  local d e p ls n=0 rc=0 inputs=${TC_CMD-}
  [ -n "$inputs" ] || inputs=$(tc_inputs '') || return 1
  d=$(mktemp -d) || return 1
  { printf '%s\n' "$2"; sed -n '/\t/!s/^[FM] //p' <<<"$3"; } | LC_ALL=C sort -u | cachesums "$1" > "$d/sums" || rc=1
  : > "$d/dirs"
  while IFS= read -r p; do
    [ $rc = 0 ] || break
    n=$((n + 1))
    if [ -d "$1/$p" ] && [ ! -L "$1/$p" ]; then
      ls=$(cd "$1/$p" && shopt -s nullglob dotglob && for e in *; do
        if [ -d "$e" ] && [ ! -L "$e" ]; then printf '%s/\n' "$e"; else printf '%s\n' "$e"; fi; done) || { rc=1; break; }
      LC_ALL=C sort <<<"$ls" > "$d/l$n"
    elif [ -e "$1/$p" ] || [ -L "$1/$p" ]; then echo 'not a folder' > "$d/l$n"
    else echo missing > "$d/l$n"; fi
    printf '%s\t%s\n' "$p" "$d/l$n" >> "$d/dirs"
  done < <(sed -n '/\t/!s/^D //p' <<<"$3")
  [ $rc = 0 ] && { [ ! -s "$d/dirs" ] || cut -f2 "$d/dirs" | git -C "$1" hash-object --no-filters --stdin-paths | paste <(cut -f1 "$d/dirs") - > "$d/dsums"; } \
    && : >> "$d/dsums" && {
      printf '%s\n' "$inputs"
      awk -v t="$2" 'FILENAME == S { i = index($0, "\t"); h[substr($0, i + 1)] = substr($0, 1, i - 1); next }
        FILENAME == G { i = index($0, "\t"); g[substr($0, 1, i - 1)] = substr($0, i + 1); next }
        !p++ { print "test\t" t "\t" h[t] }
        { k = substr($0, 1, 1); q = substr($0, 3); print k "\t" q "\t" (k == "D" ? g[q] : h[q]) }' \
        S="$d/sums" G="$d/dsums" "$d/sums" "$d/dsums" - <<<"$3"
    } > "$d/input" && p_sha256 < "$d/input" || rc=1
  rm -rf "$d"; return $rc
}
# Check up to TC_CANDIDATES passes used last. Exit 0 on a matching digest (touch the file so the LRU keeps it),
# else 1. With no tracer (cachedeps(): macOS, no gcc) each check misses, the reason on stderr: no pass is kept then.
tc_check() { # <worktree> <test file> [card: print the required passing commit and manifest name]
  local f k h l n=0 TC_CMD=${TC_CMD-} source
  cachedeps > /dev/null || return 1
  k=$(tc_key "$2") || return 1
  while IFS= read -r f; do
    (( n++ < TC_CANDIDATES )) || break
    if [ "${3:-}" = card ]; then
      [[ ${f##*/} =~ ^$k-([a-f0-9]{40}|[a-f0-9]{64})-[a-f0-9]{64}$ ]] || continue
      source=${BASH_REMATCH[1]}
    fi
    [ -n "$TC_CMD" ] || TC_CMD=$(tc_inputs '') || return 1
    [ -f "$f" ] && l=$(tc_lines "$f" check "$1") && h=$(tc_digest "$1" "$2" "$l") && [ "$h" = "${f##*-}" ] || continue
    touch "$f" 2>/dev/null
    [ "${3:-}" != card ] || printf '%s\t%s\n' "$source" "${f##*/}"
    return 0
  done < <(ls -td -- "${ST:?}/testcache/v1/$k"-* 2>/dev/null)
  return 1
}
# Keeps the pass of a test file: only for exit status 0 and a complete manifest, and only with the tracer there
# (cachedeps()). Written to a hidden file of its own and renamed, so a check side by side never reads half of one;
# then tc_prune(), but with TC_NOPRUNE=1 (a bulk store, fullstore(), prunes once at its end). Exit 1 for a manifest
# tc_lines() refuses, or a pass that cannot be written. Sets TC_STORED to the name the pass is kept under
# (including TC_SOURCE for a card), empty when it kept none.
# shellcheck disable=SC2034 # TC_STORED is read by fullstore() (lib/fullcache.sh)
tc_store() { # <worktree> <test file> <manifest> <exit status of the run>
  local dir=${ST:?}/testcache/v1 l h k link p prefix found tmp files name
  TC_STORED=''
  [ "$4" = 0 ] || return 0
  cachedeps > /dev/null || return 0
  if ! l=$(TC_BATCH='' tc_lines "$3" store "$1" 2> >(tee -a "$1.test" >&2)); then
    printf 'conveyor: the test cache did not keep %s.\n' "$2" | tee -a "$1.test" >&2
    return 1
  fi
  # A workspace can have its own package files and share the root lockfile.
  while IFS=$'\t' read -r _ link; do
    [[ -n $link && $'\n'$l$'\n' == *$'\nF '"$link"$'\n'* ]] || continue
    case ${link##*/} in
      node_modules) files=(package.json "${NODE_LOCKFILES[@]}");;
      .venv|venv) files=("${PYTHON_LOCKFILES[@]}");;
      vendor) files=("${RUBY_LOCKFILES[@]}" "${PHP_LOCKFILES[@]}");;
      .bundle) files=("${RUBY_LOCKFILES[@]}");;
      target) files=("${RUST_LOCKFILES[@]}");;
      Pods) files=("${POD_LOCKFILES[@]}");;
      *) files=();;
    esac
    prefix=${link%"${link##*/}"} found=''
    while :; do
      for name in "${files[@]}"; do
        p=$prefix$name
        if [ -f "$1/$p" ] && [ ! -L "$1/$p" ]; then l+=$'\nF '"$p"; found=1
        elif [ -e "$1/$p" ] || [ -L "$1/$p" ]; then echo "tc: $p is not a regular package file" >&2; return 1
        else l+=$'\nM '"$p"; fi
      done
      [ -n "$prefix" ] || break
      prefix=${prefix%/}; prefix=${prefix%"${prefix##*/}"}
    done
    [ -n "$found" ] || { echo "tc: no lockfile or package manifest for $link, not keeping $2" >&2; return 0; }
  done <<<"${CONVEYOR_DEPS_LINKS:-}"
  l=$(LC_ALL=C sort -u <<<"$l") || return 1
  h=$(tc_digest "$1" "$2" "$l") && k=$(tc_key "$2") && mkdir -p "$dir" || return 1
  if [ -n "${TC_SOURCE:-}" ]; then
    [[ $TC_SOURCE =~ ^([a-f0-9]{40}|[a-f0-9]{64})$ ]] || return 1
    k+=-$TC_SOURCE
  fi
  tmp=$(mktemp "$dir/.$k.XXXXXXXX") || return 1
  printf '%s\n' "$l" > "$tmp" && mv -f "$tmp" "$dir/$k-$h" || { rm -f "$tmp"; return 1; }
  TC_STORED=$k-$h; [ "${TC_NOPRUNE:-}" = 1 ] || tc_prune "$dir"
}
# Of the passes in the folder, the TC_KEEP stored or hit last (the file's time) stay; the others are removed. Hidden
# files (a pass being written) are not counted. Two prunes side by side remove the same files.
tc_prune() { # <folder>
  local f
  # shellcheck disable=SC2012 # the names contain only hex digits and hyphens
  ls -t "$1" | tail -n +$((TC_KEEP + 1)) | while IFS= read -r f; do rm -f "$1/$f"; done
}
