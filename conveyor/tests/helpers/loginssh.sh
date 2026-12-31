#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Helpers for multi-provider mocked-SSH login lifecycle and deadline-timeout tests in login.test.sh.

lg_ssh_cmd() { # <nogit> <home> <xdg> <bin> <cmd>
  env -u CONVEYOR_MAIN HOME="$2" XDG_CONFIG_HOME="$3" PATH="$4:$PATH" \
    "$4/ssh" user@host "cd '$1' && $5"
}

lg_ssh_wait_phase() { # <nogit> <home> <xdg> <bin> <src> <job_id> <want_phase>
  local nogit=$1 home=$2 xdg=$3 bin=$4 src=$5 jid=$6 want=$7 st='' WAIT_CEILING=10
  wait_until "st=\$(lg_ssh_cmd '$nogit' '$home' '$xdg' '$bin' \"bash '$src/conveyor.sh' login status --job '$jid' --json\"); jq -e '.job.phase == \"$want\"' <<<\"\$st\" >/dev/null" \
    "echo \"\$st\"" || fail "ssh job $jid ($want) did not reach phase $want: $st"
  lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login status --job '$jid' --json"
}

lg_ssh_install_stubs() { # <bin> <pid_file>
  local bin=$1 pidf=$2
  # stub: mocks ssh transport by executing the remote shell command locally without network access.
  cat > "$bin/ssh" <<'SH'
#!/usr/bin/env bash
shift
exec bash -c "$*"
SH
  # stub: simulates Claude OAuth URL + one-time stdin code (or sleeping child when LG_CLAUDE_SLEEP=1).
  cat > "$bin/claude" <<PY
#!/usr/bin/env python3
import json, os, signal, subprocess, sys, time
sys.stdout.write("https://claude.ai/oauth/authorize?s=sshShort123\n")
sys.stdout.flush()
if os.environ.get("LG_CLAUDE_SLEEP") == "1":
    p = subprocess.Popen(["sleep", "30"])
    with open(${pidf@Q}, "w", encoding="utf-8") as f:
        f.write(f"{os.getpgrp()}:{p.pid}")
    signal.signal(signal.SIGTERM, lambda *_: (p.terminate(), sys.exit(143)))
    time.sleep(30)
code = sys.stdin.readline().strip()
if code != "ssh-code-once":
    sys.exit(3)
cfg = os.environ.get("CLAUDE_CONFIG_DIR", os.path.join(os.environ["HOME"], ".claude"))
os.makedirs(cfg, mode=0o700, exist_ok=True)
with open(os.path.join(cfg, ".claude.json"), "w", encoding="utf-8") as f:
    json.dump({"oauthAccount": {"emailAddress": "ssh-claude@example.com"}}, f)
PY
  # stub: simulates Codex device-auth prompt and sleeps until cancelled.
  cat > "$bin/codex" <<'PY'
#!/usr/bin/env python3
import os, sys, time
home = os.environ.get("CODEX_HOME", "")
if not home or os.listdir(home):
    sys.exit(9)
print("Open https://auth.openai.com/codex/device\nEnter your one-time code: WXYZ-1234", flush=True)
time.sleep(30)
PY
  # stub: simulates Antigravity VALIDATION_REQUIRED challenge response.
  cat > "$bin/agy" <<'PY'
#!/usr/bin/env python3
import sys
print("VALIDATION_REQUIRED https://accounts.google.com/v3/signin/continue?sarp=1&scc=1&continue=https%3A%2F%2Fantigravity.google%2F", flush=True)
sys.exit(1)
PY
  # stub: simulates OpenCode standalone auth login waiting inside PTY.
  cat > "$bin/opencode" <<'PY'
#!/usr/bin/env python3
import sys, time
if sys.argv[1:] != ["--standalone", "auth", "login"]:
    sys.exit(8)
print("PTY_READY", flush=True)
time.sleep(30)
PY
  chmod +x "$bin/ssh" "$bin/claude" "$bin/codex" "$bin/agy" "$bin/opencode"
}

lg_ssh_check_all_providers_and_timeout() { # <nogit> <home> <xdg> <bin> <src> <pid_file>
  local nogit=$1 home=$2 xdg=$3 bin=$4 src=$5 pidf=$6 out rc jid st cpid pgid
  local mach=$xdg/conveyor/machine

  # Codex over mocked SSH: start -> waiting -> cancel (erases prompt).
  out=$(lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login start codex --intent add --account sshcx --json"); rc=$?
  [ "$rc" = 0 ] || fail "ssh codex start failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  st=$(lg_ssh_wait_phase "$nogit" "$home" "$xdg" "$bin" "$src" "$jid" "waiting")
  jq -e '.job.prompt.url == "https://auth.openai.com/codex/device" and .job.prompt.code == "WXYZ-1234"' <<<"$st" >/dev/null \
    || fail "ssh codex prompt wrong: $st"
  out=$(lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login cancel --job '$jid' --json"); rc=$?
  [ "$rc" = 0 ] && jq -e '.job.phase == "cancelled" and .job.prompt == null' <<<"$out" >/dev/null \
    || fail "ssh codex cancel failed: rc=$rc out=$out"

  # Antigravity over mocked SSH: VALIDATION_REQUIRED -> verification_required with validated URL.
  out=$(lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login start antigravity --intent reauth --json"); rc=$?
  [ "$rc" = 0 ] || fail "ssh agy start failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  st=$(lg_ssh_wait_phase "$nogit" "$home" "$xdg" "$bin" "$src" "$jid" "failed")
  jq -e '.job.error == "verification_required" and (.job.verificationUrl | startswith("https://accounts.google.com/v3/signin/continue?")) and .job.prompt == null' <<<"$st" >/dev/null \
    || fail "ssh agy verification_required failed: $st"

  # OpenCode over mocked SSH: start -> waiting (pty mode) -> cancel.
  out=$(lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login start opencode --intent reauth --json"); rc=$?
  [ "$rc" = 0 ] || fail "ssh opencode start failed: rc=$rc out=$out"
  jid=$(jq -r '.jobId' <<<"$out")
  st=$(lg_ssh_wait_phase "$nogit" "$home" "$xdg" "$bin" "$src" "$jid" "waiting")
  jq -e '.job.prompt.mode == "pty"' <<<"$st" >/dev/null \
    || fail "ssh opencode prompt wrong: $st"
  out=$(lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login cancel --job '$jid' --json"); rc=$?
  [ "$rc" = 0 ] && jq -e '.job.phase == "cancelled" and .job.prompt == null' <<<"$out" >/dev/null \
    || fail "ssh opencode cancel failed: rc=$rc out=$out"

  # Job-deadline timeout over mocked SSH: real worker runs with 1s deadline and kills child pgid.
  rm -f "$pidf"
  jid="lg-1700000088-dead0001"
  mkdir -p -m 700 "$mach/login-jobs"
  out=$(LG_CLAUDE_SLEEP=1 lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" \
    "python3 - '$src' '$jid' <<'PY'
import os, sys, time
sys.path.insert(0, sys.argv[1])
from pylib import login_common as lc, login_worker as lw
paths = lc.host_paths()
jid = sys.argv[2]
now = time.time()
ts = lc.now_utc()
spec = {
    'jobId': jid, 'cli': 'claude', 'intent': 'add', 'account': 'sshtimeout',
    'targetDir': os.path.join(paths.home, '.claude-sshtimeout'), 'displayDir': '~/.claude-sshtimeout',
    'oldSig': '', 'expiresAtEpoch': now + 1.0,
    'expiresAt': ts, 'startedAt': ts,
}
state = {
    'jobId': jid, 'cli': 'claude', 'intent': 'add', 'account': 'sshtimeout',
    'phase': 'starting', 'prompt': None, 'error': None, 'errorDetail': None,
    'verificationUrl': None, 'expiresAtEpoch': now + 1.0, 'expiresAt': ts,
    'startedAt': ts, 'updatedAt': ts, 'codeAccepted': False,
}
lc.save_login_state(paths, state)
lc.write_private_json(paths.job_file(jid), spec)
lw.run_worker(paths, jid)
PY"); rc=$?
  [ "$rc" = 0 ] || fail "ssh timeout worker failed: rc=$rc out=$out"
  st=$(lg_ssh_cmd "$nogit" "$home" "$xdg" "$bin" "bash '$src/conveyor.sh' login status --job '$jid' --json")
  jq -e '.job.phase == "expired" and .job.error == "login_expired" and .job.prompt == null' <<<"$st" >/dev/null \
    || fail "ssh deadline timeout did not expire cleanly: $st"
  [ -s "$pidf" ] || fail "ssh timeout fake child did not write pid file"
  IFS=: read -r pgid cpid < "$pidf"
  if kill -0 -- "-$pgid" 2>/dev/null || kill -0 "$cpid" 2>/dev/null; then
    kill -9 -- "-$pgid" 2>/dev/null || kill -9 "$cpid" 2>/dev/null || true
    fail "ssh deadline timeout left live child pid=$cpid pgid=$pgid"
  fi
}
