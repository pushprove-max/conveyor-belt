#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the manifest cache, the lookup scoped to the files a run selected before a push
# (pushtests(), lib/pushrun.sh), the reused-pass test record
# (reusedrec()), and non-run cleanup and void-run precedence (norun() and voidrun(), lib/testrun.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# A file read alone loses unused-body hits. A call recorded at return misses
# exit and the slot's forks. A partial log must never turn a call into a hit.
t_tcfunctions() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  fx_wt ':' calls.test.sh 'set -e
    . ./other.sh
    . ./loaded.sh
    ! true
    prior
    (sub)
    job & wait "$!"
    if type -t zygote_serve >/dev/null; then
      # Only the slot builtin forks after loading and closes the inherited descriptors.
      mkfifo ready
      (zygote_serve ./socket "$$" request 0 ready && forked) &
      server=$!
      trap "kill $server; wait $server || :" EXIT
      read -r status < ready
      zygote_call ./socket ./loaded.sh
    else forked; fi
    . ./printed.sh
    declare -f shown >/dev/null
    . ./typed.sh
    type typed >/dev/null
    . ./read.sh
    grep found read.sh >/dev/null
    # A script launched like portable.sh launches diffid.py must not leave .. in a load record.
    mkdir bin
    python3 -BS bin/../probe.py
    finish' other.sh 'sub() { echo shadowed; }' loaded.sh 'flag=yes
prior() { [ "$?" = 1 ]; }
sub() { echo child; }
job() { echo background; }
forked() { echo slot; }
finish() { exit 0; }
unused() { echo spare; }' printed.sh 'shown() { echo printed; }
hidden() { echo hidden; }' typed.sh 'typed() { echo old; }' read.sh 'found() { echo found; }' \
    probe.py 'import inspect, os, module, printed
inspect.getsource(printed.shown)
if not os.fork():
    module.child()
    os._exit(0)
assert os.wait()[1] == 0
module.finish()' module.py 'flag = True
def child(): return 123
def finish(): raise SystemExit(0)
def spare(): return 456' printed.py 'def shown(): return 1
def hidden(): return 2'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'so=$(cachedeps) || exit 10
    cd "$FXWT" || exit 11
    TC_CMD=run m=$STUB/reads
    CONVEYOR_DEPS_ROOT=$FXWT CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so bash calls.test.sh || exit 12
    tc_store "$FXWT" calls.test.sh "$m" 0 && tc_check "$FXWT" calls.test.sh || exit 13
    edit() {
      local data
      data=$(< "$1")
      printf "%s\n" "${data/$2/$3}" > "$1"
      if tc_check "$FXWT" calls.test.sh; then got=hit; else got=miss; fi
      printf "%s\n" "$data" > "$1"
      [ "$got" = "$4" ] || { echo "$1 $2 -> $3 gave $got"; exit 14; }
    }
    edit loaded.sh spare other hit
    edit other.sh shadowed changed hit
    for item in child background slot "exit 0" yes unused; do edit loaded.sh "$item" changed miss; done
    edit loaded.sh "unused() { echo spare; }" "" miss
    edit loaded.sh "flag=yes" "flag=yes
added() { :; }" miss
    for file in loaded.sh module.py; do
      mapfile -t defs < "$file"
      edit "$file" "${defs[-2]}
${defs[-1]}" "${defs[-1]}
${defs[-2]}" miss
    done
    edit printed.sh "echo hidden" "echo secret" miss
    edit typed.sh old new miss
    edit read.sh "echo found" "echo other" miss
    if python3 -IS -c "import sys; sys.exit(not hasattr(sys, \"monitoring\"))"; then
      edit module.py 456 789 hit
    fi
    for item in 123 SystemExit True spare; do edit module.py "$item" changed miss; done
    edit module.py "def spare(): return 456" "" miss
    edit module.py "flag = True" "flag = True
def added(): pass" miss
    edit printed.py 2 3 miss
    TC_CMD=cut
    : > "$m.calls"
    tc_store "$FXWT" calls.test.sh "$m" 0 && tc_check "$FXWT" calls.test.sh || exit 15
    edit loaded.sh spare other miss
    edit module.py 456 789 miss'
  [ "$RC" = 0 ] || fail "incorrect kept pass for a loaded function ($RC): $(tail -20 "$T/$CASE/run.out")"
}

# System reads used to discard a passing card file. Only two Test steps show whether dispatch skips it.
t_tcsystem() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["system.test.sh"] | .test.fileCommand = "bash"'
  fx_wt 'echo edit >> a.txt' system.test.sh 'set -e
    cat /etc/localtime >/dev/null
    if [ -e /etc/gitconfig ]; then cat /etc/gitconfig >/dev/null; fi
    ls /sys/devices/system/node >/dev/null
    echo ran >> "$STUB/starts"'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB BASH_ENV
    tests "$FXWT" || exit 10
    key=$(awk "/^system.test.sh/ {print \$2}" "$FXWT.deps/.stored")
    m=$ST/testcache/v1/$key
    grep -q "^f /etc/localtime" "$m" && grep -q "^[fm] /etc/gitconfig" "$m" &&
      grep -q "^d /sys/devices/system/node" "$m" || { cat "$m"; exit 11; }
    # Require a fresh lookup, without the previous selection.
    rm -f "$FXWT.rerun"
    tests "$FXWT" && grep -q "kept from the run at" "$FXWT.testlog/cache"'
  [ "$RC" = 0 ] && [ "$(< "$STUB/starts")" = ran ] ||
    fail "system reads lost the pass or ran twice ($RC): $(cat "$T/$CASE/run.out" "$FXWT.test" "$FXWT.testlog/cache" "$STUB/starts")"
}

# A pass must expire for each kind of outside read, even when the checkout never changes.
t_tcoutside() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  fx_wt ':' a.test.sh 'cat "$ext/input" && ! test -e "$ext/missing" && ls "$ext/list"'
  # /tmp and the tracer's TMPDIR are exempt. Keep the private fixture outside both.
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'export ext
    ext=$(mktemp -d /var/tmp/conveyor.XXXXXXXX) || exit 10
    trap "rm -rf -- \"$ext\"" EXIT
    mkdir "$ext/list" && echo one > "$ext/input" || exit 11
    so=$(cachedeps) || exit 12
    TC_CMD=run
    CONVEYOR_DEPS_ROOT=$FXWT CONVEYOR_DEPS_OUT=$STUB/reads LD_PRELOAD=$so bash "$FXWT/a.test.sh" || exit 13
    tc_store "$FXWT" a.test.sh "$STUB/reads" 0 && tc_check "$FXWT" a.test.sh || exit 14
    echo two > "$ext/input" && ! tc_check "$FXWT" a.test.sh || exit 15
    echo one > "$ext/input" && touch "$ext/missing" && ! tc_check "$FXWT" a.test.sh || exit 16
    rm "$ext/missing" && tc_check "$FXWT" a.test.sh || exit 17
    touch "$ext/list/new" && ! tc_check "$FXWT" a.test.sh || exit 18
    rm "$ext/input" && ! tc_store "$FXWT" a.test.sh "$STUB/reads" 0 &&
      grep -F "$ext/input" "$FXWT.test" | grep "No such file" >/dev/null'
  [ "$RC" = 0 ] || fail "outside input stayed cached or disappeared without a reason ($RC): $(cat "$T/$CASE/run.out")"
}

# A missing newline path must earn a pass distinct from a literal backslash-n and expire when created.
# A read through a newline link must also expire when only its target changes.
t_tcnewline() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  fx_wt ':' a.test.sh 'test ! -e "$name" && cat "$name.link"'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'so=$(cachedeps) || exit 10
    cd "$FXWT" || exit 11
    TC_CMD=run
    export name="$(printf "line\nbreak")"
    touch "line\nbreak" || exit 12
    echo before > dep && ln -s dep "$name.link" || exit 15
    CONVEYOR_DEPS_ROOT=$FXWT CONVEYOR_DEPS_OUT=$STUB/reads LD_PRELOAD=$so bash a.test.sh || exit 13
    tc_store "$FXWT" a.test.sh "$STUB/reads" 0 && tc_check "$FXWT" a.test.sh || exit 14
    echo after > dep && ! tc_check "$FXWT" a.test.sh || exit 16
    echo before > dep && tc_check "$FXWT" a.test.sh || exit 17
    touch "$name" && ! tc_check "$FXWT" a.test.sh'
  [ "$RC" = 0 ] || fail "newline path or link target was cached incorrectly ($RC): $(cat "$T/$CASE/run.out")"
}

# Resolved Node reads used to lose the pass, or miss a lockfile change under /tmp.
t_tclinked() {
  [[ $OSTYPE == linux* ]] && command -v gcc > /dev/null || return 0 # cachedeps needs Linux and gcc
  setup '[]'
  # shellcheck disable=SC2016 # fileeach supplies the test path
  tune --arg cmd 'node "$CONVEYOR_TEST_FILE"' '.linkFromMain = ["node_modules","web/node_modules"]
    | .test.cache = "manifest" | .test.fileCommand = $cmd | .tests.patterns = ["*.test.mjs"]
    | .test.cardSpine = ["linked.test.mjs"]'
  mkdir -p "$R/web/node_modules" "$R/node_modules" || fail "dependency folders"
  echo data > "$R/web/node_modules/input"
  fx_wt 'echo changed >> a.txt' package-lock.json '{}' web/package.json '{}' linked.test.mjs \
    'import {readFileSync, realpathSync} from "node:fs";
     readFileSync(realpathSync("web/node_modules/input"));'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
    deps "$FXWT" && tests "$FXWT" || exit 10
    read -r f key < "$FXWT.deps/.stored" && [ "$f" = linked.test.mjs ] || exit 11
    m=$ST/testcache/v1/$key
    grep -qxF "F web/node_modules" "$m" && grep -qxF "F web/package.json" "$m" || exit 12
    packget test.fileCommand fc && TC_CMD=$(fullcmdkey "$FXWT" "test.fileCommand: $fc") || exit 13
    tc_check "$FXWT" "$f" card || exit 14
    echo "{\"lockfileVersion\":3}" > "$FXWT/package-lock.json" && ! tc_check "$FXWT" "$f" card'
  [ "$RC" = 0 ] || fail "linked Node pass missing or stale ($RC): $(cat "$T/$CASE/run.out" "$FXWT.test")"
}

# A Node manifest cannot cover a second link to Python packages or mask a change to uv.lock.
t_tclinkmixed() {
  setup '[]'
  tune '.linkFromMain = ["node_modules",".venv"]'
  mkdir -p "$R/node_modules" "$R/.venv" || fail "dependency folders"
  fx_wt ':' a.test.sh true package.json '{}'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    deps "$FXWT" && CONVEYOR_DEPS_LINKS=$(tc_links "$FXWT") || exit 10
    TC_CMD=$(fullcmdkey "$FXWT" run) || exit 11
    printf "%s\n" "F node_modules" "F .venv" > "$STUB/manifest"
    tc_store "$FXWT" a.test.sh "$STUB/manifest" 0 && [ -z "$TC_STORED" ] || exit 12
    echo one > "$FXWT/uv.lock"
    tc_store "$FXWT" a.test.sh "$STUB/manifest" 0 && tc_check "$FXWT" a.test.sh || exit 13
    echo two > "$FXWT/uv.lock" && ! tc_check "$FXWT" a.test.sh'
  [ "$RC" = 0 ] || fail "mixed link pass missing or stale ($RC): $(cat "$T/$CASE/run.out")"
}

# A child must record inherited reads again. Even a valid prefix cannot earn a pass after a lost line.
t_tctracefailure() {
  [[ $OSTYPE == linux* ]] && command -v gcc > /dev/null || return 0 # cachedeps needs Linux and gcc
  setup '[]'
  fx_wt ':' a.test.sh true dep data
  local probe='
import os, resource, signal, sys
mode, root, out = sys.argv[1:]
def read(name):
    os.access(root + "/" + name, os.F_OK)
def lose():
    if mode in ("open", "blocked"):
        if mode == "blocked":
            os.chmod(os.path.dirname(out), 0)
        resource.setrlimit(resource.RLIMIT_NOFILE, (0, 0))
    else:
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        limit = os.stat(out).st_size + (4 if mode == "short" else 0)
        resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit))
    read("missing")
    if mode == "blocked":
        os.chmod(os.path.dirname(out), 0o700)
read("dep")
read("dep")
if mode == "parent":
    lose()
elif not os.fork():
    read("dep")
    read("dep")
    read("child")
    if mode != "ok":
        lose()
    os._exit(0)
else:
    assert os.wait()[1] == 0
    read("after")
'
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'CODE=$HERE XDG_CACHE_HOME=$STUB/cache
    so=$(cachedeps) || exit 10
    mkdir -p "$FXWT.deps" "$FXWT.testlog" || exit 10
    for mode in ok parent child short open blocked; do
      m=$FXWT.deps/$mode.test.sh
      err=$(CONVEYOR_DEPS_ROOT=$FXWT CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so python3 -IS -c '"${probe@Q}"' "$mode" "$FXWT" "$m" 2>&1) &&
        [ -z "$err" ] || { echo "$mode: $err"; exit 11; }
      if [ "$mode" = ok ]; then
        [ "$(grep -cx "F dep" "$m")" = 2 ] && grep -qx "M child" "$m" && grep -qx "M after" "$m" || { cat "$m"; exit 12; }
        tc_lines "$m" store >/dev/null || exit 12
        # A sandbox exec loses the mapping. Check before namespace setup, even on hosts that forbid it.
        if command -v bwrap >/dev/null; then
          CONVEYOR_DEPS_ROOT=$FXWT CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so bwrap --version && ! tc_lines "$m" store || exit 15
        fi
      else
        grep -qx "F dep" "$m" && ! tc_store "$FXWT" a.test.sh "$m" 0 && [ -z "$TC_STORED" ] || { echo "$mode"; exit 13; }
        grep -F "$m:" "$FXWT.test" | grep -E "python3.*(open manifest|incomplete append)" >/dev/null || exit 16
        echo "-- ok $mode.test.sh" >> "$FXWT.test"
      fi
    done
    # Filtering the run logs must not turn a failed trace into a clean manifest.
    fullstore "$FXWT" ""
    [ -z "$FS_STORED" ] && ! tc_lines "$FXWT.deps/short.test.sh" store || exit 14'
  [ "$RC" = 0 ] || fail "lost child reads, duplicate records or accepted incomplete trace ($RC): $(cat "$T/$CASE/run.out")"
}

# A batch must not probe tools per file or per candidate, trust old keys, or reuse stale file hashes.
t_tcbatch() {
  setup '[]'
  fx_wt ':' a.test.sh true b.test.sh true dep data
  printf '%s\n' '#!/bin/sh' 'echo probe >> "$STUB/probes"' 'cat "$STUB/version"' > "$STUB/counttool"
  chmod +x "$STUB/counttool"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    export STUB PATH=$STUB:$PATH
    TC_TOOLS=counttool wt=$FXWT dir=$ST/testcache/v1
    echo one > "$STUB/version"
    echo "F dep" > "$STUB/manifest"
    TC_CMD=$(fullcmdkey "$wt" run) || exit 10
    for f in a.test.sh b.test.sh; do
      tc_store "$wt" "$f" "$STUB/manifest" 0 && [ -n "$TC_STORED" ] && tc_check "$wt" "$f" || exit 11
    done
    echo changed > "$wt/dep"
    # A changed read used to refuse a pass without naming the input.
    ! tc_check "$wt" b.test.sh 2>"$STUB/miss" && grep -F "b.test.sh: digest differs: F dep" "$STUB/miss" || exit 12
    echo data > "$wt/dep"
    pass=$dir/$TC_STORED
    old=$(printf %s b.test.sh | p_sha256)
    legacy=$dir/${old:0:16}-${TC_STORED#*-}
    mv "$pass" "$legacy" && ! tc_check "$wt" b.test.sh && mv "$legacy" "$pass" || exit 13
    touch -t 200001010000 "$pass" || exit 14
    for ((i=1; i<=TC_CANDIDATES; i++)); do
      printf -v name "%064d" "$i"
      candidate=$dir/${TC_STORED%-*}-$name
      echo "F dep" > "$candidate" && touch -t 200101010000 "$candidate" || exit 14
    done
    ! tc_check "$wt" b.test.sh && touch "$pass" && tc_check "$wt" b.test.sh || exit 15
    [ "$(grep -c probe "$STUB/probes")" = 1 ] || exit 16
    echo two > "$STUB/version"
    TC_CMD=$(fullcmdkey "$wt" run) && ! tc_check "$wt" a.test.sh || exit 17'
  [ "$RC" = 0 ] || fail "test cache batch reused stale inputs, exceeded its lookup bound or missed a current pass ($RC): $(cat "$T/$CASE/run.out")"
}

# The push used to hash every pass, even files no landing selected, and missed the card's actual pass.
t_cachepushfs() {
  pushfix true
  tune '.test.cache = "manifest" | .test.report = {runner:"jest", format:"jest-json", env:{FORCE_COLOR:"0"}, args:"--json --outputFile=<file>"}'
  # shellcheck disable=SC2016 # expanded in the loop's shell
  pushnow 'pushcardpass lib/cart.test.js lib/cart-all.test.js || exit 1
    eval "sums0 ()$(declare -f cachesums | tail -n +2)"
    cachesums() { tee -a "$STUB/hashed" | sums0 "$@"; }
    cd "$R" && pushtests c2 2 "$l2" "$base"' &&
    grep -qxF lib/cart.test.js "$STUB/hashed" && ! grep -qF lib/cart-all.test.js "$STUB/hashed" &&
    grep -qF '1 test file(s) changed by the landings since the last push passed before' "$T/$CASE/push.out" &&
    [ ! -s "$STUB/ran" ] || fail "push missed the card pass or hashed unrelated files: $(cat "$STUB/hashed" "$T/$CASE/push.out" 2>&1)"
}

# A push looked only under test.fileCommand and missed the full suite's per-file pass.
t_pushsuitecache() {
  pushfix true
  tune '.test.cache = "manifest" | .test.fullPerFile = true'
  pushnow 'cd "$R" && pushpasslogs lib/cart.test.js &&
    packget test.full full && TC_CMD=$(fullcmdkey "$R" "test.full: $full") &&
    fullstore "$R" "" && unset TC_CMD &&
    pushtests c2 2 "$l2" "$base"' &&
    grep -qF "passed before with the same inputs" "$T/$CASE/push.out" &&
    [ ! -s "$STUB/ran" ] || fail "push missed the suite pass: $(cat "$T/$CASE/push.out" 2>&1)"
}

# A push hid the tracer's failure reason when it ran without the cache.
t_pushcachewhy() {
  pushfix true
  tune '.test.cache = "manifest"'
  pushnow 'cachedeps() { echo "tracer build failed" >&2; return 1; }
    cd "$R" && pushtests c2 2 "$l2" "$base"'
  grep -qF "tracer build failed" "$T/$CASE/push.out" && grep -qxF "$l2 lib/cart.test.js" "$STUB/ran" ||
    fail "missing tracer error or test run: $(cat "$T/$CASE/push.out" 2>&1)"
}

# The Board called setup Testing and showed three unknown counts before the first file.
t_pushpreparing() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps needs Linux and gcc
  pushfix true
  tune '.test.cache = "manifest"'
  # Capture the real push writes in order. The last record alone loses the steps before tests.
  pushnow 'cd "$R" || exit 1
    for i in 3 4 5; do
      git commit -q --allow-empty -m landing &&
        record "c$i" "$i" landed ok "$(jq -cn --arg sha "$(git rev-parse HEAD)" "{sha: \$sha, product:false}")" || exit 1
    done
    eval "orig_$(declare -f pushtests)"
    pushstages
    pushtests() { cat "$PUSHING" > "$STUB/stages"; orig_pushtests "$@"; }
    push c5 5'
  # Replay the first record with a live pid so the snapshot reads membership from the push commit.
  head -1 "$STUB/stages" | jq --argjson pid "$$" '.pid = $pid' > "$ST/pushing"
  loop snapshot --live --fresh | jq -e '.health | select(.pushing.cards | length == 5)' > "$STUB/first" ||
    fail "first snapshot missed a landing"
  node -e '
    const assert = require("node:assert/strict");
    global.window = global;
    global.document = {};
    require(process.argv[1] + "/app.js");
    require(process.argv[1] + "/parts/units-data.js");
    const records = require("node:fs").readFileSync(0, "utf8").trim().split("\n").map(s => JSON.parse(s));
    assert.ok(!records[0].files);
    const {pushing: {cards}, unpushed} = JSON.parse(require("node:fs").readFileSync(process.argv[2]));
    const steps = new Map();
    for (const r of records) {
      const b = { pushing: {...r, cards}, unpushed };
      const p = window.UNITS.beltRows({cards: [], pushes: [b]})[0].batchPush.push;
      assert.deepEqual([p.head, p.current.length, p.waiting.length], ["5 landings in one push", 5, 0]);
      if (!steps.has(r.stage)) steps.set(r.stage, [p.tag, p.text, p.bar?.chosen]);
    }
    assert.deepEqual([...steps.values()], [
      ["Preparing", "Getting the worktree ready", undefined],
      ["Preparing", "Choosing the test files for 5 landings", undefined],
      ["Preparing", "Checking which test files can be skipped: 0 of 1", 1],
      ["Testing", "0 of 1 test files · 0 to check again", 1],
      ["Checking failures", "Running 1 failed file again, each alone: 0 done · 0 passed · 0 failed again", 1],
      ["Finding the cause", "Looking for the landing that broke 1 file: 0 of 1", 1],
    ]);
  ' "$SRC/../.claude/dashboard" "$STUB/first" < "$STUB/stages" || fail "push stages: $(cat "$T/$CASE/push.out" "$STUB/stages")"
}

# A second push of the same commit used to rerun the passing file.
t_pushsamepass() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  pushfix true
  tune '.test.cache = "manifest"'
  echo 'cat "$1" >> "$STUB/ran"' > "$STUB/one"
  # A new push has no retry marker from the first one. Only a verified manifest can skip the file.
  pushnow 'cd "$R" && pushtests c2 2 "$l2" "$base" &&
    [ -s "$STUB/ran" ] && : > "$STUB/ran" && PUSHTESTED=$STUB/second pushtests c2 2 "$l2" "$base"' &&
    [ ! -s "$STUB/ran" ] && grep -q "1 test file(s).*passed before" "$T/$CASE/push.out" ||
    fail "the second push did not reuse the pass: $(cat "$T/$CASE/push.out")"
}

# A changed input lost the pass silently, or retried it in a push or ahead of a card.
t_pushidlepass() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  pushfix true
  tune '.test.cache = "manifest"'
  local input
  input=$(mktemp /var/tmp/conveyor.XXXXXXXX) || fail "cannot make outside input"
  printf '%s\n' 'cat "$1" "$input" >/dev/null' 'echo ran >> "$STUB/ran"' 'echo edit >> "$input"' > "$STUB/one"
  # shellcheck disable=SC2016 # expanded in the push shell
  pushnow "export input=${input@Q}"'
    cd "$R" && pushtests c2 2 "$l2" "$base" && [ "$(cat "$ST/unkept")" = 1 ] || exit 2
    # The outer runner can hold every slot. Only this claim should delay the retry.
    export CONVEYOR_TEST_POOL=1:$STUB/pool
    slot_pool && slot_claim && tc_idle && [ "$(wc -l < "$STUB/ran")" = 1 ] || exit 2
    slot_unclaim
    tc_idle && tc_idle && [ "$(wc -l < "$STUB/ran")" = 2 ] &&
      [ "$(grep -c "an input changed during the run" "$SELFHEALS")" = 1 ]' &&
    grep -q 'did not keep lib/cart.test.js: .*input changed' "$T/$CASE/push.out" ||
    fail "missing reason, duplicate finding or wrong retry count: $(cat "$T/$CASE/push.out" "$STUB/ran" 2>&1)"
  rm -f "$input"
}

# A failed push lost its two good passes. A later edit to one input must expire just its reader.
t_pushpartialcache() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps needs Linux and gcc
  pushfix true
  tune '.test.cache = "manifest"'
  echo first > "$R/dep"
  echo 'cat dep' > "$R/lib/read.test.js"
  echo : > "$R/lib/plain.test.js"
  git -C "$R" add lib dep && git -C "$R" commit -qm tests || fail "add linked files"
  pushnow 'cd "$R" && tip=$(git rev-parse HEAD) &&
    record c3 3 landed ok "$(jq -cn --arg sha "$tip" "{sha: \$sha, product:false}")" || exit 1
    echo "{\"pid\":$BASHPID}" > "$PUSHING"
    pushstages
    pushtests c3 3 "$tip" "$base" && exit 2
    jq -es "any(.stage == \"tests\" and (.files.chosen | length) == 3 and .files.failed == [\"lib/cart.test.js\"])" "$STUB/stages" &&
      jq -e ".files.failed == [\"lib/cart.test.js\"]" "$PUSHING" || exit 3
    echo : > lib/cart.test.js && git commit -qam fix || exit 4
    : > "$STUB/ran"
    pushtests c4 4 "$(git rev-parse HEAD)" "$base" &&
      jq -e ".files | .chosen == [\"lib/cart.test.js\"] and .done == .chosen and .skipped == 2" "$PUSHING" &&
      [ "$(cut -d" " -f2 "$STUB/ran")" = lib/cart.test.js ] || exit 5
    echo second > dep && git commit -qam input || exit 6
    : > "$STUB/ran"
    pushtests c5 5 "$(git rev-parse HEAD)" "$base" &&
      [ "$(cut -d" " -f2 "$STUB/ran")" = lib/read.test.js ]' &&
    grep -qF '2 test file(s) changed by the landings since the last push or failed in the last push passed before' "$T/$CASE/push.out" ||
    fail "push lost good passes, counted skipped files or missed a changed read ($?): $(cat "$T/$CASE/push.out" "$STUB/ran" 2>&1)"
}

retryfixture() {
  pushfix true
  tune '.test.cache = "manifest"'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n '{testSlots:1, testTmpMB:512}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "retry limits"
  # A failed file used to retry with the live home or lose the machine's slot and space limits.
  printf '%s\n' '[[ $XDG_CACHE_HOME == "$HOME/.cache" && $GIT_CONFIG_GLOBAL == "$HOME/.gitconfig" ]] || exit 1' \
    'jq -e ".testSlots == 1 and .testTmpMB == 512" "$XDG_CONFIG_HOME/conveyor/host.json" || exit 1' \
    'echo "$1" >> "$STUB/ran"' '[ "$(wc -l < "$STUB/ran")" -gt 1 ]' > "$STUB/one"
}

# A retry pass must not suppress the next push at a new commit with identical test inputs.
t_pushretryuncached() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps needs Linux and gcc
  retryfixture
  pushnow 'cd "$R" && pushtests c2 2 "$l2" "$base" &&
    [ "$(wc -l < "$STUB/ran")" -eq 2 ] && git commit --allow-empty -qm next &&
    pushtests c3 3 "$(git rev-parse HEAD)" "$base"' &&
    [ "$(wc -l < "$STUB/ran")" -eq 3 ] || fail "push reused a retry: $(cat "$T/$CASE/push.out" "$STUB/ran" 2>&1)"
}

# A recovered retry erased the completed files during batch checks but left the skip count.
t_pushretrycounts() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps needs Linux and gcc
  retryfixture
  tune '.test.wholeCommands = [] | .test.cardSpine = ["lib/cart-all.test.js"]'
  loop control rules push=on pushbatch=on pushbatchtests=linked >/dev/null || fail "batch rules"
  pushnow 'cd "$R" && pushcardpass lib/cart-all.test.js || exit 1
    pushstages
    push c2 2' &&
    jq -es 'any(.stage == "retry") and (last | .stage == "tests" and
      (.files | .chosen == ["lib/cart.test.js"] and .done == .chosen and .failed == [] and .skipped == 1))' "$STUB/stages" ||
    fail "batch checks lost the first run: $(cat "$T/$CASE/push.out" "$STUB/stages")"
}

# All must run and count even a cached file, and save new passes except those marked noCache.
t_pushallcache() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0 # cachedeps needs Linux and gcc
  pushfix true
  tune '.test.cache = "manifest" | .test.wholeCommands = [] | .test.files["a.test.sh"].noCache = true'
  loop control rules push=on pushbatch=on pushbatchtests=all >/dev/null || fail "batch rules"
  echo good > "$R/lib/cart.js"
  echo : > "$R/lib/cart-all.test.js"
  git -C "$R" commit -qam fix || fail "fix cart"
  pushnow 'cd "$R" && pushcardpass lib/cart.test.js || exit 1
    echo "{\"pid\":$BASHPID}" > "$PUSHING"
    pushtests c3 3 "$(git rev-parse HEAD)" "$base" &&
      jq -e ".files | (.chosen | sort) == [\"a.test.sh\",\"lib/cart-all.test.js\",\"lib/cart.test.js\"] and .done == .chosen" "$PUSHING" &&
      compgen -G "$ST/testcache/v1/$(tc_key lib/cart-all.test.js)-*" &&
      ! compgen -G "$ST/testcache/v1/$(tc_key a.test.sh)-*"' &&
    [ "$(cut -d" " -f2 "$STUB/ran" | sort)" = $'a.test.sh\nlib/cart-all.test.js\nlib/cart.test.js' ] ||
    fail "all skipped a cached file or miscounted progress: $(cat "$T/$CASE/push.out" "$STUB/ran" 2>&1)"
}

# reusedrec() (lib/testcache.sh) writes the extra fields of a test pass that reuses an earlier pass (cardlanding(),
# lib/cardland.sh). Bugs it catches: the emitted record fails the record check (recok / pylib/schema.py), drops zero
# token usage, loses kept-file provenance from <worktree>.ready's .kept in why, copies .ready's head or units into why,
# writes why: {} when .kept is empty or .ready is missing, drops slotWait/slotWaitAt/runEnd, or invents run fields
# (run, wait, tests, ran, ended, selected, slotsFree) though no test ran.
t_reusedrec() {
  setup '[]'
  local w=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" || fail "the cards folder could not be made"
  cat > "$w.ready" <<'EOF'
{"tested":true,"head":"1111111111111111111111111111111111111111","units":["a.test.sh","extra.test.sh"],"kept":{"a.test.sh":["kept from the run at deadbeef"],"b.test.sh":["kept from the run at cafebabe"]}}
EOF
  # shellcheck disable=SC2016 # $wt and $TEST_STEP* are expanded inside fx_in's engine shell
  fx_in "wt=$(printf %q "$w")"'
    TEST_STEPWAIT=3 TEST_STEPWAITAT="100:103 " TEST_STEPEND=110
    record c7 7 test pass "$(reusedrec "$wt" 4)" || exit 1
    printf "%s\n" "{\"tested\":true,\"head\":\"1111111111111111111111111111111111111111\",\"units\":[\"extra.test.sh\"],\"kept\":{}}" > "$wt.ready"
    TEST_STEPWAIT="" TEST_STEPWAITAT="" TEST_STEPEND=""
    record c7 7 test pass "$(reusedrec "$wt" 0)" || exit 1
    rm -f "$wt.ready"
    record c7 7 test pass "$(reusedrec "$wt" 2)" || exit 1'
  [ "$RC" = 0 ] || fail "reusedrec() could not be recorded: $(cat "$T/$CASE/run.out" 2>&1)"
  recok "$ST/cards.jsonl" "reusedrec()"
  jq -se '
    def norunfields: . as $r | ["run","wait","tests","ran","ended","selected","slotsFree"] | all(. as $k | $r | has($k) | not);
    def zerotokens: .tokens == {claude:0,codex:0} and .usage == {input:0,write:0,write1h:0,read:0,output:0};
    length == 3
    and (.[0] | .step == "test" and .result == "pass" and .reused == true and .sec == 4 and zerotokens and norunfields
      and .why == {"a.test.sh":["kept from the run at deadbeef"],"b.test.sh":["kept from the run at cafebabe"]}
      and .slotWait == 3 and .slotWaitAt == [[100,103]] and .runEnd == 110)
    and (.[1] | .step == "test" and .result == "pass" and .reused == true and .sec == 0 and zerotokens and norunfields
      and .slotWait == null and (has("why") | not) and (has("slotWaitAt") | not) and (has("runEnd") | not))
    and (.[2] | .step == "test" and .result == "pass" and .reused == true and .sec == 2 and zerotokens and norunfields
      and .slotWait == null and (has("why") | not) and (has("slotWaitAt") | not) and (has("runEnd") | not))' \
    "$ST/cards.jsonl" > /dev/null \
    || fail "reusedrec() did not emit the expected reused test records: $(cat "$ST/cards.jsonl" 2>&1)"
}

# norun() and voidrun() (lib/testrun.sh). Bugs it catches: norun() leaves stale coverage (<worktree>.uncovered), prior
# run files (.testlog, .first, .testlist, .noresult, .zerocase), or timing globals (TEST_WAIT, TEST_RUN, TEST_FREE) so
# stale coverage or timings leak into testrec(); voidrun() reverses precedence when both .zerocase and .noresult are
# non-empty (treating a zero-case changed test as void instead of a real failure), fails to report .noresult once
# .zerocase is empty or absent, lets .zerocase override a signal kill (exit > 128), or treats exit 0 as void.
t_norunvoid() {
  setup '[]'
  local w=$T/$CASE/cards/c7
  mkdir -p "$T/$CASE/cards" || fail "the cards folder could not be made"
  # shellcheck disable=SC2016 # $wt, $out and $TEST_* are expanded inside fx_in's engine shell
  fx_in "wt=$(printf %q "$w") d=$(printf %q "$T/$CASE")"'
    printf "a.test.sh ran no case\n" > "$wt.zerocase"
    printf "filter matched no case\n" > "$wt.noresult"
    out=$(voidrun "$wt" 1); printf "%s\t%s\n" "$?" "$out" > "$d/both"
    out=$(voidrun "$wt" 137); printf "%s\t%s\n" "$?" "$out" > "$d/sig"
    : > "$wt.zerocase"
    out=$(voidrun "$wt" 1); printf "%s\t%s\n" "$?" "$out" > "$d/emptyz"
    rm -f "$wt.zerocase"
    out=$(voidrun "$wt" 1); printf "%s\t%s\n" "$?" "$out" > "$d/onlynr"
    out=$(voidrun "$wt" 0); printf "%s\t%s\n" "$?" "$out" > "$d/zero"
    mkdir -p "$wt.testlog" && printf "== a.test.sh\n" > "$wt.testlog/1.log"
    printf "first\n" > "$wt.first"
    printf "%s\n" "{\"mode\":\"changed\",\"files\":1,\"by\":\"map\"}" > "$wt.testlist"
    printf "a.test.sh ran no case\n" > "$wt.zerocase"
    printf "%s\n" "{\"checked\":1,\"count\":1,\"uncovered\":[{\"file\":\"a.sh\",\"lines\":\"1\"}]}" > "$wt.uncovered"
    TEST_WAIT=5 TEST_RUN=12 TEST_FREE=3
    norun "$wt" "checks failed; no test file ran."
    printf "%s|%s|%s\n" "$TEST_WAIT" "$TEST_RUN" "$TEST_FREE" > "$d/vars"
    testrec "$wt" 1 0 > "$d/norun.rec"'
  [ "$RC" = 0 ] || fail "norun()/voidrun() harness failed: $(cat "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$T/$CASE/both")" = $'1\t' ] \
    || fail "voidrun() with both .zerocase and .noresult did not let .zerocase take precedence: $(cat "$T/$CASE/both" 2>&1)"
  [ "$(cat "$T/$CASE/sig")" = $'0\texit 137: the run was killed by a signal' ] \
    || fail "voidrun() did not treat signal kill 137 as void over .zerocase: $(cat "$T/$CASE/sig" 2>&1)"
  [ "$(cat "$T/$CASE/emptyz")" = $'0\tfilter matched no case' ] \
    || fail "voidrun() with empty .zerocase did not report .noresult: $(cat "$T/$CASE/emptyz" 2>&1)"
  [ "$(cat "$T/$CASE/onlynr")" = $'0\tfilter matched no case' ] \
    || fail "voidrun() with only .noresult did not report it as void: $(cat "$T/$CASE/onlynr" 2>&1)"
  [ "$(cat "$T/$CASE/zero")" = $'1\t' ] \
    || fail "voidrun() treated exit 0 with .noresult as void: $(cat "$T/$CASE/zero" 2>&1)"
  local ext
  for ext in uncovered testlog first testlist noresult zerocase; do
    [ ! -e "$w.$ext" ] || fail "norun() did not remove stale $w.$ext"
  done
  [ "$(cat "$T/$CASE/vars")" = '||' ] \
    || fail "norun() did not clear TEST_WAIT, TEST_RUN, and TEST_FREE: $(cat "$T/$CASE/vars" 2>&1)"
  [ "$(cat "$w.test" 2>&1)" = "checks failed; no test file ran." ] \
    || fail "norun() did not write its text to $w.test: $(cat "$w.test" 2>&1)"
  jq -e '(has("coverage") | not) and (has("list") | not) and .wait == null and .run == null and .slotsFree == null' \
    "$T/$CASE/norun.rec" > /dev/null \
    || fail "testrec() after norun() still carried stale coverage, list, or timing fields: $(cat "$T/$CASE/norun.rec" 2>&1)"
}
