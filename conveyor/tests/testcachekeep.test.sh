#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A remapped read lost every pass, or reused a stale pass after the source changed.
# Bug caught: bwrap --tmpfs and --symlink (used by buildersandbox.sh) failed the tracer with "unsupported sandbox option".
t_tcsandbox() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null && command -v bwrap >/dev/null || return 0
  bwrap --bind / / -- true || { echo "tcsandbox: cannot create a user namespace" >&2; return 0; }
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["box.test.sh"] | .test.fileCommand = "bash"'
  mkdir "$STUB/box" "$STUB/tmp" "$R/sub" || fail "cannot make the sandbox mount points"
  fx_wt 'echo edit >> a.txt' dep one sub/s sub-one box.test.sh \
    'bwrap --bind / / --ro-bind "$PWD" "$STUB/box" --tmpfs "$STUB/tmp" --symlink "$PWD/dep" "$STUB/tmp/dep.link" --ro-bind "$PWD/sub" "$STUB/tmp/sub" -- sh -c '\''cat "$1/dep"; cat "$2/dep.link"; cat "$2/sub/s"'\'' _ "$STUB/box" "$STUB/tmp" >> "$STUB/starts"'
  # Only dispatch shows both the skipped second run and the new read on the third.
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB BASH_ENV
    tests "$FXWT" && rm -f "$FXWT.rerun" && tests "$FXWT" &&
      grep -q "kept from the run at" "$FXWT.testlog/cache" || exit 10
    echo two > "$FXWT/dep" && rm -f "$FXWT.rerun" && tests "$FXWT" || exit 11
    echo sub-two > "$FXWT/sub/s" && rm -f "$FXWT.rerun" && tests "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/starts")" = $'one\none\nsub-one\ntwo\ntwo\nsub-one\ntwo\ntwo\nsub-two' ] ||
    fail "sandbox cache missed reuse or the source edit ($RC): $(cat "$T/$CASE/run.out" "$FXWT.test" "$STUB/starts")"
}

# A busy test evicted another file's only pass when the store was full.
t_tcprune() {
  setup '[]'
  fx_wt ':' quiet.test.sh true busy.test.sh true
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    TC_KEEP=9 TC_CMD=run d=$ST/testcache/v1
    echo "F quiet.test.sh" > "$STUB/reads"
    tc_store "$FXWT" quiet.test.sh "$STUB/reads" 0 || exit 10
    quiet=$TC_STORED
    touch -t 200001010000 "$d/$quiet" || exit 11
    key=$(tc_key busy.test.sh) || exit 11
    for i in {1..308}; do
      printf -v name "%s-%040d-%064d" "$key" "$i" "$i"
      echo "F busy.test.sh" > "$d/$name" || exit 12
      if [ "$i" = 8 ]; then tc_prune "$d" "$FXWT" || exit 13; fi
    done
    touch -t 203001010000 "$d/$name" && tc_prune "$d" "$FXWT" && [ "$(ls "$d" | wc -l)" = 9 ] &&
      [ -f "$d/$name" ] && [ -f "$d/$quiet" ] && tc_check "$FXWT" quiet.test.sh'
  [ "$RC" = 0 ] || fail "300 more passes lost the quiet test or the newest busy pass ($RC): $(cat "$T/$CASE/run.out")"
}

# A prune from another checkout evicted the only pass for a staged card test.
t_tcpruneshared() {
  setup '[]'
  fx_wt 'echo true > card.test.sh' main.test.sh true
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    # Git 2.34 refused -z and stopped every store above the limit.
    git() {
      [[ " $* " != *" worktree list "*"-z "* ]] || return 129
      command git "$@"
    }
    TC_CMD=run TC_KEEP=1
    echo "F card.test.sh" > "$STUB/reads"
    tc_store "$FXWT" card.test.sh "$STUB/reads" 0 || exit 10
    echo "F main.test.sh" > "$STUB/reads"
    tc_store "$R" main.test.sh "$STUB/reads" 0 &&
      tc_check "$FXWT" card.test.sh && tc_check "$R" main.test.sh'
  [ "$RC" = 0 ] || fail "a shared prune lost a live test pass ($RC): $(cat "$T/$CASE/run.out")"
}

# Deleted tests and old schemas kept a permanent reserve, even above TC_KEEP.
t_tcprunestale() {
  setup '[]'
  fx_wt 'echo true > gone.test.sh' live.test.sh true
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    TC_CMD=run TC_KEEP=2 d=$ST/testcache/v1
    echo "F live.test.sh" > "$STUB/reads"
    tc_store "$FXWT" gone.test.sh "$STUB/reads" 0 || exit 10
    gone=$TC_STORED
    rm "$FXWT/gone.test.sh" && touch -t 200001010000 "$d/$gone" || exit 11
    TC_SCHEMA=$((TC_SCHEMA - 1)) tc_store "$FXWT" live.test.sh "$STUB/reads" 0 || exit 12
    old=$TC_STORED
    tc_store "$FXWT" live.test.sh "$STUB/reads" 0 &&
      [ ! -e "$d/$gone" ] && [ -f "$d/$old" ] || exit 13
    TC_KEEP=1 tc_prune "$d" "$FXWT" && [ ! -e "$d/$old" ] && tc_check "$FXWT" live.test.sh'
  [ "$RC" = 0 ] || fail "stale keys escaped the store limit ($RC): $(cat "$T/$CASE/run.out")"
}

# The idle worker lost a new staged test, or replaced the foreground count with its own zero.
t_tcstagedretry() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  tune '.test.cache = "manifest" | .tests.patterns = ["*.test.sh"] | .test.fileCommand = "bash"'
  local input script='cat "$input" >> "$STUB/seen"
    if [ ! -s "$input" ]; then echo changed > "$input"; fi'
  fx_wt 'printf "%s\n" "$script" > new.test.sh' dep data
  input=$(mktemp /var/tmp/conveyor.XXXXXXXX) || fail "cannot make outside input"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "export input=${input@Q}"'
    unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB BASH_ENV
    tests "$FXWT" && [ "$(cat "$ST/unkept")" = 1 ] || exit 11
    echo false > "$FXWT/new.test.sh" && git -C "$FXWT" add new.test.sh || exit 12
    # An unverifiable request sorted first must not block the staged test behind it.
    echo stale.test.sh > "$ST/testcache/retry/0-stale" || exit 12
    # The outer runner can hold every slot while this case runs.
    export CONVEYOR_TEST_POOL=1:$STUB/pool
    tc_idle && [ "$(cat "$STUB/seen")" = changed ] || exit 13
    printf "%s\n" '"${script@Q}"' > "$FXWT/new.test.sh" &&
      TC_CMD=$(fullcmdkey "$FXWT" "test.fileCommand: bash" noreport) && tc_check "$FXWT" new.test.sh || exit 14
    [ "$(cat "$ST/unkept")" = 1 ]'
  rm -f "$input"
  [ "$RC" = 0 ] || fail "lost staged retry or foreground count ($RC): $(cat "$T/$CASE/run.out" "$FXWT.test")"
}

# A writer after the traced file exits must not give its pass to the new contents at store or lookup.
t_tclatewrite() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["early.test.sh"] | .test.fileCommand = "bash"'
  fx_wt 'echo edit >> a.txt' early.test.sh 'cat "$input"'
  # Keep cleanup outside the engine so a child exiting cannot remove the input before cardstore.
  local input
  input=$(mktemp /var/tmp/conveyor.XXXXXXXX) || fail "cannot create outside input"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "export input=$(printf %q "$input")"'
    unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB BASH_ENV
    echo first > "$input" || exit 11
    eval "original_$(declare -f cardstore)"
    cardstore() {
      if [ "$(< "$input")" = first ]; then echo second > "$input" || exit 12; fi
      original_cardstore "$@"
    }
    tests "$FXWT" && [ ! -s "$FXWT.deps/.stored" ] &&
      grep -F "$input: the input changed after the test read it" "$FXWT.test" || exit 13
    rm -f "$FXWT.rerun"
    tests "$FXWT" && [ -s "$FXWT.deps/.stored" ] || exit 14
    echo third > "$input"
    ! tc_check "$FXWT" early.test.sh 2>"$STUB/miss" &&
      grep -F "$input: the input changed since the pass was kept" "$STUB/miss"'
  rm -f -- "$input" || fail "cannot remove outside input"
  [ "$RC" = 0 ] || fail "wrong pass or change reason ($RC): $(cat "$T/$CASE/run.out" "$FXWT.test")"
}

# An old manifest outside the candidate window cost a read and discarded a clean merge pass.
t_tcmergewindow() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  fx_wt ':' own.test.sh 't_one() { :; }'
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    tc_check() { return 1; }
    k=$(tc_key own.test.sh) && d=$ST/testcache/v1 && mkdir -p "$d" "$FXWT.deps" || exit 8
    : > "$FXWT.deps/.stored"
    printf "pass\town.test.sh\nmain\tmerged\n" > "$FXWT.rerun"
    echo "F merged" > "$d/$k-0"
    touch -t 200001010000 "$d/$k-0" || exit 9
    for ((i=1; i<=TC_CANDIDATES; i++)); do echo "F own.test.sh" > "$d/$k-$i"; done
    eval "orig_$(declare -f tc_lines)"
    tc_lines() { echo "$1" >> "$STUB/reads"; orig_tc_lines "$@"; }
    sharedtests "$FXWT" merged && [ "$(wc -l < "$STUB/reads")" -eq "$TC_CANDIDATES" ] &&
      grep -qx "off[[:space:]]own.test.sh" "$FXWT.rerun"'
  [ "$RC" = 0 ] || fail "merge read old candidates or lost the pass: $(cat "$T/$CASE/run.out" "$STUB/reads")"
}

# Another run's stale manifest dropped an unchanged pass this card never stored.
t_tcforeignpass() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  fx_wt ':' own.test.sh 't_one() { :; }'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }
    k=$(tc_key own.test.sh) && d=$ST/testcache/v1 && mkdir -p "$d" "$FXWT.deps" || exit 8
    printf "F own.test.sh\n" > "$d/$k-$(printf "1%.0s" {1..64})" || exit 9
    : > "$FXWT.deps/.stored"
    printf "pass\town.test.sh\n" > "$FXWT.rerun"
    manifest=1 sharedtests "$FXWT" && grep -qx "pass[[:space:]]own.test.sh" "$FXWT.rerun"'
  [ "$RC" = 0 ] || fail "foreign manifest dropped the pass ($RC): $(cat "$T/$CASE/run.out")"
}

# A same-card pass could skip a changed input during the slot wait, or go unchecked without a changed row.
# An unchanged retry must also keep a pass whose manifest is gone.
t_tckeepfix() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["hit.test.sh","race.test.sh","gone.test.sh","late.test.sh"] | .test.fileCommand = "bash"'
  # A pass kept on the second run lost its manifest and hid a changed input on the third.
  fx_wt 'echo edit >> a.txt' hit.test.sh 'echo hit >> "$STUB/starts"' late.test.sh 'cat late >> "$STUB/starts"' late initial \
    race.test.sh 'cat dep >> "$STUB/starts"' dep first gone.test.sh 'echo gone >> "$STUB/starts"'
  # Only consecutive runs exercise the saved list and the manifests together.
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB BASH_ENV
    tests "$FXWT" && test -s "$FXWT.deps/.stored" || exit 10
    gone=$(tc_key gone.test.sh) || exit 13
    echo fix >> "$FXWT/a.txt" && git -C "$FXWT" add a.txt || exit 11
    : > "$STUB/starts"
    slot_served() { echo "$value" > "$FXWT/dep"; }
    for value in second third; do
      if [ "$value" = third ]; then
        rm "${ST:?}/testcache/v1/$gone"-* || exit 14
        echo late > "$FXWT/late"
      fi
      tests "$FXWT" && testrec "$FXWT" 0 0 >> "$STUB/records" || exit 12
    done'
  [ "$RC" = 0 ] && [ "$(sort "$STUB/starts" | paste -sd, -)" = late,second,third ] &&
    jq -se 'length == 2 and .[0].ran == ["race.test.sh"] and
      all(.[]; any(.why["hit.test.sh"][]; contains("inputs match a saved pass"))) and
      (.[1].ran | sort) == ["late.test.sh","race.test.sh"]' "$STUB/records" >/dev/null ||
    fail "wrong same-card starts or reuse ($RC): $(cat "$T/$CASE/run.out" "$STUB/starts" "$STUB/records" "$FXWT.test" 2>&1)"
}

# Live Git and machine changes used to invalidate a pass between cards.
t_tcgitconfig() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null || return 0
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["git.test.sh"] | .test.fileCommand = "bash"'
  fx_wt 'echo edit >> a.txt' git.test.sh 'set -e
    for d in "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_RUNTIME_DIR"; do
      [[ $d == "$HOME/"* && -d $d ]]
    done
    [[ $GIT_CONFIG_GLOBAL == "$HOME/.gitconfig" ]]
    git config --global --get gc.auto >> "$STUB/starts"
    test ! -e "$XDG_CACHE_HOME/conveyor/update-check.json"
    test ! -e "$XDG_DATA_HOME/conveyor/foremen"
    common=$(git rev-parse --path-format=absolute --git-common-dir)
    ls "$common/worktrees"
    echo go > "$sync/start"
    read -r result < "$sync/end"
    test "$result" = ok'
  # The tracer ignores /tmp. Put the config files outside it, with two card names for the same checkout.
  local dir
  dir=$(mktemp -d /var/tmp/conveyor.XXXXXXXX) || fail "cannot create Git config folder"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "dir=${dir@Q}"'
    unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB BASH_ENV
    export GIT_CONFIG_GLOBAL=$dir/global XDG_CACHE_HOME=$dir/cache XDG_DATA_HOME=$dir/data sync=$STUB
    mkdir -p "$dir/cache/conveyor" "$dir/data/conveyor" && mkfifo "$sync/start" "$sync/end" || exit 9
    ln -s "$FXWT" "$dir/c7" && ln -s "$FXWT" "$dir/c8" && git config --global test.input one || exit 10
    ( read -r go < "$sync/start" &&
      echo changed > "$dir/cache/conveyor/update-check.json" && echo changed > "$dir/data/conveyor/foremen" &&
      git -C "$FXWT" worktree add -q --detach "$dir/other" && git -C "$FXWT" worktree remove "$dir/other" &&
      echo ok > "$sync/end" || echo failed > "$sync/end" ) & writer=$!
    trap "kill $writer 2>/dev/null || :" EXIT
    tests "$dir/c7" && wait "$writer" && [ ! -e "$dir/c7.gitconfig" ] && [ -s "$dir/c7.deps/.stored" ] || exit 11
    trap - EXIT
    rm "$sync/start" "$sync/end"
    tests "$dir/c8" && grep -q "kept from the run at" "$dir/c8.testlog/cache" || exit 12
    git config --global test.input two && rm -f "$dir/c8.rerun" && tests "$dir/c8"'
  rm -rf -- "$dir"
  [ "$RC" = 0 ] && [ "$(paste -sd, "$STUB/starts")" = 0 ] ||
    fail "a live machine edit invalidated the pass ($RC): $(cat "$T/$CASE/run.out")"
}

# A new card used to start every Spine file. A lookup before the slot wait would skip race.test.sh too.
t_tckeep() {
  local next=$T/$CASE/cards/c8 sha f
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["hit.test.sh","race.test.sh","fail.test.sh","part.test.sh","no.test.sh","bad.test.sh","out.test.sh"]'
  # Report env and args must allow a hit even though the two cards write different report paths.
  tune '.test.report = {runner:"jest", format:"jest-json", env:{FORCE_COLOR:"0"}, args:"--json --outputFile=<file>"}'
  fx_wt 'echo edited > own.test.sh; echo new > new.test.sh' own.test.sh old hit.test.sh hit race.test.sh race \
    fail.test.sh fail part.test.sh part no.test.sh no bad.test.sh bad out.test.sh out dep original
  sha=$(git -C "$FXWT" rev-parse HEAD)
  # Only the tracer is simulated. Each real file start writes the reads for cardstore.
  printf '%s\n' 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/starts"' \
    '[ -z "${CONVEYOR_DEPS_OUT:-}" ] || { echo "F $CONVEYOR_TEST_FILE"
      case $CONVEYOR_TEST_FILE in
        race.test.sh) echo "F dep" ;;
        out.test.sh) echo "m /outside/bad\qescape" ;;
      esac
    } > "$CONVEYOR_DEPS_OUT"' > "$STUB/test-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
    cachedeps() { echo "$STUB/tracer.so"; }
    tests "$FXWT" || exit 1
    while read -r f key; do
      if [ "$f" = bad.test.sh ]; then echo broken >> "$ST/testcache/v1/$key"; fi
    done < "$FXWT.deps/.stored"'
  [ "$RC" = 0 ] || fail "first card failed: $(cat "$T/$CASE/run.out" "$FXWT.test")"
  for f in hit race fail part no bad own new; do
    grep -qF "$f.test.sh"$'\t' "$FXWT.deps/.stored" || fail "missing source pass for $f: $(cat "$T/$CASE/run.out")"
  done
  ! grep -qF out.test.sh "$FXWT.deps/.stored" || fail "invalid path escape earned a pass"
  tune '.test.files["no.test.sh"].noCache = true'
  echo unrelated >> "$R/a.txt" && git -C "$R" commit -qm "unrelated main change" -- a.txt &&
    git -C "$R" worktree add -q --detach "$next" &&
    (cd "$next" && echo edited > own.test.sh && echo new > new.test.sh && git add own.test.sh new.test.sh) || fail "second card"
  printf 'fail\tfail.test.sh\tred\n' > "$next.rerun"
  : > "$STUB/starts"
  # slot_served runs after selection and before dispatch. Give one file a case filter at the same boundary.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
    cachedeps() { echo "$STUB/tracer.so"; }
    next=${FXWT%/*}/c8
    slot_served() { echo changed > "$next/dep"; TEST_CASES=$(printf "part.test.sh\tone"); }
    tests "$next" && testrec "$next" 0 0 > "$STUB/record"'
  [ "$RC" = 0 ] && [ "$(sort "$STUB/starts" | paste -sd,)" = bad.test.sh,fail.test.sh,new.test.sh,no.test.sh,out.test.sh,own.test.sh,part.test.sh,race.test.sh ] &&
    jq -e --arg h "$sha" '.why["hit.test.sh"] == ["kept from the run at " + $h] and
      .why["race.test.sh"] == ["no saved pass matches the current inputs, so the test runs again"]' "$STUB/record" >/dev/null &&
    jq -e --arg h "$sha" '.kept["hit.test.sh"] == ["kept from the run at " + $h]' "$next.passed" >/dev/null ||
    fail "wrong starts or passing commit: $(cat "$T/$CASE/run.out" "$STUB/starts" "$STUB/record" "$next.passed" "$next.test" 2>&1)"
}

tcspinepass() { # <commands after storing one whole pass> [report settings]
  setup '[]'
  tune '.test.cache = "manifest" | .test.cardSpine = ["spine.test.sh"]'
  [ -z "${2:-}" ] || tune "$2"
  fx_wt 'echo edit >> a.txt' spine.test.sh spine
  printf '%s\n' 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/starts"' > "$STUB/test-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'unset LD_PRELOAD CONVEYOR_DEPS_OUT CONVEYOR_DEPS_ROOT CONVEYOR_DEPS_DIR CONVEYOR_DEPS_LIB
    cachedeps() { echo "$STUB/tracer.so"; }
    unset GOFLAGS
    mkdir "$FXWT.deps" "$FXWT.testlog" &&
      echo "-- ok spine.test.sh" > "$FXWT.testlog/files" &&
      echo "F spine.test.sh" > "$FXWT.deps/spine.test.sh" &&
      cardstore "$FXWT" 1 && [ -s "$FXWT.deps/.stored" ] || exit 1
    '"$1"
}

# An all-hit selection must still save its passed units when no command starts.
t_tckeepall() {
  # shellcheck disable=SC2016 # expanded in fx_in
  tcspinepass 'tests "$FXWT"'
  [ "$RC" = 0 ] && [ ! -s "$STUB/starts" ] &&
    jq -e '.units == ["spine.test.sh"] and (.kept["spine.test.sh"] | length == 1)' "$FXWT.passed" >/dev/null ||
    fail "all-hit Spine ran or lost its pass: $(cat "$T/$CASE/run.out" "$FXWT.passed" "$FXWT.test" 2>&1)"
}

# A borrowed pass hid a changed input on the next run with the same staged diff.
t_tcborrowedpass() {
  # Only consecutive dispatches exercise both borrowing and rechecking the saved pass.
  # shellcheck disable=SC2016 # expanded in fx_in
  tcspinepass ': > "$FXWT.deps/.stored"
    tests "$FXWT" && [ ! -s "$STUB/starts" ] && grep -qx "pass[[:space:]]spine.test.sh" "$FXWT.rerun" || exit 10
    echo changed > "$FXWT/spine.test.sh" && tests "$FXWT"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/starts")" = spine.test.sh ] ||
    fail "borrowed pass hid a changed input ($RC): $(cat "$T/$CASE/run.out" "$FXWT.test")"
}

# An inherited change to the runner's report flags must invalidate the stored pass.
t_tckeepreport() {
  # shellcheck disable=SC2016 # expanded in fx_in
  tcspinepass 'export GOFLAGS="-count=1"
    tests "$FXWT"' '.test.report = {runner:"go test", format:"go-text", env:{GOFLAGS:"-v"}}'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/starts")" = spine.test.sh ] ||
    fail "changed report flags kept a stale pass: $(cat "$T/$CASE/run.out" "$FXWT.test")"
}

# Even an exact pass must not suppress the Spine during a doubtful merge or without a working tracer.
t_tckeepuncertain() {
  # shellcheck disable=SC2016 # expanded in fx_in
  tcspinepass 'echo conflict > "$FXWT.whole"
    tests "$FXWT" || exit 2
    rm -f "$FXWT.rerun" "$FXWT.keptat"
    cachedeps() { return 1; }
    tests "$FXWT"'
  [ "$RC" = 0 ] && [ "$(paste -sd, "$STUB/starts")" = spine.test.sh,spine.test.sh ] ||
    fail "a merge in doubt or missing tracer skipped the Spine: $(cat "$T/$CASE/run.out" "$STUB/starts" "$FXWT.test" 2>&1)"
}

# Bug it catches: under the read-manifest tracer, reviewwords()'s bwrap --ro-bind / / left CONVEYOR_DEPS_OUT and
# .status read-only so the sandboxed child failed to emit A <pid> and left B <pid> unmatched ("sandbox did not confirm
# tracing"); identity-binding them writable must also skip recording the changing manifest files as test inputs.
t_tcreviewbox() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null && command -v bwrap >/dev/null || return 0
  setup '[]'
  local realbox out m dir tso
  realbox=$(command -p -v bwrap) || fail "real bwrap not found"
  dir=$(mktemp -d /var/tmp/conveyor.XXXXXXXX) || fail "cannot make outside folder"
  tso=$(mktemp /tmp/conveyor-preload.XXXXXXXX.so) || { env -u LD_PRELOAD -u CONVEYOR_DEPS_OUT -u CONVEYOR_DEPS_ROOT rm -rf -- "$dir"; fail "cannot make tmp preload file"; }
  trap 'env -u LD_PRELOAD -u CONVEYOR_DEPS_OUT -u CONVEYOR_DEPS_ROOT rm -rf -- "$dir" "$tso"' RETURN
  m=$dir/reads
  : > "$m" && : > "$m.status" && : > "$m.calls" || fail "cannot make manifest files"
  # Check that lib.sh's bwrap wrapper binds the tracer's own files writable only for --ro-bind with CONVEYOR_DEPS_OUT.
  out=$(sed "s|^box=.*|box=$(printf '%q' /bin/echo)|" "$T/bin/bwrap" | CONVEYOR_DEPS_OUT=$m LD_PRELOAD='' bash -s -- \
    --ro-bind / / --dev /dev --unshare-pid --proc /proc --bind "$dir" /tmp -- true) \
    || fail "wrapper failed: $out"
  [[ " $out " == *" --bind $m $m --bind $m.status $m.status --bind $m.calls $m.calls "* ]] \
    || fail "bwrap wrapper did not bind tracer files writable on --ro-bind: $out"
  out=$(sed "s|^box=.*|box=$(printf '%q' /bin/echo)|" "$T/bin/bwrap" | CONVEYOR_DEPS_OUT='' LD_PRELOAD='' bash -s -- \
    --ro-bind / / --dev /dev --unshare-pid --proc /proc --bind "$dir" /tmp -- true) \
    || fail "wrapper without CONVEYOR_DEPS_OUT failed: $out"
  [[ $out != *"$m"* ]] || fail "bwrap wrapper bound tracer files without CONVEYOR_DEPS_OUT: $out"
  out=$(sed "s|^box=.*|box=$(printf '%q' /bin/echo)|" "$T/bin/bwrap" | CONVEYOR_DEPS_OUT=$m LD_PRELOAD='' bash -s -- \
    --bind / / --dev /dev --bind "$dir" /tmp -- true) \
    || fail "wrapper on --bind failed: $out"
  [[ $out != *"$m"* ]] || fail "bwrap wrapper bound tracer files on writable --bind: $out"
  # Run everything touching $m (including in-process tc_complete/tc_lines) in a fresh child without LD_PRELOAD so the
  # outer libconveyor_deps.so already initialized in fx_in does not record volatile /var/tmp manifest reads.
  # shellcheck disable=SC2016 # expanded by fx_in and the clean child bash
  fx_in "m=${m@Q} realbox=${realbox@Q} dir=${dir@Q} tso=${tso@Q} wrap=$(printf '%q' "$T/bin/bwrap")"'
    so=$(cachedeps) || exit 10
    env -u LD_PRELOAD -u CONVEYOR_DEPS_OUT -u CONVEYOR_DEPS_ROOT \
      bash -c '\''
        m=$1 realbox=$2 dir=$3 tso=$4 wrap=$5 so=$6 HERE=$7 CODE=$8 R=$9 ST=${10}
        . "$HERE/lib/portable.sh" && . "$HERE/lib/testgit.sh" && . "$HERE/lib/testcache.sh" || exit 10
        # Bug caught: under fileeach() tracing, XDG_CACHE_HOME/LD_PRELOAD lives under /tmp/conveyor-path.* outside $T,
        # so --bind "$dir" /tmp hid libconveyor_deps.so and failed with "sandbox did not confirm tracing".
        cp "$so" "$tso" && cp "$so" "$dir/other.so" && rtso=$(p_realpath "$tso") || exit 10
        out=$(sed "s|^box=.*|box=$(printf "%q" /bin/echo)|" "$wrap" | CONVEYOR_DEPS_OUT=$m LD_PRELOAD="$tso:$dir/other.so" bash -s -- \
          --ro-bind / / --dev /dev --unshare-pid --proc /proc --bind "$dir" /tmp -- true) || exit 16
        [[ " $out " == *" --ro-bind $rtso $rtso "* ]] || { echo "missing /tmp LD_PRELOAD bind: $out"; exit 17; }
        [[ " $out " != *" --ro-bind $dir/other.so $dir/other.so "* ]] || { echo "unexpected non-/tmp LD_PRELOAD bind: $out"; exit 18; }
        rso=$(p_realpath "$so") || exit 10
        sobind=()
        [[ $rso != /tmp/* ]] || sobind=(--ro-bind "$rso" "$rso")
        rm -f "$m" "$m.status" "$m.failed" && : > "$m"
        CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so /bin/true || exit 10
        CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so "$realbox" \
          --ro-bind / / --dev /dev --unshare-pid --proc /proc --bind "$dir" /tmp "${sobind[@]}" --bind "$m" "$m" --bind "$m.status" "$m.status" -- /bin/true || :
        grep -q "^B " "$m" || { cat "$m"; exit 11; }
        tc_complete "$m" || exit 15
        if grep -qE "^f ($(printf "%s" "$m" | sed "s/[.[\*^$()+?{|]/\\\\&/g"))(\\.status)?	" "$m"; then cat "$m"; exit 12; fi
        # Bug caught: lib.sh bwrap wrapper runs [ -e "$tf" ] under LD_PRELOAD, recording reads/.status/.calls as inputs.
        rm -f "$m" "$m.status" "$m.calls" "$m.failed" && : > "$m"
        CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so bash -c "for tf in \"\$1\" \"\$1.status\" \"\$1.calls\"; do [ -e \"\$tf\" ] || :; done" _ "$m" || exit 10
        printf "B 999999\nA 999999\n" >> "$m"
        tc_lines "$m" store >/dev/null || exit 19
        if grep -qE "^[fm] ($(printf "%s" "$m" | sed "s/[.[\*^$()+?{|]/\\\\&/g"))(\\.status|\\.calls)?(	|\$)" "$m"; then cat "$m"; exit 20; fi
        if "$realbox" --ro-bind / / -- /bin/true >/dev/null 2>&1; then
          rm -f "$m" "$m.status" "$m.failed" && : > "$m"
          CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so /bin/true || exit 10
          CONVEYOR_DEPS_ROOT=$R CONVEYOR_DEPS_OUT=$m LD_PRELOAD=$so bwrap \
            --ro-bind / / --dev /dev --unshare-pid --proc /proc --bind "$dir" /tmp -- /bin/true || exit 13
          tc_lines "$m" store >/dev/null || exit 14
        fi
      '\'' _ "$m" "$realbox" "$dir" "$tso" "$wrap" "$so" "$HERE" "${CODE:-$HERE}" "$R" "$ST"'
  [ "$RC" = 0 ] || fail "review sandbox tracer binding failed ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug caught (self-heals he23744080746): t_tcreviewbox() called in-process tc_complete/tc_lines and trap rm -rf while
# the outer libconveyor_deps.so stayed initialized inside fx_in, recording deleted /var/tmp/conveyor.* entries.
# Runs the case through the runner because only a fresh shell started with LD_PRELOAD reproduces deps_init() in fx_in.
t_tcreviewboxouter() {
  [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null && command -v bwrap >/dev/null || return 0
  local so out outer=$T/$CASE/outer
  setup '[]'
  fx_in 'cachedeps'
  [ "$RC" = 0 ] && so=$(cat "$T/$CASE/run.out") && [ -s "$so" ] \
    || fail "could not build tracer: $(cat "$T/$CASE/run.out")"
  mkdir -p "$T/$CASE/slots" "$T/$CASE/tmp" && : > "$outer" || fail "cannot prepare outer trace dir"
  out=$(env -u CONVEYOR_DEPS_LAUNCH -u CONVEYOR_DEPS_BINDS -u CONVEYOR_TEST_SLOT -u CONVEYOR_TEST_ONESLOT \
    TMPDIR=$T/$CASE/tmp LD_PRELOAD=$so CONVEYOR_DEPS_ROOT=$SRC CONVEYOR_DEPS_OUT=$outer \
    CONVEYOR_SHELL_TEST_FILE=$SRC/tests/testcachekeep.test.sh CONVEYOR_SHELL_TEST_CASE=tcreviewbox \
    CONVEYOR_TEST_POOL=1:$T/$CASE/slots \
    bash "$SRC/conveyor.test.sh" tcreviewbox 2>&1) || fail "traced tcreviewbox failed: $out"
  ! grep -qE '^[fmd] /var/tmp/conveyor\.' "$outer" \
    || fail "t_tcreviewbox recorded temporary /var/tmp manifest paths in outer trace: $(grep -E '^[fmd] /var/tmp/conveyor\.' "$outer")"
  ! grep -qE '^[BA] ' "$outer" \
    || fail "t_tcreviewbox leaked sandbox B/A events into outer trace: $(grep -E '^[BA] ' "$outer")"
  fx_in "tc_complete ${outer@Q}"
  [ "$RC" = 0 ] || fail "outer trace from t_tcreviewbox incomplete: $(cat "$T/$CASE/run.out")"
}

# Bug caught (self-heals h1bed6077a540, E3/E4): /var/run is a symlink to /run on Linux, so sockets like
# /var/run/example/socket failed testdeps.file_digest() with "expected a regular file or link".
# Uses a $TMPDIR Unix socket and CONVEYOR_DEPS_BINDS instead of any host /var/run file so the test is hermetic.
t_tcvarrunsocket() {
  local sockdir sock real_sockdir
  sockdir=$(mktemp -d "${TMPDIR:-/tmp}/tcsock.XXXXXX") || fail "cannot create socket dir"
  real_sockdir=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$sockdir") || { rm -rf "$sockdir"; fail "cannot resolve socket dir"; }
  sock=$real_sockdir/s.sock
  local m_cli=$T/$CASE/cli-bad.manifest m_ok=$T/$CASE/cli-ok.manifest out_cli
  mkdir -p "$T/$CASE" || { rm -rf "$sockdir"; fail "cannot create case dir"; }
  PYTHONPATH="$SRC/pylib" python3 - "$sock" "$m_cli" "$m_ok" "$SRC/pylib/testdeps.py" "$SRC" <<'PY' || { rm -rf "$sockdir"; fail "testdeps /var/run socket check failed"; }
import os, runpy, socket, sys, io
import testdeps
sock_str, m_bad, m_ok, script, root = sys.argv[1:6]
sock_path = os.fsencode(sock_str)
s = socket.socket(socket.AF_UNIX)
try:
    s.bind(sock_str)
    st = os.lstat(sock_path)
    p = b"/var/run/example/socket"
    assert testdeps.version(b"f", p, st) == str(st.st_mode).encode(), "expected mode-only version for /var/run/"
    testdeps.file_digest(p, st.st_mode)
    # /var/run itself (without trailing slash), /var/runx/..., and sockets outside /sys/, /run/, /var/run/ stay non-runtime.
    for non_rt in (b"/var/run", b"/var/runx/socket", sock_path):
        assert testdeps.version(b"f", non_rt, st) != str(st.st_mode).encode(), f"expected full version for {non_rt!r}"
        try:
            testdeps.file_digest(non_rt, st.st_mode)
            raise AssertionError(f"socket outside runtime prefixes should fail: {non_rt!r}")
        except ValueError as exc:
            assert "expected a regular file or link" in str(exc), (non_rt, exc)
    sec, ns = divmod(st.st_ctime_ns, 1_000_000_000)
    full_ver = f"{st.st_mode}:{st.st_dev}:{st.st_ino}:{st.st_size}:{sec}:{ns}"
    with open(m_bad, "w", encoding="utf-8") as fh:
        fh.write(f"f {sock_str}\t{full_ver}\n")
    with open(m_ok, "w", encoding="utf-8") as fh:
        fh.write(f"f /var/run/example/socket\t{st.st_mode}\n")
    # Exercise testdeps.py __main__ store path hermetically for /var/run/example/socket without reading host /var/run.
    orig_lstat = os.lstat
    def fake_lstat(path, *a, **kw):
        if path == p:
            return st
        if isinstance(path, (bytes, str)) and os.fsencode(path).startswith(b"/var/run"):
            raise AssertionError(f"unexpected host /var/run lstat: {path!r}")
        return orig_lstat(path, *a, **kw)
    buf = io.BytesIO()
    orig_stdout, orig_argv = sys.stdout, sys.argv
    class _BufOut:
        def __init__(self, b): self.buffer = b
    try:
        os.lstat = fake_lstat
        sys.stdout = _BufOut(buf)
        sys.argv = [script, m_ok, "store", "", root, "", ""]
        runpy.run_path(script, run_name="__main__")
    finally:
        os.lstat = orig_lstat
        sys.stdout, sys.argv = orig_stdout, orig_argv
    out_line = buf.getvalue().decode("utf-8").strip()
    assert out_line.startswith("f /var/run/example/socket\t") and len(out_line.split("\t")[1]) == 64, out_line
finally:
    s.close()
PY
  # Exercise the real testdeps.py CLI store rejection path against the $TMPDIR Unix socket.
  if out_cli=$(PYTHONPATH="$SRC/pylib" python3 "$SRC/pylib/testdeps.py" "$m_cli" store "" "$SRC" "" "" 2>&1); then
    rm -rf "$sockdir"
    fail "testdeps.py store accepted socket outside runtime prefixes: $out_cli"
  fi
  [[ $out_cli == *"expected a regular file or link"* ]] || { rm -rf "$sockdir"; fail "unexpected testdeps.py store error: $out_cli"; }
  if [[ $OSTYPE == linux* ]] && command -v gcc >/dev/null; then
    local so m_in=$T/$CASE/varrun-in.manifest m_exact=$T/$CASE/varrun-exact.manifest m_pref=$T/$CASE/varrun-pref.manifest
    local py_sock
    py_sock='import os, socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); os.lstat(sys.argv[1]); s.close()'
    setup '[]'
    fx_in 'cachedeps'
    [ "$RC" = 0 ] && so=$(cat "$T/$CASE/run.out") && [ -s "$so" ] || { rm -rf "$sockdir"; fail "could not build tracer"; }
    rm -f "$sock" && : > "$m_in" && : > "$m_exact" && : > "$m_pref"
    env -u LD_PRELOAD -u CONVEYOR_DEPS_LAUNCH -u CONVEYOR_DEPS_BINDS \
      CONVEYOR_DEPS_ROOT=$SRC CONVEYOR_DEPS_OUT=$m_in CONVEYOR_DEPS_BINDS="$real_sockdir"$'\t'"/var/run"$'\n' \
      LD_PRELOAD=$so python3 -c "$py_sock" "$sock" || { rm -rf "$sockdir"; fail "lstat under /var/run/ bind failed"; }
    grep -qE '^f /var/run/s\.sock	[0-9]+$' "$m_in" || { rm -rf "$sockdir"; fail "tracer did not emit mode-only for /var/run/ socket: $(cat "$m_in")"; }
    rm -f "$sock"
    env -u LD_PRELOAD -u CONVEYOR_DEPS_LAUNCH -u CONVEYOR_DEPS_BINDS \
      CONVEYOR_DEPS_ROOT=$SRC CONVEYOR_DEPS_OUT=$m_exact CONVEYOR_DEPS_BINDS="$sock"$'\t'"/var/run"$'\n' \
      LD_PRELOAD=$so python3 -c "$py_sock" "$sock" || { rm -rf "$sockdir"; fail "lstat under /var/run bind failed"; }
    grep -qE '^f /var/run	[0-9]+:[0-9]+:' "$m_exact" || { rm -rf "$sockdir"; fail "tracer treated /var/run without trailing slash as runtime: $(cat "$m_exact")"; }
    rm -f "$sock"
    env -u LD_PRELOAD -u CONVEYOR_DEPS_LAUNCH -u CONVEYOR_DEPS_BINDS \
      CONVEYOR_DEPS_ROOT=$SRC CONVEYOR_DEPS_OUT=$m_pref CONVEYOR_DEPS_BINDS="$real_sockdir"$'\t'"/var/runx"$'\n' \
      LD_PRELOAD=$so python3 -c "$py_sock" "$sock" || { rm -rf "$sockdir"; fail "lstat under /var/runx/ bind failed"; }
    grep -qE '^f /var/runx/s\.sock	[0-9]+:[0-9]+:' "$m_pref" || { rm -rf "$sockdir"; fail "tracer treated /var/runx/ as runtime: $(cat "$m_pref")"; }
  fi
  rm -rf "$sockdir"
}

# Bug caught: cardkeep()/sharedtests() batched verification via daemon.py lost card provenance, skipped LRU touch,
# aborted remaining tests on a miss, or disagreed with tc_check() on symlink/exec-bit/untracked-dir/outside inputs.
t_tcbatchkeep() {
  setup '[]'; tune '.test.cache = "manifest" | .test.fileCommand = "bash" | .tests.patterns = ["*.test.sh"]'; mkdir -p "$R/sub" "$R/empty"
  fx_wt ':' hit.test.sh true sym.test.sh true exe.test.sh true dir.test.sh true ext.test.sh true bad.test.sh true dep one bin hi sub/a x empty/.keep x
  local sha; sha=$(git -C "$FXWT" rev-parse HEAD)
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "sha=${sha@Q}"'
    cachedeps() { echo "$STUB/tracer.so"; }; ln -s dep "$FXWT/lnk"; rm "$FXWT/empty/.keep"
    ext=$(mktemp -d /var/tmp/conveyor.XXXXXXXX); trap "rm -rf -- \"$ext\" \"$FXWT.gitconfig\"" EXIT; echo o1 > "$ext/in"
    ( testgit "$FXWT.gitconfig" ) || exit 9
    ver() { PYTHONPATH="$CODE/pylib" python3 -c "import os,sys,testdeps;p=os.fsencode(sys.argv[1]);print(testdeps.version(b\"f\",p,os.lstat(p)).decode())" "$1"; }
    vext=$(ver "$ext/in"); vgit=$(ver "$FXWT.gitconfig")
    packget test.fileCommand fc && cmd=$(filecmd "$fc" files) && TC_CMD=$(fullcmdkey "$FXWT" "test.fileCommand: $fc") && TC_SOURCE=$sha || exit 10
    for spec in "hit.test.sh:F dep" "sym.test.sh:F lnk" "exe.test.sh:F bin" "ext.test.sh:f $ext/in	$vext" "bad.test.sh:F dep"; do
      printf "%s\n" "${spec#*:}" > "$STUB/m" && tc_store "$FXWT" "${spec%%:*}" "$STUB/m" 0 || exit 11
      [ "${spec%%:*}" != hit.test.sh ] || hit_m=$TC_STORED
    done
    # Empty dir + g gitconfig (stored via worktree .gitconfig) verify trailing-tab and empty-dir digest parity.
    printf "D sub\nD empty\nf %s.gitconfig\t%s\n" "$FXWT" "$vgit" > "$STUB/m" && tc_store "$FXWT" dir.test.sh "$STUB/m" 0 || exit 11
    rm -f "$FXWT.gitconfig"
    touch -t 200001010000 "$ST/testcache/v1/$hit_m" || exit 12
    printf "F dep\n" > "$ST/testcache/v1/${hit_m%-*}-$(printf "9%.0s" {1..64})"
    echo changed > "$FXWT/bad.test.sh"
    TEST_FILES=$(printf "%s\n" hit.test.sh sym.test.sh exe.test.sh dir.test.sh ext.test.sh bad.test.sh)
    TEST_FAST="" TEST_CASES="" TEST_STORED="" cw=""
    cardkeep "$FXWT" "" || exit 13
    [ "$(awk -F"\t" "\$1 == \"pass\" {print \$2}" "$FXWT.rerun" | sort)" = $'\''dir.test.sh\nexe.test.sh\next.test.sh\nhit.test.sh\nsym.test.sh'\'' ] || exit 14
    grep -qxF "hit.test.sh	$hit_m" <<<"$TEST_STORED" && grep -qF "TESTRUN why	hit.test.sh	kept from the run at $sha" <<<"$cw" &&
      grep -qF "TESTRUN why	bad.test.sh	no saved pass matches" <<<"$cw" || exit 15
    [ "$(p_mtimes "$ST/testcache/v1/$hit_m" | cut -d" " -f1)" -gt 1000000000 ] || exit 16
    PYTHONPATH="$CODE" python3 -S - "$ST/testcache/v1" "$FXWT" "$TC_CANDIDATES" "$STUB/tracer.so" "$TC_SCHEMA" "$TC_CMD" <<'\''PY'\'' || exit 17
import json, sys
from pylib import daemon
from pylib.tests.rpchelp import rpc
cache_dir, wt, lim, parser, schema, cmd = sys.argv[1:7]
daemon.start()
body = json.dumps({"schema": schema, "cmd": cmd, "tests": ["hit.test.sh", "bad.test.sh"]}).encode()
rc, out, err = rpc(daemon, (b"M", b"testdeps"), (b"F", cache_dir.encode()), (b"A", b"batch-check"),
    (b"A", wt.encode()), (b"A", b"card"), (b"A", lim.encode()), (b"A", parser.encode()), (b"A", b""), (b"D", b""), (b"I", body), (b"E", b""))
assert rc == 0 and out.startswith("hit.test.sh\t") and "bad.test.sh" not in out and "digest differs" in err, (rc, out, err)
rc2, _, _ = rpc(daemon, (b"M", b"testdeps"), (b"F", cache_dir.encode()), (b"A", b"batch-check"),
    (b"A", b"relative"), (b"A", b"card"), (b"A", lim.encode()), (b"A", parser.encode()), (b"A", b""), (b"D", b""), (b"I", body), (b"E", b""))
assert rc2 == 2, rc2
PY
    rm "$FXWT/lnk" && ln -s bin "$FXWT/lnk" && chmod +x "$FXWT/bin" && touch "$FXWT/sub/u" && echo o2 > "$ext/in"
    printf "pass\thit.test.sh\npass\tsym.test.sh\npass\texe.test.sh\npass\tdir.test.sh\npass\text.test.sh\nchanged\t1\n" > "$FXWT.rerun"
    manifest=1 sharedtests "$FXWT" >/dev/null || exit 18
    [ "$(awk -F"\t" "\$1 == \"off\" {print \$2}" "$FXWT.rerun")" = hit.test.sh ] || exit 19
    for f in sym.test.sh exe.test.sh dir.test.sh ext.test.sh; do ! tc_check "$FXWT" "$f" 2>/dev/null || exit 20; done
    tc_check "$FXWT" hit.test.sh card >/dev/null || exit 21'
  [ "$RC" = 0 ] || fail "batched cardkeep/sharedtests/daemon check failed ($RC): $(cat "$T/$CASE/run.out")"
}
