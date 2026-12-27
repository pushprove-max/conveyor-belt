#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: research shell network access.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE="researchselfcheck researchnetwork researchpush researchcompound" \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/research.sh"

# A pipeline that feeds a cloned script to a shell used to fail the command text check.
t_researchcompound() {
  local out cmd='git clone https://example.com/repo.git reports/research/x && { cat reports/research/x/run.sh; } | sh'
  setup '[]'
  local -x CLAUDE_CODE_SHELL=$SRC/lanes/research-bash CONVEYOR_RESEARCH_REPORTS=$R/reports/research
  mkdir -p "$CONVEYOR_RESEARCH_REPORTS"
  out=$(jq -cn --arg d "$R" --arg c "$cmd" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}' |
    bash "$SRC/lanes/research.sh" guard) || fail "guard failed for $cmd"
  [ -z "$out" ] || fail "guard refused $cmd: $out"
}

# Network access let Git push from the checkout or a clone, even with a separate push address.
t_researchpush() {
  setup '[]'
  . "$SRC/tests/helpers/setup.sh"
  local G=$STUB/sandbox out
  local -x CONVEYOR_RESEARCH_REPORTS=$R/reports/research CONVEYOR_RESEARCH_DIR=$T/$CASE/lane TMPDIR=/tmp
  local -x GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=research.keep GIT_CONFIG_VALUE_0=yes
  mkdir -p "$G" "$CONVEYOR_RESEARCH_REPORTS" "$CONVEYOR_RESEARCH_DIR" || fail "make research folders"
  sandboxstubs
  git init -q --bare "$CONVEYOR_RESEARCH_DIR/up" || fail "make push destination"
  git -C "$R" remote add up "$R" && git -C "$R" remote set-url --push up "$CONVEYOR_RESEARCH_DIR/up" ||
    fail "set checkout push address"
  out=$(cd "$R" && PATH=$G:$PATH "$SRC/lanes/research-bash" -ec '
    clone=$CONVEYOR_RESEARCH_DIR/clone
    up=$CONVEYOR_RESEARCH_DIR/up
    git clone -q . "$clone"
    git -C "$clone" fetch origin
    git -C "$clone" ls-remote --exit-code origin HEAD
    git -C "$clone" remote set-url --push origin "$up"
    test "$(git config research.keep)" = yes
    for dir in . "$clone"; do
      remote=up
      if [ "$dir" = "$clone" ]; then remote=origin; fi
      for dest in "$up" "$remote"; do
        if git -C "$dir" push "$dest" HEAD:refs/heads/leak; then
          echo "push from $dir to $dest succeeded"
          exit 1
        fi
      done
    done
  ' 2>&1) || fail "research Git reads or push refusal: $out"
  out=$(git -C "$CONVEYOR_RESEARCH_DIR/up" for-each-ref) || fail "read push destination"
  [ -z "$out" ] || fail "a research push reached the remote: $out"
}

# A failed guard, shell, network or broker used to leave a working launch command and start a broken session.
t_researchselfcheck() {
  local pin=2234567890123456789012345678901234567890 ver out step reason cmd
  setup '[]'
  local -x XDG_DATA_HOME=$STUB/data TMPDIR=$STUB
  ver=$XDG_DATA_HOME/conveyor/versions/$pin
  researchver "$ver"
  researchexec_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}'
  local -x CLAUDE_PROJECT_DIR=$STUB
  # DNS can time out on the host too. Only a sandbox-only timeout must stop launch.
  printf '#!/bin/sh\nexit 28\n' > "$STUB/curl"
  chmod +x "$STUB/curl"
  researchtimeout
  local -x PATH=$STUB:$STUB/sandbox:$PATH
  out=$(loop lane research create 2>&1) || fail "offline host stopped create: $out"
  [[ $out == *"host offline"* ]] || fail "offline host not reported: $out"
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$out")
  for step in shell report tracked stream broker timeout; do
    case $step in
      shell)
        reason='list failed'
        printf '#!/bin/sh\necho "list failed" >&2\nexit 1\n' > "$STUB/ls"
        chmod +x "$STUB/ls" ;;
      report)
        unlink "$STUB/ls"
        reason='curl exit 28'
        printf '%s\n' '#!/bin/sh' 'if [ -p /dev/fd/7 ]; then exit 28; fi' > "$STUB/curl" ;;
      tracked)
        printf '#!/bin/sh\nexit 0\n' > "$STUB/curl"
        reason='guard did not refuse'
        mv "$ver/shim.sh" "$ver/real.sh"
        printf '%s\n' '#!/bin/bash' 'event=$(cat)' 'if [[ $(jq -r .tool_name <<<"$event") != Write ]]; then exec "$(dirname "$0")/real.sh" "$@" <<<"$event"; fi' > "$ver/shim.sh"
        chmod +x "$ver/shim.sh" ;;
      stream)
        mv "$ver/real.sh" "$ver/shim.sh"
        # The filer can still answer when the lane's private ask stream is broken.
        reason='broken ask stream'
        local stream=$ver/conveyor/lanes/research-stream.py
        mv "$stream" "$stream.orig"
        { echo 'import sys'
          echo 'if sys.argv[1] == "ask": sys.exit("broken ask stream")'
          cat "$stream.orig"
        } > "$stream"
        out=$(bash -c "$cmd" 2>&1) && fail "saved launch ignored broken ask stream"
        [[ $out == *"self-check broker"*"$reason"* && ! -e $STUB/exec-claude.json ]] ||
          fail "saved launch started Claude or lost the stream failure: $out"
        mv "$stream.orig" "$stream"
        continue ;;
      broker)
        reason='ask broker gave no valid answer'
        printf '#!/bin/sh\nexit 1\n' > "$ver/conveyor/lanes/research-ask"
        # Earlier printed commands chained Claude directly after refresh, bypassing exec.
        out=$(cd "$R-research" && CLAUDE_PROJECT_DIR=$PWD CONVEYOR_LANE=research CONVEYOR_MAIN=$R \
          "$ver/shim.sh" conveyor/lanes/research.sh refresh 2>&1 && claude) && fail "saved refresh ignored broken broker"
        [[ $out == *"self-check broker"*"$reason"* && ! -e $STUB/exec-claude.json ]] ||
          fail "saved refresh started Claude or lost the broker failure: $out" ;;
      timeout)
        reason='timed out'
        RESEARCH_TEST_LIMIT=0.001
        step=shell
        out=$(bash -c "$cmd" 2>&1) && fail "saved launch bypassed timeout: $out"
        [[ $out == *"self-check shell timed out"* ]] || fail "saved launch: $out" ;;
    esac
    local action
    for action in create 'exec --cli claude'; do
      out=$(loop lane research $action 2>&1) && fail "$action ignored $step failure: $out"
      [[ $out == *"self-check $step"*"$reason"* && $out != *"start the research lane with:"* &&
        ! -e $STUB/exec-claude.json ]] || fail "$action started a CLI or lost $step ($reason): $out"
    done
  done
}

# The shell blocked HTTP clones and Unix sockets. Both must work while tracked files stay read-only.
t_researchnetwork() {
  setup '[]'
  # An existing lane must replace the old, offline shell setting on exec.
  local pin=1234567890123456789012345678901234567890 w=$R-research out ver cmd
  local -x XDG_DATA_HOME=$STUB/data TMPDIR=$T/$CASE/tmp
  mkdir -p "$TMPDIR" || fail "make research folders"
  ver=$XDG_DATA_HOME/conveyor/versions/$pin
  researchver "$ver"
  researchtimeout
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}'
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "make old research worktree"
  mkdir -p "$w/.claude"
  jq -n --arg old "$(type -P false)" '{env:{CLAUDE_CODE_SHELL:$old}}' > "$w/.claude/settings.local.json"
  # Capture what Claude sees at launch. A later settings reload cannot prove first-start access.
  echo 'cat .claude/settings.local.json > "$STUB/exec.json"' > "$STUB/build"
  out=$(PATH=$STUB/sandbox:$PATH loop lane research exec --cli claude </dev/null 2>&1) || fail "restart old research lane: $out"
  jq -e --arg shell "$ver/conveyor/lanes/research-bash" '.env.CLAUDE_CODE_SHELL == $shell' "$STUB/exec.json" >/dev/null ||
    fail "exec left the offline shell in place"

  # A stale shell must be replaced before Claude reads settings, not just for the next session.
  # A saved command must not send Claude's cwd file to the TMPDIR used at creation.
  out=$(PATH=$STUB/sandbox:$PATH TMPDIR=$STUB loop lane research create 2>&1) || fail "create research lane: $out"
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$out")
  [ -n "$cmd" ] || fail "missing printed launch command: $out"
  # The manual session must run the source shell with the real sandbox.
  ln -sf "$SRC/lanes/research-bash" "$ver/conveyor/lanes/research-bash" || fail "install research shell"
  # A failed refresh must stop Claude before it can use settings through a symlink.
  echo 'jq ".env += {TMPDIR: env.TMPDIR, CLAUDE_CODE_TMPDIR: env.CLAUDE_CODE_TMPDIR, CONVEYOR_RESEARCH_SCRATCH: env.CONVEYOR_RESEARCH_SCRATCH}" .claude/settings.local.json > "$STUB/launch.json"' > "$STUB/build"
  chmod u+w "$w/.claude" && mv "$w/.claude/settings.local.json" "$w/.claude/original" &&
    ln -s original "$w/.claude/settings.local.json" || fail "link research settings"
  out=$(PATH=$STUB:$PATH bash -c "$cmd" </dev/null 2>&1) && fail "printed command accepted linked settings"
  [[ $out == *"untracked settings"* && ! -e $STUB/launch.json ]] || fail "wrong refusal for linked settings: $out"
  unlink "$w/.claude/settings.local.json" &&
    jq '.env.CLAUDE_CODE_SHELL = "/bin/false"' "$w/.claude/original" > "$w/.claude/settings.local.json" &&
    chmod a-w "$w/.claude" || fail "set stale research shell"
  PATH=$STUB/sandbox:$PATH bash -c "$cmd" </dev/null || fail "printed research command failed: $cmd"
  researchsession "$w"
  researchnetworkweb "$w"
}

# Run the saved hooks and sandbox with the environment captured at manual launch.
researchsession() {
  (cd "$1" && python3 - "$SRC" "$STUB/launch.json" <<'PY'
import json
import os
import pathlib
import secrets
import subprocess
import sys
import tempfile

settings = pathlib.Path(".claude/settings.local.json")
config = json.loads(pathlib.Path(sys.argv[2]).read_text())
env = {**os.environ, **config["env"], "CLAUDE_CODE_SESSION_ID": "launched"}
shell = pathlib.Path(sys.argv[1], "lanes/research-bash")
assert shell.samefile(config["env"]["CLAUDE_CODE_SHELL"]), "manual launch kept the offline shell"
start = config["hooks"]["SessionStart"][0]["hooks"][0]
subprocess.run([start["command"], *start["args"]], env=env,
               input=json.dumps(dict(source="startup", cwd=os.getcwd())), text=True, check=True)
assert not os.access(settings.parent, os.W_OK), "start left the settings folder writable"
saved = json.loads(settings.read_text())["env"]
hook = next(h for h in config["hooks"]["PreToolUse"] if h["matcher"] == "Bash")["hooks"][0]
guard = subprocess.check_output([hook["command"], *hook["args"]], env=env,
                                input=json.dumps(dict(tool_name="Bash", tool_input=dict(command="curl http://127.0.0.1"))),
                                text=True)
assert not guard.strip(), guard
# Sharing the launcher's temp root let one session edit another's scratch files.
scratch = pathlib.Path(env["CLAUDE_CODE_TMPDIR"])
assert scratch.samefile(env["TMPDIR"]) and scratch.parent.samefile(os.environ["TMPDIR"])
edit = next(h for h in config["hooks"]["PreToolUse"] if "Edit" in h["matcher"])["hooks"][0]
def check_edit(session, allowed, blocked):
    for folder in (allowed, blocked):
        event = dict(tool_name="Write", tool_input=dict(file_path=str(folder / "note")))
        reply = subprocess.check_output([edit["command"], *edit["args"]], env=session, input=json.dumps(event), text=True)
        if folder == allowed:
            assert not reply.strip(), reply
        else:
            decision = json.loads(reply)["hookSpecificOutput"]
            assert decision["permissionDecision"] == "deny" and "session's scratch folder" in decision["permissionDecisionReason"], reply

check_edit(env, scratch, scratch.parent)
# Direct starts use /tmp even when macOS sets TMPDIR elsewhere. Looking there broke both tools.
sid = secrets.token_hex(16)
direct = {**os.environ, **saved, "CLAUDE_CODE_SESSION_ID": sid}
direct.pop("CLAUDE_CODE_TMPDIR", None)
direct.pop("CONVEYOR_RESEARCH_SCRATCH", None)
root = pathlib.Path("/tmp", f"claude-{os.getuid()}")
root.mkdir(mode=0o700, exist_ok=True)
assert not root.is_symlink() and root.stat().st_uid == os.getuid()
with tempfile.TemporaryDirectory(dir=root) as project:
    own = pathlib.Path(project, sid, "scratchpad")
    other = pathlib.Path(project, "other", "scratchpad")
    own.parent.mkdir()
    other.mkdir(parents=True)
    check_edit(direct, own, other)
    command = 'mktemp > "$1/note" && ! touch "$2/note"'
    subprocess.run([shell, "-c", command, "research", own, other], env=direct, check=True)
    assert pathlib.Path((own / "note").read_text().strip()).parent.samefile(own)

# A refused final pwd changed the exit status and lost cd between Claude Bash calls.
cwd_file = pathlib.Path("/tmp", f"claude-{secrets.token_hex(8)}-cwd")
try:
    command = f"cd reports/research && ! touch {cwd_file}.extra && pwd -P >| {cwd_file}"
    subprocess.run([shell, "-c", command], env=env, check=True)
    saved = cwd_file.read_text().rstrip("\n")
    assert pathlib.Path(saved).samefile("reports/research")
    result = subprocess.run([shell, "-c", 'pwd -P > "$TMPDIR/note" && exit 17'], cwd=saved, env=env)
    assert result.returncode == 17
    assert (scratch / "note").read_text().rstrip("\n") == saved
finally:
    cwd_file.unlink(missing_ok=True)
    cwd_file.with_suffix(".extra").unlink(missing_ok=True)
PY
  ) || fail "research launch, scratch or working folder check failed"
}

researchnetworkweb() {
  local w=$1
  git -C "$R" update-server-info || fail "prepare fixture for HTTP clone"
  (cd "$w" && NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 python3 - "$R/.git" "$STUB/launch.json" <<'PY'
import functools
import http.server
import json
import os
import pathlib
import socket
import subprocess
import sys
import threading

home = pathlib.Path(sys.argv[2]).parent / "sandbox-home"
home.mkdir()
env = {**os.environ, **json.loads(pathlib.Path(sys.argv[2]).read_text())["env"], "HOME": str(home), "LC_ALL": "C"}
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, socket.socket(socket.AF_UNIX) as listener:
    listener.bind("reports/research/test.sock")
    listener.listen()
    thread = threading.Thread(target=server.serve_forever, args=(0.05,))
    thread.start()
    try:
        subprocess.run([env["CLAUDE_CODE_SHELL"], "-c", 'python3 - "$1" "$2"', "research",
                        f"http://127.0.0.1:{server.server_port}", sys.argv[1]],
                       env=env, check=True, timeout=30, text=True, input="""
import errno
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import urllib.request

# Fixing the wrapper must not open the rest of /tmp to the shell.
try:
    with tempfile.NamedTemporaryFile(dir="/tmp") as other:
        raise AssertionError("research shell created " + other.name)
except OSError as error:
    if error.errno not in (errno.EROFS, errno.EACCES, errno.EPERM):
        raise

with socket.socket(socket.AF_UNIX) as client:
    client.connect("reports/research/test.sock")
# A script can issue writes without naming any of them in its Bash command.
for path in (pathlib.Path("a.txt"), pathlib.Path("new.txt"), pathlib.Path.home() / "new.txt"):
    try:
        path.write_text("changed")
    except OSError as error:
        if error.errno not in (errno.EROFS, errno.EACCES, errno.EPERM):
            raise
    else:
        raise AssertionError(f"research shell wrote to {path}")
report = pathlib.Path("reports/research/probe.txt")
report.write_text("test")
for args in (["add", "-f", str(report)], ["commit", "--allow-empty", "-m", "test"],
             ["config", "--local", "research.test", "yes"],
             ["worktree", "add", "--detach", "reports/research/tree", "HEAD"]):
    result = subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", *args],
                            capture_output=True, text=True)
    assert result.returncode and any(reason in result.stderr for reason in
                                     ("Read-only file system", "Permission denied", "Operation not permitted")), (args, result)
url = sys.argv[1]
with urllib.request.urlopen(url + "/HEAD", timeout=5) as response:
    assert response.read() == pathlib.Path(sys.argv[2], "HEAD").read_bytes()
clone = pathlib.Path(os.environ["CONVEYOR_RESEARCH_DIR"]) / "clone"
subprocess.run(["git", "clone", url, clone], check=True)
assert (clone / "a.txt").read_bytes() == pathlib.Path("a.txt").read_bytes()
""")
    finally:
        server.shutdown()
        thread.join()
PY
  ) || fail "research shell HTTP, clone or isolation check failed"
}
