# SPDX-License-Identifier: Apache-2.0
"""Native Antigravity lease, wake handoff, Stop settlement and acknowledgement tests."""
# unit: conveyor/pylib/foreman/delivery.py
# unit: conveyor/pylib/foreman/native.py
# unit: hooks/agy-hook.sh
import io
import json
import os
import subprocess
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import common, common_claim, context, native, run, start
from pylib.snapshot import wakes
from pylib.tests.foreman.interactive_fixture import Interactive, limit


class DeliveryNative(Interactive):
    def setUp(self):
        super().setUp()
        self.pending = Path(common.PENDING)

    def _native(self, event, data="", reactive=False):
        env = {"CONVEYOR_FOREMAN_REACTIVE": "1"} if reactive else {}
        with mock.patch.dict(os.environ, env), mock.patch("sys.stdout", new_callable=io.StringIO) as out, \
                mock.patch("sys.stdin", io.StringIO(data)):
            return native.run(event, "s1"), out.getvalue()

    def _deliver_after_4h(self, clock, wake, gap=0):
        own = {}
        self.assertIsNone(common.locked(native._poll, "s1", own))
        clock.return_value = native.current("s1")["activity"] + 4 * 3600
        own["heartbeat"] = clock.return_value
        Path(common.FD, "wait-consumer.json").write_text(json.dumps(own))
        clock.return_value += gap
        self.assertTrue(common.pending_put(wake))
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            self.assertEqual(common.locked(native._poll, "s1", own), 0)
            self.assertEqual(out.getvalue(), wake)
        return own, clock.return_value

    def test_native_lease(self):
        """Stale waits must expire even when background turns replay the last input."""
        Path(common.FD).mkdir()
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), mock.patch.object(native.time, "time") as clock:
            clock.return_value = 100
            self.assertEqual(common_claim.claim("s1"), 0)
            common.locked(native._hook, "PreInvocation", "s1", "hello")
            own = {}
            self.assertIsNone(common.locked(native._poll, "s1", own))
            clock.return_value += 15
            self.assertIsNone(common.locked(native._poll, "s1", own))
            self.assertEqual(own["heartbeat"], 115)
            for age, state in ((59, "ACTIVE"), (60, "DEGRADED"), (5459, "DEGRADED"), (5460, "EXPIRED")):
                clock.return_value = 115 + age
                # A stopped watcher cannot refresh the saved state before a new launch.
                self.assertEqual(start.running("s1"), state != "EXPIRED")
                native.run("tick", "s1")
                self.assertEqual(json.loads(Path(common.FD, "delivery.json").read_text())["state"], state)
            common.locked(native._hook, "PreInvocation", "s1", "hello")
            self.assertEqual(native.current("s1")["activity"], 100)
            common.locked(native._hook, "PreInvocation", "s1", "new input")
            own = {}
            self.assertIsNone(common.locked(native._poll, "s1", own))
            clock.return_value += 4 * 3600
            # Bug caught: evaluate() expired healthy heartbeating leases after 4h of no user input.
            registration = Path(common.FD, "wait-consumer.json")
            own["heartbeat"] = clock.return_value
            registration.write_text(json.dumps(dict(json.loads(registration.read_text()), heartbeat=clock.return_value)))
            self.assertTrue(start.running("s1"))
            self.assertEqual(native.run("tick", "s1"), 0)
            self.assertEqual(native.current("s1")["state"], "ACTIVE")
            self.assertIsNone(common.locked(native._poll, "s1", own))
            # Once the consumer stops heartbeating (>= 60s), the 4h inactivity timeout expires the lease.
            clock.return_value += 60
            self.assertFalse(start.running("s1"))
            self.assertEqual(native.run("tick", "s1"), 1)
            self.assertEqual(native.current("s1")["state"], "EXPIRED")
            self.assertEqual(common.locked(native._poll, "s1", own), 0)

    def test_native_overnight_wake_handoff(self):
        """After 4h without human input, wake handoff stays DEGRADED for tick and lets Stop settle and re-arm."""
        # Bug caught (#3656): evaluate() expired leases immediately when foreman wait exited with "files" after 4h
        # without human input, stopping the watcher and preventing Stop from settling or re-arming foreman wait.
        Path(common.FD).mkdir()
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), mock.patch.object(native.time, "time") as clock:
            clock.return_value = 100
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "hello"}))[0], 0)
            # 14s (<15s heartbeat interval) after the 4h heartbeat, delivery must record the exact delivery timestamp.
            own, delivered_at = self._deliver_after_4h(clock, "overnight wake\n", gap=14)
            saved_hb = json.loads(Path(common.FD, "wait-consumer.json").read_text())["heartbeat"]
            self.assertEqual((own["heartbeat"], saved_hb), (delivered_at, delivered_at))
            # tick during the handoff window stays DEGRADED, returns 0, and leaves activity unchanged.
            clock.return_value = delivered_at + 2
            self.assertEqual(self._native("tick"), (0, "armed\n"))
            self.assertEqual((start.running("s1"), wakes.status(common.FD)["monitoring"]), (True, "running"))
            self.assertEqual((native.current("s1")["state"], native.current("s1")["activity"]), ("DEGRADED", 100))
            # Stop settles the delivered wake, refreshes activity, and re-arms foreman wait.
            clock.return_value = delivered_at + 10
            rc, out = self._native("Stop")
            self.assertEqual((rc, "foreman wait --session s1" in out), (0, True))
            self.assertFalse(list(self.pending.glob("*.wake")))
            settled_at = clock.return_value
            self.assertEqual(native.current("s1")["activity"], settled_at)
            # Replayed PreInvocation without a delivered wake must not refresh activity.
            clock.return_value += 30
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "hello"}))[0], 0)
            self.assertEqual(native.current("s1")["activity"], settled_at)

    def test_native_overnight_wake_tool_and_expiry(self):
        """PostToolUse keeps a long >4h wake turn alive past HANDOFF_GRACE, while an abandoned session still expires."""
        # Bug caught (#3656): PostToolUse must refresh activity on a live wake turn without reviving EXPIRED leases,
        # and an abandoned post-wake session must still expire once HANDOFF_GRACE elapses.
        Path(common.FD).mkdir()
        tool = json.dumps({"tool_input": {"CommandLine": "echo hi"}, "tool_response": "hi"})
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), mock.patch.object(native.time, "time") as clock:
            clock.return_value = 100
            self.assertEqual(common_claim.claim("s1"), 0)
            self._deliver_after_4h(clock, "long turn wake\n")
            clock.return_value += 60
            self.assertEqual(self._native("PostToolUse", tool)[0], 0)
            self.assertEqual(native.current("s1")["activity"], clock.return_value)
            clock.return_value += wakes.HANDOFF_GRACE
            self.assertEqual((self._native("tick")[0], native.current("s1")["state"]), (0, "DEGRADED"))
            rc, out = self._native("Stop")
            self.assertEqual((rc, "foreman wait --session s1" in out), (0, True))
            self.assertFalse(list(self.pending.glob("*.wake")))
            # An abandoned post-wake session stays DEGRADED until HANDOFF_GRACE - 1, then expires at HANDOFF_GRACE.
            abandoned_activity = native.current("s1")["activity"]
            _, abandoned_at = self._deliver_after_4h(clock, "abandoned wake\n")
            clock.return_value = abandoned_at + wakes.HANDOFF_GRACE - 1
            self.assertEqual((self._native("tick")[0], native.current("s1")["state"]), (0, "DEGRADED"))
            clock.return_value = abandoned_at + wakes.HANDOFF_GRACE
            self.assertFalse(start.running("s1"))
            self.assertEqual((self._native("tick")[0], native.current("s1")["state"]), (1, "EXPIRED"))
            # PostToolUse on an already-EXPIRED lease must not refresh activity or revive the lease.
            self.assertEqual(self._native("PostToolUse", tool)[0], 1)
            self.assertEqual((native.current("s1")["state"], native.current("s1")["activity"]), ("EXPIRED", abandoned_activity))

    def test_native_takeover(self):
        """A suspended daemon must not consume a successor's inbox, even after a claim back."""
        Path(common.FD).mkdir()
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
            self.assertEqual(common_claim.claim("s1"), 0)

            def takeover(_):
                self.assertEqual(common_claim.claim("s2"), 0)
                self.assertTrue(common.pending_put("saved\n"))
                self.assertEqual(native.run("tick", "s1"), 1)
                self.assertEqual(common.marked(), "s2")
                self.assertEqual(common_claim.claim("s1"), 0)

            with mock.patch.object(native, "time", wraps=native.time) as timer, mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                timer.sleep.side_effect = takeover
                self.assertEqual(native.run("--session", "s1"), 0)
                self.assertEqual(out.getvalue(), "")
            self.assertEqual([p.read_text() for p in self.pending.glob("*.wake")], ["saved\n"])
            self.assertEqual(common_claim.claim(""), 0)
            self.assertFalse(Path(common.FD, "delivery.json").exists())

    def test_native_ack(self):
        """A delayed tool response cannot settle a new generation or a later wake."""
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), mock.patch("sys.stdout", new_callable=io.StringIO):
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertTrue(common.pending_put("first\n"))
            self.assertEqual(native.run("--session", "s1"), 0)
            self.assertTrue(common.pending_put("second\n"))
            tool = {"tool_input": {"command": native._command(native.current("s1"))}}
            for response in ("started", "first\n"):
                tool["tool_response"] = response
                with mock.patch("sys.stdin", io.StringIO(json.dumps(tool))):
                    self.assertEqual(native.run("PostToolUse", "s1"), 0)
                self.assertEqual(len(list(self.pending.glob("*.wake"))), 2 if response == "started" else 1)
            self.assertEqual(native.run("--session", "s1"), 0)
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertEqual(native.run("--session", "s1"), 0)
            tool["tool_response"] = "second\n"
            common.locked(native._hook, "PostToolUse", "s1", "", tool)
            self.assertEqual([p.read_text() for p in self.pending.glob("*.wake")], ["second\n"])

    def test_native_stop_settles_delivered_wake(self):
        """Mid-turn daemon delivery followed by Stop must settle delivered wakes without printing undelivered ones."""
        # Bug caught (#3617): Stop re-armed foreman wait without calling _settle_delivered, so the replacement
        # daemon immediately re-emitted the same wake and status stayed delivery:missing with pendingCount >= 1.
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertTrue(common.pending_put("mid-turn wake\n"))
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("--session", "s1"), 0)
                self.assertEqual(out.getvalue(), "mid-turn wake\n")
            self.assertEqual(len(list(self.pending.glob("*.wake"))), 1)
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertIn("foreman wait --session s1", out.getvalue())
                self.assertNotIn("mid-turn wake", out.getvalue())
            self.assertFalse(list(self.pending.glob("*.wake")))
            own = {}
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertIsNone(common.locked(native._poll, "s1", own))
                self.assertEqual(out.getvalue(), "")
            status = wakes.status(common.FD)
            self.assertEqual((status["delivery"], status["pendingCount"]), ("armed", 0))
            # Reset repaired while ACTIVE, then verify Stop settles delivered wakes while leaving undelivered ones.
            self.assertEqual(native.run("Stop", "s1"), 0)
            self.assertTrue(common.pending_put("second delivered\n"))
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(common.locked(native._poll, "s1", own), 0)
                self.assertEqual(out.getvalue(), "second delivered\n")
            self.assertTrue(common.pending_put("undelivered wake\n"))
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertIn("foreman wait --session s1", out.getvalue())
                self.assertNotIn("second delivered", out.getvalue())
                self.assertNotIn("undelivered wake", out.getvalue())
            self.assertEqual([p.read_text() for p in self.pending.glob("*.wake")], ["undelivered wake\n"])
            # After a replacement consumer immediately delivers a wake, Stop settles it and re-arms.
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("--session", "s1"), 0)
                self.assertEqual(out.getvalue(), "undelivered wake\n")
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertIn("foreman wait --session s1", out.getvalue())
            self.assertFalse(list(self.pending.glob("*.wake")))

    def test_native_stop_rearms_after_replacement_consumer(self):
        """A replacement consumer that delivers between Stops must reset back-off instead of sticking in DEGRADED."""
        # Bug caught (#3621): Stop left repaired=True across consecutive mid-turn deliveries, so the second Stop
        # refused to re-arm foreman wait and left wakes piling up in DEGRADED.
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
            self.assertEqual(common_claim.claim("s1"), 0)
            for pid, birth, wake in ((101, "t1", "first wake\n"), (102, "t2", "second wake\n")):
                self.assertTrue(common.pending_put(wake))
                with mock.patch("os.getpid", return_value=pid), mock.patch.object(native, "started", return_value=birth), \
                        mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                    self.assertEqual(native.run("--session", "s1"), 0)
                    self.assertEqual(out.getvalue(), wake)
                with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                    self.assertEqual(native.run("Stop", "s1"), 0)
                    self.assertIn("foreman wait --session s1", out.getvalue())
                self.assertFalse(list(self.pending.glob("*.wake")))
            # Even when PostToolUse already settled a replacement consumer's wake, Stop must re-arm for the new consumer.
            self.assertTrue(common.pending_put("acked wake\n"))
            with mock.patch("os.getpid", return_value=103), mock.patch.object(native, "started", return_value="t3"), \
                    mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("--session", "s1"), 0)
                self.assertEqual(out.getvalue(), "acked wake\n")
            tool = {"tool_input": {"CommandLine": native._command(native.current("s1"))}, "tool_response": "acked wake\n"}
            with mock.patch("sys.stdin", io.StringIO(json.dumps(tool))):
                self.assertEqual(native.run("PostToolUse", "s1"), 0)
            self.assertFalse(list(self.pending.glob("*.wake")))
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertIn("foreman wait --session s1", out.getvalue())

    def test_native_stop_backs_off_when_ignored(self):
        """Ignoring Stop without starting a new consumer must back off, recover once a replacement runs, and back off again."""
        # Bug caught (#3621): Stop must back off when ignored, still reset once a replacement consumer runs, and back off again.
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertTrue(common.pending_put("only wake\n"))
            with mock.patch("os.getpid", return_value=201), mock.patch.object(native, "started", return_value="t1"), \
                    mock.patch("sys.stdout", new_callable=io.StringIO):
                self.assertEqual(native.run("--session", "s1"), 0)
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertIn("foreman wait --session s1", out.getvalue())
            # No new consumer ran after the first Stop: the second Stop must stay silent.
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertEqual(out.getvalue(), "")
            # Once a replacement consumer runs after back-off, Stop must re-arm and back off again if ignored.
            self.assertTrue(common.pending_put("recovered wake\n"))
            with mock.patch("os.getpid", return_value=202), mock.patch.object(native, "started", return_value="t2"), \
                    mock.patch("sys.stdout", new_callable=io.StringIO):
                self.assertEqual(native.run("--session", "s1"), 0)
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertIn("foreman wait --session s1", out.getvalue())
            self.assertFalse(list(self.pending.glob("*.wake")))
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("Stop", "s1"), 0)
                self.assertEqual(out.getvalue(), "")

    def test_native_ack_command_line(self):
        """PostToolUse must acknowledge Antigravity run_command payloads that pass CommandLine."""
        # Bug caught (#3621): _ack() only checked tool_input.command, so Antigravity CommandLine payloads never settled.
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), mock.patch("sys.stdout", new_callable=io.StringIO):
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertTrue(common.pending_put("agy wake\n"))
            self.assertEqual(native.run("--session", "s1"), 0)
            cmd = native._command(native.current("s1"))
            for bad in ({"tool_input": None, "tool_response": "agy wake\n"},
                        {"tool_input": {"CommandLine": "other"}, "tool_response": "agy wake\n"}):
                with mock.patch("sys.stdin", io.StringIO(json.dumps(bad))):
                    self.assertEqual(native.run("PostToolUse", "s1"), 0)
                self.assertEqual(len(list(self.pending.glob("*.wake"))), 1)
            tool = {"tool_input": {"CommandLine": cmd}, "tool_response": "agy wake\n"}
            with mock.patch("sys.stdin", io.StringIO(json.dumps(tool))):
                self.assertEqual(native.run("PostToolUse", "s1"), 0)
            self.assertFalse(list(self.pending.glob("*.wake")))

    def _run_daemon_wake(self, pid, birth, wake):
        self.assertTrue(common.pending_put(wake))
        with mock.patch("os.getpid", return_value=pid), mock.patch.object(native, "started", return_value=birth), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            self.assertEqual(native.run("--session", "s1"), 0)
            self.assertEqual(out.getvalue(), wake)

    def test_native_reactive_wake_after_stop_rearm(self):
        """Reactive Stop after a Stop re-arm settles daemon #2's wake, re-arms once, and backs off when ignored."""
        # Bug caught (#3726): Stop continuation turns with continuationActive=True dropped reactive settlement and
        # re-arming when daemon #2 exited with a wake right after Stop #1; ignoring re-arm must still back off.
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
            self.assertEqual(common_claim.claim("s1"), 0)
            Path(common.FD, "delivery.json").unlink()
            self.assertEqual(self._native("Stop", reactive=True), (0, ""))
            self.assertIsNone(native.current("s1"))
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "first"}))[0], 0)
            self._run_daemon_wake(301, "t1", "wake one\n")
            rc, out = self._native("Stop")
            self.assertEqual((rc, "foreman wait --session s1" in out), (0, True))
            self.assertFalse(list(self.pending.glob("*.wake")))
            # With no new consumer and no unsettled wake, reactive Stop must stay silent (infinite-loop guard).
            self.assertEqual(self._native("Stop", reactive=True), (0, ""))
            # Daemon #2 starts after Stop #1 and exits with a wake; reactive Stop settles and re-arms once.
            self._run_daemon_wake(302, "t2", "wake two\n")
            self.assertEqual(len(list(self.pending.glob("*.wake"))), 1)
            rc, out = self._native("Stop", reactive=True)
            self.assertEqual((rc, "foreman wait --session s1" in out), (0, True))
            self.assertNotIn("wake two", out)
            self.assertFalse(list(self.pending.glob("*.wake")))
            # A wake arriving after daemon #2 exited stays pending until the new daemon starts and does not loop Stop.
            self.assertTrue(common.pending_put("post-exit wake\n"))
            self.assertEqual(self._native("Stop", reactive=True), (0, ""))
            self.assertEqual([p.read_text() for p in self.pending.glob("*.wake")], ["post-exit wake\n"])
            # If PostToolUse already settled daemon #3's wake, reactive Stop still re-arms once for daemon #3.
            self.assertTrue(common.pending_put("wake three\n"))
            with mock.patch("os.getpid", return_value=303), mock.patch.object(native, "started", return_value="t3"), \
                    mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                self.assertEqual(native.run("--session", "s1"), 0)
                batch_out = out.getvalue()
            self.assertIn("post-exit wake\n", batch_out)
            self.assertIn("wake three\n", batch_out)
            tool = {"tool_input": {"CommandLine": native._command(native.current("s1"))}, "tool_response": batch_out}
            self.assertEqual(self._native("PostToolUse", json.dumps(tool))[0], 0)
            self.assertFalse(list(self.pending.glob("*.wake")))
            rc, out = self._native("Stop", reactive=True)
            self.assertEqual((rc, "foreman wait --session s1" in out), (0, True))
            self.assertEqual(self._native("Stop", reactive=True), (0, ""))
            # Reactive Stop must stay silent on ACTIVE and EXPIRED leases.
            with mock.patch.object(native.time, "time", return_value=100):
                self.assertIsNone(common.locked(native._poll, "s1", {}))
                self.assertEqual(wakes.status(common.FD, now=100)["delivery"], "armed")
                self.assertEqual(self._native("Stop", reactive=True), (0, ""))
            with mock.patch.object(native.time, "time", return_value=100 + 60 + 90 * 60):
                self.assertEqual(self._native("Stop", reactive=True), (1, ""))

    def test_native_reactive_preinvocation(self):
        """Reactive PreInvocation acts only on an unsettled wake batch without creating a lease or refreshing activity."""
        # Bug caught (#3726): reactive PreInvocation must settle delivered wakes and re-arm without starting a lease,
        # bumping activity on replayed prompts, or bypassing Stop back-off when nothing is unsettled.
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), mock.patch.object(native.time, "time") as clock:
            clock.return_value = 100
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertTrue(context.record_owner_rules("s1", context.owner_rules_text()))
            Path(common.FD, "delivery.json").unlink()
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "stale"}), reactive=True), (0, ""))
            self.assertIsNone(native.current("s1"))
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "first"}))[0], 0)
            clock.return_value = 200
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "changed"}), reactive=True), (0, ""))
            self.assertEqual(native.current("s1")["activity"], 100)
            # Daemon delivers wake at t=210; reactive PreInvocation settles it, drains any post-exit wake, and re-arms.
            clock.return_value = 210
            self._run_daemon_wake(401, "t1", "delivered wake\n")
            self.assertTrue(common.pending_put("after exit\n"))
            rc, out = self._native("PreInvocation", json.dumps({"prompt": "changed"}), reactive=True)
            self.assertEqual(rc, 0)
            self.assertNotIn("delivered wake", out)
            self.assertIn("after exit", out)
            self.assertIn("foreman wait --session s1", out)
            self.assertFalse(list(self.pending.glob("*.wake")))
            self.assertEqual(native.current("s1")["activity"], 210)
            # Once settled, another reactive PreInvocation does nothing even when repaired is set.
            self.assertEqual(self._native("Stop")[0], 0)
            clock.return_value = 250
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "changed"}), reactive=True), (0, ""))
            self.assertEqual(native.current("s1")["activity"], 210)
            # EXPIRED lease stays silent on reactive PreInvocation even if a wake file remains pending.
            self._run_daemon_wake(402, "t2", "expired wake\n")
            clock.return_value = 250 + 60 + 90 * 60
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "changed"}), reactive=True), (1, ""))
            self.assertEqual([p.read_text() for p in self.pending.glob("*.wake")], ["expired wake\n"])

    def test_native_reactive_preinvocation_sends_changed_owner_rules_once(self):
        # Bug caught (#4979 E1): reactive PreInvocation bypassed words, so an ACTIVE Antigravity Foreman missed
        # updated owner-rules.md until the next user prompt.
        fhere = self.t + "/engine"
        os.makedirs(fhere, exist_ok=True)
        rules_path = Path(fhere, "owner-rules.md")
        rules_path.write_text("# Owner rules A\n", encoding="utf-8")
        with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"), \
                mock.patch.object(common, "FHERE", fhere), \
                mock.patch.object(native.time, "time") as clock:
            clock.return_value = 100
            self.assertEqual(common_claim.claim("s1"), 0)
            self.assertTrue(context.record_owner_rules("s1", context.owner_rules_text()))
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "first"}))[0], 0)
            # Unchanged text prints nothing, then update owner-rules.md to B.
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "first"}), reactive=True), (0, ""))
            rules_path.write_text("# Owner rules B\n", encoding="utf-8")
            rc, out = self._native("PreInvocation", json.dumps({"prompt": "first"}), reactive=True)
            self.assertEqual(rc, 0)
            self.assertTrue(out.startswith(context.OWNER_RULES_REPLACED))
            self.assertIn("# Owner rules B", out)
            self.assertEqual(self._native("PreInvocation", json.dumps({"prompt": "first"}), reactive=True), (0, ""))

    def test_agy_hook_reactive_background_exit(self):
        """Installed agy-hook.sh settles and re-arms on reactive turns without injecting words or touching subagents."""
        # Bug caught (#3726): agy-hook.sh dropped PreInvocation (invocationNum > 0) and Stop (continuationActive=True)
        # after a Stop re-arm, leaving pending/*.wake stuck and foreman wait dead for 30 minutes.
        self.interactive_engine()
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)

        # Only the installed hook exercises stdin jq guards and event routing together.
        def hook(event, sid="s1", root="", **fields):
            payload = dict(conversationId=sid, cwd=common.CONVEYOR_MAIN, transcriptPath="", **fields)
            return json.loads(subprocess.check_output([launcher, event], input=json.dumps(payload),
                                                      env=dict(os.environ, ANTIGRAVITY_ROOT_CONVERSATION_ID=root),
                                                      cwd=self.t, text=True, timeout=limit(30)))

        start_reply = hook("SessionStart", root="s1", rootConversationId="s1")
        start_msg = start_reply["injectSteps"][0]["systemMessage"]["systemMessage"]
        if "did not fit in this start" in start_msg:
            # Overflowed SessionStart marks owner-rules pending; first reactive turn delivers it once without words.
            first = hook("PreInvocation", invocationNum=1)
            msg = first["injectSteps"][0]["systemMessage"]["systemMessage"]
            self.assertTrue(msg.startswith(context.OWNER_RULES_REPLACED))
            self.assertNotIn("This session is now the Foreman", msg)
        self.assertEqual(hook("PreInvocation", invocationNum=1), {})
        hook("PreInvocation", invocationNum=0, lastUserInput="hello")
        stop = {"continuationActive": False, "terminationReason": "NO_TOOL_CALL"}
        stop_cont = {"continuationActive": True, "terminationReason": "NO_TOOL_CALL"}

        # Stop #1 re-arms after daemon #1 exits with a wake; daemon #2 exits with a wake; reactive PreInvocation settles.
        self._run_daemon_wake(501, "t1", "wake one\n")
        repair = hook("Stop", **stop)
        self.assertEqual(repair["decision"], "continue")
        self.assertFalse(list(self.pending.glob("*.wake")))
        self._run_daemon_wake(502, "t2", "wake two\n")
        # Subagents and invalid invocationNum values must be ignored even while a wake is unsettled.
        for signal in ({"sid": "child", "root": "s1"},
                       {"sid": "s1", "parentConversationId": "parent"},
                       {"sid": "s1", "rootConversationId": "parent"}):
            self.assertEqual(hook("PreInvocation", invocationNum=1, **signal), {})
            self.assertEqual(hook("Stop", **stop_cont, **signal), {"decision": ""})
        for bad in (-1, 1.5, "1", None):
            self.assertEqual(hook("PreInvocation", invocationNum=bad), {})
        self.assertEqual(len(list(self.pending.glob("*.wake"))), 1)
        reply = hook("PreInvocation", invocationNum=1, lastUserInput="hello")
        message = reply["injectSteps"][0]["systemMessage"]["systemMessage"]
        self.assertIn("foreman wait --session s1", message)
        self.assertNotIn("wake two", message)
        self.assertNotIn("This session is now the Foreman", message)
        self.assertFalse(list(self.pending.glob("*.wake")))
        self.assertEqual(hook("PreInvocation", invocationNum=2, lastUserInput="hello"), {})

        # Without PreInvocation, Stop with continuationActive=True settles daemon #3's wake, continues once, then stops.
        self._run_daemon_wake(503, "t3", "wake three\n")
        for reason in ("CANCELLED", "ERROR"):
            self.assertEqual(hook("Stop", continuationActive=True, terminationReason=reason), {"decision": ""})
        self.assertEqual(hook("Stop", continuationActive="yes", terminationReason="NO_TOOL_CALL"), {"decision": ""})
        self.assertEqual(len(list(self.pending.glob("*.wake"))), 1)
        repair = hook("Stop", **stop_cont)
        self.assertEqual(repair["decision"], "continue")
        self.assertIn("foreman wait --session s1", repair["reason"])
        self.assertFalse(list(self.pending.glob("*.wake")))
        self.assertEqual(hook("Stop", **stop_cont), {"decision": ""})

    def test_displaced_claude_does_not_steal_native_lease(self):
        # Bug caught (#3778): _notice() skipped start.running(holder) and stole an active/degraded Antigravity lease
        # during worker restart, and _reclaim() no-oped when an expired holder had no waiter.pid entry.
        Path(common.FD).mkdir()
        self.addCleanup(common_claim._waiter_stop, "")
        os.environ.update(HOME=self.t, CLAUDE_CONFIG_DIR=self.t, CONVEYOR_MAIN=common.CONVEYOR_MAIN,
                          CONVEYOR_FOREMAN_DIR=common.FD, CONVEYOR_FOREMAN_SESSION_PID=str(os.getpid()))
        with mock.patch.object(start.time, "time") as clock:
            clock.return_value = 100
            self.assertEqual(common_claim.claim("old"), 0)
            with mock.patch.dict(os.environ, CONVEYOR_INTERACTIVE_CLI="agy"):
                self.assertEqual(common_claim.claim("s1"), 0)
                common.locked(native._hook, "PreInvocation", "s1", "hello")
                own = {}
                self.assertIsNone(common.locked(native._poll, "s1", own))
            delivery = Path(common.FD, "delivery.json")
            self.assertTrue(delivery.is_file())
            with mock.patch.object(start, "inmain", return_value=True), mock.patch.object(run, "say") as say, \
                    mock.patch.multiple(run, SID="old", WORDS=True):
                # ACTIVE Antigravity lease: displaced Claude session warns once and does not steal.
                clock.return_value = 115
                self.assertEqual(wakes.status(common.FD, 115)["delivery"], "armed")
                self.assertEqual(start.words(), 0)
                self.assertEqual(common.marked(), "s1")
                self.assertTrue(delivery.is_file())
                say.assert_called_once()
                self.assertIn("live session s1", say.call_args.args[0]["hookSpecificOutput"]["additionalContext"])
                # DEGRADED lease during worker restart (consumer stopped < 90m+60s): still no steal or repeat warning.
                clock.return_value = 100 + 60
                self.assertEqual((wakes.status(common.FD, 160)["monitoring"], wakes.status(common.FD, 160)["delivery"]),
                                 ("running", "missing"))
                self.assertEqual(start.words(), 0)
                self.assertEqual(common.marked(), "s1")
                self.assertTrue(delivery.is_file())
                say.assert_called_once()
                # Malformed non-empty waiter.pid is still rejected even after the lease expires.
                clock.return_value = 100 + 4 * 3600
                self.assertEqual(wakes.status(common.FD, clock.return_value)["monitoring"], "expired")
                waiter = Path(common.FD, "waiter.pid")
                waiter.write_text("99999999 0 bad s1\n")
                self.assertEqual(start.words(), 0)
                self.assertEqual(common.marked(), "s1")
                self.assertTrue(delivery.is_file())
                say.assert_called_once()
                # Once EXPIRED with no waiter.pid, reclaim cleanly, unlink delivery.json, and emit notice.
                waiter.unlink()
                self.assertEqual(start.words(), 0)
                self.assertEqual(common.marked(), "old")
                self.assertFalse(delivery.exists())
                self.assertTrue(start.running("old"))
                self.assertEqual(say.call_count, 2)
                notice = say.call_args.args[0]["hookSpecificOutput"]
                self.assertEqual(notice["hookEventName"], "UserPromptSubmit")
                self.assertIn("ended session s1", notice["additionalContext"])
                self.assertIn("watchers restarted", notice["additionalContext"])


if __name__ == "__main__":
    unittest.main()
