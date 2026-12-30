# SPDX-License-Identifier: Apache-2.0
# Helpers for cliupdate.test.sh, kept apart so the case file stays within the 600-line engine test limit.

_cu_env() { # <dir>
  local d=$1
  setup '[]'
  export XDG_CONFIG_HOME=$d/cfg XDG_CACHE_HOME=$d/cache
  CU_MACH=$XDG_CONFIG_HOME/conveyor/machine
  CU_HOST=$XDG_CONFIG_HOME/conveyor/host.json
  CU_UNIT=$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service
  CU_BUNIT=$XDG_CONFIG_HOME/systemd/user/dashboard.service
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$XDG_CACHE_HOME/conveyor" "$d/tools" "$d/bin"
  export CONVEYOR_MAIN=$R
  printf '{"records":[{"repo":"%s","main":"%s"}]}\n' "$(basename "$R")" "$R" > "$CU_HOST"
}

_cu_write_unit() { # <unit_file> <path_val>
  mkdir -p "${1%/*}"
  printf '[Service]\nEnvironment="PATH=%s"\n' "$2" > "$1"
}

# Writes a CLI stub at <dest> whose version comes from <ver_file> and whose update/upgrade bumps it.
_cu_make_cli() { # <dest> <cli_name> <ver_file> <extra_help> [extra_update_cmd]
  local dest=$1 vf=$3 xhelp=${4:-} xupd=${5:-}
  mkdir -p "${dest%/*}"
  # stub: test-only stand-in CLI for verifying version/update/smoke without real installs
  cat > "$dest" <<EOF
#!/usr/bin/env bash
case "\${1:-} \${2:-}" in
  "--version ") cat "$vf"; exit 0 ;;
  "--help ") printf '%s\n' "$xhelp"; exit 0 ;;
  "exec --help") printf 'resume --sandbox\n'; exit 0 ;;
  "run --help") printf '%s\n' '--format --session --standalone --archived'; exit 0 ;;
  "--setting-sources ") exit 0 ;;
  "debug models") printf '{"models":[{"slug":"gpt-stub","visibility":"list"}]}\n'; exit 0 ;;
  "models ") [ ! -e "$vf.models-fail" ] || exit 1; printf 'prov/stub-1\n'; exit 0 ;;
  "update "|"upgrade ")
    printf '%s\n' "\$0 \$*" >> "$vf.log"
    $xupd
    exit 0 ;;
esac
exit 0
EOF
  chmod +x "$dest"
}

_cu_make_curl() { # <dest> <log> <mode_dir>
  local dest=$1 log=$2 md=$3
  # stub: records upstream version URLs and serves static npm/brew JSON without network access
  cat > "$dest" <<EOF
#!/usr/bin/env bash
url="\${!#}"
printf '%s\n' "\$url" >> "$log"
[ ! -e "$md/fail" ] || exit 22
case "\$url" in
  *"@anthropic-ai/claude-code"*) printf '{"version":"%s"}\n' "\$(cat "$md/claude" 2>/dev/null || echo 2.1.340)" ;;
  *"@openai/codex"*) printf '{"version":"%s"}\n' "\$(cat "$md/codex" 2>/dev/null || echo 0.2.0)" ;;
  *"@opencode/cli"*) printf '{"version":"%s"}\n' "\$(cat "$md/opencode" 2>/dev/null || echo 2.5.0)" ;;
  *"formulae.brew.sh/api/formula/"*) printf '{"versions":{"stable":"%s"}}\n' "\$(cat "$md/brew" 2>/dev/null || echo 1.9.0)" ;;
  *"formulae.brew.sh/api/cask/"*) printf '{"version":"%s,abc123"}\n' "\$(cat "$md/cask" 2>/dev/null || echo 3.1.0)" ;;
  *) echo "unexpected curl url: \$url" >&2; exit 22 ;;
esac
EOF
  chmod +x "$dest"
}

_cu_make_pkgmgr() { # <dest> <kind:npm|pnpm|bun|brew> <log> <target_vf> <target_ver> [respect_prefix_var]
  local dest=$1 kind=$2 log=$3 vf=$4 ver=$5 check_pfx=${6:-}
  mkdir -p "${dest%/*}"
  cat > "$dest" <<EOF
#!/usr/bin/env bash
printf '%s\tENV=%s\tARGS=%s\n' "$kind" "\${NPM_CONFIG_PREFIX:-}\${PNPM_HOME:-}\${BUN_INSTALL:-}" "\$*" >> "$log"
if [ -n "$check_pfx" ] && [[ " \$* " != *" $check_pfx "* ]]; then
  echo "missing expected prefix $check_pfx: \$*" >&2
  exit 1
fi
[ ! -e "$vf.gate" ] || { printf '%s\n' "\$\$" > "$vf.started"; flock "$vf.gate" true; }
[ ! -e "$vf.no_bump" ] || exit 0
printf '%s\n' "$ver" > "$vf"
EOF
  chmod +x "$dest"
}

_cu_run() { # <eff_args...>
  bash "$SRC/conveyor.sh" "$@"
}

# Poll the real detached p_execsid worker via `clis status --json`; a direct call cannot test detached spawning,
# lock handoff across setsid, and asynchronous state transitions from starting -> updating -> verifying -> done|failed.
_cu_wait_worker() { # <path_prefix_for_diag>
  wait_until '[ "$(_cu_run clis status --json | jq -r ".worker.state // \"\"")" = done ] || [ "$(_cu_run clis status --json | jq -r ".worker.state // \"\"")" = failed ]' \
    '_cu_run clis status --json'
}
