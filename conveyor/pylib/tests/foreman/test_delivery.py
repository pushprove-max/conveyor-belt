# SPDX-License-Identifier: Apache-2.0
"""Wake delivery across terminal turns and holder changes."""
import json
import os
import select
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import (
    common,
    common_claim,
    delivery,
    history,
    picker,
    step,
    terminal,
    watch_idle,
    watch_limit,
)
from pylib.tests.foreman.common_fixture import Base


class Delivery(Base):
    def setUp(self):
        super().setUp()
        os.environ.update(XDG_CONFIG_HOME=self.t, XDG_DATA_HOME=self.t, XDG_STATE_HOME=self.t,
                          CONVEYOR_FOREMAN_WATCHERS="exec sleep 120", CONVEYOR_FOREMAN_LOOK="1",
                          CONVEYOR_FOREMAN_ASK="exit 1")
        self.pending = Path(common.PENDING)
        self.driver = mock.Mock(cli="codex")
        self.driver.events = json.loads
        self.reader = mock.Mock(return_value=None)

    def event(self, **request):
        return json.dumps([{"id": "one", "finished": True, "error": False, "text": json.dumps(request)}])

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
            self.assertTrue(select.select([started], [], [], 5)[0], "watcher did not restart")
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
                self.assertTrue(select.select([ready], [], [], 5)[0])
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

        def answer(_):
            self.assertTrue(common.pending_put(second))
            self.assertEqual(Path(common.FD, "last-wake.txt").read_text(), first)
            return ["Yes"], ""

        read, write = os.pipe()
        with os.fdopen(read) as stdin, os.fdopen(write, "w") as writer, mock.patch("sys.stdin", stdin), \
                mock.patch.object(terminal, "_band"), mock.patch.object(picker, "_input", answer), \
                mock.patch.object(picker, "_call", side_effect=["", decision, ruling]), \
                mock.patch.object(picker.run, "MAIN", common.CONVEYOR_MAIN), \
                mock.patch.object(terminal.context, "terminal_text", return_value={"start": "", "state": "", "rules": ""}), \
                common_claim.terminal_claim("codex", "") as sid, delivery.listen(sid) as ready:
            self.assertTrue(common.pending_put(first))

            def finish(request):
                if self.reader.call_count == 2:
                    writer.close()
            self.reader.side_effect = finish
            with self.assertRaises(EOFError):
                terminal._conversation(self.driver, self.reader, {"mark": sid, "nativeId": "one"}, "", {}, None, ready)
        self.assertEqual(self.driver.argv.call_args_list, [mock.call("one")] * 3)
        self.assertIn(first, paid.call_args_list[0].args[2])
        self.assertIn("Yes", paid.call_args_list[1].args[2])
        self.assertIn(second, paid.call_args_list[2].args[2])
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
                watch_limit, "read_limit", return_value='{"seven_day":{"utilization":92,"resets_at":"2030-01-01T00:00:00Z"}}'):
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


if __name__ == "__main__":
    unittest.main()
