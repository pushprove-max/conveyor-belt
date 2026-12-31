# SPDX-License-Identifier: Apache-2.0
# Case helpers of opencode.test.sh: the builder seat on OpenCode, with a stub `opencode`.

# Read the engine's CLI list and command map from lib/paths.sh once, so occlis() never repeats them.
if [ -z "${CLINAMES:-}" ]; then
  CLINAMES=''
  declare -gA CLIBIN=()
  eval "$(grep -E '^(CLINAMES=|declare -gA CLIBIN=)' "$SRC/lib/paths.sh")"
fi

# Write fresh host CLI metadata ($ST/clis.json) for the CLIs currently on PATH (px: false, current timestamp), so
# hostclis due and seatready() skip redundant host CLI discovery probes; call again whenever PATH or stubs change.
occlis() { # [opencode models json, default ["prov/mod-1"]]
  [ -n "$CLINAMES" ] || fail "CLINAMES could not be read from $SRC/lib/paths.sh"
  local om=${1:-[\"prov/mod-1\"]} clis=() seen=() c v
  for c in $CLINAMES; do
    command -v "${CLIBIN[$c]:-$c}" >/dev/null || continue
    seen+=("\"$c\"")
    if [ "$c" = opencode ]; then v=$om; else v=null; fi
    clis+=("\"$c\":$v")
  done
  local IFS=,
  printf '{"at":%d,"clis":{%s},"px":false,"seen":[%s]}\n' "$EPOCHSECONDS" "${clis[*]}" "${seen[*]}" > "$ST/clis.json"
}

# A fresh report of the CLIs (occlis()) that gives the models of the case's builder and reviewer seats: names() then asks no CLI
# for its models, whose stub would print to the session's output and record a call of its own, and a judge can still be
# picked (with no model in the report there is none). Bug: main was red once names() asked each CLI (#4037).
seedclis() {
  occlis null
  jq -e --slurpfile c "$ST/control.json" 'reduce ($c[0] | .model, .reviewer) as $seat (.; .clis[$seat.cli] += [$seat.model])' \
    "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json" || fail "could not add the seats' models to the CLIs' report"
}

# The session's private /tmp hides fe_tracepath's links. Link the fixture to Node itself.
guardnode() {
  local node
  node=$(type -P node) && node=$(p_realpath "$node") && ln -s "$node" "$STUB/node" || fail "could not put node on the guard's PATH"
}

# Base OpenCode fixture ($FIXTURE.oc, built once per run via template()): main, origin, stub with the OpenCode stub and
# GO review, issue #7, control.json set to opencode:prov/mod-1 at no effort, and pack template with
# Shared OpenCode fixture helper.
ocbase() { # <folder>
  mkdir -p "$1" && cp -a "$FIXTURE/main" "$FIXTURE/stub" "$FIXTURE/origin" "$1/" || return 1
  echo "[$(issue 7 2026-01-01)]" > "$1/stub/issues.json" && echo "$GO" > "$1/stub/review.1" || return 1
  jq '.models = (.models // {})' "$FIXTURE/project.json.tmpl" > "$1/project.json.tmpl" \
    && jq -c '.model = {model: "opencode:prov/mod-1", effort: null}' "$1/main/conveyor/state/control.json" > "$1/c.new" \
    && mv "$1/c.new" "$1/main/conveyor/state/control.json" || return 1
  # stub: an OpenCode that records how the engine started it and what it was given
  cat > "$1/stub/opencode" <<'EOF'
#!/usr/bin/env bash
[ "$1" != --version ] || { [ -f "$STUB/oc-version" ] && cat "$STUB/oc-version" || echo 'opencode v2.4.4'; exit 0; }
[ "$*" != 'run --help' ] || { [ -f "$STUB/oc-help" ] && cat "$STUB/oc-help" || printf '%s\n' '  --archived' '  --standalone'; exit 0; }
[ "$1" != models ] || { echo prov/mod-1; exit 0; }
[ "$1" != session ] || { echo "$*" >> "$STUB/oc-deleted"; exit 0; }
# The release notes after landing must not rerun the build script or overwrite its launch record.
if [[ "$*" == *'--agent conveyor-readonly '* && ( ${PWD##*/} == draft || ${PWD##*/} == rewrite ) ]]; then
  echo '{"type":"text","part":{"text":"{\"built\":[\"Added a second line to a.txt.\"],\"decisions\":[]}"}}'
  echo '{"type":"step_finish","part":{"cost":0.01,"tokens":{"input":1,"output":1}}}'
  exit 0
fi
cat > "$STUB/oc-brief"; { echo "$*"; pwd; } > "$STUB/oc-run"
: > "$STUB/oc-env"
for k in CLAUDE_PROJECT_DIR CONVEYOR_GUARD_SETTINGS OPENCODE_CONFIG OPENCODE_DISABLE_PROJECT_CONFIG; do
  [ "${!k+x}" != x ] || printf '%s=%s\n' "$k" "${!k}" >> "$STUB/oc-env"
done
[ -z "${OPENCODE_CONFIG:-}" ] || cp "$OPENCODE_CONFIG" "$STUB/oc-config"
. "$STUB/oc-cmd"
EOF
  chmod +x "$1/stub/opencode"
}

# Warm OpenCode fixture ($FIXTURE.ocwarm, built once per run via template()): $FIXTURE.oc with tunables.apiPause = 0.02.
ocwarmbase() { # <folder>
  { flock 9 && template oc ocbase 9>&-; } 9>"$FIXTURE.oc.lock" || return 1
  mkdir -p "$1" && cp -a "$FIXTURE.oc/main" "$FIXTURE.oc/stub" "$FIXTURE.oc/origin" "$1/" \
    && jq '.tunables.apiPause = 0.02' "$FIXTURE.oc/project.json.tmpl" > "$1/project.json.tmpl"
}

# One issue, #7, its builder an OpenCode model at no effort (no variant), its review a GO, and a stub `opencode`: it says its
# version ($STUB/oc-version, else the 2.x line `opencode v2.4.4`), the options of `run --help` ($STUB/oc-help, else --standalone and
# --archived) and its one model (`opencode models`), adds the arguments of `opencode session delete` (the engine's
# cleanup, ocpurge()) to $STUB/oc-deleted and records nothing else for it; for a run, it keeps the prompt it was
# given on stdin (oc-brief), its arguments and folder (oc-run), the environment the engine gave it (oc-env) and its config file (oc-config), then runs $STUB/oc-cmd.
# With `warm`, uses the cached template with tunables.apiPause = 0.02.
ocsetup() { # [warm]
  local t=oc fn=ocbase f
  [ "${1:-}" != warm ] || { t=ocwarm fn=ocwarmbase; }
  { flock 9 && template "$t" "$fn" 9>&-; } 9>"$FIXTURE.$t.lock" || fail "the OpenCode base template could not be made"
  f=$FIXTURE.$t
  FIXTURE=$f setup "$(<"$f/stub/issues.json")"
  occlis
}

# Lean 1-git worktree helper for card c7 ($FXWT) with card settings, skipping unused fixture commits.
# With <change>, runs it inside $FXWT and stages the resulting Git state.
ocwt() { # [<change>]
  FXWT=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$FXWT" || fail "c7's worktree could not be added"
  [ -z "${1:-}" ] || { (cd "$FXWT" && eval "$1") && git -C "$FXWT" add -A || fail "the card's change could not be staged"; }
  echo '{}' > "$FXWT.settings"
}

# Writes the OpenCode of t_opencodebuild ($STUB/oc-cmd): two calls of the model. While the FIFO $STUB/go is there, the
# first holds on it twice, before its command and after it, until the case has read the live record (for $LIVEHOLD
# seconds at most, helpers/livehold.sh).
ocbuildcmd() {
  cat > "$STUB/oc-cmd" <<'EOF'
ls -d "$PWD".code/*/conveyor > "$STUB/oc-code" 2> /dev/null
go=''; [ ! -p "$STUB/go" ] || exec {go}<> "$STUB/go"
echo '{"type":"step_start","timestamp":1,"sessionID":"s1","part":{"type":"step-start"}}'
[ -z "$go" ] || read -r -t "$LIVEHOLD" -u "$go" _ || :
echo '{"type":"tool_use","timestamp":2,"sessionID":"s1","part":{"type":"tool","tool":"bash","state":{"status":"completed","input":{"command":"echo two >> a.txt"}}}}'
echo two >> a.txt
echo '{"type":"step_finish","timestamp":3,"sessionID":"s1","part":{"type":"step-finish","cost":0.02,"tokens":{"input":100,"output":20,"reasoning":5,"cache":{"read":1000,"write":50}}}}'
[ -z "$go" ] || { read -r -t "$LIVEHOLD" -u "$go" _ || :; exec {go}<&-; }
echo '{"type":"text","timestamp":4,"sessionID":"s1","part":{"type":"text","text":"done"}}'
echo '{"type":"step_finish","timestamp":5,"sessionID":"s1","part":{"type":"step-finish","cost":0.005,"tokens":{"input":10,"output":3,"reasoning":0,"cache":{"read":1100,"write":0}}}}'
EOF
}

# Seed <worktree>.claudelast in the exact shape claudelast() (lib/claudelast.sh) writes for a finished OpenCode build,
# so downstream warm-fix refusal and lost-session cases skip a redundant first build session.
ocseedlast() { # [<worktree: $FXWT>] [<id: ses_1>] [<model: opencode:prov/mod-1>]
  local w=${1:-$FXWT} id=${2:-ses_1} m=${3:-opencode:prov/mod-1}
  printf '{"id":"%s","agent":"opencode","end":%d,"ctx":60000,"compacted":null,"model":"%s","account":"","step":"build","told":"brief"}\n' \
    "$id" "$EPOCHSECONDS" "$m" > "$w.claudelast"
}

# For a direct call of ocready() (lib/claudelast.sh): in <dir>, a stub `opencode` in bin/, guard.sh and screen.mjs in g/
# (OC_PLUGIN g/v2, a folder the case makes itself) and the settings file of the worktree <dir>/wt; and
# ocmajor() and ocready() loaded.
ocreadyfx() { # <dir>
  mkdir -p "$1/bin" "$1/g"; echo '{"hooks": {}}' > "$1/wt.settings"
  # stub: an OpenCode that prints the version line the case gives it (OCV), and lists both 2.x options
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != --version ] || { echo "$OCV"; exit 0; }' 'printf "%s\n" "  --standalone" "  --archived"' > "$1/bin/opencode"
  chmod +x "$1/bin/opencode"; : > "$1/g/screen.mjs"; printf '#!/usr/bin/env bash\n' > "$1/g/guard.sh"; chmod +x "$1/g/guard.sh"
  eval "$(sed -n '/^ocmajor() {/,/^}/p' "$SRC/lib/paths.sh")"; eval "$(sed -n '/^ocready() {/,/^}/p' "$SRC/lib/claudelast.sh")"
}

# Each run adds its arguments to $STUB/oc-calls and, as run <n>, sources $STUB/oc-<n> first when it is there (the
# case's own events, or an exit), then reports one step of session ses_<n> (the id --session names, when given) of
# context 60000 (input 10, cache read 58990, cache write 1000) that ends with a text reply: with none, session1()
# reads each build as one that ended with no reply and no change, and resumes it once more (lib/session.sh).
# OCLOST is the error event of a run whose --session OpenCode does not find.
# shellcheck disable=SC2034 # read by the cases of opencode.test.sh, which sources this file
OCLOST='{"type":"error","error":{"name":"NotFoundError","data":{"message":"Session not found"}}}'
ocwarm() {
  ocsetup warm; ocwt ''
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-calls"; mapfile -t c < "$STUB/oc-calls"; n=${#c[@]}; s=ses_$n; [[ " $* " != *" --session "* ]] || { s=$*; s=${s##*--session }; s=${s%% *}; }
[ ! -f "$STUB/oc-$n" ] || . "$STUB/oc-$n"
echo '{"type":"text","timestamp":1,"sessionID":"'"$s"'","part":{"type":"text","text":"Done."}}'
echo '{"type":"step_finish","timestamp":1,"sessionID":"'"$s"'","part":{"type":"step-finish","cost":0.01,"tokens":{"input":10,"output":5,"reasoning":0,"cache":{"read":58990,"write":1000}}}}'
EOF
}

# An OpenCode build whose tries end on the error events in $STUB/refusals, one a try, then build; apiPause short.
ocrefused() { # <error event> ...
  ocsetup warm; ocwt ''
  # Each try records its timestamp and usage, then ends on the next error event in $STUB/refusals, else builds.
  printf '%s\n' 'echo "${EPOCHREALTIME/,/.}" >> "$STUB/calls"; echo "{\"type\":\"step_finish\",\"part\":{\"cost\":0.01,\"tokens\":{\"input\":3,\"output\":1}}}"' \
    'mapfile -t c < "$STUB/calls"; mapfile -t r < "$STUB/refusals"; e=${r[${#c[@]}-1]:-}' \
    '[ -z "$e" ] || { echo "$e"; exit 1; }; echo two >> a.txt' > "$STUB/oc-cmd"
  printf '%s\n' "$@" > "$STUB/refusals"
}

# Write $STUB/oc-cmd so a 2.x OpenCode run loads the configured guard plugin folder via Node as OpenCode 2.x does
# (package.json "./server" export, default {id, setup}, execute.before hook) and runs the JSON array of [tool, input]
# pairs in $STUB/oc-guard-calls, writing each allowed/refused line to $STUB/oc-guard. A write call with path "$PLAN"
# resolves to $CONVEYOR_BRIEFS/plan and writes its content to disk when execute.before allows it.
ocv2stub() { # <calls json>
  printf '%s\n' "$1" > "$STUB/oc-guard-calls"
  cat > "$STUB/oc-cmd" <<'EOF'
p=$(jq -r '.plugin[0]' "$OPENCODE_CONFIG"); p=${p#file://}
node --input-type=module -e '
import { mkdirSync, readFileSync, statSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
const p = process.argv[1], calls = JSON.parse(readFileSync(process.argv[2], "utf8"))
if (!statSync(p).isDirectory()) { console.log("dropped: the configured plugin path must be a directory: " + p); process.exit(0) }
const e = (JSON.parse(readFileSync(join(p, "package.json"), "utf8")).exports || {})["./server"]
const m = e && (await import(join(p, e))).default
if (!m || typeof m.id !== "string" || typeof m.setup !== "function") { console.log("invalid plugin module: " + p); process.exit(0) }
const hooks = {}
await m.setup({ tool: { hook: async (name, fn) => { hooks[name] = fn } } })
if (!hooks["execute.before"]) { console.log("no execute.before hook: " + Object.keys(hooks)); process.exit(0) }
for (const [tool, input] of calls) {
  const isPlan = tool === "write" && input.path === "$PLAN"
  const call = { tool, sessionID: "s1", id: "c1", input }
  try {
    if (isPlan) {
      if (!process.env.CONVEYOR_BRIEFS) throw new Error("CONVEYOR_BRIEFS is unset")
      call.input = { ...input, path: join(process.env.CONVEYOR_BRIEFS, "plan") }
    }
    await hooks["execute.before"](call)
    if (isPlan) { mkdirSync(dirname(call.input.path), { recursive: true }); writeFileSync(call.input.path, call.input.content) }
    console.log("allowed " + tool + ": " + (call.input.command ?? call.input.path ?? call.input.patchText.split("\n")[1]))
  }
  catch (x) { console.log("refused " + tool + ": " + x.message.split("\n")[0]) }
}' "$p" "$STUB/oc-guard-calls" > "$STUB/oc-guard" 2>&1
echo '{"type":"text","timestamp":1,"sessionID":"s1","part":{"type":"text","text":"Done."}}'
echo '{"type":"step_finish","timestamp":1,"sessionID":"s1","part":{"type":"step-finish","cost":0.01,"tokens":{"input":1,"output":1,"reasoning":0,"cache":{"read":0,"write":0}}}}'
EOF
}
# The PreToolUse groups cardsettings() (lib/prompts.sh) writes for the pack hooks file <hooks> of the main folder
# <main>, over card settings with no hooks and no cache lifetime: the engine's own dispatcher command and timeout.
occardhooks() { # <main> <hooks json>
  mkdir -p "$1/.conveyor" && printf '%s\n' "$2" > "$1/.conveyor/hooks.json" && echo '{}' > "$1/card.json" || return 1
  # shellcheck disable=SC2034 # read by lib/prompts.sh, sourced next, and cardsettings()
  ( MAIN=$1 HERE=$SRC CODE=$SRC CARD_SETTINGS=$1/card.json && . "$SRC/lib/prompts.sh" && cardttl() { :; } && bashcap() { :; } \
    && cardsettings "$1/settings.json" && jq -c .hooks.PreToolUse "$1/settings.json" )
}
