# SPDX-License-Identifier: Apache-2.0
"""The snapshot's running summaries of the card records: the per-card figures kept by issue (runskept.py) and what
health and the Tests part read of each line (linesum.py). Each is checked against what the code gives from scratch,
and by which cards or lines it made again. Run by conveyor/unit/unit.sh when a module named below changes, or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_kept.py."""
# unit: conveyor/pylib/snapshot/runskept.py
# unit: conveyor/pylib/snapshot/linesum.py
# unit: conveyor/pylib/snapshot/records.py
import contextlib
import importlib
import io
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
views = importlib.import_module("pylib.views")
metrics = importlib.import_module("pylib.snapshot.metrics")
runskept = importlib.import_module("pylib.snapshot.runskept")
linesum = importlib.import_module("pylib.snapshot.linesum")
records = importlib.import_module("pylib.snapshot.records")
enc = views.enc
YES = "Needs your yes"


def card(c, issue, picked, end, **x):
    """A landed card as the snapshot's priced cards hold it, picked and ended at those minutes of 2026-11-17T10."""
    p, e = f"2026-11-17T10:{picked}:00Z", f"2026-11-17T10:{end}:00Z"
    v = {"card": c, "issue": issue, "step": "landed", "startedAt": p, "usd": 1, "reviews": [], "reason": "build: failed",
         "steps": [{"step": "build", "time": p, "result": "ok", "usd": 1}],
         "x": {"endAt": e, "log": [{"step": "picked", "time": p}], "tokens": {"claude": 1, "codex": 0}, "followups": [], **x}}
    return views.parse(json.dumps(v), "a fixture card")


def sample(t):
    return views.parse(json.dumps({"time": f"2026-11-17T{t}:00Z", "slots": 1, "cap": 1}), "a fixture sample")


class Runs(unittest.TestCase):
    """Bug: the snapshot's final assembly made every card's metrics, its runs' sums and its waits again on each build,
    and grew with the card count. Only the issues whose figures can have changed are made again: their cards' lines,
    now (a card still blocked waits to now) or the samples in a card's queue time. Each result is what
    metrics.cardruns() gives from scratch. Count the cards passed to metrics.runs to see which were made again."""

    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.f = types.SimpleNamespace(state=os.path.join(self.d.name, "cards.jsonl"))
        self.kept = self.f.state + ".cardruns.db"
        # a0 and a are two runs of issue 1 (a0 blocked, retried); b is blocked, waiting to now; c's queue time, 10:15
        # to its pick at 10:20, holds a full sample.
        a0 = card("a0", 1, "40", "45", retried=True, retriedAt="2026-11-17T10:50:00Z")
        a0.update(step="blocked", startedAt="2026-11-17T09:40:00Z")
        a0["x"]["endAt"] = "2026-11-17T09:45:00Z"
        b = card("b", 2, "10", "12")
        b["step"] = "blocked"
        self.cs = [a0, card("a", 1, "00", "05"), b,
                   card("c", 3, "20", "25", log=[{"step": "picked", "time": "2026-11-17T10:20:00Z", "created": "2026-11-17T10:15:00Z"}])]
        self.smp = [sample("10:16")]

    def tearDown(self):
        self.d.cleanup()

    def runs(self, now):
        return runskept.cardruns(self.f, self.cs, now, self.smp, 60, YES)

    def same(self, now, what):
        got = self.runs(now)
        self.assertEqual(enc(list(got)), enc(list(metrics.cardruns(self.cs, now, self.smp, 60, YES))), what)
        return got

    def made(self, now):
        with mock.patch.object(metrics, "runs", wraps=metrics.runs) as made:
            self.runs(now)
        return [c["card"] for call in made.call_args_list for c in call.args[0]]

    def test_made_again_only_what_changed(self):
        out, waits = self.same(1794913200, "the first build differs from the cards made from scratch")
        self.assertEqual([[c["card"], c["metrics"]["runs"]] for c in out], [["a0", 1], ["a", 2], ["b", 1], ["c", 1]], "the fixture")
        self.assertEqual(len(waits), 2, "the fixture holds two waits")
        self.same(1794916800, "a build from the summary, at a later now, differs from the cards made from scratch")
        self.assertEqual(self.made(1794916800), [], "cards that did not change were made again")
        self.assertEqual(self.made(1794920400), ["b"], "a new now made other than the blocked card again")
        self.smp += [sample("10:17"), sample("11:00")]
        self.assertEqual(self.made(1794920400), ["c"], "a sample in c's queue time made other than c again")
        self.cs[1] = {**self.cs[1], "usd": 2}
        # Replacing unchanged rows used to rewrite the entire cache on one issue change.
        with contextlib.closing(sqlite3.connect(self.kept)) as db:
            db.executescript("""
                CREATE TABLE writes(issue);
                CREATE TRIGGER inserted AFTER INSERT ON runs BEGIN INSERT INTO writes VALUES(new.issue); END;
                CREATE TRIGGER updated AFTER UPDATE ON runs BEGIN INSERT INTO writes VALUES(new.issue); END;
            """)
        self.assertEqual(self.made(1794920400), ["a0", "a"], "a changed card made other than its issue's cards again")
        with contextlib.closing(sqlite3.connect(self.kept)) as db:
            self.assertEqual(db.execute("SELECT * FROM writes").fetchall(), [(runskept.issuekey_str(1),)])

    def test_issue_zero_reuses_ended_cards_when_next_pick_changes(self):
        # One changed pick used to invalidate every issue-zero card. Its replacement and an earlier
        # block both come from cached cards, so measuring just the changed cards in isolation is wrong too.
        now = 1794913200
        blocked = card("waiting", 0, "03", "04", retried=True)
        blocked["step"] = "blocked"
        closed = card("closed", 0, "00", "02", blockedAt="2026-11-17T10:01:00Z")
        closed["step"] = "closed"
        cs = [closed, blocked, card("changed", 0, "05", "06")]
        cs.extend(card(str(i), 0, f"{i:02}", f"{i + 1:02}") for i in range(7, 55))

        def build():
            lineage = ("g1", os.path.getsize(self.f.state))
            return runskept.cardruns(self.f, cs, now, [], 60, YES, lineage=lineage, link=self.f.state)

        with open(self.f.state, "w") as fh:
            fh.writelines(enc(c) + "\n" for c in cs)
        self.assertEqual(build(), metrics.cardruns(cs, now, [], 60, YES))
        cs[2] = card("changed", 0, "08", "09")
        with open(self.f.state, "a") as fh:
            fh.write(enc(cs[2]) + "\n")
        with mock.patch.object(runskept, "slot", wraps=runskept.slot) as hashed, mock.patch.object(metrics, "runs", wraps=metrics.runs) as made:
            got = build()
        self.assertCountEqual([call.args[0]["card"] for call in hashed.call_args_list], ["waiting", "changed"])
        self.assertEqual([c["card"] for call in made.call_args_list for c in call.args[0]], ["waiting", "changed"])
        self.assertEqual(enc(list(got)), enc(list(metrics.cardruns(cs, now, [], 60, YES))))

    def test_issue_zero_closing_older_block_reuses_cards_after_next_block(self):
        # Closing a changes the latest block for b, but used to invalidate cards after b too.
        now = 1794913200
        a = card("a", 0, "00", "01")
        b = card("b", 0, "03", "04")
        a["step"] = b["step"] = "blocked"
        self.cs = [a, b, card("later", 0, "05", "06")]
        self.runs(now)
        a["step"] = "closed"
        a["x"].update(blockedAt=a["x"]["endAt"], endAt="2026-11-17T10:02:00Z")
        self.assertEqual(self.made(now), ["a", "b"])

    def test_concurrent_build_cannot_publish_mixed_groups(self):
        # Another snapshot updates a group the first build means to reuse before it commits.
        now = 1794913200
        self.runs(now)
        pending = runskept.Cache(self.f, [60, YES])
        self.cs[1] = {**self.cs[1], "usd": 2}
        self.runs(now)
        self.cs[1] = {**self.cs[1], "usd": 1}
        runskept.cardruns(self.f, self.cs, now + 1, self.smp, 60, YES, cache=pending)
        self.cs[1] = {**self.cs[1], "usd": 2}
        self.assertEqual(self.made(now), [], "stale build overwrote the other snapshot's groups")

    def test_name_in_two_issues(self):
        # A card name in two issues: every card is made again, as one issue (runs are found by name).
        self.runs(1794913200)
        self.cs.append(card("c", 4, "30", "35"))
        self.assertEqual(self.made(1794920400), ["a0", "a", "b", "c", "c"], "a card name in two issues was not made again whole")
        self.same(1794920400, "the cards of a name in two issues differ from those made from scratch")

    def test_no_cards(self):
        # Records with no priced card: none and no wait, and a summary of cards kept before is not given back.
        self.runs(1794913200)
        self.cs = []
        self.assertEqual(self.runs(1794913200), ([], []), "a build with no cards gave cards or waits")

    def test_summary_not_its_body(self):
        # A summary with a missing group must fail its header check.
        self.runs(1794913200)
        with contextlib.closing(sqlite3.connect(self.kept)) as db, db:
            db.execute("DELETE FROM runs WHERE issue=?", (runskept.issuekey_str(1),))
        self.assertEqual(self.made(1794913200), ["a0", "a", "b", "c"], "a summary with another body was used")

    def test_no_full_body_checksum_and_unknown_field_reads_text(self):
        self.runs(1794913200)
        with contextlib.closing(sqlite3.connect(self.kept)) as db:
            size = db.execute("SELECT sum(length(body)) FROM runs").fetchone()[0]
        with mock.patch.object(linesum, "sha", wraps=linesum.sha) as digest:
            rows, _ = self.runs(1794913200)
        self.assertLess(max(len(call.args[0]) for call in digest.call_args_list), size)
        printed = rows[0].printed
        title = printed.pop("title")
        with mock.patch.object(views, "parse", wraps=views.parse) as parse:
            self.assertEqual(printed["card"], "a0")
            parse.assert_not_called()
            self.assertEqual(printed["title"], title)
            parse.assert_called_once_with(printed.raw, "a kept snapshot row")
        self.assertEqual(rows[0]["metrics"]["timeline"], printed["metrics"]["timeline"])

    def test_sliding_samples_expire_waits_without_hashing_unrelated_issues(self):
        start = runskept.fromdate(self.smp[0]["time"])
        samples = [dict(self.smp[0], time=records.todate(start + 60 * i)) for i in range(20161)]
        last = samples[-1]["time"]
        recent = card("new", 4, "16", "17", log=[{"step": "picked", "time": last, "created": last}])
        recent["startedAt"] = last
        recent["x"]["endAt"] = records.todate(start + 20161 * 60)
        cs = [self.cs[0], self.cs[-1], recent]
        now = start + 20161 * 60
        for offset in (0, 1):
            window = samples[offset:offset + 20160]
            with mock.patch.object(runskept, "_group_hash", wraps=runskept._group_hash) as hashed:
                got = runskept.cardruns(self.f, cs, now, window, 60, YES, lineage=("g", 0), link=self.f.state)
            self.assertEqual(enc(list(got)), enc(list(metrics.cardruns(cs, now, window, 60, YES))))
            if offset:
                self.assertCountEqual([call.args[1] for call in hashed.call_args_list], [[1], [2]])

    def test_incremental_append_skips_encoding_unchanged_cards(self):
        """Self-heals entry h2a1ecd32a899. Bug caught: runskept.cardruns() wrote cards.jsonl.cardruns without a record
        lineage and byte offset and called grouped() to JSON-encode every priced card on every build even when only a
        few lines were appended to cards.jsonl."""
        link = os.path.join(self.d.name, "cards.jsonl.copy.r1")
        raw = [json.dumps({"card": c["card"], "issue": c["issue"], "step": "picked", "time": c["startedAt"]}, separators=(",", ":"))
               for c in self.cs]
        data = "".join(x + "\n" for x in raw).encode("utf-8")
        with open(link, "wb") as fh:
            fh.write(data)
        lin = ("g1", len(data))
        got1 = runskept.cardruns(self.f, self.cs, 1794913200, self.smp, 60, YES, lineage=lin, link=link, env="e1")
        self.assertEqual(enc(list(got1)), enc(list(metrics.cardruns(self.cs, 1794913200, self.smp, 60, YES))))
        meta, _ = runskept.readkept(self.kept)
        self.assertEqual((meta["g"], meta["b"]), lin)
        # Append 3 lines for a new card d (issue 4); unchanged closed issues 1 and 3 must not be JSON-encoded again.
        d_card = card("d", 4, "30", "35")
        appended = [json.dumps({"card": "d", "issue": 4, "step": s, "time": f"2026-11-17T10:3{i}:00Z"}, separators=(",", ":"))
                    for i, s in enumerate(("picked", "build", "landed"))]
        more = "".join(x + "\n" for x in appended).encode("utf-8")
        with open(link, "ab") as fh:
            fh.write(more)
        self.cs.append(d_card)
        lin2 = ("g1", len(data) + len(more))
        encoded, real_enc = [], runskept.enc

        def spy_enc(v):
            if isinstance(v, dict) and "card" in v and "steps" in v:
                encoded.append(v["card"])
            return real_enc(v)

        with mock.patch.object(runskept, "enc", spy_enc):
            got2 = runskept.cardruns(self.f, self.cs, 1794916800, self.smp, 60, YES, lineage=lin2, link=link, env="e1")
        self.assertEqual(enc(list(got2)), enc(list(metrics.cardruns(self.cs, 1794916800, self.smp, 60, YES))))
        self.assertNotIn("a0", encoded, f"unchanged closed card a0 was encoded on incremental append: {encoded}")
        self.assertNotIn("a", encoded, f"unchanged closed card a was encoded on incremental append: {encoded}")
        self.assertNotIn("c", encoded, f"unchanged closed card c was encoded on incremental append: {encoded}")
        self.assertIn("d", encoded, f"newly appended card d was not encoded: {encoded}")
        self.assertIn("b", encoded, f"open/unretried-blocked card b was not encoded: {encoded}")


class SnapshotRows(unittest.TestCase):
    def setUp(self):
        self.asm = importlib.import_module("pylib.tests.asmfix")
        self.asm.putback(self)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.st, self.args = self.asm.fixture(folder.name)
        self.path = os.path.join(self.st, "cards.jsonl")
        self.kept = self.path + ".cardruns.db"

    def build(self):
        with mock.patch.object(self.asm.assemble.procs, "dfk", return_value=10 * 1048576):
            rc, out, err = self.asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        return out

    def test_one_change_does_not_parse_the_other_199_rows(self):
        line = self.asm.line
        lines = []
        for n in range(1, 201):
            cid = f"c20261110T010000-ex-{n}"
            lines.extend([line(cid, n, "picked", "01:00:00", title=str(n)),
                          line(cid, n, "build", "01:30:00", model="claude-sonnet-4-5",
                               usage={"input": n * 1000, "output": 0, "read": 0, "write": 0, "write1h": 0}),
                          line(cid, n, "landed", "02:00:00", sha="a" * 40, product=True)])
        self.asm.write(self.path, "\n".join(lines) + "\n")
        before = self.build()
        self.assertEqual(json.loads(before)["landedCount"], 200)
        self.assertFalse(os.path.exists(self.path + ".priced"))
        with open(self.path, "a") as fh:
            fh.write(line(cid, 200, "pushed", "03:00:00") + "\n")
        parsed = []
        decode = json.loads

        def count(text, *args, **kwargs):
            value = decode(text, *args, **kwargs)
            # Both views.parse and jqv.loads reach here, even for a timeline copied into sums without a card id.
            if isinstance(value, dict) and ("timeline" in value or "timeline" in (value.get("metrics") or {})):
                parsed.append(value.get("card"))
            return value

        with mock.patch.object(json, "loads", count):
            warm = self.build()
        self.assertEqual(parsed, [cid])
        self.assertNotEqual(before, warm)
        os.unlink(self.kept)
        cold = self.build()
        if warm != cold:
            self.fail(self.asm.snapshot_diff(warm, cold))

    def feed(self, clock, issues):
        path = os.path.join(os.path.dirname(self.st), "github", "issues")
        self.asm.write(path, json.dumps([{**x, "readAt": f"2026-11-10T{clock}Z"} for x in issues]))

    def test_picks_reuse_then_reject_changed_hold_and_damaged_list(self):
        assemble = self.asm.assemble
        path = os.path.join(self.st, "snapparts", "picks.json")
        # A GitHub refresh with unchanged issues used to discard both kept parts.
        with mock.patch.object(assemble, "upnext", wraps=assemble.upnext) as picks, \
                mock.patch.object(assemble.tests, "testspart", wraps=assemble.tests.testspart) as tests:
            self.feed("06:00:00", self.asm.ISSUES)
            first = self.build()
            self.feed("06:01:00", self.asm.ISSUES)
            warm = self.build()
            self.assertEqual((picks.call_count, tests.call_count), (1, 1))
            self.assertEqual(json.loads(first)["tests"], json.loads(warm)["tests"])
            self.assertEqual(json.loads(first)["queue"], json.loads(warm)["queue"])
            self.asm.write(os.path.join(self.st, "control.json"), '{"held":[11]}')
            changed = self.build()
            self.assertEqual(picks.call_count, 2)
            self.assertNotEqual(json.loads(changed)["queue"], json.loads(warm)["queue"])
            self.asm.write(path, "[]\n")
            repaired = self.build()
            self.assertEqual(picks.call_count, 3)
            self.assertEqual(changed, repaired)
            os.unlink(path)
            os.unlink(self.kept)
            cold = self.build()
            self.assertEqual(picks.call_count, 4)
            if changed != cold:
                self.fail(self.asm.snapshot_diff(changed, cold))

    def test_fresh_read_clears_filed_and_resumed_waits_in_kept_picks(self):
        line = self.asm.line
        split = {"mode": "on", "hash": "h", "why": "", "verdict": "split", "resumed": "c20261110T030000-ex-7",
                 "size": {"areas": 1, "chars": 100, "doneWhen": 2, "files": 2}, "filed": [10, 11],
                 "slices": [{"title": "A", "doneWhen": ["a"], "covers": [1], "dependsOn": []},
                            {"title": "B", "doneWhen": ["b"], "covers": [2], "dependsOn": [1]}]}
        rows = [line(self.asm.LANDED, 4, "filed", "05:00:00", followups=[9]),
                line("c20261110T040000-ex-7", 7, "split", "06:00:00", result="split", split=split)]
        self.asm.write(self.path, "\n".join(self.asm.CARDS + rows) + "\n")
        issues = self.asm.ISSUES + [{**self.asm.ISSUES[0], "number": 12, "body": "Depends on: #4"}]
        for clock, ready in (("05:00:00", []), ("06:00:00", [12]), ("06:00:01", [11, 12])):
            self.feed(clock, issues)
            self.assertCountEqual([x["issue"] for x in json.loads(self.build())["queue"]["order"]], ready, clock)

    def test_live_keeps_older_pr_and_today_without_pricing_unrelated_old_runs(self):
        a = self.asm
        old = "c20261001T010000-ex-6"
        other = "c20261001T010000-ex-9"
        lines = [a.line(card, issue, step, t, **fields).replace("2026-11-10", "2026-10-01")
                 for card, issue, pr in ((old, 6, 42), (other, 9, 41))
                 for step, t, fields in (("picked", "01:00:00", {}), ("landed", "02:00:00", {"sha": str(issue) * 40, "product": True}),
                                         ("pushed", "03:00:00", {"pr": pr}))]
        a.write(self.path, "\n".join(lines + a.CARDS) + "\n")
        a.write(os.path.join(self.st, "landingpr.json"), '{"number":42}')
        full = self.build()
        a.write(os.path.join(self.st, "snapshot.json"), full)
        self.args.append("panel=live")
        parts = a.assemble.parts
        with mock.patch.object(parts, "priced", wraps=parts.priced) as priced:
            live = json.loads(self.build())
        self.assertNotIn(other, [r["card"] for r in priced.call_args.args[1]])
        base = json.loads(full)
        for key in ("day", "historySum", "landedCount", "landed", "pushedCards"):
            self.assertEqual(live[key], base[key], key)
        self.assertEqual(live["pushedCards"][0]["card"], old)
        self.assertEqual(live["cost"]["todayExact"], base["cost"]["todayExact"])
        self.assertIn({"card": a.LANDED, "issue": 4, "state": "landed", "sha": "a" * 40}, live["metrics"]["cards"])

    def test_live_history_key_tracks_land_and_midnight_without_rewriting_history(self):
        a = self.asm
        initial = json.loads(self.build())
        path = os.path.join(self.st, "history.json")
        before = os.stat(path)
        self.args.append("panel=live")
        with open(self.path, "a", encoding="utf-8") as f:
            f.write(a.line(a.OPEN, 5, "landed", "11:00:00", sha="b" * 40, product=True) + "\n")
        landed = json.loads(self.build())
        self.assertNotEqual(initial["historySum"], landed["historySum"])
        with mock.patch.object(a.assemble.Facts, "clock", return_value=a.NOW + 86400):
            tomorrow = json.loads(self.build())
        self.assertTrue(tomorrow["historySum"])
        self.assertNotEqual(landed["historySum"], tomorrow["historySum"])
        self.assertTrue(os.path.samestat(before, os.stat(path)))

    def test_history_reuses_ended_card_checksum_ranges(self):
        before = json.loads(self.build())
        tail = self.asm.assemble.snaptail
        with mock.patch.object(tail, "_nowait", wraps=tail._nowait) as strip:
            after = json.loads(self.build())
        self.assertEqual(after["historySum"], before["historySum"])
        self.assertFalse(any(isinstance(call.args[0], views.PrintedRow) for call in strip.call_args_list))

    def test_rest_reused_until_seven_day_boundary_or_edit(self):
        # A warm build used to parse the list twice and serialize and replace the whole history twice.
        tail = self.asm.assemble.snaptail
        declined = importlib.import_module("pylib.snapshot.declined")
        path = os.path.join(self.st, "declined.jsonl")
        rows = [{"card": "old", "time": "2026-10-01T00:00:00Z"}, {"card": "recent", "time": "2026-11-03T12:00:00Z"}]
        self.asm.write(path, "".join(json.dumps(x) + "\n" for x in rows))
        with mock.patch.object(self.asm.assemble.Facts, "clock", return_value=self.asm.NOW) as clock:
            first = json.loads(self.build())
            self.assertEqual(first["declinedRest"], rows[:1])
            with mock.patch.object(declined, "values", wraps=declined.values) as parse, \
                    mock.patch.object(tail, "enc", wraps=tail.enc) as encode, \
                    mock.patch.object(tail, "writeatomic", wraps=tail.writeatomic) as write:
                warm = json.loads(self.build())
            self.assertEqual(first["historySum"], warm["historySum"])
            parse.assert_called_once()
            self.assertNotIn(mock.call(rows[:1]), encode.call_args_list)
            self.assertFalse(any(".declined-" in c.args[0] for c in write.call_args_list))
            clock.return_value += 1
            aged = json.loads(self.build())
            self.assertNotEqual(first["historySum"], aged["historySum"])
            self.assertEqual(aged["declinedRest"], rows[::-1])
            rows[0]["finding"] = "changed"
            self.asm.write(path, "".join(json.dumps(x) + "\n" for x in rows))
            self.assertNotEqual(aged["historySum"], json.loads(self.build())["historySum"])

    def test_unpublished_summaries_do_not_drop_steps_or_use_stale_snapshot_rows(self):
        with open(self.path, "a") as fh:
            fh.write(self.asm.line(self.asm.OPEN, 5, "build", "03:30:00", model="claude-sonnet-4-5",
                                   usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0}) + "\n")

        def prices():
            with contextlib.closing(records.tables.opened(self.st, records.summaries.SOURCES)) as db, db:
                return [json.loads(step) for step in records.summaries.priced_steps(db, self.st)]

        # The background builder owns this lock until the new generation is published.
        with records.locks.held(os.path.join(self.st, "state.db.build.lock")):
            pending = self.build()
            before = prices()
        self.assertEqual([s["usd"] for s in before], [3])
        with mock.patch.object(self.asm.assemble.rowsio, "keptrows", return_value=[]), \
                mock.patch.object(runskept, "cardruns", return_value=([], [])):
            published = self.build()
        self.assertEqual(before, prices())
        self.assertEqual(json.loads(pending)["landedCount"], 1)
        if pending != published:
            self.fail(self.asm.snapshot_diff(pending, published))

    def test_full_snapshot_reads_exported_rows_and_card_lines_in_one_transaction(self):
        """Bug caught: copy() read k.export and k.cards in two separate database transactions, so a concurrent
        stdb append cards between them landed in k.cards while k.export still had the card open. What must stay
        true: k.cards and k.export come from one transaction."""
        self.build()
        f = self.asm.assemble.Facts(self.st, self.asm.assemble.parse(self.args))
        _, yes, lintyes = f.names()
        config = {"consts": self.asm.assemble.rowsio.consts(f, yes, lintyes),
                  "prices": self.asm.assemble.parts.pk(f, "prices", {}),
                  "code": self.asm.assemble._inputcode(f, True)}

        def copy_with_append(hook_obj, hook_name, record_line):
            real, appended = getattr(hook_obj, hook_name), False

            def trigger(*args, **kwargs):
                nonlocal appended
                out = real(*args, **kwargs)
                if not appended and (hook_name != "since" or args[2][:1] == ["cards"]):
                    appended = True
                    with mock.patch.object(records.state, "stdin", return_value=(record_line + "\n").encode()):
                        self.assertEqual(records.state.append(self.st, "cards"), 0)
                return out

            with mock.patch.object(hook_obj, hook_name, trigger):
                k, rc = records.copy(f, self.asm.ISSUES, io.StringIO(), config)
            self.assertEqual(rc, 0)
            self.assertTrue(appended)
            self.assertIsNotNone(k.export)
            return k

        # Weak point 1: concurrent append after summaries.revisions() (split transaction before ask()).
        built = self.asm.line(self.asm.OPEN, 5, "build", "03:20:00", model="claude-sonnet-4-5")
        k1 = copy_with_append(records.summaries, "revisions", built)
        self.assertEqual(
            any(json.loads(l).get("card") == self.asm.OPEN and json.loads(l).get("step") == "build" for l in k1.cards),
            any(r["card"] == self.asm.OPEN and r["step"] == "build" for r in k1.export[0] + k1.export[1]),
        )
        # Sync the build line into state.db so the next copy opens a clean WAL read transaction.
        self.build()
        # Weak point 2: concurrent append after state.since() (split transaction after ask()).
        landed = self.asm.line(self.asm.OPEN, 5, "landed", "03:30:00", sha="c" * 40, product=True)
        k2 = copy_with_append(records.state, "since", landed)
        cards_landed = any(json.loads(l).get("card") == self.asm.OPEN and json.loads(l).get("step") == "landed" for l in k2.cards)
        export_landed = any(r["card"] == self.asm.OPEN and r["step"] == "landed" for r in k2.export[0] + k2.export[1])
        self.assertEqual((cards_landed, export_landed), (False, False))
        self.assertEqual(json.loads(self.build())["landedCount"], 2)

    def test_benchmark_reads_session_price_from_snapshot_without_old_price_file(self):
        with open(self.path, "a") as fh:
            fh.write(self.asm.line(self.asm.OPEN, 5, "build", "03:30:00", model="claude-sonnet-4-5",
                                   usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0}) + "\n")
        self.build()
        # Only the shell consumer can catch a stale file name or column in the snapshot handoff.
        plan = subprocess.check_output(["bash", "-c", """
            HERE=$1 CODE=$1 ST=$2 MAIN=$2 STATE=$2/cards.jsonl MAX_REVIEWS=1
            . "$HERE/lib/records.sh" state-dir
            . "$HERE/bench/swe.sh"
            judgeon() { return 1; }
            swe_pertask solo agent 1 claude-sonnet-4-5
        """, "bash", CONVEYOR, self.st], text=True)
        self.assertEqual(json.loads(plan)["session"], 3)

    def test_snapdefs_upgrade_recomputes_ended_card_daily_dollars(self):
        build = self.asm.line(self.asm.LANDED, 4, "build", "01:30:00", model="claude-sonnet-4-5",
                              usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0})
        picked, landed, *_ = self.asm.CARDS
        self.asm.write(self.path, f"{picked}\n{build}\n{landed}\n")
        self.assertEqual(json.loads(self.build())["cost"]["cards"][0]["today"], 3)
        snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
        # Simulate a fresh process with changed snapdefs source and its newly imported usd function.
        runskept.code.cache_clear()
        self.addCleanup(runskept.code.cache_clear)
        with mock.patch.object(snapdefs, "__file__", __file__), mock.patch.object(runskept.snapcost, "usd", return_value=7):
            cards = json.loads(self.build())["cost"]["cards"]
        self.assertEqual(cards[0]["today"], 7)

    def test_same_size_damage_rebuilds_the_printed_row(self):
        cold = self.build()
        with contextlib.closing(sqlite3.connect(self.kept)) as db, db:
            issue, original = db.execute("SELECT issue, body FROM runs WHERE instr(body, ?)", (b'"four"',)).fetchone()
            db.execute("UPDATE runs SET body=? WHERE issue=?", (original.replace(b'"four"', b'"oops"'), issue))
        repaired = self.build()
        if repaired != cold:
            self.fail(self.asm.snapshot_diff(cold, repaired))
        with contextlib.closing(sqlite3.connect(self.kept)) as db:
            self.assertEqual(db.execute("SELECT body FROM runs WHERE issue=?", (issue,)).fetchone()[0], original)


class KeepCopy(unittest.TestCase):
    def test_reader_link_keeps_old_bytes_on_append(self):
        with tempfile.TemporaryDirectory() as d:
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"))
            records.keepcopy(f, ["0 1 m 3", "{}"])
            reader = os.path.join(d, "reader")
            os.link(records.link(f), reader)
            os.unlink(records.link(f))
            lines, _ = records.keepcopy(f, ["1 2 m 3", "{}"])
            self.assertEqual(lines, ["{}", "{}"])
            with open(reader) as old:
                self.assertEqual(old.read(), "{}\n")

    def test_keepcopy_does_not_reread_kept_copy_on_incremental_builds(self):
        """Self-heals entry hb09c7c44818b. Bug caught: keepcopy() read and decoded the whole kept copy from disk on
        every incremental build even when `since cards` returned only the newly appended line (or none)."""
        with tempfile.TemporaryDirectory() as d:
            f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"))
            l1 = json.dumps({"card": "c1", "issue": 1, "step": "picked", "time": "2026-11-17T10:00:00Z"}, separators=(",", ":"))
            l2 = json.dumps({"card": "c1", "issue": 1, "step": "build", "time": "2026-11-17T10:01:00Z"}, separators=(",", ":"))
            l3 = json.dumps({"card": "c2", "issue": 2, "step": "picked", "time": "2026-11-17T10:02:00Z"}, separators=(",", ":"))
            b12 = len((l1 + "\n" + l2 + "\n").encode("utf-8"))
            b3 = len((l3 + "\n").encode("utf-8"))
            reads = []
            real_open = open

            def spy_open(path, *a, **kw):
                if isinstance(path, str) and path.startswith(f.state + ".copy.r"):
                    reads.append(path)
                return real_open(path, *a, **kw)

            with mock.patch("builtins.open", spy_open):
                got1, lin1 = records.keepcopy(f, [f"0 {b12} m1 {b12}", l1, l2])
                kp = f.state + ".copy"
                os.unlink(records.link(f))
                inode = os.stat(kp).st_ino
                got2, lin2 = records.keepcopy(f, [f"{b12} {b12 + b3} m2 {b3}", l3])
                self.assertEqual(inode, os.stat(kp).st_ino, "an unlinked append copied the whole file")
                got3, lin3 = records.keepcopy(f, [f"{b12 + b3} {b12 + b3} m2 0"])
            self.assertEqual(reads, [], f"keepcopy() read the whole copy from disk on initial/incremental builds: {reads}")
            self.assertEqual((got1, lin1[1]), ([l1, l2], b12))
            self.assertEqual((got2, lin2), ([l1, l2, l3], (lin1[0], b12 + b3)))
            self.assertEqual((got3, lin3), ([l1, l2, l3], (lin1[0], b12 + b3)))
            # Out-of-band replacement of the copy invalidates the cache (different inode) and falls back to reading disk.
            alt = json.dumps({"card": "c9", "issue": 9, "step": "picked", "time": "2026-11-17T10:09:00Z"}, separators=(",", ":"))
            with open(f.state + ".copy.tmp", "wb") as fh:
                fh.write((l1 + "\n" + l2 + "\n" + alt + "\n").encode("utf-8"))
            os.replace(f.state + ".copy.tmp", f.state + ".copy")
            with mock.patch("builtins.open", spy_open):
                got4, _ = records.keepcopy(f, [f"{b12 + b3} {b12 + b3} m2 0"])
            self.assertEqual(len(reads), 1, "out-of-band replacement of the copy did not fall back to disk read")
            self.assertEqual(got4, [l1, l2, alt])

    def test_assemble_incremental_skips_copy_read_and_unchanged_cardruns(self):
        """Self-heals entries hb09c7c44818b & h2a1ecd32a899 through assemble.run(): after appending 3 lines for a new
        card to cards.jsonl, an incremental snapshot build neither calls records.readcopy() on the kept copy nor
        JSON-encodes the unchanged landed card in runskept, while writing the record lineage and byte offset into
        cards.jsonl.cardruns."""
        asm = importlib.import_module("pylib.tests.asmfix")
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asm.fixture(d)
            rc, _, err1 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err1)
            with open(os.path.join(st, "cards.jsonl.copy.at"), encoding="utf-8") as fh:
                lin_g = fh.read().split()[2]
            c9 = "c20261110T033000-ex-9"
            more = [asm.line(c9, 9, "picked", "03:30:00", title="nine"),
                    asm.line(c9, 9, "build", "03:31:00"),
                    asm.line(c9, 9, "landed", "03:32:00", sha="b" * 40, product=True)]
            with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as fh:
                fh.write("".join(x + "\n" for x in more))
            copy_reads, encoded = [], []
            real_read, real_enc = records.readcopy, runskept.enc

            def spy_read(path):
                copy_reads.append(path)
                return real_read(path)

            def spy_enc(v):
                if isinstance(v, dict) and "card" in v and "steps" in v:
                    encoded.append(v["card"])
                return real_enc(v)

            with mock.patch.object(records, "readcopy", spy_read), mock.patch.object(runskept, "enc", spy_enc):
                rc, out2, err2 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err2)
            self.assertEqual(copy_reads, [], f"assemble.run() re-read the whole kept copy: {copy_reads}")
            self.assertNotIn(asm.LANDED, encoded, f"unchanged landed card was encoded in runskept: {encoded}")
            self.assertIn(c9, encoded, f"newly appended card was not encoded in runskept: {encoded}")
            meta, _ = runskept.readkept(os.path.join(st, "cards.jsonl.cardruns.db"))
            self.assertEqual((meta["g"], meta["b"]), (lin_g, os.path.getsize(os.path.join(st, "cards.jsonl"))))
            self.assertIn(c9, [c["card"] for c in json.loads(out2)["metrics"]["cards"]])


class Lines(unittest.TestCase):
    """Bug: health and the Tests part read every line of the records on each build, and grew with the history. A
    summary read on from its offset in a file `retry` rewrote (its lines moved out of the card records): past the end
    of a shorter file, or, grown past the offset again, from the middle of a line, with the moved card's lines kept.
    Each summary is read again from the start then, and the lines appended to a file that was not rewritten are the
    only ones read."""

    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.kept = os.path.join(self.d.name, "rec.tests")
        self.read = []

        def reads(data):
            self.read.append(len([y for y in data.split(b"\n") if y]))
            return linesum.testvals(data)
        self.reader = ("tests", reads, linesum.TESTS[2])

    def tearDown(self):
        self.d.cleanup()

    @staticmethod
    def line(c, issue, step, minute, **x):
        return json.dumps({"card": c, "issue": issue, "step": step, "time": f"2026-11-17T10:{minute}:00Z", "tokens": {"claude": 1, "codex": 0},
                           "result": "pass" if step == "test" else "ok", "sha": "", "reason": "", "repo": "r", **x}, separators=(",", ":"))

    def sum(self, lines, **kw):
        self.read.clear()
        return linesum.linesum(self.kept, lines, self.reader, **kw)

    def test_reads_only_new_lines(self):
        ls = [y for c in (1, 2, 3) for y in (self.line(f"c{c}", c, "picked", f"0{c}"), self.line(f"c{c}", c, "test", f"1{c}", times={"a.test.sh": 1}))]
        # A shell reader's summary of the same file (`history test`), of its own key: the snapshot's is kept apart
        # (<kept>.copy), so neither makes the other's anew from the whole file.
        with open(self.kept, "w", encoding="utf-8") as fh:
            fh.write("0 0 shell-key\n")
        self.sum(ls)
        self.assertEqual(self.read, [6], "the first summary did not read the whole file")
        with open(self.kept, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "0 0 shell-key\n", "the snapshot wrote over the shell reader's summary")
        ls.append(self.line("c3", 3, "landed", "20"))
        self.sum(ls)
        self.assertEqual(self.read, [1], "the summary of a grown file read other than the one line appended")
        self.assertEqual(self.sum(ls), linesum.testvals("".join(y + "\n" for y in ls).encode()), "the summary differs from the reading of the whole file")
        self.assertEqual(self.read, [], "a file not grown since was read")
        # Rewritten shorter (c1 moved out): read from the start, c1 gone.
        ls = [y for y in ls if '"card":"c1"' not in y]
        got = self.sum(ls)
        self.assertEqual((self.read, [x["card"] for x in got if x["card"] == "c1"]), ([5], []), "a file rewritten shorter was not read from the start")
        # Rewritten again (c2 moved out) and grown past the offset since: read from the start again.
        ls = [y for y in ls if '"card":"c2"' not in y] + [self.line(f"c{c}", c, "test", f"3{c}", times={"a.test.sh": 2}) for c in (4, 5, 6)]
        got = self.sum(ls)
        self.assertEqual(self.read, [6], "a file rewritten and grown past its offset was not read from the start")
        self.assertEqual(got, linesum.testvals("".join(y + "\n" for y in ls).encode()), "the summary differs from the reading of the whole file")

    def test_empty_file_and_bad_summary(self):
        self.assertEqual(self.sum([]), [], "an empty file gave lines")
        self.assertFalse(os.path.exists(self.kept + ".copy"), "an empty file wrote a summary")
        ls = [self.line("c1", 1, "test", "01", times={"a.test.sh": 1})]
        self.sum(ls)
        with open(self.kept + ".copy", "a", encoding="utf-8") as fh:
            fh.write("not json\n")
        self.assertEqual(self.sum(ls), linesum.testvals((ls[0] + "\n").encode()), "a summary line that does not read was used")
        self.assertEqual(self.read, [1], "a summary with a line that does not read was not made anew")

    def test_copy_by_lineage(self):
        # The snapshot's copy is summed by its lineage, its bytes read from the link only past the offset; another
        # lineage makes it anew.
        ls = [self.line("c1", 1, "test", "01", times={"a.test.sh": 1}), self.line("c2", 2, "test", "02", times={"a.test.sh": 2})]
        link = os.path.join(self.d.name, "link")
        data = "".join(y + "\n" for y in ls).encode()
        with open(link, "wb") as fh:
            fh.write(data + b"partial line past the copy's bytes")
        self.sum([], lineage=("g1", len(data) - len(ls[1]) - 1), link=link)
        with open(self.kept + ".copy", encoding="utf-8") as fh:
            self.assertEqual(fh.readline().split(" ")[1], "g1", "the copy's summary is not summed by its lineage")
        got = self.sum([], lineage=("g1", len(data)), link=link)
        self.assertEqual((self.read, [x["card"] for x in got]), ([1], ["c1", "c2"]), "the copy's summary did not read only the line past its offset")
        self.sum([], lineage=("g2", len(data)), link=link)
        self.assertEqual(self.read, [2], "a copy of another lineage was not read from the start")


if __name__ == "__main__":
    unittest.main()
