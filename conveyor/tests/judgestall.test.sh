#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the review's judge (judgecall()) under the step watch (watch()): a judge with no progress for `stuck`
# seconds is ended, runs once more, and a second stall blocks the card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# The setup of a Codex judge case: issue 7, `stuck` at <stuck> s, a folder of the case's own programs first on PATH,
# and no Codex sandbox (CONVEYOR_BENCH_BOX), so the judge reads the staged change's tree with `git write-tree` first.
jstall() { # <stuck>
  setup "[$(issue 7 2026-01-01)]"; tune ".tunables.stuck = $1"; mkdir -p "$T/$CASE/bin" "$T/$CASE/cards"
  export PATH=$T/$CASE/bin:$PATH CONVEYOR_BENCH_BOX=1 CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME"
}
# Each process <pid file> names (one a line) has ended: a step the watch ended leaves no child of it running.
jgone() { # <pid file> <what they were>
  local p
  while read -r p; do ! kill -0 "$p" 2>/dev/null || fail "$2 (pid $p) still runs after the judge was ended: the watch ended the step alone"; done < "$1"
}
JCALL='CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" judgecall "$CARDS/c7-7"'

# Bug: a card's Codex judge ran `git write-tree` before its CLI with no time limit and outside the step watch: a
# write-tree that hung (behind a core.fsmonitor daemon) held the card for 44 minutes, its live record saying the judge
# read the findings, until a hand kill. Here the judge's write-tree never ends: the judge is ended after `stuck`, runs
# once more, and the second stall blocks the card with the "no progress" reason; while git hung, the live record named
# the git step. Before the fix no watch writes the record's pid: the hung git's wait for it runs to its ceiling
# (120 s), and the case does not end in its time.
t_judgestallgit() {
  jstall 2; local g s lim
  g=$(command -v git) || fail "git is not on PATH"
  echo "$NOGO" > "$STUB/review.1"
  loop control judge on > /dev/null && loop control judge always > /dev/null || fail "control judge on, or judge always with no kind, was refused"
  jq -c '.judge = {cli: "codex", model: "x", effort: "low"}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the Codex judge could not be set"
  # The judge's `git -C <worktree> write-tree` (its first two: each whose worktree's live record names a judge's
  # action as it runs, before this fix and after it) keeps its pid and, once the watch has written the live record
  # (its pid: never, before this fix), that record, and never ends; every other git call, the engine's write-tree
  # between the review and the judge too, is the real git's.
  { printf '#!/usr/bin/env bash\n%s\n' "$(wait_fn)"; cat <<'EOF'
if [ $# = 3 ] && [ "$1" = -C ] && [ "$3" = write-tree ] && [ "$(cat "$STUB/hung" 2>/dev/null | wc -l)" -lt 2 ] && jq -e '.action | test("^the judge")' "$2.live" > /dev/null 2>&1; then
  echo $$ >> "$STUB/hung"; n=$(wc -l < "$STUB/hung")
  wait_poll jq -e '(.pid | type) == "number"' "$2.live" > /dev/null 2>&1 && cp "$2.live" "$STUB/live.$n"
  exec sleep 300 # sleep: a write-tree that hangs, ended by the watch
fi
EOF
    printf 'exec %q "$@"\n' "$g"; } > "$T/$CASE/bin/git" && chmod +x "$T/$CASE/bin/git" || fail "the git stand-in could not be written"
  s=$SECONDS
  loop run > "$STUB/log" 2>&1 # loop: the stall, the second try and the block are card()'s steps after the review, which no stage checkpoint reaches
  lim=$(loadlimit 45)
  [ $((SECONDS - s)) -lt "$lim" ] || fail "the judge that hung in git write-tree was not ended after stuck seconds: the run took $((SECONDS - s)) s (limit $lim s: 45 s times the load factor $CASE_LOAD)"
  [ "$(wc -l < "$STUB/hung" 2>/dev/null)" = 2 ] || fail "the judge did not run once more after its first stall: $(tr '\n' ' ' < "$STUB/hung" 2>&1) $(st '"\(.step) \(.result) \(.reason[0:200])"' | tr '\n' ,) $(cat "$STUB/log")"
  jgone "$STUB/hung" "the judge's hung git write-tree"
  [ "$(st 'select(.step == "blocked") | [(.reason | test("^review [^:]*: the judge stalled twice at review: no progress since 20[0-9-]+T[0-9:]+Z$")), .stalls] | tostring')" = '[true,2]' ] \
    || fail "the card was not blocked with the judge's no-progress reason and its stalls: $(st 'select(.step == "blocked")') $(cat "$STUB/log")"
  grep -q "its judge made no progress for 2s: ended, and run once more" "$STUB/log" || fail "the log does not say the judge was ended and runs once more: $(cat "$STUB/log")"
  for s in 1 2; do
    [ "$(jq -c '[.step, .action, (.pid | type)]' "$STUB/live.$s" 2>&1)" = '["review","the judge'"'"'s input is written (git)","number"]' ] \
      || fail "while git write-tree hung (try $s), the live record did not name the git step and the watched pid: $(cat "$STUB/live.$s" 2>&1)"
  done
}

# Bug: as t_judgestallgit, with a Codex judge CLI that prints nothing and never exits: the judge is ended after
# `stuck`, runs once more, and fails with the no-progress reason and when its progress stopped (stalled, which card()
# blocks the card on), not after the judge's time limit.
t_judgestallcli() {
  # stuck 5: whole seconds, so a try can end a second early, and each try must reach its CLI (Codex's model id and
  # route are read first) before the watch ends it.
  jstall 5; local lim out
  # Its other calls, `exec --help` and `debug models`, are the shared stub's.
  # stub: a Codex judge that prints nothing and never exits, which the shared stub cannot be set to do
  cat > "$T/$CASE/bin/codex" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = exec ] && [ "${2:-}" != --help ] || exec "$STUB/codex" "$@"
cat > /dev/null; echo $$ >> "$STUB/cx"
exec sleep 300 # sleep: a CLI that never ends, ended by the watch
EOF
  chmod +x "$T/$CASE/bin/codex"
  fx_in 'git -C "$MAIN" worktree add -q --detach "$CARDS/c7-7" && { '"$JCALL"' instructions findings; echo "rc=$?"; }'
  [ "$(wc -l < "$STUB/cx" 2>/dev/null)" = 2 ] || fail "the judge CLI did not run once more after its first stall: $(tr '\n' ' ' < "$STUB/cx" 2>&1) $(cat "$T/$CASE/run.out")"
  jgone "$STUB/cx" "the judge's Codex CLI"
  out=$(grep '^{' "$T/$CASE/run.out" | tail -n 1); lim=$(loadlimit 20)
  # The judge's own sec (both tries and the pause): the engine's start before it is no part of the judge step.
  jq -e --argjson l "$lim" '.sec < $l' <<<"$out" > /dev/null || fail "the judge CLI that never ended was not ended after stuck seconds: $(jq -c .sec <<<"$out") s (limit $lim s: 20 s times the load factor $CASE_LOAD)"
  grep -qx 'rc=1' "$T/$CASE/run.out" && jq -e '(.failed | test("^the judge stalled twice at review: no progress since 20[0-9-]+T[0-9:]+Z$")) and (.stalled | fromdate > 0) and .model == "x"' <<<"$out" > /dev/null \
    || fail "the twice-stalled judge call did not fail with the no-progress reason and stalled: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/cards/c7-7.stalled" ] && [ ! -e "$T/$CASE/cards/c7-7.rv" ] && [ ! -e "$T/$CASE/cards/c7-7.live.act" ] \
    || fail "the judge left its stall file, its .rv folder or its live action file: $(ls "$T/$CASE/cards")"
}

# A judge whose CLI's help read hangs (<cli> --help, written as a stand-in in bin/ before the case calls this) is run
# by <seat>: each of its two tries hung in that read ($STUB/helps, a pid a line), the watch ended each, and the call
# fails with the no-progress reason well before the read's own 60 s limit. Bug: the read ran before judgerun(),
# outside the watch: then the judge waits out each read's 60 s and runs on, and no stall is seen.
jcaps() { # <seat> <the read>
  local out lim
  chmod +x "$T/$CASE/bin/"* || fail "the stand-in could not be made to run"
  fx_in 'git -C "$MAIN" worktree add -q --detach "$CARDS/c7-7" && { unset CONVEYOR_CLAUDEDYN CONVEYOR_CLAUDESCHEMA CONVEYOR_CLAUDEHEADLESS; CALLSEAT='"'$1'"' judgecall "$CARDS/c7-7" instructions findings; echo "rc=$?"; }'
  [ "$(wc -l < "$STUB/helps" 2>/dev/null)" = 2 ] || fail "the judge did not hang in $2 on each of its two tries: $(tr '\n' ' ' < "$STUB/helps" 2>&1) $(cat "$T/$CASE/run.out")"
  jgone "$STUB/helps" "the judge's hung $2"
  out=$(grep '^{' "$T/$CASE/run.out" | tail -n 1); lim=$(loadlimit 20)
  grep -qx 'rc=1' "$T/$CASE/run.out" && jq -e --argjson l "$lim" '(.failed | test("^the judge stalled twice at review: no progress since ")) and .sec < $l' <<<"$out" > /dev/null \
    || fail "the judge that hung in $2 was not ended by the watch and failed with the no-progress reason in $lim s (20 s times the load factor $CASE_LOAD): $(cat "$T/$CASE/run.out")"
}
# Bug: codexcaps() (its `codex exec --help`) ran before judgerun(), outside the watch.
t_judgestallcodexcaps() {
  jstall 2
  # stub: a codex whose `exec --help` never ends, which the shared stub answers at once
  cat > "$T/$CASE/bin/codex" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = exec ] && [ "${2:-}" = --help ] || exec "$STUB/codex" "$@"
echo $$ >> "$STUB/helps"
exec sleep 300 # sleep: a help read that never ends, ended by the watch
EOF
  jcaps '{"agent":"codex","model":"x","effort":"low"}' 'codex exec --help'
}
# Bug: claudedyn() (its `claude --help`) ran before judgerun(), outside the watch. The case clears the capability
# values lib.sh presets, so the judge reads the help.
t_judgestallclaudecaps() {
  jstall 2
  # stub: a claude whose `--help` never ends, which the shared stub answers at once
  cat > "$T/$CASE/bin/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = --help ] || exec "$STUB/claude" "$@"
echo $$ >> "$STUB/helps"
exec sleep 300 # sleep: a help read that never ends, ended by the watch
EOF
  jcaps '{"agent":"claude","model":"x","effort":"low"}' 'claude --help'
}

# The judge that answers, under the watch: its answer, its usage and sec are read as before, the model id is the one
# Codex resolved, and with no Codex sandbox the worktree is put back from the tree the judge's subshell read (bug: a
# tree that did not come back from the subshell left a file the judge wrote in the change). Bug too: the watch put
# the item a running judge started in its live record's action, in place of "the judge reads the findings".
t_judgestallanswer() {
  jstall 2
  # The judge's CLI, once the watch has taken the action it named (<worktree>.live.act), starts an item, and keeps the
  # live record once the watch has read that event (its last); then it answers as the shared stub does.
  { printf '#!/usr/bin/env bash\n%s\n' "$(wait_fn)"; cat <<'EOF'
[ "${1:-}" = exec ] && [ "${2:-}" != --help ] || exec "$STUB/codex" "$@"
echo stray > stray.txt
wait_poll test ! -e "$PWD.live.act"
echo '{"type":"item.started","item":{"id":"i1","type":"command_execution","command":"ls","status":"in_progress"}}'
wait_poll jq -e '.last != null' "$PWD.live" > /dev/null && cp "$PWD.live" "$STUB/live.answer"
exec "$STUB/codex" "$@"
EOF
  } > "$T/$CASE/bin/codex" && chmod +x "$T/$CASE/bin/codex" # stub: a Codex judge that writes a file in the worktree and starts an item before it answers
  [ -s "$T/$CASE/bin/codex" ] || fail "the codex stand-in could not be written"
  printf 'F1 ACCEPT: harm: a real bug. Cost to every card: none\n' > "$STUB/codex-answer"
  fx_in 'git -C "$MAIN" worktree add -q --detach "$CARDS/c7-7" && '"$JCALL"' instructions findings'
  [ "$RC" = 0 ] && jq -e '.model == "x" and .effort == "low" and (.sec | type) == "number" and .usage.input == 40 and .usage.read == 60 and .usage.output == 7 and .tokens.codex == 47' "$T/$CASE/run.out" > /dev/null \
    || fail "the judge's fields (model, effort, sec, usage, tokens) were not read from its output: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/cards/c7-7.judge")" = 'F1 ACCEPT: harm: a real bug. Cost to every card: none' ] || fail "the judge's answer was not kept: $(cat "$T/$CASE/cards/c7-7.judge" 2>&1)"
  [ ! -e "$T/$CASE/cards/c7-7/stray.txt" ] || fail "the worktree was not put back after the Codex judge with no sandbox: stray.txt is still there"
  [ "$(jq -c '[.action, .last != null]' "$STUB/live.answer" 2>&1)" = '["the judge reads the findings",true]' ] \
    || fail "after the judge's CLI started an item (ls), the live record did not keep the judge's action: $(cat "$STUB/live.answer" 2>&1)"
}
