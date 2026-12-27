# SPDX-License-Identifier: Apache-2.0
"""Waiter and Codex relay wake delivery and pin refresh."""
import json
import os
import select
import shutil
import socket
import subprocess
import unittest
from pathlib import Path

from pylib.foreman import common, delivery
from pylib.tests.foreman.interactive_fixture import Interactive, limit


class DeliveryRelay(Interactive):
    def setUp(self):
        super().setUp()
        self.pending = Path(common.PENDING)

    def pane(self):
        hooks = Path(common.FHERE).parents[1] / "hooks"
        sock = self.t + "/tmux.sock"
        with socket.socket(socket.AF_UNIX) as server:
            # A card's absolute TMPDIR can exceed the Unix socket address limit.
            cwd = os.getcwd()
            try:
                os.chdir(self.t)
                server.bind("tmux.sock")
            finally:
                os.chdir(cwd)
        os.environ.update(TMUX=sock + ",1,0", TMUX_PANE="%1", CONVEYOR_TERM_SOCKET=sock,
                          CONVEYOR_TERM_TMUX_BIN=str(hooks / "term-state-tmux.helpers.sh"),
                          TERM_STATE_TEST_OPTS=self.t, TERM_STATE_TEST_LOG=self.t + "/tmux.log")
        return hooks

    def test_waiter_restores_working_after_stop(self):
        """A Claude wake without UserPromptSubmit used to leave the pane idle until a tool ran."""
        self.interactive_engine()
        hooks = self.pane()
        payload = json.dumps({"session_id": "ses_one", "stop_hook_active": False})
        state = Path(self.t, "@conveyor_agent_state")
        subprocess.run(["bash", hooks / "term-state.sh", "claude", "Stop"], input=payload, text=True, check=True)
        self.assertEqual(state.read_text().strip(), "idle")
        self.assertTrue(common.pending_put("wake up\n"))
        Path(common.MARK).write_text("ses_one\n")
        wake = subprocess.run(["bash", Path(common.FHERE, "waiter.sh")], input=payload,
                              text=True, capture_output=True, timeout=limit(10), check=False)
        self.assertEqual((wake.returncode, wake.stdout, wake.stderr), (2, "", "wake up\n"))
        self.assertEqual(state.read_text().strip(), "working")

    def relay(self, fail=False):
        self.interactive_engine()
        self.assertTrue(common.pending_put("wake up\n"))
        Path(common.MARK).write_text("ses_one\n")
        name = "codex-relay"
        relay = Path(common.FD, name + ".pid")
        relay.write_text(f"{os.getpid()} ses_one {os.getpid()}\n")
        bridge = self.pane() / "codex-hook.sh"
        payload = json.dumps({"session_id": "ses_one", "cwd": common.CONVEYOR_MAIN, "session_pid": os.getpid(),
                              "stop_hook_active": False})
        cli = Path(self.t, "codex")
        cli.write_text("""#!/bin/bash
printf '%s\\n' "$@" >> "$HOME/calls"
exit "$RESULT"
""")
        cli.chmod(0o755)
        # Both hooks and the relay discard timed-out pane writes before the outer wait can see them.
        real_timeout = shutil.which("timeout")
        assert real_timeout is not None, "relay test requires timeout"
        timer = Path(self.t, "timeout")
        timer.write_text("""#!/bin/bash
if [[ $5 == */term-state.sh ]]; then
  set -- "$1" "$2" "$PANE_LIMIT" "${@:4}"
fi
exec "$REAL_TIMEOUT" "$@"
""")
        timer.chmod(0o755)
        # A virtual retry clock signals the restart boundary after delivery or requeue.
        clock = Path(self.t, "sleep")
        clock.write_text("""#!/bin/bash
if read -r relay _ < "$HOME/fd/$RELAY.pid" && [ "$PPID" = "$relay" ]; then
  echo "$1" >> "$HOME/delays"
  if [ "$1" = 2 ]; then
    if [ "$RESULT" = 1 ]; then
      # Cross one restart with a live chat, then hold the relay through the prompt.
      [ -e "$HOME/restarted" ] || { touch "$HOME/restarted"; exit 0; }
      echo done > "$HOME/done"
      read -r -t "$RESUME_LIMIT" _ <> "$HOME/resume"
      : > "$HOME/fd/session"
    else
      : > "$HOME/fd/session"
      echo done > "$HOME/done"
    fi
  fi
else
  exec /bin/sleep "$@"
fi
""")
        clock.chmod(0o755)
        os.environ.pop("CONVEYOR_CODEX_CMD", None)
        os.environ.update(RELAY=name, RESULT=str(int(fail)),
                          REAL_TIMEOUT=real_timeout, PANE_LIMIT=str(limit(2)), RESUME_LIMIT=str(limit(15)),
                          PATH=self.t + os.pathsep + os.environ["PATH"])
        done = Path(self.t, "done")
        os.mkfifo(done)
        if fail:
            resume = Path(self.t, "resume")
            os.mkfifo(resume)
            writer = os.open(resume, os.O_RDWR | os.O_NONBLOCK)
            self.addCleanup(os.close, writer)
            self.addCleanup(os.write, writer, b"done\n")
        fd = os.open(done, os.O_RDWR | os.O_NONBLOCK)
        self.addCleanup(os.close, fd)
        # Only a separate hook proves the relay releases the chat's pipes and survives repeated checks.
        for _ in range(2):
            out = subprocess.check_output(["bash", bridge, "PostToolUse"],
                                          input=payload, text=True, timeout=limit(10))
            self.assertEqual(out, "{}\n")
        self.assertTrue(select.select([fd], [], [], limit(15))[0])
        # Two PostToolUse hooks, then one working write only if queue accepted the wake.
        writes = Path(self.t, "tmux.log").read_text().splitlines()
        self.assertEqual(writes.count("ARG:working"), 2 if fail else 3)
        # A takeover before restart must not replay a delivered wake or duplicate a requeue.
        delivery.transfer()
        self.assertEqual(len(list(self.pending.glob("*.wake"))), 1 if fail else 0)
        pid, sid, parent = relay.read_text().split()
        self.assertNotEqual(pid, parent)
        self.assertEqual((sid, parent), ("ses_one", str(os.getpid())))
        self.assertEqual(Path(self.t, "delays").read_text().split(), ["5", "5", "2", "2"] if fail else ["2"])
        if fail:
            wake, = self.pending.glob(name + "-*.wake")
            self.assertEqual(wake.read_text(), "wake up\n")
            out = subprocess.check_output(["bash", bridge, "Stop"],
                                          input=payload, text=True, timeout=limit(10))
            self.assertEqual(out.count("wake up"), 1)
            self.assertFalse(wake.exists())
        return Path(self.t, "calls").read_text().splitlines()

    def test_relay_refreshes_waiter(self):
        """A stale relay restarted old watchers after every wake, losing the new reported keys."""
        versions = Path(self.t, "conveyor/versions")
        old, new = (versions / (letter * 40) for letter in "ab")
        hooks = old / "hooks"
        hooks.mkdir(parents=True)
        source = Path(common.FHERE)
        (hooks / "relay.sh").symlink_to(source.parents[1] / "hooks/relay.sh")
        for install in (old, new):
            folder = install / "conveyor/foreman"
            folder.mkdir(parents=True)
            (folder / "waiter.sh").write_text(f'echo {install.name} >> "$HOME/calls"\necho wake >&2\nexit 2\n')
        for name in ("lib.sh", "marks.sh"):
            (old / "conveyor/foreman" / name).symlink_to(source / name)
        (old / "conveyor/lib").symlink_to(source.parent / "lib")
        pack = Path(common.CONVEYOR_MAIN, ".conveyor/project.json")
        pack.parent.mkdir()
        pack.write_text(json.dumps({"plugin": {"commit": old.name}}))
        Path(common.FD).mkdir()
        Path(common.MARK).write_text("ses_one\n")
        # Change the pin between real relay iterations, then point it at a missing install.
        script = """
send_wake() { :; }
sleep() {
  case $((++turn)) in
    1) pin=$NEW ;;
    2) pin=$MISSING ;;
    *) exit 0 ;;
  esac
  printf '{"plugin":{"commit":"%s"}}' "$pin" > "$CONVEYOR_MAIN/.conveyor/project.json"
}
. "$0"
"""
        subprocess.run(["bash", "-c", script, hooks / "relay.sh", "ses_one"], check=True, timeout=limit(10),
                       env=dict(os.environ, HOME=self.t, CONVEYOR_MAIN=common.CONVEYOR_MAIN,
                                CONVEYOR_FOREMAN_DIR=common.FD, CONVEYOR_FOREMAN_SESSION_PID=str(os.getpid()),
                                NEW=new.name, MISSING="c" * 40))
        self.assertEqual(Path(self.t, "calls").read_text().splitlines(), [old.name, new.name, new.name])

    def test_codex_queue(self):
        """Repeated hooks must resume the idle thread once without waiting for a prompt."""
        self.assertEqual(self.relay(),
                         ["queue", "--thread", "ses_one", "--message", "wake up", "--resume"])

    def test_codex_requeue(self):
        """Three failed sends must leave one wake for the hook and pause further sends."""
        self.assertEqual(self.relay(fail=True),
                         ["queue", "--thread", "ses_one", "--message", "wake up", "--resume"] * 3)


if __name__ == "__main__":
    unittest.main()
