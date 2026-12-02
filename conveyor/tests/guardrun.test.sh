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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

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

# Bugs it catches: the build and fix step lines count guard refusals only as one total (stats.refused), with no word
# of which guard refused; the refusals of a stalled try are counted on the try that replaces it, as <worktree>.refusals
# is not cleared before each try; the refusals file or the step line holds a call's text; a name loses its script
# basename; a line that is not one guard name is counted; stats.refusedBy replaces stats.refused. Two stub PreToolUse
# guards run behind the dispatcher in the card's settings: deny-exit.sh refuses an rm with exit 2 and lets ls pass,
# deny-json.sh refuses with permissionDecision deny. The build's first try (3 refusals) stalls; its second has 2 rm
# refusals, 1 ls allowed, 1 deny and a stray line in the file; the fix after it has 1 rm refusal. checked() writes
# each step line, as cardbuild() and cardfix() call it.
t_guardrefusedby() {
  local d=$T/$CASE c=c7-7 f
  setup '[]'; tune '.tunables.stuck = 2'; CARDS=$d/cards; mkdir -p "$CARDS"
  printf '%s\n' 'grep -q "rm " && { echo "deny-exit.sh: no rm" >&2; exit 2; }; exit 0' > "$d/deny-exit.sh"
  printf '%s\n' 'cat > /dev/null; echo "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"no\"}}"' > "$d/deny-json.sh"
  chmod +x "$d/deny-exit.sh" "$d/deny-json.sh"
  jq -n --arg a "$(printf "'%s'/deny-exit.sh" "$d")" --arg b "$(printf "'%s'/deny-json.sh" "$d")" '{hooks: {PreToolUse: [
    {matcher: "Bash", hooks: [{type: "command", command: $a, onFailure: "block"}]},
    {matcher: "Edit", hooks: [{type: "command", command: $b, onFailure: "block"}]}]}}' > "$R/.conveyor/hooks.json"
  git -C "$R" worktree add -q --detach "$CARDS/$c" refs/heads/main || fail "the card's worktree could not be made"
  landed 7 | jq -c --arg c "$c" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
  # Each try's result names 4 permission denials, which stats.refused counts.
  echo '{"type":"result","is_error":false,"num_turns":1,"permission_denials":[{},{},{},{}],"usage":{"input_tokens":10,"cache_creation_input_tokens":20,"cache_read_input_tokens":970,"output_tokens":5}}' > "$STUB/claude-usage"
  cat > "$STUB/build" <<'EOF'
g() { jq -r --arg n "$1" '.hooks.PreToolUse[] | .hooks[].command | select(contains($n))' "$PWD.settings"; }
call() { printf '%s\n' "$2" | CLAUDE_PROJECT_DIR=$PWD sh -c "$(g "$1")" >> "$STUB/hooks" 2>&1; echo "rc=$?" >> "$STUB/hooks"; }
n=$(wc -l < "$STUB/sessions")
rm1='{"tool_name":"Bash","tool_input":{"command":"rm -rf /secret/path"}}'
if [ "$n" = 1 ]; then
  for _ in 1 2 3; do call deny-exit "$rm1"; done
  sleep 60 # sleep: the first try stalls, and the engine ends it after stuck seconds
fi
if [ "$n" = 2 ]; then
  call deny-exit "$rm1"; call deny-exit "$rm1"; call deny-exit '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
  call deny-json '{"tool_name":"Edit","tool_input":{"file_path":"/secret/path/a.txt"}}'
  cat "$PWD.refusals" > "$STUB/refusals.2" 2>&1
  echo 'not a name/x' >> "$PWD.refusals"
else
  call deny-exit "$rm1"
fi
echo "two $n" >> a.txt
EOF
  fx_in 'w=$CARDS/c7-7; cd "$R" && cardsettings "$w.settings" && began c7-7 7 build || { echo "began failed"; exit 1; }
    t=$(session "$w" "Build the issue.") || { echo "build: $t"; exit 2; }
    checked c7-7 7 "$w" "$(issue 7 2026-01-01)" "Build the issue." build "$t" || { echo "checked build failed"; exit 3; }
    t=$(session "$w" "Fix the findings." fix fix) || { echo "fix: $t"; exit 4; }
    checked c7-7 7 "$w" "$(issue 7 2026-01-01)" "Fix the findings." fix "$t" || { echo "checked fix failed"; exit 5; }'
  [ "$RC" = 0 ] || fail "the build and fix of c7-7 with guard refusals exited $RC: $(cat "$d/run.out")"
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [ "$(grep -c 'rc=2' "$STUB/hooks")" = 6 ] \
    || fail "the build did not run twice and the fix once, with 6 exit-2 refusals of deny-exit.sh on the Bash command 'rm -rf /secret/path': $(cat "$STUB/sessions" "$STUB/hooks" 2>&1)"
  # The file the guards wrote in the build's second try: its 3 names alone, none of the stalled try's 3, no call text.
  [ "$(cat "$STUB/refusals.2")" = $'deny-exit.sh\ndeny-exit.sh\ndeny-json.sh' ] \
    || fail "<worktree>.refusals after the second try's 2 refusals of 'rm -rf /secret/path' and 1 deny of the Edit of /secret/path/a.txt is not those guards' names alone: $(cat "$STUB/refusals.2")"
  f=$(st 'select(.step == "build")')
  jq -e '.stats.refusedBy == {"deny-exit.sh": 2, "deny-json.sh": 1} and .stats.refused == 4' <<<"$f" >/dev/null \
    || fail "the build line's stats are not refusedBy {deny-exit.sh: 2, deny-json.sh: 1} beside refused 4, for the last try's 2 refusals of 'rm -rf /secret/path', 1 deny of the Edit of /secret/path/a.txt and a stray line: $f"
  f=$(st 'select(.step == "fix")')
  jq -e '.stats.refusedBy == {"deny-exit.sh": 1} and .stats.refused == 4' <<<"$f" >/dev/null \
    || fail "the fix line's stats are not refusedBy {deny-exit.sh: 1} beside refused 4, for its 1 refusal of 'rm -rf /secret/path': $f"
  ! grep -q 'secret' "$ST/cards.jsonl" || fail "the card records hold the refused call's text (rm -rf /secret/path): $(grep secret "$ST/cards.jsonl")"
  [ ! -e "$CARDS/$c.refusals" ] || fail "the session left its refusals for the next one: $(cat "$CARDS/$c.refusals")"
}

# Bugs the dispatcher's fast-paths can have: a stock hook is still started on a call its own first check lets pass
# (the cost the fast-paths take off every call); a word or path its hook looks for is missed, so the hook is skipped;
# a pack's own hook is skipped; a call of a shape the dispatcher does not read (not JSON, two calls, a field of another
# type, a MultiEdit path per edit) skips a hook. The dispatcher runs from a copy of the engine whose stock hooks are
# stand-ins that log their names, so the log shows which hooks ran, in their order.
t_dispatchfast() {
  local d e h q got args=() base='bash-guardrails git-safety'
  local all="git-safety machine-service-guard adversarial-review-gate dependency-addition-guard ruling-cite-gate $base"
  # The folder as it lands (macOS's /var and /tmp are symlinks, and a path through one always runs the ruling gate).
  d=$(mkdir -p "$T/$CASE" && cd -P "$T/$CASE" && pwd) || fail "no case folder"
  e=$d/eng; mkdir -p "$e/conveyor/lib" "$e/.claude/hooks/lib" "$d/w/.claude/rules"
  cp "$SRC/guard-dispatch.sh" "$e/conveyor/" && cp "$SRC/lib/guardfail.sh" "$e/conveyor/lib/" || fail "the dispatcher could not be copied"
  : > "$e/.claude/hooks/lib/edit-payload.sh"; ln -s "$d/w/.claude/rules" "$d/w/link"
  q="'${e//\'/\'\\\'\'}'"
  for h in git-safety machine-service-guard adversarial-review-gate dependency-addition-guard ruling-cite-gate bash-guardrails; do
    printf '%s\n' "cat > /dev/null; printf '%s ' $h >> '$d/ran'" > "$e/.claude/hooks/$h.sh"; chmod +x "$e/.claude/hooks/$h.sh"
    args+=(5 "$q/.claude/hooks/$h.sh")
  done
  # The pack's own hook as a pack writes it: the stock file, but not the stock command, so it always runs.
  args+=(5 '"$CLAUDE_PROJECT_DIR"/.claude/hooks/git-safety.sh')
  dfast() { # <call> <the hooks that must run, in order> [<dispatcher path, from $e>]
    rm -f "$d/ran"; printf '%s' "$1" | (cd "$e" && CLAUDE_PROJECT_DIR=$e bash "${3:-$e/conveyor/guard-dispatch.sh}" "${args[@]}" > /dev/null 2>&1)
    got=$(cat "$d/ran" 2>/dev/null); [ "$got" = "$2 " ] || fail "the dispatcher given the call $1 ran the hooks [$got], not [$2]"
  }
  dbash() { jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}'; }
  dedit() { jq -cn --arg f "$1" '{tool_name: "Edit", tool_input: {file_path: $f, old_string: "a", new_string: "b"}}'; }
  dfast "$(dbash 'ls -la')" "$base"
  dfast "$(dbash 'echo hi && cat README.md | head -n 3')" "$base"
  dfast "$(dbash 'git status')" "git-safety $base"
  dfast "$(dbash "cat .g'i't/HEAD")" "git-safety $base"
  dfast "$(dbash "sys'temctl' --user status x")" "machine-service-guard $base"
  dfast "$(dbash 'echo $HOME \n')" "machine-service-guard $base"
  dfast "$(dbash 'bash ./dep"loy".sh')" "adversarial-review-gate $base"
  dfast "$(dbash 'pnpm add x')" "dependency-addition-guard $base"
  dfast "$(dbash 'python3 -m pip list')" "dependency-addition-guard $base"
  dfast "$(dbash 'uvx ruff')" "dependency-addition-guard $base"
  dfast "$(dbash 'y\arn')" "dependency-addition-guard $base"
  dfast "$(dedit "$d/w/src/a.js")" "$base"
  dfast "$(jq -cn --arg f "$d/w/a.js" '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: [{old_string: "a", new_string: "b"}]}}')" "$base"
  dfast "$(dedit "$d/w/package.json")" "dependency-addition-guard $base"
  dfast "$(dedit "$d/w/requirements-dev.txt")" "dependency-addition-guard $base"
  dfast "$(dedit "$d/w/pyproject.toml")" "dependency-addition-guard $base"
  dfast "$(dedit a.md)" "ruling-cite-gate $base"
  dfast "$(dedit "$d/w/.claude/rules/a.md")" "ruling-cite-gate $base"
  dfast "$(dedit "$d/w/link/a.md")" "ruling-cite-gate $base"
  dfast "$(dedit "$d/w/src/../a.md")" "ruling-cite-gate $base"
  # Shapes it does not read run every hook: none, not JSON, two calls (a hook reads both), not an object, no tool_input,
  # no tool_name, a command that is no string or holds a NUL, an edit that names its own path.
  for h in '' 'not json' '{"tool_name":"Bash","tool_input":{"command":"ls"}} {"tool_name":"Bash","tool_input":{"command":"git push -f"}}' \
    '[]' '{"tool_name":"Bash"}' '{"tool_input":{"command":"ls"}}' '{"tool_name":"Bash","tool_input":{"command":7}}' \
    '{"tool_name":"Bash","tool_input":{"command":"ls\u0000git push -f"}}' \
    '{"tool_name":"MultiEdit","tool_input":{"file_path":"/x/a.js","edits":[{"file_path":"/x/package.json","old_string":"a","new_string":"b"}]}}'; do
    dfast "$h" "$all"
  done
  # A dispatcher not run by its absolute path cannot tell its checkout's hooks, and a ruling gate with no
  # lib/edit-payload.sh refuses every edit: each hook runs.
  dfast "$(dbash 'ls')" "$all" conveyor/guard-dispatch.sh
  rm "$e/.claude/hooks/lib/edit-payload.sh"
  dfast "$(dedit "$d/w/src/a.js")" "ruling-cite-gate $base"
}

# Bug: a fast-path skips a stock hook on a call that hook refuses. Each call below is one its real hook refuses, in
# shapes that slip past a plain word match (quotes, a $'...' escape, a symlink or .. into .claude/rules); behind the
# dispatcher, as cardsettings() writes the stock command, the call must still be refused.
t_dispatchnoskip() {
  local d=$T/$CASE root=${SRC%/*} q h k a j out
  mkdir -p "$d/.claude/rules" "$d/m"; ln -s "$d/.claude/rules" "$d/link"; echo '{"dependencies":{}}' > "$d/m/package.json"
  q="'${root//\'/\'\\\'\'}'"
  while IFS='|' read -r h k a; do
    if [ "$k" = bash ]; then j=$(jq -cn --arg c "$a" --arg d "$d" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}')
    else j=$(jq -cn --arg f "$d/$k" --arg n "$a" --arg d "$d" '{tool_name: "Edit", tool_input: {file_path: $f, old_string: "", new_string: $n}, cwd: $d}'); fi
    out=$(cd "$d" && printf '%s' "$j" | CONVEYOR_HOOK_FIRE_LOG=$d/fire.jsonl CLAUDE_PROJECT_DIR=$d bash "$SRC/guard-dispatch.sh" 30 "$q/.claude/hooks/$h.sh" 2>&1; echo "rc=$?")
    [ "${out##*$'\n'}" = rc=2 ] || fail "the stock hook $h.sh behind the dispatcher did not refuse the call $j, which it refuses: $out"
  done <<'EOF'
git-safety|bash|git reset --hard
git-safety|bash|g'i't reset --hard HEAD~1
git-safety|bash|cd x && "git" clean -fdx
machine-service-guard|bash|systemctl --user restart conveyor-machine.service
machine-service-guard|bash|system'ctl' --user stop conveyor"-"machine
machine-service-guard|bash|ssh h $'systemct\x6c --user restart conveyor-machine'
adversarial-review-gate|bash|bash deploy.sh
adversarial-review-gate|bash|./de"ploy".sh
dependency-addition-guard|bash|npm install lodash
dependency-addition-guard|bash|cd web && npm i left-pad
dependency-addition-guard|bash|pip install requests
dependency-addition-guard|bash|uv add httpx
dependency-addition-guard|bash|yarn add react
dependency-addition-guard|m/package.json|"lodash": "1",
ruling-cite-gate|.claude/rules/a.md|as ruled ruling:20260101T000000-made-up
ruling-cite-gate|link/a.md|as ruled ruling:20260101T000000-made-up
ruling-cite-gate|m/../.claude/rules/b.md|as ruled ruling:20260101T000000-made-up
EOF
}

# gdjq [NAME=value ...]: a Bash call of `ls` through the dispatcher, with the loader's names the run inherits taken out
# (shaccel_env) and the pairs given set, /usr/bin first on PATH (where the jq builtin runs jq itself) and a gcc before
# it that records each run in $d/bin/gcc.ran; the guards: the stock git-safety.sh (its fast-path parses the call) and
# twice $d/hook.sh, which answers in JSON with its own jq: what jq is in its bash and its CONVEYOR_SH_ACCEL_CACHED_ONLY.
# Prints the dispatcher's stdout, its stderr, then rc=<exit>. The builtin logs each filter it compiles to $d/jq.log.
gdjq() {
  local root=${SRC%/*} q
  q="'${root//\'/\'\\\'\'}'"
  mkdir -p "$d/bin" "$d/wt" && printf '#!/bin/sh\necho "$*" >> "$0.ran"; exit 1\n' > "$d/bin/gcc" && chmod +x "$d/bin/gcc" || fail "the fixture could not be made"
  cat > "$d/hook.sh" <<'EOF' && chmod +x "$d/hook.sh" || fail "the fixture could not be made"
jq -cn --arg a "jq $(type -t jq), cached-only ${CONVEYOR_SH_ACCEL_CACHED_ONLY:-}" '{hookSpecificOutput: {hookEventName: "PreToolUse", additionalContext: $a}}'
EOF
  echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | shaccel_env "PATH=$d/bin:/usr/bin:$PATH" "CONVEYOR_SH_ACCEL_JQ_LOG=$d/jq.log" "CLAUDE_PROJECT_DIR=$d/wt" "$@" \
    bash "$SRC/guard-dispatch.sh" 30 "$q/.claude/hooks/git-safety.sh" 30 "'$d'/hook.sh" 30 "'$d'/hook.sh" 2>&1
  echo "rc=$?"
}

# Bug caught (issue 2116): with the jq builtin's build in the cache, the dispatcher or a bash guard it runs still starts
# the jq program for its calls (a process start each), or the guard's bash can compile the builtins (no
# CONVEYOR_SH_ACCEL_CACHED_ONLY), or a hook call runs gcc. Each jq call of the dispatcher on this call (the fast-path's
# parse, the answers' kinds, the rewrite check, the join) and the guards' own must be in the builtin's log of compiles.
t_dispatchjqhit() {
  shaccel_host && [ -x /usr/bin/jq ] || return 0
  local d=$T/$CASE out f
  shaccel_env XDG_CACHE_HOME=$T/shaccel-cache bash "$SRC/tools/sh-accel/load.sh" || fail "the builtins could not be built"
  out=$(gdjq "XDG_CACHE_HOME=$T/shaccel-cache")
  [ "$out" = '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"jq builtin, cached-only 1\njq builtin, cached-only 1"}}
rc=0' ] || fail "a Bash call of ls through git-safety.sh and two JSON guards, with the build in the cache: not one joined answer from two guards that ran jq as a builtin with cached-only on: $out"
  for f in 'def str($k)' 'if length == 1 and (.[0] | type) == "object"' '.hookSpecificOutput.updatedInput != null' 'def join2(f)' '{hookSpecificOutput: {hookEventName'; do
    grep -qF "compile $f" "$d/jq.log" || fail "a Bash call of ls through git-safety.sh and two JSON guards, with the build in the cache: the jq filter '$f' did not run in the builtin; its log: $(cat "$d/jq.log" 2>&1)"
  done
  [ ! -e "$d/bin/gcc.ran" ] || fail "a Bash call of ls through the dispatcher, with the build in the cache, ran gcc: $(cat "$d/bin/gcc.ran")"
}

# Bug caught (issue 2116): with no build in the cache, a hook call compiles one (gcc on every call that finds none), or
# fails, or its failure is counted against a guard (<worktree>.guardfail), where each jq call must run the jq program.
t_dispatchjqmiss() {
  local d=$T/$CASE out
  out=$(gdjq "XDG_CACHE_HOME=$d/cache")
  [ "$out" = '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"jq file, cached-only \njq file, cached-only "}}
rc=0' ] || fail "a Bash call of ls through git-safety.sh and two JSON guards, with no build in the cache: not one joined answer from two guards that ran the jq program: $out"
  [ ! -e "$d/bin/gcc.ran" ] && [ ! -e "$d/cache" ] && [ ! -e "$d/wt.guardfail" ] \
    || fail "a Bash call of ls through the dispatcher, with no build in the cache, ran gcc ($(cat "$d/bin/gcc.ran" 2>&1)), made the cache folder ($(ls -R "$d/cache" 2>&1)) or recorded a guard failure ($(cat "$d/wt.guardfail" 2>&1))"
}

# Bug caught (issue 2116): a build in the cache that bash cannot load (a bad file, here at the cached name and named by
# CONVEYOR_SH_ACCEL_SO too) makes the hook call compile another, fail, or record a guard failure, where each jq call
# must run the jq program.
t_dispatchjqbad() {
  local d=$T/$CASE out sum so
  [[ ${OSTYPE:-} == linux* ]] || return 0
  sum=$(p_sha256 < "$SRC/tools/sh-accel/conveyor_builtins.c") || fail "the C file could not be hashed"
  so=$d/cache/conveyor/builtins-$HOSTTYPE-bash${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}-${sum:0:16}.so
  mkdir -p "${so%/*}" && echo 'not a shared object' > "$so" || fail "the fixture could not be made"
  out=$(gdjq "XDG_CACHE_HOME=$d/cache" "CONVEYOR_SH_ACCEL_SO=$so")
  [ "$out" = '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"jq file, cached-only \njq file, cached-only "}}
rc=0' ] || fail "a Bash call of ls through git-safety.sh and two JSON guards, with a bad build at $so: not one joined answer from two guards that ran the jq program: $out"
  [ ! -e "$d/bin/gcc.ran" ] && [ ! -e "$d/wt.guardfail" ] && [ "$(ls -A "${so%/*}")" = "${so##*/}" ] \
    || fail "a Bash call of ls through the dispatcher, with a bad build at $so, ran gcc ($(cat "$d/bin/gcc.ran" 2>&1)), recorded a guard failure ($(cat "$d/wt.guardfail" 2>&1)) or wrote to the cache ($(ls -A "${so%/*}"))"
}
