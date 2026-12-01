# SPDX-License-Identifier: Apache-2.0
# The test cache of the full test suite (docs/configuration.md, The test cache of the full test suite): the run of
# test.full in fullrun() (lib/fulltest.sh) with the pack's test.cache "manifest". Sourced by lib/fulltest.sh. The
# passes are those of the content-addressed test cache (lib/testcache.sh tc_check(), tc_store()): one a test file and
# read manifest, kept while each path the manifest names is as it was.
# fullcached <worktree> <commit>: tests() of test.full in <worktree>, with the files CONVEYOR_SUITE_FILES lists when it
# is set (suitereuse()), and its exit. With test.cache "manifest" (where fullrun() reuses no earlier run, so no such
# list is set), each test file of the commit (testpaths()) that tc_check() keeps as passed is not run: its line `-- ok <file> (cached)` is printed and goes
# to the run's log (fullkept()), so the suite's record (suitekeep()) counts it as passed. Never kept off: a file of the
# pack's test.files with noCache true, and a file whose manifest has an X line (a read outside the repository:
# tc_store() keeps no such pass). The files that run, run under the read-manifest tracer (cachedeps()), each in a process
# of its own with a manifest of its own, so their passes are kept for the next run (fullstore()):
# - test.fullPerFile true: test.full runs, given the files kept off in the file CONVEYOR_SUITE_CACHED names, the tracer
#   library in CONVEYOR_DEPS_LIB and the folder of the manifests in CONVEYOR_DEPS_DIR, one a file, named by the file's
#   path with each / as : (this project's .conveyor/test-full.sh keeps that contract).
# - else: each file that is not kept off runs alone through test.fileCommand, side by side on the machine's test slots
#   (fileeach() side, filecmd()), and test.full does not run; with no test.fileCommand the cache is not used.
# Spot check: each file the cache would keep off runs as well, by the chance the host file's testCacheSpotCheck gives
# (a whole number from 0 to 100, in percent, 5 when unset; fullspot()). When one of them fails, the cache kept a pass
# that does not hold: the run says so in a cache-integrity warning, the file's kept passes are removed, and every file
# runs again with no cache (tests() of test.full); that run's result is the suite's.
# With no cache: `conveyor.sh full-test --no-cache` (FULLNOCACHE, fulltest()), no tracer (macOS, no gcc), a
# testCacheSpotCheck that is not one of those numbers, or neither test.fullPerFile nor test.fileCommand set: the run
# says why and test.full runs every file, as with test.cache "off". A run of failed cases alone (fullalone(), its
# CONVEYOR_TEST_RERUN list) never comes here, so it is never served a kept pass.
fullcached() { # <worktree> <commit>
  local wt=$1 mode per fc full so why='' p f rc all=() hit=() spot=() run=() bad=() nc
  local -A off=()
  packget test.cache mode test.fullPerFile per test.fileCommand fc test.full full 2>/dev/null || mode=off
  [ "$mode" = manifest ] || { tests "$wt" test.full; return; }
  if [ -n "${FULLNOCACHE:-}" ]; then why='full-test --no-cache'
  elif ! so=$(cachedeps 2>"$wt.cachewhy"); then why=$(cat "$wt.cachewhy")
  elif ! p=$(fullspot); then why=$p
  elif [ "$per" != true ] && [ -z "$fc" ]; then why='the pack sets neither test.fullPerFile nor test.fileCommand, so no file can run under the tracer alone'; fi
  rm -f "$wt.cachewhy"
  [ -z "$why" ] || { echo "conveyor: full-test: the test cache is not used: $why; every file runs"; tests "$wt" test.full; return; }
  local TC_CMD
  # shellcheck disable=SC2034 # TC_CMD is read by tc_digest() (lib/testcache.sh), through tc_check() and tc_store()
  TC_CMD=$(if [ "$per" = true ]; then fullcmdkey "$wt" "test.full: $full"; else fullcmdkey "$wt" "test.fileCommand: $fc"; fi)
  while IFS= read -r nc; do [ -z "$nc" ] || off[$nc]=1; done < <(jq -r '.test.files // {} | to_entries[] | select(.value.noCache == true) | .key' "$PACK" 2>/dev/null)
  mapfile -t all < <(git -C "$wt" -c core.quotePath=false ls-files | testpaths | grep .)
  for f in "${all[@]}"; do
    if [ -n "${off[$f]:-}" ] || ! tc_check "$wt" "$f" 2>/dev/null; then run+=("$f")
    elif [ $((RANDOM % 100)) -lt "$p" ]; then spot+=("$f"); run+=("$f")
    else hit+=("$f"); fi
  done
  [ ${#spot[@]} = 0 ] || echo "conveyor: full-test: spot-checks ${#spot[@]} file(s) the test cache keeps as passed (testCacheSpotCheck $p%): ${spot[*]}"
  rm -rf "$wt.deps" && mkdir -p "$wt.deps" && { [ ${#hit[@]} = 0 ] || printf '%s\n' "${hit[@]}"; } > "$wt.cached" || { tests "$wt" test.full; return; }
  if [ "$per" = true ]; then
    CONVEYOR_SUITE_CACHED=$wt.cached CONVEYOR_DEPS_DIR=$wt.deps CONVEYOR_DEPS_LIB=$so tests "$wt" test.full; rc=$?
  elif [ ${#run[@]} = 0 ]; then : > "$wt.test"; rc=0
  else
    printf '%s\n' "${run[@]}" > "$wt.run" || return 1
    scoped FULLCMD "export CONVEYOR_TEST_FILELIST=$(printf %q "$wt.run")"$'\n'"$(filecmd "export LD_PRELOAD=$(printf %q "$so") CONVEYOR_DEPS_ROOT=\"\$PWD\" CONVEYOR_DEPS_OUT=$(printf %q "$wt.deps")/\"\${CONVEYOR_TEST_FILE//\\//:}\"; $fc" files)" \
      tests "$wt" test.full; rc=$?
  fi
  fullstore "$wt" "${!off[@]}"
  for f in "${spot[@]}"; do fullresult "$wt" "$f" || bad+=("$f"); done
  if [ ${#bad[@]} -gt 0 ]; then
    echo "conveyor: full-test: cache-integrity warning: the test cache kept ${bad[*]} as passed, and it failed when run again: its kept passes are removed, and every file runs again with no test cache"
    for f in "${bad[@]}"; do rm -f "${ST:?}/testcache/v1/$(tc_key "$f")"-*; done
    CONVEYOR_SUITE_FILES='' tests "$wt" test.full; return
  fi
  fullkept "$wt" "${hit[@]}"
  return $rc
}
# The host file's testCacheSpotCheck, printed: 5 when the file or the setting is not there. Fails, the reason printed,
# for a host file that cannot be read or a value that is not a whole number from 0 to 100.
fullspot() {
  local v=5
  [ ! -e "$HOST" ] || v=$(jq -r '.testCacheSpotCheck | if . == null then 5 elif type == "number" then tostring else "?" + tojson end' "$HOST" 2>/dev/null) \
    || { echo "the host file $HOST cannot be read"; return 1; }
  [[ $v =~ ^([0-9]|[1-9][0-9]|100)$ ]] || { echo "the host file's testCacheSpotCheck ($HOST) is '$v': it must be a whole number from 0 to 100"; return 1; }
  echo "$v"
}
# The command part of the digest (TC_CMD, tc_digest()): <command>, then each word of it that is a file of <worktree>'s
# commit with its blob, so a change to the suite's own script (.conveyor/test-full.sh) keeps no file off.
fullcmdkey() { # <worktree> <command>
  local w b ws=()
  read -ra ws <<<"$2"; printf '%s' "$2"
  for w in "${ws[@]}"; do b=$(git -C "$1" rev-parse -q --verify "HEAD:${w#./}" 2>/dev/null) && printf '\t%s=%s' "${w#./}" "$b"; done
  echo
}
# The results of the run in <worktree>, `<file><TAB>ok|fail` (fail when any of its lines says FAIL), from its logs and
# its output, as suitekeep() reads them; a line of a file kept off (`(cached)`) is not one.
fullresults() { # <worktree>
  local logs=()
  mapfile -t logs < <(testlogs "$1")
  cat "${logs[@]}" "$1.test" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' \
    | awk '/^-- (ok|FAIL) / && !/ \(cached\)$/ { f = $0; sub(/^-- [^ ]* /, "", f); if (!(f in r) || r[f] == "ok") r[f] = ($2 == "ok" ? "ok" : "fail") }
      END { for (f in r) print f "\t" r[f] }'
}
fullresult() { fullresults "$1" | grep -xF -- "$2"$'\tok' > /dev/null; } # <worktree> <file>: 0 when the run passed it
# Each file the run in <worktree> passed whose manifest is in <worktree>.deps, but those named, kept (tc_store()); a
# manifest tc_store() refuses keeps nothing, the reason on the run's output.
fullstore() { # <worktree> [<file never kept>...]
  local f r m; local -A no=()
  for f in "${@:2}"; do no[$f]=1; done
  while IFS=$'\t' read -r f r; do
    m=$1.deps/${f//\//:}
    [ "$r" = ok ] && [ -f "$m" ] && [ -z "${no[$f]:-}" ] || continue
    tc_store "$1" "$f" "$m" 0 2>&1 || echo "conveyor: full-test: the pass of $f is not kept in the test cache"
  done < <(fullresults "$1")
}
# The files kept off, each `-- ok <file> (cached)`, on the run's output and in its log (a file of <worktree>.testlog,
# else <worktree>.test), after a `TESTRUN files=<n>` line, so the suite's count (suiteprog()) holds them.
fullkept() { # <worktree> <file>...
  local o=$1.test; shift
  [ $# -gt 0 ] || return 0
  # Into the log folder only when the runner wrote a log there: suiteprog() reads the folder's files in place of the
  # output, so a first file there would hide a runner that reports to its output alone.
  [ -z "$(testlogs "${o%.test}")" ] || o=${o%.test}.testlog/cached
  { echo "TESTRUN files=$#"; printf -- '-- ok %s (cached)\n' "$@"; } | tee -a "$o"
}
