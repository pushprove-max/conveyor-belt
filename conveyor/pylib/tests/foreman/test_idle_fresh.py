# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/idle_fresh.py, which idle-fresh.sh runs: the order it reads the wakes and the idle records in. Run by
conveyor/unit/unit.sh when idle_fresh.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import locale
import os
import subprocess
import unittest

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


if __name__ == "__main__":
    unittest.main()
