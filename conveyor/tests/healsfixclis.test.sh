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
  tune '.models.allowed.opencode = ["opencode:prov/mod-1"]'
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
  tune '.models.allowed.antigravity = ["gem-1", "gem-2-high"] | .heals.fix.second = "gem-2-high"'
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
  tune --arg d "$d" '.models.allowed.claude -= [$d]'
  for want in "$(jq -r '.models.allowed.claude[0]' "$R/.conveyor/project.json")" "$d"; do
    if [ "$want" = "$d" ]; then tune --arg d "$d" '.models.allowed.claude += [$d]'; fi
    # Only a real fix shows the model passed to the CLI and the warning the operator sees.
    hfc_run
    [[ $(head -1 "$STUB/sessions") == *"--model $want "* ]] || fail "expected fixer $want: $(cat "$STUB/sessions")"
    out=$(<"$T/$CASE/run.out")
    if [ "$want" = "$d" ]; then
      [[ $out != *"is not in force"* ]] || fail "unexpected fallback for $d: $out"
    else
      [[ $out == *"$d is not in force; $want is used"* ]] || fail "missing fallback for $d: $out"
    fi
    out=$(loop snapshot --fresh) || fail "snapshot failed for fixer $want"
    [ "$(jq -r '.selfheals.stepModels["fix.fixer"]' <<<"$out")" = "$want" ] || fail "Board default differs from fixer $want"
  done
}

# Bug it catches: the fix's three steps ran `claude` with the pack's models whatever the owner set; a step that reads
# only took a builder's model, or one that changes files a reviewer's; a write step on OpenCode could write out of its
# worktree, or the judge on Codex could write.
t_healsfixclis() {
  local out rc
  hfc_setup
  # control heals: the fixer takes a model the pack allows the builder, the judge one it allows the reviewer.
  out=$(loop control heals fix.fixer gpt-6.1-sol 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"gpt-6.1-sol is not one of the models"*"claude-haiku-5-5"* ]] || fail "fix.fixer took a model the pack allows the reviewer alone (exit $rc): $out"
  out=$(loop control heals fix.judge claude-haiku-5-5 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"claude-haiku-5-5 is not one of the models"*"gpt-6.1-sol"* ]] || fail "fix.judge took a model the pack allows the builder alone (exit $rc): $out"
  loop control heals fix.second claude-sonnet-5-5 high > /dev/null && [ "$(loop control | jq -c .heals)" = '{"fix":{"second":{"model":"claude-sonnet-5-5","effort":"high"}}}' ] \
    && loop control heals fix.second default > /dev/null && [ "$(loop control | jq -c .heals)" = null ] \
    || fail "control heals fix.second did not save {model, effort}, or default did not take it off: $(loop control 2>&1 | jq -c .heals)"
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
  # A pack's model that no list of models.allowed holds for its step starts no run, and the reason names it.
  tune '.heals.fix.second = "nope-1"'
  out=$(loop heals fix 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"heals.fix.second is nope-1, which the pack's models.allowed does not list for the builder"*"no fix started"* ]] \
    || fail "a pack's heals.fix.second in no list was not refused (exit $rc): $out"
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
  tune '.models.allowed["codex-builder"] = ["gpt-6.1-sol"]'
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

# Bug it catches: healsfixland() removed a step's branch whether its landing passed or failed, so the change of a failed
# landing, paid for and graded correct, was in no branch. Run aaaa… lands while its record is not running (land-branch
# refuses it: the landing fails); run bbbb… lands the same change; run cccc… has it again, which main holds now
# (land-branch: nothing to land), so its branch goes too and its entry is fixed, with nothing: true.
# Bug it also catches: run cccc… was recorded with main's tip as its sha, so its entry's why said "landed in" a commit
# this run did not make, and the Board counted a commit on main; now it has no sha and the mark nothing.
t_healsfixkeep() {
  setup '[]'
  mkdir -p "$R/src" && printf '%s\n' '# adds two' 'echo $((1 + 1))' > "$R/src/a.sh" && git -C "$R" add src && git -C "$R" commit -qm 'src' \
    || fail "main's src could not be committed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healsfix.sh" || exit 9
    export CONVEYOR_CARDS=$T/$CASE/cards; exec {HFLOCK}> /dev/null
    w=$T/$CASE/w sha=$(git -C "$MAIN" rev-parse HEAD); mkdir -p "$w/j" && echo src/a.sh > "$w/files" && echo src/a.sh > "$w/judgeok" \
      && git -C "$MAIN" worktree add -q --detach "$w/wt.0" "$sha" && printf "%s\n" "# prints two" "echo \$((1 + 1))" > "$w/wt.0/src/a.sh" \
      && git -C "$w/wt.0" add src/a.sh || exit 8
    for id in aaaaaaaaaaaa bbbbbbbbbbbb cccccccccccc; do
      s=running; [ $id != aaaaaaaaaaaa ] || s=done
      HFREC=$(jq -cn --arg id $id --arg s $s "{id: \$id, state: \$s, landing: []}") && taput "$HEALSFIX" "$HFREC" || exit 8
      healsfixland; echo "$id: $? $(jq -c "[.landing[] | [.landed, .reason, (.sha | type), .nothing]]" "$HEALSFIX") $(git -C "$MAIN" for-each-ref --format="%(refname:short)" "refs/heads/heals-fix/$id/")"
    done
    echo "{\"id\": \"h-1\", \"file\": \"src/a.sh\"}" | tee "$w/entries" > "$SELFHEALS" && healsfixmark && jq -r "[.result, .why, .nothing] | join(\": \")" "$w/result" \
      && jq -c .counts "$HEALSFIX" && jq -c "select(.id == \"h-1\") | .fix.nothing" "$HEALSDROPPED"'
  # Bug it also catches: healsfixmark() counted run cccc…'s entry in judgeLanded, and its mark had no nothing: true, so
  # the Board's tile, summary and chip said it landed.
  [ "$(sed 's/ $//' "$T/$CASE/run.out")" = 'aaaaaaaaaaaa: 0 [[false,"land-branch heals-fix/aaaaaaaaaaaa/judge heals-fix: only the running self-heals fix lands its own branch so; nothing landed; its branch heals-fix/aaaaaaaaaaaa/judge is kept","null",null]] heals-fix/aaaaaaaaaaaa/judge
bbbbbbbbbbbb: 0 [[true,null,"string",null]]
cccccccccccc: 0 [[true,null,"null",true]]
fixed: the judge graded the change correct; main held this change already, so this run landed no commit: true
{"judgeLanded":0,"secondLanded":0,"staleDropped":0,"open":0}
true' ] \
    || fail "a failed landing did not keep its branch and name it, a passed one kept it, or one with nothing to land named a commit or counted as landed: $(head -c 2000 "$T/$CASE/run.out")"
}

# Bug it catches: healsfixresult() gave nothing: true only to a fixed entry, so when the judge step had nothing to land
# and the second step's landing failed, its entry was kept open with no nothing flag: healsfixmark() counted it in
# judgeLanded, and the Board said it landed. The landing record is staged: land-branch's two outcomes are t_healsfixkeep's.
t_healsfixnothingopen() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in '. "$HERE/lib/healsfix.sh" || exit 9
    w=$T/$CASE/w id=dddddddddddd; mkdir -p "$w/j" && echo src/a.sh > "$w/files" && echo src/a.sh > "$w/judgeok" || exit 8
    HFREC=$(jq -cn --arg id $id "{id: \$id, state: \"running\", landing: [{step: \"judge\", branch: \"heals-fix/\(\$id)/judge\", landed: true, nothing: true},
      {step: \"second\", branch: \"heals-fix/\(\$id)/second\", landed: false, reason: \"main is red\"}]}") && taput "$HEALSFIX" "$HFREC" || exit 8
    echo "{\"id\": \"h-1\", \"file\": \"src/a.sh\"}" | tee "$w/entries" > "$SELFHEALS" && healsfixmark && jq -c "[.result, .nothing]" "$w/result" \
      && jq -c .counts "$HEALSFIX" && jq -c ".fix | [.result, .nothing]" "$SELFHEALS"'
  [ "$(cat "$T/$CASE/run.out")" = '["open",true]
{"judgeLanded":0,"secondLanded":0,"staleDropped":0,"open":1}
["open",true]' ] \
    || fail "an entry kept open by the second step's failed landing, whose judge step had nothing to land, lost nothing: true or counted as landed: $(head -c 2000 "$T/$CASE/run.out")"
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
