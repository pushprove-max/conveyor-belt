#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what each Claude session a card starts is launched with: the tools a builder is not given, and no
# auto memory in any session; --exclude-dynamic-system-prompt-sections and the other headless flags when the installed
# Claude Code has them; a build's --max-budget-usd, the card's dollars left; core.fsmonitor false for every git call of
# the engine and its sessions.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/warmfix.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh" # cxwarm: a warm Codex fix, for t_fixdeltacodexcompacted
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # usdline, usdcard, usdsession: a card's priced step lines and its session
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: a builder or fixer session was given the scheduling, messaging and orchestration tools (a headless run with
# a wakeup pending waits for it, even past its time limit); and card sessions loaded Claude Code's auto memory, notes
# carried from card to card; and a build, fix or rebase session was given NotebookEdit, which the card edit guards
# (matched on Edit|Write|MultiEdit) never see, so its edits passed them all. Each launcher (the build, which a fix also runs on, the Claude review, the judge, the
# pick's and the split's askmodel(), a test action) is called alone in the engine shell as `conveyor.sh run` loads it;
# the claude stub keeps, per call, the auto-memory setting it was given and its arguments.
t_sessionenv() {
  local out a
  setup "[$(issue 7 2026-01-01)]"
  # stub: one line per call, the session's auto-memory setting and its arguments; any call answers one result line.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; printf '%s\t%s\n' "${CLAUDE_CODE_DISABLE_AUTO_MEMORY:-unset}" "$*" >> "$STUB/calls"
echo '{"type":"result","is_error":false,"result":"F1 DECLINE: wrong","num_turns":1,"usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":2}}'
EOF
  chmod +x "$STUB/claude"; mkdir -p "$T/$CASE/cards"
  out=$( ( unset CLAUDE_CODE_DISABLE_AUTO_MEMORY; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && echo two >> "$w/a.txt" && git -C "$w" add a.txt || exit 1
    claude=$(command -v claude); for k in build review judge pick split testaction; do
      case $k in
        build) ( builder "$w" brief m medium "" claude ) ;;
        review) claudereview "$w" brief instructions m medium ;;
        judge) CALLSEAT='{"agent":"claude","model":"m","effort":"low"}' judgecall "$w" judge "F1 a finding" ;;
        pick) d=$(mktemp -d) && askmodel "$d" 60 low "" question ;;
        split) d=$(mktemp -d) && ASKSEAT=judge askmodel "$d" 60 low '{"judge":{"agent":"claude","model":"m"}}' question ;;
        testaction) mkdir -p "$CARDS/ta" "$TESTACTS" && tarun '{"id": "ta1", "cli": "claude", "model": "m", "effort": "low", "action": "explain"}' "$CARDS/ta" question ;;
      esac
      echo "$k $(wc -l < "$STUB/calls" 2>/dev/null || echo 0) $claude"
    done ) 2>&1 )
  # Each launcher made exactly one more claude call than the one before it.
  [ "$(grep -cE '^(build 1|review 2|judge 3|pick 4|split 5|testaction 6) ' <<<"$out")" = 6 ] \
    || fail "a launcher did not start exactly one claude session: $out $(cat "$STUB/calls" 2>&1)"
  [ "$(cut -f 1 "$STUB/calls" | sort -u)" = 1 ] || fail "a card session ran with auto memory on: $(cat "$STUB/calls")"
  a=$(sed -n 1p "$STUB/calls")
  for t in ScheduleWakeup CronCreate CronDelete CronList Monitor RemoteTrigger PushNotification SendMessage ListAgents Workflow Agent NotebookEdit; do
    [[ $a =~ --disallowedTools\ ([^ ]*) ]] && [[ ,${BASH_REMATCH[1]}, == *,$t,* ]] || fail "the builder is given $t: $a"
  done
  [[ $a != *WebFetch* && $a != *WebSearch* ]] || fail "the builder is not given WebFetch or WebSearch: $a"
}

# The build step of card c7 with core.fsmonitor true in main's config, and a git first on PATH that records, at each
# call, the core.fsmonitor and conveyor.kept its environment gives it; the builder's session runs git write-tree in the
# worktree, as a card's session does. With `kept`, the engine is started with GIT_CONFIG_COUNT=1 and the pair
# conveyor.kept=yes, as a user's environment can hold; else with no GIT_CONFIG_COUNT. The calls in
# $STUB/gitcfg (`session` or `engine`, then the two values), the engine's output in $T/$CASE/run.out.
gitcfgbuild() { # [kept]
  local real s; real=$(type -P git) || fail 'no git on PATH'
  setup "[$(issue 7 2026-01-01)]"
  git -C "$R" config core.fsmonitor true || fail "main's core.fsmonitor"
  fx_wt 'echo two >> a.txt' b.txt one # before the git stub: the fixture's own git calls are not recorded
  s=$(printf '#!/usr/bin/env bash\nprintf "%%s %%s %%s\\n" "${GITCALL:-engine}" "$(%q -C %q config --get core.fsmonitor)" "$(%q -C %q config --get conveyor.kept)" >> %q\nexec %q "$@"' \
    "$real" "$R" "$real" "$R" "$STUB/gitcfg" "$real")
  printf '%s\n' "$s" > "$STUB/git" # one line per git call: who made it (GITCALL), the config its environment gives; then the real git runs it
  s=$(printf '#!/usr/bin/env bash\ncat > /dev/null; GITCALL=session git write-tree > /dev/null\n%s' \
    "echo '{\"type\":\"result\",\"is_error\":false,\"result\":\"done\",\"num_turns\":1,\"usage\":{\"input_tokens\":3,\"output_tokens\":2}}'")
  # stub: the session runs a git call in its worktree, the call that hung behind a monitor daemon; then one result line.
  printf '%s\n' "$s" > "$STUB/claude"
  chmod +x "$STUB/git" "$STUB/claude"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  ( unset GIT_CONFIG_COUNT
    [ "${1-}" != kept ] || export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=conveyor.kept GIT_CONFIG_VALUE_0=yes
    fx_in '(cd "$FXWT" && builder "$FXWT" brief m medium "" claude)' )
  # The session's own git call must be recorded: a build that never reached it would show only the engine's calls.
  grep -q '^session ' "$STUB/gitcfg" 2> /dev/null \
    || fail "the build session's git write-tree was not recorded (${1:-no GIT_CONFIG_COUNT}): $(cat "$STUB/gitcfg" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a card's git calls read core.fsmonitor true from main's config, so each talks to a monitor daemon,
# and one hung a card's git write-tree for 44 minutes with no error.
t_gitnofsmonitor() {
  gitcfgbuild
  [ "$(cut -d ' ' -f 2- "$STUB/gitcfg" | sort -u)" = 'false ' ] \
    || fail "with core.fsmonitor true in main, a git call of the engine or the build session read another value: $(sort "$STUB/gitcfg" | uniq -c)"
}

# Bug it catches: the engine's pair replaces the GIT_CONFIG_* pairs the user started it with, so their key is lost.
t_gitnofsmonitorkept() {
  gitcfgbuild kept
  [ "$(cut -d ' ' -f 2- "$STUB/gitcfg" | sort -u)" = 'false yes' ] \
    || fail "with GIT_CONFIG_COUNT=1 (conveyor.kept=yes) given, a git call did not read core.fsmonitor false and conveyor.kept yes: $(sort "$STUB/gitcfg" | uniq -c)"
}

# Bugs it catches: a conveyor.sh started by another one (a card's command) adds the same pair again, so the count
# grows with each level; and a GIT_CONFIG_COUNT that is not a number, which git refuses on every call, taken as none.
t_gitnofsmonitornest() {
  local o
  setup '[]'
  o=$( ( export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=conveyor.kept GIT_CONFIG_VALUE_0=yes CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/conveyor.sh" state-dir > /dev/null || exit 1
    echo "$GIT_CONFIG_COUNT $GIT_CONFIG_KEY_0=$GIT_CONFIG_VALUE_0 $GIT_CONFIG_KEY_1=$GIT_CONFIG_VALUE_1 ${GIT_CONFIG_KEY_2-none}" ) 2>&1 )
  [ "$o" = '2 conveyor.kept=yes core.fsmonitor=false none' ] \
    || fail "conveyor.sh state-dir run twice with GIT_CONFIG_COUNT=1 (conveyor.kept=yes): want one pair added, got: $o"
  o=$(GIT_CONFIG_COUNT=x CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" state-dir 2>&1); RC=$?
  [ "$RC" = 1 ] && [[ $o == *'GIT_CONFIG_COUNT=x is not a count'* ]] \
    || fail "conveyor.sh state-dir with GIT_CONFIG_COUNT=x: want exit 1 and the count named, got exit $RC: $o"
}

# The rule Only the Test step runs tests reaches the card's command guard as CONVEYOR_TESTSTEPONLY, which builder()
# sets from the record the card started on (CARDCTL). Bugs it catches: with the rule on, the guard was not told, so the
# session's test commands still ran; or a 1 the loop's own shell inherited reached a card whose rule is off.
t_sessionteststep() {
  local out
  setup "[$(issue 7 2026-01-01)]"
  # stub: one line per call, the rule the session was given; any call answers one result line.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; echo "${CONVEYOR_TESTSTEPONLY:-unset}" >> "$STUB/calls"
echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":2}}'
EOF
  chmod +x "$STUB/claude"; mkdir -p "$T/$CASE/cards"
  out=$( ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_TESTSTEPONLY=1
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    ( CARDCTL='{"rules": {"teststeponly": false}}' builder "$w" brief m medium "" claude )
    ( CARDCTL='{"rules": {"teststeponly": true}}' builder "$w" brief m medium "" claude ) ) 2>&1 )
  [ "$(paste -sd ' ' "$STUB/calls" 2>/dev/null)" = '0 1' ] \
    || fail "the builder sessions (rule off, then on) were not given CONVEYOR_TESTSTEPONLY 0 then 1: $(cat "$STUB/calls" 2>&1) $out"
}

# The session's end reaches the card's command guard as CONVEYOR_DEADLINE: the time builder() started it plus
# BUILD_TIMEOUT, the timeout its CLI runs under. Bug it catches: the guard had no deadline, so a session started a
# `timeout 7000` run in a 3600 s session, waited on it, and its card blocked on "session failed (exit 124, ...)".
t_sessiondeadline() {
  local out t0 t1 d
  setup "[$(issue 7 2026-01-01)]"
  # stub: one line per call, the deadline the session was given; any call answers one result line.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; echo "${CONVEYOR_DEADLINE:-unset}" >> "$STUB/calls"
echo '{"type":"result","is_error":false,"result":"done","num_turns":1,"usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":2}}'
EOF
  chmod +x "$STUB/claude"; mkdir -p "$T/$CASE/cards"
  t0=$(date +%s)
  out=$( ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards CONVEYOR_DEADLINE=1
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" || exit 1
    ( BUILD_TIMEOUT=1234 builder "$w" brief m medium "" claude ) ) 2>&1 )
  t1=$(date +%s); d=$(cat "$STUB/calls" 2>/dev/null)
  [[ $d =~ ^[0-9]+$ ]] && [ "$d" -ge $((t0 + 1234)) ] && [ "$d" -le $((t1 + 1234)) ] \
    || fail "the builder session (BUILD_TIMEOUT 1234, started between $t0 and $t1) was given CONVEYOR_DEADLINE ${d:-none}, not its start plus 1234: $out"
}

# Bugs: a build or fix session (Claude, Codex or OpenCode) in a project with ast-grep installed could not run `ast-grep`
# by its bare name, as a card session loads no plugin, so its CLI puts no plugin bin/ on its PATH; or, with ast-grep not
# installed, the session's PATH changed. builder() (a fix runs on it too) is called alone in the engine shell, as
# `conveyor.sh run` loads it. ast-grep is the plugin's bin/ast-grep, which runs the Board's virtualenv's
# ($XDG_DATA_HOME): here a stand-in that says it ran and with what.
t_sessionast() {
  local d=$T/$CASE v a out
  setup "[$(issue 7 2026-01-01)]"
  v=$d/data/conveyor/board-venv/bin; mkdir -p "$v" "$d/bin" "$d/none" "$d/cards" || fail "the fixture folders could not be made"
  printf '#!/bin/sh\n[ "$1" != --version ] || exit 0\necho "ast-grep ran: $*"\n' > "$v/ast-grep" && chmod +x "$v/ast-grep" || fail "the ast-grep stand-in"
  for a in claude codex opencode; do
    # stub: each CLI the builder starts runs ast-grep by its bare name and keeps its name, what ast-grep printed and its PATH.
    # A --help call (codexcaps(), lib/control.sh, reads Codex's before its session starts) is no session: it keeps nothing.
    printf '#!/usr/bin/env bash\n[[ " $* " != *" --help "* ]] || exit 0\ncat > /dev/null\nprintf "%%s\\t%%s\\t%%s\\n" %s "$(ast-grep run -p x -l bash 2>&1 | head -n 1)" "$PATH" >> %q\n' "$a" "$d/calls" > "$d/bin/$a" \
      && chmod +x "$d/bin/$a" || fail "the $a stub could not be made"
  done
  out=$( ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$d/cards PATH=$d/bin:$PATH
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && echo '{}' > "$w.settings" || exit 1
    for x in "$d/data" "$d/none"; do
      export XDG_DATA_HOME=$x
      ( builder "$w" brief m medium "" claude ); ( builder "$w" brief x medium "" codex ); ( builder "$w" brief opencode:p/m "" "" opencode )
    done ) 2>&1 )
  [ "$(cut -f 1 "$d/calls" 2>/dev/null | paste -sd ' ' -)" = 'claude codex opencode claude codex opencode' ] \
    || fail "builder() with each CLI, ast-grep installed then not, did not start the six sessions: $(cat "$d/calls" 2>&1) $out"
  while IFS=$'\t' read -r a v _; do
    [ "$v" = 'ast-grep ran: run -p x -l bash' ] || fail "with ast-grep installed, a $a session's \`ast-grep run -p x -l bash\` printed: $v"
  done < <(head -n 3 "$d/calls")
  while IFS=$'\t' read -r a _ v; do
    [[ :$v: != *":${SRC%/*}/bin:"* ]] || fail "with ast-grep not installed (none under $d/none), a $a session's PATH has the plugin's bin/: $v"
  done < <(tail -n 3 "$d/calls")
}

# --exclude-dynamic-system-prompt-sections keeps each worktree's path and git status out of a Claude session's system
# prompt, so sessions in any card's worktree share the cached prefix (claudedyn(), lib/control.sh). dynlaunch: the help
# text given makes the claude stub's --help; the four Claude launchers (a Claude review, a Claude judge, a Claude test
# action, then a build in a shell of its own, as session1() starts it) run in one engine shell, as `conveyor.sh run`
# loads it. The stub keeps a line per call: "help", or the session's arguments; like an older Claude Code, it refuses
# a flag its help does not list, and keeps each flag it refused in $STUB/refused. With a third argument, askmodel()
# (lib/pick.sh) runs too, before the others.
dynlaunch() { # <the help text> [the CONVEYOR_CLAUDEDYN the engine shell starts with] [the CONVEYOR_CLAUDEHEADLESS it starts with]
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' "$1" > "$STUB/help"
  # stub: --help prints $STUB/help; a session refuses each flag that help does not list, as Claude Code does.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
[ "$1" != --help ] || { echo help >> "$STUB/calls"; cat "$STUB/help"; exit 0; }
echo "$*" >> "$STUB/calls"
for f in --exclude-dynamic-system-prompt-sections --disable-slash-commands --no-chrome --permission-prompts --max-budget-usd; do
  [[ " $* " != *" $f "* ]] || grep -q -- "$f " "$STUB/help" || { echo "$f" >> "$STUB/refused"; echo "error: unknown option '$f'" >&2; exit 1; }
done
echo '{"type":"result","is_error":false,"result":"F1 DECLINE: wrong","num_turns":1,"usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":2}}'
EOF
  chmod +x "$STUB/claude"; mkdir -p "$T/$CASE/cards"
  ( unset CONVEYOR_CLAUDEDYN CONVEYOR_CLAUDEHEADLESS; [ -z "${2:-}" ] || export CONVEYOR_CLAUDEDYN=$2; [ -z "${3:-}" ] || export CONVEYOR_CLAUDEHEADLESS=$3
    export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && echo two >> "$w/a.txt" && git -C "$w" add a.txt || exit 1
    # shellcheck disable=SC2034 # read by builder(), lib/session.sh
    USDLEFT=3.25 # the card's dollars left, as usdstop() (lib/records.sh) keeps them, for every launcher: only the build may pass them on
    # First, so no launcher before it has read the help: it gets the flags only if it reads them itself (claudedyn()).
    [ $# -lt 3 ] || { mkdir -p "$CARDS/ask" && askmodel "$CARDS/ask" 60 low "" question; }
    claudereview "$w" brief instructions m medium
    CALLSEAT='{"agent":"claude","model":"m","effort":"low"}' judgecall "$w" judge "F1 a finding"
    mkdir -p "$CARDS/ta" "$TESTACTS" && tarun '{"id": "ta1", "cli": "claude", "model": "m", "effort": "low", "action": "explain"}' "$CARDS/ta" question
    ( builder "$w" brief m medium "" claude ) ) > "$T/$CASE/out" 2>&1
}

# Bugs it catches: a build, Claude review, Claude judge or Claude test action ran without the flag on a Claude Code
# that has it, so no card reused another's cached system prompt; or each launcher read claude --help again (a stale
# answer, here a CONVEYOR_CLAUDEDYN that is neither 1 nor 0, is read again too).
t_sessiondyn() {
  local n
  dynlaunch $'Options:\n  --verbose  Override verbose mode\n  --exclude-dynamic-system-prompt-sections  Leave the dynamic sections out' stale
  [ "$(sed -n 1p "$STUB/calls" 2>/dev/null)" = help ] && [ "$(grep -cx help "$STUB/calls")" = 1 ] \
    || fail "the four launchers (CONVEYOR_CLAUDEDYN=stale) did not read claude --help exactly once, first: $(cat "$STUB/calls" 2>&1) $(cat "$T/$CASE/out")"
  n=$(grep -c -- ' --exclude-dynamic-system-prompt-sections\( \|$\)' "$STUB/calls")
  [ "$(grep -cvx help "$STUB/calls")" = 4 ] && [ "$n" = 4 ] \
    || fail "with a claude whose --help lists the flag, not each of the 4 sessions (review, judge, test action, build) was given it: $(cat "$STUB/calls" 2>&1) $(cat "$T/$CASE/out")"
}

# Bug it catches: an older Claude Code, whose --help does not list the flag (here it lists only a longer flag that
# starts with its name), was given it, and each session failed on an unknown option.
t_sessiondynold() {
  dynlaunch $'Options:\n  --verbose  Override verbose mode\n  --exclude-dynamic-system-prompt-sections-all  Another flag'
  [ "$(grep -cx help "$STUB/calls" 2>/dev/null)" = 1 ] && [ "$(grep -cvx help "$STUB/calls")" = 4 ] \
    || fail "with a claude whose --help lacks the flag, the help was not read once or the 4 sessions did not all start: $(cat "$STUB/calls" 2>&1) $(cat "$T/$CASE/out")"
  ! grep -q -- '--exclude-dynamic-system-prompt-sections\( \|$\)' "$STUB/calls" && ! grep -q 'unknown option' "$T/$CASE/out" \
    || fail "with a claude whose --help lacks the flag, a session was given it: $(cat "$STUB/calls") $(cat "$T/$CASE/out")"
}

# Bugs it catches: a build, Claude review, Claude judge, Claude test action or askmodel() ran headless without
# --disable-slash-commands and --no-chrome on a Claude Code that lists them (askmodel() first, so one that does not
# read the help itself has none to reuse); a Claude review or judge got no
# --permission-prompts none beside --permission-mode default, or another session got it; or a stale kept answer (here
# a CONVEYOR_CLAUDEHEADLESS of two digits, with CONVEYOR_CLAUDEDYN kept) did not read the help again; or the build
# was not given --max-budget-usd with the card's dollars left on a Claude Code that lists it, or another session was.
t_sessionheadless() {
  dynlaunch $'Options:\n  --disable-slash-commands  Disable all skills\n  --no-chrome  Disable Chrome\n  --permission-prompts <mode>  How to ask\n  --max-budget-usd <amount>  Stop at' 0 11
  [ "$(grep -cx help "$STUB/calls" 2>/dev/null)" = 1 ] && [ "$(grep -cvx help "$STUB/calls")" = 5 ] \
    || fail "dynlaunch with CONVEYOR_CLAUDEHEADLESS=11: the help was not read once or the 5 sessions (askmodel, review, judge, test action, build) did not all start: $(cat "$STUB/calls" 2>&1) $(cat "$T/$CASE/out")"
  [ "$(grep -c -- ' --disable-slash-commands\( \|$\)' "$STUB/calls")" = 5 ] && [ "$(grep -c -- ' --no-chrome\( \|$\)' "$STUB/calls")" = 5 ] \
    || fail "with a claude whose --help lists --disable-slash-commands and --no-chrome, not each of the 5 sessions was given both: $(cat "$STUB/calls")"
  # Each of the review's and the judge's lines (3 and 4, after the help and askmodel) has it: two sessions that have
  # it, one of them another, would pass a count alone.
  [ "$(grep -c -- '--permission-prompts' "$STUB/calls")" = 2 ] && [ "$(sed -n 3,4p "$STUB/calls" | grep -c -- '--permission-mode default --permission-prompts none ')" = 2 ] \
    || fail "with a claude whose --help lists --permission-prompts, the review and the judge (call lines 3 and 4) alone were not each given --permission-prompts none after --permission-mode default: $(cat "$STUB/calls")"
  [ "$(grep -c -- '--max-budget-usd' "$STUB/calls")" = 1 ] && tail -n 1 "$STUB/calls" | grep -q -- ' --max-budget-usd 3.25\( \|$\)' \
    || fail "with a claude whose --help lists --max-budget-usd and USDLEFT 3.25, the build (the last session) alone was not given --max-budget-usd 3.25: $(cat "$STUB/calls")"
}

# Bug it catches: an older Claude Code, whose --help lists only longer flags that start with these names, was given
# --disable-slash-commands, --no-chrome, --permission-prompts or (a build with card dollars left) --max-budget-usd,
# and each session failed on an unknown option.
t_sessionheadlessold() {
  dynlaunch $'Options:\n  --disable-slash-commands-all  Another\n  --no-chromes  Another\n  --permission-prompts-all  Another\n  --max-budget-usd-all  Another' 0 ''
  [ "$(grep -cx help "$STUB/calls" 2>/dev/null)" = 1 ] && [ "$(grep -cvx help "$STUB/calls")" = 5 ] \
    || fail "with a claude whose --help lacks the flags, the help was not read once or the 5 sessions did not all start: $(cat "$STUB/calls" 2>&1) $(cat "$T/$CASE/out")"
  # A flag last on its line ends with no space; a refusal the builder's err keeps never reaches the out file: the stub's own record has it.
  ! grep -q -- '--disable-slash-commands\( \|$\)\|--no-chrome\( \|$\)\|--permission-prompts\( \|$\)\|--max-budget-usd\( \|$\)' "$STUB/calls" \
    && [ ! -e "$STUB/refused" ] && ! grep -q 'unknown option' "$T/$CASE/out" \
    || fail "with a claude whose --help lacks the flags, a session was given one: $(cat "$STUB/calls") refused: $(cat "$STUB/refused" 2>&1) $(cat "$T/$CASE/out")"
}

# The --max-budget-usd of a build: card c7-7 of #7 runs its build through session() as card() starts it (usdstop(),
# lib/records.sh, then builder()), on a claude that takes the flag (CONVEYOR_CLAUDEHEADLESS's fourth digit), under the
# rules given and with the step lines the case wrote; the shared stub keeps the session's arguments in $STUB/sessions.
# Prints the flag's value, or nothing when the build was not given it; fails when no session started.
budgetbuild() { # <control rules ...>
  loop control rules "$@" >/dev/null || fail "the rules $* could not be set"
  CONVEYOR_CLAUDEHEADLESS=0001 usdsession 7 c7-7 build
  [ "$(grep -c . "$STUB/sessions" 2>/dev/null)" = 1 ] || fail "under $*, the build of c7-7 did not start one session: $(cat "$T/$CASE/run.out" 2>&1)"
  sed -n 's/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions"
}

# Bugs it catches: a build with cardusd on and no spend yet was given no cap, or not the whole limit; or the steps of
# another card of the same issue ($9 here) were taken from the card's dollars left.
t_budgetfull() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-8 7 build 9
  b=$(budgetbuild cardusd=5 issueusd=off) || exit 1
  [ "$b" = 5 ] || fail "cardusd 5, c7-7 spent nothing (c7-8 of #7 spent \$9): the build got --max-budget-usd '$b', not 5: $(cat "$STUB/sessions")"
}

# Bug it catches: the card's dollars left were not the limit less the sum of all its recorded steps (here two).
t_budgetleft() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 1.5; usdline c7-7 7 review 0.25
  b=$(budgetbuild cardusd=5 issueusd=off) || exit 1
  [ "$b" = 3.25 ] || fail "cardusd 5, c7-7 spent \$1.50 + \$0.25: the build got --max-budget-usd '$b', not 3.25: $(cat "$STUB/sessions")"
}

# Bug it catches: a card with less than $1 (USDFLOOR) left under its limit started a build capped at $0.50, a session
# sure to stop before its work was done, in place of being blocked at the limit before it started.
t_budgetfloor() {
  setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 4.8
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  CONVEYOR_CLAUDEHEADLESS=0001 usdsession 7 c7-7 build
  [ ! -s "$STUB/sessions" ] && [ "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" = 'build: stopped at the dollar limit of the card: it has $0.20 of $5 left, less than the $1 a session needs' ] \
    || fail "cardusd 5, c7-7 spent \$4.80: a session started or the block reason is not the \$1 floor's: $(cat "$STUB/sessions" 2>&1) $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the $1 floor read only the card limit, so a card with $9 of cardusd left whose issue had $0.50 of
# issueusd left started a session.
t_budgetissuefloor() {
  setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 1; usdline c7-8 7 build 2.5
  loop control rules cardusd=10 issueusd=4 >/dev/null || fail "the rules could not be set"
  CONVEYOR_CLAUDEHEADLESS=0001 usdsession 7 c7-7 build
  [ ! -s "$STUB/sessions" ] && [ "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" = 'build: stopped at the dollar limit of issue #7: its cards have $0.50 of $4 left, less than the $1 a session needs' ] \
    || fail "cardusd 10, issueusd 4, #7 spent \$3.50: a session started or the block reason is not the issue's \$1 floor: $(cat "$STUB/sessions" 2>&1) $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the cap read cardusd alone, so a card with $9 left of it got --max-budget-usd 9 though its issue had
# $1.50 left of issueusd (c7-8 of #7 spent $1.50 of it).
t_budgetissue() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 1; usdline c7-8 7 build 1.5
  b=$(budgetbuild cardusd=10 issueusd=4) || exit 1
  [ "$b" = 1.5 ] || fail "cardusd 10, issueusd 4, c7-7 spent \$1, #7 \$2.50: the build got --max-budget-usd '$b', not 1.5: $(cat "$STUB/sessions")"
}

# Bug it catches: an issue the owner raised the limit of (usdraise, `retry <issue> --usd`) had its build capped at the
# project rule cardusd (on here, at $10) in place of the raise.
t_budgetraise() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 1
  jq -c '.usdraise = {"7": 4}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the raise could not be written"
  b=$(budgetbuild cardusd=10 issueusd=off) || exit 1
  [ "$b" = 3 ] || fail "cardusd 10, #7 raised to \$4, c7-7 spent \$1: the build got --max-budget-usd '$b', not 3: $(cat "$STUB/sessions")"
}
# Bug it catches: the raise (usdraise) capped a build only when the rule cardusd was already on, so an issue the owner
# raised with cardusd and issueusd off had its build run with no cap.
t_budgetraiseoff() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 1
  jq -c '.usdraise = {"7": 4}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the raise could not be written"
  b=$(budgetbuild cardusd=off issueusd=off) || exit 1
  [ "$b" = 3 ] || fail "cardusd and issueusd off, #7 raised to \$4, c7-7 spent \$1: the build got --max-budget-usd '$b', not 3: $(cat "$STUB/sessions")"
}

# Bug it catches: a card one of whose steps has no price (its total not known) gave its build the whole limit, as if the
# steps that have a price ($4 here) had spent nothing.
t_budgetunpriced() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 4; USDMODEL=no-such-model usdline c7-7 7 review 1
  b=$(budgetbuild cardusd=5 issueusd=off) || exit 1
  [ "$b" = 1 ] || fail "cardusd 5, c7-7 spent \$4 priced and a review with no price: the build got --max-budget-usd '$b', not 1: $(cat "$STUB/sessions")"
}

# Bug it catches: a build try after one the model API refused got the cap the first try had, so it could spend again
# what the refused try spent ($2 here). Through session() and apitries(), as a card's build step runs its tries.
t_budgetretry() {
  local s; setup '[]'; usdcard 7 c7-7; tune '.tunables.apiPause = 0.02 | .prices = {m: {input: 0, output: 20, cacheRead: 0}}'
  # stub: the first try is refused after 100000 output tokens of model m ($2), with no session id, so the next try starts from nothing.
  cat > "$STUB/build" <<'EOT'
echo x >> "$STUB/calls"
[ "$(wc -l < "$STUB/calls")" != 1 ] || { echo '{"type":"result","is_error":true,"result":"Failed to authenticate. API Error: 403 Attention Required! | Cloudflare","usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100000}}'; exit 1; }
echo two >> a.txt
EOT
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  CONVEYOR_CLAUDEHEADLESS=0001 usdsession 7 c7-7 build
  s=$(sed -n 's/.* --max-budget-usd \([^ ]*\).*/\1/p' "$STUB/sessions" 2>/dev/null | paste -sd ' ')
  [ "$s" = '5 3' ] || fail "cardusd 5, a first try refused after \$2: the two tries got --max-budget-usd '$s', not '5 3': $(cat "$STUB/sessions" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: a build with cardusd off (an issue limit alone on) was given no cap, so it could spend past issueusd.
t_budgetoff() {
  local b; setup '[]'; usdcard 7 c7-7; usdline c7-7 7 build 1
  b=$(budgetbuild cardusd=off issueusd=8) || exit 1
  [ "$b" = 7 ] || fail "cardusd off, issueusd 8, #7 spent \$1: the build got --max-budget-usd '$b', not 7: $(cat "$STUB/sessions")"
}

# Bug it catches: a build step whose first try the model API refused read claude --help again for its second try, as
# apitries() runs each try of session1() in a subshell of its own: the answer is kept by session(), in the step's
# shell. Through session(), as a card's build step starts it; the shared stub runs each try, the first refused.
t_sessiondynretry() {
  setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  echo 1 > "$STUB/refuse"
  cat > "$STUB/build" <<'EOT'
[ "$(cat "$STUB/refuse")" = 0 ] || { echo 0 > "$STUB/refuse"
  echo '{"type":"result","is_error":true,"result":"Failed to authenticate. API Error: 403 Attention Required! | Cloudflare","usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}}'; exit 1; }
echo two >> a.txt
EOT
  mv "$STUB/claude" "$STUB/claude.shared"
  # stub: the shared stub's --help lists no flag and counts no call; this one does both, and passes any other call on.
  cat > "$STUB/claude" <<'EOT'
#!/usr/bin/env bash
[ "${1:-}" != --help ] || { echo help >> "$STUB/helps"; echo "  --exclude-dynamic-system-prompt-sections  Leave the dynamic sections out"; exit 0; }
exec "$STUB/claude.shared" "$@"
EOT
  chmod +x "$STUB/claude"
  fx_in 'unset CONVEYOR_CLAUDEDYN; session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=0 ] && [ "$(wc -l < "$STUB/sessions")" = 2 ] \
    || fail "session \"\$FXWT\" \"Build the issue.\" with its first try refused did not run 2 tries that built: $(cat "$STUB/sessions" "$T/$CASE/run.out" 2>&1)"
  [ "$(wc -l < "$STUB/helps" 2>/dev/null)" = 1 ] \
    || fail "session \"\$FXWT\" \"Build the issue.\" over 2 tries did not read claude --help exactly once: $(cat "$STUB/helps" 2>&1)"
  [ "$(grep -c -- ' --exclude-dynamic-system-prompt-sections\( \|$\)' "$STUB/sessions")" = 2 ] \
    || fail "session \"\$FXWT\" \"Build the issue.\": not both tries were given the flag: $(cat "$STUB/sessions")"
}

# Issue 2158: a test fix (step fix, seat testFix) resumes the card's last Claude session while its prompt cache is warm,
# as a review fix does (warmfix, helpers/warmfix.sh), and starts fresh in the same cases.
# Bug it catches: a test fix 100 s after a warm build started fresh (session1() resumed only on the fix seat), was told
# another prompt, its line lacks resumedFix, or <worktree>.claudelast still names the build, not the test fix.
t_warmtestfix() {
  WARMREC=1 warmfix 60000 'cl ".end -= 100"' 0 testFix
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a test fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  [ "$(cat "$STUB/brief")" = "the fix brief" ] || fail "the resumed test fix was not told the fix prompt: $(cat "$STUB/brief")"
  [ "$(jq -c '[.resumedFix, .resumed, .resumeLost]' "$T/$CASE/fix")" = '[true,null,null]' ] || fail "the resumed test fix's line has no resumedFix true: $(cat "$T/$CASE/fix")"
  warmrecok
  # A blank model would make the next fix on the same model start fresh: the model is the one the test fix ran on.
  local m; m=$(warmcall | sed -n 's/.*--model \([^ ]*\) .*/\1/p')
  [ -n "$m" ] || fail "the test fix's claude call names no --model: $(warmcall)"
  jq -e --arg m "$m" '.step == "fix" and .ctx == 60000 and .model == $m and .account == ""' "$T/$CASE/cards/c7.claudelast" > /dev/null \
    || fail "after the test fix on model $m and the default login, <worktree>.claudelast does not name the test fix's session, model and account: $(cat "$T/$CASE/cards/c7.claudelast" 2>&1)"
}
# Bug it catches: a test fix resumed a session whose cache had gone cold (older than FIXRESUMEAGE).
t_warmtestfixlate() {
  warmfix 60000 'cl ".end -= 300"' 0 testFix
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && [[ $(warmcall) != *--resume* ]] || fail "a test fix 300 s after the build resumed it: $(cat "$STUB/sessions")"
  [ "$(jq -c .resumedFix "$T/$CASE/fix")" = null ] || fail "a fresh test fix's line has resumedFix: $(cat "$T/$CASE/fix")"
}
# Bug it catches: a test fix resumed a session whose context is over FIXRESUMECTX.
t_warmtestfixbig() {
  warmfix 130000 'cl ".end -= 100"' 0 testFix
  [[ $(warmcall) != *--resume* ]] || fail "a test fix after a build of context 130000 resumed it: $(cat "$STUB/sessions")"
}
# Bug it catches: a test fix on a testFix seat of another model than the build's resumed the build's session, whose
# cache it cannot read: the control record gives the testFix seat its own model after the build.
t_warmtestfixmodel() {
  warmfix 60000 'cl ".end -= 100"; jq -cn --slurpfile c <(cat "$ST/control.json" 2>/dev/null) "(\$c[0] // {}) + {testFix: {model: \"claude-sonnet-5-5\"}}" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"' 0 testFix
  [[ $(warmcall 1) != *"--model claude-sonnet-5-5 "* ]] && [[ $(warmcall) == *"--model claude-sonnet-5-5 "* ]] && [[ $(warmcall) != *--resume* ]] \
    || fail "a test fix on another model than the build's resumed it, or the testFix seat's model was not the one set: $(cat "$STUB/sessions")"
}
# Bug it catches: a test fix on another account folder than the build's resumed the build's session, which that folder
# does not hold: the build ran on the default login, the test fix on the host file's account b (ACCT).
t_warmtestfixaccount() {
  warmfix 60000 'cl ".end -= 100"; mkdir -p "$T/$CASE/acctb"; HOST=$T/$CASE/host.json ACCT=b
    jq -cn --arg d "$T/$CASE/acctb" "{accounts: [{name: \"b\", configDir: \$d}]}" > "$HOST"' 0 testFix
  [[ $(warmcall 1) != *--resume* ]] && [[ $(warmcall) != *--resume* ]] && [ "$(wc -l < "$STUB/sessions")" = 2 ] \
    || fail "a test fix on another account than the build's resumed it: $(cat "$STUB/sessions")"
  # A blank account would make the next fix on account b start fresh: the test fix's own account folder is kept.
  jq -e --arg a "$T/$CASE/acctb" '.step == "fix" and .account == $a and (.model | length) > 0' "$T/$CASE/cards/c7.claudelast" > /dev/null \
    || fail "after the test fix on account b ($T/$CASE/acctb), <worktree>.claudelast does not name its account and model: $(cat "$T/$CASE/cards/c7.claudelast" 2>&1)"
}
# Bug it catches: a resumed test fix the CLI found no session for (no result event) failed the step, did not run once
# more fresh (fixlost()), or its line does not say resumeLost.
t_warmtestfixlost() {
  WARMREC=1 warmfix 60000 'cl ".end -= 100"; resumed "exit 0"' 0 testFix
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [[ $(warmcall 2) == *"--resume b1-2 "* ]] && [[ $(warmcall 3) != *--resume* ]] \
    || fail "a resumed test fix with no result did not run once more fresh: $(cat "$STUB/sessions")"
  [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the test fix line does not say its resume was lost: $(cat "$T/$CASE/fix")"
  warmrecok
}

# A warm-resumed fix (warmfix, helpers/warmfix.sh) whose own first answer reads <read> and writes <write> cache tokens;
# prints the fix step line's [resumedFix, cacheFirst] from the card records, after warmrecok checks the line. The
# result's totals are 1000 read and 300 written more than that first answer, so a line that took the totals is told apart.
warmfirst() { # <read> <write>
  WARMREC=1 warmfix 60000 'cl ".end -= 100"; jq -cn "{type: \"system\", subtype: \"init\", session_id: \"b1-2\"},
    {type: \"assistant\", session_id: \"b1-2\", message: {model: \"m\", usage: {input_tokens: 10, cache_read_input_tokens: '"$1"', cache_creation_input_tokens: '"$2"', output_tokens: 5}}},
    {type: \"result\", is_error: false, session_id: \"b1-2\", num_turns: 1, usage: {input_tokens: 10, cache_read_input_tokens: ('"$1"' + 1000), cache_creation_input_tokens: ('"$2"' + 300), output_tokens: 5}}" > "$STUB/claude-usage"'
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  warmrecok
  jq -c '[.resumedFix, .cacheFirst]' "$T/$CASE/fixrec"
}
# Issue 2596 (D2): a resumed fix's step line keeps its first turn's cache read and write (cacheFirst), so a resume that
# hit the warm cache and one that wrote it again are told apart; resumedFix is true on both. Two warm fixes run, each in
# its own folder: the case compares their two lines, which no single run can show.
# Bug it catches: the resumed fix's line, or its record in the card records, lost cacheFirst (or the record check refused it),
# so a cache hit and a cache rewrite both read only resumedFix true.
t_warmfixcachefirst() {
  local hit miss case=$CASE
  hit=$(CASE=$case/hit warmfirst 59000 500) || exit 1
  miss=$(CASE=$case/miss warmfirst 0 59500) || exit 1
  [ "$hit" = '[true,{"read":59000,"write":500}]' ] || fail "the resumed fix that read 59000 cache tokens and wrote 500 on its first turn recorded $hit"
  [ "$miss" = '[true,{"read":0,"write":59500}]' ] || fail "the resumed fix that read 0 cache tokens and wrote 59500 on its first turn recorded $miss"
}

# Issue 2596 (D1). Bug it catches: a Claude fix's step line or card record lost diag (SESSIONREAD: the init's tools, the non-core
# ones with their calls, compactions, tool result bytes, CLI version), the record check refused it, or the raw prompt (the one the fix
# was given, or a user event's), a command, tool output or reply reached the records.
t_sessiondiag() {
  DIAGSTREAM=$(jq -cn '{type: "system", subtype: "init", session_id: "b1-2", claude_code_version: "2.1.334", tools: ["Bash", "Read", "TodoWrite", "EnterPlanMode"]},
    {type: "user", message: {role: "user", content: [{type: "text", text: "SECRET-PROMPT"}]}}, {type: "assistant", session_id: "b1-2", message: {id: "a1", model: "m", content: [{type: "tool_use", id: "t1", name: "Bash", input: {command: "cat SECRET-CMD"}}, {type: "tool_use", id: "t2", name: "TodoWrite", input: {}}], usage: {input_tokens: 10, output_tokens: 5}}},
    {type: "user", message: {content: [{type: "tool_result", tool_use_id: "t1", content: "SECRET-OUTPUT"}, {type: "tool_result", tool_use_id: "t2", content: [{type: "text", text: "abc"}]}]}}, {type: "system", subtype: "compact_boundary"}, {type: "result", is_error: false, session_id: "b1-2", num_turns: 1, result: "SECRET-REPLY", usage: {input_tokens: 10, output_tokens: 5}}') \
    WARMREC=1 warmfix 60000 'cl ".end -= 100"; fixrun() { session1 "$1" "SECRET-BRIEF $2" "${@:3}"; }; printf "%s\n" "$DIAGSTREAM" > "$STUB/claude-usage"' # stub: the fix's stream: an init of four tools, a user prompt, Bash and TodoWrite called, results of 13 and 3 bytes, one compaction
  grep -q SECRET-BRIEF "$STUB/brief" || fail "the fix's claude call was not given the prompt the leak check looks for: $(cat "$STUB/brief")"
  warmrecok; local d; d=$(jq -c .diag "$T/$CASE/fixrec")
  [ "$d" = '{"toolsExposed":4,"toolsExtra":{"TodoWrite":1,"EnterPlanMode":0},"compactions":1,"toolOutMax":13,"toolOutBytes":16,"cli":"2.1.334"}' ] || fail "the fix of the stream $DIAGSTREAM recorded diag $d: $(cat "$T/$CASE/fixrec")"
  ! grep -q -e SECRET -e 'the fix brief' "$ST/cards.jsonl" || fail "the card records hold the fix's prompt, or the stream's prompt, command, tool output or reply text: $(grep -e SECRET -e 'the fix brief' "$ST/cards.jsonl")"
}

# Issue 2570 (D3): a review fix that resumes a warm session that did not compact is told only its delta (session1()'s
# <5>: What the review will check, the attempts record, FIX with FIXBACK and FIXCLASS, the findings), not the card
# prompt again; a fresh fix, a fix of a compacted session and the fresh try after a lost resume (fixlost()) are told
# the whole prompt.
# DELTARUN: warmfix's (and cxwarm's) fix call, the real cardfix() (lib/card.sh) on review finding E1 (with FIXBACK
# and FIXCLASS), its card prompt sprompt $DSP ("brief" when unset, the prompt the build was told); the review side (the
# findings, the willcheck section), the attempts record (APPROACH-ONE and JUDGE-ONE, an earlier round's approach and
# the judge's reason) and the steps after the session (mutsession(), checked()) are stubs. It fails when cardfix()
# does not go on to the next pass.
DELTARUN='attempts() { [ -z "$1" ] || printf "%s\n" "$ATTHEAD" APPROACH-ONE JUDGE-ONE "$ATTEND"; }
  fixrun() {
    local c=c7 n=7 br="" mode="" wt=$1 issue="{}" sprompt=${DSP:-brief} rline="{\"sameClass\":true}" ended="{}" res=NO-GO pass=1 rounds=0 rep=rep priv="" p1="" fixed=0 after="" go=""
    afterreview() { after=fix; }; reviewlines() { :; }; locked() { :; }; began() { :; }; numbered() { echo E1; }; fixlines() { echo "E1 a finding"; }; bugunlock() { :; }
    willcheck() { [ "$4" != times ] || echo "{}"; echo "# What the review will check"; }; again() { :; }; fixattempt() { :; }; rounded() { :; }; mutsession() { echo "$7"; }; checked() { printf "%s\n" "$7"; }
    cardfix; [ "$go" = next ]; }; '
# Fails when brief <file> is not the delta: the card prompt in it, or a part of the delta missing or out of order.
deltaok() { # <file> <what it was told on>
  [ "$(head -n 1 "$1")" = '# What the review will check' ] && ! grep -qx 'brief' "$1" && [ "$(tail -n 1 "$1")" = 'E1 a finding' ] \
    && grep -qx 'APPROACH-ONE' "$1" && grep -qx 'JUDGE-ONE' "$1" \
    && grep -q '^# Reviewer findings: fix these findings' "$1" && grep -q '^A finding came back after a fix round' "$1" && grep -q '^The last review found more of the same kind' "$1" \
    || fail "$2: the fix was not told the delta alone (willcheck, the attempts record, FIX, FIXBACK, FIXCLASS, the findings, no card prompt): $(cat "$1")"
}
# Fails when brief <file> is not the whole fix prompt: card prompt line <first> first, then willcheck, the attempts
# record with the judge's reason, FIX with FIXBACK and FIXCLASS, and the findings last; a fix told the card prompt
# alone, the delta alone, or the whole prompt less one of those parts, fails.
fullok() { # <file> <first> <what it was told on>
  [ "$(head -n 1 "$1")" = "$2" ] && grep -qx '# What the review will check' "$1" && grep -qx 'APPROACH-ONE' "$1" && grep -qx 'JUDGE-ONE' "$1" \
    && grep -q '^# Reviewer findings: fix these findings' "$1" && grep -q '^A finding came back after a fix round' "$1" && grep -q '^The last review found more of the same kind' "$1" \
    && [ "$(tail -n 1 "$1")" = 'E1 a finding' ] \
    || fail "$3: the fix was not told the whole prompt (card prompt '$2', willcheck, the attempts record with the judge's reason, FIX, FIXBACK, FIXCLASS, the findings): $(cat "$1")"
}
# Bug it catches: a fix that resumed a warm session that did not compact was told the card prompt again (the whole
# fixprompt()), or a delta that lacks the willcheck section, the attempts record with the judge's reasons, FIXBACK,
# FIXCLASS or the findings; or cardfix() did not give session() its delta; or claudelast() did not record that the
# build did not compact (compacted false).
t_fixdeltawarm() {
  warmfix 60000 'cl ".end -= 100"; jq -e ".compacted == false" "$w.claudelast" > /dev/null || exit 8; '"$DELTARUN"
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  deltaok "$STUB/brief" "a fix that resumed a build with no compaction"
}
# Bug it catches: a fix that resumed a session that compacted (a compact_boundary event in its output) was told the
# delta, though the session no longer holds the card prompt whole; or a later turn of that session that did not
# compact (an owner's answer, askowner(), resumes it with the answer alone) set its record back to compacted false.
t_fixdeltacompacted() {
  warmfix 60000 'cp "$w.out" "$w.out.turn"; jq -cn "{type: \"system\", subtype: \"compact_boundary\", compact_metadata: {trigger: \"auto\"}}" >> "$w.out"
    claudelast "$w" claude "$(jq -r .model "$w.claudelast")" "$(jq -r .account "$w.claudelast")" build "brief"
    mv "$w.out.turn" "$w.out"; claudelast "$w" claude "$(jq -r .model "$w.claudelast")" "$(jq -r .account "$w.claudelast")" build "The owner chose option 1"
    jq -e ".compacted == true" "$w.claudelast" > /dev/null || { echo "claudelast: $(cat "$w.claudelast")"; exit 8; }; '"$DELTARUN"
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a fix after a warm compacted build did not resume it: $(cat "$STUB/sessions")"
  fullok "$STUB/brief" brief "a fix that resumed a compacted session"
}
# Bug it catches: a Claude build that compacted, stalled and was resumed on the same session (session1()'s stall
# retry), whose resumed try did not compact, was recorded compacted false, as the resumed try's output replaced the
# one that showed the compaction; its warm fix was then told the delta. CPSTALL: the stub's fresh build prints an
# answer and a compact_boundary on session b1-2, then hangs until watch() ends it as stalled (STUCK 2).
CPSTALL='case " $* " in *" --resume "*) ;; *) jq -cn "{type: \"system\", subtype: \"init\", session_id: \"b1-2\"}, {type: \"assistant\", session_id: \"b1-2\", message: {model: \"m\", usage: {input_tokens: 10}}}, {type: \"system\", subtype: \"compact_boundary\", session_id: \"b1-2\"}"; exec sleep 30 ;; esac' # sleep: the fresh build prints nothing more until watch() ends it as stalled
t_fixdeltastallcompacted() {
  warmfix 60000 'STUCK=2; { printf "%s\n" '"$(printf %q "$CPSTALL")"'; cat "$STUB/build"; } > "$STUB/build.new" && mv "$STUB/build.new" "$STUB/build" # stub: a build that compacts and stalls, then resumes
    session1 "$w" brief build > /dev/null || exit 8
    jq -e ".compacted == true" "$w.claudelast" > /dev/null || { echo "claudelast after the stalled build: $(cat "$w.claudelast")"; exit 9; }; '"$DELTARUN"
  [[ $(warmcall 3) == *"--resume b1-2 "* ]] && [[ $(warmcall 4) == *"--resume b1-2 "* ]] || fail "the stalled build or the fix after it did not resume b1-2: $(cat "$STUB/sessions")"
  fullok "$STUB/brief" brief "a fix that resumed a build that compacted before its stall"
}
# Bug it catches: a fix of a retried card (its brief carries an earlier attempts section) that resumed a warm session
# that did not compact, whose earlier fix prompt replaced that section (attemptsin()), was told the whole prompt
# again, as the record's prompts did not hold the card prompt with its old section.
t_fixdeltaretried() {
  warmfix 60000 'DSP="brief
$ATTHEAD
OLD-ATTEMPT
$ATTEND"; '"$DELTARUN"'jq -c --arg t "$(fixprompt "$DSP" "E1 an earlier finding" "" k7)" ".end -= 100 | .told = \$t" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast"
    jq -e ".told | contains(\"OLD-ATTEMPT\") | not" "$w.claudelast" > /dev/null || exit 8; '
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a fix 100 s after the last fix did not resume it: $(cat "$STUB/sessions")"
  deltaok "$STUB/brief" "a fix of a retried card that resumed a session told its card prompt with a newer attempts section"
}
# Bug it catches: a fix that resumed a warm session told another card prompt than the one cardfix() has now (a
# main-red card's issue that changed during review, redbrief(); rules from newer code, switchcode()) was told the
# delta, so it never saw the new text.
t_fixdeltanewbrief() {
  warmfix 60000 'cl ".end -= 100"; '"$DELTARUN"'redbrief() { sprompt="brief 2"; }; '
  [[ $(warmcall) == *"--resume b1-2 "* ]] || fail "a fix 100 s after a build of context 60000 did not resume it: $(cat "$STUB/sessions")"
  fullok "$STUB/brief" 'brief 2' "a fix whose card prompt changed since the build"
}
# Bug it catches: a warm Codex fix whose thread compacted (a compacted line in the session file Codex keeps) was told
# the delta: claudelast() did not read the compaction from a Codex thread.
t_fixdeltacodexcompacted() {
  cxwarm 'jq -e ".compacted == false" "$w.claudelast" > /dev/null || exit 8
    echo "{\"type\":\"compacted\",\"payload\":{\"message\":\"\"}}" >> "$(cxroll th-1)"
    claudelast "$w" codex "$(jq -r .model "$w.claudelast")" "" build
    jq -e ".compacted == true" "$w.claudelast" > /dev/null || { echo "claudelast: $(cat "$w.claudelast")"; exit 8; }; '"$DELTARUN"
  [ "$RC" = 0 ] || fail "the Codex build or fix exited $RC: $(cat "$T/$CASE/run.out")"
  [[ $(sed -n 2p "$STUB/cx-calls") == *" resume th-1 "* ]] || fail "the warm Codex fix did not resume th-1: $(cat "$STUB/cx-calls")"
  fullok "$STUB/cx-brief" brief "a Codex fix that resumed a compacted thread"
}
# Bug it catches: a fresh fix (the last session's cache gone cold) was told the delta, with no card prompt at all.
t_fixdeltacold() {
  warmfix 60000 'cl ".end -= 300"; '"$DELTARUN"
  [[ $(warmcall) != *--resume* ]] || fail "a fix 300 s after the build resumed it: $(cat "$STUB/sessions")"
  fullok "$STUB/brief" brief "a fresh fix"
}
# Bug it catches: the fresh try after a lost resume (fixlost()) was told the delta again, with no card prompt, or the
# resumed try was not told the delta. The stub's resumed session keeps what it was told and gives no result.
t_fixdeltalost() {
  warmfix 60000 'cl ".end -= 100"; resumed "cp \"\$STUB/brief\" \"\$STUB/brief-resumed\"; exit 0"; '"$DELTARUN"
  [ "$(wc -l < "$STUB/sessions")" = 3 ] && [[ $(warmcall 2) == *"--resume b1-2 "* ]] && [[ $(warmcall 3) != *--resume* ]] \
    || fail "a resumed fix with no result did not run once more fresh: $(cat "$STUB/sessions")"
  deltaok "$STUB/brief-resumed" "the resumed try"
  fullok "$STUB/brief" brief "the fresh try after a lost resume"
}

# Issue 2597. Bug it catches: the start check of a Claude seat (startcheck()) loaded every built-in tool's schema, as it
# was given no --tools "", or lost its model, its account's folder or its retry through the fallback proxy with it. The
# stub fails the login on the subscription, as an expired one does, and answers through the proxy.
t_startchecktools() {
  setup '[]'; tune '.models.claudeProxy = {baseUrl: "http://192.0.2.1:4141", roles: {builder: "fallback", reviewer: "fallback"}}'
  export XDG_CONFIG_HOME=$T/$CASE/config; mkdir -p "$XDG_CONFIG_HOME/conveyor" "$T/$CASE/acct2"
  jq -cn --arg d "$T/$CASE/acct2" '{accounts: [{name: "second", configDir: $d}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY
  # stub: the shared claude stub logs neither an empty argument nor the route and account folder a call runs on
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; printf '%s|%s|%s\n' "${ANTHROPIC_BASE_URL:-subscription}" "${CLAUDE_CONFIG_DIR:-none}" "$(printf '%q ' "$@")" >> "$STUB/calls"
[ -n "${ANTHROPIC_BASE_URL:-}" ] || { echo '{"type":"result","is_error":true,"result":"OAuth session expired and could not be refreshed","num_turns":1}'; exit 1; }
echo OK
EOF
  chmod +x "$STUB/claude"
  local c='startcheck "{\"seat\": \"builder\", \"cli\": \"claude\", \"model\": \"m\", \"account\": \"second\"}"'
  fx_in "$c && echo checked"
  local a="|$T/$CASE/acct2|-p --model m --tools '' --setting-sources '' --strict-mcp-config --no-session-persistence "
  [ "$(cat "$STUB/calls" 2>/dev/null)" = "subscription$a"$'\n'"http://192.0.2.1:4141$a" ] && grep -qx checked "$T/$CASE/run.out" \
    || fail "$c on an expired login did not ask with --tools '' on model m and account second, then again through the proxy: $(cat "$STUB/calls" "$T/$CASE/run.out" 2>&1)"
}
