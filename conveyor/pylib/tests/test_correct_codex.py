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
from pylib.snapshot import healthin, metrics, snapmain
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
        # The machine's own price list is never read here.
        env = patch.dict("os.environ", {"XDG_CONFIG_HOME": str(self.root / "config")})
        env.start()
        self.addCleanup(env.stop)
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
        for row, original in zip(result.splitlines()[-3:], newer.splitlines()):
            saved = json.loads(row)
            self.assertEqual(saved["stats"].pop("approvals"), {"missing": True})
            self.assertEqual(saved, json.loads(original))

    def test_missing_reviewer_and_resumed_checks_reconcile_with_board_and_limit(self):
        # A resumed thread charged the earlier checks again or lost them when the reviewer had no price.
        day = self.root / "sessions/2026/12/03"
        day.mkdir(parents=True)
        rows = [{"payload": {"thread_source": "guardian_review", "parent_thread_id": "a", "cwd": "/tmp/c1"}}]
        for n in (1, 2):
            rows.extend([{"timestamp": "2026-12-03T11:59:20Z" if n == 1 else "2026-12-03T12:00:02Z",
                          "payload": {"type": "task_started", "turn_attribution": {"parent_turn_id": str(n)}}},
                         {"type": "turn_context", "payload": {"model": "codex-auto-review"}},
                         {"payload": {"type": "token_count", "info": {"total_token_usage": {
                             "input_tokens": n * 10000, "cached_input_tokens": n * 9000, "output_tokens": n * 10}}}}])
        (day / "rollout-review.jsonl").write_text("".join(json.dumps(row) + "\n" for row in rows))
        start = asmfix.line("c1", 1, "start", "", time="2026-12-03T11:59:00Z", of="fix")
        self.cards.write_text(start + "\n" + line(1, 100000, sec=0)
                              + line(2, 210000, sec=0) + line(3, 1000, sec=0))
        output = io.StringIO()
        with redirect_stdout(output):
            correct_codex.main(self.args)
        steps = views.day(views.records(self.cards.read_bytes()), "ex", "1796299200")
        self.assertNotIn("approvals", steps[-1]["stats"])
        saved = self.cards.read_bytes()
        with redirect_stdout(io.StringIO()):
            correct_codex.main(self.args)
        self.assertEqual(self.cards.read_bytes(), saved)
        self.assertIn("Safety checks 2 20000 input tokens no price", output.getvalue())
        report = next(s.split() for s in output.getvalue().splitlines() if " 2026-12-03 " in s)
        self.assertEqual([report[i] for i in (2, 5, 8, 9)], ["6600", "7520", "2", "0"])
        dashboard = healthin.dashboard(SimpleNamespace(code=str(Path(correct_codex.__file__).parents[1])))
        card = snapfix.card("c1", 1, "landed", "2026-12-03T12:00:00Z", "2026-12-03T12:00:04Z", steps=steps, runSteps=steps)
        dashboard.card_costs({"cards": [card]})
        model = metrics.perlanded([card])["byModel"]["codex-auto-review"]
        self.assertEqual((model["checks"], model["tokens"], model["usd"]), (2, 2020, None))
        # A landing without checks lowered tokens per card but left checks at the total.
        model = metrics.perlanded([card, {"steps": []}])["byModel"]["codex-auto-review"]
        self.assertEqual((model["checks"], model["tokens"]), (1, 1010))
        data = snapfix.inputs([card], [])
        data.update(day="2026-12-03", since="2026-12-01", now=1796299205)
        cost = snapmain.out(data)["cost"]
        self.assertEqual(cost["todayTokens"], 7520)
        self.assertEqual(cost["todayExact"], dashboard.work_cost({"steps": steps})["usd"])
        self.assertEqual(cost["todayExact"], float(report[6]))
        priced = dashboard.work_cost({"steps": steps, "prices": {"codex-auto-review": {"input": 1, "output": 10, "cacheRead": 1}}})
        self.assertAlmostEqual(priced["usd"], cost["todayExact"] + .0202)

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

    def test_same_second_calls_survive_archive_overlap_in_daily_report(self):
        # The report merged two warm calls with identical times, models and durations.
        archive = self.root / "archive" / "cards-2026-12.jsonl.gz"
        archive.parent.mkdir()
        at = "2026-12-03T12:00:00Z"
        picked = asmfix.line("c1", 1, "picked", "", time=at) + "\n"
        calls = "".join(json.dumps(dict(json.loads(line(n, 0, at)), step="warm")) + "\n" for n in (1, 2))
        archive.write_bytes(gzip.compress(((picked + calls) * 2).encode()))
        (archive.parent / "ended.jsonl").write_text(calls)
        output = io.StringIO()
        with redirect_stdout(output):
            correct_codex.main(self.args)
        report = next(s.split() for s in output.getvalue().splitlines() if " 2026-12-03 " in s)
        self.assertEqual((report[2], report[5]), ("3300", "3300"))
        self.assertEqual(report[8], "6")  # All physical copies change, only two calls count.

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
