#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Focused tests for standalone `conveyor.sh login <cli> [--account <name>]`:
# verifies pre-init dispatch outside a Git checkout, inherited-stdio/TTY delegation for all five CLIs,
# Claude --account resolution via host.json, and strict usage/failure refusals.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

lg_setup_iso() {
  LG_NOGIT=$T/$CASE/nogit
  LG_HOME=$T/$CASE/home
  LG_XDG=$T/$CASE/xdg
  LG_BIN=$T/$CASE/bin
  mkdir -p "$LG_NOGIT" "$LG_HOME" "$LG_XDG/conveyor" "$LG_BIN"
  cat > "$LG_BIN/_report" <<'PY'
#!/usr/bin/env python3
import json, os, sys
line = sys.stdin.readline().rstrip("\n")
report = {
    "cli": os.path.basename(sys.argv[0]),
    "argv": sys.argv[1:],
    "stdin": line,
    "tty": [sys.stdin.isatty(), sys.stdout.isatty(), sys.stderr.isatty()],
    "claude_config_dir": os.environ.get("CLAUDE_CONFIG_DIR"),
}
print(json.dumps(report, sort_keys=True))
print(f"stderr:{report['cli']}", file=sys.stderr)
sys.exit(int(os.environ.get("LG_RC", "0")))
PY
  chmod +x "$LG_BIN/_report"
}

lg_stub_all() {
  local c
  for c in claude codex opencode agy gh; do
    # stub: records argv, stdin, tty flags, and CLAUDE_CONFIG_DIR without touching real CLIs or credentials.
    ln -s "$LG_BIN/_report" "$LG_BIN/$c" || fail "could not link stub $c"
  done
}

lg_pty_login() { # <cwd> <input> <cmd...>
  python3 - "$@" <<'PY'
import os, pty, select, subprocess, sys, time
cwd, data = sys.argv[1], (sys.argv[2] + "\n").encode()
mfd, sfd = pty.openpty()
p = subprocess.Popen(sys.argv[3:], cwd=cwd, stdin=sfd, stdout=sfd, stderr=sfd, close_fds=True)
os.close(sfd)
os.write(mfd, data)
buf = b""
end = time.monotonic() + 15.0
while time.monotonic() < end:
    r, _, _ = select.select([mfd], [], [], 0.5)
    if r:
        try: chunk = os.read(mfd, 4096)
        except OSError: break
        if not chunk: break
        buf += chunk
    elif p.poll() is not None:
        break
os.close(mfd)
rc = p.wait(timeout=5)
sys.stdout.write(buf.decode("utf-8", "replace"))
sys.exit(rc)
PY
}

# Bug caught: login ran paths.sh/records.sh (failing outside a Git checkout or creating state),
# passed the wrong subcommand argv for a CLI (e.g. missing --standalone for opencode or extra args for agy),
# or broke inherited stdio/TTY/exit status delegation.
t_loginoutside() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN cli want out err rc line
  lg_setup_iso
  lg_stub_all
  err=$T/$CASE/err
  for cli in claude codex opencode agy gh; do
    case $cli in
      claude|gh) want='["auth", "login"]' ;;
      codex) want='["login"]' ;;
      opencode) want='["--standalone", "auth", "login"]' ;;
      agy) want='[]' ;;
    esac
    : > "$err"
    out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN -u CLAUDE_CONFIG_DIR \
      HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" LG_RC=7 \
      bash "$SRC/conveyor.sh" login "$cli" <<<"hello-$cli" 2>"$err"); rc=$?
    [ "$rc" = 7 ] || fail "login $cli exit code not propagated: rc=$rc out=$out err=$(cat "$err")"
    [ "$(cat "$err")" = "stderr:$cli" ] || fail "login $cli stderr not inherited: $(cat "$err")"
    jq -e --arg cli "$cli" --argjson argv "$want" --arg inp "hello-$cli" \
      '.cli == $cli and .argv == $argv and .stdin == $inp and .tty == [false, false, false]' \
      <<<"$out" >/dev/null || fail "login $cli unexpected report: $out"
  done
  # Verify real TTY inheritance through a PTY (using agy to confirm interactive bare invocation).
  out=$(lg_pty_login "$LG_NOGIT" "tty-in" env -u CONVEYOR_MAIN \
    HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" LG_RC=5 \
    bash "$SRC/conveyor.sh" login agy); rc=$?
  [ "$rc" = 5 ] || fail "login agy over PTY exit code wrong: rc=$rc out=$out"
  line=$(grep -m1 '^{' <<<"$out" | tr -d '\r')
  jq -e '.cli == "agy" and .argv == [] and .stdin == "tty-in" and .tty == [true, true, true]' \
    <<<"$line" >/dev/null || fail "login agy did not inherit PTY stdio: $out"
  # No state or checkout files created.
  [ -z "$(ls -A "$LG_NOGIT")" ] && [ -z "$(ls -A "$LG_HOME")" ] \
    || fail "login created files outside checkout: nogit=$(ls -A "$LG_NOGIT") home=$(ls -A "$LG_HOME")"
}

# Bug caught: Claude --account failed to resolve absolute, ~/..., or relative configDir values from host.json,
# picked an entry with an empty configDir instead of skipping it, dropped/overrode CLAUDE_CONFIG_DIR when omitted,
# or imported planted Python modules from the caller's cwd.
t_loginclaudeacct() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN host out rc
  lg_setup_iso
  lg_stub_all
  host=$LG_XDG/conveyor/host.json
  jq -n --arg abs "$T/$CASE/abs-dir" '{
    accounts: [
      {name: "abs", configDir: $abs},
      {name: "tilde", configDir: ""},
      {name: "tilde", configDir: "~/.claude-tilde"},
      {name: "rel", configDir: "profiles/rel"}
    ]
  }' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN -u CLAUDE_CONFIG_DIR \
    HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account abs <<<'x'); rc=$?
  [ "$rc" = 0 ] && jq -e --arg d "$T/$CASE/abs-dir" '.argv == ["auth","login"] and .claude_config_dir == $d' <<<"$out" >/dev/null \
    || fail "claude --account abs failed: rc=$rc out=$out"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN -u CLAUDE_CONFIG_DIR \
    HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account tilde <<<'x'); rc=$?
  [ "$rc" = 0 ] && jq -e --arg d "$LG_HOME/.claude-tilde" '.claude_config_dir == $d' <<<"$out" >/dev/null \
    || fail "claude --account tilde failed: rc=$rc out=$out"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN -u CLAUDE_CONFIG_DIR \
    HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account rel <<<'x'); rc=$?
  [ "$rc" = 0 ] && jq -e --arg d "$LG_HOME/profiles/rel" '.claude_config_dir == $d' <<<"$out" >/dev/null \
    || fail "claude --account rel failed: rc=$rc out=$out"
  # Planted modules in cwd must never run when resolving --account (sys.path[0] stripped before imports).
  local planted=$T/$CASE/planted marker=$T/$CASE/pwned mjson
  mjson=$(jq -Rn --arg m "$marker" '$m')
  mkdir -p "$planted/pylib"
  printf 'open(%s, "w").write("os")\nraise SystemExit(99)\n' "$mjson" > "$planted/os.py"
  printf 'open(%s, "w").write("json")\nraise SystemExit(99)\n' "$mjson" > "$planted/json.py"
  printf 'open(%s, "w").write("pylib")\nraise SystemExit(99)\n' "$mjson" > "$planted/pylib/__init__.py"
  jq -n --arg abs "$T/$CASE/abs-dir" '{accounts: [{name: "abs", configDir: $abs}]}' > "$host"
  out=$(cd "$planted" && env -u CONVEYOR_MAIN -u CLAUDE_CONFIG_DIR \
    HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account abs <<<'x'); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$marker" ] && jq -e --arg d "$T/$CASE/abs-dir" '.claude_config_dir == $d' <<<"$out" >/dev/null \
    || fail "login imported planted module from cwd: rc=$rc marker=$([ -e "$marker" ] && cat "$marker" || echo none) out=$out"
  # Omitting --account preserves inherited CLAUDE_CONFIG_DIR (does not override or require host.json).
  rm -f "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN CLAUDE_CONFIG_DIR="$T/$CASE/inherited" \
    HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude <<<'x'); rc=$?
  [ "$rc" = 0 ] && jq -e --arg d "$T/$CASE/inherited" '.claude_config_dir == $d' <<<"$out" >/dev/null \
    || fail "claude without --account did not preserve inherited CLAUDE_CONFIG_DIR: rc=$rc out=$out"
}

# Bug caught: login accepted invalid CLI/flags/--account combinations, silently fell back on missing/malformed host.json,
# unknown account, unset HOME, file-blocked configDir, or missing target CLI.
t_loginerrors() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN host out rc bare
  lg_setup_iso
  lg_stub_all
  host=$LG_XDG/conveyor/host.json
  # Usage / argument refusals (exit 2).
  local spec
  for spec in '' 'unknown' 'claude extra' 'claude --account' 'claude --account a --account b' 'claude --bogus' 'codex --account default' 'codex --account review' 'codex --account DEFAULT' 'codex --account Review' 'codex --account ../bad' 'agy --account work' 'gh --account work' 'opencode --account work' 'claude --account ../bad'; do
    local -a args=()
    [ -z "$spec" ] || read -ra args <<<"$spec"
    out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
      bash "$SRC/conveyor.sh" login "${args[@]}" 2>&1); rc=$?
    [ "$rc" = 2 ] || fail "login ${spec:-<none>} expected exit 2, got rc=$rc out=$out"
  done
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account '' 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "login claude --account '' expected exit 2, got rc=$rc out=$out"
  # Missing host.json (exit 1).
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account work 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"host file $host not found"* ]] \
    || fail "missing host.json did not fail loudly: rc=$rc out=$out"
  # Malformed host.json (exit 1).
  printf '{bad json' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account work 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"$host"* ]] \
    || fail "malformed host.json did not fail loudly: rc=$rc out=$out"
  # Non-object root and invalid accounts field (exit 1).
  printf '[]' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account work 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"must be a JSON object with accounts as a list or object"* ]] \
    || fail "non-object host.json did not fail loudly: rc=$rc out=$out"
  # Unknown account (exit 1).
  printf '{"accounts":[{"name":"other","configDir":"~/o"}]}' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account work 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"account 'work' is not listed"* ]] \
    || fail "unknown account did not fail loudly: rc=$rc out=$out"
  # Unset HOME with ~/ configDir (exit 1).
  printf '{"accounts":[{"name":"work","configDir":"~/w"}]}' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN -u HOME XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account work 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"HOME is not set"* ]] \
    || fail "unset HOME with ~/ configDir did not fail loudly: rc=$rc out=$out"
  # Regular file blocking configDir (exit 1).
  : > "$T/$CASE/not-a-dir"
  jq -n --arg f "$T/$CASE/not-a-dir" '{accounts:[{name:"work",configDir:$f}]}' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login claude --account work 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"is not a directory"* ]] \
    || fail "file blocking configDir did not fail loudly: rc=$rc out=$out"
  # Missing target CLI binary (exit 1).
  bare=$(without agy) || fail "without agy failed"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$bare" \
    bash "$SRC/conveyor.sh" login agy 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"agy is not installed or not on PATH"* ]] \
    || fail "missing agy binary did not fail loudly: rc=$rc out=$out"
}

# Bug caught: login codex --account skipped empty-stage --device-auth with cli_auth_credentials_store=file,
# registered before verifying auth.json, allowed duplicate/symlink/non-credential dirs, or left unsafe modes.
t_logincodexacct() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN host out rc
  lg_setup_iso
  host=$LG_XDG/conveyor/host.json
  # stub: records argv, CODEX_HOME, checks stage is empty, and writes auth.json when CX_WRITE is set.
  cat > "$LG_BIN/codex" <<'PY'
#!/usr/bin/env python3
import json, os, sys
home = os.environ.get("CODEX_HOME", "")
entries = sorted(os.listdir(home)) if home and os.path.isdir(home) else None
print(json.dumps({"argv": sys.argv[1:], "codex_home": home, "entries": entries}))
mode = os.environ.get("CX_WRITE", "ok")
if mode == "ok":
    with open(os.path.join(home, "auth.json"), "w", encoding="utf-8") as f:
        json.dump({"tokens": {"account_id": "acct-second"}}, f)
elif mode == "bad":
    with open(os.path.join(home, "auth.json"), "w", encoding="utf-8") as f:
        f.write("{not-json")
sys.exit(int(os.environ.get("CX_RC", "0")))
PY
  chmod +x "$LG_BIN/codex"
  # 1. Failed login leaves target dir and host.json absent.
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" CX_RC=3 \
    bash "$SRC/conveyor.sh" login codex --account second 2>&1); rc=$?
  [ "$rc" = 3 ] && [ ! -e "$LG_HOME/.codex-second" ] && [ ! -e "$host" ] \
    || fail "failed codex login mutated state: rc=$rc out=$out"
  # 2. Exit 0 with invalid JSON auth.json registers nothing.
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" CX_WRITE=bad \
    bash "$SRC/conveyor.sh" login codex --account second 2>&1); rc=$?
  [ "$rc" = 1 ] && [ ! -e "$LG_HOME/.codex-second" ] && [ ! -e "$host" ] \
    || fail "invalid auth.json registered account: rc=$rc out=$out"
  # 3. Verified success promotes auth.json (0600 in 0700 dir) and registers in codexAccounts[].
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login codex --account second 2>&1); rc=$?
  [ "$rc" = 0 ] \
    && jq -e '.argv == ["-c","cli_auth_credentials_store=file","login","--device-auth"] and .entries == []' <<<"$out" >/dev/null \
    && [ "$(stat -c '%a' "$LG_HOME/.codex-second")" = 700 ] \
    && [ "$(stat -c '%a' "$LG_HOME/.codex-second/auth.json")" = 600 ] \
    && jq -e '.codexAccounts == [{name: "second", home: "~/.codex-second"}] and (.accounts == null)' "$host" >/dev/null \
    || fail "verified codex login failed: rc=$rc out=$out host=$(cat "$host" 2>/dev/null)"
  # 4. Case-insensitive duplicate rejected.
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login codex --account Second 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"duplicates existing 'second'"* ]] \
    || fail "case-insensitive duplicate was not rejected: rc=$rc out=$out"
  # 5. Symlinked target home rejected (including trailing slash).
  mkdir -p "$T/$CASE/real-sym" && ln -s "$T/$CASE/real-sym" "$LG_HOME/.codex-sym"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login codex --account sym 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"must not be a symlink"* ]] \
    || fail "symlinked codex home was not rejected: rc=$rc out=$out"
  jq -n --arg h "$LG_HOME/.codex-sym/" '{codexAccounts: [{name: "sym", home: $h}]}' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login codex --account sym 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"must not be a symlink"* ]] \
    || fail "trailing-slash symlinked codex home was not rejected: rc=$rc out=$out"
  rm -f "$host"
  # 6. Non-credential entry in existing target dir rejected.
  mkdir -p -m 700 "$LG_HOME/.codex-dirty" && touch "$LG_HOME/.codex-dirty/config.toml"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login codex --account dirty 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"non-credential entry 'config.toml'"* ]] \
    || fail "dirty codex home was not rejected: rc=$rc out=$out"
  # 7. Protected home inside HOSTDIR rejected.
  jq -n --arg h "$LG_XDG/conveyor/cx" '{codexAccounts: [{name: "inside", home: $h}]}' > "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login codex --account inside 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *"must not be inside"* ]] \
    || fail "protected codex home inside HOSTDIR was not rejected: rc=$rc out=$out"
}
