# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/idle_fresh.py, which idle-fresh.sh runs: the order it reads the wakes and the idle records in. Run by
conveyor/unit/unit.sh when idle_fresh.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import contextlib
import io
import json
import locale
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import idle, idle_fresh

# Repos whose code-point order (upper case first) differs from a language locale's collation.
REPOS = ["alpha", "Zeta", "beta", "a-b", "_x", "9z", "Beta"]


def langlocale():
    """An installed locale whose collation is not the C one, or None."""
    for name in ("en_US.utf8", "en_US.UTF-8", "C.UTF-8"):
        try:
            locale.setlocale(locale.LC_COLLATE, name)
        except locale.Error:
            continue
        if sorted(REPOS, key=locale.strxfrm) != sorted(REPOS):
            return name
    return None


class Collated(unittest.TestCase):
    def setUp(self):
        saved_env = os.environ.get("LC_ALL")
        saved = locale.setlocale(locale.LC_COLLATE)

        def restore():
            locale.setlocale(locale.LC_COLLATE, saved)
            if saved_env is None:
                os.environ.pop("LC_ALL", None)
            else:
                os.environ["LC_ALL"] = saved_env
        self.addCleanup(restore)

    def sort_u(self, xs):
        """The order of the old bash's `sort -u` under the same environment."""
        r = subprocess.run(["sort", "-u"], input="".join(f"{x}\n" for x in xs), capture_output=True, text=True,
                           check=True)
        return r.stdout.splitlines()

    def test_repos_in_the_order_of_sort_under_the_locale(self):
        # Bug it catches: the port sorted the idle repos by code point, so under en_US the record read last (whose idle
        # line goes now, the others held back) was not the one bash's `sort -u` read last: with alpha and Zeta idle,
        # bash relays Zeta's line and Python relayed alpha's.
        name = langlocale()
        if name is None:
            self.skipTest("no installed locale with a collation that differs from C")
        os.environ["LC_ALL"] = name
        self.assertEqual(idle_fresh.collated(set(REPOS)), self.sort_u(REPOS), f"LC_ALL={name}, repos {REPOS}")
        self.assertNotEqual(idle_fresh.collated(REPOS), sorted(REPOS), f"LC_ALL={name}: the case cannot fail")

    def test_c_locale_and_one_not_installed_sort_by_code_point(self):
        # Bug it catches: a locale named but not installed stopping the run (locale.Error), where bash and sort fall
        # back to the C order.
        for name in ("C", "xx_NOPE.utf8"):
            with self.subTest(LC_ALL=name):
                os.environ["LC_ALL"] = name
                self.assertEqual(idle_fresh.collated(REPOS), sorted(REPOS), f"LC_ALL={name}, repos {REPOS}")
                self.assertEqual(idle_fresh.collated(REPOS), self.sort_u(REPOS), f"LC_ALL={name}, repos {REPOS}")
                self.assertEqual(idle_fresh.collated([]), [], f"LC_ALL={name}, no repos")

    def test_main_relays_the_idle_line_sort_reads_last(self):
        # Bug it catches: main() (not collated() alone) listing the wakes or reading the idle repos by code point, so
        # under en_US, with alpha and Zeta idle, it relays alpha's line and holds back Zeta's, where bash relays Zeta's,
        # and prints the wakes out of the glob's order.
        name = langlocale()
        if name is None:
            self.skipTest("no installed locale with a collation that differs from C")
        os.environ["LC_ALL"] = name
        repos = self.sort_u(["alpha", "Zeta"])
        self.assertNotEqual(repos, sorted(repos), f"LC_ALL={name}: the case cannot fail")
        pend = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, pend, True)
        wakes = [pend + "/a.wake", pend + "/B.wake"]
        self.assertNotEqual(self.sort_u(wakes), sorted(wakes), f"LC_ALL={name}: the wake order cannot fail")
        tail = ": " + idle.IDLETEXT
        with open(wakes[0], "w", encoding="utf-8") as f:
            f.write(f"Conveyor: alpha: idle | Zeta: idle\nalpha{tail}\nZeta{tail}\n")
        with open(wakes[1], "w", encoding="utf-8") as f:
            f.write("Conveyor: other: ready\nother: a card is ready\n")
        saved_fd = os.dup(7) if fd_open(7) else None  # main() closes fd 7 (the waiter's lock): given back after

        def give_back():
            if saved_fd is not None:
                os.dup2(saved_fd, 7)
                os.close(saved_fd)
        self.addCleanup(give_back)
        out = io.StringIO()
        with mock.patch.object(idle_fresh.common, "PENDING", pend), \
                mock.patch.object(idle_fresh.common, "init", lambda: None), \
                mock.patch.object(idle_fresh, "busy", lambda r, held: (1, idle.IDLETEXT)), contextlib.redirect_stdout(out):
            self.assertEqual(idle_fresh.main(), 0)
        self.assertEqual(out.getvalue().splitlines(), self.sort_u(wakes) + ["0"], f"LC_ALL={name}: wakes listed")
        with open(wakes[0], encoding="utf-8") as f:
            kept = f.read()
        later = [n for n in os.listdir(pend) if n.endswith(".later")]
        self.assertEqual(len(later), 1, f"LC_ALL={name}: held-back files {later}")
        with open(pend + "/" + later[0], encoding="utf-8") as f:
            held = f.read()
        # Bash's `sort -u` reads Zeta last: its line goes now, alpha's is held back.
        self.assertEqual(kept, f"Conveyor: {repos[1]}: idle\n{repos[1]}{tail}\n", f"LC_ALL={name}: the wake relayed")
        self.assertEqual(held, f"Conveyor: {repos[0]}: idle\n{repos[0]}{tail}\n", f"LC_ALL={name}: the line held back")


class Paused(unittest.TestCase):
    def test_stale_control_refresh_stays_on_live_snapshot(self):
        common = idle_fresh.common
        # A slow kept read used to time out before it could request the refresh.
        def read(cmd, limit, *args, **kw):
            if limit < 25:
                return 124, ""
            return (0, '{"belt":[{"card":"c1"}]}') if cmd.endswith("--fresh") else (0, '{"controlNewer":true}')

        with mock.patch.dict(os.environ, CONVEYOR_FOREMAN_ASK=""), \
                mock.patch.object(common, "recmain", return_value="/remote/main"), \
                mock.patch.object(common, "askrun", side_effect=read) as run:
            idle_fresh.busy("example", set())
        self.assertEqual([call.args[0].split('bash "$e" ')[-1] for call in run.call_args_list],
                         ["snapshot --live", "snapshot --live --fresh"])

    def test_a_paused_line_no_longer_true_is_taken_out(self):
        # Issue 3131. Bug it catches: only "Conveyor is idle: ..." read as an idle line, so a pending "paused: 1
        # released card(s) wait" went to the Foreman after `control resume` had put the card on the belt, or after a
        # second card was released; the same pause read now keeps it.
        card = {"held": False, "rule": None, "waitsFor": []}

        def now(**top):
            return json.dumps({"belt": [], "queue": {"next": [], "order": [], "cards": [dict(card, card="r1")]}, "control": {"mode": "pause"},
                               "recordsNewer": False, "controlNewer": False, **top})
        line = "acme: " + idle.PAUSED.format(1)
        pend = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, pend, True)
        for name, snap, kept in [("the same pause", now(), True),
                                 ("a second card released since", now(queue={"next": [], "order": [], "cards": [dict(card, card="r1"), dict(card, card="r2")]}), False),
                                 ("resumed, the card on the belt", now(belt=[{"card": "r1"}], control={"mode": "run"}), False)]:
            w = f"{pend}/w.wake"
            with open(w, "w", encoding="utf-8") as f:
                f.write(f"Conveyor: acme: idle\n{line}\n")
            with mock.patch.object(idle_fresh.common, "recmain", lambda r: "/m"), \
                    mock.patch.object(idle_fresh.common, "ask", lambda *a, snap=snap, **k: (0, snap)):
                gone, later = idle_fresh.readall(idle_fresh.idlerepos([w]), set())
                n = idle_fresh.takeout([w], gone)
            with self.subTest(snapshot=name):
                self.assertEqual((os.path.exists(w), n, later), (kept, 0 if kept else 1, []), f"{name}: gone {gone}")

    def test_the_waiter_pattern_matches_each_form(self):
        # Issue 3131. Bug it catches: pending_run (lib.sh) reads IDLERE with grep -E; a pattern that grep does not
        # read as idle.py's re does would relay a paused line that no fresh check read, or hold back other wakes.
        # The held line (#3233) too: unmatched, idle_fresh.py never checked it again and a release since was relayed as idle.
        lines = ["acme: " + idle.IDLETEXT, "acme: " + idle.PAUSED.format(12), "acme: " + idle.HELD.format(2, "c1-acme-0, #12"),
                 "acme: " + idle.PAUSEDHELD.format(3, 1, "#12"), "acme: paused: x released card(s) wait", "acme: a card is ready"]
        r = subprocess.run(["grep", "-E", "--", idle.IDLERE], input="".join(x + "\n" for x in lines), capture_output=True,
                           text=True, check=False)
        self.assertEqual((r.stdout.splitlines(), r.stderr), (lines[:4], ""), f"grep -E {idle.IDLERE!r} of {lines}")
        self.assertEqual([idle_fresh.lineof(x) for x in lines], [("acme", x[6:]) for x in lines[:4]] + [None, None])


class Unread(unittest.TestCase):
    def test_only_the_line_held_before_is_held_back(self):
        # Bug it catches: a check that holds back every record that does not read whenever any line was held back before
        # (a .later file) delays beta's new idle wake while its host is down. Only alpha's line, held back before, is held
        # back again; beta's keeps its wake, as the watcher marked its key reported.
        with mock.patch.object(idle_fresh.common, "recmain", return_value="/nonexistent"), \
                mock.patch.object(idle_fresh.common, "ask", return_value=(124, "")):
            self.assertEqual(idle_fresh.readall(["alpha", "beta"], {"alpha"}), ({}, ["alpha"]))


def fd_open(fd):
    """True when fd is an open file descriptor of this process."""
    try:
        os.fstat(fd)
    except OSError:
        return False
    return True


if __name__ == "__main__":
    unittest.main()
