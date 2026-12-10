#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of one self-heals batch of area:engine, each by a direct call of the code that had the fault: the
# read-only screen of an Antigravity session's commands (readcmd(), agy/guard.mjs) and the source of the read-manifest
# tracer (cachedeps(), lib/testcache.sh, through its caller in the Test step, cardtrace()). The patch reader's case of
# the same batch is t_opencodepatchodd (opencode.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Bug it catches: the read-only guard approved git status (and a git diff of the work tree), which refresh a stale
# index and write it back; a test action's worktree is made read-only after its checkout, so its index is stale, and
# the index of a linked worktree is outside the folder made read-only. Each git command below that the guard approves
# runs on a stale index (a.txt's times changed, its content not) and must leave the index as it was; git status and a
# git diff of the work tree must be refused, and git diff --cached approved, so the check is not empty.
t_h39agyindex() {
  local w=$T/$CASE/wt c out before ok=0 rows ans i want
  command -v node >/dev/null || fail "node is needed to run the guard hook as agy would"
  git init -q "$w" && echo two > "$w/a.txt" && git -C "$w" add a.txt \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm a || fail "the worktree fixture was not made"
  mapfile -t rows <<EOF
git status --short	deny
git diff	deny
git diff --stat	deny
git diff HEAD -- a.txt	deny
git diff --cached --stat	run
git diff HEAD~0 HEAD	run
git diff HEAD~0..HEAD	run
git show HEAD:a.txt	run
git log --oneline -n 1	run
git grep -n two	run
EOF
  out=$(printf '%s\n' "${rows[@]%%$'\t'*}" | agyruns) || fail "decide() of guard.mjs could not be run: $out"
  mapfile -t ans <<<"$out"
  for i in "${!rows[@]}"; do
    c=${rows[i]%%$'\t'*} want=${rows[i]##*$'\t'} out=${ans[i]-}
    if [ "$want" = deny ]; then
      [[ $out == '{"decision":"deny"'* ]] || fail "guard --readonly $w, given run_command $c: not refused: $out"
      continue
    fi
    [ "$out" != '{"decision":"auto_approve"}' ] || {
      touch -t 200101010000 "$w/a.txt" && before=$(cksum < "$w/.git/index") || fail "the index of $w could not be made stale"
      (cd "$w" && eval "$c") > /dev/null 2>&1
      [ "$(cksum < "$w/.git/index")" = "$before" ] || fail "guard --readonly $w approved run_command $c, which wrote the stale index"
      ok=$((ok + 1))
    }
  done
  [ "$ok" = 6 ] || fail "guard --readonly $w approved $ok of the 6 git commands that write no index, not all"
}

# Bug it catches: cachedeps() read the tracer's source next to the engine file the shell loaded, not from the card's
# copy of the engine ($CODE), so a later landing that moved the loaded engine's source left the card's tests with no
# tracer. The card's copy holds a source of its own here, and its library is in the cache already. cardtrace(), which
# the Test step (tests(), lib/testrun.sh) calls to give its run the tracer, must print that library (its name holds the
# start of that source's sha256) and make the worktree's empty manifest folder, with no build (the gcc first on PATH
# fails, so a read of the loaded engine's source, whose library is not in the cache, prints nothing).
t_h39tracersrc() {
  setup '[]'
  tune '.test.cache = "manifest" | .test.fileCommand = "true"'
  mkdir -p "$T/$CASE/code/tools" "$T/$CASE/bin" "$T/$CASE/wt" && echo 'int card_copy;' > "$T/$CASE/code/tools/libconveyor_deps.c" \
    && printf '#!/bin/sh\nexit 1\n' > "$T/$CASE/bin/gcc" && chmod +x "$T/$CASE/bin/gcc" || fail "the card's copy was not made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'p_darwin() { return 1; }; c='"${T@Q}/${CASE@Q}"'; CODE=$c/code XDG_CACHE_HOME=$c/cache PATH=$c/bin:$PATH
    sha=$(p_sha256 < "$CODE/tools/libconveyor_deps.c") && so=$XDG_CACHE_HOME/conveyor/libconveyor_deps-$(uname -m)-${sha:0:16}.so \
      && mkdir -p "${so%/*}" && echo built > "$so" || exit 8
    echo "want $so"; echo "got $(cardtrace "$c/wt")"; [ -d "$c/wt.deps" ] && echo "deps made"'
  local want; want=$(sed -n 's/^want //p' "$T/$CASE/run.out")
  [ -n "$want" ] && grep -qxF "got $want" "$T/$CASE/run.out" && grep -qxF "deps made" "$T/$CASE/run.out" \
    || fail "cardtrace $T/$CASE/wt did not give the Test step the library of the source in the card's copy (\$CODE): $(cat "$T/$CASE/run.out")"
}
