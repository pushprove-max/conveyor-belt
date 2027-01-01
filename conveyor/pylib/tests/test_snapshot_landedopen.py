# SPDX-License-Identifier: Apache-2.0
"""The snapshot's held issues whose card landed and that stay open for unmet Done-when items (open.held landedOpen and
the card reason's open, pylib/snapshot/snapopen.py), which `foreman status` and the Board show as "landed, open for
<n> item(s)", apart from the issues that wait for the owner; and the owner's hold of a new issue that no one released
(its you reason's new), which the Board shows as "New, not released". Run by conveyor/unit/unit.sh when the module below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_landedopen.py."""
# unit: conveyor/pylib/snapshot/snapopen.py
# unit: conveyor/pylib/snapshot/snapmain.py
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/snapdefs.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/acts.py
# unit: conveyor/pylib/snapshot/snapneeds.py
# unit: conveyor/pylib/snapshot/track.py
# unit: conveyor/pylib/snapshot/panels.py
# unit: conveyor/pylib/rowsview.py
import importlib
import json
import os
import sys
import tempfile
import types
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapopen = importlib.import_module("pylib.snapshot.snapopen")
snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
partsfx = importlib.import_module("pylib.tests.partsfx")
asmfix = importlib.import_module("pylib.tests.asmfix")


def row(n, step="landed", card=None, **x):
    """partsfx.row() of issue n, ended at step with result ok whatever the step (a closed card's too)."""
    return {**partsfx.row(n, step, card, **x), "result": "ok"}


def part(rows, mine=(), splits=None, **ctl):
    """open of the open issues the rows name (none queued), with the owner's holds mine and the control record's other
    keys ctl."""
    nums = sorted({r["issue"] for r in rows})
    i = {"iss": [{"number": n, "title": f"t{n}", "labels": [], "body": ""} for n in nums], "ua": [], "q": {"order": []},
         "fu": "follow-up", "builtl": "built", "nobenefit": "no live benefit", "ow": [], "prio": ["P0", "P1", "P2"],
         "shuts": ["shut", "owner shut", "engine shut"], "soff": [], "rb": {}}
    s = types.SimpleNamespace(i=i, c=rows, ctl={**ctl, "held": list(mine)}, splits=splits or {}, tid={}, byis=lambda x: {},
                              issmeta=lambda x, num=None: {})
    return snapopen.openpart(s)


def held(rows, mine=(), **ctl):
    """open.held of the open issues the rows name (each held, none queued), with the owner's holds mine and the control
    record's other keys ctl, by issue."""
    return {h["issue"]: h for h in part(rows, mine, **ctl)["held"]}


def pushed(n, issue, **x):
    """Card row of issue n, landed and pushed, whose issue line has result issue, with x.after as Snap.afterof() works it out."""
    r = row(n, log=[{"step": "pushed", "result": "ok", "time": "2026-12-01T00:00:00Z"}, {"step": "issue", "result": issue}], **x)
    me = object.__new__(snapdefs.Snap)  # the inputs afterof() reads alone, with no records to build the rest from
    me.h, me.un, me.ctl, me.i = {"time": "2026-12-01T01:00:00Z", "unpushed": []}, {}, {}, {"wait": 600}
    r["x"]["after"] = me.afterof(r)
    return r


class PushBatch(unittest.TestCase):
    def test_cardless_push_tip_does_not_hide_failed_or_running_landings(self):
        acts = importlib.import_module("pylib.snapshot.acts")
        asmfix.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asmfix.fixture(d)
            asmfix.write(os.path.join(st, "control.json"), json.dumps({"rules": {"push": True}}))
            main = os.path.join(d, "main")

            def commit():
                asmfix.snapfix.gitdo(main, "commit", "--allow-empty", "-qm", "next")
                return asmfix.snapfix.gitdo(main, "rev-parse", "HEAD")

            a, b, tip, later = (commit() for _ in range(4))
            lines = []
            for n, card, sha in ((4, asmfix.LANDED, a), (5, asmfix.OPEN, b), (6, asmfix.UNPUSHED, later)):
                lines.extend([asmfix.line(card, n, "picked", "01:00:00"),
                              asmfix.line(card, n, "landed", "02:00:00", sha=sha, product=True)])
            lines.append(asmfix.line(asmfix.OPEN, 5, "push", "03:00:00", sha=tip, result="fail", kind="check",
                                     started="2026-11-09T02:45:00Z", check="a.test", failedChecks=["a.test", "b.test"]))
            asmfix.write(os.path.join(st, "cards.jsonl"), "\n".join(lines) + "\n")
            rc, out, err = asmfix.run_in(st, args)
            self.assertEqual(rc, 0, err)
            record = json.loads(out)
            # Pulse lost the file count when health kept only the first check.
            self.assertEqual(record["health"]["pushError"]["failedChecks"], ["a.test", "b.test"])
            self.assertEqual(record["health"]["pushError"]["started"], "2026-11-09T02:45:00Z")
            self.assertEqual({r["issue"]: r["track"]["steps"][5]["state"] for r in record["landed"]},
                             {4: "failed", 5: "failed", 6: "todo"})
            self.assertEqual([c["issue"] for c in record["needsYou"]["blocked"][0]["unpushed"]], [4, 5])
            # Bug it catches: Push anyway named only the failed push's landings, though it pushes the later one too.
            self.assertEqual([record["needsYou"]["blocked"][0][k] for k in ("landed", "timedOut")], [3, False])
            asmfix.write(os.path.join(st, "pushing"), json.dumps({"pid": os.getpid(), "sha": tip, "since": record["time"]}))
            now = {"ended": [asmfix.LANDED, asmfix.OPEN, asmfix.UNPUSHED], "endClosed": []}
            belt = acts.endedrows([json.loads(x) for x in lines], st, record, now, args)["endBelt"]
            self.assertEqual({k: r["track"]["steps"][5]["state"] for k, r in belt.items()},
                             {asmfix.LANDED: "now", asmfix.OPEN: "now", asmfix.UNPUSHED: "todo"})
            # An empty label makes On the belt and Pulse call the later landing a push in progress.
            self.assertEqual(belt[asmfix.UNPUSHED]["track"]["label"], "Landed, not pushed yet")

    def test_manual_failed_push_keeps_yesterdays_cost_and_todays_batch(self):
        """The day cut lost older costs and a pending Push step hid a failed manual batch."""
        assemble = importlib.import_module("pylib.snapshot.assemble")
        snapfix = importlib.import_module("pylib.tests.snapfix")
        panels = importlib.import_module("pylib.snapshot.panels")
        cards = [snapfix.card(f"c{n}", n, "landed", at, at, sha=str(n), usd=n)
                 for n, at in enumerate(["2026-11-09T11:00:00Z", "2026-11-10T11:00:00Z"], 1)]
        i = snapfix.inputs(cards, [])
        i["foreman"] = None
        i["control"]["rules"] = {"push": False}
        un = [{k: c[k] for k in ("card", "issue", "sha")} for c in cards]
        i["hs"].update(unpushed=un, blocked=[], waiting=[],
                       pushError={"cards": un, "time": i["hs"]["time"], "kind": "check", "check": "lint", "issue": 2})
        cache = types.SimpleNamespace(revs={}, livecache={}, runs_at=assemble.fromdate(i["hs"]["time"]))
        with snapfix.awayzone():
            snap = assemble.liveprojection(i, cache)
        records = [{"repo": "one", "snap": snap}]
        day = panels._landed_cards(records)
        self.assertEqual([(c["issue"], c["inPush"]) for c in day], [(2, True)])
        push, = panels._panel_belt(records, None, [], day, [])["data"]["pushes"]
        self.assertEqual([(c["title"], c["usd"]) for c in push["unpushed"]], [("c1", 1), ("c2", 2)])

    def test_late_landings_escape_failure_and_retry_clears_it_on_landed_today_and_belt(self):
        assemble = importlib.import_module("pylib.snapshot.assemble")
        snapfix = importlib.import_module("pylib.tests.snapfix")
        panels = importlib.import_module("pylib.snapshot.panels_hist")
        at = "2026-11-10T11:00:00Z"
        cards = [snapfix.card(f"c{n}", n, "landed", at, at, sha=str(n), log=[snapfix.ln("landed", "11:00:00")])
                 for n in range(1, 8)]
        i = snapfix.inputs(cards, [])
        i["foreman"] = None
        un = [{k: c[k] for k in ("card", "issue", "sha")} for c in cards]
        i["hs"].update(unpushed=un, blocked=[], waiting=[],
                       pushError={"sha": "4", "cards": un[:4], "time": i["hs"]["time"], "kind": "check", "check": "lint", "issue": 4})
        cache = types.SimpleNamespace(revs={}, livecache={}, runs_at=assemble.fromdate(i["hs"]["time"]))

        def landed(record):
            rows = panels._landed_cards([{"repo": "one", "snap": record}])
            return {r["issue"]: (r["pushed"], r["track"]["steps"][5]["state"]) for r in rows}

        with snapfix.awayzone():
            failed = assemble.liveprojection(i, cache)
            self.assertEqual(landed(failed), {n: (False, "failed" if n <= 4 else "todo") for n in range(1, 8)})
            self.assertEqual([x["issue"] for x in failed["needsYou"]["blocked"][0]["unpushed"]], [1, 2, 3, 4])
            i["hs"]["pushing"] = {"sha": "7", "cards": un, "stale": False}
            retry = assemble.liveprojection(i, cache)
            self.assertEqual(landed(retry), {n: (False, "now") for n in range(1, 8)})
            self.assertEqual({r["issue"] for r in retry["belt"]}, set(range(1, 8)))
            self.assertEqual(retry["needsYou"]["blocked"], [])


class LandedOpen(unittest.TestCase):
    # Bug it catches: an issue whose landed card left 2 Done-when items unmet showed only as "card landed", with the
    # issues that wait for the owner; its row now says landedOpen 2 and its card reason open 2.
    def test_landed_with_two_open_items(self):
        h = held([row(31, open=2)])[31]
        self.assertEqual((h["landedOpen"], h["reasons"]), (2, [{"kind": "card", "step": "landed", "card": "c31", "open": 2}]))

    # Bug it catches: an issue that also waits for the owner (their hold), or whose card is not pushed yet (shown as
    # Landed, not pushed), moved out of those lists; one with no open count, a closed card's count, or an older card's
    # count under a newer landed card with none (stale) read as landed and open.
    def test_odd_data_gives_no_landed_open(self):
        hs = held([row(33, open=1), row(34, open=1, after="wait"), row(35, step="closed", open=3), row(36),
                   row(37, card="c37a", open=2), row(37, card="c37b")], mine=[33])
        self.assertEqual({n: h["landedOpen"] for n, h in hs.items()}, {33: None, 34: None, 35: None, 36: None, 37: None})
        self.assertEqual([w.get("open") for w in hs[33]["reasons"] if w["kind"] == "card"], [1], "the owner's held issue keeps the count on its card reason")
        self.assertEqual([w.get("open") for n in (35, 36, 37) for w in hs[n]["reasons"]], [None, None, None])

    # Bug it catches: an open count of another shape (zero, a text, true) read as items unmet.
    def test_open_of_another_shape_is_none(self):
        hs = held([row(41, open=0), row(42, open="2"), row(43, open=True)])
        self.assertEqual({n: (h["landedOpen"], "open" in h["reasons"][0]) for n, h in hs.items()}, {41: (None, False), 42: (None, False), 43: (None, False)})

    # Bug it catches: GitHub refused dwkept()'s comment on the unmet items (issue fail), and afterof() read it as a
    # failed close (issuefail): the issue went on the belt and out of open.held, so neither view showed it landed and
    # open. A card that closes its issue (no open items) still shows a failed close on the belt.
    def test_refused_comment_keeps_the_issue_landed_and_open(self):
        rows = [pushed(51, "fail", open=2), pushed(52, "fail"), pushed(53, "ok", open=1)]
        self.assertEqual([r["x"]["after"] for r in rows], [None, "issuefail", None])
        o = part(rows)
        self.assertEqual(({h["issue"]: h["landedOpen"] for h in o["held"]}, o["split"]["belt"]), ({51: 2, 53: 1}, 1))

    # Bug it catches: an issue whose pushed card left 2 items unmet, and nothing else holds, was counted as held by a
    # label or skipped by a rule (split.labelOrRule); it now counts in split.landedOpen. One the owner also holds, a
    # landed card with no open items and one not pushed yet count as before (labelOrRule, labelOrRule, landed).
    def test_split_counts_landed_open_apart(self):
        self.assertEqual(part([row(61, open=2)])["split"], {"queued": 0, "you": 0, "labelOrRule": 0, "landed": 0, "landedOpen": 1, "belt": 0})
        self.assertEqual(part([row(61, open=2), row(62, open=2), row(63), row(64, open=1, after="wait")], mine=[62])["split"],
                         {"queued": 0, "you": 0, "labelOrRule": 2, "landed": 1, "landedOpen": 1, "belt": 0})


class NewHeld(unittest.TestCase):
    def test_covered_issue_and_card_keep_the_commit_without_a_second_approval_row(self):
        snapmain = importlib.import_module("pylib.snapshot.snapmain")
        snapfix = importlib.import_module("pylib.tests.snapfix")
        i = snapfix.inputs([], [])
        cover = {"reason": "Already done by #12: same fix", "sha": "abc123"}
        i["iss"] = [{"number": 5, "title": "Duplicate", "body": "", "labels": []}]
        i["control"] = {"held": [5], "covered": {"5": cover}}
        i.update(cf={}, cp={})
        i["tt"]["queued"] = [{"id": "cQ", "title": "Card", "body": "", "held": True, "covered": cover}]
        needs = snapmain.out(i)["needsYou"]
        self.assertEqual([(x.get("issue") or x.get("card"), x["sha"]) for x in needs["covered"]], [(5, "abc123"), ("cQ", "abc123")])
        self.assertEqual(needs["heldCards"], [])
        panels = importlib.import_module("pylib.snapshot.panels")
        repo = "https://example.com/org/sample"
        records = [{"repo": "sample", "repoUrl": repo, "snap": {"needsYou": needs}}]
        rows = panels._kind_entries(records, [{"kind": "covered", "from": ["needsYou", "covered"]}])["covered"]
        self.assertEqual([(x["repoUrl"], x["sha"], x["reason"]) for x in rows], [(repo, "abc123", cover["reason"])] * 2)

    def test_engine_shut_slice_still_counts_as_outstanding_but_not_on_belt(self):
        cards = ["ca", "cb"]
        rows = [row(4, "closed", split={"cards": cards, "filed": []}), row(5, card="ca"),
                {**row(6, "closed", card="cb"), "reason": "engine shut"}]
        op = part(rows, mine=[4], splits={"4": cards})
        parent = next(h for h in op["held"] if h["issue"] == 4)
        self.assertEqual(parent["reasons"][0]["waiting"], 1)
        self.assertEqual(op["split"]["belt"], 0)

    def test_split_only_keeps_a_hold_that_predates_it(self):
        # Start with the records because a card row used to drop split.held before the snapshot read it.
        asmfix.putback(self)
        lines = []
        with tempfile.TemporaryDirectory() as d:
            st, args = asmfix.fixture(d)
            for n, card in ((4, asmfix.LANDED), (5, asmfix.OPEN)):
                split = {"mode": "on", "hash": "h", "verdict": "split", "why": "w", "filed": [], "held": n == 5,
                         "size": {"areas": 1, "chars": 10, "doneWhen": 2, "files": 1}, "cards": [f"a{n}", f"b{n}"]}
                lines.extend([asmfix.line(card, n, "picked", "01:00:00"),
                              asmfix.line(card, n, "split", "01:01:00", result="split", split=split),
                              asmfix.line(card, n, "closed", "01:02:00", reason="split")])
            asmfix.write(os.path.join(st, "cards.jsonl"), "\n".join(lines) + "\n")
            asmfix.write(os.path.join(st, "control.json"), json.dumps({"held": [4, 5], "released": {"4": "2026-11-10T00:00:00Z"}}))
            rc, out, err = asmfix.run_in(st, args)
        self.assertEqual(rc, 0, err)
        op = json.loads(out)["open"]
        reasons = {h["issue"]: h["reasons"] for h in op["held"]}
        self.assertEqual(reasons[4], [{"kind": "split", "cards": ["a4", "b4"], "waiting": 2}])
        self.assertEqual(reasons[5], [{"kind": "split", "cards": ["a5", "b5"], "waiting": 2}, {"kind": "you"}])
        self.assertEqual((op["split"]["you"], op["split"]["belt"]), (0, 1))

    # Bug it catches: a new issue that the pick held under the start rule (held and startSeen, adopted() in
    # lib/control.sh) with no release on record showed as "Held by you", as a hold the owner made. Its you reason now
    # says new. A hold made by hand (not in startSeen) and one with a release on record (a split's or ask's hold keeps
    # it) do not.
    def test_a_new_issue_held_at_the_pick_is_new_not_released(self):
        hs = held([row(71), row(72), row(73)], mine=[71, 72, 73], startSeen=[71, 73], released={"73": "2026-12-01T00:00:00Z"})
        you = {n: [w for w in h["reasons"] if w["kind"] == "you"] for n, h in hs.items()}
        self.assertEqual(you, {71: [{"kind": "you", "new": True}], 72: [{"kind": "you"}], 73: [{"kind": "you"}]})

    # Bug it catches: snapopen.py did not emit issueKey/issueUrl on open.held, open.umbrellas, or open.issues (while
    # snapbelt.py and snapdefs.py did), so non-GitHub/local snapshots lost tracker keys and URLs on open entries.
    def test_tracker_issue_meta_in_open_belt_queue_and_landed(self):
        snapmain = importlib.import_module("pylib.snapshot.snapmain")
        snapfix = importlib.import_module("pylib.tests.snapfix")
        lin_url = "https://linear.example.com/issue/ENG-{n}"
        iss = [
            {"number": 4, "key": "ENG-4", "url": lin_url.format(n=4), "title": "held", "labels": [], "body": "",
             "parts": [{"ref": "#5", "number": 5, "open": True}]},
            {"number": 5, "key": "ENG-5", "url": lin_url.format(n=5), "title": "belt", "labels": [], "body": ""},
            {"number": 11, "key": "ENG-11", "url": lin_url.format(n=11), "title": "queued", "labels": [], "body": ""},
        ]
        cards = [
            snapfix.card("c5", 5, "build", "2026-11-10T08:00:00Z", None),
            row(6, "landed", card="c6"),
        ]
        i = snapfix.inputs(cards, [])
        i["hs"]["trackerType"] = "linear"
        i["iss"] = [*iss, {"number": 6, "key": "ENG-6", "url": lin_url.format(n=6), "title": "landed", "labels": [], "body": ""}]
        i["next"] = [{"issue": 11, "title": "queued"}]
        i["q"] = {
            "order": [{"issue": 11, "title": "queued"}],
            "holding": [{"issue": 4, "title": "held"}],
            "skipped": [{"issue": 4, "title": "held"}],
            "waiting": [{"issue": 4, "title": "held", "waitsFor": []}],
        }
        out = snapmain.out(i)
        self.assertEqual((out["open"]["issues"][0]["issue"], out["open"]["issues"][0]["issueKey"], out["open"]["issues"][0]["issueUrl"]),
                         (4, "ENG-4", lin_url.format(n=4)))
        self.assertEqual((out["open"]["held"][0]["issue"], out["open"]["held"][0]["issueKey"], out["open"]["held"][0]["issueUrl"]),
                         (4, "ENG-4", lin_url.format(n=4)))
        self.assertEqual((out["open"]["umbrellas"][0]["issue"], out["open"]["umbrellas"][0]["issueKey"], out["open"]["umbrellas"][0]["issueUrl"]),
                         (4, "ENG-4", lin_url.format(n=4)))
        self.assertEqual((out["belt"][0]["issue"], out["belt"][0]["issueKey"], out["belt"][0]["issueUrl"]),
                         (5, "ENG-5", lin_url.format(n=5)))
        self.assertEqual((out["landed"][0]["issue"], out["landed"][0]["issueKey"], out["landed"][0]["issueUrl"]),
                         (6, "ENG-6", lin_url.format(n=6)))
        for k in ("next", "order", "holding", "skipped", "waiting"):
            e = out["queue"][k][0]
            expected_n = 11 if k in ("next", "order") else 4
            self.assertEqual((e["issue"], e["issueKey"], e["issueUrl"]),
                             (expected_n, f"ENG-{expected_n}", lin_url.format(n=expected_n)), k)

        # Local tracker omits remote URL -> explicit issueUrl: None alongside integer issue and issueKey.
        i_local = snapfix.inputs([snapfix.card("c5", 5, "build", "2026-11-10T08:00:00Z", None)], [])
        i_local["hs"]["trackerType"] = "local"
        i_local["iss"] = [{"number": 5, "key": "LOC-5", "title": "local", "labels": [], "body": ""}]
        out_local = snapmain.out(i_local)
        self.assertEqual((out_local["open"]["issues"][0]["issue"], out_local["open"]["issues"][0]["issueKey"],
                          out_local["open"]["issues"][0]["issueUrl"]), (5, "LOC-5", None))
        self.assertEqual((out_local["belt"][0]["issue"], out_local["belt"][0]["issueKey"],
                          out_local["belt"][0]["issueUrl"]), (5, "LOC-5", None))


if __name__ == "__main__":
    unittest.main()
