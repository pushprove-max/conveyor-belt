# SPDX-License-Identifier: Apache-2.0
"""queue.cards' fileChanged: the held review follow-ups of the cards record whose `Where:` file has a commit on main
since the card was made (parts.fufiles(), cards.queuecards()), on a real git repository, as `foreman status` and the
Foreman's live summary name them. Bug it catches: nothing compared a held follow-up with main, so a card whose finding
main had fixed stayed held for days with no sign that its file changed. Run by conveyor/unit/unit.sh when a module
named below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_fufiles.py."""
# unit: conveyor/pylib/snapshot/cards.py
# unit: conveyor/pylib/snapshot/parts.py
import importlib
import os
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
cards = importlib.import_module("pylib.snapshot.cards")
parts = importlib.import_module("pylib.snapshot.parts")

MADE = "2026-11-30T20:00:00Z"  # each card's time
FIX = "2026-12-01T09:30:00Z"  # the commit on main after it, to a.sh


def card(i, body, held=True, label="Review follow-up of #12", time=MADE):
    return {"id": i, "label": label, "time": time, "body": body, **({"held": True} if held else {})}


def commit(main, at, files):
    for p, t in files.items():
        if t is None:
            os.remove(os.path.join(main, p))
            continue
        with open(os.path.join(main, p), "w", encoding="utf-8") as fh:
            fh.write(t)
    env = {**os.environ, "GIT_AUTHOR_DATE": at, "GIT_COMMITTER_DATE": at}
    for a in (["add", "-A"], ["commit", "-qm", "c"]):
        subprocess.run(["git", "-C", main, "-c", "user.name=t", "-c", "user.email=t@example.com", *a], check=True,
                       capture_output=True, env=env)
    return subprocess.run(["git", "-C", main, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()


class FuFiles(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # One repository for the file: a.sh, b.sh and c.sh made before the cards, then a.sh changed and c.sh deleted
        # after them.
        cls.env = mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})
        cls.env.start()
        cls.main = tempfile.mkdtemp()
        subprocess.run(["git", "init", "-q", "-b", "main", cls.main], check=True, capture_output=True)
        commit(cls.main, "2026-11-20T00:00:00Z", {"a.sh": "a\n", "b.sh": "b\n", "c.sh": "c\n"})
        cls.sha = commit(cls.main, FIX, {"a.sh": "a fixed\n", "c.sh": None})
        cls.f = types.SimpleNamespace(main=cls.main, o={"branch": "main"})

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.main, True)
        cls.env.stop()

    # Bug it catches: a held follow-up whose file main changed after the card was made shows no change.
    def test_file_with_a_later_commit_gives_commit_and_date(self):
        got = parts.fufiles(self.f, [card("f1", "Finding: x\nWhere: a.sh:12\nKind: harm")])
        self.assertEqual(got, {"f1": {"file": "a.sh", "commit": self.sha, "date": FIX}})

    # Bug it catches: a change named for a file that did not change, for a card with no file to read, or for a
    # card that is not a held follow-up.
    def test_no_change_no_entry(self):
        es = [card("same", "Where: b.sh:3"), card("nowhere", "Finding: x"), card("noline", "Where: the finding names no file:line"),
              card("gone", "Where: gone.sh:1"), card("free", "Where: a.sh:1", held=False),
              card("test", "Where: a.sh:1", label="Tests page"), card("late", "Where: a.sh:1", time="2026-12-02T00:00:00Z"),
              card("badtime", "Where: a.sh:1", time="yesterday")]
        self.assertEqual(parts.fufiles(self.f, es), {})

    # Bug it catches: the file part for a file main deleted after the card was made (its deletion is a commit, but
    # main no longer lists the path).
    def test_file_main_deleted_no_entry(self):
        self.assertEqual(parts.fufiles(self.f, [card("deleted", "Where: c.sh:1")]), {})

    # Bug it catches: the path of a later `Where:` line read in place of the first one.
    def test_first_where_line_wins(self):
        got = parts.fufiles(self.f, [card("two", "Where: a.sh:1\nWhere: b.sh:3")])
        self.assertEqual(got, {"two": {"file": "a.sh", "commit": self.sha, "date": FIX}})

    # Bug it catches: a build that runs `git log` for every held follow-up, with no cap (and trims the results after),
    # or reads the newest ones first.
    def test_fifty_oldest_at_most(self):
        es = [card(f"k{n:02d}", "Where: a.sh:1", time=f"2026-11-{n // 24 + 1:02d}T{n % 24:02d}:00:00Z") for n in range(52)][::-1]
        with mock.patch.object(parts, "git", wraps=parts.git) as g:
            got = parts.fufiles(self.f, es)
        logs = [c for c in g.call_args_list if "log" in c.args]
        self.assertEqual(len(logs), 50, "one git log a card, for the 50 oldest cards only")
        self.assertEqual(sorted(got), [f"k{n:02d}" for n in range(50)])

    # Bug it catches: no main branch to read, yet a change named, or a crash.
    def test_no_branch_no_read(self):
        f = types.SimpleNamespace(main=self.main, o={"branch": "nosuch"})
        self.assertEqual(parts.fufiles(f, [card("f1", "Where: a.sh:12")]), {})


class QueueCards(unittest.TestCase):
    # Bug it catches: fileChanged lost on the queued card, or put on a card it is not of (the Board's follow-up
    # count reads the same list, so no other field may change).
    def test_file_changed_on_its_card_alone(self):
        tc = [{"card": "f1", "kind": "Review follow-up of #12", "pins": [], "held": True},
              {"card": "f2", "kind": "Review follow-up of #12", "pins": [], "held": True}]
        ch = {"file": "a.sh", "commit": "c", "date": FIX}
        self.assertEqual(cards.queuecards(tc, None, {}, {"f1": ch}), [{**tc[0], "fileChanged": ch}, tc[1]])
        self.assertEqual(cards.queuecards(tc, None, {}), tc)


if __name__ == "__main__":
    unittest.main()
