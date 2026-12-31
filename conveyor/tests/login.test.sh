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

# Bug caught: broker failed outside git, broke one-worker lock, leaked stderr URLs/prompt/codes,
# touched Codex auth.json on cancel, ignored Antigravity service env or VALIDATION_REQUIRED,
# or left OpenCode PTY children / OSC52 sequences behind.
t_loginbroker() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN host mach state out rc jid jid2
  lg_setup_iso
  host=$LG_XDG/conveyor/host.json
  mach=$LG_XDG/conveyor/machine
  state=$mach/login.json

  # 1. Claude fake CLI: prints decoy URL to stderr, shortened URL to stdout, reads pasted code once, writes .claude.json.
  # stub: simulates Claude OAuth stdout URL + one-time pasted code without network or real credentials.
  cat > "$LG_BIN/claude" <<'PY'
#!/usr/bin/env python3
import json, os, sys
sys.stderr.write("https://claude.ai/oauth/authorize?client_id=x&redirect_uri=http://localhost:9999/cb\n")
sys.stderr.flush()
sys.stdout.write("https://claude.ai/oauth/authorize?s=shortOpaque99\n")
sys.stdout.flush()
code = sys.stdin.readline().strip()
if code != "canary-one-time":
    sys.exit(3)
cfg = os.environ.get("CLAUDE_CONFIG_DIR", os.path.join(os.environ["HOME"], ".claude"))
os.makedirs(cfg, mode=0o700, exist_ok=True)
with open(os.path.join(cfg, ".claude.json"), "w", encoding="utf-8") as f:
    json.dump({"oauthAccount": {"emailAddress": "claude-new@example.com"}}, f)
PY
  chmod +x "$LG_BIN/claude"
  # 2. Codex fake CLI: verifies empty stage, prints device URL + code, sleeps until cancelled.
  # stub: verifies credential-empty CODEX_HOME staging and clean SIGTERM exit on cancel.
  cat > "$LG_BIN/codex" <<'PY'
#!/usr/bin/env python3
import os, sys, time
home = os.environ.get("CODEX_HOME", "")
if not home or os.listdir(home):
    sys.stderr.write("STAGE_NOT_EMPTY\n")
    sys.exit(9)
print("Open https://auth.openai.com/codex/device\nEnter your one-time code: WXYZ-1234", flush=True)
time.sleep(30)
PY
  chmod +x "$LG_BIN/codex"
  # 3. Antigravity fake CLI: checks service env and emits VALIDATION_REQUIRED with challenge URL.
  # stub: checks service unit env propagation and VALIDATION_REQUIRED challenge handling.
  cat > "$LG_BIN/agy" <<'PY'
#!/usr/bin/env python3
import os, sys
if os.environ.get("DBUS_SESSION_BUS_ADDRESS") != "unix:path=/run/user/777/bus":
    sys.stderr.write("WRONG_BUS\n")
    sys.exit(5)
print("VALIDATION_REQUIRED https://accounts.google.com/v3/signin/continue?sarp=1&scc=1&continue=https%3A%2F%2Fantigravity.google%2F", flush=True)
sys.exit(1)
PY
  chmod +x "$LG_BIN/agy"
  # 4. OpenCode fake CLI: emits OSC52 + marker and waits for interrupt/EOF.
  # stub: verifies fixed-command PTY helper strips OSC52 and kills process group on close.
  cat > "$LG_BIN/opencode" <<'PY'
#!/usr/bin/env python3
import sys, time
if sys.argv[1:] != ["--standalone", "auth", "login"]:
    sys.exit(8)
sys.stdout.write("\x1b]52;c;c2VjcmV0\x07PTY_READY\n")
sys.stdout.flush()
time.sleep(30)
PY
  chmod +x "$LG_BIN/opencode"

  # Claude start + single-worker lock + code + completion + registration (no accountOrder edit).
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login start claude --intent add --account work --json); rc=$?
  [ "$rc" = 0 ] || fail "login start claude failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  local st='' WAIT_CEILING=10
  wait_until "st=\$(cd '$LG_NOGIT' && env -u CONVEYOR_MAIN HOME='$LG_HOME' XDG_CONFIG_HOME='$LG_XDG' PATH='$LG_BIN:$PATH' bash '$SRC/conveyor.sh' login status --job '$jid' --json); jq -e '.job.phase == \"waiting\"' <<<\"\$st\" >/dev/null" \
    "echo \"\$st\"" || fail "claude did not reach waiting"
  st=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login status --job "$jid" --json)
  jq -e '.job.phase == "waiting" and .job.prompt.url == "https://claude.ai/oauth/authorize?s=shortOpaque99"' <<<"$st" >/dev/null \
    || fail "claude did not reach waiting with stdout URL: $st"
  # Second concurrent start must be refused (worker_busy).
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login start codex --intent add --account second --json); rc=$?
  [ "$rc" = 4 ] && jq -e '.error == "worker_busy"' <<<"$out" >/dev/null \
    || fail "concurrent start was not refused: rc=$rc out=$out"
  # Send valid pasted code once via stdin.
  printf 'canary-one-time\n' | (cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login code --job "$jid" --json) >/dev/null || fail "login code failed"
  wait_until "st=\$(cd '$LG_NOGIT' && env -u CONVEYOR_MAIN HOME='$LG_HOME' XDG_CONFIG_HOME='$LG_XDG' PATH='$LG_BIN:$PATH' bash '$SRC/conveyor.sh' login status --job '$jid' --json); jq -e '.job.phase == \"succeeded\"' <<<\"\$st\" >/dev/null" \
    "echo \"\$st\"" || fail "claude did not succeed"
  st=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login status --job "$jid" --json)
  jq -e '.job.phase == "succeeded" and .job.prompt == null' <<<"$st" >/dev/null \
    && ! grep -q 'canary-one-time' "$state" \
    && jq -e '.accounts == [{name: "work", configDir: "~/.claude-work"}]' "$host" >/dev/null \
    || fail "claude completion/erasure/registration failed: st=$st host=$(cat "$host" 2>/dev/null)"

  # Codex re-auth cancel leaves existing auth.json untouched.
  mkdir -p -m 700 "$LG_HOME/.codex-cx"
  printf '{"tokens":{"account_id":"orig-acct"}}\n' > "$LG_HOME/.codex-cx/auth.json"
  jq '. + {codexAccounts: [{name: "cx", home: "~/.codex-cx"}]}' "$host" > "$host.tmp" && mv "$host.tmp" "$host"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login start codex --intent reauth --account cx --json); rc=$?
  [ "$rc" = 0 ] || fail "login start codex failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  wait_until "st=\$(cd '$LG_NOGIT' && env -u CONVEYOR_MAIN HOME='$LG_HOME' XDG_CONFIG_HOME='$LG_XDG' PATH='$LG_BIN:$PATH' bash '$SRC/conveyor.sh' login status --job '$jid' --json); jq -e '.job.phase == \"waiting\"' <<<\"\$st\" >/dev/null" \
    "echo \"\$st\"" || fail "codex did not reach waiting"
  st=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login status --job "$jid" --json)
  jq -e '.job.prompt.url == "https://auth.openai.com/codex/device" and .job.prompt.code == "WXYZ-1234"' <<<"$st" >/dev/null \
    || fail "codex prompt wrong: $st"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login cancel --job "$jid" --json); rc=$?
  [ "$rc" = 0 ] && jq -e '.job.phase == "cancelled" and .job.prompt == null' <<<"$out" >/dev/null \
    && grep -q '"orig-acct"' "$LG_HOME/.codex-cx/auth.json" \
    || fail "codex cancel failed or altered auth.json: rc=$rc out=$out"

  # Antigravity uses loop service unit env and returns verification_required + validated URL.
  mkdir -p "$LG_XDG/systemd/user"
  printf '[Service]\nEnvironment="DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/777/bus"\n' > "$LG_XDG/systemd/user/conveyor-machine.service"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" DBUS_SESSION_BUS_ADDRESS="wrong" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login start antigravity --intent reauth --json); rc=$?
  [ "$rc" = 0 ] || fail "login start agy failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  wait_until "st=\$(cd '$LG_NOGIT' && env -u CONVEYOR_MAIN HOME='$LG_HOME' XDG_CONFIG_HOME='$LG_XDG' PATH='$LG_BIN:$PATH' bash '$SRC/conveyor.sh' login status --job '$jid' --json); jq -e '.job.phase == \"failed\"' <<<\"\$st\" >/dev/null" \
    "echo \"\$st\"" || fail "agy did not reach failed verification_required"
  st=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login status --job "$jid" --json)
  jq -e '.job.error == "verification_required" and (.job.verificationUrl | startswith("https://accounts.google.com/v3/signin/continue?")) and .job.prompt == null' <<<"$st" >/dev/null \
    || fail "agy verification_required failed: $st"

  # OpenCode fixed-command PTY helper strips OSC52 and cancels cleanly.
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login start opencode --intent reauth --json); rc=$?
  [ "$rc" = 0 ] || fail "login start opencode failed: rc=$rc out=$out"
  jid2=$(jq -r '.jobId' <<<"$out")
  local pty_out
  pty_out=$(python3 - "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN:$PATH" "$SRC/conveyor.sh" "$jid2" <<'PY'
import os, subprocess, sys, time
nogit, home, xdg, path, cs, jid = sys.argv[1:7]
env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=xdg, PATH=path)
env.pop("CONVEYOR_MAIN", None)
p = subprocess.Popen(["bash", cs, "login", "pty", "--job", jid], cwd=nogit, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
buf = b""
end = time.monotonic() + 8.0
while time.monotonic() < end and b"PTY_READY" not in buf:
    chunk = p.stdout.read1(4096) if hasattr(p.stdout, "read1") else p.stdout.read(64)
    if not chunk:
        break
    buf += chunk
p.stdin.close()
p.wait(timeout=8)
sys.stdout.buffer.write(buf)
PY
)
  [[ $pty_out == *PTY_READY* ]] && [[ $pty_out != *"c2VjcmV0"* ]] \
    || fail "opencode PTY helper failed or leaked OSC52: $pty_out"
}

# Bug caught: account list/remove failed outside git, exposed emails, allowed removing default or referenced accounts,
# or deleted credential directories on disk.
t_loginaccount() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN host proj out rc
  lg_setup_iso
  host=$LG_XDG/conveyor/host.json
  proj=$T/$CASE/proj
  mkdir -p "$proj/conveyor/state" "$LG_HOME/.claude-work"
  printf '{"oauthAccount":{"emailAddress":"secret-addr@example.com"}}\n' > "$LG_HOME/.claude-work/.claude.json"
  jq -n --arg p "$proj" '{records:[{repo:"demo",main:$p}],accounts:[{name:"work",configDir:"~/.claude-work"}],keep:1}' > "$host"
  jq -n '{accountOrder:{claude:["work"]}}' > "$proj/conveyor/state/control.json"
  # list omits emails
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" account list --json); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"secret-addr@example.com"* ]] && jq -e '.ok == true and (.accounts.claude | map(.name) == ["default","work"])' <<<"$out" >/dev/null \
    || fail "account list failed: rc=$rc out=$out"
  # remove default refused
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" account remove claude default --json); rc=$?
  [ "$rc" = 2 ] && jq -e '.error == "reserved_name"' <<<"$out" >/dev/null \
    || fail "account remove default was not refused: rc=$rc out=$out"
  # remove referenced account refused listing affected project
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" account remove claude work --json); rc=$?
  [ "$rc" = 1 ] && jq -e '.error == "account_in_use" and .affectedProjects == ["demo"]' <<<"$out" >/dev/null \
    || fail "account remove referenced account was not refused: rc=$rc out=$out"
  # clear reference, removal succeeds and preserves credential directory
  printf '{}\n' > "$proj/conveyor/state/control.json"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" account remove claude work --json); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .removed == true and .preservedCredentials == true' <<<"$out" >/dev/null \
    && [ -d "$LG_HOME/.claude-work" ] && jq -e '.accounts == [] and .keep == 1' "$host" >/dev/null \
    || fail "account remove failed or deleted creds: rc=$rc out=$out"
}

# Bug caught: mocked SSH login flows broke across providers, left jobs/children alive on cancel or deadline
# timeout, or failed to recover a dead worker with a live child pgid.
t_loginsshrecov() {
  local LG_NOGIT LG_HOME LG_XDG LG_BIN mach state out rc jid cpid pgid started pidf
  . "$SRC/tests/helpers/loginssh.sh"
  lg_setup_iso
  mach=$LG_XDG/conveyor/machine
  state=$mach/login.json
  pidf=$T/$CASE/ssh-child.pid
  lg_ssh_install_stubs "$LG_BIN" "$pidf"

  # Claude over mocked SSH: start -> waiting -> once-only code -> second code refused -> succeeded (prompt erased).
  out=$(lg_ssh_cmd "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN" "bash '$SRC/conveyor.sh' login start claude --intent add --account sshwork --json"); rc=$?
  [ "$rc" = 0 ] || fail "ssh login start failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  lg_ssh_wait_phase "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN" "$SRC" "$jid" "waiting" >/dev/null
  printf 'ssh-code-once\n' | lg_ssh_cmd "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN" "bash '$SRC/conveyor.sh' login code --job '$jid' --json" >/dev/null \
    || fail "ssh login code failed"
  out=$(printf 'ssh-code-once\n' | lg_ssh_cmd "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN" "bash '$SRC/conveyor.sh' login code --job '$jid' --json" 2>&1); rc=$?
  [ "$rc" != 0 ] && jq -e '.error == "code_already_used" or .error == "invalid_input"' <<<"$out" >/dev/null \
    || fail "ssh second code was not refused: rc=$rc out=$out"
  lg_ssh_wait_phase "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN" "$SRC" "$jid" "succeeded" >/dev/null

  # Codex, Antigravity, OpenCode, cancel, and job-deadline timeout over mocked SSH.
  lg_ssh_check_all_providers_and_timeout "$LG_NOGIT" "$LG_HOME" "$LG_XDG" "$LG_BIN" "$SRC" "$pidf"

  # Dead-worker recovery: simulate crashed worker holding no lock while child pgid is still alive.
  local info
  info=$(python3 - "$SRC/conveyor.sh" <<'PY'
import os, subprocess, sys
sys.path.insert(0, os.path.dirname(sys.argv[1]))
from pylib.login_common import proc_started
p = subprocess.Popen(["sleep", "30"], start_new_session=True)
print(f"{p.pid}:{proc_started(p.pid) or ''}")
PY
)
  cpid=${info%%:*}
  started=${info#*:}
  pgid=$cpid
  mkdir -p -m 700 "$mach/login-jobs"
  jq -n --arg jid "lg-1700000099-deadbeef" --argjson pgid "$pgid" --arg st "$started" \
    '{jobId:$jid,cli:"claude",intent:"add",account:"dead",phase:"waiting",prompt:{url:"https://claude.ai/oauth/authorize?s=drop"},pgid:$pgid,childStarted:$st,expiresAtEpoch:(now+600),startedAt:"2026-12-30T00:00:00Z",updatedAt:"2026-12-30T00:00:00Z"}' \
    > "$state"
  chmod 600 "$state"
  out=$(cd "$LG_NOGIT" && env -u CONVEYOR_MAIN HOME="$LG_HOME" XDG_CONFIG_HOME="$LG_XDG" PATH="$LG_BIN:$PATH" \
    bash "$SRC/conveyor.sh" login status --json); rc=$?
  [ "$rc" = 0 ] && jq -e '.job.phase == "failed" and .job.prompt == null' <<<"$out" >/dev/null \
    || fail "dead-worker recovery did not fail cleanly or erase prompt: rc=$rc out=$out"
  if kill -0 -- "-$pgid" 2>/dev/null || kill -0 "$cpid" 2>/dev/null; then
    kill -9 -- "-$pgid" 2>/dev/null || kill -9 "$cpid" 2>/dev/null || true
    fail "dead-worker recovery left live child pid=$cpid pgid=$pgid"
  fi
}

# Bug caught: control account-policy wrote partial updates on stale expected values or invalid pool entries.
t_acctpolicy() {
  local host out rc rec
  export XDG_CONFIG_HOME=$T/$CASE/config
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$(dirname "$host")"
  jq -n '{accounts:[{name:"work",configDir:"~/.claude-work"}],codexAccounts:[{name:"cx",home:"~/.codex-cx"}]}' > "$host"
  setup '[]'
  # Apply valid atomic batch.
  out=$(loop control account-policy \
    '{"expected":{"guard":null,"guard5h":null,"accountOrder":null,"reviewAccount":null},"set":{"accountOrder":{"claude":[null,"work"],"codex":[null,"cx"]},"reviewAccount":"work","guard":80,"guard5h":70}}' 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "account-policy valid batch failed: rc=$rc out=$out"
  rec=$(loop control)
  jq -e '.guard == 80 and .guard5h == 70 and .reviewAccount == "work" and .accountOrder.claude == [null,"work"] and .accountOrder.codex == [null,"cx"]' <<<"$rec" >/dev/null \
    || fail "account-policy did not save all fields: $rec"
  # Stale expected value refused with exit 3 and zero partial write.
  out=$(loop control account-policy \
    '{"expected":{"guard":50},"set":{"guard":90,"guard5h":60}}' 2>&1); rc=$?
  [ "$rc" = 3 ] || fail "stale account-policy expected exit 3, got rc=$rc out=$out"
  rec=$(loop control)
  jq -e '.guard == 80 and .guard5h == 70' <<<"$rec" >/dev/null \
    || fail "stale account-policy performed a partial write: $rec"
  # Invalid pool entry leaves guard untouched.
  out=$(loop control account-policy \
    '{"expected":{"guard":80},"set":{"guard":95,"accountOrder":{"claude":["missing"]}}}' 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "invalid account-policy expected exit 2, got rc=$rc out=$out"
  rec=$(loop control)
  jq -e '.guard == 80 and .reviewAccount == "work"' <<<"$rec" >/dev/null \
    || fail "invalid account-policy performed a partial write: $rec"
  # E11: float-formatted guard (80.0) in control.json matches integer expected guard (80) via jq same(), not _strict_eq.
  python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["guard"]=80.0; json.dump(d,open(p,"w"))' "$ST/control.json"
  out=$(loop control account-policy '{"expected":{"guard":80},"set":{"guard":85}}' 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "float guard account-policy rejected valid expected 80: rc=$rc out=$out"
  jq -e '.guard == 85' <<<"$(loop control)" >/dev/null || fail "float guard account-policy did not save 85"
}
