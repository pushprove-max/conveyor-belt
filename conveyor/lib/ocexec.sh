# SPDX-License-Identifier: Apache-2.0
ocexec() { # <worktree> <limit> <model> <effort> [session to resume], prompt on stdin
  local a=(--standalone --archived)
  unset OPENCODE_CONFIG_DIR OPENCODE_CONFIG_CONTENT OPENCODE_CLI_CONFIG_CONTENT OPENCODE_PERMISSION
  clifallback opencode "$3" || return 1
  export CONVEYOR_OC_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}
  export CLAUDE_PROJECT_DIR=$1 CONVEYOR_GUARD_SETTINGS=$1.settings OPENCODE_CONFIG=$1.opencode.json OPENCODE_DISABLE_PROJECT_CONFIG=1 XDG_CONFIG_HOME=$1.ochome OPENCODE_DISABLE_CLAUDE_CODE=1
  [ -z "${5:-}" ] || a+=(--session "$5")
  exec "${KEEP[@]}" timeout --kill-after=30 "$2" opencode run "${a[@]}" --model "$(ocmodel "$3" "$4")" --format json --auto
}
