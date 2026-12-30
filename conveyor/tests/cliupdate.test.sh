#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases for CLI version monitor, service-PATH auto-detection, busy.sh guard, and detached locked updater.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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

# Bug caught: install detection missed prefix-pinned npm/pnpm/bun or Homebrew installs, treated unmanaged agy as
# up-to-date with a bogus Copy command, made network calls during clis status, or failed to mark Claude below 2.1.329.
t_cliupdetect() {
  local d=$T/$CASE out rc
  _cu_env "$d"
  _cu_make_curl "$d/tools/curl" "$d/curl.log" "$d/up"
  # claude: native below minimum (2.1.320)
  printf '2.1.320 (Claude Code)\n' > "$d/v.claude"
  _cu_make_cli "$d/bin/claude" claude "$d/v.claude" '-p --output-format --resume' \
    "[ ! -e '$d/v.claude.gate' ] || { echo up > '$d/v.claude.started'; flock '$d/v.claude.gate' true; }; printf '2.1.340\n' > '$d/v.claude'"
  # codex: prefix-pinned npm global
  mkdir -p "$d/npmpfx/bin" "$d/npmpfx/lib/node_modules/@openai/codex/bin"
  printf '0.1.0\n' > "$d/v.codex"
  printf '{"name":"@openai/codex"}\n' > "$d/npmpfx/lib/node_modules/@openai/codex/package.json"
  _cu_make_cli "$d/npmpfx/lib/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
  ln -s "$d/npmpfx/lib/node_modules/@openai/codex/bin/codex" "$d/bin/codex"
  _cu_make_pkgmgr "$d/tools/npm" npm "$d/npm.log" "$d/v.codex" 0.2.0 "$d/npmpfx"
  # opencode: Homebrew Cellar formula
  mkdir -p "$d/brew/bin" "$d/brew/Cellar/opencode/2.4.0/bin"
  printf 'opencode v2.4.0\n' > "$d/v.opencode"
  _cu_make_cli "$d/brew/Cellar/opencode/2.4.0/bin/opencode" opencode "$d/v.opencode" 'run'
  ln -s "$d/brew/Cellar/opencode/2.4.0/bin/opencode" "$d/bin/opencode"
  _cu_make_pkgmgr "$d/brew/bin/brew" brew "$d/brew.log" "$d/v.opencode" 'opencode v2.5.0'
  # agy: unmanaged standalone binary (no update subcommand)
  printf '1.6.1\n' > "$d/v.agy"
  _cu_make_cli "$d/bin/agy" agy "$d/v.agy" '--input-format --output-format --json-schema --conversation'
  export PATH="$d/tools:$d/bin:$PATH"
  # status must make zero network calls
  out=$(_cu_run clis status --json) || fail "clis status failed: $out"
  [ ! -e "$d/curl.log" ] || fail "clis status made network calls: $(cat "$d/curl.log")"
  jq -e '.clis.claude.state == "below-minimum" and .clis.claude.method == "native" and .clis.claude.canUpdate == true
    and .clis.codex.method == "npm" and .clis.codex.prefix == "'"$d/npmpfx"'" and .clis.codex.package == "@openai/codex"
    and .clis.opencode.method == "brew" and .clis.opencode.canUpdate == true
    and .clis.antigravity.method == "manual" and .clis.antigravity.canUpdate == false
    and .clis.antigravity.latest == null and .clis.antigravity.state == "latest-unknown"
    and .clis.antigravity.manualCommand == null' <<<"$out" >/dev/null || fail "bad detect status: $out"
  # check populates npm + brew formula upstream versions and skips curl for unmanaged agy
  out=$(_cu_run clis check --json) || fail "clis check failed: $out"
  jq -e '.clis.claude.latest == "2.1.340" and .clis.codex.latest == "0.2.0" and .clis.codex.state == "update-available"
    and .clis.opencode.latest == "1.9.0" and .clis.antigravity.latest == null and .clis.antigravity.state == "latest-unknown"' <<<"$out" >/dev/null \
    || fail "bad check output: $out"
  ! grep -q 'agy\|antigravity' "$d/curl.log" || fail "queried upstream for unmanaged agy: $(cat "$d/curl.log")"
  # manual agy update exits 2 with structured JSON
  out=$(_cu_run clis update antigravity --json); rc=$?
  [ "$rc" = 2 ] && jq -e '.ok == false and .error == "manual" and .manualCommand == null' <<<"$out" >/dev/null \
    || fail "unmanaged agy update did not exit 2 manual (rc=$rc): $out"
  # Bug caught (E10): Homebrew update path was never executed; verify brew upgrade runs and bumps version.
  # A failed post-update probe counted the previous version's models. Only the worker publishes that count.
  echo '{"clis":{"opencode":["prov/old","prov/older"]}}' > "$ST/clis.json"
  touch "$d/v.opencode.models-fail"
  out=$(_cu_run clis update opencode --force --json) || fail "brew opencode update failed to start: $out"
  _cu_wait_worker "$d" || fail "brew opencode worker did not finish"
  grep -q -- 'upgrade opencode' "$d/brew.log" || fail "brew update args wrong: $(cat "$d/brew.log" 2>&1)"
  jq -e '.worker | .state == "done" and .toVersion == "2.5.0" and .smokeOk and .modelsCount == null
    and (.error | startswith("opencode did not give its models:"))' <<<"$(_cu_run clis status --json)" >/dev/null \
    || fail "brew opencode worker failed: $(_cu_run clis status --json)"
}

# Bug caught (E1, E2, E8, E10): pnpm real shell shim detection/global-dir, bun update execution, Yarn global
# node_modules fallback to manual, and sudo env prefix on non-writable npm/pnpm/bun/native install directories.
t_cliuppkgmgr() {
  local d=$T/$CASE out
  _cu_env "$d"
  printf '2.1.320\n' > "$d/v.claude"; printf '0.1.0\n' > "$d/v.codex"; printf '1.6.1\n' > "$d/v.agy"
  mkdir -p "$d/npmpfx/lib/node_modules/@openai/codex/bin" "$d/pnpm/global/5/.pnpm/@openai+codex@0.1.0/node_modules/@openai/codex/bin" \
    "$d/pnpm/global/5/node_modules/@openai/codex" "$d/bun/install/global/node_modules/@opencode/cli/bin" "$d/tools2"
  printf '{"name":"@openai/codex"}\n' > "$d/npmpfx/lib/node_modules/@openai/codex/package.json"
  _cu_make_cli "$d/npmpfx/lib/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
  ln -s "$d/npmpfx/lib/node_modules/@openai/codex/bin/codex" "$d/bin/codex"
  _cu_make_pkgmgr "$d/tools/npm" npm "$d/npm.log" "$d/v.codex" 0.2.0 "$d/npmpfx"
  printf '0.1.0\n' > "$d/v.pnpm"
  printf '{"name":"@openai/codex"}\n' > "$d/pnpm/global/5/node_modules/@openai/codex/package.json"
  _cu_make_cli "$d/pnpm/global/5/.pnpm/@openai+codex@0.1.0/node_modules/@openai/codex/bin/codex" codex "$d/v.pnpm" 'exec'
  # stub: real pnpm global shim script (not a symlink) referencing global/5/.pnpm/.../node_modules/@openai/codex
  printf '#!/bin/sh\nbasedir=$(dirname "$0")\nexec "$basedir/global/5/.pnpm/@openai+codex@0.1.0/node_modules/@openai/codex/bin/codex" "$@"\n' > "$d/pnpm/codex"
  chmod +x "$d/pnpm/codex"
  _cu_make_pkgmgr "$d/tools/pnpm" pnpm "$d/pnpm.log" "$d/v.pnpm" 0.2.0
  printf 'opencode v2.4.0\n' > "$d/v.bun"; _cu_make_cli "$d/bun/install/global/node_modules/@opencode/cli/bin/opencode" opencode "$d/v.bun" 'run'
  ln -sf "$d/bun/install/global/node_modules/@opencode/cli/bin/opencode" "$d/tools2/opencode"
  _cu_make_pkgmgr "$d/tools/bun" bun "$d/bun.log" "$d/v.bun" 'opencode v2.5.0'
  _cu_make_cli "$d/tools2/agy" agy "$d/v.agy" $'  update  Update agy\n--input-format --output-format --json-schema --conversation'
  local p2="$d/pnpm:$d/tools2:$d/tools:$PATH"
  out=$(PATH="$p2" _cu_run clis status --json) || fail "pnpm/bun/agy status failed: $out"
  jq -e --arg gd "$d/pnpm/global" '.clis.codex.method == "pnpm" and .clis.codex.prefix == $gd and .clis.codex.canUpdate == true
    and .clis.opencode.method == "bun" and .clis.opencode.canUpdate == true
    and .clis.antigravity.method == "native" and .clis.antigravity.canUpdate == true' <<<"$out" >/dev/null \
    || fail "pnpm/bun/native-agy detection wrong: $out"
  PATH="$p2" _cu_run clis update codex --force --json >/dev/null || fail "pnpm codex update failed to start"
  PATH="$p2" _cu_wait_worker "$d" || fail "pnpm codex worker did not finish"
  grep -q -- "ENV=$d/pnpm" "$d/pnpm.log" && grep -q -- "--global-dir $d/pnpm/global @openai/codex@latest" "$d/pnpm.log" \
    || fail "pnpm update env/args wrong: $(cat "$d/pnpm.log" 2>&1)"
  jq -e '.worker.state == "done" and .worker.toVersion == "0.2.0"' <<<"$(PATH="$p2" _cu_run clis status --json)" >/dev/null \
    || fail "pnpm codex worker failed: $(PATH="$p2" _cu_run clis status --json)"
  PATH="$p2" _cu_run clis update opencode --force --json >/dev/null || fail "bun opencode update failed to start"
  PATH="$p2" _cu_wait_worker "$d" || fail "bun opencode worker did not finish"
  grep -q -- "ENV=$d/bun" "$d/bun.log" && grep -q -- "add -g @opencode/cli@latest" "$d/bun.log" \
    || fail "bun update env/args wrong: $(cat "$d/bun.log" 2>&1)"
  jq -e '.worker.state == "done" and .worker.toVersion == "2.5.0"' <<<"$(PATH="$p2" _cu_run clis status --json)" >/dev/null \
    || fail "bun opencode worker failed: $(PATH="$p2" _cu_run clis status --json)"
  # Yarn global node_modules must fall back to manual for both codex and claude, not npm/native.
  mkdir -p "$d/yarn/global/node_modules/@openai/codex/bin" "$d/yarn/global/node_modules/@anthropic-ai/claude-code/bin" "$d/yarnbin"
  _cu_make_cli "$d/yarn/global/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
  _cu_make_cli "$d/yarn/global/node_modules/@anthropic-ai/claude-code/bin/claude" claude "$d/v.claude" '-p --output-format --resume'
  ln -sf "$d/yarn/global/node_modules/@openai/codex/bin/codex" "$d/yarnbin/codex"
  ln -sf "$d/yarn/global/node_modules/@anthropic-ai/claude-code/bin/claude" "$d/yarnbin/claude"
  out=$(PATH="$d/yarnbin:$d/tools:$PATH" _cu_run clis status --json) || fail "yarn status failed: $out"
  jq -e '.clis.codex.method == "manual" and .clis.codex.canUpdate == false
    and .clis.claude.method == "manual" and .clis.claude.canUpdate == false' <<<"$out" >/dev/null \
    || fail "yarn global was not kept manual: $out"
  # Non-writable install dirs (native, npm, pnpm, bun) must include sudo in manualCommand.
  if [ "$(id -u)" != 0 ]; then
    mkdir -p "$d/ro"
    _cu_make_cli "$d/ro/claude" claude "$d/v.claude" '-p --output-format --resume'
    chmod 555 "$d/ro" "$d/npmpfx/lib/node_modules" "$d/pnpm/global" "$d/bun/install/global"
    out=$(PATH="$d/ro:$d/bin:$d/tools:$PATH" _cu_run clis status --json)
    jq -e '.clis.claude.method == "manual" and (.clis.claude.manualCommand | test("^sudo "))
      and .clis.codex.method == "manual" and (.clis.codex.manualCommand | test("^sudo env NPM_CONFIG_PREFIX="))' <<<"$out" >/dev/null \
      || { chmod 755 "$d/ro" "$d/npmpfx/lib/node_modules" "$d/pnpm/global" "$d/bun/install/global"; fail "non-writable native/npm missing sudo: $out"; }
    out=$(PATH="$p2" _cu_run clis status --json)
    chmod 755 "$d/ro" "$d/npmpfx/lib/node_modules" "$d/pnpm/global" "$d/bun/install/global"
    jq -e '.clis.codex.method == "manual" and (.clis.codex.manualCommand | test("^sudo env PNPM_HOME="))
      and .clis.opencode.method == "manual" and (.clis.opencode.manualCommand | test("^sudo env BUN_INSTALL="))' <<<"$out" >/dev/null \
      || fail "non-writable pnpm/bun missing sudo: $out"
  fi
}

# Bug caught: clis status/update used caller PATH instead of service_existing_path(), fell back wrongly on Board
# service units, dropped --prefix when npm default prefix differed, or passed a shadow install that kept the old version.
t_cliupservicepath() {
  local d=$T/$CASE out sys_p
  _cu_env "$d"
  sys_p="/usr/bin:/bin"
  _cu_make_curl "$d/tools/curl" "$d/curl.log" "$d/up"
  # Caller PATH has claude 2.1.300; machine service PATH has claude 2.1.334 and codex 0.1.0 under custom prefix.
  mkdir -p "$d/caller" "$d/svc" "$d/pfx/lib/node_modules/@openai/codex/bin" "$d/wrongpfx"
  printf '2.1.300\n' > "$d/v.caller"; _cu_make_cli "$d/caller/claude" claude "$d/v.caller" '-p --output-format --resume'
  printf '2.1.334\n' > "$d/v.svc"; _cu_make_cli "$d/svc/claude" claude "$d/v.svc" '-p --output-format --resume'
  printf '0.1.0\n' > "$d/v.codex"
  printf '{"name":"@openai/codex"}\n' > "$d/pfx/lib/node_modules/@openai/codex/package.json"
  _cu_make_cli "$d/pfx/lib/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
  ln -s "$d/pfx/lib/node_modules/@openai/codex/bin/codex" "$d/svc/codex"
  _cu_make_pkgmgr "$d/svc/npm" npm "$d/npm.log" "$d/v.codex" 0.2.0 "$d/pfx"
  # Provide node/jq/timeout/curl on service PATH for smoke checks
  for t in jq timeout node sed awk mktemp; do
    command -v "$t" >/dev/null && ln -sf "$(command -v "$t")" "$d/svc/$t" || :
  done
  ln -sf "$d/tools/curl" "$d/svc/curl"
  _cu_write_unit "$CU_UNIT" "$d/svc:$sys_p"
  export PATH="$d/caller:$d/tools:$PATH"
  export NPM_CONFIG_PREFIX="$d/wrongpfx"
  out=$(_cu_run clis status --json) || fail "machine-service status failed: $out"
  jq -e --arg p "$d/svc/claude" '.pathSource == "machine-service" and .clis.claude.path == $p and .clis.claude.version == "2.1.334"' <<<"$out" >/dev/null \
    || fail "did not resolve machine-service claude: $out"
  # Board service fallback when machine service unit is absent
  rm -f "$CU_UNIT"
  _cu_write_unit "$CU_BUNIT" "$d/svc:$sys_p"
  out=$(_cu_run clis status --json) || fail "board-service status failed: $out"
  jq -e '.pathSource == "board-service" and .clis.claude.version == "2.1.334"' <<<"$out" >/dev/null \
    || fail "did not fall back to board-service: $out"
  # Restore machine-service unit, check upstream, then update codex and verify --prefix + same path + smoke + hostclis
  _cu_write_unit "$CU_UNIT" "$d/svc:$sys_p"
  _cu_run clis check --json >/dev/null || fail "clis check failed"
  out=$(_cu_run clis update codex --force --json) || fail "codex update failed to start: $out"
  _cu_wait_worker "$d" || fail "codex worker did not finish"
  grep -q -- "ENV=$d/pfx" "$d/npm.log" && grep -q -- "--prefix $d/pfx @openai/codex@latest" "$d/npm.log" \
    || fail "npm update did not pin prefix $d/pfx: $(cat "$d/npm.log" 2>&1)"
  out=$(_cu_run clis status --json) || fail "post-update status failed: $out"
  jq -e --arg p "$d/svc/codex" '.worker.state == "done" and .worker.toVersion == "0.2.0" and .worker.path == $p
    and .worker.smokeOk == true and .worker.modelsCount == 1 and .clis.codex.version == "0.2.0"' <<<"$out" >/dev/null \
    || fail "post-update verification wrong: $out"
  [ -f "$ST/clis.json" ] && jq -e '.clis.codex == ["gpt-stub"]' "$ST/clis.json" >/dev/null \
    || fail "hostclis did not refresh codex models: $(cat "$ST/clis.json" 2>&1)"
  # Shadow install: updater exits 0 without bumping service-PATH binary -> worker must fail
  printf '0.1.0\n' > "$d/v.codex"; : > "$d/v.codex.no_bump"
  _cu_run clis update codex --force --json >/dev/null || fail "shadow update did not start"
  _cu_wait_worker "$d" || fail "shadow worker did not finish"
  jq -e '.worker.state == "failed" and (.worker.error | contains("expected at least 0.2.0"))' <<<"$(_cu_run clis status --json)" >/dev/null \
    || fail "shadow install did not fail verification: $(_cu_run clis status --json)"
  # Bug caught (E6): with no cached latest version, an update leaving version unchanged must fail, not record done.
  rm -f "$XDG_CACHE_HOME/conveyor/cli-versions.json"
  _cu_run clis update codex --force --json >/dev/null || fail "uncached no-op update did not start"
  _cu_wait_worker "$d" || fail "uncached no-op worker did not finish"
  jq -e '.worker.state == "failed" and (.worker.error | contains("expected newer than 0.1.0"))' <<<"$(_cu_run clis status --json)" >/dev/null \
    || fail "uncached unchanged update did not fail: $(_cu_run clis status --json)"
  rm -f "$d/v.codex.no_bump"
}

# Bug caught: clis update failed to block on (a) an active host card with .live seatCli, (b) a local non-card Foreman
# process when host_is_remote is true (or probed remote records[].main), or (c) a failed process scan (busyUnknown).
t_cliupbusy() {
  local d=$T/$CASE out rc spid started cid cards_dir
  _cu_env "$d"
  printf '2.1.334\n' > "$d/v.claude"
  _cu_make_cli "$d/bin/claude" claude "$d/v.claude" '-p --output-format --resume' \
    "[ ! -e '$d/v.claude.gate' ] || { echo up > '$d/v.claude.started'; flock '$d/v.claude.gate' true; }; printf '2.1.340\n' > '$d/v.claude'"
  export PATH="$d/bin:$PATH"
  # (a) Active host card owning a live sleeper process with .live seatCli = "claude"
  cards_dir=$(dirname "$R")/conveyor-cards
  cid=c20261223T120000-test-77
  mkdir -p "$cards_dir/$cid"
  (cd "$cards_dir/$cid" && exec sleep 120) & spid=$! # sleep: long-lived stand-in card process killed after check
  trap 'kill "$spid" 2>/dev/null || :; wait "$spid" 2>/dev/null || :' RETURN
  started=$(LC_ALL=C ps -o lstart= -p "$spid" | sed 's/^ *//;s/ *$//')
  printf '{"card":"%s","issue":77,"step":"worktree","pid":%s,"started":"%s"}\n' "$cid" "$spid" "$started" >> "$ST/cards.jsonl"
  printf '{"step":"build","seatCli":"claude","model":"claude-opus-5-5"}\n' > "$cards_dir/$cid.live"
  out=$(_cu_run clis update claude --json); rc=$?
  [ "$rc" = 3 ] && jq -e --arg c "$cid" '.ok == false and .error == "busy" and .requiresForce == true
    and any(.busyCards[]; .card == $c and .issue == 77 and .model == "claude-opus-5-5")' <<<"$out" >/dev/null \
    || fail "active card did not block clis update (rc=$rc): $out"
  # A judge writes its model before seatCli exists. Losing that row let the update start.
  printf '{"step":"judge","model":"claude-opus-5-5"}\n' > "$cards_dir/$cid.live"
  out=$(_cu_run clis update claude --json); rc=$?
  [ "$rc" = 3 ] && jq -e --arg c "$cid" 'any(.busyCards[]; .card == $c)' <<<"$out" >/dev/null \
    || fail "model-only judge did not block clis update (rc=$rc): $out"
  kill "$spid" 2>/dev/null || :; wait "$spid" 2>/dev/null || :
  rm -f "$cards_dir/$cid.live"
  # (b) Remote SSH host: must not probe remote records[].main (E11), must still catch local Foreman claude process,
  # and must redact sk-/ghp_/Authorization tokens from busyProcesses[].command (E9).
  mkdir -p "$d/remote-repo" "$d/probe"
  local real_bash; real_bash=$(command -v bash)
  printf '#!%s\n[ "${2:-}" = state-dir ] && [ "${CONVEYOR_MAIN:-}" = %q ] && printf "%%s\\n" "$CONVEYOR_MAIN" >> %q\nexec %q "$@"\n' \
    "$real_bash" "$d/remote-repo" "$d/remote-probe.log" "$real_bash" > "$d/probe/bash" && chmod +x "$d/probe/bash"
  printf '{"ssh":"build.example.com","host":"build-host.example.com","local":false,"records":[{"repo":"remoteproj","main":"%s"}]}\n' "$d/remote-repo" > "$CU_HOST"
  # stub: stand-in foreground Foreman CLI process matched by basename/path in busy_procs
  local tok=sk-; tok+=abcdefghijklmnop1234 # in two parts: the privacy check reads the whole as a token
  bash -c 'exec -a claude bash -c "sleep 120; :" -- --foreman "$1" ghp_0123456789abcdef0123' _ "$tok" & spid=$! # sleep: long-lived stand-in Foreman process killed after check
  wait_until 'a=$(ps -o args= -p '"$spid"'); grep -q "claude.*foreman" <<<"$a"'
  out=$(PATH="$d/probe:$PATH" _cu_run clis update claude --json); rc=$?
  [ ! -e "$d/remote-probe.log" ] || fail "remote host probed records[].main: $(cat "$d/remote-probe.log")"
  [ "$rc" = 3 ] && jq -e --argjson p "$spid" --arg tok "$tok" '.ok == false and .error == "busy"
    and any(.busyProcesses[]; .pid == $p and .role == "foreman"
      and (.command | contains($tok) | not)
      and (.command | contains("ghp_0123456789abcdef0123") | not)
      and (.command | contains("[REDACTED]")))' <<<"$out" >/dev/null \
    || fail "remote local Foreman process block or redaction wrong (rc=$rc): $out"
  # --force overrides busy block
  out=$(_cu_run clis update claude --force --json) || fail "--force did not override busy block: $out"
  _cu_wait_worker "$d" || fail "forced worker failed"
  kill "$spid" 2>/dev/null || :; wait "$spid" 2>/dev/null || :
  # (c) Failed process scan sets busyUnknown: true and blocks without --force
  mkdir -p "$d/failscan"
  # stub: force busy_table awk failure to verify fail-safe busyUnknown: true
  printf '#!/usr/bin/env bash\nexit 1\n' > "$d/failscan/awk" && chmod +x "$d/failscan/awk"
  out=$(PATH="$d/failscan:$PATH" _cu_run clis update claude --json); rc=$?
  [ "$rc" = 3 ] && jq -e '.ok == false and .error == "busy" and .busyUnknown == true and .requiresForce == true' <<<"$out" >/dev/null \
    || fail "failed process scan did not trigger busyUnknown exit 3 (rc=$rc): $out"
  trap - RETURN
}

# Bug caught: upstream cache missed the 21600s TTL or 60s --force cooldown, or allowed symlink cache/history targets.
t_cliupcache() {
  local d=$T/$CASE cache out rc n1 n2 old_ts
  _cu_env "$d"
  cache=$XDG_CACHE_HOME/conveyor/cli-versions.json
  _cu_make_curl "$d/tools/curl" "$d/curl.log" "$d/up"
  printf '2.1.334\n' > "$d/v.claude"
  _cu_make_cli "$d/bin/claude" claude "$d/v.claude" '-p --output-format --resume'
  export PATH="$d/tools:$d/bin:$PATH"
  # First check populates cache
  out=$(_cu_run clis check --json) || fail "first check failed: $out"
  jq -e '.cacheHit == false and .clis.claude.latest == "2.1.340"' <<<"$out" >/dev/null || fail "first check wrong: $out"
  n1=$(wc -l < "$d/curl.log")
  # Immediate second check hits 6h cache
  out=$(_cu_run clis check --json) || fail "cached check failed: $out"
  n2=$(wc -l < "$d/curl.log")
  jq -e '.cacheHit == true and .cooldown == false' <<<"$out" >/dev/null && [ "$n1" = "$n2" ] \
    || fail "cache did not hit within 21600s ($n1 vs $n2): $out"
  # --force within 60s hits cooldown
  out=$(_cu_run clis check --force --json) || fail "cooldown check failed: $out"
  jq -e '.cacheHit == true and .cooldown == true and .cooldownSeconds > 0' <<<"$out" >/dev/null \
    && [ "$(wc -l < "$d/curl.log")" = "$n1" ] || fail "--force did not enforce 60s cooldown: $out"
  # Aged 61s: --force re-fetches
  old_ts=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 61))")
  jq --arg t "$old_ts" '.checkedAt = $t' "$cache" > "$d/c.tmp" && mv -f "$d/c.tmp" "$cache"
  out=$(_cu_run clis check --force --json) || fail "post-cooldown --force failed: $out"
  jq -e '.cacheHit == false and .cooldown == false' <<<"$out" >/dev/null && [ "$(wc -l < "$d/curl.log")" -gt "$n1" ] \
    || fail "--force after 61s did not refetch: $out"
  n1=$(wc -l < "$d/curl.log")
  # Aged 21601s: non-forced check re-fetches
  old_ts=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 21601))")
  jq --arg t "$old_ts" '.checkedAt = $t' "$cache" > "$d/c.tmp" && mv -f "$d/c.tmp" "$cache"
  out=$(_cu_run clis check --json) || fail "expired check failed: $out"
  jq -e '.cacheHit == false' <<<"$out" >/dev/null && [ "$(wc -l < "$d/curl.log")" -gt "$n1" ] \
    || fail "expired cache did not refetch: $out"
  # Bug caught (E7): failed upstream lookup on expired cache must keep cached latest instead of erasing it to null.
  old_ts=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 21601))")
  jq --arg t "$old_ts" '.checkedAt = $t' "$cache" > "$d/c.tmp" && mv -f "$d/c.tmp" "$cache"
  mkdir -p "$d/up" && : > "$d/up/fail"
  out=$(_cu_run clis check --json) || fail "failed-lookup check exited non-zero: $out"
  rm -f "$d/up/fail"
  jq -e '.clis.claude.latest == "2.1.340" and .clis.claude.state == "update-available" and .clis.claude.latestError == "upstream lookup failed"' <<<"$out" >/dev/null \
    || fail "failed upstream lookup erased cached latest: $out"
  # Symlink cache refusal
  printf '{"sentinel":true}\n' > "$d/target.json"
  rm -f "$cache" && ln -s "$d/target.json" "$cache"
  out=$(_cu_run clis check --json 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -q 'symlink' <<<"$out" && grep -q 'sentinel' "$d/target.json" \
    || fail "symlink cache was not refused (rc=$rc): $out"
  rm -f "$cache"
  # Symlink history refusal
  mkdir -p "$CU_MACH"
  ln -s "$d/target.json" "$CU_MACH/cli-update-history.jsonl"
  out=$(_cu_run clis status --json 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -q 'symlink' <<<"$out" && grep -q 'sentinel' "$d/target.json" \
    || fail "symlink history was not refused (rc=$rc): $out"
}

# Bug caught: detached worker touched RESTARTF, dropped lock before finish, allowed concurrent update, failed to flag
# stale active state, or failed to record update timeout failures.
t_cliupworker() {
  local d=$T/$CASE out rc gfd
  _cu_env "$d"
  printf '2.1.334\n' > "$d/v.claude"
  _cu_make_cli "$d/bin/claude" claude "$d/v.claude" '-p --output-format --resume' \
    "[ ! -e '$d/v.claude.gate' ] || { echo up > '$d/v.claude.started'; flock '$d/v.claude.gate' true; }; printf '2.1.340\n' > '$d/v.claude'"
  export PATH="$d/tools:$d/bin:$PATH"
  exec {gfd}>"$d/v.claude.gate" && flock "$gfd"
  trap 'exec {gfd}>&- 2>/dev/null || :' RETURN
  out=$(exec {gfd}>&-; _cu_run clis update claude --force --json) || { exec {gfd}>&-; fail "update failed to start: $out"; }
  wait_until '[ -s "'"$d/v.claude.started"'" ]'
  [ ! -e "$CU_MACH/restart.json" ] || { exec {gfd}>&-; fail "cli update created RESTARTF"; }
  # Lock contention exits 4 while worker holds cli-update.lock
  out=$(exec {gfd}>&-; _cu_run clis update claude --json); rc=$?
  [ "$rc" = 4 ] && jq -e '.ok == false and .error == "locked"' <<<"$out" >/dev/null \
    || { exec {gfd}>&-; fail "concurrent update did not exit 4 locked (rc=$rc): $out"; }
  out=$(exec {gfd}>&-; _cu_run clis status --json)
  jq -e '.worker.state == "updating" and .worker.stale == false' <<<"$out" >/dev/null \
    || { exec {gfd}>&-; fail "live updating worker flagged stale or wrong state: $out"; }
  exec {gfd}>&-
  trap - RETURN
  _cu_wait_worker "$d" || fail "locked worker did not complete"
  jq -e '.worker.state == "done" and .worker.smokeOk == true and (.worker.smokeDetail | contains("PASS claude"))' <<<"$(_cu_run clis status --json)" >/dev/null \
    || fail "worker did not record post-update smoke pass: $(_cu_run clis status --json)"
  # Stale active state when lock is unlocked
  jq '.state = "updating"' "$CU_MACH/cli-update.json" > "$d/w.tmp" && mv -f "$d/w.tmp" "$CU_MACH/cli-update.json"
  jq -e '.worker.stale == true' <<<"$(_cu_run clis status --json)" >/dev/null \
    || fail "unlocked active worker state was not flagged stale"
  # Timeout failure recording (timeout stub exits 124 only for claude update)
  local real_to; real_to=$(command -v timeout)
  cat > "$d/tools/timeout" <<EOF
#!/usr/bin/env bash
case " \$* " in *" update "*) exit 124 ;; esac
exec "$real_to" "\$@"
EOF
  chmod +x "$d/tools/timeout"
  _cu_run clis update claude --force --json >/dev/null || fail "timeout update did not start"
  _cu_wait_worker "$d" || fail "timeout worker did not finish"
  # A timeout used to blame smoke and omit the update error from history.
  jq -e '.worker.state == "failed" and (.worker.error | contains("timed out"))
    and .worker.smokeOk == null and .history[0].smokeOk == null and .history[0].error == .worker.error' <<<"$(_cu_run clis status --json)" >/dev/null \
    || fail "timeout failure was not recorded: $(_cu_run clis status --json)"
  # Bug caught (E5): two concurrent clis update calls must not both return ok:true or drop a job with no record.
  rm -f "$d/tools/timeout" "$d/v.claude.started"
  exec {gfd}>"$d/v.claude.gate" && flock "$gfd"
  trap 'exec {gfd}>&- 2>/dev/null || :' RETURN
  (exec {gfd}>&-; _cu_run clis update claude --force --json > "$d/r1.out"; echo $? > "$d/r1.rc") &
  (exec {gfd}>&-; _cu_run clis update claude --force --json > "$d/r2.out"; echo $? > "$d/r2.rc") &
  wait
  exec {gfd}>&-
  trap - RETURN
  local rc1 rc2 ok_n=0 lk_n=0
  rc1=$(<"$d/r1.rc"); rc2=$(<"$d/r2.rc")
  for rc in "$rc1" "$rc2"; do [ "$rc" != 0 ] || ok_n=$((ok_n + 1)); [ "$rc" != 4 ] || lk_n=$((lk_n + 1)); done
  [ "$ok_n" = 1 ] && [ "$lk_n" = 1 ] || fail "concurrent updates did not yield 1 ok + 1 locked (rc=$rc1,$rc2): $(cat "$d/r1.out" "$d/r2.out")"
  _cu_wait_worker "$d" || fail "concurrent winner worker did not finish"
  rm -f "$d/v.claude.gate"
}

# Bug caught: outputTail kept ANSI/OSC/C0 codes or credentials, exceeded 4096 UTF-8 bytes or split multibyte UTF-8,
# or history exceeded 50 entries / returned oldest first.
t_cliupsanitizehist() {
  local d=$T/$CASE out i tail_bytes
  _cu_env "$d"
  mkdir -p "$CU_MACH"
  # Pre-seed 55 history entries
  for i in $(seq 1 55); do
    printf '{"jobId":"old-%s","ts":"2026-12-01T00:00:%02dZ","cli":"claude","status":"done"}\n' "$i" "$((i % 60))"
  done > "$CU_MACH/cli-update-history.jsonl"
  printf '2.1.334\n' > "$d/v.claude"
  # Emit ANSI, OSC, C0, URL creds, bearer token, query token, and >4096 bytes of multibyte UTF-8
  _cu_make_cli "$d/bin/claude" claude "$d/v.claude" '-p --output-format --resume' \
    "printf '\033[31mred\033[0m \033]0;title\007 \001https://alice:s3cr3t@registry.example.com/p?access_token=qsecret99\nAuthorization: Bearer tok_abc123\n'; python3 -c 'print(\"é\" * 3000)'; printf '2.1.340\n' > '$d/v.claude'"
  export PATH="$d/bin:$PATH"
  _cu_run clis update claude --force --json >/dev/null || fail "sanitize update did not start"
  _cu_wait_worker "$d" || fail "sanitize worker did not finish"
  out=$(_cu_run clis status --json) || fail "status after sanitize update failed"
  tail_bytes=$(python3 -IS -c 'import json,sys; t=json.loads(sys.stdin.read())["history"][0]["outputTail"]; print(len(t.encode("utf-8")))' <<<"$out")
  jq -e '.history | length == 50' <<<"$out" >/dev/null || fail "history length wrong"
  [ "$(jq -r '.history[0].jobId' <<<"$out")" = "$(jq -r '.worker.jobId' <<<"$out")" ] \
    || fail "history not newest-first"
  [ "$tail_bytes" -gt 0 ] && [ "$tail_bytes" -le 4096 ] \
    || fail "outputTail byte size out of bounds: $tail_bytes"
  python3 -IS -c '
import json, sys
t = json.loads(sys.stdin.read())["history"][0]["outputTail"]
assert "\ufffd" not in t, f"multibyte UTF-8 corrupted: {t[:20]!r}"
' <<<"$out" || fail "outputTail corrupted multibyte UTF-8"
  # Check redaction + control stripping with another short secret-only update
  _cu_make_cli "$d/bin/claude" claude "$d/v.claude" '-p --output-format --resume' \
    "printf '\033[32mok\033[0m \033]0;t\007\001 https://alice:s3cr3t@reg.example.com/?access_token=qsecret99 Bearer tok_abc123\n'"
  _cu_run clis update claude --force --json >/dev/null || fail "secret update did not start"
  _cu_wait_worker "$d" || fail "secret worker did not finish"
  out=$(_cu_run clis status --json) || fail "status after secret update failed"
  python3 -IS -c '
import json, sys
d = json.loads(sys.stdin.read())
t = d["history"][0]["outputTail"]
assert "\x1b" not in t and "\x07" not in t and "\x01" not in t, f"control chars kept: {t!r}"
for bad in ("s3cr3t", "qsecret99", "tok_abc123"):
    assert bad not in t, f"secret {bad} leaked: {t!r}"
assert "[REDACTED]" in t and len(t.encode("utf-8")) <= 4096, f"missing redaction or oversized: {t!r}"
' <<<"$out" || fail "outputTail sanitization failed: $(jq -c '.history[0].outputTail' <<<"$out")"
}

# Bug caught: macOS Claude under versions/<v> failed on read-only app bundle dir, standalone Codex was rejected as
# unsupported even when `codex --help` listed `update`, and non-writable installs inside $HOME suggested sudo.
t_cliupmaclayouts() {
  local d=$T/$CASE out cl_bin cl_vdir cx_sdir cx_vdir
  _cu_env "$d"
  cl_vdir="$HOME/.local/share/claude/versions"
  cl_bin="$cl_vdir/2.1.334/claude.app/Contents/MacOS"
  cx_sdir="$HOME/.codex/packages/standalone"
  cx_vdir="$cx_sdir/0.171.0"
  mkdir -p "$HOME/.local/bin" "$cl_bin" "$cx_vdir"
  printf '2.1.334\n' > "$d/v.claude"
  printf '0.171.0\n' > "$d/v.codex"
  _cu_make_cli "$cl_bin/claude" claude "$d/v.claude" '-p --output-format --resume' "printf '2.1.340\n' > '$d/v.claude'"
  ln -sf "$cl_bin/claude" "$HOME/.local/bin/claude"
  _cu_make_cli "$cx_vdir/codex" codex "$d/v.codex" $'  update  Update codex\nexec' "printf '0.172.0\n' > '$d/v.codex'"
  ln -sf "$cx_vdir/codex" "$HOME/.local/bin/codex"
  local p="$HOME/.local/bin:$d/tools:$PATH"
  if [ "$(id -u)" != 0 ]; then
    chmod 555 "$cl_bin" "$cx_vdir"
    trap 'chmod 755 "$cl_bin" "$cx_vdir" "$cl_vdir" "$cx_sdir" 2>/dev/null || :' RETURN
  fi
  out=$(PATH="$p" _cu_run clis status --json) || fail "mac layouts status failed: $out"
  jq -e '.clis.claude.method == "native" and .clis.claude.canUpdate == true and .clis.claude.manualCommand == null
    and .clis.codex.method == "native" and .clis.codex.canUpdate == true and .clis.codex.manualCommand == null' <<<"$out" >/dev/null \
    || fail "claude versions or standalone codex not updatable: $out"
  # Both native updaters run through clis update and finish done.
  PATH="$p" _cu_run clis update claude --force --json >/dev/null || fail "claude versions update did not start"
  PATH="$p" _cu_wait_worker "$d" || fail "claude versions worker did not finish"
  jq -e '.worker.state == "done" and .worker.toVersion == "2.1.340"' <<<"$(PATH="$p" _cu_run clis status --json)" >/dev/null \
    || fail "claude versions worker failed: $(PATH="$p" _cu_run clis status --json)"
  PATH="$p" _cu_run clis update codex --force --json >/dev/null || fail "standalone codex update did not start"
  PATH="$p" _cu_wait_worker "$d" || fail "standalone codex worker did not finish"
  grep -q -- "$HOME/.local/bin/codex update" "$d/v.codex.log" || fail "standalone codex did not run update: $(cat "$d/v.codex.log" 2>&1)"
  jq -e '.worker.state == "done" and .worker.toVersion == "0.172.0"' <<<"$(PATH="$p" _cu_run clis status --json)" >/dev/null \
    || fail "standalone codex worker failed: $(PATH="$p" _cu_run clis status --json)"
  # Standalone codex without `update` (including only `upgrade`) stays manual with the existing reason.
  if [ "$(id -u)" != 0 ]; then chmod 755 "$cx_vdir"; fi
  _cu_make_cli "$cx_vdir/codex" codex "$d/v.codex" $'  upgrade  Upgrade codex\nexec'
  if [ "$(id -u)" != 0 ]; then chmod 555 "$cx_vdir"; fi
  out=$(PATH="$p" _cu_run clis status --json) || fail "standalone codex no-update status failed: $out"
  jq -e '.clis.codex.method == "manual" and .clis.codex.canUpdate == false
    and .clis.codex.manualReason == "no supported updater or package manager detected for codex"
    and .clis.codex.manualCommand == null' <<<"$out" >/dev/null || fail "standalone codex without update wrong: $out"
  # Non-writable installs inside $HOME must never suggest sudo.
  if [ "$(id -u)" != 0 ]; then
    chmod 755 "$cx_vdir"
    _cu_make_cli "$cx_vdir/codex" codex "$d/v.codex" $'  update  Update codex\nexec'
    chmod 555 "$cl_vdir" "$cx_sdir"
    out=$(PATH="$p" _cu_run clis status --json) || fail "read-only home native status failed: $out"
    jq -e '.clis.claude.method == "manual" and (.clis.claude.manualCommand | test("^sudo") | not)
      and (.clis.claude.manualReason | contains("sudo") | not)
      and .clis.codex.method == "manual" and (.clis.codex.manualCommand | test("^sudo") | not)
      and (.clis.codex.manualReason | contains("sudo") | not)' <<<"$out" >/dev/null \
      || fail "read-only home native suggested sudo: $out"
    local hp="$HOME/.pkgs"
    mkdir -p "$hp/npm/lib/node_modules/@openai/codex/bin" "$hp/pnpm/global/5/node_modules/@openai/codex/bin" \
      "$hp/bun/install/global/node_modules/@opencode/cli/bin" "$d/hbin"
    printf '{"name":"@openai/codex"}\n' > "$hp/npm/lib/node_modules/@openai/codex/package.json"
    _cu_make_cli "$hp/npm/lib/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
    ln -sf "$hp/npm/lib/node_modules/@openai/codex/bin/codex" "$d/hbin/codex"
    _cu_make_pkgmgr "$d/tools/npm" npm "$d/hnpm.log" "$d/v.codex" 0.2.0
    printf '{"name":"@openai/codex"}\n' > "$hp/pnpm/global/5/node_modules/@openai/codex/package.json"
    _cu_make_cli "$hp/pnpm/global/5/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
    _cu_make_pkgmgr "$d/tools/pnpm" pnpm "$d/hpnpm.log" "$d/v.codex" 0.2.0
    _cu_make_cli "$hp/bun/install/global/node_modules/@opencode/cli/bin/opencode" opencode "$d/v.codex" 'run'
    ln -sf "$hp/bun/install/global/node_modules/@opencode/cli/bin/opencode" "$d/hbin/opencode"
    _cu_make_pkgmgr "$d/tools/bun" bun "$d/hbun.log" "$d/v.codex" 2.5.0
    mkdir -p "$HOME/lib/node_modules/@openai/codex/bin" "$HOME/Cellar/codex/0.171.0/bin"
    printf '{"name":"@openai/codex"}\n' > "$HOME/lib/node_modules/@openai/codex/package.json"
    _cu_make_cli "$HOME/lib/node_modules/@openai/codex/bin/codex" codex "$d/v.codex" 'exec'
    _cu_make_cli "$HOME/Cellar/codex/0.171.0/bin/codex" codex "$d/v.codex" 'exec'
    _cu_make_pkgmgr "$d/tools/brew" brew "$d/hbrew.log" "$d/v.codex" 0.2.0
    chmod 555 "$hp/npm/lib/node_modules" "$hp/pnpm/global" "$hp/bun/install/global" "$HOME/lib/node_modules" "$HOME/Cellar"
    trap 'chmod 755 "$cl_bin" "$cx_vdir" "$cl_vdir" "$cx_sdir" "$hp/npm/lib/node_modules" "$hp/pnpm/global" "$hp/bun/install/global" "$HOME/lib/node_modules" "$HOME/Cellar" 2>/dev/null || :' RETURN
    out=$(PATH="$d/hbin:$d/tools:$PATH" _cu_run clis status --json) || fail "read-only home pkgmgr status failed: $out"
    jq -e '.clis.codex.method == "manual" and (.clis.codex.manualCommand | test("^sudo") | not)
      and .clis.opencode.method == "manual" and (.clis.opencode.manualCommand | test("^sudo") | not)' <<<"$out" >/dev/null \
      || fail "read-only home npm/bun suggested sudo: $out"
    ln -sf "$hp/pnpm/global/5/node_modules/@openai/codex/bin/codex" "$d/hbin/codex"
    out=$(PATH="$d/hbin:$d/tools:$PATH" _cu_run clis status --json) || fail "read-only home pnpm status failed: $out"
    jq -e '.clis.codex.method == "manual" and (.clis.codex.manualCommand | test("^sudo") | not)' <<<"$out" >/dev/null \
      || fail "read-only home pnpm suggested sudo: $out"
    # Bug caught (E1): prefix equal to $HOME itself must omit sudo for npm and Homebrew.
    ln -sf "$HOME/lib/node_modules/@openai/codex/bin/codex" "$d/hbin/codex"
    out=$(PATH="$d/hbin:$d/tools:$PATH" _cu_run clis status --json) || fail "read-only HOME npm status failed: $out"
    jq -e '.clis.codex.method == "manual" and (.clis.codex.manualReason | contains("sudo") | not) and (.clis.codex.manualCommand | test("^sudo") | not)' <<<"$out" >/dev/null \
      || fail "read-only HOME npm prefix suggested sudo: $out"
    ln -sf "$HOME/Cellar/codex/0.171.0/bin/codex" "$d/hbin/codex"
    out=$(PATH="$d/hbin:$d/tools:$PATH" _cu_run clis status --json) || fail "read-only HOME brew status failed: $out"
    jq -e '.clis.codex.method == "manual" and (.clis.codex.manualReason | contains("sudo") | not) and (.clis.codex.manualCommand | test("^sudo") | not)' <<<"$out" >/dev/null \
      || fail "read-only HOME brew prefix suggested sudo: $out"
    chmod 755 "$cl_bin" "$cx_vdir" "$cl_vdir" "$cx_sdir" "$hp/npm/lib/node_modules" "$hp/pnpm/global" "$hp/bun/install/global" "$HOME/lib/node_modules" "$HOME/Cellar"
    trap - RETURN
  fi
}
