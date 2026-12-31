# SPDX-License-Identifier: Apache-2.0
# The manifest cache of cards, pushes and full suites.
# Ignore broad read sets for link filtering and retries (more than half the checkout, with a floor of 50).
TESTCACHE_WHOLE=50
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
tc_testfiles() { # <worktree>
  git -C "$1" -c core.quotePath=false ls-files | testpaths
}
# tc_key() of each path, in one process: a process or more per path took 11 s of a Test step's start with 877 test files.
tc_testkeys() { # test paths on stdin
  python3 -ISc 'import hashlib, os, sys
for f in sys.stdin.buffer.read().splitlines():
    sys.stdout.buffer.write(hashlib.sha256(os.fsencode(sys.argv[1]) + b"\t" + f).hexdigest()[:16].encode() + b"\t" + f + b"\n")' "$TC_SCHEMA"
}
# Latest repository inputs by test. Only tc_check can establish a hit.
tc_allreads() ( # <worktree>
  set -o pipefail
  [ -d "${ST:?}/testcache/v1" ] || return 0
  tc_testfiles "$1" | tc_testkeys | python3 -IS "${CODE:-$HERE}/pylib/testdeps.py" reads "$ST/testcache/v1"
)
# The test line of a card that reuses the whole pass its tests had on the change it still holds (testedhere(),
# cardlanding() in lib/cardland.sh). Its why names each test file that pass kept
# (<worktree>.ready kept, testlist.sh passlist() and keptadd(): each at the commit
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
# missing and each folder it listed is as it was at that pass. tc_prune protects each file's candidates. The
# digest holds the test's command (TC_CMD, set by the caller), the values of the environment names in TC_ENV and the
# version of each tool in TC_TOOLS (installed apart from bash and the system, so an update of one changes no other
# input: each tool .conveyor/test-machine.sh installs on its own, as the tracer does not record its paths). The manifest is hashed after the run, so a test that changes a file of the repository that it read is not one to keep.
TC_SCHEMA=8 TC_KEEP=5000 TC_CANDIDATES=8 TC_ENV='LANG LC_ALL LC_CTYPE TZ' TC_TOOLS='git jq node python3 ruff shellcheck'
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
# (fullcached(), cardstore(), cardkeep(), sharedtests()); nothing for a pack that cannot be read.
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
# a folder, including hidden and untracked entries except __pycache__/). Outside and R lines already carry their
# hash, checked by tc_lines before either a digest lookup or a changed-path check.
tc_digest() { # <worktree> <test file> <checked lines> <manifest> [store]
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
        if [ -d "$e" ] && [ ! -L "$e" ]; then
          [ "$e" = __pycache__ ] || printf '%s/\n' "$e"
        else printf '%s\n' "$e"; fi
      done) || { rc=1; break; }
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
    } > "$d/input" && python3 -IS "${CODE:-$HERE}/pylib/testdeps.py" digest "$4" "$2" "${5:-check}" < "$d/input" || rc=1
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
    [ -f "$f" ] && l=$(tc_lines "$f" check "$1") && h=$(tc_digest "$1" "$2" "$l" "$f") && [ "$h" = "${f##*-}" ] || continue
    touch "$f" 2>/dev/null
    [ "${3:-}" != card ] || printf '%s\t%s\n' "$source" "${f##*/}"
    return 0
  done < <(ls -td -- "${ST:?}/testcache/v1/$k"-* 2>/dev/null)
  return 1
}
TC_CHECK_ORIG=$(declare -f tc_check)
# Check multiple test files in one batched Python call (through pylib/daemon.py when CONVEYOR_STDB_SOCK is set and
# CONVEYOR_STDB_DIRECT is unset, else standalone python3 -IS). Emits <test>\t<source_or_dash>\t<manifest_name> per hit.
tc_check_batch() { # <worktree> <plain|card> <test file>...
  local wt=$1 mode=$2 dir=${ST:?}/testcache/v1 parser gdir='' gconfig='' rc=0
  shift 2
  [ $# -gt 0 ] || return 0
  parser=$(cachedeps) || return 1
  [ -d "$dir" ] || return 0
  local TC_CMD=${TC_CMD-}
  [ -n "$TC_CMD" ] || TC_CMD=$(tc_inputs '') || return 1
  if [ "${CONVEYOR_TEST_GIT_FSYNC:-}" != 1 ]; then
    gdir=$(mktemp -d) || return 1
    gconfig=$gdir/gitconfig
    ( testgit "$gconfig" ) || { rm -rf "$gdir"; return 1; }
  fi
  local run=(python3 -IS "${CODE:-$HERE}/pylib/testdeps.py") payload
  payload=$(printf '%s\n' "$@" | jq -Rn --arg schema "$TC_SCHEMA" --arg cmd "$TC_CMD" \
    '{schema: $schema, cmd: $cmd, tests: [inputs]}') || { [ -z "$gdir" ] || rm -rf "$gdir"; return 1; }
  if [ -n "${CONVEYOR_STDB_SOCK:-}" ] && [ -z "${CONVEYOR_STDB_DIRECT:-}" ] && type -t stdbrpc >/dev/null \
      && [[ $dir == /* && $wt == /* && ( -z $parser || $parser == /* ) && ( -z $gconfig || $gconfig == /* ) ]]; then
    stdbrpc testdeps "$CONVEYOR_STDB_SOCK" "${#run[@]}" "${run[@]}" "$dir" batch-check "$wt" "$mode" "$TC_CANDIDATES" "$parser" "$gconfig" <<<"$payload" || rc=$?
  else
    "${run[@]}" batch-check "$dir" "$wt" "$mode" "$TC_CANDIDATES" "$parser" "$gconfig" <<<"$payload" || rc=$?
  fi
  [ -z "$gdir" ] || rm -rf "$gdir"
  return "$rc"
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
  if [ -n "${TC_NOPRUNE:-}" ]; then
    l=$(TC_BATCH='' tc_lines "$3" store "$1") || return 1
  else
    # Finish writing the diagnostic before the caller reads the run summary.
    l=$(set -o pipefail
      { TC_BATCH='' tc_lines "$3" store "$1" 2>&1 >&3 | tee -a "$1.test" >&2; } 3>&1) || return 1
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
  k=$(tc_key "$2") && mkdir -p "$dir" || return 1
  if [ -n "${TC_SOURCE:-}" ]; then
    [[ $TC_SOURCE =~ ^([a-f0-9]{40}|[a-f0-9]{64})$ ]] || return 1
    k+=-$TC_SOURCE
  fi
  tmp=$(mktemp "$dir/.$k.XXXXXXXX") || return 1
  printf '%s\n' "$l" > "$tmp" && h=$(tc_digest "$1" "$2" "$l" "$tmp" store) &&
    mv -f "$tmp" "$dir/$k-$h" || { rm -f "$tmp"; return 1; }
  TC_STORED=$k-$h; [ "${TC_NOPRUNE:-}" = 1 ] || tc_prune "$dir" "$1"
}
# Main, cards and pushes share the reserve. Hash each live path once across all checkouts.
tc_prune() { # <folder> <worktree>
  local f wt live ordered
  local -a passes=("$1"/*)
  [ "${#passes[@]}" -gt "$TC_KEEP" ] || return 0
  # A pass added during discovery can belong to a worktree we have not seen.
  # shellcheck disable=SC2012 # the names contain only hex digits and hyphens
  ordered=$(ls -t "$1") || return 1
  live=$(set -o pipefail
    # Git before 2.36 has no -z for worktree list.
    git -C "$2" worktree list --porcelain | while IFS= read -r wt; do
      [[ $wt == 'worktree '* ]] || continue
      wt=${wt#worktree }
      [ -e "$wt/.git" ] || continue
      tc_testfiles "$wt" | while IFS= read -r f; do
        if [ -f "$wt/$f" ]; then printf '%s\n' "$f"; fi
      done || exit 1
    done | LC_ALL=C sort -u | tc_testkeys | cut -f1) || return 1
  awk -F- -v keep="$TC_KEEP" -v reserve="$TC_CANDIDATES" '
    FILENAME == ARGV[1] { live[$0] = 1; next }
    ($1 in live) && ++seen[$1] <= reserve { keep--; next }
    { extra[++n] = $0 }
    END { for (i = 1; i <= n; i++) if (i > keep) print extra[i] }
  ' <(printf '%s\n' "$live") - <<<"$ordered" | while IFS= read -r f; do rm -f "$1/$f" || exit 1; done
}
