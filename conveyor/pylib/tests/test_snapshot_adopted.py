# SPDX-License-Identifier: Apache-2.0
"""The snapshot's adopted() (pylib/snapshot/records.py), the port of adopted() in lib/control.sh, called directly: its
held list against the open issues. Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_adopted.py."""
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/snapshot/issues.py
import contextlib
import importlib
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
records = importlib.import_module("pylib.snapshot.records")
issues = importlib.import_module("pylib.snapshot.issues")


def issue(n, **more):
    return {"number": n, "labels": [], "authorAssociation": "OWNER", **more}


def record(held, seen):
    return {"held": held, "startSeen": seen, "startHeld": [], "filing": None, "forced": [], "order": [], "now": []}


def adopted(c, opn, fresh=False):
    return records.adopted(c, opn, "conveyor-followup", [], [], None, fresh)


class AdoptedHeld(unittest.TestCase):
    def snapshot(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)

        class F:
            st, repo = tmp, "sample"
            code, lanekinds, lanesmax, nowmax, cardidre = CONVEYOR, ["issue"], 100, 3, "^c[0-9]+$"

            def path(self, name):
                return os.path.join(tmp, "control.json" if name == "CONTROL" else name)

            def text(self, k):
                return "conveyor-followup"

            def get(self, k):
                return None

        return F()

    def test_legacy_parent_first_seen_with_parts_before_issues_write(self):
        # Bug caught: until issues.json caught up, the Board showed a parent in handHeld as held by the owner.
        f = self.snapshot()
        c = dict(record([3, 5], [3, 5]), handHeld=[3, 5])
        opened = [issue(3, parts=[4]), issue(5, parts=[6])]
        log = os.path.join(f.st, "rulings.jsonl")
        with open(log, "w", encoding="utf-8") as fh:
            json.dump({"repo": f.repo, "source": "dashboard", "question": "Board control: hold 5"}, fh)
        with mock.patch.dict(os.environ, CONVEYOR_RULING_LOG=log):
            new = records.adoptnow(f, c, opened, io.StringIO())
        self.assertEqual(c, dict(record([3, 5], [3, 5]), handHeld=[3, 5]))
        self.assertEqual(new, dict(c, handHeld=[5], planHeld=[3]))

    def test_new_parent_reports_unreadable_ruling_before_saving(self):
        # Bug caught: adoption could succeed without reporting the invalid ruling when only the fresh list showed parts.
        f = self.snapshot()
        with open(f.path("CONTROL"), "w", encoding="utf-8") as fh:
            json.dump({"held": [3], "handHeld": [3]}, fh)
        log = os.path.join(f.st, "rulings.jsonl")
        with open(log, "w", encoding="utf-8") as fh:
            fh.write("invalid\n")
        err = io.StringIO()
        with mock.patch.dict(os.environ, CONVEYOR_RULING_LOG=log):
            self.assertFalse(records.adopt(f, [issue(3, parts=[4])], err))
        self.assertIn(f"{log} line 1", err.getvalue())

    def test_closed_leaves_held(self):
        # Bug caught: the Board's snapshot kept a closed issue in held and startSeen after the engine's adopted() dropped
        # it. #3 is closed, #5 open, #9 above every open issue (filed after the list was read): #3 goes, the others stay.
        # The list is fresh: read after the record's last write.
        c = adopted(record([3, 5, 9], [3, 5, 9]), [issue(5), issue(7)], True)
        self.assertEqual((c["held"], c["startSeen"]), ([5, 9], [5, 9]))

    def test_pin_kept_for_followup(self):
        # Bug caught: a Board refresh (adoptnow()) dropped the pin of #20 once its card landed, while a review follow-up
        # of #20 still took its place in the order from it: first while the card filed it (a landed line with filing
        # and no filed line yet, so no entry names it), then while its entry in testactions/cards.json waits. #4,
        # landed with no follow-up, loses its pin each time.
        f = self.snapshot()

        lines = [json.dumps({"card": "c-4", "issue": 4, "step": "landed"}),
                 json.dumps({"card": "c-20", "issue": 20, "step": "landed", "filing": True})]
        c = dict(record([], []), order=[20, 4])
        with mock.patch.object(records, "ask", lambda st, qs: (lines,)):
            self.assertEqual(records.adoptnow(f, dict(c), [issue(21)], io.StringIO())["order"], [20], "while #20 files")
            lines.append(json.dumps({"card": "c-20", "issue": 20, "step": "filed", "followups": []}))
            os.makedirs(os.path.join(f.st, "testactions"))
            with open(os.path.join(f.st, "testactions", "cards.json"), "w", encoding="utf-8") as fh:
                json.dump({"cards": [{"id": "c20261201T000001-t-0", "card": None, "parent": 20}]}, fh)
            self.assertEqual(records.adoptnow(f, dict(c), [issue(21)], io.StringIO())["order"], [20], "while it waits")

    def test_pin_filing_per_issue(self):
        # Bug caught: filingissues() delegated to landstate() on each issue's newest card instead of keeping the last
        # landed, filed or blocked line per issue, so adoptnow() kept #20 (last such line is c1-20 blocked) and dropped
        # #22 (last such line is c1-22 landed with filing).
        f = self.snapshot()

        lines = [json.dumps(x) for x in [
            {"card": "c1-20", "issue": 20, "step": "picked"},
            {"card": "c2-20", "issue": 20, "step": "picked"},
            {"card": "c2-20", "issue": 20, "step": "landed", "filing": True},
            {"card": "c1-20", "issue": 20, "step": "blocked"},
            {"card": "c1-22", "issue": 22, "step": "landed", "filing": True},
            {"card": "c2-22", "issue": 22, "step": "picked"},
        ]]
        c = dict(record([], []), order=[20, 22])
        # Adoption used to decode the same cards again to find pending filings.
        with mock.patch.object(records, "ask", lambda st, qs: (lines,)), mock.patch.object(records, "loads", wraps=records.loads) as parse:
            self.assertEqual(records.adoptnow(f, dict(c), [issue(21)], io.StringIO())["order"], [22])
            parse.assert_called_once_with(lines)

    def test_empty_list_drops_none(self):
        # Bug caught: with no open issue read, every number would count as closed and leave held.
        c = adopted(record([3, 5], [3, 5]), [], True)
        self.assertEqual((c["held"], c["startSeen"]), ([3, 5], [3, 5]))

    def test_stale_list_keeps_later_hold_and_release(self):
        # Bug caught: a list read while #5 was closed dropped #5 after the owner reopened it and ran `control hold 5` (lost
        # from held) or `control release 5` (lost from startSeen, so the next read held it again). A list read before
        # the record's last write (not fresh) drops nothing.
        for c in (record([5], []), record([], [5])):
            out = adopted(c, [issue(7)])
            self.assertEqual((out["held"], out["startSeen"]), (c["held"], c["startSeen"]))

    def test_listsseen(self):
        # Bug caught: with only listnewer(), a write after the read that holds and releases nothing (`control cap`) kept
        # a closed issue in startSeen. The last hold or release stamped at 01:46:40 (core.stamp()): a list read at
        # 01:46:41 is fresh; one of that second, two readAt (the oldest counts), no readAt or no stamp are not. A stamp
        # that is not one line of a time is not either, and is said on err with the file and its line.
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        p = os.path.join(tmp, "control.json")
        late = [issue(7, readAt="2001-09-09T01:46:41Z")]
        err = io.StringIO()
        self.assertFalse(records.listsseen(p, late, err), "no stamp")
        records.core.stamp(p, "2001-09-09T01:46:40Z")
        self.assertTrue(records.listsseen(p, late, err), "stamped before the list was read")
        self.assertFalse(records.listsseen(p, [issue(7, readAt="2001-09-09T01:46:40Z")], err), "read in that second")
        self.assertFalse(records.listsseen(p, late + [issue(9, readAt="2001-09-09T01:46:39Z")], err), "two readAt")
        self.assertFalse(records.listsseen(p, [issue(7)], err), "no readAt")
        self.assertEqual(err.getvalue(), "")
        for bad in ("", "\n", "2001-09-09T01:46:40Z", "2001-09-09T01:46:40Z\n\n", "2001-09-09 01:46:40\n", "1000000000\n",
                    "2001-09-09T01:46:40Z\n2001-09-09T01:46:41Z\n"):
            with open(p + ".heldat", "w") as fh:
                fh.write(bad)
            err = io.StringIO()
            self.assertFalse(records.listsseen(p, late, err), repr(bad))
            self.assertIn(f"{p}.heldat: line 1 is", err.getvalue(), repr(bad))

    def test_listnewer(self):
        # Bug caught: the snapshot took any kept list (the feed's, ISSUES, SNAPGH) as newer than the record, or none
        # (closed numbers never left). The oldest readAt of the list must be after the record file's time, in whole
        # seconds; a list with no readAt, or no record file, is not newer.
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        p = os.path.join(tmp, "control.json")
        with open(p, "w") as fh:
            fh.write("{}\n")
        os.utime(p, (1000000000.5, 1000000000.5))  # 2001-09-09T01:46:40.5Z
        at = {"2001-09-09T01:46:39Z": False, "2001-09-09T01:46:40Z": False, "2001-09-09T01:46:41Z": True}
        for t, want in at.items():
            self.assertEqual(records.listnewer(p, [issue(7, readAt=t)]), want, t)
        two = [issue(5, readAt="2001-09-09T01:46:41Z"), issue(7, readAt="2001-09-09T01:46:39Z")]
        self.assertFalse(records.listnewer(p, two), "two readAt: the oldest counts")
        self.assertFalse(records.listnewer(p, [issue(7)]), "no readAt")
        self.assertFalse(records.listnewer(p, []), "empty list")
        self.assertFalse(records.listnewer(os.path.join(tmp, "none.json"), [issue(7, readAt="2001-09-09T01:46:41Z")]), "no file")

    def test_reopened_held(self):
        # Bug caught: the snapshot showed a reopened issue queued while the engine held it. #6 is REOPENED and not in
        # startSeen: held. #5 is REOPENED but in startSeen (released before): not held. #7 has no stateReason.
        opn = [issue(5, stateReason="REOPENED"), issue(6, stateReason="REOPENED"), issue(7)]
        c = adopted(record([], [5]), opn)
        self.assertEqual((c["held"], c["startSeen"]), ([6], [5, 6]))

    def test_snapshot_read_holds_reopened(self):
        # Bug caught: the snapshot's read of the open issues (snapissues()) did not ask gh for stateReason, so no issue
        # it read was REOPENED and its adopted() showed a reopened issue queued. gh gives only the fields asked for.
        whole = [{"number": 6, "title": "t6", "body": "", "labels": [], "stateReason": "REOPENED"}]

        def gh(f, args, timeout=None, failed_out=False, stdin=None):
            if args[:2] == ["issue", "list"]:
                ask = args[args.index("--json") + 1].split(",")
                return json.dumps([{k: v for k, v in i.items() if k in ask} for i in whole])
            if "--paginate" in args:
                return json.dumps({"data": {"repository": {"nameWithOwner": "o/r", "issues": {"nodes": [
                    {"number": 6, "authorAssociation": "OWNER", "author": {"login": "o"}}]}}}})
            raise issues.GhFailed(f"no answer for {args}")

        class F:
            github, main = "", ""

            def path(self, name):
                return os.path.join(os.sep, "nonexistent", name)

            def clock(self):
                return 0

            def get(self, key):
                return ""

        with mock.patch.object(issues, "gh", gh):
            opn = issues.snapissues(F())
        c = adopted(record([], []), opn)
        self.assertEqual((c["held"], c["startSeen"]), ([6], [6]))


class ReadStart(unittest.TestCase):
    """The read of the open issues (openissues(), pylib/snapshot/issues.py) against the last hold or release's stamp."""
    S = 1000000000  # 2001-09-09T01:46:40Z

    def refresh(self, now="", during=None, stamp="2001-09-09T01:46:40Z\n"):
        """The Board's refresh at S + 0.4 (#7 open, #5 closed), its clock moved only by its waits; during(p) runs
        inside the first ask of GitHub, before it answers. Returns (the list, the control record's path, the waits); the
        asks are in self.asks."""
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        p = os.path.join(tmp, "control.json")
        clock, waits, self.asks = [self.S + 0.4], [], []

        def gh(f, args, timeout=None, failed_out=False, stdin=None):
            self.asks.append(args)
            if during and len(self.asks) == 1:
                during(p)
            return json.dumps([{"number": 7, "title": "t7", "body": "", "labels": []}])

        class F:
            github, main = "", ""

            def get(self, key):
                return ""

            def __init__(self):
                self.now = now

            def path(self, name):
                return p if name == "CONTROL" else os.path.join(tmp, name)

            def clock(self):
                return clock[0]

        def sleep(s):
            waits.append(s)
            clock[0] += s

        with open(p + ".heldat", "w") as fh:  # `control release 5` (core.stamp()), in the second the refresh starts
            fh.write(stamp)
        with mock.patch.object(issues, "gh", gh), mock.patch.object(issues.time, "sleep", sleep):
            opn = issues.openissues(F(), "number,title,body,labels")
        return opn, p, waits

    def test_release_in_the_reads_second(self):
        # Bug caught: a release stamped in the second the refresh began had readAt equal to its stamp, so listsseen()
        # took it as after the read; with a `control cap` write after the read (listnewer() false) closed #5 stayed in
        # startSeen and went to Queue, not held, once reopened. The read now begins in the next second.
        opn, p, waits = self.refresh()
        with open(p, "w") as fh:  # `control cap 2` during the refresh: the record's file is newer than the list
            json.dump(record([], [5]), fh)
        self.assertEqual(([i["readAt"] for i in opn], len(waits)), (["2001-09-09T01:46:41Z"], 1))
        fresh = records.listnewer(p, opn) or records.listsseen(p, opn, io.StringIO())
        c = adopted(record([], [5]), opn, fresh)
        self.assertEqual(c["startSeen"], [], "closed #5 stayed in startSeen")
        c = adopted(c, [issue(5, stateReason="REOPENED"), issue(7)], fresh)
        self.assertEqual(c["held"], [5], "reopened #5 was not held")

    def test_release_before_githubs_answer(self):
        # Bug caught: the reader checked the old stamp, `control release 5` ended in that second, and #5 was closed
        # before GitHub answered (#7 alone). The release stamp equalled readAt, so with a `control cap` write after the
        # read closed #5 stayed in startSeen and went to Queue once reopened. The list is now read again, a second on.
        def release(p):
            records.core.stamp(p, "2001-09-09T01:46:40Z")
        opn, p, waits = self.refresh(during=release, stamp="2001-09-09T01:46:39Z\n")
        with open(p, "w") as fh:  # `control cap 2` during the refresh
            json.dump(record([], [5]), fh)
        self.assertEqual((opn[0]["readAt"], len(waits), len(self.asks)), ("2001-09-09T01:46:41Z", 1, 2))
        fresh = records.listnewer(p, opn) or records.listsseen(p, opn, io.StringIO())
        c = adopted(record([], [5]), opn, fresh)
        self.assertEqual(c["startSeen"], [], "closed #5 stayed in startSeen")
        # The other way: a hold stamped after GitHub's answer, in readAt's second, does not count as seen by the list,
        # or the list (#5 closed when read) would erase it once the owner reopens #5 and holds it.
        records.core.stamp(p, opn[0]["readAt"])
        self.assertFalse(records.listsseen(p, opn, io.StringIO()), "a hold made after the read counted as seen")

    def test_bad_stamp_does_not_wait(self):
        # Bug caught: a stamp that does not read (listsseen() says it, and takes no list as fresh) must not stop the
        # read or make it wait; nor may one of another second.
        for bad in ("garbage\n", "", "2001-09-09T01:46:39Z\n"):
            opn, _, waits = self.refresh(stamp=bad)
            self.assertEqual((opn[0]["readAt"], waits), ("2001-09-09T01:46:40Z", []), repr(bad))

    def test_fixed_clock_does_not_wait(self):
        # Bug caught: a fixed clock (CONVEYOR_NOW) never reaches the next second, so a wait for it would never end.
        opn, _, waits = self.refresh(now=str(self.S))
        self.assertEqual((opn[0]["readAt"], waits), ("2001-09-09T01:46:40Z", []))

    def test_fresh_list_drops_newest_closed_pin(self):
        # Self-heals entry heae6ab7e7c4d. Bug caught: adopted() kept a pin above every open issue even when the list
        # was fresh (listnewer), so closing the newest pinned issue #2 without a landed card left [1, 2] pinned.
        # A stale list (listnewer false after `control order 1 9`) still keeps newer pin #9.
        c = dict(record([], []), order=[1, 2])
        self.assertEqual(records.adopted(c, [issue(1)], "conveyor-followup", [], [], None, True, (), True)["order"], [1])
        self.assertEqual(records.adopted(c, [], "conveyor-followup", [], [], None, True, (), True)["order"], [])
        self.assertEqual(records.adopted(dict(record([], []), order=[1, 9]), [issue(1)], "conveyor-followup", [], [], None, True, (), False)["order"], [1, 9])
        # Through the real caller adopt(): listnewer True drops closed #2; listnewer False keeps newly pinned #9.
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        ctl = os.path.join(tmp, "control.json")
        with open(ctl, "w", encoding="utf-8") as fh:
            json.dump({"order": [1, 2]}, fh)
        os.utime(ctl, (1000000000, 1000000000))  # 2001-09-09T01:46:40Z

        class F:
            st, state, code, locklimit, now = tmp, os.path.join(tmp, "cards.jsonl"), CONVEYOR, 5, "1000000002"
            repo = "sample"
            lanekinds, lanesmax, nowmax, cardidre = ["issue"], 100, 3, "^c[0-9]+$"

            def path(self, name):
                return ctl if name == "CONTROL" else os.path.join(tmp, name)

            def text(self, k):
                return "conveyor-followup"

            def get(self, k):
                return None

        with mock.patch.object(records, "ask", lambda st, qs: ([],)):
            self.assertTrue(records.adopt(F(), [issue(1, readAt="2001-09-09T01:46:41Z")], io.StringIO()))
            with open(ctl, encoding="utf-8") as fh:
                self.assertEqual(json.load(fh)["order"], [1])
            with open(ctl, "w", encoding="utf-8") as fh:
                json.dump({"order": [1, 9]}, fh)
            os.utime(ctl, (1000000002, 1000000002))  # newer than readAt: stale list
            self.assertTrue(records.adopt(F(), [issue(1, readAt="2001-09-09T01:46:41Z")], io.StringIO()))
            with open(ctl, encoding="utf-8") as fh:
                self.assertEqual(json.load(fh)["order"], [1, 9])

    def test_adopt_lock_capped(self):
        # Bug caught (#4684): adopt() waited the full LOCKLIMIT (120 s) when another writer held the card records'
        # lock, pushing snapshot age past the Board's Stale limit. With locklimit=120, adopt() must cap its wait at
        # 10 s and log 10 s, redheld() must keep 120 s, and the next adopt() must hold the unheld issue.
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        ctl = os.path.join(tmp, "control.json")
        was = '{"start":"held","startHeld":[{"from":0,"to":null}]}\n'
        with open(ctl, "w", encoding="utf-8") as fh:
            fh.write(was)

        class F:
            st, state, code, locklimit, now = tmp, os.path.join(tmp, "cards.jsonl"), CONVEYOR, 120, "1000000002"
            repo = "sample"
            lanekinds, lanesmax, nowmax, cardidre = ["issue"], 100, 3, "^c[0-9]+$"

            def path(self, name):
                return ctl if name == "CONTROL" else os.path.join(tmp, name)

            def text(self, k):
                return "conveyor-followup"

            def get(self, k):
                return None

        f = F()
        err = io.StringIO()
        seen = []

        @contextlib.contextmanager
        def fake_waited(path, limit, shared=False):
            seen.append((path, limit, shared))
            if not shared:
                raise TimeoutError(path)
            yield None

        with mock.patch.object(records, "waited", fake_waited):
            self.assertFalse(records.adopt(f, [issue(4)], err))
            with records.redheld(f):
                pass
        self.assertEqual(seen, [(f.state, 10, False), (f.path("MAINRED") + ".lock", 120, True)])
        self.assertIn("conveyor: the snapshot's adopt ran out of time: the card records' lock was not free within 10 s", err.getvalue())
        with open(ctl, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), was, "adopt wrote its hold without the card records' lock")
        # Once the lock is free, the next adopt holds the issue.
        self.assertTrue(records.adopt(f, [issue(4)], err))
        with open(ctl, encoding="utf-8") as fh:
            self.assertEqual(json.load(fh).get("held"), [4])


if __name__ == "__main__":
    unittest.main()
