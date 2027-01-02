# SPDX-License-Identifier: Apache-2.0
"""Wake delivery across terminal turns and holder changes."""
# unit: conveyor/pylib/foreman/start.py
# unit: conveyor/lanes/research.sh
import contextlib
import fcntl
import io
import json
import os
import select
import shutil
import subprocess
import time
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import (
    common,
    common_claim,
    common_wake,
    context,
    delivery,
    history,
    native,
    note,
    picker,
    run,
    start,
    step,
    terminal,
    watch_idle,
    watch_limit,
)
from pylib.tests.foreman.interactive_fixture import Interactive, limit


class Delivery(Interactive):
    def setUp(self):
        super().setUp()
        self.pending = Path(common.PENDING)
        self.driver = mock.Mock(cli="codex")
        self.driver.events = json.loads
        self.reader = mock.Mock(return_value=None)

    def event(self, **request):
        return json.dumps([{"id": "one", "finished": True, "error": False, "text": json.dumps(request)}])

    def test_claim_without_stop(self):
        """A hookless claim left watchers down and the live session open to takeover."""
        os.environ.update(HOME=self.t, CLAUDE_CONFIG_DIR=self.t, CONVEYOR_MAIN=common.CONVEYOR_MAIN,
                          CONVEYOR_FOREMAN_DIR=common.FD, CLAUDE_PLUGIN_OPTION_boardAutoOpen="false")
        os.environ.pop("CONVEYOR_FOREMAN_SESSION_PID", None)
        # Only a separate claim process proves the waiter survives its exit with the caller's PID.
        out = subprocess.check_output(["bash", common.FHERE + "/foreman.sh", "claim", "s1"],
                                      cwd=common.CONVEYOR_MAIN, text=True, timeout=limit(20))
        path = Path(common.FD, "waiter.pid")
        pid, _, session, sid = path.read_text().splitlines()[0].split()
        self.addCleanup(common_claim._waiter_end, "", pid, sid)
        self.assertEqual(out.splitlines()[0], "This session is now the Foreman: its watchers start at the end of this turn.")
        self.assertEqual((session, sid), (str(os.getpid()), "s1"))
        self.assertIn("--held", common._out(["ps", "-ww", "-o", "args=", "-p", pid]))
        self.assertFalse(common_claim._free(common.FD + "/waiter.lock", 0))
        self.assertTrue(start.running(sid))
        self.assertFalse(start.running("other"))
        with mock.patch.object(common_claim, "waiter_matches", return_value=False):
            self.assertFalse(start.running(sid))
        with mock.patch.object(start, "_alive", return_value=False):
            self.assertFalse(start.running(sid))
        with mock.patch.object(common, "_out", return_value="Z"), mock.patch.object(common_claim, "waiter_matches", return_value=True):
            self.assertFalse(start.running(sid))

    def test_codex_outside(self):
        """A global hook must never claim a session in a checkout without a pack."""
        bridge = Path(common.FHERE).parents[1] / "hooks/codex-hook.sh"
        payload = json.dumps({"session_id": "s1", "cwd": common.CONVEYOR_MAIN})
        # Run the bridge directly so the launcher's pin check cannot mask a state write.
        out = subprocess.check_output(["bash", bridge, "SessionStart"], input=payload, text=True,
                                      env=dict(os.environ, CONVEYOR_FOREMAN_DIR=common.FD), timeout=limit(10))
        self.assertEqual(json.loads(out), {})
        self.assertFalse(Path(common.FD).exists())

    def test_opencode_outside(self):
        """The global plugin must stay silent and leave no state outside a Conveyor project."""
        bridge = Path(common.FHERE).parents[1] / "hooks/opencode-hook.sh"
        payload = json.dumps({"session_id": "ses_one", "cwd": common.CONVEYOR_MAIN})
        out = subprocess.check_output(["bash", bridge, "start"], input=payload, text=True,
                                      env=dict(os.environ, CONVEYOR_FOREMAN_DIR=common.FD), timeout=limit(10))
        self.assertEqual(out, "")
        self.assertFalse(Path(common.FD).exists())

    def test_interactive_opencode(self):
        """OpenCode's ses_ IDs lost the startup claim and the waiter died with the hook."""
        self.interactive_engine()
        launcher, error = common_claim.opencode_hook_launcher()
        self.assertFalse(error)

        # Only a separate launcher process checks the waiter's session PID after the hook exits.
        def hook(action, **fields):
            payload = dict(session_id="ses_one", cwd=common.CONVEYOR_MAIN, session_pid=os.getpid(), **fields)
            return subprocess.check_output([launcher, action], input=json.dumps(payload), cwd=self.t,
                                           text=True, timeout=limit(15))

        self.assertIn("This session is now the Foreman", hook("start"))
        self.assertIn("Foreman", hook("prompt", prompt="Take on the Foreman role!"))
        self.assertEqual(common_claim._waiter_stop(""), 0)
        self.assertEqual(hook("check"), "")
        pid, _, parent, sid = Path(common.FD, "waiter.pid").read_text().splitlines()[0].split()
        self.assertEqual((parent, sid), (str(os.getpid()), "ses_one"))
        self.assertTrue(common_claim.waiter_matches(pid))
        self.assertIn("--held", common._out(["ps", "-ww", "-o", "args=", "-p", pid]))
        self.assertTrue(common.pending_put("wake up\n"))
        self.assertEqual(hook("drain"), "wake up\n")
        self.assertEqual(hook("drain"), "")

    def test_opencode_wait_requeue(self):
        """A failed native send must survive a drain without replaying the sent copy."""
        self.interactive_engine()
        self.assertTrue(common.pending_put("wake up\n"))
        Path(common.MARK).write_text("ses_one\n")
        self.assertTrue(context.record_owner_rules("ses_one", context.owner_rules_text()))
        bridge = Path(common.FHERE).parents[1] / "hooks/opencode-hook.sh"

        # The bridge must preserve the waiter's exit status and stderr across exec.
        def hook(action, sid="ses_one", **fields):
            payload = dict(session_id=sid, cwd=common.CONVEYOR_MAIN, session_pid=os.getpid(), **fields)
            return subprocess.run(["bash", bridge, action], input=json.dumps(payload), capture_output=True,
                                  text=True, timeout=limit(15), check=False)

        self.assertEqual(hook("wait", "other").returncode, 0)
        wake = hook("wait")
        self.assertEqual((wake.returncode, wake.stdout, wake.stderr), (2, "", "wake up\n"))
        sent, = self.pending.glob("*.wake.sent-*")
        queued = hook("requeue", wake=wake.stderr.rstrip())
        self.assertEqual(queued.returncode, 0, queued.stderr)
        self.assertFalse(sent.exists())
        self.assertEqual(Path(queued.stdout.strip()).read_text(), wake.stderr)
        self.assertEqual(hook("drain").stdout, wake.stderr)
        self.assertFalse(Path(queued.stdout.strip()).exists())

    def test_interactive_codex(self):
        """Codex lost claims, filing refusals and held wakes without a synchronous bridge."""
        self.interactive_engine()
        os.environ["CONVEYOR_CODEX_CMD"] = str(Path(self.t, "missing"))
        launcher, error = common_claim.codex_hook_launcher()
        self.assertFalse(error)

        # Only the installed command exercises stdin dispatch and the waiter's parent after the hook exits.
        def hook(event, **fields):
            payload = dict(session_id="s1", cwd=common.CONVEYOR_MAIN, transcript_path="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        start_reply = hook("SessionStart")
        self.assertNotIn("systemMessage", start_reply)
        self.assertIn("Foreman", start_reply["hookSpecificOutput"]["additionalContext"])
        claim = hook("UserPromptSubmit", prompt="Take on the Foreman role!")
        self.assertIn("Foreman", claim["hookSpecificOutput"]["additionalContext"])
        tool = {"tool_name": "Bash", "tool_input": {"command": "gh issue create --body text"}}
        denial = hook("PreToolUse", **tool)["hookSpecificOutput"]
        self.assertEqual(denial["permissionDecision"], "deny")
        self.assertIn("--body", denial["permissionDecisionReason"])
        self.assertEqual(common_claim._waiter_stop(""), 0)
        unlinked = hook("PostToolUse", **tool)
        self.assertIn("shows no link", unlinked["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(hook("PostToolUse", tool_name="Bash", tool_input={"command": "echo ok"}), {})
        pid, _, parent, sid = Path(common.FD, "waiter.pid").read_text().splitlines()[0].split()
        self.assertEqual((parent, sid), (str(os.getpid()), "s1"))
        self.assertTrue(common_claim.waiter_matches(pid))
        self.assertIn("--held", common._out(["ps", "-ww", "-o", "args=", "-p", pid]))
        self.assertTrue(common.pending_put("wake up\n"))
        self.assertEqual(hook("Stop", stop_hook_active=True), {})
        self.assertEqual(hook("Stop", stop_hook_active=False), {"decision": "block", "reason": "wake up"})
        self.assertEqual(hook("Stop", stop_hook_active=False), {})
        self.assertTrue(common.pending_put("next prompt\n"))
        self.assertIn("next prompt", hook("UserPromptSubmit", prompt="hello")["hookSpecificOutput"]["additionalContext"])

    def agy_worker(self):
        self.interactive_engine()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)
        Path(common.FD).mkdir()
        Path(common.MARK).write_text("s1\n")
        worker = Path(self.t, "agy")
        shutil.copy("/bin/sh", worker)
        ready = Path(self.t, "ready")
        os.mkfifo(ready)
        fd = os.open(ready, os.O_RDWR | os.O_NONBLOCK)
        self.addCleanup(os.close, fd)
        os.environ["CONVEYOR_FOREMAN_WATCHERS"] = 'echo "$$ $CONVEYOR_FOREMAN_SESSION_PID" > "$HOME/ready"; exec sleep 120'
        return launcher, worker, fd

    def test_antigravity_worker_restart(self):
        """An idle agy restart killed the waiter and its watchers before the next prompt."""
        launcher, worker, fd = self.agy_worker()
        record = Path(common.FD, "waiter.pid")

        # Only separate workers exercise the installed hook's parent walk across process exit.
        def invoke(event="PostToolUse", sid="s1"):
            subprocess.run([worker, "-c", '"$0" "$1"; exit $?', launcher, event], check=True,
                           input=json.dumps({"conversationId": sid, "cwd": common.CONVEYOR_MAIN}),
                           cwd=self.t, start_new_session=True, text=True, timeout=limit(10))
            return record.read_text().splitlines()[0].split()

        first = invoke()
        pid, _, host, sid = first
        self.assertEqual(sid, "s1")
        self.assertTrue(select.select([fd], [], [], limit(5))[0])
        watcher, parent = os.read(fd, 128).decode().split()
        self.assertEqual(parent, host)
        self.assertEqual(invoke(), first)
        for child in (pid, watcher):
            self.assertEqual(os.getsid(int(child)), int(child))
        # A sibling tab shares the host but must still reach the Take-Over picker.
        invoke("SessionStart", "fresh")
        self.assertEqual(Path(common.FD, "started").read_text().strip(), "fresh")
        Path(common.MARK).write_text("s2\n")
        self.assertTrue(common_claim._free(common.FD + "/waiter.lock", 5))
        self.assertFalse(Path(common.FD, "watchers.pid").exists())

    def test_antigravity_profiles(self):
        """Child sessions must not register profiles or evict recent top-level sessions."""
        self.interactive_engine()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)
        alias = Path(self.t, "alias")
        alias.symlink_to(self.t)
        registry = Path(self.t, "conveyor/agy-data-dirs.json")
        now = int(time.time())
        registry.write_text(json.dumps({self.t: now - 100, str(alias.parent / "expired"): now - 31 * 86400}))

        # Only the installed SessionStart command exercises the root conversation filter and registry together.
        def start_profile(parent=""):
            payload = {"conversationId": "s1", "cwd": common.CONVEYOR_MAIN, "parentConversationId": parent}
            subprocess.check_output([launcher, "SessionStart"], input=json.dumps(payload), text=True, timeout=limit(30),
                                    env=dict(os.environ, ANTIGRAVITY_APP_DATA_DIR=str(alias),
                                             ANTIGRAVITY_ROOT_CONVERSATION_ID=""))
            return json.loads(registry.read_text())

        entries = start_profile()
        self.assertEqual(list(entries), [self.t])
        self.assertGreaterEqual(entries[self.t], now)
        older = {str(Path(self.t, str(i))): now - i for i in range(32, 0, -1)}
        registry.write_text(json.dumps(older))
        self.assertEqual(start_profile("parent"), older)
        entries = start_profile()
        self.assertEqual(set(entries), {self.t, *list(older)[1:]})

    def test_invalid_profile_registry_reports_repair_without_overwriting(self):
        self.interactive_engine()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)
        registry = Path(self.t, "conveyor/agy-data-dirs.json")
        invalid = '{"/x": "today"}'
        registry.write_text(invalid)
        # The installed hook must keep diagnostics out of the SessionStart reply.
        result = subprocess.run(
            [launcher, "SessionStart"], check=True, capture_output=True, text=True, timeout=limit(30),
            input=json.dumps({"conversationId": "s1", "cwd": common.CONVEYOR_MAIN}),
            env=dict(os.environ, ANTIGRAVITY_APP_DATA_DIR=self.t, ANTIGRAVITY_ROOT_CONVERSATION_ID=""),
        )
        self.assertIsInstance(json.loads(result.stdout), dict)
        self.assertIn(f"Repair or delete {registry}", result.stderr)
        self.assertEqual(registry.read_text(), invalid)

    def test_interactive_antigravity(self):
        """Interactive hooks missed filing checks and left wakes queued after the waiter started."""
        self.interactive_engine()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)

        # Only the installed command exercises stdin dispatch and the waiter's parent after the hook exits.
        def hook(event, sid="s1", root="", **fields):
            payload = dict(conversationId=sid, cwd=common.CONVEYOR_MAIN, transcriptPath="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      env=dict(os.environ, ANTIGRAVITY_ROOT_CONVERSATION_ID=root),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        start_reply = hook("SessionStart", root="s1", rootConversationId="s1")
        self.assertIn("Foreman", start_reply["injectSteps"][0]["systemMessage"]["systemMessage"])
        # A child could take the parent's role or receive a Take-Over prompt.
        mark = Path(common.MARK).read_bytes()
        for signal in ({"root": "s1"}, {"parentConversationId": "s1"}, {"rootConversationId": "s1"}):
            for event in ("SessionStart", "PreInvocation"):
                with self.subTest(event=event, signal=signal):
                    reply = hook(event, sid="child", invocationNum=0, lastUserInput="you are the foreman", **signal)
                    self.assertEqual(reply, {})
                    self.assertEqual(Path(common.MARK).read_bytes(), mark)
        if "did not fit in this start" in start_reply["injectSteps"][0]["systemMessage"]["systemMessage"]:
            # Overflowed SessionStart marks owner-rules pending; first reactive turn delivers it once without words.
            first = hook("PreInvocation", invocationNum=1)
            self.assertTrue(first["injectSteps"][0]["systemMessage"]["systemMessage"].startswith(
                "# Owner rules updated (these rules replace the earlier owner rules):"
            ))
        self.assertEqual(hook("PreInvocation", invocationNum=1), {})
        self.assertIn("injectSteps", hook("PreInvocation", invocationNum=0, lastUserInput="Take on the Foreman role!"))
        tool = {"name": "run_command", "id": "one", "args": {"CommandLine": "gh issue create --body text"}}
        denied = hook("PreToolUse", toolCall=tool)
        self.assertEqual(denied["decision"], "deny")
        self.assertIn("--body", denied["reason"])
        self.assertEqual(common_claim._waiter_stop(""), 0)
        unlinked = hook("PostToolUse", toolCall=tool)
        self.assertIn("shows no link", unlinked["injectSteps"][0]["systemMessage"]["systemMessage"])
        self.assertEqual(hook("PostToolUse", toolCall={"name": "run_command", "id": "two", "args": {"CommandLine": "echo ok"}}), {})
        pid, _, parent, sid = Path(common.FD, "waiter.pid").read_text().splitlines()[0].split()
        self.assertEqual((parent, sid), (str(os.getpid()), "s1"))
        self.assertTrue(common_claim.waiter_matches(pid))
        self.check_antigravity_wakes(hook)

        # Without child metadata a second conversation could steal the role or get the Take-Over picker.
        started = Path(common.FD, "started")
        mark = Path(common.MARK).read_bytes()
        self.assertEqual(hook("SessionStart", sid="child"), {})
        self.assertEqual(Path(common.MARK).read_bytes(), mark)
        self.assertEqual(started.read_text().strip(), "s1")
        # A different process and a stale waiter must still reach Foreman startup.
        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_SESSION_PID=str(os.getppid())):
            hook("SessionStart", sid="fresh")
        self.assertEqual(started.read_text().strip(), "fresh")
        self.assertEqual(common_claim._waiter_stop(""), 0)
        Path(common.FD, "waiter.pid").write_text(f"{pid} x {parent} s1\n")
        hook("SessionStart", sid="restart")
        self.assertEqual(started.read_text().strip(), "restart")

    def test_interactive_waiter_note(self):
        """An agy Foreman without a Claude session file could not note a blocked card."""
        os.environ["CLAUDE_CONFIG_DIR"] = self.t
        Path(common.FD).mkdir()
        Path(common.MARK).write_text("agy\n")
        waiter = Path(common.FD, "waiter.pid")
        args = ["c20261212T063917-alpha-7", "--ask", "Retry?"]
        ps = "30 20\n20 1\n40 1\n"
        with mock.patch.object(common, "init"), mock.patch.object(os, "getppid", return_value=30), \
                mock.patch.object(common, "_out", return_value=ps), mock.patch.object(common, "mine", return_value=[("alpha", self.t)]), \
                mock.patch.object(common, "ask", return_value=(0, "")) as ask:
            waiter.write_text("50 - 20 agy\nstarted\n")
            # Both success messages used to send users to the removed command.
            for command, kind in ((args, "--ask"), ([args[0], "Checking"], "--does")):
                with self.subTest(command=command), mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                    self.assertEqual(note.main(command), 0)
                    ask.assert_called_once()
                    self.assertEqual(ask.call_args.args[2:], ("foreman", "note", "agy", command[0], kind, command[-1]))
                    ask.reset_mock()
                    self.assertIn("/pulse", out.getvalue())
                    self.assertNotIn("/units", out.getvalue())
            waiter.write_text("50 - 40 agy\n")
            self.assertEqual(note.main(args), 1, "live but unrelated process")
            waiter.write_text("50 - 20 other\n")
            self.assertEqual(note.main(args), 1, "ancestor no longer holds the role")
            waiter.write_text("50 - 20 agy\n")
            Path(self.t, "sessions").mkdir()
            Path(self.t, "sessions/30.json").write_text('{"sessionId":"other"}')
            self.assertEqual(note.main(args), 1, "nested Claude session must take precedence")
            ask.assert_not_called()

    def check_antigravity_wakes(self, hook):
        stop = {"continuationActive": False, "terminationReason": "NO_TOOL_CALL"}
        for reason in ("CANCELLED", "ERROR"):
            self.assertEqual(hook("Stop", continuationActive=False, terminationReason=reason), {"decision": ""})
        self.assertEqual(hook("Stop", continuationActive=True, terminationReason="NO_TOOL_CALL"), {"decision": ""})
        repair = hook("Stop", **stop)
        self.assertEqual(repair["decision"], "continue")
        for part in ("foreman wait --session s1", "IsDaemon: true", "WaitMsBeforeAsync: 500"):
            self.assertIn(part, repair["reason"])
        self.assertEqual(hook("Stop", **stop), {"decision": ""})

        # Pause at the daemon's first idle interval so hooks see a real live registration.
        def idle(_):
            self.assertEqual(hook("PreInvocation", invocationNum=0, lastUserInput="hello"), {})
            self.assertEqual(hook("Stop", **stop), {"decision": ""})
            self.assertEqual(native.run("--session", "s1"), 1)
            self.assertTrue(common.pending_put("idle wake\n"))

        # Patching time.sleep globally also enqueues wakes on subprocess and lock retries.
        with mock.patch.object(native, "time", wraps=native.time) as timer, mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            timer.sleep.side_effect = idle
            self.assertEqual(native.run("--session", "s1"), 0)
            self.assertEqual(out.getvalue(), "idle wake\n")
        self.assertTrue(list(self.pending.glob("*.wake")))
        # Only the public command exercises project routing and the real consumer's process exit.
        wake = subprocess.check_output(["bash", common.ENGINE, "foreman", "wait", "--session", "s1"],
                                       env=dict(os.environ, CONVEYOR_MAIN=common.CONVEYOR_MAIN),
                                       cwd=common.CONVEYOR_MAIN, text=True, timeout=limit(15))
        self.assertEqual(wake, "idle wake\n")
        prompt = hook("PreInvocation", invocationNum=0, lastUserInput="hello")
        message = prompt["injectSteps"][0]["systemMessage"]["systemMessage"]
        # Bug caught (self-heals h3bf81afe9c94): after `foreman wait` printed the wake and exited, PreInvocation
        # injected the same wake again instead of settling the delivered batch; a wake arriving after exit still goes,
        # and a daemon killed before printing still drains from disk.
        self.assertNotIn("idle wake", message)
        self.assertIn("foreman wait --session s1", message)
        self.assertFalse(list(self.pending.glob("*.wake")))
        # A new wake arriving after the daemon delivered still injects, without repeating the already-settled wake.
        self.assertTrue(common.pending_put("after wake\n"))
        prompt = hook("PreInvocation", invocationNum=0, lastUserInput="hello")
        message = prompt["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("after wake", message)
        self.assertNotIn("idle wake", message)
        self.assertFalse(list(self.pending.glob("*.wake")))
        # A daemon killed before delivering (no files in wait-consumer.json) still lets PreInvocation drain the wake.
        lease = native.current("s1")
        Path(common.FD, "wait-consumer.json").write_text(json.dumps({
            "session": "s1", "generation": lease["generation"], "pid": 999999, "started": "dead", "heartbeat": int(time.time())}))
        self.assertTrue(common.pending_put("killed wake\n"))
        prompt = hook("PreInvocation", invocationNum=0, lastUserInput="hello")
        message = prompt["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("killed wake", message)
        self.assertFalse(list(self.pending.glob("*.wake")))

    def test_terminal_claim_lock(self):
        """An interactive wait must not acquire claim.lock while the terminal replaces its mark."""
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
            self.assertEqual(common_claim.claim("chat"), 0)
        replace = os.replace
        checked = []

        def compete(src, dst):
            if dst == common.MARK:
                with open(Path(common.FD, "claim.lock"), "a") as other, self.assertRaises(BlockingIOError):
                    fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
                checked.append(common.marked())
            replace(src, dst)

        with mock.patch.object(os, "replace", compete), common_claim.terminal_claim("antigravity", "chat") as sid:
            self.assertEqual(checked, ["chat"])
            self.assertTrue(common.holds(sid))
            self.assertIsNone(native.current("chat"))

    def _make_writable(self, root):
        if not os.path.exists(root):
            return
        for dirpath, dirnames, filenames in os.walk(root):
            os.chmod(dirpath, os.stat(dirpath).st_mode | 0o200)
            for name in filenames:
                path = os.path.join(dirpath, name)
                if not os.path.islink(path):
                    os.chmod(path, os.stat(path).st_mode | 0o200)

    def _research_fixture(self, *, custom=None, reports_gitignore=True):
        """Create a project with origin/main advancing c1 -> c2 and a detached Research lane worktree at c1."""
        self.interactive_engine()
        main = Path(common.CONVEYOR_MAIN)
        origin = Path(self.t, "origin.git")
        subprocess.run(["git", "init", "-q", "--bare", str(origin)], check=True)
        git_env = dict(os.environ, GIT_AUTHOR_NAME="Test", GIT_AUTHOR_EMAIL="test@example.com",
                       GIT_COMMITTER_NAME="Test", GIT_COMMITTER_EMAIL="test@example.com")

        def git(cwd, *args):
            return subprocess.check_output(["git", "-C", str(cwd), *args], env=git_env, text=True).strip()

        git(main, "checkout", "-q", "-B", "main")
        git(main, "remote", "add", "origin", str(origin))
        pack = json.loads(Path(common.CODE, "lib/test-pack.json").read_text())
        pack["plugin"] = {"commit": "a" * 40}
        (main / ".conveyor/project.json").write_text(json.dumps(pack))
        (main / "README.md").write_text("v1\n")
        git(main, "add", "README.md")
        git(main, "commit", "-q", "-m", "v1")
        c1 = git(main, "rev-parse", "HEAD")
        git(main, "push", "-q", "origin", "main")
        wt = Path(custom) if custom else Path(f"{common.CONVEYOR_MAIN}-research")
        git(main, "worktree", "add", "-q", "--detach", str(wt), c1)
        self.addCleanup(self._make_writable, wt)
        if reports_gitignore:
            (wt / "reports/research").mkdir(parents=True, exist_ok=True)
            (wt / "reports/research/.gitignore").write_text("*\n")
        os.chmod(wt / "README.md", 0o444)
        os.chmod(wt, 0o555)
        (main / "README.md").write_text("v2\n")
        git(main, "add", "README.md")
        git(main, "commit", "-q", "-m", "v2")
        c2 = git(main, "rev-parse", "HEAD")
        git(main, "push", "-q", "origin", "main")
        return wt, c1, c2, git

    def test_interactive_research_lane_session_start(self):
        """Antigravity, Codex, and OpenCode Research lane SessionStart must follow main and inject lane rules."""
        # Bug caught (#3676): Antigravity, Codex, and OpenCode SessionStart in the Research lane skipped
        # conveyor/lanes/research.sh start, leaving the worktree behind main and omitting Research lane rules.
        wt, c1, c2, git = self._research_fixture()
        short_c2 = git(common.CONVEYOR_MAIN, "rev-parse", "--short", c2)
        launchers = {}
        for cli, fn in (("antigravity", common_claim.agy_hook_launcher),
                        ("codex", common_claim.codex_hook_launcher),
                        ("opencode", common_claim.opencode_hook_launcher)):
            launcher, error = fn()
            self.assertFalse(error, cli)
            launchers[cli] = launcher

        def reset_to_c1():
            self._make_writable(wt)
            git(wt, "checkout", "-q", "--detach", c1)
            os.chmod(wt / "README.md", 0o444)
            os.chmod(wt, 0o555)

        # Only the installed hook launchers exercise each CLI's SessionStart bridge, env, and output envelope.
        for cli in ("antigravity", "codex", "opencode"):
            with self.subTest(cli=cli):
                reset_to_c1()
                if cli == "antigravity":
                    payload = {"conversationId": "res-agy", "cwd": str(wt)}
                    raw = subprocess.check_output(
                        [launchers[cli], "SessionStart"], input=json.dumps(payload),
                        env=dict(os.environ, ANTIGRAVITY_ROOT_CONVERSATION_ID=""),
                        cwd=self.t, text=True, timeout=limit(30),
                    )
                    ctx = json.loads(raw)["injectSteps"][0]["systemMessage"]["systemMessage"]
                elif cli == "codex":
                    payload = {"session_id": "res-codex", "cwd": str(wt), "source": "startup"}
                    raw = subprocess.check_output([launchers[cli], "SessionStart"], input=json.dumps(payload),
                                                  cwd=self.t, text=True, timeout=limit(30))
                    ctx = json.loads(raw)["hookSpecificOutput"]["additionalContext"]
                else:
                    payload = {"session_id": "ses_res", "cwd": str(wt), "session_pid": os.getpid()}
                    ctx = subprocess.check_output([launchers[cli], "start"], input=json.dumps(payload),
                                                  cwd=self.t, text=True, timeout=limit(30))
                self.assertEqual(git(wt, "rev-parse", "HEAD"), c2)
                self.assertEqual((wt / "README.md").stat().st_mode & 0o222, 0)
                for expected in (
                    "Research lane:",
                    "reports/research/<today, YYYY-MM-DD>/<name>.md",
                    "reports/research/INDEX.md",
                    "Subagents have the same limits as this research lane.",
                    "An MCP server runs outside the sandbox",
                    "research-file",
                    "research-file --tell",
                    "Benefit:",
                    "## Done when",
                    "## Cause",
                    "## Design",
                    f"# Your code is main at {short_c2}.",
                ):
                    self.assertIn(expected, ctx)
                self.assertNotIn("Bash runs in a sandbox", ctx)
                self.assertNotIn("Bash has no network", ctx)
                self.assertNotIn("This session is now the Foreman", ctx)
                self.assertEqual(common.marked(), "")

        # Compaction (source == "compact") must inject rules without running follow() or checking out main.
        reset_to_c1()
        compact_raw = subprocess.check_output(
            [launchers["codex"], "SessionStart"],
            input=json.dumps({"session_id": "res-compact", "cwd": str(wt), "source": "compact"}),
            cwd=self.t, text=True, timeout=limit(30),
        )
        compact_ctx = json.loads(compact_raw)["hookSpecificOutput"]["additionalContext"]
        self.assertEqual(git(wt, "rev-parse", "HEAD"), c1)
        self.assertIn("Research lane:", compact_ctx)
        self.assertNotIn(f"# Your code is main at {short_c2}.", compact_ctx)

    def _run_start(self, cwd, *, extra_env=None):
        env = {"CONVEYOR_MAIN": common.CONVEYOR_MAIN, "CONVEYOR_FOREMAN_DIR": common.FD,
               "XDG_CONFIG_HOME": self.t, "HOME": self.t}
        if extra_env:
            env.update(extra_env)
        prev_cwd = os.getcwd()
        buf = io.StringIO()
        with mock.patch.dict(os.environ, env), \
                mock.patch.multiple(run, IN="", VALS=[], SID="", MAIN=common.CONVEYOR_MAIN,
                                    RULES_APART=False, STATE_APART=False), \
                contextlib.redirect_stdout(buf):
            for key in ("CONVEYOR_LANE", "CONVEYOR_INTERACTIVE_CLI", "CONVEYOR_FOREMAN", "CONVEYOR_CARD"):
                if not extra_env or key not in extra_env:
                    os.environ.pop(key, None)
            os.chdir(cwd)
            try:
                run.read_input(json.dumps({"session_id": "s-res", "cwd": str(cwd), "source": "startup"}))
                self.assertEqual(start.start(), 0)
            finally:
                os.chdir(prev_cwd)
        return buf.getvalue()

    def test_research_lane_claude_guard_and_non_research_unaffected(self):
        """Claude must not double-inject, host-recorded paths must match, and non-research worktrees stay unaffected."""
        # Bug caught (#3676): Claude Code already runs research.sh start via .claude/settings.local.json and
        # CONVEYOR_LANE=research; start.py must neither double-inject nor trigger Foreman auto(), and non-research
        # worktrees (ad-hoc detached, missing reports/research/.gitignore, branch worktree, main checkout) must be unaffected.
        custom = Path(self.t, "custom-res")
        wt, c1, c2, git = self._research_fixture(custom=custom, reports_gitignore=False)
        common.NAME = "Foreman"
        self.host({"records": [{"repo": "alpha", "main": common.CONVEYOR_MAIN,
                                "lanes": {"research": {"worktree": "~/custom-res"}}}]})
        research_sh = str(Path(common.CODE, "lanes/research.sh"))

        # 1. CONVEYOR_LANE=research prevents duplicate output and blocks auto().
        self.assertEqual(self._run_start(wt, extra_env={"CONVEYOR_LANE": "research"}), "")
        self.assertEqual(git(wt, "rev-parse", "HEAD"), c1)
        self.assertEqual(common.marked(), "")

        # 2. Claude .claude/settings.local.json with research.sh start prevents duplicate output when CONVEYOR_LANE is unset.
        self._make_writable(wt)
        (wt / ".claude").mkdir()
        (wt / ".claude/settings.local.json").write_text(json.dumps({
            "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "/usr/bin/env",
                                                   "args": ["CONVEYOR_LANE=research", "conveyor/lanes/research.sh", "start"]}]}]}
        }))
        os.chmod(wt / "README.md", 0o444)
        os.chmod(wt, 0o555)
        self.assertEqual(self._run_start(wt), "")
        self.assertEqual(git(wt, "rev-parse", "HEAD"), c1)
        self.assertEqual(common.marked(), "")

        # 3. Direct Claude research.sh start (a bash script) keeps the research-bash sandbox wording.
        direct_env = dict(os.environ, CONVEYOR_LANE="research", CONVEYOR_MAIN=common.CONVEYOR_MAIN)
        direct_env.pop("CONVEYOR_INTERACTIVE_CLI", None)
        claude_direct = subprocess.check_output(
            ["bash", research_sh, "start"],
            input=json.dumps({"source": "compact", "cwd": str(wt)}),
            env=direct_env, text=True, timeout=limit(30),
        )
        self.assertIn("Bash runs in a sandbox", claude_direct)
        self.assertIn("Shell commands can reach the network", claude_direct)

        # 4. Non-Claude CLI in host-recorded ~/custom-res matches even when .claude/settings.local.json exists.
        agy_out = self._run_start(wt, extra_env={"CONVEYOR_INTERACTIVE_CLI": "agy"})
        self.assertIn("Research lane:", json.loads(agy_out)["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(git(wt, "rev-parse", "HEAD"), c2)
        self.assertEqual(common.marked(), "")

        # 5. Ad-hoc detached worktree and <main>-research without reports/research/.gitignore do not match researchlane().
        adhoc = Path(self.t, "adhoc-wt")
        git(common.CONVEYOR_MAIN, "worktree", "add", "-q", "--detach", str(adhoc), c1)
        self.assertEqual(self._run_start(adhoc, extra_env={"CONVEYOR_INTERACTIVE_CLI": "codex"}), "")
        self.assertEqual(git(adhoc, "rev-parse", "HEAD"), c1)

        unmarked_default = Path(f"{common.CONVEYOR_MAIN}-research")
        git(common.CONVEYOR_MAIN, "worktree", "add", "-q", "--detach", str(unmarked_default), c1)
        self.assertEqual(self._run_start(unmarked_default, extra_env={"CONVEYOR_INTERACTIVE_CLI": "codex"}), "")
        self.assertEqual(git(unmarked_default, "rev-parse", "HEAD"), c1)

        # 6. Branch-checked-out worktree at recorded path does not match researchlane().
        self._make_writable(wt)
        git(wt, "checkout", "-q", "-b", "topic", c1)
        self.assertEqual(self._run_start(wt, extra_env={"CONVEYOR_INTERACTIVE_CLI": "codex"}), "")
        self.assertEqual(git(wt, "rev-parse", "HEAD"), c1)

        # 7. Main checkout still triggers Foreman auto() as before.
        main_out = self._run_start(common.CONVEYOR_MAIN, extra_env={"CONVEYOR_INTERACTIVE_CLI": "codex"})
        self.assertIn("This session is now the Foreman", json.loads(main_out)["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(common.marked(), "s-res")

    def test_interactive_waiter_owns_delivery(self):
        """A synchronous Stop must not take the pending wake of a live non-held waiter."""
        pack = Path(common.CONVEYOR_MAIN, ".conveyor/project.json")
        pack.parent.mkdir()
        pack.write_text("{}")
        with common_claim.terminal_claim("codex", "") as sid, delivery.listen(sid):
            self.assertTrue(common.pending_put("still pending\n"))
            payload = {"conversationId": sid, "cwd": common.CONVEYOR_MAIN,
                       "continuationActive": False, "terminationReason": "NO_TOOL_CALL"}
            bridge = Path(common.FHERE).parents[1] / "hooks/agy-hook.sh"
            out = subprocess.check_output(["bash", bridge, "Stop"], env=delivery._env(),
                                          input=json.dumps(payload), text=True, timeout=limit(30))
            self.assertEqual(json.loads(out), {"decision": ""})
            self.assertEqual([p.read_text() for p in self.pending.glob("*.wake")], ["still pending\n"])

    def test_legacy_waiter_claim(self):
        """An upgrade must let both Stop and a new claimant stop a waiter with a one-line PID file."""
        # Only a live waiter can hold the lock through the claim and release it on TERM.
        with common_claim.terminal_claim("codex", "") as sid, delivery.listen(sid):
            path = Path(common.FD, "waiter.pid")
            line = path.read_text().splitlines()[0]
            pid = line.split()[0]
            path.write_text(line + "\n")
            check = ["bash", "-c", '. "$1/lib.sh" && waiter_matches "$2" signal', "_", common.FHERE, pid]
            os.utime(path, (1, 1))
            self.assertIsNone(common._out(check, env=delivery._env()))
            self.assertFalse(common_claim.waiter_matches(pid, signaling=True))
            os.utime(path)
            self.assertEqual(common._out(check, env=delivery._env()), "")
            self.assertEqual(common_claim.claim("claude"), 0)
            self.assertTrue(common_claim._free(common.FD + "/waiter.lock", 0))

    def test_zero_retry_keeps_backoff_and_recent_limit_wake(self):
        """A zero wait caused immediate retries and hid a high reading. A refusal cannot renew old figures."""
        os.environ["XDG_CACHE_HOME"] = self.t
        os.environ.pop("CONVEYOR_FOREMAN_LIMIT_CMD", None)
        os.environ.pop("CONVEYOR_FOREMAN_WAITER", None)
        board = watch_idle.dashboard()
        accounts = self.t + "/conveyor/accounts"
        folder = self.t + "/active"
        cache, _ = board.account_cache(accounts, folder)
        body = {"seven_day": {"utilization": 92, "resets_at": "2030-01-01T00:00:00Z"}}
        now = 1800000000
        board.note(cache, {}, now - 1800, body, None)

        def fetch(argv, limit):
            with contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(io.StringIO()):
                return board.main(argv[1:]), out.getvalue()

        with mock.patch.object(common, "_limited", fetch), mock.patch("time.time", return_value=now) as clock, \
                mock.patch.object(board._usage, "config_folders", return_value=[(folder, folder + "/.claude.json")]), \
                mock.patch.object(board._usage, "usage", return_value=(None, "rate limited (429); retry after 0 s")) as ask:
            self.assertTrue(watch_limit.poll("90", self.t + "/seen"))
            self.assertIn("saved reading", next(self.pending.iterdir()).read_text())
            self.assertEqual(board.account_cache(accounts, folder)[1]["next"], now + board.ACCOUNT_TTL)
            clock.return_value += 1
            self.assertFalse(watch_limit.poll("90", self.t + "/other-seen"))
            ask.assert_called_once_with(folder)

    def test_listener_status(self):
        """A reused waiter PID must neither report listening nor get TERM. A terminal never expects idle."""
        # The fetch checks the real waiter's command, lock and process start time together.
        with common_claim.terminal_claim("codex", "") as sid, delivery.listen(sid), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            path = Path(common.FD, "waiter.pid")
            line = path.read_text().splitlines()[0]
            pid = line.split()[0]
            Path(common.FD, "watchers.down").write_text("watch-idle.sh\nwatch-alerts.sh\n")
            terminal._health(sid)
            self.assertIn("codex · conveyor:starting limit:starting alerts:down", out.getvalue())
            self.assertNotIn("idle:", out.getvalue())
            self.assertIn("WATCHER DOWN · Four failures in an hour. Waiting to restart.", out.getvalue())
            self.assertNotIn("Claude limit unavailable", out.getvalue())
            self.assertIn("waiter: listening", out.getvalue())
            with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_WAITER=pid), \
                    mock.patch.object(watch_limit, "read_limit", side_effect=[("", ""), ('{"seven_day":{"utilization":10}}', "")]):
                watch_limit.poll("90", self.t + "/seen")
                terminal._health(sid)
                self.assertIn("Claude limit unavailable", out.getvalue())
                watch_limit.poll("90", self.t + "/seen")
            out.truncate(0)
            out.seek(0)
            terminal._health(sid)
            self.assertNotIn("Claude limit unavailable", out.getvalue())
            # Neither Pulse nor Foreman status should quote the last limit poll as the waiter's last words.
            log = Path(common.FD, "waiter.log")
            before = log.read_text()
            path.write_text(line + "\nWed Dec  2 00:00:00 1970\n")
            out.truncate(0)
            out.seek(0)
            terminal._health(sid)
            self.assertIn("conveyor:down", out.getvalue())
            self.assertNotIn("WATCHER DOWN", out.getvalue())
            self.assertNotIn("waiter: listening", out.getvalue())
            self.assertIn("its last line: started from", log.read_text())
            log.write_text(before)
            common_wake.waiter_state()
            self.assertIn("its last line: started from", log.read_text())
            with mock.patch.object(common_claim, "_free", side_effect=[False, True]), mock.patch("os.kill") as kill:
                common_claim._waiter_end("", pid, sid)
                kill.assert_not_called()

    def test_reload_after_reply(self):
        """An install switch during a call must leave its receipt and the same holder for the pinned terminal."""
        # Only the real waiter detects the pin change while the driver has an outstanding wake.
        versions = Path(self.t, "conveyor/versions")
        old, new = versions / ("a" * 40), versions / ("b" * 40)
        for folder in (old, new):
            folder.mkdir(parents=True)
            (folder / "conveyor").symlink_to(common.CODE)
        pin = Path(common.CONVEYOR_MAIN, ".git/conveyor-engine.json")
        pipe = -1

        def prompt(sid, ready):
            nonlocal pipe
            self.assertTrue(common.pending_put("Message from the fast lane: ready\n"))
            self.assertTrue(select.select([ready], [], [], limit(5))[0])
            self.assertTrue(terminal._signal(ready))
            self.assertTrue(common.holds(sid))
            pipe = ready.fileno()

        def reply(*args):
            pin.write_text(json.dumps({"commit": new.name}))
            self.assertTrue(select.select([pipe], [], [], limit(5))[0])
            return self.event(reply="Idle")

        def reload_hold(_bash, argv, env):
            self.assertEqual(argv[1:], [str(new / "conveyor/foreman/foreman.sh"), "launch", "--cli", "codex"])
            fd = int(env["CONVEYOR_FOREMAN_RELOAD_FD"])
            self.assertTrue(os.get_inheritable(fd))
            sid = common.marked()
            self.assertTrue(common.holds(sid))
            self.assertFalse(list(self.pending.iterdir()))
            self.assertIn("ready", Path(common.FD, "last-wake.txt").read_text())
            # Model exec's surviving descriptor without replacing the test process.
            with mock.patch.object(common_claim, "_terminal_fd", None), \
                    mock.patch.dict(os.environ, CONVEYOR_FOREMAN_RELOAD_FD=str(os.dup(fd))), \
                    common_claim.terminal_claim("codex", sid) as resumed:
                self.assertEqual(resumed, sid)
                self.assertTrue(common.holds(resumed))
            raise EOFError

        with mock.patch.dict(terminal.DRIVERS, codex=lambda path: (self.driver, self.reader)), \
                mock.patch.object(common, "FHERE", str(old / "conveyor/foreman")), \
                mock.patch.object(terminal.run, "MAIN", common.CONVEYOR_MAIN), \
                mock.patch.object(terminal.start, "board_open", return_value=""), mock.patch.object(terminal, "_checks"), \
                mock.patch.object(step, "_run", side_effect=reply), mock.patch.object(terminal, "_prompt", prompt), \
                mock.patch.object(terminal.context, "terminal_text", return_value={"start": "", "state": "", "rules": ""}), \
                mock.patch("os.execvpe", side_effect=reload_hold) as switch:
            self.assertEqual(terminal.launch("codex", "codex", False), 0)
            switch.assert_called_once()

    def test_missing_install(self):
        """A pin with no installed waiter must leave the next message for the next launch."""
        old = Path(self.t, "conveyor/versions", "a" * 40)
        old.mkdir(parents=True)
        (old / "conveyor").symlink_to(common.CODE)
        # A real waiter must notice a missing pin even while its own install still exists.
        with common_claim.terminal_claim("codex", "") as sid, \
                mock.patch.object(common, "FHERE", str(old / "conveyor/foreman")), delivery.listen(sid) as ready:
            Path(common.CONVEYOR_MAIN, ".git/conveyor-engine.json").write_text(json.dumps({"commit": "c" * 40}))
            self.assertTrue(select.select([ready], [], [], limit(5))[0])
            self.assertTrue(common.pending_put("Message from the fast lane: waiting\n"))
            with self.assertRaisesRegex(terminal._Reload, "c" * 40):
                terminal._signal(ready)
            self.assertIn("waiting", next(self.pending.glob("*.wake")).read_text())

    def test_waiter_retry_and_ready(self):
        """A terminal has no Stop to revive a dead watcher. Restarts must not queue duplicate prompts."""
        # Only a real waiter observes watcher exits while the terminal leaves the pipe unread.
        for name in ("started", "exit"):
            os.mkfifo(Path(self.t, name))
        os.environ.update(CONVEYOR_FOREMAN_PAUSE="0", CONVEYOR_FOREMAN_WATCHERS=(
            'echo up > "$XDG_CONFIG_HOME/started"; read -r status < "$XDG_CONFIG_HOME/exit"; exit "$status"'))
        started = os.open(Path(self.t, "started"), os.O_RDWR)
        self.addCleanup(os.close, started)
        send = os.open(Path(self.t, "exit"), os.O_RDWR)
        self.addCleanup(os.close, send)

        def restart(status):
            os.write(send, status)
            self.assertTrue(select.select([started], [], [], limit(5))[0], "watcher did not restart")
            self.assertEqual(os.read(started, 3), b"up\n")

        with common_claim.terminal_claim("codex", "") as sid:
            self.assertTrue(common.pending_put("Renew: 23 hours with nothing to report.\n"))
            with delivery.listen(sid) as ready:
                restart(b"")
                for _ in range(4):
                    restart(b"1\n")
                self.assertFalse(Path(common.FD, "watchers.down").exists())
                self.assertEqual(ready.readline(), b"ready\n")
                self.assertFalse(select.select([ready], [], [], 0)[0])
                batch = common.locked(delivery.batch)
                self.assertIn("WATCHER DOWN", batch["text"])
                # Two starts put a full waiter iteration between the batch read and the pipe check.
                restart(b"0\n")
                restart(b"0\n")
                self.assertFalse(select.select([ready], [], [], 0)[0])
                self.assertTrue(common.pending_put("Message from the fast lane: back\n"))
                os.write(send, b"0\n")
                self.assertTrue(select.select([ready], [], [], limit(5))[0])
                self.assertEqual(ready.readline(), b"ready\n")

    @mock.patch.object(step, "_run")
    def test_paused_signal(self, paid):
        """A paused owner turn must not consume the only ready signal before the batch can be read."""
        paid.side_effect = ["[]", self.event(reply="Idle"), self.event(reply="Idle")]
        with common_claim.terminal_claim("codex", "") as sid, \
                mock.patch.object(terminal, "_prompt", side_effect=["start", None, "continue", EOFError]), \
                mock.patch.object(terminal.context, "terminal_text", return_value={"start": "", "state": "", "rules": ""}), \
                mock.patch.object(picker, "owner", return_value=None):
            self.assertTrue(common.pending_put("Message from the fast lane: waiting\n"))
            with self.assertRaises(EOFError):
                terminal._conversation(self.driver, self.reader, {"mark": sid, "nativeId": "one"}, "", {}, None, None)
            self.assertIn("continue", paid.call_args_list[1].args[2])
            self.assertIn("fast lane: waiting", paid.call_args_list[2].args[2])
            self.assertFalse(list(self.pending.iterdir()))

    @mock.patch.object(step, "_run")
    def test_idle_picker(self, paid):
        """Only the inherited pipe can wake an idle prompt. A picker must keep the next wake out of its answer."""
        ask = {"header": "Review", "question": "Proceed?", "multiple": False,
               "options": [{"label": "Yes", "description": "Go"}, {"label": "No", "description": "Wait"}]}
        decision = json.dumps({"question": ask["question"], "answeredAt": None, "id": "q", "askedAt": "today"})
        ruling = json.dumps({"answer": "Yes", "annotations": None, "id": "r"})
        paid.side_effect = [self.event(ask=ask), self.event(reply="Idle"), self.event(reply="Idle")]
        first = "Message from the fast lane: ready\n"
        second = "/foreman off\n"

        def answer(_, decision_id=None):
            self.assertTrue(common.pending_put(second))
            self.assertEqual(Path(common.FD, "last-wake.txt").read_text(), first)
            return ["Yes"], ""

        read, write = os.pipe()
        with os.fdopen(read) as stdin, os.fdopen(write, "w") as writer, mock.patch("sys.stdin", stdin), \
                mock.patch.object(terminal, "_band"), mock.patch.object(picker, "_input", answer), \
                mock.patch.object(picker, "_call", side_effect=["", decision, ruling]), \
                mock.patch.object(picker.run, "MAIN", common.CONVEYOR_MAIN), \
                mock.patch.object(terminal.context, "terminal_text", return_value={"start": "", "state": "", "rules": "Wake rules"}), \
                common_claim.terminal_claim("codex", "") as sid, delivery.listen(sid) as ready:
            self.assertTrue(common.pending_put(first))

            def finish(request):
                if self.reader.call_count == 2:
                    writer.close()
            self.reader.side_effect = finish
            with self.assertRaises(EOFError):
                terminal._conversation(self.driver, self.reader, {"mark": sid, "nativeId": "one"}, "", {}, None, ready)
        self.assertEqual(self.driver.argv.call_args_list, [mock.call("one")] * 3)
        # Repeating the turn's instructions on the picker answer bloats the resumed conversation.
        prompts = [call.args[2] for call in paid.call_args_list]
        for text in (step.INSTRUCTION, "Wake rules"):
            self.assertEqual([prompt.count(text) for prompt in prompts], [1, 0, 1])
        self.assertIn(first, prompts[0])
        self.assertIn("Yes", prompts[1])
        self.assertIn(second, prompts[2])
        self.assertEqual(Path(common.FD, "last-wake.txt").read_text(), second)
        self.assertFalse(list(self.pending.iterdir()))

    @mock.patch.object(step, "_run")
    def test_transfer(self, paid):
        """Death before acceptance keeps the files. Death after it must not replay them or drop later work."""
        self.assertTrue(common.pending_put("first\n"))
        original = next(self.pending.iterdir())
        original.rename(str(original) + ".sent-claude.1")
        with common_claim.terminal_claim("codex", ""):
            self.assertTrue(original.exists())
            paid.return_value = "[]"
            step.turn(self.driver, "", self.reader, "one", wake=delivery.batch)
            self.reader.assert_not_called()
            self.assertEqual(original.read_text(), "first\n")
        with common_claim.terminal_claim("codex", common.marked()):
            paid.return_value = self.event(reply="Idle")
            with mock.patch.object(delivery, "settle", side_effect=InterruptedError), self.assertRaises(InterruptedError):
                step.turn(self.driver, "", self.reader, "one", wake=delivery.batch)
            self.assertTrue(common.pending_put("first\n"))
            later = next(p for p in self.pending.iterdir() if p != original)
            later.rename(str(later) + ".sent-" + common.marked() + ".2")
        self.assertEqual(common_claim.claim("claude"), 0)
        self.assertEqual(list(self.pending.iterdir()), [later])
        self.reader.assert_called_once()

    @mock.patch.object(step, "_run")
    def test_usage_batch(self, paid):
        """A full journal can hide a fitting batch. A Claude alert must not look like this driver's quota."""
        paid.return_value = self.event(reply="Idle")
        with common_claim.terminal_claim("codex", ""), mock.patch.object(
                watch_limit, "read_limit", return_value=('{"seven_day":{"utilization":92,"resets_at":"2030-01-01T00:00:00Z"}}', "")):
            with mock.patch.object(picker, "owner", return_value=None):
                step.turn(self.driver, "", self.reader, "one", owner="a" * 600)
            path = Path(common.FD, "turns.jsonl")
            self.assertTrue(watch_limit.poll("90", self.t + "/seen"))
            self.assertTrue(common.pending_put("Message from the research lane: ready\n"))
            files = sorted(self.pending.iterdir())
            with mock.patch.object(history, "LIMIT", path.stat().st_size + 1):
                self.assertEqual(step.turn(self.driver, "", self.reader, "one", wake=delivery.batch), "one")
            rows = [json.loads(line) for line in path.read_text().splitlines()]
            self.assertEqual(rows[1]["data"]["files"], [p.name for p in files])
            self.assertIn("Claude 7-day usage limit at 92%", paid.call_args.args[2])
            self.assertIn("research lane: ready", paid.call_args.args[2])
            self.assertFalse(list(self.pending.iterdir()))

    @mock.patch.object(step, "_run")
    def test_budget(self, paid):
        """A cache ping or renewal cannot start a turn. An oversized batch cannot dispatch a prefix."""
        with common_claim.terminal_claim("codex", ""):
            self.assertTrue(common.pending_put(watch_idle.PING.format(idle=50, count=1, max=2)))
            self.assertTrue(common.pending_put("Renew: 23 hours with nothing to report.\n"))
            step.turn(self.driver, "", self.reader, "one", wake=delivery.batch)
            for text in ("a" * 400, "b" * 400):
                self.assertTrue(common.pending_put(text))
            with mock.patch.object(history, "LIMIT", 750), self.assertRaisesRegex(step.Pause, "history limit"):
                step.turn(self.driver, "", self.reader, "one", wake=delivery.batch)
            self.assertEqual(len(list(self.pending.glob("*.wake"))), 4)
            paid.assert_not_called()

    def test_waiter_start_time_with_trailing_spaces(self):
        # macOS ps pads lstart, which made status report a live waiter as down.
        Path(common.FD).mkdir()
        Path(common.FD, "waiter.pid").write_text("1 x\nSat Dec 12 07:05:10 2026\n")
        lock = common_claim._lockfile(common.FD + "/waiter.lock", 0)
        self.assertIsNotNone(lock)
        self.addCleanup(os.close, lock)
        args = "bash /conveyor/foreman/waiter.sh"
        with mock.patch.object(common, "_out", side_effect=[
            args, "Sat Dec 12 07:05:10 2026    ",
            args, "Sat Dec 12 07:05:11 2026    ",
        ]):
            self.assertEqual(common_wake.waiter_state(), "listening")
            self.assertIs(common_claim.waiter_matches("1"), False)


if __name__ == "__main__":
    unittest.main()
