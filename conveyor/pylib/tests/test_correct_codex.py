# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/correct_codex.py
import gzip
import io
import json
import tempfile
import unittest
from contextlib import closing, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from pylib import correct_codex, locks, schema, tables, views
from pylib.snapshot import healthin
from pylib.tests import asmfix, snapfix


def line(n, read, time=None, calls=1, **extra):
    usage = {"input": n * 1000, "read": read, "write": 0, "write1h": 0, "output": n * 100}
    return asmfix.line("c1", 1, "fix", "", time=time or f"2026-12-03T12:00:0{n}Z", cli="codex",
                       tokens={"claude": 0, "codex": n * 1100}, usage=usage, model="gpt-6.3-astra",
                       stats={"tools": {"command_execution": calls}}, **extra) + "\n"


class CorrectCodex(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cards = self.root / "cards.jsonl"
        self.cards.touch()
        pack = self.root / "project.json"
        pack.write_text("{}")
        models = self.root / "models_cache.json"
        models.write_text(json.dumps({"models": [{"slug": "gpt-6.3-astra", "context_window": 400000,
                                                  "effective_context_window_percent": 50}]}))
        self.args = [str(models), "--project", str(self.root), str(pack)]

    def test_archive_resume_uses_original_base_once_in_all_three_limits(self):
        archive = self.root / "archive" / "cards-2026-12.jsonl.gz"
        archive.parent.mkdir()
        archive.write_bytes(gzip.compress((line(1, 100000, fixSession="lost") + line(2, 210000)).encode()))
        retried = self.root / "retried.jsonl"
        retried.write_text(line(3, 340000))
        self.cards.write_text(line(4, 460000))
        with closing(tables.connect(self.root)) as db:
            tables.sync(db, str(self.root), "cards")
        output = io.StringIO()
        with redirect_stdout(output):
            correct_codex.main(self.args)
        rows = views.records(gzip.decompress(archive.read_bytes()) + retried.read_bytes() + self.cards.read_bytes())
        self.assertEqual([r["usage"]["read"] for r in rows], [100000, 110000, 130000, 120000])
        self.assertEqual(rows[-1]["codexCorrection"]["usage"]["read"], 460000)
        self.assertEqual(schema.check(self.cards.read_bytes().splitlines()), [])
        with closing(tables.connect(self.root)) as db:
            self.assertEqual(json.loads(db.execute("SELECT line FROM cards").fetchone()[0])["tokens"]["codex"], 1100)
        dashboard = healthin.dashboard(SimpleNamespace(code=str(Path(correct_codex.__file__).parents[1])))
        for steps in (views.steps(rows), views.issue(rows, "ex"), views.day(rows, "ex", "1796299200")):
            self.assertAlmostEqual(dashboard.work_cost({"steps": steps})["usd"], .232)
        self.assertIn("= $0.23", output.getvalue())
        self.assertEqual((self.root / "cards.jsonl.before-codex").read_text(), line(4, 460000))
        before = {p: p.stat().st_mtime_ns for p in self.root.rglob("*")}
        with redirect_stdout(output):
            correct_codex.main(self.args)
        self.assertEqual(before, {p: p.stat().st_mtime_ns for p in self.root.rglob("*")})

    def test_old_engine_after_landing_is_corrected_until_the_card_switches(self):
        # A local Git history exercises ancestry, including a descendant of the fix.
        snapfix.gitdo(self.root, "init")
        for message in ("old", "fix", "later"):
            snapfix.gitdo(self.root, "commit", "--allow-empty", "-m", message)
        later, fix, old = snapfix.gitdo(self.root, "rev-list", "HEAD").splitlines()
        archive = self.root / "archive" / "cards-2026-12.jsonl.gz"
        archive.parent.mkdir()
        started = asmfix.line("c1", 1, "worktree", "", time="2026-12-28T18:33:00Z", engine=old)
        first = line(1, 5000000, "2026-12-28T18:50:00Z", calls=128)
        archive.write_bytes(gzip.compress((started + "\n" + first).encode()))
        resumed = line(2, 7400000, "2026-12-28T19:10:00Z", calls=18, fixSession="resume")
        switch = asmfix.line("c1", 1, "start", "", time="2026-12-28T19:10:00Z", engine=later, of="fix")
        newer = (line(3, 1000000, "2026-12-28T19:12:00Z", calls=20, fixSession="fresh")
                 + line(4, 1200000, "2026-12-28T19:13:00Z", calls=20, fixSession="resume")
                 + line(5, 2600000, "2026-12-28T19:14:00Z", calls=20, fixSession="resume"))
        self.cards.write_text(resumed + switch + "\n" + newer)
        with patch.object(correct_codex, "ENGINE_REPO", self.root), patch.object(correct_codex, "ROUND_FIX", fix), redirect_stdout(io.StringIO()):
            correct_codex.main(self.args)
        result = self.cards.read_text()
        self.assertEqual(json.loads(result.splitlines()[0])["usage"]["read"], 2400000)
        self.assertTrue(result.endswith(newer))

    def test_retry_after_second_backup_preserves_originals_and_finishes(self):
        retried = self.root / "retried.jsonl"
        retried.write_text(line(1, 100000) + line(2, 210000))
        original = line(3, 340000)
        self.cards.write_text(original)
        with closing(tables.connect(self.root)) as db:
            tables.sync(db, str(self.root), "cards")
        replace = correct_codex.nofollow.replace_atomic

        def interrupt(fd, name, *args, **kwargs):
            if name == self.cards.name:
                raise InterruptedError
            replace(fd, name, *args, **kwargs)

        with redirect_stdout(io.StringIO()):
            with patch.object(correct_codex.nofollow, "replace_atomic", interrupt), self.assertRaises(InterruptedError):
                correct_codex.main(self.args)
            self.assertEqual(json.loads(retried.read_text().splitlines()[1])["usage"]["read"], 110000)
            self.assertEqual(self.cards.read_text(), original)
            backups = {p: p.read_bytes() for p in self.root.glob("*.before-codex")}
            correct_codex.main(self.args)
        self.assertEqual(json.loads(self.cards.read_text())["usage"]["read"], 130000)
        self.assertEqual((self.root / "cards.jsonl.before-codex.1").read_text(), original)
        self.assertTrue((self.root / "state.db.before-codex.1").is_file())
        for path, data in backups.items():
            self.assertEqual(path.read_bytes(), data)

    def test_ambiguous_growth_and_impossible_fresh_round_need_bounds(self):
        self.cards.write_text(line(1, 10000) + line(2, 15000) + line(3, 40000) + line(4, 500000, fixSession="fresh"))
        with redirect_stdout(io.StringIO()):
            correct_codex.main(self.args)
        _, ambiguous, growth, fresh = map(json.loads, self.cards.read_text().splitlines())
        self.assertEqual(growth["usage"]["read"], 25000)
        for row, lo, hi in ((ambiguous, 5000, 15000), (fresh, 0, 500000)):
            info = row["codexCorrection"]
            self.assertTrue(info["estimate"])
            self.assertEqual((info["lower"]["read"], info["upper"]["read"]), (lo, hi))
            self.assertLess(info["lowerUsd"], info["upperUsd"])

    def test_plan_thread_corrects_small_resume_and_leaves_other_thread_alone(self):
        plans = self.root / "plans"
        runs = plans / "abc" / "runs"
        runs.mkdir(parents=True)
        ledger = plans / "spend.jsonl"
        with ledger.open("w") as stream:
            for n, thread in enumerate(("a", "b", "a"), 1):
                (runs / f"{n}.out").write_text(json.dumps({"type": "thread.started", "thread_id": thread}))
                step = dict(json.loads(line(n, n * 10000)), step="plan")
                print(json.dumps({"step": step, "plan": "abc", "run": n, "time": step["time"], "usd": n * .016}), file=stream)
        with redirect_stdout(io.StringIO()):
            correct_codex.main(self.args)
        _, other, resumed = map(json.loads, ledger.read_text().splitlines())
        self.assertNotIn("codexCorrection", other["step"])
        self.assertEqual(resumed["step"]["usage"]["read"], 20000)
        self.assertAlmostEqual(resumed["usd"], .032)

    def test_active_writer_cannot_lose_an_append(self):
        with locks.held(self.cards), self.assertRaises(BlockingIOError):
            correct_codex.main(self.args)
