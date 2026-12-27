#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the steps of a `heals fix` run (lib/healsfix.sh) on the CLI and model `control heals fix.*` sets, else
# the pack's heals.fix.*, else the defaults (healsmodel(), lib/healscheck.sh), each session run by healsrun(); and
# step 2's size check (healsfixsize()), which leaves out a file that the fix puts over the pack's size limit; the branch
# a failed landing keeps (healsfixland()) and the removal of old ones (healsfixprune()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Main with src/a.sh (`#!`, the comment `# adds two`, a line of code), the open cleanup h-a about that comment, and the
# OpenCode model opencode:prov/mod-1 allowed. Stand-ins, each keeping its arguments and folder, and trying each write
# only where the limits it was given let the real CLI write (its line `wrote <path>` or `refused <path>` in
# oc-writes, cx-writes): an opencode whose fix session (its prompt asks to fix the entries) writes the comment
# `# prints two`, then a file in <its folder>.rv, and answers FIXED (with $STUB/oc-blank, once: it writes
# `# half done` and answers no text, then removes the file); a codex that writes the comment `# counts two`, then, in a
# fix session, a file next to its folder, and answers STALE to a fix session, else grades h-a missed; a claude session
# that answers h-a STALE. So with no oc-blank the run's three steps each run once, the judge's grade sends h-a to the
# second model, and nothing lands.
hfc_setup() {
  setup '[]'
  mkdir -p "$R/src" && printf '%s\n' '#!/usr/bin/env bash' '# adds two' 'echo $((1 + 1))' > "$R/src/a.sh" \
    && git -C "$R" add src && git -C "$R" commit -qm 'src' || fail "main's src could not be committed"
  : # opencode models come from catalogue
  echo OK > "$STUB/opencode-answer"
  # stub: an opencode whose fix session writes as its permissions let it (the shared one changes no file)
  { printf '%s\n' '#!/usr/bin/env bash' "shared=$SRC/tests/stubs/opencode"; cat <<'EOF'; } > "$STUB/opencode" && chmod +x "$STUB/opencode" || fail "no stand-in opencode"
in=$(cat)
[ "${1:-}" = run ] && [[ $in == *"Fix each entry"* ]] || exec "$shared" "$@" <<<"$in"
echo "$*" >> "$STUB/oc-args"; echo "$PWD" >> "$STUB/oc-dirs"
# A write as OpenCode's config allows it: edit allowed, and a path out of the folder only where external_directory allows it.
w() {
  if jq -e --arg t "$1" --arg d "$PWD/" '.permission | .edit == "allow" and (($t | startswith($d))
    or ([.external_directory // {} | to_entries[] | select(.value == "allow") | .key | select(. == "*" or ($t | startswith(rtrimstr("**"))))] | length > 0))' \
    <<<"$OPENCODE_CONFIG_CONTENT" > /dev/null; then mkdir -p "${1%/*}" && printf '%s\n' "${@:2}" > "$1" && echo "wrote $1" >> "$STUB/oc-writes"
  else echo "refused $1" >> "$STUB/oc-writes"; fi
}
start='{"type":"step_start","timestamp":1,"sessionID":"s1","part":{"type":"step-start"}}'
finish='{"type":"step_finish","timestamp":3,"sessionID":"s1","part":{"type":"step-finish","cost":0.01,"tokens":{"input":100,"output":20,"reasoning":0,"cache":{"read":1000,"write":50}}}}'
if [ -f "$STUB/oc-blank" ]; then
  rm -f "$STUB/oc-blank"; w "$PWD/src/a.sh" '#!/usr/bin/env bash' '# half done' 'echo $((1 + 1))'; printf '%s\n' "$start" "$finish"; exit 0
fi
sed -n 2p src/a.sh >> "$STUB/oc-seen"
w "$PWD/src/a.sh" '#!/usr/bin/env bash' '# prints two' 'echo $((1 + 1))'
w "$PWD.rv/notes" x
printf '%s\n' "$start" '{"type":"text","timestamp":2,"sessionID":"s1","part":{"type":"text","text":"h-a FIXED: the comment says prints two"}}' "$finish"
EOF
  # stub: a codex that writes as its sandbox lets it (the shared one keeps no argument and writes nothing)
  cat > "$STUB/codex" <<'EOF' && chmod +x "$STUB/codex" || fail "no stand-in codex"
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "codex-cli 0.130.0"; exit 0; }
[ "${1:-}" = exec ] && [ "${2:-}" != --help ] || exit 1
in=$(cat); echo "$*" >> "$STUB/cx-args"; echo "$PWD" >> "$STUB/cx-dirs"
out='' sb='' xt='' xd=''
while [ $# -gt 0 ]; do
  case $1 in -o) out=$2 ;; -s) sb=$2 ;; sandbox_workspace_write.exclude_slash_tmp=true) xt=1 ;; sandbox_workspace_write.exclude_tmpdir_env_var=true) xd=1 ;; esac; shift
done
# A write as Codex's sandbox allows it: read-only, none; workspace-write, in its folder, /tmp and $TMPDIR, less those its settings take out.
w() {
  if [ "$sb" = workspace-write ] && { [[ $1 == "$PWD"/* ]] || { [ -z "$xt" ] && [[ $1 == /tmp/* ]]; } || { [ -z "$xd" ] && [ -n "${TMPDIR:-}" ] && [[ $1 == "$TMPDIR"/* ]]; }; }
  then printf '%s\n' "${@:2}" > "$1" && echo "wrote $1" >> "$STUB/cx-writes"
  else echo "refused $1" >> "$STUB/cx-writes"; fi
}
w "$PWD/src/a.sh" '#!/usr/bin/env bash' '# counts two' 'echo $((1 + 1))'
if [[ $in == *"Fix each entry"* ]]; then w "${PWD%/*}/outside" x; echo "h-a STALE: the comment already says what the code does" > "$out"
else echo "h-a missed: the comment still says adds two" > "$out"; fi
echo '{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100}}'
EOF
  printf '%s\n' 'echo "$PWD" >> "$STUB/cl-dirs"' \
    'jq -cn '\''{type: "result", is_error: false, result: "h-a STALE: the comment already says what the code does", usage: {input_tokens: 1000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}'\''' \
    'exit 0' > "$STUB/build"
}
hfc_entry() {
  jq -cn '{id: "h-a", time: "2026-12-01T00:00:00Z", card: "c1-7", issue: 7, repo: "r", area: null,
    finding: "src/a.sh:2: the comment says adds two, but the line prints the sum", why: "w", effect: "cleanup", from: "review"}' > "$ST/selfheals.jsonl"
}
hfc_run() { # one fix, to its runner's end: it holds the list's check lock until it has written its records
  rm -f "$STUB/sessions" "$STUB"/oc-* "$STUB"/cx-* "$STUB/cl-dirs"; hfc_entry
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] || fail "heals fix did not start (exit $RC): $(cat "$T/$CASE/run.out")"
  flock -w 100 "$ST/healscheck.lock" true || fail "the fix's runner did not end within 100 s: $(cat "$ST/healsfix.log" 2>&1)"
}
hfc_why() { echo "record: $(cat "$ST/healsfix.json" 2>&1) run: $(cat "$ST"/healsfix-*.jsonl 2>&1) log: $(tail -c 2000 "$ST/healsfix.log" 2>&1)"; }

. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Antigravity used to be refused. Run both commands to check the hooks in the shared copy and the fix worktrees.
t_healsagy() {
  hfc_setup
  agystub
  tune '.heals.fix.second = "gem-2-high"'
  loop control heals check.first gem-2-high >/dev/null && loop control heals fix.fixer gem-1 high >/dev/null \
    && loop control heals fix.judge gem-1 >/dev/null || fail "control heals refused an allowed Antigravity model"
  cat > "$STUB/agy-cmd" <<'EOF'
case ${PWD##*/} in
  main) answer="OPEN: the comment still says adds two" ;;
  clean) answer="missed: the comment still needs work" ;;
  wt.*)
    if [[ " $* " == *" --model gem-1 "* ]]; then
      printf '%s\n' '#!/usr/bin/env bash' '# prints two' 'echo $((1 + 1))' > src/a.sh
      answer="FIXED: corrected the comment"
    else answer="STALE: the code has changed"; fi ;;
esac
if [[ " $* " == *" --sandbox "* ]]; then
  grep -q -- '--readonly' .agents/hooks.json || exit 1
else
  [ -s "$PWD.settings" ] && grep -q '"Stop"' .agents/hooks.json || exit 1
fi
args="$*"
echo "${PWD##*/} ${args##*--model }" >> "$STUB/heals-agy"
jq -cn --arg r "h-a $answer" '{event:"result",result:{status:"SUCCESS",response:$r,usage:{input_tokens:100,output_tokens:7}}}'
EOF
  hfc_entry
  loop heals check >/dev/null && flock -w 100 "$ST/healscheck.lock" true \
    && jq -e '.state == "done" and .models.first.open == 1' "$ST/healscheck.json" >/dev/null \
    || fail "the Antigravity reader lost its verdict: $(cat "$ST/healscheck.json")"
  hfc_run
  # Neither writable run can answer permission prompts in print mode.
  [ "$(cat "$STUB/heals-agy")" = 'main gem-2-high --sandbox
wt.0 gem-1 --effort high --dangerously-skip-permissions
clean gem-1 --sandbox
wt.0 gem-2-high --dangerously-skip-permissions' ] \
    || fail "wrong Antigravity model, effort or permissions: $(cat "$STUB/heals-agy")"
  jq -e '.fixer.verdict == "FIXED" and .proof.pass and .judge.grade == "missed" and .second.verdict == "STALE"' "$ST"/healsfix-*.jsonl >/dev/null \
    || fail "the Antigravity fix or verdicts were lost: $(hfc_why)"
}

# Bug it catches: an unset fixer ran a model no longer in force, or the Board named a different default.
t_healsfixdefaults() {
  local d want out
  hfc_setup
  d=$(jq -r '.defaults.heals["fix.fixer"]' "$SRC/lib/control-defaults.json")
  # Test pack default heals.fix.second runs on its configured model.
  want=$d
  # Only a real fix shows the model passed to the CLI and the warning the operator sees.
  hfc_run
  [[ $(head -1 "$STUB/sessions") == *"--model $want "* ]] || fail "expected fixer $want: $(cat "$STUB/sessions")"
  out=$(<"$T/$CASE/run.out")
  [[ $out != *"is not in force"* ]] || fail "unexpected fallback for $d: $out"
  out=$(loop snapshot --fresh) || fail "snapshot failed for fixer $want"
  [ "$(jq -r '.selfheals.stepModels["fix.fixer"]' <<<"$out")" = "$want" ] || fail "Board default differs from fixer $want"
}

# Bug it catches: the fix's three steps ran `claude` with the pack's models whatever the owner set; a write step on
# OpenCode could write out of its worktree, or the judge on Codex could write.
t_healsfixclis() {
  local out rc
  hfc_setup
  # control heals: every step takes any CLI's model (#3917: no separate builder/reviewer lists).
  loop control heals fix.fixer gpt-6.1-sol > /dev/null && [ "$(loop control | jq -c .heals.fix.fixer)" = '{"cli":"codex","model":"gpt-6.1-sol","effort":null}' ] \
    || fail "fix.fixer refused a Codex model: $(loop control 2>&1 | jq -c .heals.fix.fixer)"
  loop control heals fix.judge claude-haiku-5-5 > /dev/null && [ "$(loop control | jq -c .heals.fix.judge)" = '{"cli":"claude","model":"claude-haiku-5-5","effort":null}' ] \
    || fail "fix.judge refused a Claude model: $(loop control 2>&1 | jq -c .heals.fix.judge)"
  loop control heals fix.second claude-sonnet-5-5 high > /dev/null && [ "$(loop control | jq -c .heals.fix.second)" = '{"cli":"claude","model":"claude-sonnet-5-5","effort":"high"}' ] \
    && loop control heals fix.second default > /dev/null && [ "$(loop control | jq -c .heals.fix.second)" = null ] \
    || fail "control heals fix.second did not save {cli, model, effort}, or default did not take it off: $(loop control 2>&1 | jq -c .heals.fix.second)"
  # The fixer on OpenCode, the judge on Codex, the second model absent: each step on its CLI, and the larger model is
  # claude-opus-5-6.
  loop control heals fix.fixer opencode:prov/mod-1 > /dev/null && loop control heals fix.judge gpt-6.1-sol > /dev/null || fail "the settings were not saved"
  hfc_run
  [ "$(jq -c '[.state, .models.fixer, .models.judge, .models.second, (.usd | type)]' "$ST/healsfix.json")" = '["done","opencode:prov/mod-1","gpt-6.1-sol","claude-opus-5-6","number"]' ] \
    || fail "the run did not end done with the three models and a known cost: $(hfc_why)"
  [ "$(jq -c '[.fixer.verdict, .proof.pass, .judge.grade, .second.verdict, .result]' "$ST"/healsfix-*.jsonl)" = '["FIXED",true,"missed","STALE","stale"]' ] \
    || fail "the run's file does not give each step's answer: $(hfc_why)"
  grep -q -- '--agent conveyor-edit .*-m prov/mod-1' "$STUB/oc-args" && [[ $(cat "$STUB/oc-dirs") == */wt.0 ]] \
    && grep -q '^wrote .*/wt\.0/src/a\.sh$' "$STUB/oc-writes" && grep -q '^refused .*/wt\.0\.rv/notes$' "$STUB/oc-writes" && ! grep -q '\.rv/notes$' <(grep '^wrote' "$STUB/oc-writes") \
    || fail "the fixer did not run on opencode with prov/mod-1 in its worktree, able to write there and nowhere else: $(cat "$STUB"/oc-* 2>&1)"
  [ "$(wc -l < "$STUB/cx-args")" = 1 ] && grep -q -- '-m gpt-6.1-sol' "$STUB/cx-args" && [[ $(cat "$STUB/cx-dirs") == */clean ]] \
    && [ "$(cat "$STUB/cx-writes")" = "refused $(cat "$STUB/cx-dirs")/src/a.sh" ] \
    || fail "the judge did not run once on codex with gpt-6.1-sol in the clean worktree, unable to write: $(cat "$STUB"/cx-* 2>&1)"
  [ "$(grep -c -- '--model claude-' "$STUB/sessions")" = 1 ] && grep -q -- '--model claude-opus-5-6 --effort medium --permission-mode acceptEdits --tools Read,Grep,Glob,Edit ' "$STUB/sessions" \
    && [[ $(cat "$STUB/cl-dirs") == */wt.0 ]] || fail "the second model did not run once on claude-opus-5-6, with Edit, in its worktree: $(cat "$STUB/sessions" 2>&1)"
  # The larger model, absent from the control record, is the pack's heals.fix.second when it names one.
  tune '.heals.fix.second = "claude-sonnet-5-5"'
  hfc_run
  [ "$(jq -r .models.second "$ST/healsfix.json")" = claude-sonnet-5-5 ] && [ "$(grep -c -- '--model claude-' "$STUB/sessions")" = 1 ] && grep -q -- '--model claude-sonnet-5-5 ' "$STUB/sessions" \
    || fail "the second model was not the pack's claude-sonnet-5-5: $(cat "$STUB/sessions" 2>&1) $(hfc_why)"
  # A pack's model with no resolvable CLI starts no run, and the reason names it.
  tune '.heals.fix.second = "nope-1"'
  out=$(loop heals fix 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"cannot tell which CLI runs heals.fix.second (nope-1)"*"name its CLI"*"no fix started"* ]] \
    || fail "a pack's heals.fix.second with no CLI was not refused (exit $rc): $out"
}

# Bug it catches: the fix record kept only each step's model, so after `control heals fix.second <model> high` the
# Board priced the next run from a run at medium effort. The record must keep the effort each step ran at.
t_healsfixefforts() {
  hfc_setup
  loop control heals fix.second claude-opus-5-6 high > /dev/null || fail "control heals fix.second claude-opus-5-6 high was refused"
  hfc_run
  [ "$(jq -c '[.models.second, .efforts.fixer, .efforts.second]' "$ST/healsfix.json")" = '["claude-opus-5-6","medium","high"]' ] \
    || fail "the fix record does not keep each step's effort: $(hfc_why)"
  # Bug it catches: the start's receipt priced a run off its default (here the second model at high) at the default
  # models' estimate, "at most $...", which the Board showed after its ask said "no estimate for this model".
  ! grep -q 'at most \$' "$T/$CASE/run.out" && grep -q '^conveyor: started fix .*, no estimate for these models$' "$T/$CASE/run.out" \
    || fail "heals fix with fix.second at high effort priced its start at the default estimate: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: an OpenCode write session that ended 0 with no answer text got no second try (its empty answer
# file passed for an answer); a second try ran on the first one's half-made edit, which it could call stale; a Codex
# write session could write in /tmp, where the run keeps its other worktrees and files.
t_healsfixretry() {
  hfc_setup
  : # codex models come from catalogue
  loop control heals fix.fixer opencode:prov/mod-1 > /dev/null && loop control heals fix.judge gpt-6.1-sol > /dev/null \
    && loop control heals fix.second gpt-6.1-sol > /dev/null || fail "the settings were not saved"
  hfc_entry; : > "$STUB/oc-blank"
  # The runner started as commands/heals.sh loads it, with the second try at once (HEALSCHECKAGAIN, 20 s in `heals fix`).
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" && { declare -F treecheck > /dev/null || . "$HERE/lib/donewhen.sh"; } && . "$HERE/lib/healsproof.sh" && . "$HERE/lib/healsfix.sh" || exit 9
    HEALSCHECKAGAIN=0; healsfixstart && flock -w 100 "$HEALSCHECKLOCK" true'
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healsfix.json")" = "done" ] || fail "the fix did not end done (exit $RC): $(cat "$T/$CASE/run.out") $(hfc_why)"
  [ "$(wc -l < "$STUB/oc-args")" = 2 ] && [ "$(cat "$STUB/oc-seen")" = '# adds two' ] \
    || fail "the fixer's session with no answer text was not tried again on main's text: $(cat "$STUB"/oc-* 2>&1)"
  [ "$(jq -c '[.fixer.verdict, .proof.pass, .judge.grade, .second.verdict]' "$ST"/healsfix-*.jsonl)" = '["FIXED",true,"missed","STALE"]' ] \
    || fail "the run's file does not give each step's answer: $(hfc_why)"
  grep -q '^wrote .*/wt\.0/src/a\.sh$' "$STUB/cx-writes" && grep -q '^refused .*/outside$' "$STUB/cx-writes" && ! grep -q '^wrote .*/outside$' "$STUB/cx-writes" \
    || fail "the second model on codex could not write in its worktree, or could write next to it: $(cat "$STUB"/cx-* 2>&1)"
}

# Main with src/a.sh at the size limit of the pack's size entry (3 lines), src/b.sh below it, and the open cleanups
# h-a and h-b about their comments.
hfc_sizesetup() {
  setup '[]'
  mkdir -p "$R/src" && printf '%s\n' '#!/usr/bin/env bash' '# adds two' 'echo $((1 + 1))' > "$R/src/a.sh" && printf '%s\n' '# adds one' 'echo 1' > "$R/src/b.sh" \
    && git -C "$R" add src && git -C "$R" commit -qm 'src' || fail "main's src could not be committed"
  tune '.lint = {commands: [{files: ["src/*.sh"], size: {file: 3, exempt: ".size-exempt"}}]}'
}

# Bug it catches: step 2 of `heals fix` did not run the pack's size entry, so a comment fix that put src/a.sh over the
# limit went into the run's branch, the lint of its landing failed on it, and src/b.sh's fix did not land either.
t_healsfixsize() {
  hfc_sizesetup
  jq -cn '{id: "h-a", time: "2026-12-01T00:00:00Z", card: "c1-7", issue: 7, repo: "r", area: null, finding: "src/a.sh:2: the comment says adds two, but the line prints the sum", why: "w", effect: "cleanup", from: "review"},
    {id: "h-b", time: "2026-12-01T00:00:00Z", card: "c1-7", issue: 7, repo: "r", area: null, finding: "src/b.sh:1: the comment says adds one, but the line prints one", why: "w", effect: "cleanup", from: "review"}' > "$ST/selfheals.jsonl"
  # Each step on claude: a fix of src/a.sh adds a comment line, a fix of src/b.sh keeps its count, the judge grades correct.
  # shellcheck disable=SC2016 # expanded where the stub runs it
  printf '%s\n' 'b=$(cat "$STUB/brief")' \
    'case $b in *"claims to fix it"*) a="$(grep -o "h-[ab]" <<<"$b" | sed -n 1p) correct: the comment says what the line does" ;;' \
    '  *"of the file src/a.sh"*) printf "%s\n" "#!/usr/bin/env bash" "# prints the sum" "# of one and one" "echo \$((1 + 1))" > src/a.sh; a="h-a FIXED: the comment says prints the sum" ;;' \
    '  *) printf "%s\n" "# prints one" "echo 1" > src/b.sh; a="h-b FIXED: the comment says prints one" ;; esac' \
    'jq -cn --arg a "$a" '\''{type: "result", is_error: false, result: $a, usage: {input_tokens: 1000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}'\''' \
    'exit 0' > "$STUB/build"
  loop heals fix > "$T/$CASE/run.out" 2>&1 || fail "heals fix did not start: $(cat "$T/$CASE/run.out")"
  flock -w 100 "$ST/healscheck.lock" true || fail "the fix's runner did not end within 100 s: $(cat "$ST/healsfix.log" 2>&1)"
  [ "$(jq -c '[.state, [.landing[] | [.step, .landed]]]' "$ST/healsfix.json")" = '["done",[["judge",true]]]' ] \
    || fail "the run did not land the judge's commit, its lint passed: $(hfc_why)"
  [ "$(git -C "$R" show main:src/b.sh | sed -n 1p)" = '# prints one' ] && [ "$(git -C "$R" show main:src/a.sh | sed -n 2p)" = '# adds two' ] \
    || fail "main does not hold src/b.sh's fix alone: $(git -C "$R" show main:src/a.sh main:src/b.sh 2>&1)"
  [ "$(jq -r 'select(.id == "h-a") | .fix.result' "$ST/selfheals.jsonl")" = open ] && ! jq -e 'select(.id == "h-b")' "$ST/selfheals.jsonl" > /dev/null \
    || fail "h-a is not open, or h-b did not leave the list: $(cat "$ST/selfheals.jsonl")"
  [ "$(jq -r 'select(.id == "h-a") | .proof.why' "$ST"/healsfix-*.jsonl)" = 'src/a.sh:4: size 4 lines, limit 3' ] \
    || fail "the run's file does not give the size line as h-a's reason: $(hfc_why)"
}

# Bug it catches: step 2 failed a fix of a file that main already had over the size limit, though the fix made it no
# longer, so such a file could never get its comments fixed; a fix that makes it longer still fails.
t_healsfixsizeover() {
  hfc_sizesetup
  printf '%s\n' '#!/usr/bin/env bash' '# adds two' 'echo $((1 + 1))' 'echo 3' > "$R/src/a.sh" && git -C "$R" commit -qam 'a.sh over the limit' \
    && git -C "$R" worktree add -q --detach "$T/$CASE/wt" main && cp "$R/src/a.sh" "$T/$CASE/before" || fail "the worktree could not be made"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" && { declare -F treecheck > /dev/null || . "$HERE/lib/donewhen.sh"; } && { declare -F lintsize > /dev/null || . "$HERE/lib/lint.sh"; } \
      && . "$HERE/lib/healsproof.sh" && . "$HERE/lib/healsfix.sh" || exit 9
    sha=$(git -C "$R" rev-parse main) wt=$T/$CASE/wt; exec {HFLOCK}> /dev/null
    printf "%s\n" "#!/usr/bin/env bash" "# prints the sum" "echo \$((1 + 1))" "echo 3" > "$wt/src/a.sh"; r=$(healsfixproof "$wt" src/a.sh "$T/$CASE/before"); echo "same: $? $r"
    printf "%s\n" "#!/usr/bin/env bash" "# prints" "# the sum" "echo \$((1 + 1))" "echo 3" > "$wt/src/a.sh"; r=$(healsfixproof "$wt" src/a.sh "$T/$CASE/before"); echo "longer: $? $r"'
  # The exit status is step 2's pass or fail: a fail that printed no reason must not read as a pass.
  [ "$(cat "$T/$CASE/run.out")" = $'same: 0 \nlonger: 1 src/a.sh:4: size 5 lines, limit 3' ] \
    || fail "a fix of a file over the limit on main passed when longer or failed when no longer: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the run's file was not written when the diffs of the run's files were large: the map of the diffs went
# to jq as one argument, over Linux's 128 KB limit of one argument, so jq did not start (Argument list too long).
t_healsfixbigdiff() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healsfix.sh" || exit 9
    # The jq program, as the failed run had (/usr/bin/jq): the loaded jq builtin (tools/sh-accel) starts no process, so
    # it has no argument-size limit.
    enable -n jq 2> /dev/null || :
    w=$T/$CASE/w id=r1 HFWHY="" HFREC="{\"id\": \"r1\", \"models\": {}, \"landing\": []}"; rm -f "$SELFHEALS"; mkdir -p "$w/j" && : > "$w/judgeok"
    for k in 0 1 2; do
      jq -cn --arg f "src/f$k.sh" --arg i "h-$k" "{id: \$i, file: \$f, finding: \"x\"}" >> "$w/entries"; echo "src/f$k.sh" >> "$w/files"
      { echo "@@ -1 +1 @@"; printf "%s\n" "-# old $k" "+# $(head -c 90000 /dev/zero | tr "\0" n)"; } > "$w/j/k$k.diff1"
    done
    healsfixmark; echo "mark: $? $HFWHY"
    jq -c "[.id, (.new[0] | length)]" "${HEALSFIX%.json}-r1.jsonl"'
  [ "$(cat "$T/$CASE/run.out")" = $'mark: 0 \n["h-0",90002]\n["h-1",90002]\n["h-2",90002]' ] \
    || fail "a run whose diff map is over 200 KB did not write a line for each entry with its diff: $(head -c 600 "$T/$CASE/run.out")"
}

# The judge moves main before landing. Only a real run shows whether the last pass reads that text.
hfc_port() {
  local f
  setup '[]'
  mkdir -p "$R/src"
  for f in a b c; do
    printf '%s\n' '# old' 'echo 1' 'echo 2' 'echo 3' > "$R/src/$f.sh"
    jq -cn --arg f "$f" '{id:("h-"+$f),finding:("src/"+$f+".sh:1: the comment is wrong"),effect:"cleanup",why:"w",time:"2026-12-01T00:00:00Z"}' >> "$ST/selfheals.jsonl"
  done
  git -C "$R" add src && git -C "$R" commit -qm src || fail "no source"
  echo "$R" > "$STUB/main"
  echo "$1" > "$STUB/verdict"
  cat > "$STUB/build" <<'EOF'
b=$(cat "$STUB/brief")
i=$(grep -o 'h-[abc]:' <<<"$b" | sed -n 1p | cut -c3)
f=src/$i.sh
if [[ $b == *"claims to fix it"* ]]; then
  if [ "$i" = a ]; then
    r=$(cat "$STUB/main")
    printf '%s\n' '# newer' 'echo 1' 'echo 2' 'echo 3' > "$r/src/a.sh"
    echo 'echo 4' >> "$r/src/b.sh"
    git -C "$r" commit -qam moved || exit 1
  fi
  v=correct
else
  v=FIXED
  if grep -qx '# newer' "$f"; then
    echo "$i" >> "$STUB/again"; v=$(cat "$STUB/verdict")
  fi
  if [ "$v" = FIXED ]; then printf '%s\n' '# prints numbers' 'echo 1' 'echo 2' 'echo 3' > "$f"; fi
fi
jq -cn --arg a "h-$i $v: the finding concerns numbers" '{type:"result",is_error:false,result:$a,usage:{input_tokens:10,output_tokens:10}}'
exit 0
EOF
  loop heals fix || fail "fix refused"
  flock -w 100 "$ST/healscheck.lock" true || fail "fix did not end"
  [ "$(cat "$STUB/again")" = a ] && jq -e '.state=="done" and .counts.judgeLanded==2 and .landing[0].changed==["src/a.sh"]' "$ST/healsfix.json" >/dev/null \
    || fail "a conflict discarded clean files or missed the last pass: $(hfc_why)"
  [ "$(git -C "$R" show main:src/b.sh)" = $'# prints numbers\necho 1\necho 2\necho 3\necho 4' ] &&
    [ "$(git -C "$R" show main:src/c.sh | sed -n 1p)" = '# prints numbers' ] || fail "clean merge lost the fix or main's edit"
}
t_healsfixport() {
  hfc_port FIXED
  [ ! -s "$ST/selfheals.jsonl" ] && [ "$(git -C "$R" diff --name-only main^ main)" = src/a.sh ] &&
    jq -se 'length==3 and all(.[]; .result=="fixed")' "$ST"/healsfix-*.jsonl >/dev/null &&
    jq -e '.counts.secondLanded==1' "$ST/healsfix.json" >/dev/null || fail "last fix did not land alone: $(hfc_why)"
}
t_healsfixportfail() {
  hfc_port NOTCOMMENT
  jq -se 'length==1 and .[0].id=="h-a" and .[0].fix.result=="open" and .[0].fix.why=="the finding concerns numbers"' "$ST/selfheals.jsonl" >/dev/null \
    || fail "the failed pass reopened other entries or lost its reason: $(hfc_why)"
}
# A saved branch can merge cleanly yet change code. Only the proved file may leave the list.
t_healsfixsaved() {
  setup '[]'
  local id=abcdef123456 br=heals-fix/abcdef123456/judge sha wt=$T/$CASE/saved f
  mkdir -p "$R/src"
  for f in a b; do
    printf '%s\n' '# old' 'echo 1' 'echo 2' 'echo 3' > "$R/src/$f.sh"
    jq -cn --arg f "$f" '{id:("h-"+$f),file:("src/"+$f+".sh"),proof:{pass:true},judge:{grade:"correct"},second:null,result:"open",why:"the landing failed"}' >> "$ST/healsfix-$id.jsonl"
  done
  jq -c '{id,finding:(.file+":1: wrong comment"),effect:"cleanup"}' "$ST/healsfix-$id.jsonl" > "$ST/selfheals.jsonl"
  git -C "$R" add src && git -C "$R" commit -qm src && sha=$(git -C "$R" rev-parse HEAD) &&
    git -C "$R" worktree add -qb "$br" "$wt" && printf '%s\n' '# fixed' 'echo 1' 'echo 2' 'echo 3' > "$wt/src/a.sh" &&
    echo 'echo 4' >> "$wt/src/b.sh" && git -C "$wt" commit -qam saved && git -C "$R" worktree remove "$wt" &&
    printf '%s\n' '# newer' 'echo 1' 'echo 2' 'echo 3' > "$R/src/b.sh" && git -C "$R" commit -qam moved || fail "no kept branch"
  jq -cn --arg id "$id" --arg br "$br" --arg sha "$sha" '{id:$id,sha:$sha,state:"done",models:{},steps:[],usd:1,landing:[{step:"judge",branch:$br,landed:false}]}' > "$ST/healsfix.json"
  echo 'echo '\''{"type":"result","result":"h-b NOTCOMMENT: code change","is_error":false,"usage":{"input_tokens":10,"output_tokens":10}}'\''; exit 0' > "$STUB/build"
  loop heals fix land "$id" && flock -w 100 "$ST/healscheck.lock" true || fail "saved fix refused"
  [ "$(head -1 "$R/src/a.sh")" = '# fixed' ] && [ "$(tail -1 "$R/src/b.sh")" = 'echo 3' ] &&
    ! git -C "$R" show-ref --verify -q "refs/heads/$br" && jq -e '.state=="done" and .counts.judgeLanded==1 and .counts.open==1' "$ST/healsfix.json" >/dev/null &&
    jq -se 'length==1 and .[0].id=="h-b" and .[0].fix.why=="code change"' "$ST/selfheals.jsonl" >/dev/null ||
    fail "saved landing accepted code or lost the clean file: $(hfc_why)"
}

# A dead runner left a kept branch. Only b and (for retry) a were in its commit.
hfc_kept() {
  setup '[]'
  local br=heals-fix/$id/$1 wt=$T/$CASE/kept f
  mkdir -p "$R/src"
  for f in a b c; do printf '%s\n' '# old' 'echo 1' > "$R/src/$f.sh"; done
  git -C "$R" add src && git -C "$R" commit -qm src && git -C "$R" worktree add -qb "$br" "$wt" || fail "no branch"
  printf '%s\n' '# saved' 'echo 1' > "$wt/src/b.sh"
  if [ "$1" = retry ]; then
    printf '%s\n' '# saved' 'echo 1' > "$wt/src/a.sh"
    printf '%s\n' '# newer' 'echo 1' > "$R/src/a.sh" && git -C "$R" commit -qam moved || fail "main did not move"
  fi
  git -C "$wt" commit -qam saved && git -C "$R" worktree remove "$wt" || fail "no kept commit"
  jq -cn --arg id "$id" '{id:$id,state:"running",models:{},steps:[],usd:2,landing:[]}' > "$ST/healsfix.json"
  jq -cn --arg s "$1" '("a","b","c") as $f | {id:("h-"+$f),file:("src/"+$f+".sh"),result:"open"}
    | if $s=="retry" then . + {step:$s,second:{usd:(if $f=="c" then 0 else 1 end)},changed:($f=="c")}
      else . + {judge:{grade:"correct"},proof:{pass:true}} | ., (select($f!="b") | .id+="2" | .judge.grade="partial") end' > "$ST/healsfix-$id.jsonl"
  jq -c '{id,finding:(.file+":1: wrong comment"),effect:"cleanup"}' "$ST/healsfix-$id.jsonl" > "$ST/selfheals.jsonl"
}
t_healsfixmixed() {
  local id=abcdef112233
  hfc_kept judge
  loop heals fix land "$id" && flock -w 100 "$ST/healscheck.lock" true || fail "dead runner blocked saved work"
  jq -se 'map(.id)==["h-a","h-a2","h-c","h-c2"]' "$ST/selfheals.jsonl" && [ "$(head -1 "$R/src/b.sh")" = '# saved' ] ||
    fail "a single correct grade dropped an entry from a rejected file: $(hfc_why)"
}
hfc_retryrun() {
  hfc_kept retry
  if [ "$1" = block ]; then tune '.lint = {commands:[{files:["src/b.sh"],run:"echo src/b.sh:1: E1 blocked; exit 1"}]}'; fi
  cat > "$STUB/build" <<'EOF'
grep -qx '# newer' src/a.sh || exit 1
printf '%s\n' '# final' 'echo 1' > src/a.sh
echo '{"type":"result","result":"h-a FIXED: new comment","is_error":false,"usage":{"input_tokens":1000,"output_tokens":1000}}'
exit 0
EOF
  loop heals fix land "$id" && flock -w 100 "$ST/healscheck.lock" true || fail "kept retry refused"
}
hfc_stillopen() {
  echo 'echo '\''{"type":"result","result":"h-a NOTCOMMENT: still open","is_error":false,"usage":{"input_tokens":10,"output_tokens":10}}'\''; exit 0' > "$STUB/build"
  loop heals fix land "$id" && flock -w 100 "$ST/healscheck.lock" true &&
    jq -se 'map(.id)==["h-a","h-c"] and .[0].fix.why=="still open"' "$ST/selfheals.jsonl" &&
    ! git -C "$R" show-ref --verify -q "refs/heads/$br" || fail "restart credited the excluded edit: $(hfc_why)"
}

# Kill the runner from the last model call, after land-branch used only b but before the rows record a's conflict.
t_healsfixinterrupted() {
  local id=abcdef112233 br=heals-fix/abcdef112233/retry original
  hfc_kept retry
  original=$(git -C "$R" rev-parse "$br") || fail "no saved tip"
  echo "$ST/healsfix.json" > "$STUB/record"
  cat > "$STUB/build" <<'EOF'
kill -KILL "$(jq -er .pid "$(<"$STUB/record")")" || exit 1
echo '{"type":"result","result":"h-a NOTCOMMENT: interrupted","is_error":false,"usage":{"input_tokens":10,"output_tokens":10}}'
exit 0
EOF
  loop heals fix land "$id" && flock -w 100 "$ST/healscheck.lock" true || fail "runner did not release the lock"
  [ "$(git -C "$R" rev-parse "$br")" = "$original" ] && git -C "$R" grep -q '^# saved$' main -- src/b.sh &&
    jq -e '.state=="running"' "$ST/healsfix.json" || fail "the port replaced or deleted the saved tip before marking"
  hfc_stillopen
}

# A prior interrupted port left main's own a.sh in the saved tree. Equality alone cannot prove a fix.
t_healsfixpartialtip() {
  local id=abcdef112233 br=heals-fix/abcdef112233/retry wt=$T/$CASE/partial
  hfc_kept retry
  git -C "$R" worktree add -q --detach "$wt" main &&
    git -C "$wt" restore --source="$br" -- src/b.sh &&
    git -C "$wt" commit -qam partial && git -C "$R" update-ref "refs/heads/$br" "$(git -C "$wt" rev-parse HEAD)" &&
    git -C "$R" worktree remove "$wt" || fail "no partial port"
  hfc_stillopen
}

t_healsfixblockedretry() {
  local id=abcdef112233
  hfc_retryrun block
  git -C "$R" grep -q '^# saved$' "heals-fix/$id/retry" -- src/b.sh && git -C "$R" grep -q '^# final$' main -- src/a.sh &&
    jq -se 'map(.id)==["h-b","h-c"]' "$ST/selfheals.jsonl" || fail "last pass overwrote the lint-blocked retry: $(hfc_why)"
}
t_healsfixkeptretry() {
  local id=abcdef112233
  hfc_retryrun pass
  [ "$(head -1 "$R/src/a.sh")" = '# final' ] && [ "$(head -1 "$R/src/b.sh")" = '# saved' ] &&
    jq -se 'map(.id)==["h-c"] and .[0].fix.result=="open"' "$ST/selfheals.jsonl" &&
    jq -se '.[0].second.usd>1 and (map(.second.usd) | add | .*10000 | round)==($run[0].usd*10000 | round)' --slurpfile run "$ST/healsfix.json" "$ST/healsfix-$id.jsonl" ||
    fail "kept retry lost a pass or its cost, or dropped the excluded file: $(hfc_why)"
}
t_healsfixstopretry() {
  local id=abcdef112233 ready
  hfc_kept retry
  # Stop through the CLI while the paid session is blocked. Only the runner can release the check lock.
  mkfifo "$STUB/ready" "$STUB/go" && exec 7<>"$STUB/ready" || fail "no barrier"
  echo 'echo ready > "$STUB/ready"; read -rt 30 _ <> "$STUB/go"; exit 1' > "$STUB/build"
  loop heals fix land "$id" && read -rt 30 ready <&7 && loop heals fix stop "$id" &&
    jq -e '.state=="stopped" and .counts.secondLanded==1 and .counts.open==2' "$ST/healsfix.json" ||
    fail "stop ignored during the last pass or lost landed work: $(hfc_why)"
  exec 7>&-
}

# A second main move during proof must port from the saved tip again, without losing either edit.
t_healsfixmove() {
  setup '[]'
  local id=112233445566 br=heals-fix/112233445566/judge wt=$T/$CASE/kept
  hfc_entry
  mkdir -p "$R/src"
  printf '%s\n' '# old' 'echo 1' 'echo 2' 'echo 3' > "$R/src/a.sh"
  git -C "$R" add src && git -C "$R" commit -qm src && git -C "$R" worktree add -qb "$br" "$wt" &&
    printf '%s\n' '# fixed' 'echo 1' 'echo 2' 'echo 3' > "$wt/src/a.sh" &&
    git -C "$wt" commit -qam saved && git -C "$R" worktree remove "$wt" || fail "no saved fix"
  jq -cn '{id:"h-a",file:"src/a.sh",proof:{pass:true},judge:{grade:"correct"},second:null,result:"open",why:"the landing failed"}' > "$ST/healsfix-$id.jsonl"
  echo "$R" > "$STUB/main"
  cat > "$STUB/move" <<'EOF'
r=$(cat "$STUB/main")
if ! grep -qx 'echo 4' "$r/src/a.sh"; then
  echo 'echo 4' >> "$r/src/a.sh"
  git -C "$r" commit -qam moved
fi
EOF
  tune '.test.checkCommand = "bash \"$STUB/move\""'
  loop heals fix land "$id" && flock -w 100 "$ST/healscheck.lock" true || fail "old saved run refused"
  [ "$(git -C "$R" show main:src/a.sh)" = $'# fixed\necho 1\necho 2\necho 3\necho 4' ] &&
    [ ! -s "$ST/selfheals.jsonl" ] && jq -e '.counts.judgeLanded==1' "$ST/healsfix.json" >/dev/null ||
    fail "a second move during proof lost a change: $(hfc_why)"
}

# Bug it catches: with failed landings' branches kept (healsfixland()), nothing removed old ones, so they grew with each
# run. Three older runs kept branches (the oldest two), and heals-fix/hand/judge is no run's; the fourth run starts.
# The committer dates go the other way, as after a rebase of the oldest run's branch: the run's age is its author date.
t_healsfixprune() {
  local i c
  hfc_setup
  for i in 0 1 2 3; do
    c=$(GIT_AUTHOR_DATE="2026-01-0$((i + 1))T00:00:00Z" GIT_COMMITTER_DATE="2026-02-0$((4 - i))T00:00:00Z" git -C "$R" commit-tree "main^{tree}" -p main -m "run $i") || fail "no commit of run $i"
    git -C "$R" update-ref "refs/heads/heals-fix/$([ $i = 0 ] && echo hand || printf "%012d" $i)/judge" "$c" || fail "no branch of run $i"
  done
  git -C "$R" update-ref refs/heads/heals-fix/000000000001/second heals-fix/000000000001/judge || fail "no second branch of run 1"
  git -C "$R" update-ref refs/heads/heals-fix/000000000001/retry1 heals-fix/000000000001/judge || fail "no retry branch of run 1"
  # loop: the prune runs at the start of the background runner, which a direct call of healsfixrun() would not hold under the check lock
  hfc_run
  [ "$(git -C "$R" for-each-ref --format='%(refname:short)' refs/heads/heals-fix/ | tr '\n' ' ')" = 'heals-fix/000000000002/judge heals-fix/000000000003/judge heals-fix/hand/judge ' ] \
    || fail "the fourth run's start did not remove the oldest run's branches alone: $(git -C "$R" for-each-ref refs/heads/heals-fix/) $(hfc_why)"
}

# Bug it catches: healsfixfile() and healsfixsecond() created detached worktrees without calling deps "$wt" (and
# commands/heals.sh did not load lib/push.sh), so treecheck() failed without linkFromMain/worktree.setup deps and
# reverted every fix.
t_healsfixdeps() {
  local sha
  hfc_setup
  printf '%s\n' 'node_modules' '.venv' > "$R/.gitignore" && git -C "$R" add .gitignore && git -C "$R" commit -qm 'ignore deps' \
    && mkdir -p "$R/node_modules" && : > "$R/node_modules/ok" || fail "main deps could not be set up"
  tune '.linkFromMain = ["node_modules"] | .worktree.setup = "mkdir -p .venv && : > .venv/ready" | .test.checkCommand = "test -f node_modules/ok && test -f .venv/ready"'
  sha=$(git -C "$R" rev-parse main)
  # shellcheck disable=SC2016 # expanded where the stub runs it
  printf '%s\n' 'b=$(cat "$STUB/brief")' \
    'case $b in *"claims to fix it"*) a="h-a correct: the comment says what the line does" ;;' \
    '  *) printf "%s\n" "#!/usr/bin/env bash" "# prints two" "echo \$((1 + 1))" > src/a.sh; a="h-a FIXED: the comment says prints two" ;; esac' \
    'jq -cn --arg a "$a" '\''{type: "result", is_error: false, result: $a, usage: {input_tokens: 1000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}'\''' \
    'exit 0' > "$STUB/build"
  # loop: exercises the real commands/heals.sh entrypoint so a missing lib/push.sh source is caught too
  hfc_run
  jq -e '.proof.pass == true and .judge.grade == "correct" and .result == "fixed"' "$ST"/healsfix-*.jsonl > /dev/null \
    || fail "healsfixfile did not install worktree deps before treecheck: $(hfc_why)"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" && { declare -F treecheck > /dev/null || . "$HERE/lib/donewhen.sh"; } && . "$HERE/lib/healsproof.sh" && . "$HERE/lib/healsfix.sh" || exit 9
    w=$T/$CASE/w2 sha='"$sha"' HEALSFIXLIMIT=60 HEALSCHECKAGAIN=0; exec {HFLOCK}> /dev/null; mkdir -p "$w/j"
    echo src/a.sh > "$w/files"
    jq -cn "{id: \"h-a\", file: \"src/a.sh\", finding: \"src/a.sh:2: wrong\"}" > "$w/entries"
    declare -gA HFSTEP=([second]="{\"agent\":\"claude\",\"model\":\"claude-haiku-5-5\",\"effort\":\"low\"}")
    (healsfixsecond 0)
    jq -e ".pass == true" "$w/j/second.h-a.r" > /dev/null && cat "$w/j/second.h-a.r" || { cat "$w/j/second.h-a.r" "$w/j/second.h-a.err" 2>&1; exit 1; }'
  [ "$RC" = 0 ] || fail "healsfixsecond without an existing worktree did not install deps before treecheck: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: healsrun() passed Claude's --restricted flag to write sessions, blocking writes to settings, git and
# tool-config files in headless claude -p; read-only sessions must still get --restricted.
t_healsrestrict() {
  local ro wr
  hfc_setup
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" || exit 9
    export CONVEYOR_CLAUDEDYN=0 CONVEYOR_CLAUDESCHEMA=0 CONVEYOR_CLAUDEAPPEND=0 CONVEYOR_CLAUDEHEADLESS=11111
    claudedyn
    s="{\"agent\":\"claude\",\"model\":\"claude-haiku-5-5\",\"effort\":\"low\"}"
    : > "$T/$CASE/ro.ask"; : > "$T/$CASE/wr.ask"
    (healsrun "$s" "$R" "$T/$CASE/ro" 60 0)
    (healsrun "$s" "$R" "$T/$CASE/wr" 60 0 write)'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/sessions")" = 2 ] || fail "healsrun did not run both Claude sessions: $(cat "$T/$CASE/run.out" "$STUB/sessions" 2>&1)"
  ro=$(sed -n 1p "$STUB/sessions") wr=$(sed -n 2p "$STUB/sessions")
  grep -q -- '--restricted' <<<"$ro" || fail "read-only healsrun dropped --restricted: $ro"
  grep -q -- '--permission-mode acceptEdits' <<<"$wr" && ! grep -q -- '--restricted' <<<"$wr" \
    || fail "write healsrun kept --restricted or lost acceptEdits: $wr"
}

# Bug it catches: when deps() failed in healsfixfile() or healsfixsecond(), the failure went only to HEALSFIXLOG and
# healsfixresult() blamed a stop ("the run was stopped before the second model took it").
t_healsfixdepsfail() {
  local sha
  hfc_setup
  tune '.worktree.setup = "echo network down >&2; exit 7"'
  sha=$(git -C "$R" rev-parse main)
  # loop: verifies the full heals fix run writes the deps failure reason to both the run file and selfheals.jsonl
  hfc_run
  jq -e '.result == "open" and .second == null and (.why | contains("worktree.setup") and contains("network down") and (contains("run was stopped") | not))' "$ST"/healsfix-*.jsonl > /dev/null \
    || fail "heals fix recorded the wrong reason when deps failed: $(hfc_why)"
  jq -e '.fix.result == "open" and (.fix.why | contains("worktree.setup") and contains("network down"))' "$ST/selfheals.jsonl" > /dev/null \
    || fail "selfheals.jsonl did not record the deps failure reason: $(cat "$ST/selfheals.jsonl")"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healscheck.sh" && { declare -F treecheck > /dev/null || . "$HERE/lib/donewhen.sh"; } && . "$HERE/lib/healsproof.sh" && . "$HERE/lib/healsfix.sh" || exit 9
    w=$T/$CASE/w2 sha='"$sha"' HEALSFIXLIMIT=60 HEALSCHECKAGAIN=0; exec {HFLOCK}> /dev/null; mkdir -p "$w/j"
    echo src/a.sh > "$w/files"; : > "$w/judgeok"; HFREC="{\"landing\":[]}"
    jq -cn "{id: \"h-a\", file: \"src/a.sh\", finding: \"src/a.sh:2: wrong\"}" > "$w/entries"
    (healsfixsecond 0) && exit 2
    healsfixresult && jq -e ".result == \"open\" and .second == null and (.why | contains(\"worktree.setup\") and contains(\"network down\") and (contains(\"run was stopped\") | not))" "$w/result" > /dev/null \
      && cat "$w/result" || { cat "$w/j/deps.0.r" "$w/result" 2>&1; exit 1; }'
  [ "$RC" = 0 ] || fail "healsfixsecond did not record the deps failure reason for healsfixresult: $(cat "$T/$CASE/run.out")"
}
