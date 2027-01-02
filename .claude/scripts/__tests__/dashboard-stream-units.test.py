# SPDX-License-Identifier: Apache-2.0
"""units_snap() of dashboard_stream.py: the snapshot cut to what Pulse draws.

Bug it catches: each pushedCards row kept its whole landed line (about 35 KB), and the list keeps every card of an
open landing pull request, so the units feed of a project that merges at a release grew past the size cap of Pulse
(4.2 MB) and the pane refused it. Pulse reads only card and pr of a row (prCardsOf(), hooks/sources.ts)."""
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import select
import signal
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("dashboard_stream", os.path.join(HERE, "..", "dashboard_stream.py"))
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)


class UnitsSnap(unittest.TestCase):
    def test_live_feed_keeps_step_timings_without_card_history(self):
        steps = [{"card": "c1", "issue": 7, "steps": [{"step": "build", "sec": 42}]}]
        metrics = {"steps": steps, "projection": None, "rates": {"h24": {"n": 2}, "d7": {"n": 9}}}
        snap = {"metrics": dict(metrics, cards=[{"card": "old"}]), "cost": {"todayExact": 1.25}}
        self.assertEqual(ds.units_snap(snap), {"metrics": metrics, "cost": snap["cost"]})

    def test_pushed_rows_keep_only_what_units_reads(self):
        row = {"card": "c1", "issue": 7, "pr": 12, "day": "2026-01-02", "time": "2026-01-02T03:04:05Z", "sha": "a" * 40,
               "name": "#7", "landed": {"track": "x" * 30000, "body": "y" * 2000}}
        out = ds.units_snap({"pushedCards": [row] * 2000, "health": {"landingPr": {"number": 12, "merged": None}}})
        self.assertEqual(len(out["pushedCards"]), 2000, "a row was dropped: the pane counts the cards of the open pull request")
        self.assertEqual(out["pushedCards"][0], {"card": "c1", "pr": 12}, "a row keeps more than the card and pr the pane reads")
        self.assertLess(len(json.dumps(out)), 1_000_000, "2,000 pushed cards make the feed too large for /units")

    def test_only_rows_of_the_open_pull_request_stay(self):
        # Bug it catches: the pushes of other pull requests (pr 11), which prCardsOf() never counts, were kept in every
        # feed snapshot; the card the open pull request carried from a closed one (old1, pr 9) is counted, so it stays.
        rows = [{"card": "c1", "pr": 12}, {"card": "u1", "pr": 11}, {"card": "old1", "pr": 9}, None]
        lp = {"number": 12, "merged": None, "carried": ["old1"]}
        self.assertEqual(ds.units_snap({"pushedCards": rows, "health": {"landingPr": lp}})["pushedCards"],
                         [{"card": "c1", "pr": 12}, {"card": "old1", "pr": 9}])
        # With no open landing pull request (none, or it merged), the pane counts none, so none stays.
        merged = {**lp, "merged": "2026-01-02T03:04:05Z"}
        self.assertEqual(ds.units_snap({"pushedCards": rows, "health": {"landingPr": merged}})["pushedCards"], [])

    def test_full_test_keeps_running_and_runs(self):
        # Bug it catches: fullTest was cut to command and running, so Pulse took every engine for one that writes no
        # suiteStarted (hooks/sources.ts suiteStarts), and Actions showed a release stopped before its tests started
        # in place of the older full test result; and nulling an active fullTest.running object would make Pulse
        # offer Run full test suite while a run holds the lock.
        # Sending the failed files of every run bloated each update. Only an array signals support.
        running = {"pid": 42, "sha": "abc1234", "since": "2026-01-02T03:04:05Z"}
        snap = {"fullTest": {"command": True, "running": running, "runs": [{"failed": ["a"]}], "other": 1}}
        self.assertEqual(ds.units_snap(snap)["fullTest"], {"command": True, "running": running, "runs": []})
        self.assertEqual(ds.units_snap({"fullTest": {"command": True, "running": None}})["fullTest"], {"command": True, "running": None})
        self.assertNotIn("runs", ds.units_snap({"fullTest": {"runs": None}})["fullTest"])


class StreamDoc(unittest.TestCase):
    def test_beats_confirm_only_the_last_successful_read_for_board_and_pulse(self):
        # The feed kept beating after a snapshot error, making the kept cards look current.
        with tempfile.TemporaryDirectory() as out, mock.patch.object(ds.time, "time", return_value=1700000000) as clock:
            f = ds.Feed(out, "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
            rec = f.recs[0]
            read = ds.iso(clock.return_value)
            f.take(rec, {"type": "snapshot", "snap": {"snapshotAt": read}})
            # At idle refresh, same used to erase the confirmation until the next beat.
            for elapsed, event, confirmed in (
                (290, {"type": "beat"}, True),
                (10, {"type": "same", "snapshotAt": read}, True),
                (1, {"type": "error", "error": "snapshot failed"}, False),
                (9, {"type": "beat"}, False),
            ):
                clock.return_value += elapsed
                f.take(rec, event)
                expected = {"sample": {"readAt": read, "at": ds.iso(clock.return_value)}} if confirmed else {}
                with open(os.path.join(out, ds.ALIVE)) as fp:
                    self.assertEqual(json.load(fp).get("beats", {}), expected)
                with open(os.path.join(out, "units-feed.json")) as fp:
                    pulse = json.load(fp)
                    self.assertEqual(pulse["stream"].get("beats", {}), expected)
                    self.assertEqual(pulse["records"][0]["readAt"], read)

    def test_rebuilding_names_when_the_kept_snapshot_was_made(self):
        # Bug it catches: stream.rebuilding gave only the lag counted when stream.json was written, which a beat does
        # not write, so Health's "Behind" kept the same minutes between two content lines. keptAt lets it count on.
        f = ds.Feed("/nonexistent/stream.json", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
        kept = 1_700_000_000
        f.recs[0].update(up=True, snap={}, heardAt=kept + 300, keptAt=kept)
        got = f.doc()["stream"]["rebuilding"]
        self.assertEqual([(x["repo"], x["keptAt"]) for x in got], [("sample", "2023-11-14T22:13:20Z")])
        self.assertGreater(got[0]["lag"], 0, "the lag the units pane reads is still given")

    def test_a_repeat_refusal_neither_rewrites_stream_json_nor_builds_data_js(self):
        # Bug it catches: down() rewrote stream.json and asked for a data.js build on every refusal of a host that
        # stays down with the same error, though nothing in the record changed.
        with tempfile.TemporaryDirectory() as out:
            f = ds.Feed(out, "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
            f.recs[0].update(up=True, snap={})
            f.down(f.recs[0], "ssh: connection refused", True)
            self.assertTrue(f.doc()["records"][0]["unreachable"], "a refused connection must suppress push warnings")
            self.assertTrue(f.dirty.is_set(), "the first refusal changes the stream to down: data.js is built")
            os.remove(os.path.join(out, "stream.json"))
            f.dirty.clear()
            f.urgent.clear()
            f.down(f.recs[0], "ssh: connection refused", True)
            self.assertFalse(os.path.exists(os.path.join(out, "stream.json")), "a repeat refusal rewrote stream.json")
            self.assertFalse(f.dirty.is_set() or f.urgent.is_set(), "a repeat refusal asked for a data.js build")
            f.down(f.recs[0], "ssh: no route to host", True)
            self.assertTrue(f.dirty.is_set() and os.path.exists(os.path.join(out, "stream.json")), "a new error is still written")

    def test_an_identical_refusal_retries_a_failed_down_write(self):
        # Bug it catches: if put() fails on the first refusal, stream.json keeps the previous live state; a repeat
        # identical refusal has changed=False and must still retry writing stream.json through owed and wake publish.
        with tempfile.TemporaryDirectory() as out:
            f = ds.Feed(out, "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
            f.recs[0].update(up=True, snap={"health": {"loop": True}}, heardAt=time.time())
            f.write(whole=True)
            stream_path = os.path.join(out, "stream.json")
            with open(stream_path) as fp:
                self.assertTrue(json.load(fp)["stream"]["live"])
            with mock.patch.object(ds, "put", return_value=False):
                f.down(f.recs[0], "ssh: connection refused", True)
            self.assertTrue(f.owed, "a failed down write did not mark owed")
            with open(stream_path) as fp:
                self.assertTrue(json.load(fp)["stream"]["live"], "failed put() must leave the still-live stream.json")
            f.dirty.clear()
            f.urgent.clear()
            f.down(f.recs[0], "ssh: connection refused", True)
            self.assertFalse(f.owed, "the retry on a repeat refusal left owed set")
            self.assertTrue(f.dirty.is_set() and f.urgent.is_set(), "the owed retry did not wake the publisher")
            with open(stream_path) as fp:
                doc = json.load(fp)
            self.assertFalse(doc["stream"]["live"], "the repeat refusal did not replace the still-live stream.json")
            self.assertEqual(doc["stream"]["error"], "ssh: connection refused")
            # Once written, a further identical refusal neither rewrites stream.json nor wakes the publisher.
            f.dirty.clear()
            f.urgent.clear()
            os.remove(stream_path)
            f.down(f.recs[0], "ssh: connection refused", True)
            self.assertFalse(os.path.exists(stream_path), "a repeat refusal after retry rewrote stream.json")
            self.assertFalse(f.dirty.is_set() or f.urgent.is_set())

    def test_a_loop_line_with_no_counts_clears_the_kept_counts(self):
        # Bug it catches: a loop that starts while the snapshot rebuilds writes loop.json with no counts (sayself);
        # the feed laid null over recordsNow only, so Pulse fell back to the kept health.building 1 and showed
        # a card building when none was.
        f = ds.Feed("/nonexistent", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
        kept = {"health": {"loop": False, "building": 1, "waitingCount": 2}, "recordsNow": {"building": 1, "waitingCount": 2}}
        f.recs[0].update(up=True, snap=kept, keptAt=1_700_000_000)
        f.take_loop(f.recs[0], {"type": "loop", "loopNow": {"loop": True, "building": None, "waitingCount": None}}, 1_700_000_010)
        snap = f.doc()["records"][0]["snap"]
        self.assertEqual(snap["health"], {"loop": True, "building": None, "waitingCount": None})
        self.assertEqual(snap["recordsNow"], {"building": None, "waitingCount": None})

    def test_clocked_says_whether_read_at_was_moved_by_a_host_clock_line(self):
        # Bug it catches: readAt of a snapshot read over ssh before any clock line is the host's date, not moved by how
        # far its clock is ahead, and Pulse could not tell it from a moved one, so it put a kept snapshot's older test
        # map over the map a fetch read after it. clocked is true only for a readAt that clock_ahead() moved.
        f = ds.Feed("/nonexistent", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], "owner@lab")
        rec, now = f.recs[0], 1_700_000_100
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2023-11-14T22:13:20Z"}}, now)
        self.assertIs(f.doc()["records"][0]["clocked"], False, "a snapshot read before any clock line is published as clocked")
        rec["ahead"] = 20
        f.take_same(rec, {"type": "same", "snapshotAt": "2023-11-14T22:14:00Z"}, now + 60)
        self.assertIs(f.doc()["records"][0]["clocked"], True, "a same line dated after a clock line is not published as clocked")
        rec["ahead"] = None
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2023-11-14T22:15:00Z"}}, now + 120)
        self.assertIs(f.doc()["records"][0]["clocked"], False, "a snapshot read with no clock line kept clocked from the line before")

    def test_record_live_stays_true_when_another_project_fails(self):
        # Bug it catches (h9208cf3a21e2): doc() exposed only the aggregate stream.live, which turned false when a second
        # project's snapshot failed, making Pulse poll testmap over ssh for the healthy first project.
        f = ds.Feed("/nonexistent", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main",
                    [("bakery", "/w/bakery"), ("oven", "/w/oven")], "owner@lab")
        now = 1_700_000_100
        f.take_snap(f.recs[0], {"type": "snapshot", "snap": {"snapshotAt": "2023-11-14T22:13:20Z"}}, now)
        f.take_snap(f.recs[1], {"type": "snapshot", "snap": {"snapshotAt": "2023-11-14T22:13:20Z"}}, now)
        f.take_error(f.recs[1], {"type": "error", "error": "snapshot failed"}, now + 5)
        doc = f.doc()
        self.assertIs(doc["stream"]["live"], False)
        self.assertEqual([(r["repo"], r.get("live")) for r in doc["records"]], [("bakery", True), ("oven", False)])
        self.assertFalse(doc["records"][1]["unreachable"], "a failed snapshot is not a lost connection")

    def test_a_clean_tick_refreshes_heartbeat_and_idle_files_without_rewriting_stream_json(self):
        # Bug it catches: write(whole=False) short-circuited `whole and not self._write(whole=whole)` when owed was
        # False, so unchanged ticks skipped refreshing stream-alive.json, idle.json and units-feed.json.
        with tempfile.TemporaryDirectory() as out:
            f = ds.Feed(out, "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
            now = time.time()
            f.recs[0].update(up=True, snap={"health": {"loop": True}}, heardAt=now - 20)
            f.content = now
            f.write(whole=True)
            stream_path = os.path.join(out, "stream.json")
            with open(stream_path, "w") as fp:
                fp.write('{"kept":true}')
            f.recs[0]["heardAt"] = now
            f.content = now - ds.IDLE_AFTER - 5
            f.write(whole=False)
            with open(stream_path) as fp:
                self.assertEqual(fp.read(), '{"kept":true}', "a clean tick rewrote stream.json")
            with open(os.path.join(out, ds.ALIVE)) as fp:
                self.assertEqual(json.load(fp), {"heardAt": ds.iso(now), "host": "host"})
            with open(os.path.join(out, ds.IDLE)) as fp:
                self.assertTrue(json.load(fp)["idle"], "a clean tick did not refresh idle.json")
            with open(os.path.join(out, "units-feed.json")) as fp:
                self.assertEqual(json.load(fp)["stream"]["heardAt"], ds.iso(now))
            self.assertFalse(f.owed)
            self.assertFalse(f.dirty.is_set() or f.urgent.is_set(), "a clean tick asked for a data.js build")

    def test_a_failed_whole_write_sets_owed_and_retries_on_the_next_tick(self):
        # Bug it catches: a failed whole write must mark owed and retry stream.json (plus wake the publisher) on the
        # next tick, while a failed non-whole tick must not mark owed or cause redundant whole writes.
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, "feed")
            f = ds.Feed(out, "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
            now = time.time()
            f.recs[0].update(up=True, snap={"health": {"loop": True}}, heardAt=now)
            with contextlib.redirect_stderr(io.StringIO()):
                f.write(whole=True)
            self.assertTrue(f.owed, "a failed whole write did not mark owed")
            self.assertFalse(f.dirty.is_set() or f.urgent.is_set())
            # Still failing on the next tick keeps owed set without waking the publisher.
            with contextlib.redirect_stderr(io.StringIO()):
                f.write(whole=False)
            self.assertTrue(f.owed, "a still-failing retry cleared owed")
            self.assertFalse(f.dirty.is_set() or f.urgent.is_set())
            # Once the output folder exists, the next tick retries the whole write and wakes the publisher.
            os.mkdir(out)
            f.write(whole=False)
            self.assertFalse(f.owed, "a succeeded retry left owed set")
            self.assertTrue(f.dirty.is_set() and f.urgent.is_set(), "a succeeded retry did not wake the publisher")
            stream_path = os.path.join(out, "stream.json")
            with open(stream_path) as fp:
                self.assertEqual(json.load(fp)["records"][0]["snap"], {"health": {"loop": True}})
            # A later clean tick does not rewrite stream.json, and a failed clean tick does not mark owed.
            f.dirty.clear()
            f.urgent.clear()
            os.remove(stream_path)
            f.write(whole=False)
            self.assertFalse(os.path.exists(stream_path), "a clean tick after retry rewrote stream.json")
            self.assertFalse(f.dirty.is_set() or f.urgent.is_set())
            f.out = os.path.join(tmp, "gone")
            with contextlib.redirect_stderr(io.StringIO()):
                f.write(whole=False)
            self.assertFalse(f.owed, "a failed non-whole tick marked owed")

    def test_merged_overlays_cards_without_mutating_base_snapshot_or_copying_unmodified_panels(self):
        # Bug it catches: merged() deep-copied the entire snapshot on every overlay update, and copying only top-level
        # dicts without isolating modified cards, track and files mutates the base snapshot or leaks overlay edits.
        base = {
            "health": {"loop": True},
            "landed": [{"card": "old1"}],
            "pushedCards": [{"card": "old1", "pr": 12}],
            "belt": [
                {"card": "c-landed", "landed": True, "live": {"turns": 1}},
                {
                    "card": "c-active",
                    "landed": False,
                    "tokens": {"claude": 10, "codex": 0},
                    "usd": 0.1,
                    "live": {"turns": 1, "action": "Read"},
                    "track": {"stage": "test", "files": {"run": 1, "of": 3, "failed": ["a.test.sh"]}},
                },
                {"card": "c-ended", "landed": False, "live": {"turns": 4}},
                {
                    "card": "c-no-files",
                    "landed": False,
                    "live": {"turns": 2},
                    "track": {"stage": "build", "files": {"run": 0, "of": 2, "failed": []}},
                },
            ],
        }
        overlay = {
            "c-active": {
                "tokens": {"claude": 25, "codex": 0},
                "usd": 0.25,
                "usdKnown": 0.25,
                "notPriced": 0,
                "reading": True,
                "atEnd": True,
                "live": {"turns": 3, "action": "Edit"},
                "files": {"run": 2, "of": 3, "failed": ["b.test.sh"]},
            },
            "c-no-files": {
                "tokens": {"claude": 5, "codex": 0},
                "usd": 0.05,
                "usdKnown": 0.05,
                "notPriced": 0,
                "reading": True,
                "atEnd": False,
                "live": {"turns": 3, "action": "Bash"},
                "files": None,
            },
        }
        rec = {"snap": base, "overlay": overlay, "keptAt": None, "loopNow": None}
        out = ds.Feed.merged(rec)
        # Publication order and unmodified panel/card identity stay intact without deep-copying.
        self.assertEqual([c["card"] for c in out["belt"]], ["c-landed", "c-active", "c-ended", "c-no-files"])
        self.assertIs(out["health"], base["health"], "unmodified panel health was deep-copied")
        self.assertIs(out["landed"], base["landed"], "unmodified panel landed was deep-copied")
        self.assertIs(out["pushedCards"], base["pushedCards"], "unmodified panel pushedCards was deep-copied")
        self.assertIs(out["belt"][0], base["belt"][0], "landed belt card was unnecessarily copied")
        # Overlaid fields and nested track.files are updated, and ended cards clear live.
        self.assertEqual(out["belt"][1]["track"]["files"], {"run": 2, "of": 3, "failed": ["b.test.sh"]})
        self.assertIs(out["belt"][1]["atEnd"], True)
        self.assertEqual(out["belt"][1]["usd"], 0.25)
        self.assertIsNone(out["belt"][2]["live"])
        # Mutating returned track and files containers does not mutate base snapshot or overlay.
        out["belt"][1]["track"]["stage"] = "mutated"
        out["belt"][1]["track"]["files"]["run"] = 99
        out["belt"][1]["track"]["files"]["failed"].append("mutated.test.sh")
        out["belt"][3]["track"]["files"]["run"] = 77
        self.assertEqual(base["belt"][1]["track"], {"stage": "test", "files": {"run": 1, "of": 3, "failed": ["a.test.sh"]}})
        self.assertEqual(base["belt"][1]["live"], {"turns": 1, "action": "Read"})
        self.assertEqual(base["belt"][2]["live"], {"turns": 4})
        self.assertEqual(base["belt"][3]["track"], {"stage": "build", "files": {"run": 0, "of": 2, "failed": []}})
        self.assertEqual(overlay["c-active"]["files"], {"run": 2, "of": 3, "failed": ["b.test.sh"]})
        # Combined with keptAt + loopNow, base snapshot and unmodified panels still stay unmutated and uncopied.
        rec["keptAt"] = 1_700_000_000
        rec["loopNow"] = {"loop": False, "building": 0, "waitingCount": 1}
        out2 = ds.Feed.merged(rec)
        self.assertEqual(out2["health"], {"loop": False, "building": 0, "waitingCount": 1})
        self.assertEqual(base["health"], {"loop": True})
        self.assertIs(out2["landed"], base["landed"])

    def test_read_handles_partial_lines_multiline_chunks_and_buffer_bounds(self):
        # Bug it catches: read() concatenated immutable bytes chunks and re-split the whole tail with no line cap,
        # risking quadratic allocations on partial/multi-line chunks and unbounded memory on a line without a newline.
        f = ds.Feed("/nonexistent", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
        rec = f.recs[0]
        proc = types.SimpleNamespace(stdout=types.SimpleNamespace(fileno=lambda: 7), stdin=object())

        def run_chunks(chunks):
            events, answers = [], []
            it = iter(chunks)
            with mock.patch.object(ds.select, "select", return_value=([7], [], [])), \
                 mock.patch.object(ds.os, "read", side_effect=lambda _fd, _n: next(it, b"")), \
                 mock.patch.object(f, "take", side_effect=lambda _r, ev: (events.append(ev), ev.get("type") == "snapshot")[1]), \
                 mock.patch.object(f, "answer", side_effect=lambda _r, _s: answers.append(True)):
                got, quiet = f.read(rec, proc)
            return got, quiet, events, answers

        # Multi-line chunk, partial-line carry across chunks, and a newline arriving in its own chunk.
        got, quiet, events, answers = run_chunks([
            b'{"type":"hello"}\n{"type":"beat"}\n{"type":"sna',
            b'pshot","snap":{"id":',
            b'1}}\n{"type":"clock","at":12',
            b'3}',
            b'\n',
            b'',
        ])
        self.assertEqual((got, quiet), (True, False))
        self.assertEqual(events, [
            {"type": "hello"},
            {"type": "beat"},
            {"type": "snapshot", "snap": {"id": 1}},
            {"type": "clock", "at": 123},
        ])
        self.assertEqual(len(answers), 2)

        # Bounded buffer: a burst of small valid lines over BUF_MAX and an exact-limit line pass; oversized lines are
        # dropped through their newline so their tails are never parsed as separate events, and later lines still arrive.
        exact = b'{"type":"beat","p":"' + b'a' * 26 + b'"}'
        self.assertEqual(len(exact), 48)
        err = io.StringIO()
        with mock.patch.object(ds, "BUF_MAX", 48), contextlib.redirect_stderr(err):
            got2, quiet2, events2, _ = run_chunks([
                b'{"type":"beat"}\n' * 4,
                exact + b'\n',
                b'{"type":"big","x":"' + b'a' * 20,
                b'b' * 20,
                b'c' * 20,
                b'{"type":"error"}\n{"type":"beat","ok":1}\n',
                b'{"type":"big","x":"' + b'z' * 40 + b'"}\n{"type":"beat","ok":2}\n',
                b'{"type":"big","x":"' + b'm' * 10,
                b'n' * 30 + b'"}\n{"type":"beat","ok":3}\n',
                b'',
            ])
        self.assertEqual((got2, quiet2), (False, False))
        self.assertEqual(events2, [
            {"type": "beat"},
            {"type": "beat"},
            {"type": "beat"},
            {"type": "beat"},
            {"type": "beat", "p": "a" * 26},
            {"type": "beat", "ok": 1},
            {"type": "beat", "ok": 2},
            {"type": "beat", "ok": 3},
        ])
        self.assertEqual(len(err.getvalue().strip().splitlines()), 3, "each oversized line logs once when dropped")

    def test_follow_keeps_remote_watch_ssh_explicitly_non_multiplexed(self):
        # Bug it catches: dashboard_stream.py watch streams omitted ControlMaster=no/ControlPath=none, allowing user
        # SSH multiplexing config to share a mux socket whose reset disrupts the long-lived SSE feed.
        class _Stop(Exception):
            pass

        seen = []

        def fake_popen(argv, **_kw):
            seen.append(argv)
            raise _Stop()

        remote = ds.Feed("/nonexistent", "/nonexistent", "/nonexistent/main", "host", "/srv/main", [("sample", "/srv/main")], "user@buildhost")
        with mock.patch.object(ds.subprocess, "Popen", side_effect=fake_popen), self.assertRaises(_Stop):
            remote.follow(remote.recs[0])
        local = ds.Feed("/nonexistent", "/nonexistent", "/nonexistent/main", "host", "/srv/main", [("sample", "/srv/main")], None)
        with mock.patch.object(ds.subprocess, "Popen", side_effect=fake_popen), self.assertRaises(_Stop):
            local.follow(local.recs[0])

        r_argv, l_argv = seen
        r_opts = [r_argv[i + 1] for i in range(1, len(r_argv) - 2) if r_argv[i] == "-o"]
        self.assertEqual(r_argv[0], "ssh")
        for want in ("BatchMode=yes", "ConnectTimeout=5", "ServerAliveInterval=15", "ServerAliveCountMax=4",
                     "ControlMaster=no", "ControlPath=none"):
            self.assertIn(want, r_opts)
        self.assertEqual(r_argv[-2], "user@buildhost")
        self.assertEqual(l_argv[:2], ["bash", "-c"])


class FiguresCoalescing(unittest.TestCase):
    def _wait_unlocked(self, path):
        # A killed process drops its lock when the system ends it, which can be after the feed has exited.
        deadline = time.monotonic() + 10
        with open(path, "a+") as lfp:
            while True:
                try:
                    return fcntl.flock(lfp.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    self.assertLess(time.monotonic(), deadline, "a killed publish still holds .publish.lock")
                    time.sleep(0.02)

    @staticmethod
    def _live(tokens, turns, action="Read", last_output_at="2026-01-02T03:04:06Z"):
        return {
            "type": "live",
            "cards": {
                "c1": {
                    "tokens": {"claude": tokens, "codex": 0},
                    "usd": round(tokens * 0.01, 2),
                    "usdKnown": round(tokens * 0.01, 2),
                    "notPriced": 0,
                    "reading": True,
                    "atEnd": False,
                    "live": {"turns": turns, "action": action, "lastOutputAt": last_output_at},
                }
            },
        }

    def _seeded_feed(self, out):
        f = ds.Feed(out, "/nonexistent/dashboard.sh", "/nonexistent/main", "host", "/nonexistent/main",
                    [("sample", "/nonexistent/main")], None)
        rec = f.recs[0]
        snap = {
            "type": "snapshot",
            "snap": {
                "snapshotAt": "2026-01-02T03:04:05Z",
                "historySum": "sum-1",
                "day": "2026-01-02",
                "health": {"loop": True},
                "belt": [{
                    "card": "c1",
                    "landed": False,
                    "tokens": {"claude": 1, "codex": 0},
                    "usd": 0.01,
                    "usdKnown": 0.01,
                    "notPriced": 0,
                    "reading": True,
                    "atEnd": False,
                    "live": {"turns": 1, "action": "Read", "lastOutputAt": "2026-01-02T03:04:05Z"},
                }],
            },
        }
        f.take(rec, snap)
        f.take(rec, self._live(10, 1))
        f.dirty.clear()
        f.urgent.clear()
        return f, rec

    @staticmethod
    def _stat_sig(path):
        st = os.stat(path)
        return (st.st_mtime_ns, st.st_size, st.st_ino)

    @staticmethod
    def _card(path):
        with open(path) as fp:
            return json.load(fp)["records"][0]["snap"]["belt"][0]

    @staticmethod
    def _fake_popen(fn):
        class _FakeProc:
            def __init__(self, res):
                self.pid = 4242
                self.returncode = res.returncode
                self.stdout = io.StringIO()
                self.stderr = io.StringIO()
                self._res = res

            def communicate(self, timeout=None):
                return "", self._res.stderr

            def wait(self, timeout=None):
                return self.returncode

        return lambda argv, **kw: _FakeProc(fn(argv, **kw))

    @staticmethod
    def _publish_recorder(stream_path):
        published = []

        def fake_publish(*_a, **_kw):
            with open(stream_path) as fp:
                published.append(json.load(fp)["records"][0]["snap"]["belt"][0])
            return types.SimpleNamespace(returncode=0, stderr="")

        return published, fake_publish

    def test_figures_and_action_burst_coalesces_stream_json_until_publish(self):
        # Bug it catches: figures-only live events synchronously rewrote stream.json on every tick during active
        # builds, rotating stream.json's stat signature (which invalidates LEDGER_KEYS on GET /history) even though
        # publish_next() defers figures-only data.js rebuilds for SLOW seconds.
        with tempfile.TemporaryDirectory() as out:
            f, rec = self._seeded_feed(out)
            stream_path = os.path.join(out, "stream.json")
            sig0 = self._stat_sig(stream_path)
            f.content = time.time() - ds.IDLE_AFTER - 10

            units = os.path.join(out, "units-feed.json")
            # A burst used to project and replace the entire Pulse feed on every line.
            with mock.patch.object(ds, "units_doc", wraps=ds.units_doc) as project:
                f.take(rec, self._live(20, 2, last_output_at="2026-01-02T03:04:07Z"))
                f.take(rec, {"type": "beat"})
                f.take(rec, self._live(30, 3, last_output_at="2026-01-02T03:04:08Z"))
                f.take(rec, self._live(40, 4, last_output_at="2026-01-02T03:04:09Z"))
                project.assert_not_called()
            self.assertEqual(self._card(units)["live"]["turns"], 1)
            f.write(whole=False, refresh_units=True)

            self.assertEqual(self._stat_sig(stream_path), sig0, "figures-only burst rewrote stream.json")
            self.assertEqual(self._card(stream_path)["tokens"], {"claude": 10, "codex": 0})
            self.assertTrue(f.stream_pending, "figures-only burst did not mark stream_pending")
            self.assertTrue(f.dirty.is_set(), "figures-only burst did not wake publisher")
            self.assertFalse(f.urgent.is_set(), "figures-only burst marked urgent")
            self.assertFalse(f.owed)
            units_card = self._card(units)
            self.assertEqual(units_card["tokens"], {"claude": 40, "codex": 0})
            self.assertEqual(units_card["live"]["turns"], 4)
            with open(os.path.join(out, ds.ALIVE)) as fp:
                alive = json.load(fp)
                self.assertEqual(alive["host"], "host")
                self.assertIsNotNone(alive["heardAt"])
            with open(os.path.join(out, ds.IDLE)) as fp:
                self.assertFalse(json.load(fp)["idle"], "figures-only live events did not clear idle.json")

            # Pending figures must not hold back a new Pulse action or force an early stream.json write.
            f.take(rec, self._live(41, 4, last_output_at="2026-01-02T03:04:09Z"))
            f.take(rec, self._live(41, 4, action="Edit", last_output_at="2026-01-02T03:04:09Z"))
            self.assertEqual(self._card(units)["live"]["action"], "Edit")
            self.assertEqual(self._stat_sig(stream_path), sig0, "action alone rewrote stream.json")
            self.assertFalse(f.urgent.is_set())

            f.take(rec, self._live(42, 4, action="Edit", last_output_at="2026-01-02T03:04:09Z"))
            published, fake_publish = self._publish_recorder(stream_path)
            with mock.patch.object(ds, "SLOW", 0.0), mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                f.publish_next()

            self.assertEqual(len(published), 1)
            self.assertEqual(published[0]["tokens"], {"claude": 42, "codex": 0})
            self.assertEqual(published[0]["live"]["turns"], 4)
            self.assertEqual(published[0]["live"]["action"], "Edit")
            self.assertFalse(f.stream_pending or f.dirty.is_set() or f.owed)
            self.assertEqual(self._card(units)["tokens"]["claude"], 41)
            f.write(whole=False, refresh_units=True)
            self.assertEqual(self._card(units)["tokens"]["claude"], 42)

            # A clean tick must keep Pulse fresh without replacing identical bytes.
            os.utime(units, (1, 1))
            before = os.stat(units)
            f.write(whole=False, refresh_units=True)
            after = os.stat(units)
            self.assertEqual(after.st_ino, before.st_ino)
            self.assertGreater(after.st_mtime_ns, before.st_mtime_ns)

    def test_step_change_clears_stale_live_data_immediately_without_duplicate_write(self):
        with tempfile.TemporaryDirectory() as out:
            f, rec = self._seeded_feed(out)
            stream_path = os.path.join(out, "stream.json")
            sig0 = self._stat_sig(stream_path)

            f.take(rec, self._live(20, 2))
            f.take(rec, self._live(25, 3))
            self.assertEqual(self._stat_sig(stream_path), sig0)
            self.assertTrue(f.stream_pending)

            # When the step changes, watch.py omits the card until the next snapshot.
            f.take(rec, {"type": "live", "cards": {}})
            self.assertFalse(f.stream_pending, "urgent change did not clear stream_pending")
            self.assertTrue(f.urgent.is_set() and f.dirty.is_set())
            sig1 = self._stat_sig(stream_path)
            self.assertNotEqual(sig1, sig0)
            self.assertIsNone(self._card(stream_path)["live"])

            published, fake_publish = self._publish_recorder(stream_path)
            with mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds, "put", wraps=ds.put) as put_spy, \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                f.publish_next()

            self.assertEqual(put_spy.call_count, 0, "publish_next() rewrote stream.json after urgent write already flushed it")
            self.assertEqual(self._stat_sig(stream_path), sig1)
            self.assertEqual(len(published), 1)
            self.assertIsNone(published[0]["live"])

    def test_failed_publish_flush_sets_owed_skips_publish_and_retries_on_next_tick(self):
        # Bug it catches: if flushing pending figures in publish_next() fails, running --publish would publish stale
        # stream.json and clearing pending/owed would lose the update; retrying on the next tick must write stream.json
        # and wake the publisher urgently, while gone must block both flush and publish.
        with tempfile.TemporaryDirectory() as out:
            f, rec = self._seeded_feed(out)
            stream_path = os.path.join(out, "stream.json")
            f.take(rec, self._live(25, 3))
            self.assertTrue(f.stream_pending and f.dirty.is_set())

            published, fake_publish = self._publish_recorder(stream_path)
            with mock.patch.object(ds, "SLOW", 0.0), mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds, "put", return_value=False), \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                f.publish_next()

            self.assertEqual(published, [], "failed flush still launched --publish on stale stream.json")
            self.assertTrue(f.owed and f.stream_pending, "failed flush did not preserve owed and stream_pending")
            self.assertEqual(self._card(stream_path)["tokens"], {"claude": 10, "codex": 0})

            # Next clean tick retries the owed stream.json write and wakes the publisher urgently.
            f.write(whole=False)
            self.assertFalse(f.owed or f.stream_pending)
            self.assertTrue(f.urgent.is_set() and f.dirty.is_set())
            self.assertEqual(self._card(stream_path)["tokens"], {"claude": 25, "codex": 0})

            with mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds, "put", wraps=ds.put) as put_spy, \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                f.publish_next()

            self.assertEqual(put_spy.call_count, 0)
            self.assertEqual(len(published), 1)
            self.assertEqual(published[0]["tokens"], {"claude": 25, "codex": 0})

            # Once gone is set (host file changed), publish_next() must neither rewrite stream.json nor run --publish.
            f.take(rec, self._live(35, 4))
            f.gone = True
            with mock.patch.object(ds, "SLOW", 0.0), mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                f.publish_next()
            self.assertEqual(len(published), 1, "publish_next() ran --publish after gone was set")
            self.assertEqual(self._card(stream_path)["tokens"], {"claude": 25, "codex": 0})

    def test_concurrent_figures_update_during_publisher_flush_is_not_lost(self):
        # Bug it catches: clearing dirty after flushing stream_pending in publish_next() wipes out dirty set by a
        # concurrent figures-only take() that ran during/right after the flush, stranding the newer figures in memory.
        with tempfile.TemporaryDirectory() as out:
            f, rec = self._seeded_feed(out)
            stream_path = os.path.join(out, "stream.json")
            f.take(rec, self._live(20, 2))

            in_flush, take_entered, allow_flush_end, take_done = (threading.Event() for _ in range(4))
            published, fake_publish = self._publish_recorder(stream_path)
            real_put, real_write, real_flush = ds.put, f.write, f.flush_stream
            first_whole = [True]

            def gated_put(out_dir, d, whole=True, idle=None, *args):
                if whole and first_whole[0]:
                    first_whole[0] = False
                    in_flush.set()
                    self.assertTrue(allow_flush_end.wait(5), "test barrier allow_flush_end timed out")
                return real_put(out_dir, d, whole, idle, *args)

            def gated_flush():
                ok = real_flush()
                self.assertTrue(take_done.wait(5), "concurrent take() did not finish after flush released wlock")
                return ok

            def run_take():
                f.take(rec, self._live(30, 3))
                take_done.set()

            with mock.patch.object(ds, "SLOW", 0.0), mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds, "put", side_effect=gated_put), \
                    mock.patch.object(f, "write", side_effect=lambda *a, **kw: (take_entered.set(), real_write(*a, **kw))[1]), \
                    mock.patch.object(f, "flush_stream", side_effect=gated_flush), \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                pub_t = threading.Thread(target=f.publish_next)
                pub_t.start()
                self.assertTrue(in_flush.wait(5), "publisher did not enter flush_stream()")
                take_t = threading.Thread(target=run_take)
                take_t.start()
                self.assertTrue(take_entered.wait(5), "concurrent take() did not reach write()")
                allow_flush_end.set()
                pub_t.join(5)
                take_t.join(5)

            self.assertFalse(pub_t.is_alive() or take_t.is_alive())
            self.assertEqual([c["tokens"] for c in published], [{"claude": 20, "codex": 0}])
            self.assertTrue(f.stream_pending, "concurrent figures-only update lost stream_pending")
            self.assertTrue(f.dirty.is_set(), "publish_next() cleared dirty set by concurrent figures-only update")

            # A subsequent publish_next() flushes and publishes the concurrent update.
            with mock.patch.object(ds, "SLOW", 0.0), mock.patch.object(ds, "GAP", 0.0), \
                    mock.patch.object(ds.subprocess, "Popen", side_effect=self._fake_popen(fake_publish)):
                f.publish_next()

            self.assertEqual([c["tokens"] for c in published], [{"claude": 20, "codex": 0}, {"claude": 30, "codex": 0}])
            self.assertFalse(f.stream_pending or f.dirty.is_set())

    def test_publish_subprocesses_receive_conveyor_main_and_dashboard_dir(self):
        # Bug it catches (#3649): dashboard_stream.py invoked dashboard.sh --publish in publish_next() and changed()
        # without passing CONVEYOR_MAIN and CONVEYOR_DASHBOARD_DIR, forcing every publish to re-run git and state-dir.
        with tempfile.TemporaryDirectory() as out:
            main_dir = "/srv/resolved-main"
            f = ds.Feed(out, "/nonexistent/dashboard.sh", main_dir, "host", main_dir, [("sample", main_dir)], None)
            f.recs[0].update(up=True, snap={"health": {"loop": True}}, heardAt=time.time())
            f.dirty.set()
            f.urgent.set()
            seen_envs = []

            def fake_popen(argv, **kw):
                seen_envs.append((argv, kw.get("env"), kw.get("start_new_session")))
                return self._fake_popen(lambda *_a, **_kw: types.SimpleNamespace(returncode=0, stderr=""))(argv, **kw)

            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop("CONVEYOR_MAIN", None)
                os.environ.pop("CONVEYOR_DASHBOARD_DIR", None)
                with mock.patch.object(ds, "GAP", 0.0), \
                        mock.patch.object(ds.subprocess, "Popen", side_effect=fake_popen), \
                        mock.patch.object(ds, "end"), \
                        contextlib.redirect_stderr(io.StringIO()):
                    f.publish_next()
                    f.changed("otherhost")
                self.assertNotIn("CONVEYOR_MAIN", os.environ)
                self.assertNotIn("CONVEYOR_DASHBOARD_DIR", os.environ)

            self.assertEqual(len(seen_envs), 2)
            for label, (argv, env, new_sess) in zip(("publish_next", "changed"), seen_envs):
                self.assertEqual(argv, ["bash", "/nonexistent/dashboard.sh", "--publish"], label)
                self.assertIs(new_sess, True, f"{label} did not run --publish in a new session")
                self.assertIsInstance(env, dict, f"{label} did not pass env")
                self.assertEqual(env.get("CONVEYOR_MAIN"), main_dir, f"{label} lost CONVEYOR_MAIN")
                self.assertEqual(env.get("CONVEYOR_DASHBOARD_DIR"), out, f"{label} lost CONVEYOR_DASHBOARD_DIR")

    def _run_timeout_case(self, ignore_term):
        # Bug it catches (#3819): timed-out --publish killed only bash, orphaning child processes holding
        # cache/.publish.lock and leaking .run.* / .data.js.* temp files.
        with tempfile.TemporaryDirectory() as out:
            cache = os.path.join(out, "cache")
            os.makedirs(cache)
            lock_path = os.path.join(cache, ".publish.lock")
            dash = os.path.join(out, "fake-dashboard.sh")
            other_run = os.path.join(out, ".run.999999.keep")
            other_pub = os.path.join(out, ".data.js.999999.keep")
            os.mkdir(other_run)
            open(other_pub, "w").close()
            trap_line = 'trap "" TERM' if ignore_term else "trap - TERM"
            with open(dash, "w") as fp:
                fp.write(
                    f"#!/usr/bin/env bash\n"
                    f"mkdir -p \"{out}/.run.$$.tmp\"\n"
                    f": > \"{out}/.data.js.$$.tmp\"\n"
                    f"exec 11>>\"{lock_path}\"\n"
                    f"flock -x 11\n"
                    f"bash -c '{trap_line}; echo $$; exec sleep 60' &\n"
                    f"wait\n"
                )
            os.chmod(dash, 0o755)
            f = ds.Feed(out, dash, out, "host", out, [("sample", out)], None)
            child_pid = None
            err = io.StringIO()
            communicate = subprocess.Popen.communicate

            def after_ready(proc, timeout):
                nonlocal child_pid
                # Start the short timeout only after the child holds the lock and has set its TERM trap.
                if timeout == ds.PUBLISH_TIMEOUT:
                    ready, _, _ = select.select([proc.stdout], [], [], 10)
                    if ready and (pid := proc.stdout.readline()):
                        child_pid = int(pid)
                return communicate(proc, timeout=timeout)

            try:
                with mock.patch.object(ds, "PUBLISH_TIMEOUT", 0.1), \
                        mock.patch.object(ds, "PUBLISH_TERM_GRACE", 0.3), \
                        mock.patch.object(subprocess.Popen, "communicate", after_ready), \
                        contextlib.redirect_stderr(err):
                    f._run_publish()
                self.assertIsNotNone(child_pid, "publish child did not report its PID")
                # Grandchild is reparented to PID 1 when parent bash exits on SIGTERM, so waitpid() cannot reap it;
                # p.wait() after SIGKILL returns for the dead parent alone, so wait for child exit before checking the lock.
                deadline = time.monotonic() + 2.0
                while True:
                    try:
                        os.kill(child_pid, 0)
                    except ProcessLookupError:
                        break
                    if time.monotonic() >= deadline:
                        self.fail(f"child {child_pid} survived timeout (ignore_term={ignore_term})")
                    time.sleep(0.01)
                self._wait_unlocked(lock_path)
                leftovers = [n for n in os.listdir(out) if n.startswith((".run.", ".data.js.")) and "999999" not in n]
                self.assertEqual(leftovers, [], f"timed-out publish leaked temp files: {leftovers}")
                self.assertTrue(os.path.isdir(other_run) and os.path.exists(other_pub), "timeout cleanup deleted unrelated cycle temp files")
                self.assertIn("timed out", err.getvalue())
                self.assertEqual(ds.OPEN, set())
                self.assertEqual(ds.OPEN_PUBLISH, {})
            finally:
                if child_pid is not None:
                    try:
                        os.kill(child_pid, signal.SIGKILL)
                    except OSError:
                        pass

    def test_timed_out_publish_kills_process_group_releases_lock_and_cleans_own_tmp(self):
        self._run_timeout_case(ignore_term=False)

    def test_timed_out_publish_escalates_to_sigkill_for_sigterm_ignoring_child(self):
        self._run_timeout_case(ignore_term=True)

    def test_end_kills_publish_group_and_cleans_own_tmp(self):
        # Bug it catches (#3819 E1): SIGTERMing the feed called end(), which SIGKILLed a running --publish group
        # via OPEN without removing its .run.<pid>.* folder or .data.js.<pid>.* file.
        with tempfile.TemporaryDirectory() as out:
            cache = os.path.join(out, "cache")
            os.makedirs(cache)
            lock_path = os.path.join(cache, ".publish.lock")
            dash = os.path.join(out, "fake-dashboard.sh")
            ready_fifo = os.path.join(out, "ready.fifo")
            pub_pid_file = os.path.join(out, "pub.pid")
            child_pid_file = os.path.join(out, "child.pid")
            other_run = os.path.join(out, ".run.999999.keep")
            other_pub = os.path.join(out, ".data.js.999999.keep")
            os.mkfifo(ready_fifo)
            os.mkdir(other_run)
            open(other_pub, "w").close()
            with open(dash, "w") as fp:
                fp.write(
                    f"#!/usr/bin/env bash\n"
                    f"mkdir -p \"{out}/.run.$$.tmp\"\n"
                    f": > \"{out}/.data.js.$$.tmp\"\n"
                    f"exec 11>>\"{lock_path}\"\n"
                    f"flock -x 11\n"
                    f"echo $$ > \"{pub_pid_file}\"\n"
                    f"bash -c 'trap \"\" TERM; echo $$ > \"{child_pid_file}\"; echo ok > \"{ready_fifo}\"; exec sleep 60' &\n"
                    f"wait\n"
                )
            os.chmod(dash, 0o755)
            stream_py = os.path.join(HERE, "..", "dashboard_stream.py")
            driver = (
                "import importlib.util, signal, threading, time\n"
                f"s = importlib.util.spec_from_file_location('ds', {stream_py!r})\n"
                "ds = importlib.util.module_from_spec(s); s.loader.exec_module(ds)\n"
                "signal.signal(signal.SIGTERM, ds.end)\n"
                f"f = ds.Feed({out!r}, {dash!r}, {out!r}, 'host', {out!r}, [('sample', {out!r})], None)\n"
                "threading.Thread(target=f._run_publish, daemon=True).start()\n"
                "while True: time.sleep(3600)\n"
            )
            rfd = os.open(ready_fifo, os.O_RDWR | os.O_NONBLOCK)
            proc = None
            pids = []
            try:
                proc = subprocess.Popen([sys.executable, "-c", driver], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                ready, _, _ = select.select([rfd], [], [], 10.0)
                self.assertTrue(ready, "fake --publish did not signal readiness")
                with open(pub_pid_file) as fp:
                    pids.append(int(fp.read().strip()))
                with open(child_pid_file) as fp:
                    pids.append(int(fp.read().strip()))
                with open(lock_path, "a+") as lfp, self.assertRaises(BlockingIOError, msg="fake --publish was not holding .publish.lock"):
                    fcntl.flock(lfp.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                proc.terminate()
                proc.wait(timeout=10)
                self.assertEqual(proc.returncode, 0, "feed end() did not exit cleanly on SIGTERM")
                self._wait_unlocked(lock_path)
                leftovers = [n for n in os.listdir(out) if n.startswith((".run.", ".data.js.")) and "999999" not in n]
                self.assertEqual(leftovers, [], f"end() leaked publish temp files: {leftovers}")
                self.assertTrue(os.path.isdir(other_run) and os.path.exists(other_pub), "end() deleted unrelated temp files")
            finally:
                os.close(rfd)
                if proc is not None and proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=5)
                for pid in pids:
                    try:
                        os.kill(pid, signal.SIGKILL)
                    except OSError:
                        pass


class IssuesNow(unittest.TestCase):
    def _feed(self):
        return ds.Feed("/nonexistent/stream.json", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main",
                       [("sample", "/nonexistent/main")], None)

    def test_issues_now_allowlist_and_refusal(self):
        # Bug it catches: malformed issuesNow lines (missing/extra keys, bool issue, bad areas/held/now/at) entering stream.json.
        row = {"issue": 42, "title": "Fix bug", "priority": "P1", "areas": ["area:board"], "held": True, "now": False}
        valid = {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [row]}
        self.assertEqual(ds.issues_now_of(valid), {"at": ds.at_of("2026-12-22T03:05:00Z"), "issues": [row]})
        self.assertEqual(ds.issues_now_of({"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": []})["issues"], [])
        for bad in (
            {"type": "issuesNow", "at": "not-a-date", "issues": []},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": "nope"},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "extra": 1}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "issue": True}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "issue": 0}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "areas": [1]}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "held": "yes"}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "now": 1}]},
        ):
            self.assertIs(ds.issues_now_of(bad), False, f"accepted malformed issuesNow: {bad}")
        f = self._feed()
        rec = f.recs[0]
        rec.update(up=True, snap={"snapshotAt": "2026-12-22T03:04:00Z"})
        self.assertTrue(f.take_issues_now(rec, {"type": "issuesNow", "at": "bad", "issues": []}, 1_700_000_000))
        self.assertIn("issuesNow line it cannot take", rec["failed"])

    def test_issues_now_snapshot_ordering_lag_and_stale_doc(self):
        # Bug it catches: a snapshot begun before or at issuesNow.at dropping rows, a later snapshot failing to clear
        # them, an empty revert line being dropped, or doc() exposing issuesNow when the stream is down/stale.
        f = self._feed()
        rec = f.recs[0]
        t0 = ds.at_of("2026-12-22T03:04:00Z")
        row = {"issue": 99, "title": "New task", "priority": "P1", "areas": ["area:ui"], "held": True, "now": False}
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2026-12-22T03:04:00Z"}}, t0 + 10)
        self.assertTrue(f.take_issues_now(rec, {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [row]}, t0 + 61))
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})
        self.assertEqual(f.doc()["records"][0]["issuesNow"], rec["issuesNow"])

        # Lag keeps issuesNow.
        f.take_lag(rec, {"type": "snapshot", "lag": 12}, t0 + 70)
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})

        # Snapshot begun before (and at the same second as) issuesNow.at keeps it.
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2026-12-22T03:04:30Z"}}, t0 + 80)
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})
        f.take_same(rec, {"type": "same", "snapshotAt": "2026-12-22T03:05:00Z"}, t0 + 85)
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})

        # Stale/down record hides issuesNow in doc().
        rec["up"] = False
        self.assertIsNone(f.doc()["records"][0]["issuesNow"])
        rec["up"] = True

        # Empty revert line is preserved with its timestamp so clients clear older rows.
        self.assertTrue(f.take_issues_now(rec, {"type": "issuesNow", "at": "2026-12-22T03:05:10Z", "issues": []}, t0 + 90))
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:10Z", "issues": []})

        # Snapshot begun strictly after issuesNow.at replaces it.
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2026-12-22T03:05:11Z"}}, t0 + 100)
        self.assertIsNone(rec["issuesNow"])

    def test_merged_clears_stale_github_fix_on_step_or_attempt_change(self):
        # Bug it catches (#4893): dashboard_stream_belt.merge() left stale githubFix banners after a card moved
        # off fix (e.g. to review) or started a new fix attempt (same step, new stepAt).
        fix_info = {"workflow": "ci.yml", "job": "linux", "jobStep": "test", "fixRound": 1, "fixRounds": 3, "url": "https://github.com/o/r/actions/runs/1"}
        base = {"belt": [{"card": "c1", "step": "fix", "stepAt": "2026-12-22T03:00:00Z", "landed": False,
                          "githubFix": fix_info, "track": {"stage": "fix"}, "live": {"turns": 1}}]}

        same = ds.Feed.merged({"snap": base, "overlay": None, "keptAt": None, "loopNow": None,
                               "running": [{"card": "c1", "step": "fix", "stepAt": "2026-12-22T03:00:00Z"}]})
        self.assertEqual(same["belt"][0]["githubFix"], fix_info)

        moved_off = ds.Feed.merged({"snap": base, "overlay": None, "keptAt": None, "loopNow": None,
                                    "running": [{"card": "c1", "step": "review", "stepAt": "2026-12-22T03:01:00Z"}]})
        self.assertEqual(moved_off["belt"][0]["step"], "review")
        self.assertIsNone(moved_off["belt"][0]["githubFix"])

        new_attempt = ds.Feed.merged({"snap": base, "overlay": None, "keptAt": None, "loopNow": None,
                                      "running": [{"card": "c1", "step": "fix", "stepAt": "2026-12-22T03:02:00Z"}]})
        self.assertEqual(new_attempt["belt"][0]["step"], "fix")
        self.assertIsNone(new_attempt["belt"][0]["githubFix"])


if __name__ == "__main__":
    unittest.main()
