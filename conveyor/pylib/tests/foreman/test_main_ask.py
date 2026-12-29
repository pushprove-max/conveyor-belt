# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/main.py: ask planissues --mockup (AskPlanMockup, issue 2771) and ask release-run skip (AskReleaseSkip),
split from test_main.py to keep it under the 1000-line size limit."""
# unit: conveyor/pylib/foreman/main.py
import io
import os
import unittest
from unittest import mock

from pylib.foreman import common, main

PROC = os.path.join(common.FHERE, "procedures.md")


class AskPlanMockup(unittest.TestCase):
    """foreman.sh ask <project> planissues <plan> --mockup <file> (issue 2771): the mockup is a file of the Foreman's
    machine, so the ask sends it on stdin (ASK_IN) and the command reads `-`, as `ask <project> mockup` does. Bug it
    catches: the path was passed on to a project run over ssh, where the file is not, and the filing was refused."""

    def ask(self, *rest):
        calls, err = [], io.StringIO()
        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(main.common_filing, "ask", side_effect=lambda *a, **k: calls.append((a, k)) or (0, "")), \
                mock.patch("sys.stderr", err):
            rc = main.ask_cmd(["alpha", *rest])
        return rc, calls, err.getvalue()

    def test_local_mockup_goes_on_stdin(self):
        rc, calls, _ = self.ask("planissues", "plan.md", "--mockup", PROC, "One", "body")
        self.assertEqual((rc, calls), (0, [(("alpha", "/main", "planissues", "plan.md", "--mockup", "-", "One", "body"),
                                            {"envs": {"ASK_IN": PROC}})]), "ask planissues --mockup <a local file>")

    def test_missing_mockup_files_nothing(self):
        # Bug it catches: a mockup path the Foreman's machine cannot read was sent on, so the refusal came from the
        # build machine with no word of whose machine lacks it.
        gone = PROC + ".none.html"  # beside procedures.md in the plugin, never there
        rc, calls, err = self.ask("planissues", "plan.md", "--mockup", gone, "One", "body")
        self.assertEqual((rc, calls), (1, []), f"ask planissues --mockup {gone}")
        self.assertIn(f"the mockup {gone} is not a file that can be read: nothing filed", err)


class AskRelease(unittest.TestCase):
    def test_release_on_another_machine_sends_the_answers_first(self):
        # Bug it catches: the owner's yes stayed on the Foreman's machine, so the release on the build machine refused.
        for host, action in (("build.example.com", "release"), ("build.example.com", "now"), ("", "release")):
            with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                    mock.patch.object(common, "host_ssh", return_value=host), \
                    mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_ASK": ""}), \
                    mock.patch.object(common, "_limited", return_value=(0, "")) as run:
                self.assertEqual(main.ask_cmd(["alpha", "control", action, "5"]), 0)
            commands = [call.args[0] for call in run.call_args_list]
            self.assertEqual(len(commands), 2 if host else 1)
            if host:
                self.assertEqual(commands[0][-2:], ["auto", "send"])
            self.assertTrue(commands[-1][-1].endswith(f" control {action} 5"))

    def test_failed_send_stops_release_before_it_reads_stale_answers(self):
        with mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_ASK": ""}), \
                mock.patch.object(common, "_limited", return_value=(1, "send failed")) as run:
            result = common.ask("alpha", "/remote/alpha", "control", "release", "5", host="build.example.com", merge=True)
        self.assertEqual(result, (1, "send failed"))
        run.assert_called_once()
        self.assertEqual(run.call_args.args[0][-2:], ["auto", "send"])


class AskTimeout(unittest.TestCase):
    def test_retry_stopped_at_limit_was_silent(self):
        err = io.StringIO()
        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(common, "host_ssh", return_value=""), \
                mock.patch.object(common, "ask_line", return_value="exec sleep 30"), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "0.1", "CONVEYOR_FOREMAN_ASK": ""}), \
                mock.patch("sys.stderr", err):
            rc = main.ask_cmd(["alpha", "retry", "7", "--usd", "88"])
        self.assertEqual(rc, 124)
        self.assertIn("retry was stopped at its 0.1-second limit", err.getvalue())


class AskReleaseSkip(unittest.TestCase):
    """foreman.sh ask <project> release-run skip ... (self-heals he52cc4a0b527): release-run skip waits until the
    detached release finishes, so ask_cmd must run it with no ask time limit rather than the 45-second default."""

    def test_release_skip_has_no_ask_limit(self):
        # Bug it catches (E1): ask_cmd routed `release-run skip` through common_filing.ask with default ASK_LIMIT 45,
        # stopping a slow release at 45 s (exit 124) instead of waiting for the tag address or refusal.
        seen = []

        def fake_limited(argv, limit=None, merge=False, env=None, err=None, infile=None, inherit=False):
            seen.append((argv, limit, err, inherit))
            return 0, ""

        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(common, "host_ssh", return_value=""), \
                mock.patch.object(common, "_limited", side_effect=fake_limited), \
                mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("ASK_LIMIT", None)
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)
            rc = main.ask_cmd(["alpha", "release-run", "skip", "1.2.3", "--by", "owner"])
            self.assertEqual(rc, 0)
            self.assertEqual(len(seen), 1)
            argv, limit, err, inherit = seen[0]
            self.assertIsNone(limit, f"release-run skip got ask limit {limit!r}")
            self.assertIs(err, common.INHERIT)
            self.assertTrue(inherit)
            self.assertIn("release-run skip 1.2.3 --by owner", argv[-1])

            # An ASK_LIMIT in the environment still does not cut off release-run skip.
            seen.clear()
            os.environ["ASK_LIMIT"] = "45"
            rc = main.ask_cmd(["alpha", "release-run", "skip", "1.2.3", "--by", "owner"])
            self.assertEqual((rc, seen[0][1]), (0, None))

            # Another non-filing ask still keeps the default 45-second limit.
            seen.clear()
            os.environ.pop("ASK_LIMIT", None)
            rc = main.ask_cmd(["alpha", "health"])
            self.assertEqual((rc, seen[0][1]), (0, 45))


if __name__ == "__main__":
    unittest.main()
