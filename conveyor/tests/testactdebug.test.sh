#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the test actions' debug run (lib/testdebug.sh): `testaction debug <test file> <case> <cli>:<model>:<effort>...`
# starts 1 to 3 root-cause debuggers of one case, each in a writable worktree of main of its own. Their fixture is
# tdsetup here, on testaction.test.sh's tasetup and tarec. And what the Tests page's Judge is told of a run by hand.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"

# The setup of a debug run: tasetup's main, its tests/x.test.sh with two cases, one and two, a t_three() only in
# the text of a heredoc, a helper teststep(), a t_keep_one() and a t_inner() inside a function, its tests/z.test.sh
# with no t_ case, only a function testalone(), its tests/w.test.bats with the case "bats one" and a helper t_bats(),
# its tests/f, a and d.test.sh that select their cases from a list of their own, tests/u, m, v and s.test.sh whose
# selection cannot be read (its SEL line names another list, it has no list, its list is on two lines, it has two SEL lines), its tests/y.test.mjs with the case "Queue: one", the cases "Queue: a waits" and "Queue: b
# waits" of one template, "Release: a ends" and "Release: b ends" of a loop whose rows hold a regular expression with
# an apostrophe, "Plan: ${k} works", whose k comes from Object.entries() of a PLANS it never defines, "Row: ${words}
# shows" of a loop over a const ROW of two rows and a comment line, "Kind: ${kind} plan" of Object.entries() of a
# const KINDS, "More: ${m} runs" of a const MORE that a push() changes, "${A.name}: partial_line_waits" of a loop over
# ADAPTERS, two consts that adapter() makes, each call on three lines as the real Board test files write them, "${p.id}: refresh" of a const PANELS of objects, and three templates of
# objects whose member cannot be read: "${o.id}: spread" (a ...spread), "${s.id}: set" (SET[0].id is set) and
# "${M.name}: made" (a method of maker()'s object sets this.name); and the pack's test.fileCommand $STUB/td-file, a
# runner that runs the cases its run list
# (CONVEYOR_TEST_RERUN) names of the file, or every case when it names none, each case writing its name to
# $STUB/td-ran.<the worktree's name> (of y.test.mjs, the names the list gives). claude and codex
# are one debugger, $STUB/td-cli: it keeps its CLI and arguments ($STUB/td-args.<id>), its prompt ($STUB/td-prompt.<id>),
# where it runs and whether it can write there ($STUB/td-where.<id>); runs the command its prompt names to run the case
# alone; writes fix.txt; waits for $STUB/td-go; and ends with a report in its CLI's output form.
tdsetup() {
  tasetup
  printf '%s\n' 't_one() { echo one; }' 't_two() { echo two; }' 'fixture() {' "  cat <<'EOF'" 't_three() { echo three; }' 'EOF' '}' \
    'teststep() { :; }' 't_keep_one() { :; }' 'stand() {' '  t_inner() { :; }' '}' > "$R/tests/x.test.sh" \
    && printf '%s\n' 'testalone() { :; }' > "$R/tests/z.test.sh" && printf '%s\n' '@test "bats one" {' '  :' '}' 't_bats() { :; }' > "$R/tests/w.test.bats" \
    && printf '%s\n' 't_keep_one() { :; }' 't_two() { :; }' 't_extra_one() { :; }' 'cases=(keep_one two)' \
      'SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }' > "$R/tests/f.test.sh" \
    && printf '%s\n' 't_one_a() { :; }' 'ALL="one_a"' 'SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }' > "$R/tests/a.test.sh" \
    && printf '%s\n' 't_all_of() { :; }' 'teststep() { :; }' "cases=\$(declare -F | sed -n 's/^declare -f t_//p')" \
      'SEL=${CONVEYOR_SHELL_TEST_CASE:-$cases}; SEL=${SEL//,/ }' > "$R/tests/d.test.sh" \
    && printf '%s\n' 't_one() { :; }' 'SEL=${CONVEYOR_SHELL_TEST_CASE:-${*:-$ALL}}; SEL=${SEL//,/ }' > "$R/tests/u.test.sh" \
    && printf '%s\n' 't_one() { :; }' 'SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }' > "$R/tests/m.test.sh" \
    && printf '%s\n' 't_one() { :; }' 'ALL="one"' 'ALL="one"' 'SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }' > "$R/tests/v.test.sh" \
    && printf '%s\n' 't_one() { :; }' 'ALL="one"' 'SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }' 'SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }' > "$R/tests/s.test.sh" \
    && printf '%s\n' "test('Queue: one', () => {});" "for (const n of ['a', 'b']) {" '  test(`Queue: ${n} waits`, () => {});' '}' \
      "for (const [n, want] of [['a', /it's/], ['b', /x/]]) {" '  test(`Release: ${n} ends`, () => {});' '}' \
      'for (const [k] of Object.entries(PLANS)) {' '  test(`Plan: ${k} works`, () => {});' '}' \
      'const ROW = [' "  ['judge', 'Judge this test']," "  // a row's comment" "  ['run', 'Run it']," '];' \
      'for (const [how, words] of ROW) {' '  test(`Row: ${words} shows`, () => {});' '}' \
      "const KINDS = { report: [1, /x/], 'wrap all': [2, /it's/] };" 'for (const [kind, [n, re]] of Object.entries(KINDS)) {' \
      '  test(`Kind: ${kind} plan`, () => {});' '}' \
      "const MORE = ['a'];" "MORE.push('b');" 'for (const m of MORE) {' '  test(`More: ${m} runs`, () => {});' '}' \
      'function adapter(name, dir) {' '  return {' '    name, dir: dir,' '    setup(t) { return this.dir + t; },' '  };' '}' \
      "const claude = adapter('claude', 'p', (id) => JSON.stringify({" '  type: id,' '}));' \
      "const codex = adapter('codex', 'q', (id) => JSON.stringify({" '  type: id,' "}) + 'x');" 'const ADAPTERS = [claude, codex];' \
      'for (const A of ADAPTERS) {' '  test(`${A.name}: partial_line_waits`, () => {});' '}' \
      "const PANELS = [" "  { id: 'belt', rows: (b) => b.x }," "  { id: 'needs', opts: {} }," '];' \
      'for (const p of PANELS) {' '  test(`${p.id}: refresh`, () => {});' '}' \
      "const SPREAD = [{ id: 'one', ...base }];" 'for (const o of SPREAD) {' '  test(`${o.id}: spread`, () => {});' '}' \
      "const SET = [{ id: 'a' }];" "SET[0].id = 'b';" 'for (const s of SET) {' '  test(`${s.id}: set`, () => {});' '}' \
      'function maker(name) {' '  return {' "    name, rename() { this.name = 'z'; }," '  };' '}' \
      "const made = maker('made');" 'for (const M of [made]) {' '  test(`${M.name}: made`, () => {});' '}' > "$R/tests/y.test.mjs" \
    && printf '%s\n' 'test("strips \\d", () => {});' >> "$R/tests/y.test.mjs" \
    && git -C "$R" add tests/y.test.mjs tests/[zfadumvs].test.sh tests/w.test.bats && git -C "$R" commit -qam 'two cases' \
    || fail "the test files' cases could not be committed"
  # A pass-through timeout that keeps the limit a CLI is started under ($STUB/td-limit.<the worktree's name>).
  local real; real=$(type -P timeout) || fail "no timeout command"
  printf '#!/usr/bin/env bash\ncase $3 in claude|codex|agy|opencode) printf %%s "$2" > "$STUB/td-limit.${PWD##*/}" ;; esac\nexec %q "$@"\n' "$real" > "$STUB/timeout" \
    && chmod +x "$STUB/timeout" || fail "the timeout stand-in could not be written"
  cat > "$STUB/td-file" <<'EOF'
[[ $1 == *.sh ]] || { awk -F'\t' -v f="$1" '$1 == "fail" && $2 == f { print $3 }' "$CONVEYOR_TEST_RERUN" >> "$STUB/td-ran.${PWD##*/}"; exit 0; }
. "$1"
cs=$(awk -F'\t' -v f="$1" '$1 == "fail" && $2 == f && $3 != "" { print $3 }' "$CONVEYOR_TEST_RERUN")
[ -n "$cs" ] || cs=$(declare -F | sed -n 's/^declare -f t_//p')
for c in $cs; do "t_$c" >> "$STUB/td-ran.${PWD##*/}"; done
EOF
  tune --arg c "bash $STUB/td-file" '.test.fileCommand = $c'
  # stub: claude and codex as one debugger, so a case sees what each was given and did, and holds it running.
  cat > "$STUB/td-cli" <<'EOF'
#!/usr/bin/env bash
[ "$*" != "debug models" ] || exit 1 # Codex reports no models. This lookup starts no session.
case ${0##*/} in
  opencode)
    case $* in
      --version) echo 'opencode v2.4.4'; exit ;;
      'run --help') echo '--standalone --archived'; exit ;;
      run\ *) test -s "$CONVEYOR_GUARD_SETTINGS" && jq -e '.plugin[0] | endswith("/v2")' "$OPENCODE_CONFIG" >/dev/null || exit 1
        [ ! -f "$STUB/oc-cmd" ] || . "$STUB/oc-cmd" ;;
      *) exit 1 ;;
    esac ;;
  agy) [ "$1" = -p ] && grep -qF "$PWD.settings" .agents/hooks.json || exit 1 ;;
esac
. "$STUB/wait-poll"
id=${PWD##*/}
printf '%s\n' "${0##*/} $*" > "$STUB/td-args.$id"; p=$(cat); printf '%s\n' "$p" > "$STUB/td-prompt.$id"
[ "${0##*/}" != agy ] || p=$(jq -r .message.content <<<"$p")
{ pwd; git rev-parse HEAD; git symbolic-ref -q HEAD || echo detached; } > "$STUB/td-where.$id"
eval "$(sed -n 's/^Run the case alone: //p' <<<"$p")"
{ echo fixed > fix.txt; } 2>/dev/null; echo "write $?" >> "$STUB/td-where.$id"
wait_poll [ -e "$STUB/td-go" ]
t="Cause: a shared port"
if [ "${0##*/}" = codex ]; then jq -cn --arg t "$t" '{type: "item.completed", item: {type: "agent_message", text: $t}}'
else jq -cn --arg t "$t" '{type: "assistant", message: {content: [{type: "text", text: $t}]}}'; echo '{"type":"result","is_error":false,"result":"end"}'; fi
EOF
  # stub: the shared claude and codex stubs run no command their prompt names and write no file where they run.
  chmod +x "$STUB/td-cli" && cp "$STUB/td-cli" "$STUB/claude" && cp "$STUB/td-cli" "$STUB/codex" || fail "the debugger stubs could not be written"
}

# A raw backslash in the debugger's rerun file made the runner reject the escape.
t_tadebugescape() {
  tdsetup
  local id
  : > "$STUB/td-go"
  id=$(loop testaction debug tests/y.test.mjs 'strips \d' claude:sonnet:low 2>&1) || fail "debug strips \d: $id"
  # Only the background debugger runs the script that hands the list to td-file.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.err'" || fail "debugger $id did not finish"
  grep -qxF 'strips \\d' "$STUB/td-ran.$id" || fail "debugger $id did not escape the backslash in its rerun list"
}

# Bugs it catches: debuggers of one ask that the Board cannot tell as one round (no round, or each its own); a debugger
# that reads main's checkout, or one shared checkout, or one it cannot write (a judge's), so it cannot try its fix; one
# that runs the whole file, not the case; a report or fix lost with the worktree; a debugger on the Tests seat in
# place of the CLI, model and effort it was asked for, or with a judge's read-only tools; debuggers that pass the
# TAMAX running actions (two others run here, so the second debugger waits as queued).
t_tadebug() {
  tdsetup; local ids a b sha wt id out
  # An unsupported effort for Codex used to start the whole round, including the valid first debugger.
  tdrefused 'codex takes the effort minimal, low, medium, high, xhigh, not max; no session started' \
    tests/x.test.sh one claude:m-debug:high codex:m-debug:max
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ST/testactions" || fail "the test actions' folder could not be made"
  for id in 0000000000r1 0000000000r2; do
    jq -cn --arg id "$id" --argjson p "$$" '{id: $id, action: "run", state: "running", pid: $p, asked: 1}' > "$ST/testactions/$id.json"
  done
  ids=$(loop testaction debug tests/x.test.sh one claude:m-debug:high codex:x-debug1:medium 2>&1) || fail "testaction debug tests/x.test.sh one claude:m-debug:high codex:x-debug1:medium was refused: $ids"
  a=$(sed -n 1p <<<"$ids") b=$(sed -n 2p <<<"$ids")
  [[ $a =~ ^[0-9a-f]{12}$ && $b =~ ^[0-9a-f]{12}$ ]] && [ "$(wc -l <<<"$ids")" = 2 ] || fail "testaction debug with 2 debuggers did not print 2 ids: $ids"
  # Polled: each session runs in the background, apart from the ask; its record is the only sign of how far it is.
  wait_until "[ -s '$STUB/td-where.$a' ]" "cat '$ST/testactions/$a.json' '$ST/testactions/$a.err'" || fail "testaction debug ... claude:m-debug:high: the first debugger did not start"
  [ "$(tarec "$a" .state):$(tarec "$b" .state)" = running:queued ] && [ ! -e "$T/$CASE/cards/testactions/$b" ] \
    || fail "testaction debug with 2 debuggers beside 2 running actions: the first does not run and the second wait, as TAMAX (3) allows: $(tarec "$a" .state) $(tarec "$b" .state)"
  : > "$STUB/td-go"
  for id in "$a" "$b"; do
    wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "testaction debug: the debugger $id did not end done"
  done
  out=$(jq -sc 'map([.action, .file, .case, .cli, .model, .effort, .commit, .round, .limit])' "$ST/testactions/$a.json" "$ST/testactions/$b.json")
  [ "$out" = "[[\"debug\",\"tests/x.test.sh\",\"one\",\"claude\",\"m-debug\",\"high\",\"$sha\",\"$a\",2700],[\"debug\",\"tests/x.test.sh\",\"one\",\"codex\",\"x-debug1\",\"medium\",\"$sha\",\"$a\",2700]]" ] \
    || fail "testaction debug tests/x.test.sh one claude:m-debug:high codex:x-debug1:medium: the records do not hold each debugger's action, case, CLI, model, effort, main's commit, one round and the 45-minute limit: $out"
  for id in "$a" "$b"; do
    wt=$T/$CASE/cards/testactions/$id
    [ "$(cat "$STUB/td-where.$id")" = "$wt"$'\n'"$sha"$'\ndetached\nwrite 0' ] || fail "the debugger $id did not work in a writable detached worktree of main at $wt: $(cat "$STUB/td-where.$id")"
    [ "$(cat "$STUB/td-ran.$id" 2>&1)" = one ] || fail "the debugger $id's command to run the case one alone ran: $(cat "$STUB/td-ran.$id" 2>&1)"
    # tarun() writes the record done before it removes the worktree, so the case waits for the removal.
    wait_until "[ ! -e '$wt' ] && [ ! -e '$wt.run' ] && [ ! -e '$wt.rerun' ]" "ls -d '$wt'*" || fail "the debugger $id's worktree, run script or run list was left: $(ls -d "$wt"* 2>&1)"
    [ "$(cat "$STUB/td-limit.$id" 2>&1)" = 2700 ] || fail "the debugger $id's CLI was not started under the 45-minute limit: $(cat "$STUB/td-limit.$id" 2>&1)"
    [ "$(cat "$ST/testactions/$id.txt")" = 'Cause: a shared port' ] || fail "the debugger $id's report was not kept: $(cat "$ST/testactions/$id.txt" 2>&1)"
    grep -qxF '+++ b/fix.txt' "$ST/testactions/$id.diff" && grep -qxF '+fixed' "$ST/testactions/$id.diff" || fail "the debugger $id's diff against $sha was not kept: $(cat "$ST/testactions/$id.diff" 2>&1)"
  done
  # Polled: `git worktree remove` deletes the worktree folder before its entry under .git/worktrees, so the wait for the
  # folder above can end while the entry is still listed (a flaky failure that a rerun passed).
  wait_until "[ \"\$(git -C '$R' worktree list | wc -l)\" = 1 ]" "git -C '$R' worktree list" || fail "a debugger's worktree is still listed: $(git -C "$R" worktree list)"
  grep -q -- '--model m-debug --effort high --permission-mode acceptEdits' "$STUB/td-args.$a" && grep -q -- '--tools Read,Grep,Glob,Bash,Edit,Write' "$STUB/td-args.$a" \
    || fail "the claude debugger was not started on its model and effort with tools that run commands and edit, its edits accepted in its worktree alone: $(cat "$STUB/td-args.$a")"
  # Its commands run in Claude Code's sandbox, which writes in the worktree and /tmp alone, with no way out of it, and
  # the session does not start without it. Bug it catches: the main checkout's shared Git folder left writable, which
  # Claude Code's sandbox grants a linked worktree's commands, so a debugger could move a branch of main.
  out=$(sed -nE 's/.* --settings (\{.*\}) --strict-mcp-config .*/\1/p' "$STUB/td-args.$a")
  jq -e --arg g "$(git -C "$R" rev-parse --path-format=absolute --git-common-dir)" '.sandbox | .enabled == true and .failIfUnavailable == true and .autoAllowBashIfSandboxed == true and .allowUnsandboxedCommands == false
    and (.filesystem.allowWrite | index("/tmp")) and .filesystem.denyWrite == [$g]' <<<"$out" > /dev/null \
    || fail "the claude debugger's commands do not run in a sandbox that holds them in its worktree, with main's Git folder denied: $(cat "$STUB/td-args.$a")"
  grep -q -- '-s workspace-write -c approvals_reviewer="auto_review" .*-m x-debug1 -c model_reasoning_effort="medium"' "$STUB/td-args.$b" || fail "the codex debugger lost its automatic reviewer, sandbox, model or effort: $(cat "$STUB/td-args.$b")"
  # The brief asks for the report's headings in their order, in at most 80 lines, and names the case.
  out=$(cat "$STUB/td-prompt.$a")
  [ "$(grep -oE '^(Cause|Evidence|Fault|Runs|Fix):' <<<"$out" | paste -sd ' ')" = 'Cause: Evidence: Fault: Runs: Fix:' ] && grep -qF 'at most 80 lines' <<<"$out" \
    && grep -qxF 'Test file: tests/x.test.sh' <<<"$out" && grep -qxF 'Case: one' <<<"$out" || fail "the debugger's brief does not ask for Cause, Evidence, Fault, Runs and Fix in that order in at most 80 lines, for the case one: $out"
}

# The debugger skipped clifallback, repeating an expired login and ignoring a forced proxy.
t_tadebugocroutes() {
  tdsetup
  local d=$XDG_CONFIG_HOME/conveyor route id
  local -x OPENCODE_API_KEY=''
  mkdir -p "$d/keys"
  (umask 077; echo oc-key > "$d/keys/opencode.key")
  # stub: observe the provider settings after the debugger clears inherited OpenCode config.
  cp "$STUB/td-cli" "$STUB/opencode" || fail "OpenCode debugger stub"
  cat > "$STUB/oc-cmd" <<'EOF'
if [ -z "${OPENCODE_API_KEY:-}" ]; then
  echo login >> "$STUB/routes"
  echo "login expired" >&2
  exit 1
fi
jq -er '.provider.vendor.options | select(.apiKey == "{env:OPENCODE_API_KEY}")
  | .baseURL // (select(env.OPENCODE_API_KEY == "oc-key") | "direct")' <<<"$OPENCODE_CONFIG_CONTENT" >> "$STUB/routes" || exit 1
echo '{"type":"text","part":{"type":"text","text":"Done."}}'
exit 0
EOF
  for route in direct proxy; do
    if [ "$route" = proxy ]; then
      echo '{"opencodeProxy":{"kind":"proxy","baseUrl":"http://localhost:4242","roles":{"builder":"proxy"}}}' > "$d/host.json"
    fi
    id=$(loop testaction debug tests/x.test.sh one opencode:vendor/model:medium 2>&1) || fail "debugger refused: $id"
    # Only the background action can report whether the routed attempt finished.
    wait_until "jq -e '.end != null' '$ST/testactions/$id.json' >/dev/null" || fail "debugger did not finish on $route"
    [ "$(tarec "$id" .state)" = "done" ] || fail "debugger failed on $route: $(tarec "$id" .reason)"
  done
  [ "$(cat "$STUB/routes")" = $'login\ndirect\nhttp://localhost:4242' ] || fail "wrong debugger routes: $(cat "$STUB/routes")"
}

# A read-only launch cannot run the case and save a fix under the debugger's own time limit.
t_tadebugwritable() {
  tdsetup
  local ids id wt args
  # stub: the shared CLI stubs do not try the fix or check the writable guard configuration.
  cp "$STUB/td-cli" "$STUB/opencode" && cp "$STUB/td-cli" "$STUB/agy" || fail "debugger stubs"
  : > "$STUB/td-go"
  ids=$(loop testaction debug tests/x.test.sh one antigravity:neon:high opencode:vendor/model:medium 2>&1) || fail "debuggers refused: $ids"
  [ "$(wc -l <<<"$ids")" = 2 ] || fail "expected both debuggers: $ids"
  for id in $ids; do
    wt=$T/$CASE/cards/testactions/$id
    # Only the background runner has the final launch arguments and the diff it kept.
    wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "debugger $id failed"
    args=$(cat "$STUB/td-args.$id")
    if [ "$id" = "${ids%%$'\n'*}" ]; then
      [[ $args == agy\ *'--model neon --effort high --dangerously-skip-permissions'* ]] || fail "agy debugger: $args"
    else
      [[ $args == 'opencode run --standalone --archived --model vendor/model#medium --format json --auto' ]] || fail "OpenCode debugger: $args"
    fi
    [ "$(cat "$STUB/td-limit.$id")" = 2700 ] && [ "$(tarec "$id" .limit)" = 2700 ] || fail "wrong limit for $args"
    [ "$(cat "$STUB/td-where.$id")" = "$wt"$'\n'"$(git -C "$R" rev-parse HEAD)"$'\ndetached\nwrite 0' ] &&
      [ "$(cat "$STUB/td-ran.$id")" = one ] && grep -qxF '+fixed' "$ST/testactions/$id.diff" || fail "no detached case run and fix for $args"
    # E2: Antigravity and OpenCode debuggers use buildersandbox(), which creates .shots.d.
    [ ! -e "$wt.shots.d" ] && [ ! -e "$wt.shots" ] && [ ! -e "$wt.shots.count" ] || fail "debugger $id left .shots.d, .shots or .shots.count behind"
  done
}

# Bugs it catches: a 4th debugger started past the limit of 3; a case the file does not define (three, whose t_three()
# is the text of a heredoc the file does not run; a shell function the runner does not select), or the first word of one ("Queue" of "Queue: one", "Queue: a" of
# the template "Queue: ${n} waits"; a runner runs either as no case), or a name that fits the template but that its
# loop never builds ("Queue: c waits": n is only a or b), sent to debuggers, who would each spend their time on nothing.
# Each is refused, saying why, before any record, worktree or session. A name the template builds ("Queue: b waits")
# is a case: the CLI check after the case check is what refuses it. So is "Release: b ends", whose row followed /it's/,
# once read as the start of a string. Bug: a case whose loop takes its rows from a const of the file (ROW, or
# Object.entries() of KINDS, as real test files build cases) was refused, so it could not be debugged; each name the
# const builds is a case now ("Row: Run it shows", past the comment line; "Kind: report plan", "Kind: wrap all plan"),
# and a name it does not build has none ("Row: Stop shows", "Kind: missing plan"). Bug: a case named by a member of
# its loop's value (A.name of a const a function's returned object sets from its argument, p.id of a const's object,
# as real Board test files build cases) was refused; each name they build is a case now ("claude:
# partial_line_waits", "needs: refresh"), and one they do not build has none ("gemini: ...", "side: refresh"). A name
# that fits a template whose values cannot be read (PLANS, never defined; MORE, which a push() changes; an object with
# a ...spread, one whose member is set, one whose method sets this.name) is refused, naming the template's line: no
# name of it is known, and a debugger of a case the file does not build has nothing to run.
t_tadebugrefuse() {
  tdsetup
  tdrefused '1 to 3 debuggers, not 4' tests/x.test.sh one claude:m:low claude:m:low claude:m:low claude:m:low
  tdrefused 'has no case "three"' tests/x.test.sh three claude:m:low
  # Of a shell file the runner selects only a bats @test or a left-edge t_ function of lower-case letters and digits;
  # a helper (teststep(), testalone() of a file with no t_ case, which runs whole), a t_ name with an underscore
  # (keep_one) or a function inside another (inner) were each taken, so a debugger ran nothing or the whole file.
  tdrefused 'has no case "teststep"' tests/x.test.sh teststep claude:m:low
  tdrefused 'has no case "keep_one"' tests/x.test.sh keep_one claude:m:low
  tdrefused 'has no case "inner"' tests/x.test.sh inner claude:m:low
  tdrefused 'has no case "testalone"' tests/z.test.sh testalone claude:m:low
  tdrefused 'not unknown' tests/x.test.sh two unknown:m:low
  tdrefused 'not unknown' tests/w.test.bats 'bats one' unknown:m:low
  tdrefused 'has no case "bats"' tests/w.test.bats bats claude:m:low
  # A file that selects its cases from its own list (SEL=${CONVEYOR_SHELL_TEST_CASE:-<list>}, as the Foreman's do)
  # runs each name of the list, an _ in it too: keep_one of cases=(...), one_a of ALL="...", all_of of every t_
  # function were refused as cases with an _. A t_ function its list leaves out (extra_one) or a helper stops the run.
  tdrefused 'not unknown' tests/f.test.sh keep_one unknown:m:low
  tdrefused 'has no case "extra_one"' tests/f.test.sh extra_one claude:m:low
  tdrefused 'not unknown' tests/a.test.sh one_a unknown:m:low
  tdrefused 'not unknown' tests/d.test.sh all_of unknown:m:low
  tdrefused 'has no case "teststep"' tests/d.test.sh teststep claude:m:low
  # A selection it cannot read (another default, no list, a list on two lines, a second SEL line) is refused, naming
  # the SEL line.
  tdrefused 'cannot be read: tests/u.test.sh:2 selects them in a way the debugger does not read' tests/u.test.sh one claude:m:low
  tdrefused 'cannot be read: tests/m.test.sh:2 selects them' tests/m.test.sh one claude:m:low
  tdrefused 'cannot be read: tests/v.test.sh:4 selects them' tests/v.test.sh one claude:m:low
  tdrefused 'cannot be read: tests/s.test.sh:4 selects them' tests/s.test.sh one claude:m:low
  tdrefused 'has no case "Queue"' tests/y.test.mjs Queue claude:m:low
  tdrefused 'has no case "Queue: a"' tests/y.test.mjs 'Queue: a' claude:m:low
  tdrefused 'has no case "Queue: c waits"' tests/y.test.mjs 'Queue: c waits' claude:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'Queue: b waits' unknown:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'Release: b ends' unknown:m:low
  tdrefused 'fits the case template at tests/y.test.mjs:9, whose names cannot be read' tests/y.test.mjs 'Plan: report works' claude:m:low
  tdrefused 'has no case "Plan works"' tests/y.test.mjs 'Plan works' claude:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'Row: Run it shows' unknown:m:low
  tdrefused 'has no case "Row: Stop shows"' tests/y.test.mjs 'Row: Stop shows' claude:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'Kind: report plan' unknown:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'Kind: wrap all plan' unknown:m:low
  tdrefused 'has no case "Kind: missing plan"' tests/y.test.mjs 'Kind: missing plan' claude:m:low
  tdrefused 'fits the case template at tests/y.test.mjs:26, whose names cannot be read' tests/y.test.mjs 'More: b runs' claude:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'claude: partial_line_waits' unknown:m:low
  tdrefused 'has no case "gemini: partial_line_waits"' tests/y.test.mjs 'gemini: partial_line_waits' claude:m:low
  tdrefused 'not unknown' tests/y.test.mjs 'needs: refresh' unknown:m:low
  tdrefused 'has no case "side: refresh"' tests/y.test.mjs 'side: refresh' claude:m:low
  tdrefused 'fits the case template at tests/y.test.mjs:53, whose names cannot be read' tests/y.test.mjs 'one: spread' claude:m:low
  tdrefused 'fits the case template at tests/y.test.mjs:58, whose names cannot be read' tests/y.test.mjs 'a: set' claude:m:low
  tdrefused 'fits the case template at tests/y.test.mjs:67, whose names cannot be read' tests/y.test.mjs 'made: made' claude:m:low
}

# Bug it catches: a debugger whose diff could not be written (a full disk) marked done and its worktree, the one copy
# of its fix, removed. Here the diff's file cannot be made, as a folder holds its name. A case of a node test file,
# by its whole name, is a case to debug.
t_tadebugkeep() {
  tdsetup; local id wt out
  id=$(loop testaction debug tests/y.test.mjs 'Queue: one' claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] \
    || fail "testaction debug tests/y.test.mjs 'Queue: one' claude:m:low did not start one debugger: $id"
  wt=$T/$CASE/cards/testactions/$id
  mkdir "$ST/testactions/$id.diff.new" && : > "$STUB/td-go" || fail "the debugger's diff could not be blocked"
  wait_until "[ \"\$(tarec $id .state)\" = failed ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "testaction debug: the debugger $id whose diff was not kept did not end failed"
  out=$(tarec "$id" .reason)
  [[ $out == *"its diff could not be kept: its worktree $wt is left"* ]] || fail "the debugger $id's record does not say its diff was not kept and where its worktree is: $out"
  [ "$(cat "$wt/fix.txt" 2>&1)" = fixed ] && [ ! -e "$ST/testactions/$id.diff" ] || fail "the debugger $id's worktree with its fix was not kept: $(ls -a "$wt" "$ST/testactions" 2>&1)"
  [ "$(cat "$STUB/td-ran.$id" 2>&1)" = 'Queue: one' ] || fail "the debugger $id's run list did not name the case 'Queue: one' alone: $(cat "$STUB/td-ran.$id" 2>&1)"
}

# Bug it catches: `testaction debug conveyor/foreman/foreman-claims.test.sh session_claims claude:...` ran every case of
# the file. Its run script named the case only in the run list, and this repository's one-file runner then picked the
# cases of a file that selects its own (SEL=${CONVEYOR_SHELL_TEST_CASE:-...}, as the Foreman's do) from
# CONVEYOR_TEST_CASES alone. Its runner now (.conveyor/test-file.sh, the pack's test.fileCommand) takes them from the
# list's `fail` lines of the file (running every case without reading CONVEYOR_TEST_CASES when a `fail` line names the
# file with no case), and from CONVEYOR_TEST_CASES only when the list has no `fail` line for the file. The real runner runs here,
# not td-file: the fault was the two disagreeing on where the case is named, which a stand-in runner cannot show.
t_tadebugone() {
  tdsetup; local c id f=conveyor/foreman/foreman-claims.test.sh
  mkdir -p "$R/.conveyor" "$R/${f%/*}" || fail "the runner's folders could not be made"
  cp "$SRC/../.conveyor/test-file.sh" "$SRC/../.conveyor/test-share.sh" "$R/.conveyor/" || fail "the one-file runner .conveyor/test-file.sh and its test-share.sh could not be copied"
  printf '%s\n' 't_session_claims() { echo session_claims; }' 't_lock_turns() { echo lock_turns; }' 'cases=(session_claims lock_turns)' \
      'SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }' 'for c in $SEL; do "t_$c" >> "$STUB/td-ran.${PWD##*/}"; done' > "$R/$f" \
    && git -C "$R" add -f .conveyor/test-file.sh .conveyor/test-share.sh "$f" && git -C "$R" commit -qm 'the one-file runner and a Foreman file' || fail "the Foreman file and the runner could not be committed"
  # The pack's own setting, read from its one source, so the case tests the runner this repository uses.
  c=$(jq -r '.test.fileCommand // empty' "$SRC/../.conveyor/project.json") && [ -n "$c" ] || fail "the pack's test.fileCommand could not be read"
  tune --arg c "$c" '.test.fileCommand = $c'
  : > "$STUB/td-go" || fail "the debugger could not be let end"
  id=$(loop testaction debug "$f" session_claims claude:sonnet:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] \
    || fail "testaction debug $f session_claims claude:sonnet:low did not start one debugger: $id"
  # Polled: the session runs in the background, apart from the ask; its record is the only sign it ended.
  wait_until "[ \"\$(tarec $id .state)\" = done ] || [ \"\$(tarec $id .state)\" = failed ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" \
    || fail "testaction debug $f session_claims: the debugger $id did not end"
  [ "$(cat "$STUB/td-ran.$id" 2>&1)" = session_claims ] \
    || fail "testaction debug $f session_claims claude:sonnet:low: its run of the case alone through .conveyor/test-file.sh ran: $(paste -sd' ' "$STUB/td-ran.$id" 2>&1)"
}
# Bugs it catches: the Board's Debug run box told "matches main" for an Evidence line main has changed since the run
# (or the other way round), or for a path:line the run's commit does not have; a path:line out of the Evidence part
# (under Fault here) taken as evidence; a debugger of another round shown in this one; a round with main past its
# commit not counted as moved; a report or diff the Board cannot read whole; a line near the top of a file bigger
# than a pipe holds (big.sh, 2.7 MB, so the early end is sure) told as gone: the line's read ended git show early, and pipefail failed the read.
t_tadebugdetail() {
  tasetup; local sha out a=0123456789ab b=abcdef012345 c=fedcba987654
  printf '%s\n' 'one' 'two' 'three' > "$R/src.sh" && seq 1 400000 > "$R/big.sh" && git -C "$R" add src.sh big.sh && git -C "$R" commit -qm 'a source' || fail "the source could not be committed"
  sha=$(git -C "$R" rev-parse HEAD) && mkdir -p "$ST/testactions" || fail "the debug run could not be set up"
  for x in "$a 1 $a" "$b 2 $a" "$c 3 $c"; do
    set -- $x
    jq -cn --arg id "$1" --argjson q "$2" --arg r "$3" --arg h "$sha" '{id: $id, action: "debug", file: "tests/x.test.sh", case: "one", commit: $h, round: $r, asked: $q,
      cli: "claude", model: "m", effort: "low", state: "done"}' > "$ST/testactions/$1.json" || fail "the record $1 could not be written"
  done
  printf '%s\n' 'Cause: a shared port' '## Evidence' 'src.sh:1 reads one' '- `src.sh:2` reads two' 'gone.sh:5 is no file' 'src.sh:9 is past its end' 'big.sh:2 reads 2' 'Fault: test' 'src.sh:3 is not evidence' 'Runs: before: 9 of 20 failed; after: 10 of 10 passed' 'Fix:' > "$ST/testactions/$a.txt"
  printf 'diff --git a/src.sh b/src.sh\n' > "$ST/testactions/$a.diff"
  printf '%s\n' 'one' 'TWO' 'three' > "$R/src.sh" && git -C "$R" commit -qam 'main moves' || fail "main could not move"
  out=$(loop history debug "$a" 2>&1) || fail "history debug $a failed: $out"
  jq -e --arg h "$sha" --arg m "$(git -C "$R" rev-parse HEAD)" '.round == "0123456789ab" and .commit == $h and .main == $m and .moved == 1
    and ([.debuggers[].id] == ["0123456789ab", "abcdef012345"]) and (.debuggers[0].text | startswith("Cause: a shared port\n## Evidence"))
    and .debuggers[0].diff == "diff --git a/src.sh b/src.sh\n" and .debuggers[0].diffCut == false
    and .debuggers[0].evidence == [{path: "src.sh", line: 1, at: "same"}, {path: "src.sh", line: 2, at: "changed"}, {path: "gone.sh", line: 5, at: null}, {path: "src.sh", line: 9, at: null}, {path: "big.sh", line: 2, at: "same"}]
    and .debuggers[1].text == null and .debuggers[1].diff == null and .debuggers[1].evidence == []' <<<"$out" > /dev/null \
    || fail "history debug $a does not give the round's two debuggers with each Evidence line of the report compared at the run's commit and on main now: $out"
  # A round whose record names no commit compares nothing: an empty commit read main's index, which matches main.
  jq -c 'del(.commit)' "$ST/testactions/$c.json" > "$ST/testactions/$c.new" && mv "$ST/testactions/$c.new" "$ST/testactions/$c.json" \
    && printf '%s\n' 'Evidence:' 'src.sh:1 reads one' > "$ST/testactions/$c.txt" || fail "the round $c could not be written"
  out=$(loop history debug "$c" 2>&1) && jq -e '.moved == null and .debuggers[0].evidence == [{path: "src.sh", line: 1, at: null}]' <<<"$out" > /dev/null \
    || fail "history debug $c, a round with no commit, compared its Evidence line with something: $out"
  out=$(loop history debug 111111111111 2>&1); [ $? = 1 ] || fail "history debug of a round with no record did not fail: $out"
}
# Bugs it catches: the snapshot cut a debug round at its newest TATEXT_SHOWN (the round's older debugger left out), or
# dropped a file's earlier rounds while their reports stayed on disk, so the Board's Debug run box lost them; or kept
# more of a file's rounds than TADEBUGKEPT.
t_tadebugacts() {
  tasetup; local out x
  mkdir -p "$ST/testactions" || fail "the records could not be set up"
  # id, round, file and start: round aa0000000001 of x.test.sh across the cut (1 shown), an older round of x.test.sh,
  # and a round of y.test.sh.
  for x in 'aa0000000001 aa0000000001 x 05' 'cc0000000001 cc0000000001 y 04' 'aa0000000002 aa0000000001 x 03' 'bb0000000001 bb0000000001 x 02'; do
    set -- $x
    jq -cn --arg id "$1" --arg r "$2" --arg f "tests/$3.test.sh" --arg s "2026-11-01T10:$4:00Z" '{id: $id, action: "debug", file: $f, case: "one", round: $r,
      start: $s, cli: "claude", model: "m", effort: "low", state: "done"}' > "$ST/testactions/$1.json" || fail "the record $1 could not be written"
  done
  # shellcheck source=/dev/null # the snapshot's libraries, by the list snapshot.sh names (SNAPLIBS)
  out=$( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done && TATEXT_SHOWN=1 TADEBUGKEPT=1 testacts | jq -c '[.[].id]')
  [ "$out" = '["aa0000000001","cc0000000001","aa0000000002"]' ] \
    || fail "with TATEXT_SHOWN=1 and TADEBUGKEPT=1, testacts does not list round aa0000000001 whole and each file's newest round alone: $out"
}
# Bug it catches: testacts listed only the newest TATEXT_SHOWN records, so a queued action past the cut was left out and
# the Board's "Queued, N ahead" counted one too few; or a queued debug round past the cut was listed twice.
t_taliveacts() {
  tasetup; local out x
  mkdir -p "$ST/testactions" || fail "the records could not be set up"
  # id, action, state, round and start: a done judge (the one shown), then a queued run and a queued debug round.
  for x in 'dd0000000001 judge done - 05' 'dd0000000002 run queued - 04' 'dd0000000003 debug queued dd0000000003 03'; do
    set -- $x
    jq -cn --arg id "$1" --arg a "$2" --arg s "$3" --arg r "$4" --arg t "2026-11-01T10:$5:00Z" '{id: $id, action: $a, file: "tests/x.test.sh", start: $t, state: $s}
      + (if $r == "-" then {} else {round: $r} end)' > "$ST/testactions/$1.json" || fail "the record $1 could not be written"
  done
  # shellcheck source=/dev/null # the snapshot's libraries, by the list snapshot.sh names (SNAPLIBS)
  out=$( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done && TATEXT_SHOWN=1 testacts | jq -c '[.[].id]')
  [ "$out" = '["dd0000000001","dd0000000002","dd0000000003"]' ] \
    || fail "with TATEXT_SHOWN=1, testacts does not list each queued action past the cut, once: $out"
}

mutsetup() {
  setup "[]"
  mkdir -p "$R/t"
  printf '%s\n' 'export A=10' 'export B=20' 'export C=30' > "$R/t/p.sh"
  printf '%s\n' '#!/usr/bin/env bash' '. ./t/p.sh' \
    'if [ "$A" != 10 ] || [ "$B" != 20 ] || [ "$C" != 30 ]; then' \
    '  n=0; [ ! -f "$STUB/mutn" ] || read -r n < "$STUB/mutn"; n=$((n + 1)); printf "%s\n" "$n" > "$STUB/mutn"' \
    '  if [ "$n" = 2 ] && [ -e "$STUB/preempt" ]; then : > "$STUB/in_m2"; read -r < "$STUB/hold.fifo"; fi' \
    'fi' \
    '[ "$A" = 10 ] || { echo "FAIL [t_a]: expected A=10"; exit 1; }' \
    '[ "$B" = 20 ] || { echo "FAIL: file-only error"; exit 1; }' \
    'exit 0' > "$R/t/p.test.sh"
  git -C "$R" add t/ && git -C "$R" commit -qm "add preempt/resume fixture" || fail "commit"
  tune '.test.fileCommand = "bash"'
}

# A Board request used to depend on serve. It must start on its own and save progress when a card needs a slot.
t_tamutation() {
  local rec id
  mutsetup
  mkfifo "$STUB/hold.fifo" && : > "$STUB/preempt" || fail "preempt setup"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    mutheld() { [ "${1:-}" = test ] && [ -e "$STUB/in_m2" ] || return 1; echo "card c9 is in its test step"; return 0; }
    mutate ask t/p.test.sh > /dev/null && wait "$!" || exit 1
  '
  [ "$RC" = 0 ] || fail "preempted mutate failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rec=$(jq -cs '.[0]' "$ST"/testactions/mutations/*.json)
  jq -e '.state == "stopped" and .reason == "card c9 is in its test step" and .base == "pass" and .next == 1 and .tried == 1 and .end == null' <<<"$rec" >/dev/null \
    || fail "preempted check record unexpected: $rec"
  id=$(jq -r .id <<<"$rec")
  rm -f "$STUB/preempt" "$STUB/in_m2"
  # shellcheck disable=SC2016 # expanded inside fx_in with the engine loaded
  fx_in '
    # A busy machine used to drain the request. End a real build hold at the worker wait.
    echo "{\"step\":\"build\"}" > "$CARDS/c9.live"
    slot_asked() { return 1; }
    sleep() {
      unset -f sleep
      grep -Fxq t/p.test.sh "$MUTS/asked" || exit 2
      rm "$CARDS/c9.live"
    }
    mutate ask t/p.test.sh > /dev/null && wait "$!" || exit 1
    [ ! -e "$CARDS/c9.live" ] && [ ! -s "$MUTS/asked" ]
  '
  [ "$RC" = 0 ] || fail "resumed mutate failed (exit $RC): $(cat "$T/$CASE/run.out")"
  rec=$(jq -c . "$ST/testactions/mutations/$id.json")
  jq -e '.state == "done" and .runs == 2 and .next == 3 and .tried == 3 and .killed == 1 and (.survived | length) == 1 and .noresult == 1 and .end != null' <<<"$rec" >/dev/null \
    || fail "resumed check record unexpected: $rec"
}

# A direct check during a build was refused or consumed the Board request without running a mutant.
t_tamutdirect() {
  mutsetup
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '
    mkdir -p "$CARDS" && echo "{\"step\":\"build\"}" > "$CARDS/c9.live" || exit 4
    slot_asked() { return 1; }
    sleep() {
      unset -f sleep
      mutate t/p.test.sh || exit 1
      grep -Fxq t/p.test.sh "$MUTS/asked" || exit 2
      rm "$CARDS/c9.live" || exit 3
    }
    mutate ask t/p.test.sh && wait "$!" && [ ! -s "$MUTS/asked" ]
  '
  [ "$RC" = 0 ] && jq -se 'length == 1 and (.[0] | .runs == 2 and .state == "done" and .tried == 3)' "$ST"/testactions/mutations/*.json >/dev/null \
    || fail "direct check refused or queued mutants lost (exit $RC): $(cat "$T/$CASE/run.out" "$ST/testactions/mutations/asked.log")"
}

# A Board restart stranded queued checks. Only a nonempty queue without a worker needs a fork.
t_tamutrestart() {
  tasetup
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '
    unset SECONDS
    # Only the mutation worker may start: each other job of turnside() would set $! too.
    SECONDS=0 serve=1 new= nopack= mtried=1000 stried=1000 citried=1000 autried=1000 utried=-1000
    mutheld() { return 0; }
    sleep() { read -r -t 10 _ <&6 || exit 1; exit 0; }
    mkfifo "$STUB/end-worker" && exec 6<>"$STUB/end-worker" || exit 1
    mutate ask tests/x.test.sh || exit 2
    board=$!
    turnside
    other=$!
    echo stop >&6
    if [ "$other" != "$board" ]; then echo stop >&6; wait "$other"; fi
    exec 6>&-
    wait "$board" && [ "$other" = "$board" ] && [ -s "$MUTS/asked" ] || exit 3
    unset -f sleep
    mutheld() { return 1; }
    SECONDS=$UPKEEPGAP
    turnside
    recovered=$!
    [ "$recovered" != "$board" ] && wait "$recovered" && [ ! -s "$MUTS/asked" ] || exit 4
    SECONDS=$((2 * UPKEEPGAP))
    turnside
    [ "$!" = "$recovered" ] || exit 5
    jq -se "length == 1 and .[0].file == \"tests/x.test.sh\" and .[0].state == \"done\"" "$MUTS"/*.json
  '
  [ "$RC" = 0 ] || fail "mutation worker recovery or fork count (exit $RC): $(cat "$T/$CASE/run.out" "$ST/testactions/mutations/asked.log")"
}

# What the Tests page's Judge is told of a test file (testfacts(), lib/testaction.sh) after one run of it by hand
# (`tests record`, how "hand"). Bug it catches: the brief named that run "the full test suite's run" and marked it
# whole: true, as a run of every file.
t_tahandrun() {
  local sha out
  setup '[]'
  mkdir -p "$R/tests" && echo 'echo ok' > "$R/tests/x.test.sh" && git -C "$R" add tests && git -C "$R" commit -qm 'a test file' \
    && sha=$(git -C "$R" rev-parse HEAD) && printf 'tests/x.test.sh\tok\t3\t2\n' > "$STUB/results" || fail "the test file could not be committed"
  loop tests record "$STUB/results" > /dev/null || fail "tests record of tests/x.test.sh was refused"
  out=$(tanewest '[.newest.run, (.runs | map([.whole, .hand]))]')
  [ "$out" = "[\"the run of chosen test files by hand on ${sha:0:12}\",[[false,true]]]" ] \
    || fail "the Judge's facts of a run by hand do not name it so, or mark it whole: $out"
}
# A killed Tests run was shown as a test failure and displaced the judge's newest result.
t_tahostfault() {
  tasetup
  fx_in '
    tests() { TEST_WAIT=0 TEST_RUN=1; echo killed > "$1.test"; return 137; }
    tafile tests/x.test.sh || exit 1
    wait'
  [ "$RC" = 0 ] && jq -e '.state == "failed" and .result == null and (.reason | contains("signal"))' "$ST/testactions/"*.json >/dev/null &&
    [ "$(tanewest)" = null ] || fail "killed run counted as a test result: $(cat "$T/$CASE/run.out" "$ST/testactions/"*.json)"
}

# A restart stranded queued asks. Both prompts grew without bound and a newest-only cut loses an old rise.
t_tarestartprompts() {
  tasetup
  # A large commit could still fill the prompt with names after its diff was cut.
  local i
  for i in {0..29}; do echo changed > "$R/$i"; done
  git -C "$R" add -- {0..29} && git -C "$R" commit -qm "change mapped files" || fail "commit mapped files"
  jq -cn 'range(0;40) | {step:"test", card:("sample-" + tostring), issue:., result:"pass",
    time:(1767225600 + . | todate), times:{"tests/x.test.sh": (if . < 5 then 1 else 10 end)}}' > "$STUB/history"
  jq -cn --arg sha "$(git -C "$R" rev-parse HEAD)" '{step:"landed",card:"sample-5",issue:5,sha:$sha}' >> "$STUB/history"
  fx_in '
    TACHANGEMAX=1
    recs() { cat "$STUB/history"; }
    mapread() { jq -cn "{shared:[range(30) | tostring]}"; }
    tarun() {
      local id how
      jqget "$1" id id action how
      printf "%s" "$3" > "$STUB/$how"
      tadrop "$2"
      taput "$TESTACTS/$id.json" "$(jq -c ".state = \"done\"" <<<"$1")"
    }
    cli=claude model=m effort=low
    sha=$(git -C "$MAIN" rev-parse HEAD)
    TAMAX=0 taenqueue judge tests/x.test.sh "$sha" &&
      TAMAX=0 taenqueue explain tests/x.test.sh "$sha" &&
      runlock'
  [ "$RC" = 0 ] && [ -s "$STUB/judge" ] && [ -s "$STUB/explain" ] ||
    fail "restart left actions queued: $(cat "$T/$CASE/run.out" "$ST/testactions/"*.json)"
  grep -q '20 runs, 20 cards' "$STUB/judge" && grep -q '"card":"sample-39"' "$STUB/judge" &&
    ! grep -q 'sample-4 ' "$STUB/judge" || fail "judge history lost its newest runs or retained old cards"
  grep -q '20 runs, 20 cards' "$STUB/explain" && grep -q '"card":"sample-4"' "$STUB/explain" &&
    grep -q 'first slower run (10 s' "$STUB/explain" && grep -q '11 more files left out' "$STUB/explain" &&
    grep -q '10 more changed files left out' "$STUB/explain" && grep -q '(10 more files left out)' "$STUB/explain" &&
    ! grep -q '"card":"sample-39"' "$STUB/explain" || fail "explain history missed the rise or kept the full list"
}
tdrefused() { # <the reason> <the words of testaction debug>...
  local why=$1 out; shift
  out=$(loop testaction debug "$@" 2>&1); [ $? = 2 ] && grep -qF -- "$why" <<<"$out" || fail "testaction debug $* was not refused (exit 2) with the reason $why: $out"
  [ ! -d "$ST/testactions" ] && ! compgen -G "$STUB/td-args.*" > /dev/null && [ "$(git -C "$R" worktree list | wc -l)" = 1 ] \
    || fail "testaction debug $* started something: $(ls "$ST/testactions" "$STUB" 2>&1)"
}
