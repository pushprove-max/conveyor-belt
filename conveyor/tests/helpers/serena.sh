# SPDX-License-Identifier: Apache-2.0
# Fixtures of the cases of Serena for card sessions (lib/serena.sh): sourced by serena.test.sh and
# antigravity-opt.test.sh.

# Serena's command, after its path, as a session must start a Serena 2.x: the worktree its project, its agent
# interface tools (Serena 2.1's default REPL interface gives serena_repl alone, which no session is allowed, in place
# of find_symbol), its web dashboard and GUI log window off, whatever ~/.serena/serena_config.yml says.
serenaargsof() { jq -cn --arg w "$1" '["start-mcp-server", "--context", "claude-code", "--project", $w, "--agent-interface", "tools", "--enable-web-dashboard", "false", "--enable-gui-log-window", "false"]'; }
# One issue, #7, the rule Serena set to <roles> (a JSON array) in the control record, and, with serena, a stub serena
# on PATH that prints its version and, as Serena 2.x does, lists --agent-interface in its start-mcp-server --help
# (serena1: as Serena 1.x does, with no such option).
serenacase() { # <roles> [serena|serena1]
  setup "[$(issue 7 2026-01-01)]"; serenaon "$1" "${2:-}"
}
# serenacase's part after the setup, for a case whose own setup is another (judging(), helpers/judge.sh).
serenaon() { # <roles> [serena|serena1]
  mkdir -p "$T/$CASE/bin" && export PATH=$T/$CASE/bin:$PATH
  jq -c --argjson r "$1" '.rules.serena = $r' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  [[ ${2:-} == serena?(1) ]] || return 0
  local o="'  --agent-interface [tools|repl]'"; [ "$2" = serena ] || o=''
  printf '%s\n' '#!/usr/bin/env bash' '[ "${1:-}" != --version ] || echo "Serena 9.9.9"' \
    "[ \"\$*\" != 'start-mcp-server --help' ] || printf '%s\n' '  --project TEXT' $o '  --enable-web-dashboard BOOLEAN'" > "$T/$CASE/bin/serena"
  chmod +x "$T/$CASE/bin/serena"
}
# The card's worktree, c7-7, made from main in the engine's folder of cards. A case that needs this machine's own serena
# or uv missing runs with PATH=$(without serena uv) (doctor.test.sh's helper: every other program on PATH).
# shellcheck disable=SC2034 # read by the cases that source this file
SERENAWT='w=$CARDS/c7-7 && git -C "$MAIN" worktree add -q --detach "$w"'
