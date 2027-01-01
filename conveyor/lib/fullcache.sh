# SPDX-License-Identifier: Apache-2.0
# The test cache of the full test suite (docs/configuration.md, The test cache of the full test suite): the run of
# test.full in fullrun() (lib/fulltest.sh) with the pack's test.cache "manifest". Sourced by lib/fulltest.sh. The
# passes are those of the content-addressed test cache (lib/testcache.sh tc_check(), tc_store()): one a test file and
# read manifest, kept while each path the manifest names is as it was.
# fullcached <worktree> <commit>: tests() of test.full in <worktree>, with the files CONVEYOR_SUITE_FILES lists when it
# is set (suitereuse()), and its exit. With test.cache "manifest" (where fullrun() reuses no earlier run, so no such
# list is set), each test file of the commit (testpaths()) that tc_check() keeps as passed is not run: its line `-- ok <file> (cached)` is printed and goes
# to the run's log (fullkept()), so the suite's record (suitekeep()) counts it as passed. Never kept off: a file of the
# pack's test.files with noCache true, one that Push anyway skipped (pushskiplist(), lib/pushanyway.sh), and a file whose
# reads could not be verified. The files that run,
# run under the read-manifest tracer (cachedeps()), each in a process
# of its own with a manifest of its own, so their passes are kept for the next run (fullstore()):
# - test.fullPerFile true: test.full runs, given the files kept off in the file CONVEYOR_SUITE_CACHED names, the tracer
#   library in CONVEYOR_DEPS_LIB and the folder of the manifests in CONVEYOR_DEPS_DIR, one a file, named by the file's
#   path with each / as : (this project's .conveyor/test-full.sh keeps that contract).
# - else: each file that is not kept off runs alone through test.fileCommand, side by side on the machine's test slots
#   (fileeach() side, filecmd()), and test.full does not run; with no test.fileCommand the cache is not used.
# Spot check: each file the cache would keep off runs as well, by the chance the host file's testCacheSpotCheck gives
# (a whole number from 0 to 100, in percent, 5 when unset; fullspot()). When one of them fails, the cache kept a pass
# that does not hold: the run says so in a cache-integrity warning, the file's kept passes are removed, and every file
# runs again with no cache (tests() of test.full); that run's result is the suite's. In a pass stopped at its time limit
# (124), a spot-checked file with no result did not run, so it is no failure.
# With no cache: `conveyor.sh full-test --no-cache` (FULLNOCACHE, fulltest()), no tracer (macOS, no gcc), a
# testCacheSpotCheck that is not one of those numbers, or neither test.fullPerFile nor test.fileCommand set: the run
# says why and test.full runs every file, as with test.cache "off". A run of failed cases alone (fullalone(), its
# CONVEYOR_TEST_RERUN list) never comes here, so it is never served a kept pass.
# The files in FULLHELD (fullrun() of Push landed: those Push anyway skipped and no landing changed) are not run and count
# as no pass: test.full is given them too in the file CONVEYOR_SUITE_CACHED names, with the cache off as well. A test.full
# that does not read that list runs them, and a failure of theirs holds no push (fullrun()).
fullcached() { # <worktree> <commit>
  local wt=$1 mode per fc full so why='' p f rc all=() hit=() spot=() run=() bad=() nc
  local -A off=()
  if [ -n "${FULLHELD:-}" ]; then
    printf '%s\n' "$FULLHELD" > "$wt.held" || return 1
    local -x CONVEYOR_SUITE_CACHED=$wt.held
  fi
  packget test.cache mode test.fullPerFile per test.fileCommand fc test.full full 2>/dev/null || mode=off
  [ "$mode" = manifest ] || { tests "$wt" test.full; return; }
  if [ -n "${FULLNOCACHE:-}" ]; then why='full-test --no-cache'
  elif ! so=$(cachedeps 2>"$wt.cachewhy"); then why=$(cat "$wt.cachewhy")
  elif ! p=$(fullspot); then why=$p
  elif [ "$per" != true ] && [ -z "$fc" ]; then why='the pack sets neither test.fullPerFile nor test.fileCommand, so no file can run under the tracer alone'; fi
  rm -f "$wt.cachewhy"
  [ -z "$why" ] || { echo "conveyor: full-test: the test cache is not used: $why; every file runs"; tests "$wt" test.full; return; }
  local -x CONVEYOR_DEPS_LINKS
  CONVEYOR_DEPS_LINKS=$(tc_links "$wt") || return 1
  local TC_CMD TC_BATCH
  # shellcheck disable=SC2034 # TC_CMD is read by tc_digest() (lib/testcache.sh), through tc_check() and tc_store()
  TC_CMD=$(if [ "$per" = true ]; then fullcmdkey "$wt" "test.full: $full"; else fullcmdkey "$wt" "test.fileCommand: $fc" noreport; fi) \
    || { echo "conveyor: full-test: cannot read the test cache inputs, every file runs"; tests "$wt" test.full; return; }
  while IFS= read -r nc; do [ -z "$nc" ] || off[$nc]=1; done < <(tc_nocache)
  nc=$(pushskiplist "$2") || { echo "conveyor: full-test: cannot read the test files that Push anyway skipped, every file runs"; tests "$wt" test.full; return; }
  while IFS= read -r nc; do [ -z "$nc" ] || off[$nc]=1; done <<<"$nc"
  mapfile -t all < <(git -C "$wt" -c core.quotePath=false ls-files | testpaths | grep . | grep -vxF -f <(printf '%s\n' "${FULLHELD:-}"))
  local check_list=() cached_out='' hf hs hm
  local -A cached=()
  for f in "${all[@]}"; do [ -n "${off[$f]:-}" ] || check_list+=("$f"); done
  if [ ${#check_list[@]} -gt 0 ]; then
    if [ -n "${TC_CHECK_ORIG:-}" ] && [ "$(declare -f tc_check)" = "$TC_CHECK_ORIG" ]; then
      if cached_out=$(tc_check_batch "$wt" plain "${check_list[@]}" 2>/dev/null); then
        while IFS=$'\t' read -r hf hs hm; do [ -z "$hf" ] || cached[$hf]=1; done <<<"$cached_out"
      else
        echo "conveyor: full-test: batched cache check failed ($?); running all files" >&2
      fi
    else
      TC_BATCH=$(mktemp) || return 1
      for f in "${check_list[@]}"; do
        ! tc_check "$wt" "$f" 2>/dev/null || cached[$f]=1
      done
      rm -f "$TC_BATCH"
    fi
  fi
  for f in "${all[@]}"; do
    if [ -z "${cached[$f]:-}" ]; then run+=("$f")
    elif [ $((RANDOM % 100)) -lt "$p" ]; then spot+=("$f"); run+=("$f")
    else hit+=("$f"); fi
  done
  [ ${#spot[@]} = 0 ] || echo "conveyor: full-test: spot-checks ${#spot[@]} file(s) the test cache keeps as passed (testCacheSpotCheck $p%): ${spot[*]}"
  rm -rf "$wt.deps" && mkdir -p "$wt.deps" && { [ ${#hit[@]} = 0 ] || printf '%s\n' "${hit[@]}"; } > "$wt.cached" || { tests "$wt" test.full; return; }
  local TC_FULL_GIT=$wt.gitconfig
  if [ "$per" = true ]; then
    [ -z "${FULLHELD:-}" ] || printf '%s\n' "$FULLHELD" >> "$wt.cached" || return 1
    CONVEYOR_SUITE_CACHED=$wt.cached CONVEYOR_DEPS_DIR=$wt.deps CONVEYOR_DEPS_LIB=$so tests "$wt" test.full; rc=$?
  elif [ ${#run[@]} = 0 ]; then : > "$wt.test"; rc=0
  else
    printf '%s\n' "${run[@]}" > "$wt.run" || return 1
    # A test file that runs a suite of its own is given no list of this run's.
    scoped FULLCMD "unset CONVEYOR_SUITE_CACHED; export CONVEYOR_TEST_FILELIST=$(printf %q "$wt.run") CONVEYOR_DEPS_DIR=$(printf %q "$wt.deps") CONVEYOR_DEPS_LIB=$(printf %q "$so")"$'\n'"$(filecmd "$fc" files)" \
      tests "$wt" test.full; rc=$?
  fi
  fullstore "$wt" '' "${!off[@]}"
  rm -f "$TC_FULL_GIT"
  TC_FULL_GIT=''
  # A pass stopped at its time limit (124) may not have reached a spot-checked file: only a failure it gave is one.
  # Bug: such a file was read as failed, so the whole suite ran again and its exit took the place of 124.
  for f in "${spot[@]}"; do
    if [ "$rc" = 124 ]; then ! fullresults "$wt" | grep -xF -- "$f"$'\tfail' > /dev/null || bad+=("$f")
    else fullresult "$wt" "$f" || bad+=("$f"); fi
  done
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
# Capture the batch inputs once, including <command>, then each word of it that is a file of <worktree>'s
# commit with its blob, so a change to the suite's own script (.conveyor/test-full.sh) keeps no file off.
fullcmdkey() { # <worktree> <command> [noreport]
  local w b ws=() cmd=$2
  read -ra ws <<<"$2"
  for w in "${ws[@]}"; do b=$(git -C "$1" rev-parse -q --verify "HEAD:${w#./}" 2>/dev/null) && cmd+=$'\t'"${w#./}=$b"; done
  # Card runs share the report settings, but each writes to its own worktree's report.
  if [[ $2 == "test.fileCommand: "* && ${3:-} != noreport ]]; then
    local REPORT_ARGS REPORT_ENV=() report
    reportask '<worktree>' files || return 1
    if [ -n "$REPORT_ARGS" ] || [ "${#REPORT_ENV[@]}" -gt 0 ]; then
      printf -v report '\t%q' "$REPORT_ARGS" "${REPORT_ENV[@]}"
      cmd+=$'\nreport'"$report"
    fi
  fi
  tc_inputs "$cmd"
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
# manifest tc_store() refuses keeps nothing, the reason on the run's output. The reads of the run's own log folder,
# <worktree>.testlog (CONVEYOR_TEST_LOG, made empty for each run: the runner reads back what it wrote there, such as
# .conveyor/test-changed.sh's kept selection), and of a path in it, go first: they are not an input of the test. So do
# the reads of the worktree's own Git folders (#3157, the owner's answer): its Git folder (a linked worktree's
# <common>/worktrees/<name>) and the common Git folder, including its worktree list.
# Tests that need a worktree list make their own repository. When
# git gives none, no line goes. So do, by the owner's choice, the reads of the machine's host file
# (${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json: the test runner reads where and how a file runs from it, not
# its result) and of a sh-accel builtins library in its cache folder (conveyor/builtins-*.so under
# ${XDG_CACHE_HOME:-$HOME/.cache}, tools/sh-accel/load.sh: a build of the repository's own source, named by its hash).
# The card runner reads its own .rerun to select cases (cardstore excludes partial runs).
# All other outside reads stay in the manifest. Sets FS_STORED: "<file>\t<the name
# tc_store() kept its pass under>", a line for each pass kept. The cache is pruned (tc_prune()) once, after the last
# file, when any pass was kept, not after each one.
fullstore() { # <worktree> <card's case list or empty> [<file never kept>...]
  local f r m g='' c='' reason count=0 tmp retry_sha=''; local -A no=()
  FS_STORED=''
  for f in "${@:3}"; do no[$f]=1; done
  { read -r g; read -r c; } < <(git -C "$1" rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null)
  [[ $g == /* && $c == /* ]] || { g=''; c=''; }
  [ "$g" != "$c" ] || g=''
  while IFS=$'\t' read -r f r; do
    m=$1.deps/${f//\//:}
    [ "$r" = ok ] && [ -z "${no[$f]:-}" ] || continue
    TC_STORED=''
    {
      tc_complete "$m" &&
      L=$2 P=$1.testlog G=$g C=$c H=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json B=${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/builtins- awk 'function at(d) { return d != "" && (p == d || substr(p, 1, length(d) + 1) == d "/") }
      function so(b, n) { n = substr(p, length(b) + 1); return substr(p, 1, length(b)) == b && n ~ /^[^\/]+\.so$/ }
      { p = substr($0, 3); sub(/\t.*/, "", p) }
      /^[DM] \.git\/worktrees$/ { next }
      /^[fmd] / && (at(ENVIRON["P"]) || at(ENVIRON["G"]) || at(ENVIRON["C"]) && index(p, ENVIRON["C"] "/worktrees/") != 1 \
        || p == ENVIRON["H"] || so(ENVIRON["B"]) || (p != "" && p == ENVIRON["L"])) { next }
      { print }' "$m" > "$m.own" \
      && mv -f "$m.own" "$m" && TC_NOPRUNE=1 tc_store "$1" "$f" "$m" 0
    } 2> "$1.deps/.reason" || rm -f "$m.own"
    if [ -n "$TC_STORED" ]; then
      FS_STORED+=$f$'\t'$TC_STORED$'\n'
    else
      count=$((count + 1))
      reason=$(< "$1.deps/.reason")
      tc_unkept "$1" "$f" "${reason:-the cache store failed without a diagnostic}" || echo "conveyor: could not record the unkept pass of $f" >&2
    fi
  done < <(fullresults "$1")
  if [ -z "${TC_RETRY:-}" ]; then
    tmp=$(mktemp "$ST/.unkept.XXXXXXXX") && echo "$count" > "$tmp" && mv -f "$tmp" "$ST/unkept" || echo "conveyor: cannot save the unkept count for Tests" >&2
  fi
  [ -z "$FS_STORED" ] || tc_prune "${ST:?}/testcache/v1" "$1"
}

tc_unkept() { # <worktree> <file> <reason>
  local kind rc=0 sha tree base key tmp q=$ST/testcache/retry
  printf 'conveyor: the test cache did not keep %s: %s\n' "$2" "$3" | tee -a "$1.test" >&2 || rc=1
  case $3 in
    *'sandbox can hide reads'*) kind='a sandbox can hide reads' ;;
    *'complete manifest'*) kind='the trace is incomplete' ;;
    *'cannot be read'*) kind='the manifest cannot be read' ;;
    *': the input changed after the test read it'|*': the input changed while computing the digest'|*': conflicting observations'|*': the missing path now exists'|*': [Errno 2] No such file or directory:'*) kind='an input changed during the run' ;;
    *'no lockfile or package manifest'*) kind='a linked folder has no package file' ;;
    *) kind='the cache could not verify or write the pass' ;;
  esac
  healsadd test-cache 0 '' "$3" "[P2] conveyor/lib/testcache.sh did not keep a pass because $kind" review >/dev/null || rc=1
  if [ "$kind" = 'an input changed during the run' ] && [ -z "${TC_RETRY:-}" ]; then
    # A card's staged tree can disappear before the idle slot opens. Snapshot it once per run.
    if [ -z "$retry_sha" ]; then
      sha=$(git -C "$1" rev-parse --verify HEAD) && base=$(git -C "$1" rev-parse "$sha^{tree}") &&
        tree=$(git -C "$1" write-tree) || return 1
      if [ "$tree" != "$base" ]; then
        sha=$(git -C "$1" commit-tree "$tree" -p "$sha" -m "Conveyor test cache retry") || return 1
      fi
      retry_sha=$sha
    fi
    key=$(tc_key "$2") &&
      mkdir -p "$q" && tmp=$(mktemp "$q/.new.XXXXXXXX") && printf '%s\n' "$2" > "$tmp" &&
      mv -f "$tmp" "$q/$retry_sha-$key" || return 1
  fi
  return "$rc"
}

# serve takes at most one queued file per maintenance turn. Removing the request before
# starting the file and setting TC_RETRY keep a second changed input from looping.
tc_idle() (
  local job f sha wt fc mode key TC_CMD TC_SOURCE TC_RETRY=1 FS_STORED
  local -x CONVEYOR_DEPS_LINKS CONVEYOR_DEPS_LIB CONVEYOR_DEPS_DIR
  local SLOT_FIRST=idle CONVEYOR_TEST_LANDING=''
  for job in "$ST"/testcache/retry/*; do
    [ -f "$job" ] || return 0
    pushbusy && return 0
    cd "$MAIN" || return 1
    sha=${job##*/}; sha=${sha%-*}
    read -r f < "$job" && key=$(tc_key "$f") &&
      [[ $sha =~ ^([a-f0-9]{40}|[a-f0-9]{64})$ && ${job##*/} == "$sha-$key" ]] &&
      git ls-tree -r --name-only "$sha" | testpaths | grep -Fx -- "$f" >/dev/null &&
      packget test.cache mode test.fileCommand fc && [ "$mode" = manifest ] && [ -n "$fc" ] ||
      { echo "conveyor: cannot verify the test or command for $job" >&2; continue; }
    slot_pool || return 1
    slot_try || return 0
    wt=$(mktemp -d "$CARDS/cache-retry.XXXXXXXX") || return 1
    trap 'pushwt "$wt"' EXIT
    pushwt "$wt" "$sha" && CONVEYOR_DEPS_LIB=$(cardtrace "$wt") &&
      CONVEYOR_DEPS_LINKS=$(tc_links "$wt") && TC_CMD=$(fullcmdkey "$wt" "test.fileCommand: $fc" noreport) ||
      { echo "conveyor: cannot prepare the cache retry of $f" >&2; return 1; }
    if pushbusy || slot_yield; then return 0; fi
    TC_SOURCE=$sha CONVEYOR_DEPS_DIR=$wt.deps
    ( cd "$wt" && slot_mine && export CONVEYOR_TEST_LOG=$wt.testlog CONVEYOR_TEST_SLOTS=$HERE/lib/slots.sh CONVEYOR_TEST_ONESLOT=1 &&
      CONVEYOR_LOAD_FACTOR=$(loadfactor) && export CONVEYOR_TEST_TIME=$CODE/tools/testtime.sh CONVEYOR_LOAD_FACTOR &&
      rm "$job" &&
      fileeach one "$fc" "BEGIN { print ${TEST_TIMEOUT:-3600}; exit }" "$LOADSCALE" "$wt.testlog/files" "$f" ) ||
      { echo "conveyor: cache retry failed for $f" >&2; return 1; }
    fullstore "$wt" ''
    return
  done
)
# A card's run (tests(), lib/testrun.sh) under the read-manifest tracer: with the pack's test.cache "manifest" and
# test.fileCommand set, and the tracer there (cachedeps()), prints the tracer and makes <worktree>.deps empty: tests()
# gives both to the run (CONVEYOR_DEPS_LIB, CONVEYOR_DEPS_DIR), and fileeach() runs each file under it, its read
# manifest there. Fails, printing nothing, otherwise: the run is made as with no cache.
cardtrace() { # <worktree>
  local mode fc
  packget test.cache mode test.fileCommand fc 2>/dev/null && [ "$mode" = manifest ] && [ -n "$fc" ] || return 1
  rm -rf "$1.deps" && mkdir -p "$1.deps" && cachedeps
}
# Only after the slot wait and runfiles: a dependency may have changed since selection.
# Give the test record the result of the same check that decides whether the file runs.
cardkeep() { # <worktree> <prior failures and partial runs>
  local fc TC_CMD TC_BATCH skip f hits='' stored='' log nc why rc=0
  packget test.fileCommand fc || return 1
  [ -n "$fc" ] && [ "$cmd" = "$(filecmd "$fc${REPORT_ARGS:+ $REPORT_ARGS}" files "$TEST_FAST")" ] || return 0
  nc=$(tc_nocache) || return 1
  skip=$(git -C "$1" -c core.quotePath=false diff --cached --name-only --no-renames HEAD -- &&
    cut -f1 <<<"$TEST_CASES") || return 1
  skip+=$'\n'$2
  if [ -e "$1.rerun" ]; then
    skip+=$'\n'$(awk -F'\t' '$1 ~ /^(pass|fail|ok|off)$/ {print $2}' "$1.rerun") || return 1
  fi
  TC_CMD=$(fullcmdkey "$1" "test.fileCommand: $fc") || return 1
  local check_list=() batch_out='' hf hs hm
  local -A hit_src=() hit_man=()
  while IFS= read -r f; do
    [[ -n $f && $'\n'$skip$'\n' != *$'\n'"$f"$'\n'* ]] || continue
    if [[ $'\n'$nc$'\n' == *$'\n'"$f"$'\n'* ]]; then
      why='its test.files entry sets noCache, so no kept pass of it is used and the test runs'
      [[ $cw == *$'TESTRUN why\t'"$f"$'\t'* ]] || cw+=${cw:+$'\n'}$'TESTRUN why\t'$f$'\t'$why
    else
      check_list+=("$f")
    fi
  done <<<"$TEST_FILES"
  if [ ${#check_list[@]} -gt 0 ]; then
    if [ -n "${TC_CHECK_ORIG:-}" ] && [ "$(declare -f tc_check)" = "$TC_CHECK_ORIG" ]; then
      if batch_out=$(tc_check_batch "$1" card "${check_list[@]}"); then
        while IFS=$'\t' read -r hf hs hm; do
          [ -n "$hf" ] || continue
          hit_src[$hf]=$hs
          hit_man[$hf]=$hm
        done <<<"$batch_out"
      else
        rc=$?
        echo "conveyor: cardkeep: batched cache check failed ($rc); running all files" >&2
      fi
    else
      local h
      TC_BATCH=$(mktemp) || return 1
      for f in "${check_list[@]}"; do
        if h=$(tc_check "$1" "$f" card); then
          hit_src[$f]=${h%%$'\t'*}
          hit_man[$f]=${h#*$'\t'}
        fi
      done
      rm -f "$TC_BATCH"
    fi
    for f in "${check_list[@]}"; do
      if [ -n "${hit_src[$f]:-}" ]; then
        hits+=$f$'\t'${hit_src[$f]}$'\n'
        stored+=$f$'\t'${hit_man[$f]}$'\n'
        continue
      fi
      why='no saved pass matches the current inputs, so the test runs again'
      [[ $cw == *$'TESTRUN why\t'"$f"$'\t'* ]] || cw+=${cw:+$'\n'}$'TESTRUN why\t'$f$'\t'$why
    done
  fi
  [ -n "$hits" ] || return 0
  log=$(awk -F'\t' 'FILENAME == ARGV[1] { kept[$1] = 1; print "TESTRUN why\t" $1 "\tkept from the run at " $2; next }
    !($2 in kept)' <(printf '%s' "$hits") - <<<"$cw") || return 1
  { [ ! -e "$1.rerun" ] || cat "$1.rerun"; } > "$1.rerun.new" &&
    awk -F'\t' 'NF == 2 {print "pass\t" $1; print "off\t" $1}' <<<"$hits" >> "$1.rerun.new" &&
    mv -f "$1.rerun.new" "$1.rerun" || return 1
  TEST_STORED=${TEST_STORED:+$TEST_STORED$'\n'}$stored
  cw=$log
}
# After each run of a card's tests under the tracer (tests(), which gives traced after cardtrace()), each file it
# passed whole is kept in the test cache (fullstore()), under test.fileCommand's key, as fullcached() keeps a file run
# alone, so sharedtests() (lib/sharedtests.sh) checks its pass after a fix or a move of main. Not kept: a file of the pack's noCache, one the
# run ran only some cases of (testrec()'s ranCases, but those of its ranWhole: a runner logs each case of a file it
# runs whole too) and one its list (<worktree>.rerun) keeps, fails or keeps off cases of
# (`ok`, `fail` and `off` lines). The manifests then go, so a run again keeps none of this run's; what this run kept
# stays in <worktree>.deps/.stored (fullstore()'s FS_STORED), for sharedtests() (lib/sharedtests.sh) to read the pass of
# this card's own run, until the next run under the tracer (cardtrace()).
cardstore() { # <worktree> [traced: anything not empty]
  local fc TC_CMD TC_SOURCE no=() FS_STORED='' list=''
  [ -n "${2:-}" ] || return 0
  # shellcheck disable=SC2034 # TC_CMD is read by tc_digest() (lib/testcache.sh), through tc_store()
  if [ -d "$1.deps" ] && packget test.fileCommand fc 2>/dev/null && [ -n "$fc" ] && TC_SOURCE=$(git -C "$1" rev-parse --verify HEAD) &&
    TC_CMD=$(fullcmdkey "$1" "test.fileCommand: $fc"); then
    mapfile -t no < <(tc_nocache; printf '%s' "${TEST_CASES:-}" | cut -f1; awk -F'\t' '$1 == "ok" || $1 == "fail" || $1 == "off" { print $2 }' "$1.rerun" 2>/dev/null
      testrec "$1" 0 0 | jq -r '(.ranWhole // [] | arrays) as $w | .ranCases // {} | objects | keys - $w | .[]' 2>/dev/null)
    [ ! -s "$1.rerun" ] || list=$1.rerun
    fullstore "$1" "$list" "${no[@]}" >&2
  fi
  rm -f "$1.gitconfig"
  # A kept pass has no new trace. Carry its manifest through this run and the run again.
  if [ -n "${TEST_STORED:-}" ] && [ -s "$1.rerun" ]; then
    TEST_STORED=$(awk -F'\t' 'NR == FNR { if ($1 == "pass") pass[$2] = 1; if ($1 == "fail") failed[$2] = 1; next }
      $1 in pass && !($1 in failed) { print }' "$1.rerun" - <<<"$TEST_STORED") || return 1
    FS_STORED=${TEST_STORED:+$TEST_STORED$'\n'}$FS_STORED
  fi
  TEST_STORED=$FS_STORED
  rm -rf "$1.deps"; mkdir -p "$1.deps" && printf '%s' "$FS_STORED" > "$1.deps/.stored"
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
