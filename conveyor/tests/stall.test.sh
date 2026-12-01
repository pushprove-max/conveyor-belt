#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a build, fix or review that stops making progress (watch()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A stalled build or review held its slot until its hard timeout (an hour for a build), though health saw it stuck
# after `stuck` seconds. A step with no output, no file change and no commit for `stuck` seconds is ended and runs once
# more; its line counts the stall (stalls) and keeps the stalled try (firstTry); while the run after it goes on, health
# lists the card stuck with what the engine did, and the Board's card shows the count, the running step's stall too
# (it has no line yet). A review that wrote its verdict and then stalled is ended and run again like any other: it did
# not end by itself, and blocking the card on it gave the stall no second run.
t_stall() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.stuck = 2'; echo "$GO" > "$STUB/review.2"
  # The first build says nothing and changes nothing; the one after it talks until $STUB/go.
  cat > "$STUB/build" <<'EOF'
if [ "$(wc -l < "$STUB/sessions")" = 1 ]; then sleep 60; fi # sleep: a build that says and changes nothing, ended by the engine
for i in $(seq 600); do [ -e "$STUB/go" ] && break; echo '{"type":"system"}'; sleep 0.1; done
echo two >> a.txt
EOF
  echo '[ "$(wc -l < "$STUB/reviews")" != 1 ] || { printf "USER-VISIBLE: no\nVERDICT: GO\n" > "$out"; sleep 60; }' > "$STUB/review-cmd" # sleep: a review that hangs after it wrote its verdict, ended by the engine
  s=$SECONDS; loop run > "$STUB/log" 2>&1 & run=$!
  # A poll of the running loop: what health lists while the retried build still runs is only there during the run.
  # Health is asked only once that build's live record says it was stalled (watch()), which health reads: each
  # `loop health` is a whole engine start, and asking it every 0.2 s from the run's start cost about a fifth of this
  # case's CPU.
  for i in $(seq 150); do
    grep -qs '"stalled"' "$T/$CASE"/cards/*.live && h=$(loop health 2>/dev/null | jq -c '.stuck') && [[ $h == *'"did":"ended and retried"'* ]] && break; sleep 0.2
  done
  b=$(loop snapshot --fresh 2>/dev/null | jq -c '[.belt[] | [.step, .stalls]]')
  : > "$STUB/go"; wait $run || fail "run exited non-zero: $(cat "$STUB/log")"
  c=$(st 'select(.step == "picked") | .card')
  [ "$(jq -c '[.[] | [.card, .step, .did]]' <<<"$h")" = "[[\"$c\",\"build\",\"ended and retried\"]]" ] \
    && jq -e '.[0].since | fromdate > 0' <<<"$h" >/dev/null || fail "health did not list the retried build as stuck, with what the engine did: $h"
  [ "$b" = '[["build",1]]' ] || fail "the snapshot does not count the stall of the build that runs again, before its line is written: $b"
  lim=$(loadlimit 45)
  [ $((SECONDS - s)) -lt "$lim" ] || fail "the stalled steps were not ended after stuck seconds: the run took $((SECONDS - s)) s (limit $lim s: 45 s times the load factor $CASE_LOAD)"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [ "$(wc -l < "$STUB/reviews")" = 2 ] || fail "the build and the review did not each run once more: $(wc -l < "$STUB/sessions") sessions, $(wc -l < "$STUB/reviews") reviews"
  [ "$(st 'select(.step == "build") | [.stalls, (.firstTry.reason | test("^stalled at build: no progress since 20[0-9-]+T"))] | tostring')" = '[1,true]' ] \
    || fail "the build line does not count its stall and keep the stalled try: $(st 'select(.step == "build")')"
  [ "$(st 'select(.step == "review") | [.result, .stalls, (.firstTry.reason | test("^stalled at review: no progress since 20[0-9-]+T[0-9:]+Z; its events are kept in .*\\.review\\.events$"))] | tostring')" = '["GO",1,true]' ] \
    || fail "the review line does not count its stall and keep the stalled try: $(st 'select(.step == "review")')"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land after its steps ran once more: $(st '"\(.step) \(.reason)"')"
  [ "$(loop snapshot --fresh | jq -c '[.landed[] | .stalls]')" = '[2]' ] || fail "the snapshot does not carry the card's stalls: $(loop snapshot --fresh | jq -c '.landed')"
}

# A second stall at the same step blocks the card, with the reason and its kept work. The clock runs from the last
# progress itself: a file changed while the session still talked is not found `stuck` seconds later and taken for
# progress made then, which gave each try a second wait (the card blocked after four times `stuck`, not two).
# Output with no newline is no new output line: a session printing a spinner moved its output's size every second, which
# reset the clock, and it was never ended.
t_stalltwice() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.stuck = 3'
  printf '%s\n' 'echo "{\"type\":\"assistant\",\"session_id\":\"0aa1-b2\",\"try\":$(wc -l < "$STUB/sessions")}"; echo kept >> a.txt; for i in $(seq 120); do printf x; sleep 0.5; done' > "$STUB/build" # sleep: the pause between two bytes of a spinner, ended by the engine
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  c=$(st 'select(.step == "picked") | .card')
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [ ! -e "$STUB/reviews" ] || fail "the build did not run twice, then stop: $(wc -l < "$STUB/sessions") sessions"
  st 'select(.step == "blocked") | .reason' | grep -qE '^build: stalled twice at build: no progress since 20[0-9-]+T[0-9:]+Z$' \
    || fail "the blocked reason: $(st 'select(.step == "blocked") | .reason')"
  # The two tries of 3 s and their ends in 11 s, times the load factor: a try that was never ended runs its 60 s.
  [ "$(jq -s --argjson lim "$(loadlimit 11)" '(map(select(.step == "start" and .of == "build"))[0].time | fromdate) as $b
      | (map(select(.step == "blocked"))[0].time | fromdate) - $b < $lim' "$ST/cards.jsonl")" = true ] \
    || fail "a try was not ended stuck seconds after its last progress (limit $(loadlimit 11) s: 11 s times the load factor $CASE_LOAD), a file changed while it talked: $(st 'select(.step == "start" or .step == "blocked") | "\(.step) \(.time) \(.reason)"' | tr '\n' ,)"
  [ "$(st 'select(.step == "blocked") | [.stalls, .kept, .spent.step] | tostring')" = "[2,\"kept/$c\",\"build\"]" ] \
    || fail "the blocked line does not count both stalls or name the kept work: $(st 'select(.step == "blocked")')"
  grep -qx '+kept' "$ST/kept/$c/$c.patch" || fail "the stalled build's work was not kept: $(cat "$ST/kept/$c/$c.patch" 2>/dev/null)"
  # E9. Bug it catches: the first try, stalled with no usage, left its output as <card>.out.first (outfirst()), but the
  # block moved only the last try's output to the kept evidence, so the first try's was removed with the worktree.
  grep -qF '"try":1' "$ST/kept/$c/$c.out.first" 2>/dev/null && grep -qF '"try":2' "$ST/kept/$c/$c.out" \
    || fail "the blocked card did not keep the output of each stalled try: $(ls "$ST/kept/$c" 2>&1)"
  # Issue 1309. Bug it catches: the stalled build ran again from nothing, its whole brief once more, and its block was in
  # the class "session failed", as any failed session's. The stalled Claude session is resumed once by its session id
  # (claude --resume, told the resume brief), and the block of the second stall is in the class stall, with resumed 1.
  ! sed -n 1p "$STUB/sessions" | grep -q -- --resume && sed -n 2p "$STUB/sessions" | grep -q -- '--resume 0aa1-b2 ' \
    || fail "the stalled build was not resumed once by its session id: $(cat "$STUB/sessions")"
  grep -q '^Your session was cut off' "$STUB/brief" || fail "the resumed session was not told first that it was cut off (the resume brief): $(head -c 300 "$STUB/brief")"
  [ "$(st 'select(.step == "blocked") | [.class, .resumed] | tostring')" = '["stall",1]' ] \
    && [ "$(loop snapshot --fresh 2>/dev/null | jq -r '.metrics.cards[] | select(.issue == 7) | .metrics.blockClass')" = stall ] \
    || fail "the twice-stalled build's block is not in the class stall with one resume: $(st '"\(.step) \(.class) \(.resumed) \(.reason)"' | tr '\n' ,)"
}

# Output, a changed file and a new commit each reset the clock: a session that keeps doing one of them is never ended,
# however long the others stay still. Each case runs a stub that does one of them alone for at least twice `stuck` (3 s): 6 s,
# or 8 s for t_stallprogressrare, under
# the engine's watch() (stallwatched(), below), and checks that watch() returns the stub's own exit and writes no
# <worktree>.stalled: a reset that is missed ends the stub at about 3 s with that file. Output that comes less often
# than the live record is read still counts (it is read before the clock is, or a line 2 s after the last was missed at
# 3 s), and so does a file git ignores, and a write that keeps an old modification time (`cp -p`), which only the
# change time shows.
t_stallprogress() {
  progressing <<'EOF'
for i in $(seq 12); do sleep 0.5; echo '{"type":"system"}'; done # sleep: the pause between two output lines
EOF
}
t_stallprogressrare() {
  progressing <<'EOF'
for i in $(seq 4); do sleep 2; echo '{"type":"system"}'; done # sleep: output that comes less often than the live record is read
EOF
}
t_stallprogressfile() {
  progressing <<'EOF'
for i in $(seq 12); do echo "$i" > a.txt; sleep 0.5; done # sleep: the pause between two changes of a tracked file
EOF
}
t_stallprogressignored() {
  progressing <<'EOF'
echo ignored.txt >> "$(git rev-parse --git-path info/exclude)"
for i in $(seq 12); do echo "$i" > ignored.txt; sleep 0.5; done # sleep: the pause between two changes of an ignored file
EOF
}
t_stallprogressmtime() {
  progressing <<'EOF'
d=$(mktemp -d); echo old > "$d/old.1"; echo older > "$d/old.2"; touch -d 2020-01-01 "$d/old.1" "$d/old.2"
for i in $(seq 12); do cp -p "$d/old.$((i % 2 + 1))" a.txt; sleep 0.5; done; rm -rf "$d" # sleep: the pause between two writes that keep an old modification time
EOF
}
t_stallprogresscommit() {
  progressing <<'EOF'
for i in $(seq 12); do git commit -q --allow-empty -m "step $i"; sleep 0.5; done # sleep: the pause between two commits
EOF
}
progressing() { # stdin: the shell of the build's one kind of progress, at least twice `stuck` long
  stallwatched build 3 'exit 7'
  [ "$RC" = 7 ] && [ ! -e "$W.stalled" ] || fail "a session making progress was ended: watch() returned $RC after $TOOK s, stalled: $(cat "$W.stalled" 2>/dev/null)"
}
# Runs stdin's shell, then <last shell>, in a fresh worktree (its git folder outside it, as a card's is) under the
# engine's watch() as step <step>, with STUCK=<stuck> and a live record every 0.2 s (setup's live), its output beside the
# worktree. Sets W (the worktree), RC (watch()'s exit) and TOOK (its seconds).
stallwatched() { # <step> <stuck> <last shell>
  local p s; p=$(cat); W=$T/$CASE/wt
  git init -q -b main --separate-git-dir "$T/$CASE/git" "$W" && echo one > "$W/a.txt" && git -C "$W" add a.txt \
    && git -C "$W" commit -qm a || fail "the case's worktree could not be made"
  printf '%s\n' "$p" "$3" > "$T/$CASE/step.sh"
  s=$SECONDS
  ( eval "$(sed -n '/^rollout() {/,/^}/p; /^holds() {/,/^}/p; /^watch() {/,/^}/p' "$SRC/lib/session.sh")"
    # shellcheck disable=SC2034 # LIVE, STUCK and SESSION_STUCK are read by watch(), defined by the eval
    LIVE=0.2 STUCK=$2 SESSION_STUCK=600; (cd "$W" && exec bash "$T/$CASE/step.sh") > "$W.out" 2>&1 < /dev/null &
    watch $! "$W.out" "$W.live" "$1" ); RC=$?; TOOK=$((SECONDS - s))
}
# Issue 1319: a step that ended before watch() started its timer. Bash 5.1 and 5.2 take a job that ended off their
# job table when the next job starts, and their `wait -n` of such a pid writes "<pid>: no such job" to the caller's
# stderr (into the verdict a main-red proof reads) and waits out the timer (LIVE); `wait <pid>` still gives its kept
# status. Bash 5.3 finds the pid itself, so the case puts a `wait` in front of the builtin that does as 5.1 and 5.2 do
# for a `wait -n` of a pid that has ended: a direct check on a 5.3 host cannot show that bash's behaviour otherwise.
# Bug it catches: that line, the wait of LIVE, or the step's exit (7) lost.
t_stallreaped() {
  local out W=$T/$CASE/wt
  mkdir -p "$W"; : > "$W.out"
  out=$( ( eval "$(sed -n '/^rollout() {/,/^}/p; /^holds() {/,/^}/p; /^watch() {/,/^}/p' "$SRC/lib/session.sh")"
    wait() { # bash 5.2's `wait -n [-p <name>] <pid>...`: a pid that has ended is no job; else the builtin
      [ "$1" = -n ] || { builtin wait "$@"; return; }
      local a=(-n) x; shift; [ "$1" != -p ] || { a+=(-p "$2"); shift 2; }
      for x; do if kill -0 "$x" 2>/dev/null; then a+=("$x"); else echo "wait: $x: no such job" >&2; fi; done
      builtin wait "${a[@]}"
    }
    # shellcheck disable=SC2034 # LIVE and STUCK are read by watch(), defined by the eval
    LIVE=5 STUCK=600; (exit 7) & p=$!
    while kill -0 "$p" 2>/dev/null; do command sleep 0.05; done # sleep: until this shell has reaped the step
    s=$SECONDS; watch "$p" "$W.out" "$W.live" build; echo "rc $? took $((SECONDS - s))" ) 2>&1 )
  # fixed limit: under the 5 s LIVE timer, which a watch() that missed the step's end waits out; no scaled limit fits under it
  [[ $out =~ ^rc\ 7\ took\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[1]}" -lt 4 ] \
    || fail "watch() of a step that ended with 7 before its timer began, under bash 5.2's wait -n, did not return 7 at once with nothing on stderr: $out"
}
# #1444 (R295). Bug it catches: a build that started a test in the background under timeout (in a process group of
# its own, as the brief tells builders to) and then ended left that test running in the worktree: watch() ends only
# the session's process, and block() then took the worktree away under the test. The build session alone, as card()
# calls it, with the mark (CONVEYOR_CARDRUN) a card's process gives what it starts.
t_stallleft() {
  local bg
  setup '[]'; fx_wt : b.txt one
  echo 'timeout '"$(loadlimit 60)"' sleep 31 > /dev/null 2>&1 & echo $! > "$STUB/bg"; echo two >> a.txt' > "$STUB/build" # sleep: a test the build leaves running
  CONVEYOR_CARDRUN=c7 fx_in 'cd "$R" && session "$FXWT" "Build the issue."; echo "rc=$?"'
  bg=$(cat "$STUB/bg" 2>/dev/null)
  [ -n "$bg" ] && grep -qx 'rc=0' "$T/$CASE/run.out" || fail "the build that starts a background test did not run and end well: $(cat "$T/$CASE/run.out")"
  wait_until "! ps -o stat= -p $bg | grep -qv Z" "ps -o pid=,stat=,args= -p $bg" \
    || { kill "$bg" 2>/dev/null; fail "the test the build left running in its worktree under timeout outlived the session"; }
}
# #1618. Bug it catches: leftin() (lib/run.sh), which the end of each try of a session that session.sh runs calls,
# found the processes it runs under with one ps a level, some 20 under a card's test step: about 0.6 s of each such
# try in every case that runs a card.
# It reads them from one ps, and still names only what the card left running: here a process with the card's mark in
# its worktree, and not the shell that runs the shell it is called from, which has the mark and sits there too.
t_leftinoneps() {
  # shellcheck disable=SC2034 # FXWT is read by fx_in, a fix card's worktree; this case has none
  local FXWT=$T/$CASE/none left out
  setup '[]'; mkdir -p "$T/$CASE/cards/c7"
  # A ps that notes each call, then runs the real one.
  printf '#!/usr/bin/env bash\necho "$*" >> "%s/ps-calls"\nexec %q "$@"\n' "$STUB" "$(command -v ps)" > "$STUB/ps"; chmod +x "$STUB/ps"
  # The shell leftin runs in, out of the worktree (what it starts is in no card's folder), under a parent shell in the
  # worktree that waits for it (the `true` after it).
  printf '%s\n' 'bash -c "cd / && leftin c7"; true' > "$STUB/caller"
  ( cd "$T/$CASE/cards/c7" && CONVEYOR_CARDRUN=c7 exec sleep 600 ) & left=$! # sleep: a process the card left running in its worktree
  fx_in 'cd "$CARDS/c7" || exit 3; export CARDS CONVEYOR_CARDRUN=c7; export -f leftin p_cwds p_env p_darwin; bash "$STUB/caller"'
  out=$(cat "$T/$CASE/run.out"); kill "$left" 2>/dev/null; wait "$left" 2>/dev/null
  [ "$RC" = 0 ] && [ "$out" = "$left" ] \
    || fail "leftin c7, called under a shell with c7's mark in its worktree, did not name only the process c7 left there ($left), exit $RC: $out"
  [ "$(grep -c ppid "$STUB/ps-calls" 2>/dev/null)" = 1 ] \
    || fail "leftin c7, called under a shell with c7's mark in its worktree, did not run ps once for the processes it runs under: $(cat "$STUB/ps-calls" 2>&1)"
}
# R287. Bug it catches: a build that stalled with no price to read and ran again kept the second try's output (each
# try writes <card>.out anew), though its line is unpriced by the first try (BOTHTRIES): the output of the try with no
# usage was lost. The build session alone, as card() calls it, then its line as record() writes it.
t_stallkeepfirst() {
  setup '[]'; tune '.tunables.stuck = 2'; fx_wt : b.txt one
  # The first try prints a line with no usage and then nothing; the second ends with the stub's usage.
  echo 'if [ "$(wc -l < "$STUB/sessions")" = 1 ]; then echo "{\"type\":\"system\",\"note\":\"the first try\"}"; sleep 60; fi; echo two >> a.txt' > "$STUB/build" # sleep: a build that stalls, ended by the engine
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'f=$(session "$FXWT" "Build the issue.") && record c7 7 build ok "$f" && echo recorded'
  grep -qx recorded "$T/$CASE/run.out" && [ "$(st 'select(.step == "build") | .stalls')" = 1 ] || fail "the stalled build did not run again and write its line: $(cat "$T/$CASE/run.out")"
  grep -qF '"the first try"' "$ST/kept/c7/c7.build.out" 2>/dev/null \
    || fail "the build that stalled once with no usage, then ran with it, did not keep the first try's output: $(head -c 300 "$ST/kept/c7/c7.build.out" 2>&1)"
}
# The runner (conveyor.test.sh) sources every area file before any case runs, so a function two files define is, in
# every run, the later file's for the cases of both. Bug it catches (#871): views.test.sh and stall.test.sh each
# defined a watched() of other arguments, and serve.test.sh an eng() of other arguments than mainred.test.sh's, which
# five other files call; whichever file came later took the name. The views watch is viewslive.test.sh's now.
t_stallownwatched() { ownfuncs stall viewslive; }
t_stallowneng() { ownfuncs mainred serve; }
# ownfuncs <area> <area>: with both area files sourced, in either order, each function of each file is the one that
# file defines when sourced alone, so its cases call their own. It compares the functions' text, not a call: a call of
# the other file's function can pass (when both take the same arguments) or fail for its own reasons.
ownfuncs() {
  local a o order names alone
  for a in "$1" "$2"; do
    o=$1; [ "$a" != "$1" ] || o=$2
    names=$(srcd "$a"; compgen -A function | grep -vx srcd)
    # shellcheck disable=SC2086 # $names and $order are function and file names, single words
    alone=$(srcd "$a"; declare -f $names)
    [ -n "$names" ] || { fail "$a.test.sh, sourced alone, defined no function"; continue; }
    for order in "$a $o" "$o $a"; do
      # shellcheck disable=SC2086
      [ "$(srcd $order; declare -f $names)" = "$alone" ] || fail "with ${order// /.test.sh and }.test.sh sourced in that order, a function of $a.test.sh is another file's"
    done
  done
}
# srcd <area>...: in this (sub)shell, no function but those the area files define, sourced in that order.
srcd() {
  local f
  # shellcheck disable=SC2046 # function names are single words
  unset -f $(compgen -A function | grep -vx srcd)
  # shellcheck disable=SC1090 # the area files the case names
  for f; do . "$SRC/tests/$f.test.sh" > /dev/null < /dev/null; done
}

# A card waiting by design (here to land, on a same-file card that lands first) is never ended, however long it waits:
# #8 waits on #7, whose tests end only 5 s (more than twice `stuck`) after #8 is seen waiting. Then #8 goes on from
# main: one session brings its change there.
# reviewPause is the engine's default (60 s), not the fixture's 0: no step of this case waits it out, and with 0 the
# loop's stuck-card check (stuckcard(), lib/run.sh: t_stallnostep) ended #7 at its build, `stuck` whole seconds after
# its brief line: a card has no live record from its pick to its first session's first look, 1 to 2.5 s on a busy
# machine, and the loop looks at #7 in the turn after it picks #8.
t_stallwait() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"; tune '.tunables.stuck = 2 | .tunables.reviewPause = 60'; for i in 1 2 3; do echo "$GO" > "$STUB/review.$i"; done
  # Both append to a.txt; #8 builds once #7 is in review, talking meanwhile.
  cat > "$STUB/build" <<'EOF'
if grep -q '^# Main moved: apply the same change' "$STUB/brief"; then printf 'one\nseven\neight\n' > a.txt
else case $PWD in
  *-7) echo seven >> a.txt ;;
  *) for i in $(seq 300); do [ -e "$STUB/inreview.7" ] && break; echo '{"type":"system"}'; sleep 0.1; done; echo eight >> a.txt ;;
esac; fi
EOF
  echo ': > "$STUB/inreview.${PWD##*-}"' > "$STUB/review-cmd"
  echo 'case $PWD in *-7) for i in $(seq 300); do grep -q waiting ../*-8.live 2>/dev/null && { : > "$STUB/waited"; sleep 5; break; }; sleep 0.1; done ;; esac' >> "$STUB/test-cmd" # sleep: #7's tests hold more than twice stuck while #8 waits
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ -e "$STUB/waited" ] || fail "#8 did not wait on #7: $out"
  [ "$(st 'select(.step == "landed") | .issue' | tr '\n' ' ')" = "7 8 " ] || fail "both did not land: $(st '"\(.issue) \(.step) \(.reason)"' | tr '\n' ,)"
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [ -z "$(st 'select(.stalls or .firstTry or (.reason | test("stalled"))) | .step')" ] \
    || fail "a waiting card was ended: $(wc -l < "$STUB/sessions") sessions; $(st 'select(.stalls or .firstTry)')"
}

# A Claude review that gave its verdict and then stalled is ended and run again too, not blocked at once.
t_stallclaude() {
  setup "[$(issue 7 2026-01-01)]"; tune --slurpfile real "$SRC/lib/test-pack.json" '.tunables.stuck = 2 | .models.allowed = $real[0].models.allowed'
  loop control reviewer claude claude-opus-5-5 max >/dev/null 2>&1 || fail "the Claude reviewer was not set"
  echo "$GO" > "$STUB/review"
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
case " $* " in *" --tools "*) ;; *) cat > "$STUB/brief"; echo "$*" >> "$STUB/sessions"; . "$STUB/build"
  echo '{"type":"result","is_error":false,"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":999,"output_tokens":5}}'; exit 0 ;; esac
cat > /dev/null; echo x >> "$STUB/reviews"
jq -cn --rawfile r "$STUB/review" '{type: "result", is_error: false, result: $r, num_turns: 2,
  usage: {input_tokens: 100, cache_creation_input_tokens: 50, cache_read_input_tokens: 1000, output_tokens: 7}}'
[ "$(wc -l < "$STUB/reviews")" != 1 ] || sleep 60 # sleep: a review that hangs after its result, ended by the engine
EOF
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ "$(wc -l < "$STUB/reviews")" = 2 ] || fail "the stalled Claude review did not run once more: $(wc -l < "$STUB/reviews") reviews; $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
  [ "$(st 'select(.step == "review") | [.result, .stalls, (.firstTry.reason | test("^stalled at review: no progress since 20[0-9-]+T"))] | tostring')" = '["GO",1,true]' ] \
    || fail "the review line does not count its stall and keep the stalled try: $(st 'select(.step == "review")')"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land after its review ran once more: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}

# The run after a stall waits reviewPause first, a session's as a review's: a build or fix ended for no progress began
# again at once, into the same fault (a network that is down) that stalled it.
t_stallpause() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.stuck = 2 | .tunables.reviewPause = 5'; echo "$GO" > "$STUB/review.1"
  echo 'date +%s >> "$STUB/began"; [ "$(wc -l < "$STUB/sessions")" != 1 ] || sleep 60; echo two >> a.txt' > "$STUB/build" # sleep: a first build that hangs, ended by the engine
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ "$(wc -l < "$STUB/began")" = 2 ] || fail "the stalled build did not run once more: $(wc -l < "$STUB/began") sessions; $out"
  # The first is ended 1 to 3 s after it began (stuck, in whole seconds): 6 s apart is the pause, kept.
  [ $(($(sed -n 2p "$STUB/began") - $(sed -n 1p "$STUB/began"))) -ge 6 ] || fail "the build ran again without waiting reviewPause: it began at $(tr '\n' ' ' < "$STUB/began")"
  [ "$(st 'select(.step == "build") | .stalls')" = 1 ] && [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land with its stall counted: $(st '"\(.step) \(.stalls) \(.reason)"' | tr '\n' ,)"
}

# A Codex review's session file that grows with no new token count read from it is no progress: bytes of a line cut
# short there moved its size and reset the clock, so a review hung in the middle of a write was never ended. The
# review's session file grows by a byte each 0.5 s for 15 s under watch() with STUCK=2: watch() ends it within a few
# seconds and writes <worktree>.stalled with the time its progress stopped.
t_stallrollout() {
  export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$T/$CASE/codex-home/sessions/2026/01/01"
  stallwatched review 2 'exit 0' <<'EOF'
echo '{"type":"thread.started","thread_id":"0aa1-b2"}'
f=$CODEX_HOME/sessions/2026/01/01/rollout-2026-01-01T00-00-00-0aa1-b2.jsonl
echo '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":5,"cached_input_tokens":0,"output_tokens":0}}}}' > "$f"
for i in $(seq 30); do printf x >> "$f"; sleep 0.5; done # sleep: the pause between two bytes of a line cut short, ended by watch()
EOF
  [ "$TOOK" -lt "$(loadlimit 10 15)" ] && [ "$RC" != 0 ] || fail "a review whose session file grew by part of a line was not ended after stuck seconds: watch() returned $RC after $TOOK s"
  jq -en --arg t "$(cat "$W.stalled" 2>/dev/null)" '$t | fromdate > 0' > /dev/null 2>&1 || fail "the ended review left no time in its .stalled file: $(cat "$W.stalled" 2>/dev/null)"
}

# Bug (#466): a card whose build line is written and whose next step never starts (here the project's checks hang
# after the build, with no live record) sat at review with no reviewer for good: the loop left it open, its slot
# taken, and `retry` refused it. Once stuck and reviewPause pass with no line and no write, the loop ends the card and
# everything under it, and blocks it naming its review step, with no review run.
t_stallnostep() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.stuck = 3 | .tunables.reviewPause = 1 | .tunables.poll = 1'
  echo 'echo two >> a.txt' > "$STUB/build"
  printf '%s\n' 'echo $$ > "$STUB/hang.pid"; exec sleep 600' > "$STUB/hang" # sleep: checks that never end, ended by the loop
  tune --arg c "bash $STUB/hang" '.test.checkCommand = $c'
  s=$SECONDS; out=$(loop run --only 7 2>&1) || fail "run exited non-zero: $out"
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason')" = "review: no process of this step ran for 4s (the pack's stuck and reviewPause), so the engine stopped the card" ] \
    || fail "#7 was not blocked naming its review step: $(st 'select(.issue == 7) | [.step, .of, .reason] | map(strings) | join(" ")' | tr '\n' ,) $out"
  lim=$(loadlimit 60 600) # under the checks' 600 s hang
  [ $((SECONDS - s)) -lt "$lim" ] || fail "the stuck card was not ended soon after stuck and reviewPause: the run took $((SECONDS - s)) s (limit $lim s: 60 s times the load factor $CASE_LOAD)"
  [ ! -e "$STUB/reviews" ] && [ -z "$(st 'select(.issue == 7 and .step == "review")')" ] || fail "#7 was reviewed: $(st 'select(.issue == 7 and .step == "review")')"
  [ -s "$STUB/hang.pid" ] && ! kill -0 "$(cat "$STUB/hang.pid")" 2>/dev/null || fail "the hung checks under the card were left running"
  c=$(st 'select(.step == "picked") | .card')
  [ "$(st 'select(.step == "blocked") | .kept')" = "kept/$c" ] && [ -s "$ST/kept/$c/$c.patch" ] || fail "the card's work was not kept: $(st 'select(.step == "blocked")')"
}

# Issue 1696, Done when 2. Bug it catches: a card in its test step whose failing cases ran on main (verdicts(): live
# record $CARDS/mainrun/<card>.live), or in the repair lane (<card>.repair.live), had no live record the stuck check
# read; that run waited for room under the temp space, writing nothing, and after stuck and reviewPause the engine
# stopped the card. Card c1's process is this shell, its last line a review GO (its step: test), every file of it
# older than stuck and reviewPause: with either live record it is not stuck; with neither it is.
t_stallmainrun() {
  # shellcheck disable=SC2034 # STUCK and REVIEW_PAUSE are read by stuckcard(), sourced below
  local CARDS=$T/$CASE/cards STUCK=1 REVIEW_PAUSE=1
  mkdir -p "$CARDS/mainrun"
  ( . "$SRC/lib/portable.sh"; eval "$(sed -n '/^stuckcard() {/,/^}/p' "$SRC/lib/run.sh")"
    started=$(p_started $$) || exit 1
    stdb() { jq -cn --argjson p $$ --arg s "$started" '{card: "c1", issue: 1, step: "worktree", pid: $p, started: $s, time: "2026-01-01T00:00:00Z"},
      {card: "c1", issue: 1, step: "review", result: "GO", time: "2026-01-01T00:01:00Z"}'; } # the card's records, as the store gives them
    for l in live repair.live; do
      touch -t 202601010000 "$CARDS/mainrun/c1.$l" || exit 1
      ! out=$(stuckcard c1) || { echo "with mainrun/c1.$l: $out"; exit 2; }
      rm -f "$CARDS/mainrun/c1.$l"
    done
    out=$(stuckcard c1) && [ "$out" = "$$ test stuck" ] || { echo "with no live record: '$out'"; exit 3; } ) > "$T/$CASE/out" 2>&1
  case $? in
    0) ;;
    1) fail "the card's process start or its live record could not be made: $(cat "$T/$CASE/out")" ;;
    2) fail "a card in its test step whose run on main had a live record was found stuck: $(cat "$T/$CASE/out")" ;;
    *) fail "a card in its test step with no live record and no write was not found stuck: $(cat "$T/$CASE/out")" ;;
  esac
}

# Bugs (found 2026-11-27, t_stallwait under load): the loop ended a card as "no process of this step ran for 2s" 0.94 s
# after its build's start line, before its session wrote its first live record. stuckcard() counted whole seconds and
# took "at the limit" as past it, so a second could be missing; and with `turn` it judged from the records the turn
# kept, which lacked the start line (t_stallturnfresh). Card c1's process is this shell, with no live record. Its start
# line 3 s old in whole seconds (stuck 2 and reviewPause 1) is not stuck, one 4 s old is.
t_stallcount() {
  # shellcheck disable=SC2034 # STUCK and REVIEW_PAUSE are read by stuckcard(), sourced below
  local CARDS=$T/$CASE/cards STUCK=2 REVIEW_PAUSE=1
  mkdir -p "$CARDS"
  ( . "$SRC/lib/portable.sh"; eval "$(sed -n '/^stuckcard() {/,/^}/p' "$SRC/lib/run.sh")"
    started=$(p_started $$) || exit 1
    # The card's records: its worktree and brief lines, old, and a start line of its build at <epoch second>, if given.
    recs() { jq -cn --argjson p $$ --arg s "$started" --arg t "${1:-}" '{card: "c1", issue: 1, step: "worktree", pid: $p, started: $s, time: "2026-01-01T00:00:00Z"},
      {card: "c1", issue: 1, step: "brief", time: "2026-01-01T00:01:00Z"}, ($t | select(. != "") | {card: "c1", issue: 1, step: "start", of: "build", time: (tonumber | todate)})'; }
    stdb() { recs "$when"; } # the store's answer; when, not at: stuckcard() has a local at
    # At the limit: asked again when the clock's second changed during the look, as the line is then a second older.
    for i in 1 2 3 4 5 6; do
      now=$EPOCHSECONDS when=$((now - 3)); out=$(stuckcard c1); rc=$?
      [ "$EPOCHSECONDS" != "$now" ] || break
      [ "$i" != 6 ] || exit 1
    done
    [ "$rc" != 0 ] || { echo "a start line 3 s old: $out"; exit 2; }
    when=$((EPOCHSECONDS - 4)); out=$(stuckcard c1) && [ "$out" = "$$ build stuck" ] || { echo "a start line 4 s old: '$out'"; exit 3; } ) > "$T/$CASE/out" 2>&1
  case $? in
    0) ;;
    1) fail "the card's process start could not be read, or no look ended within its second: $(cat "$T/$CASE/out")" ;;
    2) fail "a card whose last line is as old as stuck and reviewPause in whole seconds, so maybe a second less, was found stuck: $(cat "$T/$CASE/out")" ;;
    *) fail "a card with no live record and a last line older than stuck and reviewPause was not found stuck: $(cat "$T/$CASE/out")" ;;
  esac
}

# Bug it catches: the loop's turn (turnended(), lib/run.sh) ended a card from the records it kept at the turn's start
# (stdbkeeps, turncards()), though the card wrote its build's start line after that: only a fresh read of the store
# may end a card. The real store and the real turn: cards #7 and #8 run (a process each, no live record), each with
# only old lines when the turn keeps the records; then #7 writes a start line of its build, as its own process does.
# The turn must leave #7 running, and a later turn from the same kept records must end #8, whose store holds no newer
# line (so a turn that ends no card fails too).
t_stallturnfresh() {
  local c7=c20260101T000000-t-7 c8=c20260101T000000-t-8 p7 p8
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-01)]"
  sleep 600 & p7=$! # sleep: card #7's process, alive through the turn
  sleep 600 & p8=$! # sleep: card #8's process, which the turn ends
  gonecard $c7 7 $p7 "$(p_started $p7)" && gonecard $c8 8 $p8 "$(p_started $p8)" || fail "the cards' lines could not be written"
  # #7 is the only card of the first turn: turnended() walks mine in hash order, and with #8 first, blocking #8 runs
  # stdbkeeps again, so the kept records hold #7's new line and #7 stays running even with no fresh read in stuckcard().
  fx_in 'declare -A mine=(['$p7']="'$c7' 7") took=() ranon=() kids=(); now=""
    stdbkeeps; ( record '$c7' 7 start ok "{\"of\":\"build\"}" ) || exit 3
    turnended; echo "left: ${mine[*]}"
    mine=(['$p8']="'$c8' 8"); turnended'
  kill $p7 $p8 2>/dev/null; wait $p7 $p8 2>/dev/null
  [ "$(st "select(.card == \"$c7\" and .step == \"blocked\") | .card")" = "" ] && grep -qx "left: $c7 7" "$T/$CASE/run.out" \
    || fail "turnended() with $c7 writing its build's start line after the turn kept the records: the card was ended from the turn's old reading: $(st "select(.card == \"$c7\") | [.step, .reason] | @tsv") $(cat "$T/$CASE/run.out")"
  [ -n "$(st "select(.card == \"$c8\" and .step == \"blocked\") | .card")" ] \
    || fail "turnended() with $c8's store holding no line newer than the turn's reading: the stuck card was not ended: $(st "select(.card == \"$c8\") | [.step, .reason] | @tsv") $(cat "$T/$CASE/run.out")"
}

# Issue 1896: a review fix (step fix, seat fix) resumes the card's last Claude session while its prompt cache is warm,
# and starts fresh when that session is too old, too big, on another model or account, or not known. A build session
# runs alone (session1()), its last answer's context <ctx>, and writes <worktree>.claudelast; <change> (shell, with
# cl <jq filter> to edit that file, and resumed <shell> to put <shell> first in the stub's session when it is asked to
# resume) runs; then the fix session runs on the fix seat, and exits <exit> (0 by default). Each session's claude
# arguments are in $STUB/sessions, one a line; the fix's fields in $T/$CASE/fix. The build's stream has two answers, the
# first of context 500000: a .claudelast that took its context from the first answer, not the last, fails each case.
warmfix() { # <ctx> <change> [<exit>]
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards"
  jq -cn --argjson c "$1" '{type: "system", subtype: "init", session_id: "b1-2"},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: 498990, cache_creation_input_tokens: 1000, output_tokens: 5}}},
    {type: "assistant", session_id: "b1-2", message: {usage: {input_tokens: 10, cache_read_input_tokens: ($c - 1010), cache_creation_input_tokens: 1000, output_tokens: 5}}},
    {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}' > "$STUB/claude-usage"
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    cl() { jq -c "$1" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast"; }
    resumed() { { printf "case \" \$* \" in *\" --resume \"*) %s ;; esac\n" "$1"; cat "$STUB/build"; } > "$STUB/build.new" && mv "$STUB/build.new" "$STUB/build"; }
    fixrun() { session1 "$@"; }
    session1 "$w" brief build > /dev/null || exit 4
    jq -e ".id == \"b1-2\" and .ctx == '"$1"' and .step == \"build\" and (.end | type) == \"number\"" "$w.claudelast" > /dev/null || { echo "claudelast: $(cat "$w.claudelast")"; exit 5; }
    '"$2"'
    fixrun "$w" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6'
  [ "$RC" = "${3:-0}" ] || fail "warmfix $1 '$2': the build or the fix exited $RC, not ${3:-0}: $(cat "$T/$CASE/run.out")"
}
# What the fix's claude call (line <n> of $STUB/sessions, 2 by default) was given: resumed, or fresh.
warmcall() { sed -n "${1:-2}p" "$STUB/sessions"; }
# Fails when the record check (jq/check.jq) refuses the fix's fields ($T/$CASE/fix) on a whole fix step line: a check
# that did not know resumedFix or resumeLost set each such line aside, and reading the fields alone does not show that.
# The fields go on the line with `*`, as the step writer puts them on (lib/records.sh).
warmrecok() {
  jq -c '{card: "c7", issue: 7, reason: "", result: "ok", sha: "", step: "fix", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}} * .' \
    "$T/$CASE/fix" > "$T/$CASE/fixrec" || fail "the fix's fields are not one JSON object: $(cat "$T/$CASE/fix")"
  recok "$T/$CASE/fixrec" "the fix step"
}
# Bug it catches: the fix started fresh after a warm build (D1), was told another prompt (D3), or its line lacks resumedFix (D7).
t_warmfixresume() {
  warmfix 60000 'cl ".end -= 100"'
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  [ "$(cat "$STUB/brief")" = "the fix brief" ] || fail "the resumed fix was not told the fix prompt: $(cat "$STUB/brief")"
  [ "$(jq -c '[.resumedFix, .resumed, .resumeLost]' "$T/$CASE/fix")" = '[true,null,null]' ] || fail "the resumed fix's line has no resumedFix true: $(cat "$T/$CASE/fix")"
  warmrecok
}
# Bug it catches: a fix resumed a session whose cache had gone cold (D2).
t_warmfixlate() {
  warmfix 60000 'cl ".end -= 300"'
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [[ $(warmcall) != *--resume* ]] || fail "a fix 300 s after the build resumed it: $(cat "$STUB/sessions")"
  [ "$(jq -c .resumedFix "$T/$CASE/fix")" = null ] || fail "a fresh fix's line has resumedFix: $(cat "$T/$CASE/fix")"
}
# Bug it catches: a fix resumed a session whose context is too big to carry (D3).
t_warmfixbig() {
  warmfix 130000 'cl ".end -= 100"'
  [[ $(warmcall) != *--resume* ]] || fail "a fix after a build of context 130000 resumed it: $(cat "$STUB/sessions")"
}
# Bug it catches: a fix on a fix seat of another model than the build's resumed the build's session, whose cache it
# cannot read (D4): the control record gives the fix seat its own model after the build, as `control fix` does.
t_warmfixmodel() {
  warmfix 60000 'cl ".end -= 100"; jq -cn --slurpfile c <(cat "$ST/control.json" 2>/dev/null) "(\$c[0] // {}) + {fix: {model: \"claude-sonnet-5-5\"}}" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"'
  [[ $(warmcall 1) != *"--model claude-sonnet-5-5 "* ]] && [[ $(warmcall) == *"--model claude-sonnet-5-5 "* ]] && [[ $(warmcall) != *--resume* ]] \
    || fail "a fix on another model than the build's resumed it, or the fix seat's model was not the one set: $(cat "$STUB/sessions")"
}
# Bug it catches: a fix on another account folder than the build's resumed the build's session, which that folder does
# not hold (D4): the build ran on the default login, the fix on the host file's account b (ACCT, as a card switched to
# another account has); the stub's session records the CLAUDE_CONFIG_DIR it ran with.
t_warmfixaccount() {
  warmfix 60000 'cl ".end -= 100"; mkdir -p "$T/$CASE/acctb"; HOST=$T/$CASE/host.json ACCT=b
    jq -cn --arg d "$T/$CASE/acctb" "{accounts: [{name: \"b\", configDir: \$d}]}" > "$HOST"
    { echo "echo \"\${CLAUDE_CONFIG_DIR:-}\" >> \"\$STUB/configdirs\""; cat "$STUB/build"; } > "$STUB/build.new" && mv "$STUB/build.new" "$STUB/build"'
  [ "$(cat "$STUB/configdirs")" = "$T/$CASE/acctb" ] && [[ $(warmcall) != *--resume* ]] \
    || fail "a fix on another account than the build's resumed it, or did not run on that account: $(cat "$STUB/sessions") ($(cat "$STUB/configdirs"))"
}
# Bug it catches: a fix with no record of the last session failed, or resumed (D5).
t_warmfixnofile() {
  warmfix 60000 'rm -f "$w.claudelast"'
  [[ $(warmcall) != *--resume* ]] || fail "a fix with no <worktree>.claudelast resumed: $(cat "$STUB/sessions")"
}
# Bug it catches: a record that is not JSON made the fix fail, or resume (D5).
t_warmfixnotjson() {
  warmfix 60000 'echo "{\"id\": \"b1-2\", not json" > "$w.claudelast"'
  [[ $(warmcall) != *--resume* ]] || fail "a fix with a <worktree>.claudelast that is not JSON resumed: $(cat "$STUB/sessions")"
}
# Bug it catches: a resumed fix the CLI found no session for (no result event) failed the step, ran fresh more than
# once, or its line does not say so (D6). The stub's session prints nothing when it is asked to resume.
t_warmfixlost() {
  warmfix 60000 'cl ".end -= 100"; resumed "exit 0"'
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [[ $(warmcall 2) == *"--resume b1-2 "* ]] && [[ $(warmcall 3) != *--resume* ]] \
    || fail "a resumed fix with no result did not run once more fresh: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the fix line does not say its resume was lost: $(cat "$T/$CASE/fix")"
  warmrecok
}
# Bug it catches: a resumed fix the CLI found no session for, answered as the real CLI does (an error result with no
# turns, "No conversation found" on stderr, exit 1), counted as the try's end: no fresh try ran and the step failed.
t_warmfixlosterr() {
  warmfix 60000 'cl ".end -= 100"; jq -cn "{type: \"result\", subtype: \"error_during_execution\", is_error: true, num_turns: 0}" > "$STUB/lost"
    resumed "cat \"\$STUB/lost\"; echo \"No conversation found with session ID: b1-2\" >&2; exit 1"'
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [[ $(warmcall 2) == *"--resume b1-2 "* ]] && [[ $(warmcall 3) != *--resume* ]] \
    || fail "a resumed fix the CLI answered with an error result of no turns did not run once more fresh: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the fix line does not say its resume was lost: $(cat "$T/$CASE/fix")"
}

# Issue 2021: the shell lost the exit status of a fix session that finished: watch()'s own wait said "pid N is not a
# child of this shell" and gave 127, and the card was blocked "session failed (exit 127)" with an empty error log. A
# fresh fix session runs $LOSTBUILD; with LOSTWAIT set, `wait` loses the builder's status as bash does: `wait -n` reaps
# the builder (session1()'s bp) and says nothing of it, and a `wait` for that pid prints the message and gives 127
# ($STUB/waitlost marks that it did). The fix's exit is <exit>.
lostwait() { # <exit>
  warmfix 60000 'rm -f "$w.claudelast"; printf "%s\n" "$LOSTBUILD" > "$STUB/build"
    if [ -n "${LOSTWAIT:-}" ]; then wait() { case " $* " in *" $bp "*) ;; *) builtin wait "$@"; return ;; esac
      if [ "$1" = -n ]; then builtin wait "$@"; [ "$who" != "$bp" ] || who=""; return 0; fi
      : > "$STUB/waitlost"; echo "bash: wait: pid $1 is not a child of this shell" >&2; return 127; }; fi' "$1"
}
LOSTERR='jq -cn "{type: \"result\", is_error: true, num_turns: 1, usage: {input_tokens: 10, output_tokens: 5}}"'
# Bug it catches: a session whose result says it finished, and whose status only the shell lost, blocked the card.
t_lostwaitstatus() {
  LOSTBUILD='echo fixed > fix.txt && git add fix.txt' LOSTWAIT=1 lostwait 0
  [ -e "$STUB/waitlost" ] || fail "the fix's wait never lost the builder's status, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$T/$CASE/cards/c7" diff --cached --name-only)" = fix.txt ] && jq -e '.reason == null' "$T/$CASE/fix" > /dev/null \
    || fail "a fix that finished and staged fix.txt, its status lost by the shell, did not go on: $(cat "$T/$CASE/fix")"
}
# Bug it catches: a real non-zero exit let through when the result says success (an exit 127 allowed without the
# shell's lost status): a session that itself exits 127 after a success result, its status kept by the shell, still
# blocks, its reason with no shell message. The success result is what makes the exit alone decide.
t_lostwaitreal() {
  LOSTBUILD="answer '{\"type\":\"result\",\"is_error\":false,\"num_turns\":1,\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}'; exit 127" lostwait 6
  [ ! -e "$STUB/waitlost" ] || fail "the fix's wait lost the builder's status, so the exit was not the session's own: $(cat "$T/$CASE/run.out")"
  [ "$(head -n 1 "$T/$CASE/fix")" = 'session failed (exit 127)' ] && ! grep -q 'the shell said' "$T/$CASE/fix" \
    || fail "a fix with a success result that exited 127 itself was not blocked \"session failed (exit 127)\" alone: $(cat "$T/$CASE/fix")"
}
# Bug it catches: a failed session whose status the shell lost had a reason with only .err (empty), not the shell's message.
t_lostwaitsaid() {
  LOSTBUILD="$LOSTERR; exit 0" LOSTWAIT=1 lostwait 6
  [[ $(sed -n 2p "$T/$CASE/fix") =~ ^the\ shell\ said:\ bash:\ wait:\ pid\ [0-9]+\ is\ not\ a\ child\ of\ this\ shell$ ]] \
    || fail "a failed fix whose status the shell lost has no line of the shell's message in its reason: $(cat "$T/$CASE/fix")"
  [ "$(head -n 1 "$T/$CASE/fix")" = 'session failed (exit 127)' ] || fail "a failed fix whose status the shell lost was not blocked as failed: $(cat "$T/$CASE/fix")"
}
# Bug it catches: a resumed fix that found its session and worked (turns) before an error result was counted as lost,
# so any failed warm fix ran once more fresh: it fails as a fresh fix that errs does, with no third session. The error
# has one turn, the boundary and the real CLI's usual error (an API error such as a 503): a check that needs more than
# one turn to count the session as found sends each such error to a fresh run. One turn and no tokens fails as a CLI
# that stopped before any work (nostart(), lib/session.sh), as on a fresh fix.
t_warmfixerrturns() {
  warmfix 60000 'cl ".end -= 100"; jq -cn "{type: \"result\", subtype: \"error_during_execution\", is_error: true, num_turns: 1}" > "$STUB/err"
    resumed "cat \"\$STUB/err\"; exit 1"' 6
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -q 'the claude CLI stopped before any work (exit 1)' "$T/$CASE/fix" \
    || fail "a resumed fix that erred after 1 turn ran again, or did not fail: $(cat "$STUB/sessions") / $(cat "$T/$CASE/fix")"
}
# Bug it catches: a resumed fix that a guard failed twice, ending with no result, ran once more fresh, which starts
# with no guard failure on record, so the guard never blocked the card. The stub's resumed session records the same
# guard failing twice (<worktree>.guardfail, as guardrun.sh does) and prints nothing.
t_warmfixguard() {
  warmfix 60000 'cl ".end -= 100"; resumed "printf \"g\\\\tbad\\\\ng\\\\tbad\\\\n\" > \"\$PWD.guardfail\"; exit 0"' 6
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -q '^guard g is failing: bad$' "$T/$CASE/fix" \
    || fail "a resumed fix a guard failed twice ran again, or did not stop on the guard: $(cat "$STUB/sessions") / $(cat "$T/$CASE/fix")"
}
# Bug it catches: a resumed fix ended by BUILD_TIMEOUT, with no result, ran once more fresh as if the CLI had found no
# session, over its output, and its spend was not recorded: it fails as a fresh fix that times out does.
t_warmfixtimeout() {
  warmfix 60000 'cl ".end -= 100"; BUILD_TIMEOUT=2 STUCK=60; resumed "exec sleep 20"' 6 # sleep: the resumed session hangs past BUILD_TIMEOUT, which ends it
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -q 'session failed (exit 124, the 2s timeout)' "$T/$CASE/fix" \
    || fail "a resumed fix that timed out ran again, or did not fail on the timeout: $(cat "$STUB/sessions") / $(cat "$T/$CASE/fix")"
  [ "$(jq -r .step "$T/$CASE/cards/c7.spent" 2>/dev/null)" = fix ] || fail "the timed-out fix's spend was not recorded: $(cat "$T/$CASE/cards/c7.spent" 2>&1)"
}
# Bug it catches: a resumed fix that stalled and then passed on its fresh try lost resumedFix from its line (D7).
t_warmfixstall() {
  warmfix 60000 'cl ".end -= 100"; STUCK=2; resumed "exec sleep 30"' # sleep: the resumed session prints nothing until watch() ends it as stalled
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [[ $(warmcall 2) == *"--resume b1-2 "* ]] && [[ $(warmcall 3) != *--resume* ]] \
    || fail "a resumed fix that stalled did not run once more fresh: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumedFix, .stalls, .resumeLost]' "$T/$CASE/fix")" = '[true,1,null]' ] || fail "the stalled resumed fix's line lost resumedFix: $(cat "$T/$CASE/fix")"
  warmrecok
}
# The change for warmfix that runs the fix through apitries() (as session() does), its 3rd claude call refused by the
# model API (429, no assistant event, so claudelast() removes the record) and the 4th fresh, then <resumed shell>.
warmapi() { # <what the resumed call does>
  printf '%s' 'cl ".end -= 100"; STUCK=2 API_PAUSE=0.02; resumed "'"$1"'"
    jq -cn "{type: \"result\", is_error: true, result: \"API Error: 429 Too Many Requests\"}" > "$STUB/refusal"
    { echo "[ \"\$(wc -l < \"\$STUB/sessions\")\" != 3 ] || { cat \"\$STUB/refusal\"; exit 1; }"; cat "$STUB/build"; } > "$STUB/build.new" && mv "$STUB/build.new" "$STUB/build"
    fixrun() { apitries "$w" fix "$w.out" session1 "$@"; }'
}
# Bug it catches: a resumed fix that stalled, whose fresh try the model API refused, lost resumedFix from its line when
# the try after the refusal (fresh, as the refused try left no session to resume) passed: APIFOLD dropped it.
t_warmfixstallapi() {
  warmfix 60000 "$(warmapi 'exec sleep 30')" # sleep: the resumed session prints nothing until watch() ends it as stalled
  [ "$(wc -l < "$STUB/sessions")" = 4 ] && [[ $(warmcall 2) == *"--resume b1-2 "* ]] && [ "$(grep -c -- --resume "$STUB/sessions")" = 1 ] \
    || fail "a resumed fix that stalled, then was refused by the API, did not run fresh twice: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumedFix, .resumeLost, .resumed]' "$T/$CASE/fix")" = '[true,null,null]' ] || fail "the fix line lost resumedFix after the API refused a try: $(cat "$T/$CASE/fix")"
  warmrecok
}
# Bug it catches: a resumed fix the CLI found no session for, whose fresh try the model API refused, lost resumeLost
# from its line when the try after the refusal passed: APIFOLD dropped it.
t_warmfixlostapi() {
  warmfix 60000 "$(warmapi 'exit 0')"
  [ "$(wc -l < "$STUB/sessions")" = 4 ] && [ "$(grep -c -- --resume "$STUB/sessions")" = 1 ] \
    || fail "a lost resumed fix, then refused by the API, did not run fresh twice: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the fix line lost resumeLost after the API refused a try: $(cat "$T/$CASE/fix")"
  warmrecok
}
# Bug it catches: tidy() left a card's .claudelast or .ready files behind (two of its paths were joined into one).
t_warmfixtidy() {
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards"
  fx_in 'w=$CONVEYOR_CARDS/c7; for e in claudelast claudelast.new ready ready.new ready.new.1 ready.lock; do : > "$w.$e"; done
    tidy "$w"; ls "$CONVEYOR_CARDS"'
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "tidy() left files: $(cat "$T/$CASE/run.out")"
}
# Issue 2020: a build cut off before its first answer (events <types>, then an API refusal, or a stall) was resumed and
# told only the resume brief: no task. A type synthetic is the assistant event of model <synthetic>, the note Claude Code
# writes for an API error that no model answered.
apifirst() { # <refuse or stall> <types>
  setup '[]'; tune '.tunables.apiPause = 0.02 | .tunables.stuck = 2 | .tunables.reviewPause = 1'; fx_wt : b.txt one
  jq -cn --arg e "$2" '$e | split(" ")[] | if . == "synthetic" then {type: "assistant", session_id: "0aa1-b2", message: {model: "<synthetic>", content: [{type: "text", text: "API Error: 500"}]}} else {type: ., session_id: "0aa1-b2"} end' > "$STUB/first"
  [ "$1" = stall ] && end='exec sleep 60' || { end='exit 1'; jq -cn '{type: "result", session_id: "0aa1-b2", is_error: true, result: "API Error: 500 Internal Server Error", usage: {input_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 0}}' >> "$STUB/first"; } # sleep: a stalled first try, ended by the engine
  printf '%s\n' '[ -s "$STUB/calls" ] || { echo x > "$STUB/calls"; cat "$STUB/first"; '"$end"'; }' 'echo two >> a.txt' > "$STUB/build"
  fx_in 'session "$FXWT" "Build the issue."; echo "rc=$?"'; [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -qx rc=0 "$T/$CASE/run.out" && grep -qF 'Build the issue.' "$STUB/brief" || fail "a build cut off ($1) after the events '$2' did not run again with the card's brief: $(cat "$STUB/sessions") $(cat "$T/$CASE/run.out") $(head -c 300 "$STUB/brief")"
}
apifresh() { [[ $(sed -n 2p "$STUB/sessions") != *--resume* ]] && ! grep -q '^Your session was cut off' "$STUB/brief" || fail "a build cut off ($1) before its first answer was resumed: $(cat "$STUB/sessions")"; }
t_apifirstfresh() { apifirst refuse system; apifresh refused; }
t_apifirstsynthetic() { apifirst refuse 'system synthetic'; apifresh 'refused, with a <synthetic> note'; }
t_stallfirstfresh() { apifirst stall system; apifresh stalled; }
t_apifirstresume() { apifirst refuse 'system assistant'; [[ $(sed -n 2p "$STUB/sessions") == *"--resume 0aa1-b2 "* ]] && grep -q '^Your session was cut off' "$STUB/brief" && grep -qx '## The task (as first given)' "$STUB/brief" || fail "a build refused after its first answer was not resumed with the resume brief, then the task:$(cat "$STUB/sessions")"; }
