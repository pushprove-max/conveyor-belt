# SPDX-License-Identifier: Apache-2.0
# The setup of a CLI case: one folder a CLI, so a case puts each on PATH or leaves it off (on <cli>...: that PATH).
# Each stub lists the models it has registered as the real CLI does: Codex its catalog as JSON (`codex debug models`,
# $STUB/codex-models; a model it hides from users among them), OpenCode one <provider>/<model> a line (`opencode
# models`, with a line that is no model), Claude Code its initialize reply. Other calls use lib.sh's stubs,
# Codex keeping its arguments ($STUB/codex-args). No other folder of PATH holds any of the three.
clisetup() { # <issues json>
  local d np=''
  setup "$1"; CLIDIR=$T/$CASE/cli
  rm -f "$ST/clis.json" || fail "the setup report of the CLIs could not be removed" # these cases are about the report itself: the engine makes it
  # stub: each CLI needs a separate PATH entry so the case can simulate an absent executable.
  mkdir -p "$CLIDIR/claude" "$CLIDIR/codex" "$CLIDIR/opencode"; mv "$STUB/claude" "$CLIDIR/claude/claude"; mv "$STUB/codex" "$STUB/codex-review"; rm "$STUB/opencode"
  echo '{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"},{"slug":"gpt-b","visibility":"list"}]}' > "$STUB/codex-models"
  # Each stub names the case's STUB itself: with test.shellAccel the snapshot daemon runs it, and the daemon has not
  # this case's environment, so a stub that read STUB from it read /codex-models (clislist, clisseat).
  { printf '#!/usr/bin/env bash\nexport STUB=%q\n' "$STUB"; cat <<'EOF'
[ "$1 ${2:-}" != "debug models" ] || { cat "$STUB/codex-models"; exit 0; }
printf '%s\n' "$*" >> "$STUB/codex-args"; exec "$STUB/codex-review" "$@"
EOF
  } > "$CLIDIR/codex/codex" # stub: Codex that lists the case's catalog, with no real Codex on a test host
  { printf '#!/usr/bin/env bash\nexport STUB=%q\n' "$STUB"; cat <<'EOF'
[ "$1" = models ] || { touch "$STUB/opencode-ran"; exit 1; }
printf '%s\n' prov/m-1 other/vendor/m-2 'Models cached at 12:00'
EOF
  } > "$CLIDIR/opencode/opencode" # stub: OpenCode that lists two models, with no real OpenCode on a test host
  chmod +x "$CLIDIR"/*/*
  for d in ${PATH//:/ }; do [ -x "$d/claude" ] || [ -x "$d/codex" ] || [ -x "$d/opencode" ] || np+=$d:; done
  NOCLI=${np%:}
}
on() { local c p=''; for c; do p+=$CLIDIR/$c:; done; echo "$p$NOCLI"; } # <cli>...

# <commands> in the engine shell of `run`, with Claude Code alone on PATH and $ST/clis.json the report <report json>;
# what they print in $STUB/eng.out. sleep there keeps each pause in $STUB/slept and waits none out.
cliengine() { # <report json> <commands>
  clisetup '[]'
  export PATH; PATH=$(on claude)
  printf '%s\n' "$1" > "$ST/clis.json"; mkdir -p "$T/$CASE/cards"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep -e '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names \
    && sleep() { echo "$1" >> "$STUB/slept"; } && eval "$2" ) > "$STUB/eng.out" 2>&1
}
