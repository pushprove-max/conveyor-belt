# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/idle_fresh.py, which idle-fresh.sh runs: the order it reads the wakes and the idle records in. Run by
conveyor/unit/unit.sh when idle_fresh.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import contextlib
import io
import locale
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import idle_fresh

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
        tail = idle_fresh.TAIL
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
                mock.patch.object(idle_fresh, "busy", lambda r, held: 1), contextlib.redirect_stdout(out):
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


def fd_open(fd):
    """True when fd is an open file descriptor of this process."""
    try:
        os.fstat(fd)
    except OSError:
        return False
    return True


if __name__ == "__main__":
    unittest.main()
