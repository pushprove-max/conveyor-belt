# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/foreman/terminal.py
"""Chat paste and cancel tests split from test_common_terminal.py to keep both files under the size limit."""
import io
import os
import unittest
from contextlib import nullcontext
from unittest import mock

from pylib.foreman import common, context, live, main, run, start, step, terminal
from pylib.tests.foreman.common_fixture import Base


class TerminalChat(Base):
    def setUp(self):
        super().setUp()
        self.host({})
        os.environ.update(
            CLAUDE_CONFIG_DIR=self.t,
            XDG_STATE_HOME=self.t,
            XDG_DATA_HOME=self.t,
            XDG_CONFIG_HOME=self.t,
            CONVEYOR_HOOK_FIRE_LOG=self.t + "/fires",
            CONVEYOR_LEDGER=self.t + "/decisions.jsonl",
        )
        self.driver = mock.Mock(cli="codex")
        self.driver.exists.return_value = True
        self.driver.argv.side_effect = lambda native: [native]
        self.reader = mock.Mock(return_value=None)
        self.output = io.StringIO()
        real_shell = context._sh

        def local(argv, merge=False):
            return real_shell(argv, merge) if argv[0] == "python3" else (0, "")

        for patch in (
            mock.patch.dict(terminal.DRIVERS, {"codex": lambda path, tokens: (self.driver, self.reader)}),
            mock.patch.object(start, "board_open", return_value="Board unavailable"),
            mock.patch.object(context, "_sh", side_effect=local),
            mock.patch.object(context, "ask", return_value=(0, "")),
            mock.patch.object(live, "ask", return_value=(255, "")),
            mock.patch.object(run, "MAIN", common.CONVEYOR_MAIN),
            mock.patch.object(main, "_launch_ok", return_value="codex"),
            mock.patch("sys.stdout", self.output),
            mock.patch("sys.stderr", self.output),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def test_multiline_bracketed_paste_is_one_turn(self):
        """Bug (#4513 D3): bracketed multiline paste must be delivered to step.turn as one owner turn."""
        owners = []
        prompts = iter(["\x1b[200~line 1", "line 2", "line 3\x1b[201~", EOFError()])

        def fake_input(*args):
            value = next(prompts)
            if isinstance(value, BaseException):
                raise value
            return value

        def fake_turn(*args, **kwargs):
            owners.append(kwargs.get("owner"))

        with mock.patch.object(terminal, "_band"), \
                mock.patch.object(step, "turn", side_effect=fake_turn), \
                mock.patch("builtins.input", side_effect=fake_input), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext()):
            self.assertEqual(main.launch(["--cli", "codex"]), 0, self.output.getvalue())
        self.assertEqual(owners, ["line 1\nline 2\nline 3"])

    def test_keyboard_interrupt_cancels_without_exiting(self):
        """Bug (#4513 D3 / E4): KeyboardInterrupt at _health, _band, _prompt, context refresh, or step.turn must not exit."""
        events = []
        healths = iter([KeyboardInterrupt()])
        bands = iter([KeyboardInterrupt()])
        prompts = iter([KeyboardInterrupt(), "go", "/clear", "after", EOFError()])
        turns = iter([KeyboardInterrupt()])
        refreshes = iter([None, KeyboardInterrupt(), KeyboardInterrupt(), None])
        real_ctx = terminal.context.terminal_text

        def fake_health(sid):
            events.append(("health",))
            err = next(healths, None)
            if err is not None:
                raise err

        def fake_band():
            events.append(("band",))
            err = next(bands, None)
            if err is not None:
                raise err

        def fake_input(*args):
            events.append(("input",))
            value = next(prompts)
            if isinstance(value, BaseException):
                raise value
            return value

        def fake_turn(*args, **kwargs):
            events.append(("turn", kwargs.get("owner")))
            err = next(turns, None)
            if err is not None:
                raise err

        def fake_ctx(checks):
            err = next(refreshes, None)
            if err is not None:
                events.append(("ctx-int",))
                raise err
            return real_ctx(checks)

        with mock.patch.object(common, "report_term_state", side_effect=lambda s, d="": events.append(("state", s))), \
                mock.patch.object(terminal, "_health", side_effect=fake_health), \
                mock.patch.object(terminal, "_band", side_effect=fake_band), \
                mock.patch.object(terminal.context, "terminal_text", side_effect=fake_ctx), \
                mock.patch.object(terminal.select, "select", side_effect=lambda r, w, x, t: ([r[0]], [], [])), \
                mock.patch.object(step, "turn", side_effect=fake_turn), \
                mock.patch("builtins.input", side_effect=fake_input), \
                mock.patch.object(terminal.delivery, "listen", return_value=nullcontext(object())):
            self.assertEqual(main.launch(["--cli", "codex"]), 0, self.output.getvalue())
        self.assertEqual(events, [
            ("health",),
            ("health",),
            ("band",),
            ("health",),
            ("band",),
            ("state", "idle"),
            ("input",),
            ("state", "clear"),
            ("health",),
            ("band",),
            ("state", "idle"),
            ("input",),
            ("state", "clear"),
            ("ctx-int",),
            ("health",),
            ("band",),
            ("state", "idle"),
            ("input",),
            ("state", "clear"),
            ("ctx-int",),
            ("health",),
            ("band",),
            ("state", "idle"),
            ("input",),
            ("state", "clear"),
            ("state", "working"),
            ("turn", "after"),
            ("state", "clear"),
            ("health",),
            ("band",),
            ("state", "idle"),
            ("input",),
            ("state", "clear"),
        ])


if __name__ == "__main__":
    unittest.main()
