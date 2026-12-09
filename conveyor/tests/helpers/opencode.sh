# SPDX-License-Identifier: Apache-2.0
# Case helpers of opencode.test.sh: the builder seat on OpenCode, with a stub `opencode`.

# One issue, #7, its builder an OpenCode model the pack allows at no effort (no variant), its review a GO, and a stub `opencode`: it says its
# version ($STUB/oc-version, else the 2.x line `opencode v2.4.4`), the options of `run --help` ($STUB/oc-help, else --standalone and
# --archived) and its one model (`opencode models`), adds the arguments of `opencode session delete` (the engine's
# cleanup, ocpurge()) to $STUB/oc-deleted and records nothing else for it; for a run, it keeps the prompt it was
# given on stdin (oc-brief), its arguments and folder (oc-run), the environment the engine gave it (oc-env) and its config file (oc-config), then runs $STUB/oc-cmd.
ocsetup() {
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  tune '.models.allowed.opencode = ["opencode:prov/mod-1"]'; seatset model opencode:prov/mod-1
  jq -c '.model.effort = null' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" # no effort, as `control model opencode prov/mod-1` sets it (the seed's medium would be its variant)
  # stub: an OpenCode that records how the engine started it and what it was given
  cat > "$STUB/opencode" <<'EOF'
#!/usr/bin/env bash
[ "$1" != --version ] || { cat "$STUB/oc-version" 2>/dev/null || echo 'opencode v2.4.4'; exit 0; }
[ "$*" != 'run --help' ] || { cat "$STUB/oc-help" 2>/dev/null || printf '%s\n' '  --archived' '  --standalone'; exit 0; }
[ "$1" != models ] || { echo prov/mod-1; exit 0; }
[ "$1" != session ] || { echo "$*" >> "$STUB/oc-deleted"; exit 0; }
cat > "$STUB/oc-brief"; { echo "$*"; pwd; } > "$STUB/oc-run"
env | grep -E '^(OPENCODE_CONFIG|OPENCODE_DISABLE_PROJECT_CONFIG|CONVEYOR_GUARD_SETTINGS|CLAUDE_PROJECT_DIR)=' | sort > "$STUB/oc-env"
cp "$OPENCODE_CONFIG" "$STUB/oc-config"; . "$STUB/oc-cmd"
EOF
  chmod +x "$STUB/opencode"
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
  ocsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-calls"; n=$(wc -l < "$STUB/oc-calls"); s=ses_$n; [[ " $* " != *" --session "* ]] || { s=$*; s=${s##*--session }; s=${s%% *}; }
[ ! -f "$STUB/oc-$n" ] || . "$STUB/oc-$n"
echo '{"type":"text","timestamp":1,"sessionID":"'"$s"'","part":{"type":"text","text":"Done."}}'
echo '{"type":"step_finish","timestamp":1,"sessionID":"'"$s"'","part":{"type":"step-finish","cost":0.01,"tokens":{"input":10,"output":5,"reasoning":0,"cache":{"read":58990,"write":1000}}}}'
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
