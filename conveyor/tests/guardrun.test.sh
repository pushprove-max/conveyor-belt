#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the guard runner (guardrun.sh), which each blocking Stop hook of a card session runs behind, and the
# guard dispatcher (guard-dispatch.sh), which each blocking PreToolUse matcher group runs behind.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# grcall <worktree> <timeout> <command>...: one call through the guard runner ($GR: guardrun.sh, or guard-dispatch.sh,
# which takes the same arguments for one hook and more pairs for more), as Claude Code runs the hook; prints its
# stdout, its stderr, then rc=<exit>.
grcall() {
  local w=$1; shift
  echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | CLAUDE_PROJECT_DIR=$w bash "$SRC/${GR:-guardrun.sh}" "$@" 2>&1; echo "rc=$?"
}

# Bugs: a guard that crashes or is missing refuses the call with no word of which guard failed or why, so the session
# cannot say what is wrong; a second failure of the same guard lets the session go on; a guard that answers (allows,
# rewrites, refuses) has its answer changed or counted as a failure. The same contract for the guard runner
# (t_guardrun, Stop hooks) and the dispatcher (t_dispatchrun, every card's PreToolUse guards).
t_guardrun() { local GR=guardrun.sh; guardfails; }
t_dispatchrun() { local GR=guard-dispatch.sh; guardfails; }
guardfails() {
  local d=$T/$CASE w out
  w=$d/wt; mkdir -p "$w"
  printf '%s\n' 'echo "first line" >&2; echo "crash.sh: cannot read its rules file" >&2; exit 1' > "$d/crash.sh"; chmod +x "$d/crash.sh"
  out=$(grcall "$w" 30 "'$d'/crash.sh")
  [ "$out" = $'conveyor: the guard crash.sh failed to run: it crashed with exit 1: crash.sh: cannot read its rules file. The call is refused.\nrc=2' ] \
    || fail "a crashed guard's refusal does not name it, its exit and its last error line: $out"
  [ "$(cat "$w.guardfail")" = $'crash.sh\tit crashed with exit 1: crash.sh: cannot read its rules file' ] || fail "the failure was not recorded: $(cat "$w.guardfail" 2>&1)"
  out=$(grcall "$w" 30 "'$d'/nosuch.sh")
  grep -q '^conveyor: the guard nosuch.sh failed to run: its file is missing (.*No such file or directory). The call is refused.$' <<<"$out" && [ "${out##*$'\n'}" = rc=2 ] \
    || fail "a missing guard's refusal does not say its file is missing: $out"
  # The second failure of one guard stops the session: Claude Code ends it on "continue": false, and the call is denied.
  out=$(grcall "$w" 30 "'$d'/crash.sh")
  # OpenCode and Codex (opencode/guard.sh) read only the deny's reason, so it names the guard as stopReason does.
  [ "${out##*$'\n'}" = rc=0 ] && jq -e '.continue == false and .hookSpecificOutput.permissionDecision == "deny"
      and (.stopReason | test("^conveyor: the guard crash.sh failed to run: it crashed with exit 1: .* the session stops and the card blocks[.]$"))
      and .hookSpecificOutput.permissionDecisionReason == .stopReason' <<<"${out%$'\n'*}" >/dev/null \
    || fail "a guard's second failure did not stop the session with its reason: $out"
  # A guard's own answers pass through, and are no failure.
  printf '%s\n' 'echo "refused: no" >&2; exit 2' > "$d/no.sh"; printf '%s\n' 'cat > /dev/null; echo "{\"x\":1}"' > "$d/yes.sh"; chmod +x "$d/no.sh" "$d/yes.sh"
  [ "$(grcall "$w" 30 "'$d'/no.sh")" = $'refused: no\nrc=2' ] && [ "$(grcall "$w" 30 "'$d'/yes.sh")" = $'{"x":1}\nrc=0' ] \
    && [ "$(wc -l < "$w.guardfail")" = 3 ] || fail "a guard's answer was changed or counted as a failure: $(grcall "$w" 30 "'$d'/no.sh") $(cat "$w.guardfail")"
}

# Bugs the dispatcher (guard-dispatch.sh, one process for a matcher group's guards) can have: a guard runs out of
# order, or gets another call than the one given; a passing call makes temporary files (its cost on every call); a
# guard after one that refused still runs, or the refusal carries an allowing guard's stderr; the JSON answers of two
# guards are printed one after the other, which Claude Code cannot read as one answer; two rewrites of one call let one
# win in silence. The mktemp stand-in on PATH records each call, then makes the file: guardrun.sh's calls show it works.
t_dispatchgroup() {
  local d=$T/$CASE in='{"tool_name":"Bash","tool_input":{"command":"ls"}}' out k
  mkdir -p "$d/wt" "$d/bin"
  printf '%s\n' "echo \"\$*\" >> '$d/mktemp.log'; exec $(command -v mktemp) \"\$@\"" > "$d/bin/mktemp"; chmod +x "$d/bin/mktemp"
  for k in 1 2 3; do printf '%s\n' "cat > '$d/got.$k'; echo $k >> '$d/order'; echo warn$k >&2" \
    "echo '{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"additionalContext\":\"note $k\"}}'" > "$d/a$k.sh"; done
  printf '%s\n' "cat > '$d/got.rw'; echo 'rw: new command' >&2; echo '{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"updatedInput\":{\"command\":\"ls -a\"}}}'" > "$d/rw.sh"
  printf '%s\n' 'echo "no: not this one" >&2; exit 2' > "$d/no.sh"
  printf '%s\n' 'echo "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"denied\"}}"' > "$d/deny.sh"
  gd() { printf '%s\n' "$in" | PATH=$d/bin:$PATH CLAUDE_PROJECT_DIR=$d/wt bash "$SRC/guard-dispatch.sh" "$@" 2> "$d/err"; echo "rc=$?"; }
  out=$(gd 5 "bash '$d/a1.sh'" 5 "bash '$d/a2.sh'" 5 "bash '$d/rw.sh'" 5 "bash '$d/a3.sh'")
  [ "$(paste -sd' ' "$d/order")" = '1 2 3' ] && cmp -s "$d/got.1" <(printf '%s\n' "$in") && cmp -s "$d/got.1" "$d/got.2" \
    && cmp -s "$d/got.1" "$d/got.rw" && cmp -s "$d/got.1" "$d/got.3" \
    || fail "the guards a1 a2 rw a3 did not each get the call $in, in order: $(cat "$d/order") $(cat "$d"/got.*)"
  [ ! -e "$d/mktemp.log" ] || fail "a passing call ($in, through a1 a2 rw a3) made temporary files: $(cat "$d/mktemp.log")"
  [ "${out##*$'\n'}" = rc=0 ] && jq -e '.hookSpecificOutput == {hookEventName: "PreToolUse", additionalContext: "note 1\nnote 2\nnote 3",
      updatedInput: {command: "ls -a"}}' <<<"${out%$'\n'*}" >/dev/null && [ "$(paste -sd' ' "$d/err")" = 'warn1 warn2 rw: new command warn3' ] \
    || fail "the answers of a1 a2 rw a3 to $in were not joined into one, with each guard's stderr: $out $(cat "$d/err")"
  printf '%s\n' "$in" | PATH=$d/bin:$PATH CLAUDE_PROJECT_DIR=$d/wt bash "$SRC/guardrun.sh" 5 "bash '$d/a1.sh'" > /dev/null 2>&1
  [ -s "$d/mktemp.log" ] || fail "the mktemp stand-in did not see guardrun.sh's temporary files, so it cannot show the dispatcher makes none"
  : > "$d/order"; out=$(gd 5 "bash '$d/a1.sh'" 5 "bash '$d/no.sh'" 5 "bash '$d/a2.sh'")
  [ "$out" = rc=2 ] && [ "$(cat "$d/err")" = 'no: not this one' ] && [ "$(cat "$d/order")" = 1 ] \
    || fail "the guard no.sh's refusal of $in was not passed alone, or a2 ran after it: $out $(cat "$d/err") order: $(cat "$d/order")"
  : > "$d/order"; out=$(gd 5 "bash '$d/deny.sh'" 5 "bash '$d/a1.sh'")
  [ "$out" = $'{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"denied"}}\nrc=0' ] && [ ! -s "$d/order" ] \
    || fail "the guard deny.sh's JSON deny of $in was not passed as it is, or a1 ran after it: $out order: $(cat "$d/order")"
  out=$(gd 5 "bash '$d/rw.sh'" 5 "bash '$d/a1.sh'" 5 "bash '$d/rw.sh'")
  [ "$out" = rc=2 ] && [ "$(cat "$d/err")" = 'conveyor: the guards rw.sh rw.sh each rewrote the call, and only one rewrite can run: the call is refused' ] \
    || fail "two rewrites of $in (rw.sh twice) were not refused with the refusal alone: $out $(cat "$d/err")"
  [ ! -e "$d/wt.guardfail" ] || fail "a guard's answer to $in was counted as a failure: $(cat "$d/wt.guardfail")"
  # Arguments it cannot read as <timeout> <command> pairs (none, a pair cut short, a timeout that is no number, a pair
  # with no command) refuse the call, never run fewer guards.
  : > "$d/order"
  for k in '' "5 \"bash '$d/a1.sh'\" 5" "x \"bash '$d/a1.sh'\"" "5 \"bash '$d/a1.sh'\" 5 ''"; do
    eval "set -- $k"; out=$(gd "$@")
    [ "$out" = rc=2 ] && grep -qx 'conveyor: the guard dispatcher was given no time-out or no hook command, so no guard ran: the call is refused' "$d/err" \
      && [ ! -s "$d/order" ] || fail "the dispatcher given the arguments [$k] for $in did not refuse the call before any guard ran: $out $(cat "$d/err") $(cat "$d/order")"
  done
}

# Bug: a Stop hook's second failure (lintstop.sh, run behind the runner) answers with a PreToolUse deny, an answer of
# another event, so Claude Code may not take its "continue": false and the session goes on. It stops the session with
# no deny; the guard gets the Stop input as it came.
t_guardstop() {
  local d=$T/$CASE in='{"hook_event_name":"Stop","stop_hook_active":false}' out
  mkdir -p "$d/wt"; printf '%s\n' "cat > '$d/got'; exit 1" > "$d/crash.sh"; chmod +x "$d/crash.sh"
  for _ in 1 2; do out=$(CLAUDE_PROJECT_DIR=$d/wt bash "$SRC/guardrun.sh" 30 "'$d'/crash.sh" <<<"$in" 2>&1); echo "rc=$?" >> "$d/rcs"; done
  [ "$(paste -sd' ' "$d/rcs")" = 'rc=2 rc=0' ] && [ "$(cat "$d/got")" = "$in" ] \
    && jq -e '.continue == false and (.stopReason | test("the session stops")) and has("hookSpecificOutput") == false' <<<"$out" >/dev/null \
    || fail "a Stop hook's second failure on input $in did not stop the session with no PreToolUse answer, or the hook did not get the input ($(cat "$d/got" 2>&1)): $(cat "$d/rcs") $out"
}

# Bug: a guard that hangs is ended by Claude Code with no word of which guard it was; the runner ends it at its own
# time-out and says so. The runner (t_guardtimeout) and the dispatcher (t_dispatchtimeout) alike.
t_guardtimeout() { local GR=guardrun.sh; guardhang; }
t_dispatchtimeout() { local GR=guard-dispatch.sh; guardhang; }
guardhang() {
  local d=$T/$CASE out start=$SECONDS
  mkdir -p "$d/wt"; echo 'exec sleep 30' > "$d/hang.sh"; chmod +x "$d/hang.sh" # sleep: a guard that hangs, ended by its 1 s time-out
  out=$(grcall "$d/wt" 1 "'$d'/hang.sh")
  [ "$out" = $'conveyor: the guard hang.sh failed to run: it ran past its 1s time-out. The call is refused.\nrc=2' ] && [ $((SECONDS - start)) -lt "$(loadlimit 10 30)" ] \
    || fail "a hung guard's refusal does not say it ran past its time-out, or came after $((SECONDS - start)) s (limit: 10 s times the load factor $CASE_LOAD, under the guard's 30 s hang): $out"
}

# Bug: a card session whose guard keeps crashing goes on with every call refused, and its card is not blocked, or is
# blocked with no word of the guard. The pack's crashing guard, marked blocking, runs behind the dispatcher in the card's
# settings (cardsettings()); the build stub runs it on two Bash calls as Claude Code runs a PreToolUse hook, then goes
# on as an OpenCode or Codex session does (they do not obey "continue": false); the session is ended at once, the card
# blocks naming the guard, and the snapshot's Needs you shows it.
t_guardblock() {
  local d=$T/$CASE c=c7-7 out r start
  setup '[]'; CARDS=$d/cards; mkdir -p "$CARDS"
  printf '%s\n' 'echo "crash.sh: cannot read its rules file" >&2; exit 1' > "$d/crash.sh"; chmod +x "$d/crash.sh"
  jq -n --arg c "$(printf "'%s'/crash.sh" "$d")" '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $c, onFailure: "block"}]}]}}' > "$R/.conveyor/hooks.json"
  git -C "$R" worktree add -q --detach "$CARDS/$c" refs/heads/main || fail "the card's worktree could not be made"
  landed 7 | jq -c --arg c "$c" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
  cat > "$STUB/build" <<'EOF'
h=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(test("crash"))' "$PWD.settings")
for i in 1 2; do echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | CLAUDE_PROJECT_DIR=$PWD sh -c "$h" > "$STUB/hook.$i" 2>&1; echo "rc=$?" >> "$STUB/hook.$i"; done
exec sleep 60 # sleep: a session that goes on after the second refusal, which the engine must end
EOF
  start=$SECONDS
  fx_in 'w=$CARDS/c7-7; cd "$R" && cardsettings "$w.settings" && began c7-7 7 build || { echo "began failed"; exit 1; }
    t=$(session "$w" "Build the issue."); rc=$?; [ $rc = 0 ] || block c7-7 7 "$w" "build: $t"; echo "step: $rc"'
  [ "$(tail -n 1 "$d/run.out")" = "step: 1" ] || fail "the session with a guard that failed twice did not fail: $(cat "$d/run.out")"
  [ $((SECONDS - start)) -lt "$(loadlimit 30 60)" ] \
    || fail "the session went on for $((SECONDS - start))s after its guard failed twice (limit: 30 s times the load factor $CASE_LOAD, under the session's 60 s)"
  # The failures are read once: a next session of the card starts with none of them.
  [ ! -e "$CARDS/$c.guardfail" ] || fail "the session left its guard failures for the next one: $(cat "$CARDS/$c.guardfail")"
  # The text the session sees on the first refusal names the guard and its error.
  [ "$(cat "$STUB/hook.1")" = $'conveyor: the guard crash.sh failed to run: it crashed with exit 1: crash.sh: cannot read its rules file. The call is refused.\nrc=2' ] \
    || fail "the first refusal does not name the guard and its error: $(cat "$STUB/hook.1" 2>&1)"
  r=$(st 'select(.step == "blocked") | .reason')
  [ "$r" = "build: guard crash.sh is failing: it crashed with exit 1: crash.sh: cannot read its rules file" ] || fail "the card was not blocked naming the guard and its error: $r $(cat "$d/run.out")"
  out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  jq -e '[.needsYou.blocked[] | select(.issue == 7) | .reason | test("guard crash.sh is failing")] == [true]' <<<"$out" >/dev/null \
    || fail "Needs you does not show the failing guard: $(jq -c '.needsYou.blocked' <<<"$out")"
}

# #1444 (R296). Bug it catches: guardrun.sh records a guard's second failure before it gives the session the refusal,
# and watch() ended the session at its first look that saw the record, so the session could be killed before it read
# that refusal. watch() (lib/session.sh) alone, on a stand-in session, as only its looks are under test: the record
# is there from the start, and the session reads the refusal (writes denied) between the first look (at LIVE, 1 s)
# and the second; it must still be ended, at that second look.
t_guardseen() {
  local d=$T/$CASE w=$T/$CASE/cards/c7-7; mkdir -p "$d/cards"
  printf 'crash.sh\tit crashed with exit 1\ncrash.sh\tit crashed with exit 1\n' > "$w.guardfail"
  ( . "$SRC/lib/portable.sh"; eval "$(sed -n '/^watch() {/,/^}/p' "$SRC/lib/session.sh")"
    # shellcheck disable=SC2034 # LIVE, STUCK and SESSION_STUCK are read by watch(), defined by the eval
    LIVE=1 STUCK=1200 SESSION_STUCK=600; { sleep 1.4; : > "$d/denied"; exec sleep 30; } > "$w.out" 2>&1 < /dev/null & # sleep: the session reads the refusal 1.4 s in, then goes on until it is ended
    watch $! "$w.out" "$w.live" build claude-sonnet-5-5; echo "rc=$?" ) > "$d/run.out" 2>&1
  [ -e "$d/denied" ] || fail "the session was ended before it read the refusal of the guard that failed twice (guardfail: crash.sh twice): $(cat "$d/run.out")"
  grep -qx 'rc=143' "$d/run.out" || fail "the session that read the refusal was not ended by watch() (guardfail: crash.sh twice): $(cat "$d/run.out")"
}

# R118. Bug it catches: the guard failures of a stalled try counted against the try that replaces it, as session1()
# cleared them once, before its stall-retry loop: one crash in the stalled try and one in the next made two, and the
# next try was ended and the card blocked for 'guard crash.sh is failing'. The build stub runs the crashing guard on
# one Bash call, as Claude Code runs a PreToolUse hook; its first try then stalls (no output, no change), and its
# second, after the one crash, changes a file and ends: the session succeeds.
t_guardstall() {
  local d=$T/$CASE c=c7-7
  setup '[]'; tune '.tunables.stuck = 2'; CARDS=$d/cards; mkdir -p "$CARDS"
  printf '%s\n' 'echo "crash.sh: cannot read its rules file" >&2; exit 1' > "$d/crash.sh"; chmod +x "$d/crash.sh"
  jq -n --arg c "$(printf "'%s'/crash.sh" "$d")" '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: $c, onFailure: "block"}]}]}}' > "$R/.conveyor/hooks.json"
  git -C "$R" worktree add -q --detach "$CARDS/$c" refs/heads/main || fail "the card's worktree could not be made"
  landed 7 | jq -c --arg c "$c" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
  cat > "$STUB/build" <<'EOF'
h=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(test("crash"))' "$PWD.settings")
n=$(wc -l < "$STUB/sessions")
echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | CLAUDE_PROJECT_DIR=$PWD sh -c "$h" > "$STUB/hook.$n" 2>&1; echo "rc=$?" >> "$STUB/hook.$n"
[ "$n" != 1 ] || sleep 60 # sleep: the first try stalls, and the engine ends it after stuck seconds
echo two >> a.txt
EOF
  fx_in 'w=$CARDS/c7-7; cd "$R" && cardsettings "$w.settings" && began c7-7 7 build || { echo "began failed"; exit 1; }
    t=$(session "$w" "Build the issue."); rc=$?; echo "$t"; echo "step: $rc"'
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -qx 'rc=2' "$STUB/hook.1" && grep -qx 'rc=2' "$STUB/hook.2" \
    || fail "the build did not run twice, each try refused once by the crashing guard on the Bash command 'ls' (payload {\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls\"}}): $(cat "$STUB/sessions" "$STUB"/hook.* 2>&1)"
  [ "$(tail -n 1 "$d/run.out")" = "step: 0" ] && ! grep -q 'is failing' "$d/run.out" \
    || fail "the try after a stall, with one guard crash of its own on the Bash command 'ls', did not succeed: $(cat "$d/run.out")"
}
