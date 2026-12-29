# SPDX-License-Identifier: Apache-2.0
# Shared recording stubs for claude, codex, opencode, and agy that record argv, cwd, stdin, and key env vars.
researchask_stubs() {
  mkdir -p "$STUB/ask-bin"
  # stub: capture exact argv, cwd, stdin, and isolation env vars instead of calling real model CLIs.
  cat > "$STUB/ask-bin/record" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
name=${1:?}; shift
case "$name $*" in
  "codex debug models") echo '{"models":[{"slug":"gpt-6.2-sol"}]}'; exit 0 ;;
  "claude -p --input-format stream-json "*) echo '{"type":"control_response","response":{"request_id":"1","response":{"models":[{"resolvedModel":"m"}]}}}'; exit 0 ;;
  "opencode models") echo p/model; exit 0 ;;
  "opencode --auto") cd "$ASK_LINK" && exec bash -c "$ASK_WRAPPED" ;;
  "agy models") echo gemini-4-neon-high; exit 0 ;;
esac
if [ "$name" = claude ] && [ "${1:-}" = --version ]; then echo '2.1.329 (Claude Code)'; exit 0; fi
if [ "$name" = claude ] && [ "${1:-}" = --help ]; then
  printf '%s\n' '--exclude-dynamic-system-prompt-sections' '--disable-slash-commands' '--no-chrome' '--permission-prompts' '--restricted'
  exit 0
fi
if [ "$name" = codex ] && [ "${1:-}" = --version ]; then echo 'codex-cli 0.200.0'; exit 0; fi
if [ "$name" = codex ] && [ "$*" = 'exec --help' ]; then
  printf '%s\n' '  --ignore-user-config' '  --ignore-rules' '  --output-schema'
  exit 0
fi
if [ "$name" = codex ] && [ "$*" = 'features list' ]; then exit 0; fi
if [ "$name" = opencode ] && [ "${1:-}" = --version ]; then echo 'opencode v2.4.4'; exit 0; fi
if [ "$name" = opencode ] && [ "$*" = 'run --help' ]; then printf '%s\n' '  --standalone' '  --archived'; exit 0; fi
prompt=$(cat)
if [ -n "${ASK_LINK:-}" ]; then
  # A serial broker deadlocks here. No sleeps or assumptions about which CLI starts first.
  case $name in
    claude) read -r _ < "$STUB/ready" ;;
    codex) echo ready > "$STUB/ready" ;;
    agy)
      # find does not descend into a symlink given as its starting folder.
      root=$(jq -er '.message.content | split("\n")[0] | capture("^The project is in (?<path>.*)[.] Read files there[.]$").path' <<<"$prompt")
      [ "$root" -ef "$ASK_LINK" ] && [[ " $* " != *" --add-dir "* ]] || exit 1
      find "$root" -name a.txt | grep -Fx "$root/a.txt" >/dev/null || exit 1
      hook=$(jq -er '.[].PreToolUse[].hooks[].command' .agents/hooks.json)
      for call in "$(jq -cn --arg p "$ASK_LINK/a.txt" '{toolCall:{name:"read_file",args:{Path:$p}}}')" \
        "$(jq -cn --arg d "$ASK_LINK" '{toolCall:{name:"run_command",args:{Cwd:$d,CommandLine:"ls a.txt"}}}')"; do
        answer=$(bash -c "$hook" <<<"$call")
        [ "$answer" = '{"decision":"auto_approve"}' ] || { echo "$hook refused or rewrote $call: $answer" >&2; exit 1; }
      done ;;
  esac
  [ "$XDG_CONFIG_HOME" = "$ASK_HOME" ] && [ -z "${CONVEYOR_GUARD_SETTINGS:-}" ] || exit 1
fi
python3 -I -c '
import json, os, sys
name, rec, prompt = sys.argv[1], sys.argv[2], sys.argv[3]
keys = [
  "OPENCODE_CONFIG_CONTENT",
  "OPENCODE_CONFIG_DIR",
  "OPENCODE_PERMISSION",
  "OPENCODE_DISABLE_PROJECT_CONFIG",
  "CONVEYOR_AGY_FORM",
]
with open(rec, "w", encoding="utf-8") as f:
  json.dump({"cli": name, "cwd": os.getcwd(), "args": sys.argv[4:], "prompt": prompt,
             "env": {k: os.environ.get(k) for k in keys}}, f)
' "$name" "$STUB/ask-$name.json" "$prompt" "$@"
if [ -n "${ASK_MUTATE:-}" ]; then echo mutated >> "$ASK_MUTATE"; fi
if [ -n "${ASK_STDERR:-}" ]; then printf '%s\n' "$ASK_STDERR" >&2; fi
if [ "${ASK_RC:-0}" != 0 ]; then exit "$ASK_RC"; fi
if [ "$name" = agy ]; then
  jq -cn --arg r "${ASK_REPLY:-agy review ok}" '{event:"result",result:{status:"SUCCESS",response:$r,num_turns:1,usage:{input_tokens:4000,output_tokens:8}}}'
elif [ "$name" = opencode ]; then
  printf '%s\n' '{"type":"step_start"}'
  jq -cn --arg r "${ASK_REPLY:-opencode review ok}" '{type:"text",part:{text:$r}}'
  echo '{"type":"step_finish","part":{"type":"step-finish","tokens":{"input":3000,"output":8,"reasoning":0,"cache":{"read":0,"write":0}}}}'
elif [ "$name" = codex ]; then
  [[ " $* " == *" --json "* && " $* " == *" --ephemeral "* ]] || exit 1
  while [ "$1" != -o ]; do shift; done
  printf '%s\n' "${ASK_REPLY:-codex review ok}" > "$2"
  echo '{"type":"turn.completed","usage":{"input_tokens":2000,"cached_input_tokens":0,"output_tokens":8}}'
else
  [[ " $* " == *" --output-format json "* ]] || exit 1
  jq -cn --arg r "${ASK_REPLY:-claude review ok}" '{result:$r,usage:{input_tokens:1000,cache_creation_input_tokens:0,cache_read_input_tokens:0,output_tokens:8}}'
fi
EOF
  chmod +x "$STUB/ask-bin/record"
  local c
  for c in claude codex opencode agy; do
    # stub: route each CLI binary to the shared recorder so no network or real credentials are needed.
    printf '#!/usr/bin/env bash\nexec "%s/ask-bin/record" %s "$@"\n' "$STUB" "$c" > "$STUB/ask-bin/$c"
    chmod +x "$STUB/ask-bin/$c"
  done
}

# The broker and the real sandbox use the same read-only lane.
researchask_setup() {
  local pin=9234567890123456789012345678901234567890
  setup '[]'
  researchask_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models = (.models // {})'
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  w=$R-research
  ld=$ST/lanes/research
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "worktree add failed"
  mkdir -p "$w/reports/research" "$ld" "$ST/lanes/research-filer" "$XDG_CONFIG_HOME/conveyor"
  echo '*' > "$w/reports/research/.gitignore"
  chmod a-w "$w/a.txt" "$w"
}
