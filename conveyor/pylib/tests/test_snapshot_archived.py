# SPDX-License-Identifier: Apache-2.0
"""The archived cards in the snapshot: the landed commits main lacks of the archived cards (parts.onmain()), as the
queue's waitsFor shows them. A whole snapshot, assembled from a state folder and a cards folder (asmfix.py). An archive
file rewritten after the copy (rowsio.archived()) is tested with the real writers in conveyor/tests/snaparchived.test.sh.
Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_archived.py."""
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/summaries.py
# unit: conveyor/pylib/summarybuild.py
import contextlib
import gzip
import importlib
import io
import json
import multiprocessing
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
rowsio = importlib.import_module("pylib.snapshot.rowsio")
panels_hist = importlib.import_module("pylib.snapshot.panels_hist")
builder = importlib.import_module("pylib.summarybuild")
control = importlib.import_module("pylib.control")
records = asm.assemble.records
line = asm.line
A, B = "c20261109T010000-ex-1", "c20261109T010000-ex-2"
ARCHIVE = [line(A, 1, "picked", "00:01:00", title="café"), line(B, 2, "picked", "00:02:00"),
           line(A, 1, "landed", "00:03:00", sha="a" * 40), line(B, 2, "landed", "00:04:00", sha="b" * 40)]


def paused_build(folder, ready, resume):
    # Only another process can prove the builder leaves the WAL and file locks free for real clients.
    original = rowsio.rowsview.fold
    def pause(*args):
        if not ready.is_set():
            ready.set()
            if not resume.wait(30):
                raise TimeoutError("writer could not finish during the fold")
        return original(*args)

    with mock.patch.object(rowsio.rowsview, "fold", pause), mock.patch.object(gzip, "open", wraps=gzip.open) as opened:
        if records.state.main(["state.py", folder, "--rebuild"]) or opened.call_count != 1:
            raise AssertionError("failed build or repeated archive read")


class Archived(unittest.TestCase):
    # A fixture for each case: each writes an archive to its state folder.
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.arch = os.path.join(self.st, "archive")
        os.makedirs(self.arch)

    def gz(self, name, lines):
        with open(os.path.join(self.arch, name), "wb") as g:
            g.write(gzip.compress("".join(x + "\n" for x in lines).encode("utf-8")))

    def local_loop(self):
        # Keep the loop start stable when the fixture switches to UTC inside assemble.run.
        started = mock.patch.object(asm.assemble.procs, "started", return_value="now")
        started.start()
        self.addCleanup(started.stop)
        with open(os.path.join(self.st, "loop.json"), "w") as f:
            json.dump({"pid": os.getpid(), "started": "now",
                       "commit": "b" * 40, "checkout": CONVEYOR}, f)

    def test_parallel_cards_double_count_limit_and_archiving_loses_reviews(self):
        judge = {"accepted": [], "declined": []}
        def review(card, issue, date):
            return line(card, issue, "review", "00:03:00", model="m", judge=judge, time=date + "T00:03:00Z")

        self.gz("cards-2026-11.jsonl.gz", [
            *ARCHIVE[:2], line(A, 1, "worktree", "00:02:00", limit=40), line(B, 2, "worktree", "00:02:00", limit=40),
            review(A, 1, "2026-11-10"), review(B, 2, "2026-11-10"),
            line(A, 1, "landed", "00:04:00", limit=50), line(B, 2, "landed", "00:05:00", limit=50)])
        self.gz("cards-2026-10.jsonl.gz", [review("c20261015T000000-ex-6", 6, "2026-10-15"),
                                           review("c20261001T000000-ex-7", 7, "2026-10-01")])
        asm.write(os.path.join(self.st, "cards.jsonl"), "\n".join([*asm.CARDS, review(asm.OPEN, 5, "2026-11-10")]) + "\n")
        asm.write(os.path.join(self.st, "retried.jsonl"), review("c20261110T000000-ex-8", 8, "2026-11-10") + "\n")
        readings = [("2026-11-09T12:59", "", 10), ("2026-11-10T00:02", "", 40),
                    ("2026-11-10T00:03", "other", 70), ("2026-11-10T00:04", "", 50),
                    ("2026-11-10T00:05", "other", 72), ("2026-11-10T01:00", "", 0),
                    ("2026-11-10T02:00", "", 3), ("2026-11-10T12:01", "", 20)]
        asm.write(os.path.join(self.st, "limit.jsonl"), "".join(
            json.dumps({"time": t + ":00Z", "account": account, "pct": pct}) + "\n" for t, account, pct in readings))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        self.assertEqual(snap["metrics"]["projection"]["limitPts24h"], 10 + 2 + 3)
        self.assertEqual([(r["model"], r["reviews"]) for r in snap["reviewerRates"]], [("m", 5)])

        # Two projects saw the same 40 to 50 rise. Only the second saw the later rise from 3 to 5.
        metrics = snap["metrics"]
        metrics["rates"]["h24"]["buckets"] = [{"start": "2026-11-10T11:00:00Z", "runningHours": 1}]
        second = {**metrics, "limitReadings24h": [
            [asm.NOW - 12 * 3600 + 150, "", 40], [asm.NOW - 12 * 3600 + 270, "", 50],
            [asm.NOW - 3600, "", 3], [asm.NOW, "", 5]], "projection": {"limitPts24h": 12}}
        records = [{"repo": "p0", "snap": snap}, {"repo": "p1", "snap": {**snap, "metrics": second}}]
        limit = {"limit": {"usedPct": 5, "resetsAt": "2026-11-10T14:00:00Z"}}
        panel = panels_hist._panel_metrics(records, None, limit, snap["health"]["time"])
        self.assertEqual(panel["data"]["limitProjection"], {"ptsPerHour": 17, "projectedPct": 39, "hoursToReset": 2})

    def test_large_archive_does_not_lock_out_writers_or_lose_a_concurrent_append(self):
        name = "cards-2026-11.jsonl.gz"
        with gzip.open(os.path.join(self.arch, name), "wb") as dst:
            for n in range(1000):
                cid = f"c20261109T010000-ex-{n + 100}"
                for step, count in (("picked", 1), ("build", 98), ("landed", 1)):
                    dst.write((line(cid, n + 100, step, "01:00:00") + "\n").encode() * count)
        ctx = multiprocessing.get_context("spawn")
        ready, resume = ctx.Event(), ctx.Event()
        worker = ctx.Process(target=paused_build, args=(self.st, ready, resume))
        worker.start()
        try:
            self.assertTrue(ready.wait(30), "archive never reached the fold")
            with mock.patch.object(builder, "build", side_effect=AssertionError("second builder")):
                records.append(self.st, "cards", line(asm.OPEN, 5, "landed", "03:00:00"))
            f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args))
            opts = dict(records.ctlfacts(f), holdlog=os.path.join(self.st, "holds-dropped.jsonl"), by="control stop")
            path = os.path.join(self.st, "control.json")
            control.apply(path, os.path.join(CONVEYOR, "lib", "control-defaults.json"), opts, "stop", [], sys.stderr)
            with open(path, encoding="utf8") as stream:
                self.assertEqual(json.load(stream)["mode"], "stop")
            self.assertTrue(worker.is_alive())
        finally:
            resume.set()
            worker.join(180)
            if worker.is_alive():
                worker.terminate()
                worker.join()
        self.assertEqual(worker.exitcode, 0)
        with contextlib.closing(records.tables.connect(self.st)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM archived").fetchone(), (100000,))
            self.assertEqual(db.execute("SELECT count(*) FROM card WHERE archived=1").fetchone(), (1000,))
            self.assertEqual(db.execute("SELECT open FROM card WHERE card=?", (asm.OPEN,)).fetchone(), (0,))

    def test_cold_read_hands_off_large_history_without_inheriting_the_callers_locks(self):
        # Exercise the actual child entry and descriptor handoff. An in-process build misses a broken launch.
        with open(os.path.join(self.st, "retried.jsonl"), "w", encoding="utf8") as dst:
            dst.writelines(line(f"c20261109T010000-ex-{n}", n, "picked", "01:00:00") + "\n" for n in range(150))
        workers = []
        spawn = builder.subprocess.Popen
        def start(*args, **kwargs):
            worker = spawn(*args, **kwargs)
            workers.append(worker)
            return worker

        with mock.patch.object(builder.subprocess, "Popen", start), contextlib.closing(records.tables.opened(self.st, ["cards"])) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM cards").fetchone(), (len(asm.CARDS),))
        self.assertEqual(len(workers), 1)
        try:
            self.assertEqual(workers[0].wait(timeout=30), 0)
        finally:
            if workers[0].poll() is None:
                workers[0].terminate()
                workers[0].wait()
        with contextlib.closing(records.tables.connect(self.st)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM card WHERE src='retried'").fetchone(), (150,))

    def test_restart_keeps_committed_folds_and_matches_clean_summary(self):
        self.gz("cards-2026-11.jsonl.gz", [line(f"c20261109T010000-ex-{n}", n, "picked", "01:00:00")
                                           for n in range(100, 145)])
        def rebuild():
            self.assertEqual(records.state.main(["state.py", self.st, "--rebuild"]), 0)
            with contextlib.closing(records.tables.connect(self.st)) as db:
                return {t: sorted(db.execute(f"SELECT * FROM {t}")) for t in builder.OUTPUT}

        original = rowsio.rowsview.fold
        def stop(fold, x, consts):
            if x["issue"] == 125:
                raise InterruptedError("stopped during second batch")
            original(fold, x, consts)

        with mock.patch.object(rowsio.rowsview, "fold", stop), self.assertRaises(InterruptedError):
            rebuild()
        with contextlib.closing(records.tables.connect(self.st)) as db:
            committed = {r[0] for r in db.execute("SELECT card FROM next_card WHERE archived=1")}
            self.assertTrue(committed)
        with mock.patch.object(gzip, "open", side_effect=AssertionError("archive replayed")), \
                mock.patch.object(rowsio.rowsview, "fold", wraps=original) as folded:
            resumed = rebuild()
            self.assertFalse(committed.intersection(c.args[1]["card"] for c in folded.call_args_list))
        os.unlink(os.path.join(self.st, "state.db"))
        self.assertEqual(resumed, rebuild())

    def check_live_settings(self, stopped, upgrade=False):
        self.gz("cards-2026-11.jsonl.gz", [ARCHIVE[0], line(A, 1, "blocked", "00:05:00", reason="worktree: no dependencies")])
        f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args + ["panel=live"]))
        config = {"consts": rowsio.consts(f, *f.names()[1:]), "prices": {}}
        original = builder.fold

        def stop(db):
            original(db)
            raise RuntimeError("stopped before publication")

        def build():
            if upgrade:
                records.append(self.st, "cards", line(asm.OPEN, 5, "landed", "03:00:00"))
            elif stopped:
                records.state.main(["state.py", self.st, "--rebuild"])
            else:
                records.tables.opened(self.st, ["cards"]).close()

        if upgrade:
            with mock.patch.object(records.summaries, "SCHEMA_VERSION", "old"), \
                    mock.patch.object(records.summaries, "version", return_value="old-code"):
                records.tables.opened(self.st, ["cards"], config=config).close()
            self.local_loop()
        if stopped:
            with mock.patch.object(builder, "fold", stop), self.assertRaisesRegex(RuntimeError, "stopped before publication"):
                build()
        else:
            build()
        with mock.patch.object(gzip, "open", side_effect=AssertionError("archive replayed")), \
                mock.patch.object(rowsio.rowsview, "fold", side_effect=AssertionError("committed fold replayed")):
            self.assertTrue(records.copy(f, None, sys.stderr, config)[0].revs)
        with contextlib.closing(records.tables.connect(self.st)) as db:
            raw, = db.execute("SELECT fold FROM card WHERE card=?", (A,)).fetchone()
            self.assertEqual(json.loads(raw)["log"][-1]["stop"], "deps")

    def test_live_settings_resume_unconfigured_folds(self):
        self.check_live_settings(True)

    def test_live_settings_reuse_published_unconfigured_folds(self):
        self.check_live_settings(False)

    def test_snapshot_resumes_append_after_schema_upgrade_without_archive_replay(self):
        self.check_live_settings(True, upgrade=True)

    def test_snapshot_reuses_append_after_schema_upgrade_without_archive_replay(self):
        self.check_live_settings(False, upgrade=True)

    def test_settings_projection_cannot_overwrite_a_concurrent_landing(self):
        records.tables.opened(self.st, ["cards"]).close()
        f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args))
        config = {"consts": rowsio.consts(f, *f.names()[1:]), "prices": {}}
        costs = records.summaries.costs
        landed = False

        def land(db, key, row, ended, settings):
            nonlocal landed
            if key[2] == asm.OPEN and not landed:
                landed = True
                records.append(self.st, "cards", line(asm.OPEN, 5, "landed", "03:00:00"))
            costs(db, key, row, ended, settings)

        with mock.patch.object(records.summaries, "costs", land), \
                mock.patch.object(rowsio.rowsview, "fold", wraps=rowsio.rowsview.fold) as folded, \
                contextlib.closing(records.tables.opened(self.st, ["cards"], config=config)) as db:
            self.assertEqual([call.args[1]["step"] for call in folded.call_args_list], ["landed"])
            raw, = db.execute("SELECT row FROM card WHERE card=?", (asm.OPEN,)).fetchone()
            self.assertEqual(json.loads(raw)["step"], "landed")
            self.assertEqual(db.execute("SELECT sum(landed) FROM hour WHERE card=?", (asm.OPEN,)).fetchone(), (1,))

    def test_archive_trim_and_ended_replacement_during_fold_keep_monthly_progress(self):
        name = "cards-2026-11.jsonl.gz"
        self.gz(name, ARCHIVE)
        path = os.path.join(self.arch, name)
        boundary = os.path.getsize(path)
        ended = os.path.join(self.arch, "ended.jsonl")
        asm.write(ended, ARCHIVE[-1] + "\n")
        original = builder.fold
        opened = gzip.open
        offsets = []

        def track(raw, mode):
            offsets.append(raw.tell())
            return opened(raw, mode)

        def move(db):
            original(db)
            if len(offsets) == 1:
                with opened(path, "ab") as dst:
                    dst.write(("".join(x + "\n" for x in asm.CARDS[:2])).encode())
                asm.write(ended + ".new", asm.CARDS[1] + "\n")
                os.replace(ended + ".new", ended)
                kept = "".join(x + "\n" for x in asm.CARDS[2:]).encode()
                self.assertEqual(records.state.rewrite(self.st, "cards", kept, archive=True), 0)

        with mock.patch.object(builder, "fold", move), mock.patch.object(gzip, "open", track):
            self.assertEqual(records.state.main(["state.py", self.st, "--rebuild"]), 0)
        self.assertEqual(offsets, [0, boundary])
        with contextlib.closing(records.tables.connect(self.st)) as db:
            self.assertEqual(db.execute("SELECT card FROM ended").fetchall(), [(asm.LANDED,)])
            self.assertEqual(db.execute("SELECT count(*) FROM archived").fetchone(), (6,))
            self.assertEqual(db.execute("SELECT sum(landed) FROM hour").fetchone(), (3,))

    def test_cold_benchmark_uses_pending_pack_rate_for_archived_steps(self):
        model = "example-model"
        self.gz("cards-2026-11.jsonl.gz", [ARCHIVE[0], line(
            A, 1, "build", "00:02:00", model=model,
            usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0}), ARCHIVE[2]])
        f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args))
        config = {"consts": rowsio.consts(f, *f.names()[1:]),
                  "prices": {model: {"input": 7, "output": 9, "cacheRead": 1}}}
        with records.locks.held(os.path.join(self.st, "state.db.build.lock")), \
                contextlib.closing(records.tables.opened(self.st, records.summaries.SOURCES)) as db:
            db.commit()
            builder.setup(db, records.summaries.target(self.st, {}, config))
            self.assertEqual([json.loads(s)["usd"] for s in records.summaries.priced_steps(db, self.st)], [7])

    def test_cold_benchmark_without_snapshot_config_uses_pack_prices(self):
        """Bug caught: when a cold build starts with no snapshot config (e.g. stdb append after deleting state.db),
        next_meta stores null settings and priced-steps ignored pack prices, dropping pack-only models."""
        model = "example-model"
        self.gz("cards-2026-11.jsonl.gz", [ARCHIVE[0], line(
            A, 1, "build", "00:02:00", model=model,
            usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0}), ARCHIVE[2]])
        main = next(a.split("=", 1)[1] for a in self.args if a.startswith("main="))
        pack_path = os.path.join(main, ".conveyor", "project.json")
        with open(pack_path, encoding="utf-8") as fh:
            pack = json.load(fh)
        pack["prices"] = {model: {"input": 7, "output": 9, "cacheRead": 1}}
        asm.write(pack_path, json.dumps(pack))

        def run_pertask():
            # Only the shell consumer verifies packget prices reaches state.py priced-steps.
            return subprocess.run(["bash", "-c", """
                HERE=$1 CODE=$1 ST=$2 MAIN=$3 STATE=$2/cards.jsonl MAX_REVIEWS=1 RTAG=x OWN=""
                . "$HERE/lib/records.sh" state-dir
                . "$HERE/lib/packread.sh"
                set +o pipefail
                . "$HERE/bench/swe.sh"
                judgeon() { return 1; }
                swe_pertask solo agent 1 "$4"
            """, "bash", CONVEYOR, self.st, main, model], text=True, capture_output=True, check=True)

        # 1. Cold build in progress started with config=None (next_meta.settings is null).
        with records.locks.held(os.path.join(self.st, "state.db.build.lock")), \
                contextlib.closing(records.tables.opened(self.st, records.summaries.SOURCES)) as db:
            db.commit()
            builder.setup(db, records.summaries.target(self.st, {}, None))
            cold = run_pertask()
            self.assertEqual(json.loads(cold.stdout)["session"], 7, cold.stderr)
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                self.assertEqual(list(records.summaries.priced_steps(db, self.st)), [])
            self.assertIn("without pack prices", err.getvalue())

        # 2. Cold build finished with config=None before any snapshot ran (meta.settings is null).
        self.assertEqual(records.state.main(["state.py", self.st, "--rebuild"]), 0)
        unconfigured = run_pertask()
        self.assertEqual(json.loads(unconfigured.stdout)["session"], 7, unconfigured.stderr)
        self.assertIn("lack current pack prices", unconfigured.stderr)

        # 3. After a snapshot publishes pack prices, swe_pertask reads them from state.db without fallback.
        with mock.patch.object(asm.assemble.procs, "dfk", return_value=1000):
            rc, _, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
        warm = run_pertask()
        self.assertEqual(json.loads(warm.stdout)["session"], 7, warm.stderr)
        self.assertNotIn("reading benchmark prices from records", warm.stderr)

    def test_rebuilding_does_not_count_an_archived_pick_and_live_landing_twice(self):
        self.gz("cards-2026-11.jsonl.gz", [ARCHIVE[0], ARCHIVE[0]])
        asm.write(os.path.join(self.st, "cards.jsonl"), ARCHIVE[2] + "\n")
        with mock.patch.object(asm.assemble.procs, "dfk", return_value=1000):
            with records.locks.held(os.path.join(self.st, "state.db.build.lock")):
                rc, pending, err = asm.run_in(self.st, self.args)
                self.assertEqual(rc, 0, err)
                self.assertIn("reading the original records", err)
            rc, published, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
        cards = [c for c in json.loads(pending)["metrics"]["cards"] if c["card"] == A]
        self.assertEqual([c["title"] for c in cards], ["café"])
        if pending != published:
            self.fail(asm.snapshot_diff(pending, published))

    def test_reuse(self):
        """An unchanged build used to read every archived line again."""
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE + [
            line(A, 1, "review", "00:05:00", stop="go"), line(A, 1, "pushed", "00:06:00", sec=3)])
        self.args.append(f"path={self.st}")
        with mock.patch.object(asm.assemble.procs, "dfk", return_value=1000), mock.patch("time.time", return_value=asm.NOW):
            rc, first, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
            with mock.patch.object(rowsio, "archived", side_effect=AssertionError("archive reread")):
                rc, second, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
        if first != second:
            self.fail(asm.snapshot_diff(first, second))

    def test_live_stopped_or_kept_old_titles_after_rowsview_upgrade(self):
        """Bugs caught: a live read during the build after a rule change read all the original records, or missed the
        card lines added since. After the build, a title made by the old rules stayed. A foreign writer's lines made
        each build fail at its end."""
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE)
        added, foreign = "c20261110T010000-ex-3", "c20261110T010000-ex-9"
        row = rowsio.rowsview.row

        def old_row(state, consts):
            result = row(state, consts)
            if result["card"] == A:
                result["title"] = "old title"
            return result

        def live_title():
            rc, _, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            with contextlib.closing(asm.assemble.records.tables.connect(self.st)) as db:
                row, = db.execute("SELECT row FROM card WHERE archived=1 AND card=?", (A,)).fetchone()
                return json.loads(row)["title"]

        with mock.patch("time.time", return_value=asm.NOW):
            summaries = asm.assemble.records.summaries
            with mock.patch.object(summaries, "RULE_VERSION", summaries.RULE_VERSION - 1), \
                    mock.patch.object(rowsio.rowsview, "row", old_row):
                self.assertEqual(live_title(), "old title")
            self.local_loop()
            with contextlib.closing(records.tables.connect(self.st)) as db:
                config = records.summaries.settings(db)
                original = builder.fold
                calls = []
                def during_build(conn):
                    calls.append(conn)
                    if len(calls) == 1:
                        records.append(self.st, "cards", line(added, 3, "picked", "03:00:00"))
                        # The old rules can keep a fold in another form, so new lines must never extend it.
                        conn.execute("UPDATE card SET fold='{}' WHERE card=?", (asm.OPEN,))
                        records.append(self.st, "cards", line(asm.OPEN, 5, "build", "03:00:30"))
                        with open(os.path.join(self.arch, "ended.jsonl"), "a") as f:
                            f.write(line(B, 2, "landed", "00:04:00") + "\n")
                        rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
                        self.assertEqual(rc, 0, err)
                        self.assertNotIn("reading the original records", err)
                        self.assertIn(added, [x["card"] for x in json.loads(live)["belt"]])
                        self.assertIn("old title", live)
                        with mock.patch.object(summaries, "__file__", "/other/pylib/summaries.py"):
                            records.append(self.st, "cards", line(foreign, 9, "picked", "03:01:00"))
                    original(conn)

                with mock.patch.object(builder, "fold", during_build):
                    self.assertTrue(builder.ensure(db, self.st, config))
                self.assertGreater(len(calls), 1, "the lines added during the build got no second pass")
            rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            self.assertNotIn("reading the original records", err)
            self.assertNotIn("old title", live)
            self.assertLessEqual({added, foreign}, {x["card"] for x in json.loads(live)["belt"]})
            self.assertEqual(live_title(), "café")
            with contextlib.closing(records.tables.connect(self.st)) as db:
                self.assertEqual(summaries.meta(db)["code"], summaries.version())

    def test_a_copy_beside_the_loop_of_another_copy_starts_no_rebuild(self):
        """The Board's checkout and the installed loop rebuilt the summaries in turn, and the Board stood still (#4399)."""
        summaries = records.summaries
        procs = asm.assemble.procs
        with mock.patch("time.time", return_value=asm.NOW), mock.patch.object(procs, "started", return_value="now"), \
                mock.patch.object(procs, "state", return_value="S"):
            rc, _, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            loop = {"pid": os.getpid(), "started": "now", "commit": "a" * 40, "checkout": None}
            with contextlib.closing(records.tables.connect(self.st)) as db:
                config = summaries.settings(db)
                with mock.patch.object(summaries, "RULE_VERSION", summaries.RULE_VERSION + 1):
                    for change, ready in (({}, True), ({"state": "paused"}, True), ({"state": "stopped"}, True),
                                          ({"checkout": CONVEYOR}, False), ({"state": "running", "started": "old"}, True),
                                          ({"state": "running"}, True)):
                        with open(os.path.join(self.st, "loop.json"), "w") as f:
                            json.dump({**loop, **change}, f)
                        self.assertEqual(bool(summaries.current(db, self.st, config)), ready, change)

                # A checkout loop used to lose its summaries to every installed reader, then rebuild on its turn.
                self.local_loop()
                with mock.patch.object(builder, "rebuild", side_effect=AssertionError("second build")):
                    for _ in range(10):
                        for foreign in (True, False):
                            with mock.patch.object(summaries, "RULE_VERSION", summaries.RULE_VERSION + foreign), \
                                    mock.patch.object(summaries, "__file__", "/other/pylib/summaries.py" if foreign else summaries.__file__):
                                rc, _, err = asm.run_in(self.st, self.args + ["panel=live"])
                                self.assertEqual(rc, 0, err)
                                self.assertNotIn("reading the original records", err)
                with open(os.path.join(self.st, "loop.json"), "w") as f:
                    json.dump(loop, f)

                # An incompatible Board must read the append without replacing the loop's tables or hiding it from the loop.
                before = summaries.meta(db)
                with open(os.path.join(self.st, "cards.jsonl"), "a") as f:
                    f.write(line(B, 2, "picked", "00:02:00") + "\n")
                with mock.patch.object(summaries, "SCHEMA_VERSION", "other"):
                    rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
                    self.assertEqual(rc, 0, err)
                    self.assertIn("reading the original records", err)
                    self.assertIn(B, live)
                    self.assertEqual(summaries.meta(db), before)
                self.local_loop()
                with contextlib.closing(records.tables.opened(self.st, ["cards"], config=config)) as owner, owner:
                    self.assertEqual(owner.execute("SELECT card FROM card WHERE card=?", (B,)).fetchone(), (B,))

            # Without a loop the first builder retains ownership, even across a raw cursor update.
            os.unlink(os.path.join(self.st, "loop.json"))
            with open(os.path.join(self.st, "cards.jsonl"), "a") as f:
                f.write(line(A, 1, "picked", "00:01:00") + "\n")
            with mock.patch.object(summaries, "RULE_VERSION", summaries.RULE_VERSION + 1):
                for read in ("sync", "next read"):
                    with contextlib.closing(records.tables.opened(self.st, ["cards"], config=config)) as db, db:
                        self.assertIsNone(db.execute("SELECT card FROM card WHERE card=?", (A,)).fetchone(), read)
                        self.assertFalse(summaries.current(db, self.st, config))
            with contextlib.closing(records.tables.opened(self.st, ["cards"], config=config)) as db, db:
                self.assertEqual(db.execute("SELECT card FROM card WHERE card=?", (A,)).fetchone(), (A,))
                self.assertTrue(summaries.current(db, self.st, config))

            with open(os.path.join(self.st, "loop.json"), "w") as f:
                json.dump(loop, f)
            with mock.patch.object(summaries, "RULE_VERSION", summaries.RULE_VERSION + 1):
                self.assertEqual(records.state.main(["state.py", self.st, "--rebuild"]), 0)
                with contextlib.closing(records.tables.connect(self.st)) as db:
                    self.assertEqual(summaries.meta(db)["code"], summaries.version())

    def test_unchanged_live_read_skips_card_rows_but_sees_new_append(self):
        records = asm.assemble.records
        f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args + ["panel=live"]))
        config = {"consts": rowsio.consts(f, *f.names()[1:]), "prices": {}}
        with mock.patch.dict(records.tables.MEMS, clear=True):
            first = records.copy(f, None, sys.stderr, config)[0]
            with mock.patch.object(records, "jload", wraps=records.jload) as decode, \
                    mock.patch.object(records.state, "answer", side_effect=AssertionError("unchanged samples or logs reread")):
                again = records.copy(f, None, sys.stderr, config)[0]
                self.assertIs(first.rows, again.rows)
                self.assertFalse(any('"startedAt"' in c.args[0] for c in decode.call_args_list))
            records.append(self.st, "samples", '{"time":"2026-11-10T00:00:00Z","slots":2}')
            sampled = records.copy(f, None, sys.stderr, config)[0]
            self.assertEqual(sampled.samples[-1]["slots"], 2)
            self.assertIs(first.rows, sampled.rows)
            records.append(self.st, "cards", line(A, 1, "picked", "00:01:00"))
            new = records.copy(f, None, sys.stderr, config)[0]
            self.assertIn(A, [x["card"] for x in new.rows["cards"]])
            self.assertGreater(new.revs["live"], first.revs["live"])

    def test_live_prices_do_not_miss_a_session_appended_to_a_lane_transcript(self):
        home = os.path.dirname(self.st)
        rw = os.path.join(home, "research")
        host = {"main": os.path.join(home, "main"), "repo": "example/ex", "lanes": {"research": {"worktree": rw}}}
        asm.write(os.path.join(home, "host.json"), json.dumps({"records": [host]}))
        transcript = os.path.join(home, ".claude", "projects", "main", "subagents", "lane.jsonl")
        row = {"type": "assistant", "cwd": rw, "timestamp": "2026-11-10T10:00:00Z", "message": {"model": "lane-model"}}
        other = os.path.join(home, ".claude", "projects", "other", "interactive.jsonl")
        unrelated = {**row, "cwd": os.path.join(home, "other")}
        asm.write(other, json.dumps(unrelated) + "\n")
        os.utime(other, (asm.NOW, asm.NOW))
        asm.write(transcript, "")
        for count in (1, 2):
            with open(transcript, "a", encoding="utf-8") as dst:
                dst.write(json.dumps({**row, "sessionId": str(count)}) + "\n")
            os.utime(transcript, (asm.NOW, asm.NOW))
            rc, out, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            seen = json.loads(out)["prices"]["seen"]
            self.assertEqual([x["sessions"] for x in seen if x["model"] == "lane-model"], [count])

        # An unrelated append must not reprice cards or reread unchanged transcripts.
        with open(other, "a", encoding="utf-8") as dst:
            dst.write(json.dumps({**unrelated, "sessionId": "other"}) + "\n")
        os.utime(other, (asm.NOW, asm.NOW))
        pricing = sys.modules["dashboard_limit_pricing"]
        with mock.patch.object(pricing, "lane_hits", wraps=pricing.lane_hits) as reads, \
                mock.patch.object(asm.assemble.parts, "priced", side_effect=AssertionError("repriced cards")):
            rc, out, err = asm.run_in(self.st, self.args + ["panel=live"])
        self.assertEqual(rc, 0, err)
        self.assertEqual([call.args[0] for call in reads.call_args_list], [other])
        self.assertEqual(json.loads(out)["prices"]["seen"], seen)

    def test_unchanged_live_request_does_not_reprice_or_rebuild_metrics(self):
        with open(os.path.join(self.st, "cards.jsonl"), "a", encoding="utf-8") as dst:
            dst.write(line(A, 11, "picked", "03:00:00") + "\n")
            dst.write(line(A, 11, "blocked", "03:01:00", result="blocked", reason="review: no-go") + "\n")
        args = [a for a in self.args if not a.startswith("now=")] + ["panel=live"]
        with mock.patch("time.time", return_value=asm.NOW) as clock, mock.patch.object(asm.assemble.procs, "dfk", return_value=1000) as disk:
            rc, first, err = asm.run_in(self.st, args)
            self.assertEqual(rc, 0, err)
            clock.return_value += 1
            disk.return_value += 1
            with mock.patch.object(asm.assemble.parts, "priced", side_effect=AssertionError("repriced")), \
                    mock.patch.object(asm.assemble.metrics, "cardruns", side_effect=AssertionError("rebuilt runs")), \
                    mock.patch.object(asm.assemble, "guardwindows", side_effect=AssertionError("read samples again")), \
                    mock.patch.object(asm.assemble, "projection", side_effect=AssertionError("rebuilt projection")):
                rc, second, err = asm.run_in(self.st, args)
            self.assertEqual(rc, 0, err)
            before, after = json.loads(first), json.loads(second)
            self.assertNotEqual(before["time"], after["time"])
            self.assertEqual(after["health"]["diskFreeKb"], 1001)
            self.assertEqual(after["time"], after["health"]["time"])
            self.assertEqual(after["metrics"]["today"]["waitMaxSec"], before["metrics"]["today"]["waitMaxSec"] + 1)
            with mock.patch.dict(asm.assemble.records.tables.MEMS, clear=True):
                rc, fresh, err = asm.run_in(self.st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual(after, json.loads(fresh))

    def test_archived_run_outside_live_window_is_not_never_run(self):
        old = [x.replace("2026-11-10", "2026-08-01") for x in (
            line(A, 50, "test", "00:01:00", times={"t/a.test.sh": 2}),
            line(A, 50, "landed", "00:02:00", sha="a" * 40))]
        asm.write(os.path.join(self.arch, "ended.jsonl"), "\n".join(old) + "\n")
        for panel in ("tests", "full"):
            asm.write(os.path.join(self.st, "snapshot.live.json" if panel == "tests" else "snapshot.json"), "{}")
            rc, out, err = asm.run_in(self.st, self.args + ["panel=" + panel])
            self.assertEqual(rc, 0, err)
            row = next(x for x in json.loads(out)["tests"]["files"] if x["file"] == "t/a.test.sh")
            self.assertEqual((row["everRun"], row["runsOnRecord"]), (True, 1))

    def test_full_and_heals_read_old_filed_issues_without_copying_all_records(self):
        old = [x.replace("2026-11-10", "2026-08-01") for x in (
            line(A, 50, "picked", "00:01:00"),
            line(A, 50, "bugproof", "00:02:00", speed={"file": "t/a.test.sh", "fix": "deleted"}),
            line(A, 50, "landed", "00:03:00", sha="a" * 40),
            line(B, 51, "landed", "00:04:00", sha="b" * 40))]
        asm.write(os.path.join(self.arch, "ended.jsonl"), "\n".join(old) + "\n")
        asm.write(os.path.join(self.st, "healsdropped.jsonl"), json.dumps(
            {"id": "h1", "dropped": {"why": "harm", "filed": 51, "time": "2026-11-09T00:00:00Z"}}) + "\n")
        asm.write(os.path.join(self.st, "testactions", "filed.jsonl"), json.dumps(
            {"event": "filed", "issue": 50, "file": "t/a.test.sh", "time": "2026-08-01T00:00:00Z"}) + "\n")
        answer = records.state.answer

        def limited(db, query, args):
            if query == "lines":
                self.assertNotIn(args[0], ("cards", "retried"), "panel copied the full history")
            return answer(db, query, args)

        with mock.patch.object(records.state, "answer", limited), mock.patch("time.time", return_value=asm.NOW):
            rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            self.assertIn("t/a.test.sh", json.loads(live)["testSummary"]["removed"])
            for name in ("snapshot.json", "snapshot.live.json"):
                asm.write(os.path.join(self.st, name), live)
            for panel in ("heals", "full", "tests"):
                rc, out, err = asm.run_in(self.st, self.args + ["panel=" + panel])
                self.assertEqual(rc, 0, err)
                if panel != "tests":
                    self.assertEqual(json.loads(out)["selfheals"]["dropped"][0]["dropped"]["state"], "landed")
                if panel != "heals":
                    files = json.loads(out)["tests"]["files"]
                    self.assertTrue(next(x for x in files if x["file"] == "t/a.test.sh")["removed"])

    def test_old_picks_and_branch_landings_survive_the_base_window(self):
        old = [x.replace("2026-11-10", "2026-08-01") for x in (
            line(A, 50, "picked", "00:01:00", title="picked"),
            line(A, 50, "build", "00:01:30", sec=3, model="claude-sonnet-4-5",
                 usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0}),
            line(A, 50, "review", "00:02:00", pick={"by": "auto", "choice": {"model": "m", "effort": None}, "group": "ex", "mode": "on"}),
            line(A, 50, "landed", "00:03:00", sha="a" * 40),
            line(B, 0, "picked", "01:00:00", branch="feature", title="branch"),
            line(B, 0, "landed", "01:01:00", sha="b" * 40))]
        self.gz("cards-2026-08.jsonl.gz", old)
        with mock.patch("time.time", return_value=asm.NOW):
            rc, out, err = asm.run_in(self.st, self.args + ["panel=base"])
        self.assertEqual(rc, 0, err)
        record = json.loads(out)
        self.assertIn(B, [x["card"] for x in record["branches"]])
        pick = next(x for x in record["cost"]["picks"] if x["group"] == "ex")
        self.assertEqual([pick[k] for k in ("cards", "landed", "firstTry", "usd")], [1, 1, 1, 3])

    def test_live_keeps_both_weeks_after_archive_upgrade(self):
        """A live read lost both reporting weeks and the last review after the cards moved."""
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE[:1] + [
            line(A, 1, "review", "00:02:00", stop="go", pick={
                "by": "auto", "choice": {"model": "m", "effort": None}, "group": "ex", "mode": "on"}),
            ARCHIVE[2], *[x.replace("11-10", "11-02") for x in ARCHIVE[1::2]]])
        with mock.patch.object(asm.assemble.procs, "dfk", return_value=1000), mock.patch("time.time", return_value=asm.NOW):
            rc, base, err = asm.run_in(self.st, self.args + ["panel=base"])
            self.assertEqual(rc, 0, err)
            with mock.patch.object(rowsio, "archived", side_effect=AssertionError("live read the archive")):
                rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
        full, live = json.loads(base), json.loads(live)
        for key in ("week", "prev"):
            self.assertEqual(live["metrics"][key], full["metrics"][key], key)
        self.assertEqual(live["metrics"]["rates"]["d7"], full["metrics"]["rates"]["d7"])
        self.assertEqual(live["cost"]["picks"], full["cost"]["picks"])
        self.assertEqual(live["reviewStops"], full["reviewStops"])

    def test_first_live_read_lost_recent_totals_and_requeued_old_landings(self):
        direct, renamed, retry, retained = (f"c20261001T0{n}0000-ex-0" for n in range(4))
        old = [x.replace("2026-11-10", "2026-10-01") for x in (
            line(direct, 0, "picked", "00:00:00"),
            line(direct, 0, "landed", "00:01:00", sha="c" * 40),
            line(renamed, 0, "picked", "01:00:00", entry="other"),
            line(renamed, 0, "landed", "01:01:00", sha="d" * 40))]
        self.gz("cards-2026-10.jsonl.gz", old)
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE)
        asm.write(os.path.join(self.arch, "ended.jsonl"), "\n".join(old + ARCHIVE) + "\n")
        # Open follow-up #11 keeps this old landing in current records, where live used to requeue it.
        current = [x.replace("2026-11-10", "2026-10-01") for x in (
            line(retained, 0, "picked", "03:00:00"),
            line(retained, 0, "landed", "03:01:00", sha="e" * 40, filing=True),
            line(retained, 0, "filed", "03:02:00", followups=[11]),
            line(retained, 0, "pushed", "03:03:00"))]
        asm.write(os.path.join(self.st, "cards.jsonl"), "\n".join(current + asm.CARDS) + "\n")
        asm.write(os.path.join(self.st, "retried.jsonl"), line(retry, 0, "picked", "02:00:00", entry="again") + "\n"
                  + line(retry, 0, "blocked", "02:01:00") + "\n")
        entries = [{"id": key, "card": card, "title": key, "released": True, "time": "2026-10-01T00:00:00Z"}
                   for key, card in (("first", direct), ("other", None), ("again", retry), ("kept", retained))]
        asm.write(os.path.join(self.st, "testactions", "cards.json"), json.dumps({"cards": entries}))
        with mock.patch("time.time", return_value=asm.NOW):
            rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            with contextlib.closing(asm.assemble.records.tables.connect(self.st)) as db:
                recent = db.execute("SELECT card FROM card WHERE archived=1 AND ended>=?", (asm.NOW - 14 * 86400,))
                self.assertEqual({cid for cid, in recent}, {A, B})
            rc, full, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
        live, full = json.loads(live), json.loads(full)
        self.assertEqual(live["metrics"]["week"], full["metrics"]["week"])
        q, expected = live["queue"], full["queue"]
        self.assertEqual([x["card"] for x in expected["cards"]], ["again"])
        self.assertEqual(q["cards"], expected["cards"])
        for key in ("ready", "waiting"):
            self.assertEqual(q["picks"][key], expected["picks"][key])

    def test_live_lost_checked_push_when_pre_upgrade_landing_left_recent(self):
        card = "c20261001T000000-ex-8"
        lines = [x.replace("2026-11-10", "2026-10-01") for x in (
            line(card, 8, "picked", "00:00:00"),
            line(card, 8, "landed", "00:01:00", sha="d" * 40, open=["D1"]),
            line(card, 8, "pushed", "00:02:00"),
            line(card, 8, "issue", "00:03:00"))]
        name = "cards-2026-10.jsonl.gz"
        self.gz(name, lines)
        asm.write(os.path.join(os.path.dirname(self.st), "github", "issues"), json.dumps([dict(asm.ISSUES[0], number=8)]))
        ended = os.path.join(self.arch, "ended.jsonl")
        asm.write(ended, "\n".join(lines[:-1]) + "\n")
        recent = os.path.join(self.arch, "recent.jsonl")

        def live():
            rc, out, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            snap = json.loads(out)
            self.assertNotIn(card, [r["card"] for r in snap["belt"]])
            self.assertIn((8, 1), [(r["issue"], r["landedOpen"]) for r in snap["open"]["held"]])

        def append_after_copy(f, stage):
            # A concurrent archive append must not expose a partial gzip member to the live reader.
            if stage == "copied":
                with open(os.path.join(self.arch, name), "ab") as dst:
                    dst.write(gzip.compress(b"next")[:5])

        with mock.patch("time.time", return_value=asm.NOW):
            asm.write(recent, "\n".join(lines) + "\n")
            live()
            asm.write(recent, "")
            live()
            # Updating the ended list should not reread old checks.
            with open(ended, "a", encoding="utf-8") as dst:
                dst.write(ARCHIVE[0] + "\n")
            with mock.patch.object(gzip, "open", side_effect=AssertionError("archive reread")), \
                    mock.patch.object(asm.assemble.procs, "snaphook", append_after_copy):
                live()

    def test_month_append_joins_split_card_without_archive_copies(self):
        """A review in a later month must extend the same card in the SQLite export."""
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE)
        rc, _, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        extra = [line(A, 1, "review", "00:08:00", stop="go")]
        self.gz("cards-2026-12.jsonl.gz", extra)
        rc, _, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args))
        c = rowsio.consts(f, *f.names()[1:])
        with contextlib.closing(records.tables.opened(self.st, records.summaries.SOURCES)) as db:
            archived, _, _, _ = records.summaries.export_rows(db)
        self.assertEqual(archived, rowsio.rows(ARCHIVE + extra, c))
        self.assertFalse([n for n in os.listdir(self.st) if n.startswith("cards.jsonl.archive")])

    def test_archived_shut_card_stops_warning_after_release(self):
        """An archive copy hid the retry, so the snapshot told the owner to retry a queued dependency."""
        a, b = ([line(card, n, "picked", "00:01:00"),
                 line(card, n, "closed", "00:02:00", reason="shut by the owner")] for card, n in ((A, 1), (B, 2)))
        self.gz("cards-2026-11.jsonl.gz", a + b)
        # Release moves A's last line out of the ended list. The archive still holds both cards.
        asm.write(os.path.join(self.st, "retried.jsonl"), a[-1] + "\n")
        asm.write(os.path.join(self.arch, "ended.jsonl"), b[-1] + "\n")
        issues = [{**asm.ISSUES[-1], "number": n, "body": body} for n, body in
                  ((1, ""), (2, ""), (11, "Depends on: #1, #2"))]
        asm.write(os.path.join(self.st, "..", "github", "issues"), json.dumps(issues))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        self.assertEqual([(x["issue"], x["dependency"], x["card"]) for x in snap["needsYou"]["shutDeps"]], [(11, 2, B)])
        waiting = next(w for w in snap["queue"]["waiting"] if w["issue"] == 11)
        self.assertEqual({w["issue"]: w["state"] for w in waiting["waitsOn"]}, {1: "queued", 2: "shut"})

    def test_part_waits_on_an_archived_part_off_main(self):
        """Bug caught (self-heals list, review E2): the snapshot read the landed commits main lacks (soff) from the live
        rows alone, while testpick() reads the ended list too (lib/testaction.sh). Part A landed with a commit main
        does not hold and was archived: the queue showed part B, which depends on A, waiting on nothing, while the pick
        keeps it back."""
        a = "c20261109T010000-ex-0"
        ls = [line(a, 0, "picked", "00:10:00", title="part A"), line(a, 0, "landed", "00:20:00", sha="f" * 40, product=True)]
        self.gz("cards-2026-11.jsonl.gz", ls)
        asm.write(os.path.join(self.arch, "ended.jsonl"), ls[1] + "\n")
        asm.write(os.path.join(self.st, "testactions", "cards.json"), json.dumps({"cards": [
            {"id": "e2", "card": None, "title": "Part B", "time": "2026-11-10T06:00:00Z", "body": f"Do it.\nDepends on: {a}",
             "released": True}]}))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual([c["waitsFor"] for c in json.loads(out)["queue"]["cards"]], [[a]], out[:600])


if __name__ == "__main__":
    unittest.main()
