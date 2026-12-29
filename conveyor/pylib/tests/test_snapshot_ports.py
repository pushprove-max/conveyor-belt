# SPDX-License-Identifier: Apache-2.0
"""The ports of the snapshot's jq (pylib/snapshot/): each on fixtures, against the jq it ports run on the same fixtures
(jq/track.jq, jq/metrics.jq, jq's own sort, group and round), so a card's track, its metrics and the order of a list
are what the Board reads today when Python makes them. jq runs once a case: what the port must give is what jq gives,
not a copy of it kept here; but the card runs, whose jq (CARDRUNS) the bash snapshot had and is gone, are checked
against what that jq gave. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_ports.py."""
# unit: conveyor/pylib/snapshot/track.py
# unit: conveyor/pylib/snapshot/metrics.py
# unit: conveyor/pylib/snapshot/jqv.py
# unit: conveyor/pylib/snapshot/onmain.py
# unit: conveyor/pylib/rowsview.py
import hashlib
import importlib
import json
import os
import sys
import types
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
track = importlib.import_module("pylib.snapshot.track")
metrics = importlib.import_module("pylib.snapshot.metrics")
jqv = importlib.import_module("pylib.snapshot.jqv")
onmain = importlib.import_module("pylib.snapshot.onmain")
rowsview = importlib.import_module("pylib.rowsview")
rowsio = importlib.import_module("pylib.snapshot.rowsio")
timerates = importlib.import_module("pylib.snapshot.timerates")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = jqv.enc
NOW, ln, RUNS, SAMPLES = snapfix.NOW, snapfix.ln, snapfix.RUNS, snapfix.SAMPLES


jq, source = snapfix.jq, snapfix.source


# Cards whose logs take each branch of the two reduces of the track (Seventeen and Six): a card landed, pushed and its
# issue closed after a failed review and its fix; one running after a failed test before the review (pretest), a lint
# gate's fix of the review, a Done-when fix, a rebase and a grown change; one blocked at its dependencies after a
# session read the hidden store; one of issue 0 closed with its follow-ups filed, a test run that reused and ran files
# again and ran the hidden files, and a landed change that differs from the checked one; and a card with no log.
# The hidden run (lib/hidden.sh hiddentest()) and its two marks: a reader that dropped the run drew no Hidden tests
# pill, and one that dropped hiddenSeen or landedDiffers left that note out of the pill's tip.
HID = {"commit": "a" * 40, "patchId": "b" * 40, "pass": True, "seen": False,
       "files": [{"path": "t/a.test.sh", "says": "A cut line keeps its last word.", "rc": 0, "seconds": 1}]}
CARDS = [
    {"card": "cA", "issue": 7, "step": "landed", "result": "landed", "title": "t", "x": {"after": "issue", "log": [
        ln("picked", "01:00:00", created="2026-11-09T01:00:00Z"), ln("worktree", "01:01:00", took=5), ln("deps", "01:02:00", took=2),
        ln("brief", "01:03:00", took=1), ln("start", "01:03:01", of="build"), ln("build", "01:20:00", took=900),
        ln("start", "01:20:01", of="review"), ln("review", "01:30:00", took=500, result="fail"), ln("start", "01:30:01", of="fix"),
        ln("fix", "01:40:00", took=400), ln("start", "01:40:01", of="review"), ln("review", "01:50:00", took=300, result="pass"),
        ln("start", "01:50:01", of="test"), ln("test", "02:00:00", took=600, result="pass", wait=10, run=590),
        ln("landed", "02:05:00", took=60), ln("pushed", "02:06:00", took=20, flaky={"files": ["a.test.sh"]}),
        ln("issue", "02:07:00", took=3, result="ok")]}},
    {"card": "cB", "issue": 8, "step": "start", "result": "", "title": "t", "live": {"at": "2026-11-10T03:00:00Z", "files": 3},
     "x": {"log": [
         ln("picked", "02:00:00", created="2026-11-10T01:00:00Z"), ln("worktree", "02:01:00", took=5, reason="kept from cZ"),
         ln("build", "02:10:00", took=500), ln("start", "02:10:01", of="test", before="review"),
         ln("test", "02:20:00", took=600, result="fail", before="review", again=[{"file": "a.test.sh"}]),
         ln("start", "02:20:01", of="fix"), ln("fix", "02:30:00", took=300),
         ln("test", "02:35:00", took=200, result="pass", before="review", ranFiles=["b.test.sh"]),
         ln("start", "02:35:01", of="review"), ln("review", "02:40:00", took=200, result="pass"),
         ln("lint", "02:41:00", result="findings", gate="review"), ln("start", "02:41:01", of="fix"), ln("fix", "02:45:00", took=100),
         ln("fix", "02:46:00", took=50, reason="the Done-when check failed: D2"), ln("start", "02:47:00", of="rebase", took=4),
         ln("rebase", "02:50:00", took=100), ln("grown", "02:51:00", result="split", grown={"files": 30, "after": 12}),
         ln("start", "02:52:00", of="test")]}},
    {"card": "cC", "issue": 9, "step": "blocked", "result": "blocked", "title": "t", "x": {"log": [
        ln("picked", "03:00:00", created="bad"), ln("worktree", "03:01:00", took=5), ln("blocked", "03:02:00", took=7, stop="deps", hidden={**HID, "seen": True})]}},
    {"card": "cD", "issue": 0, "step": "closed", "result": "closed", "title": "t", "x": {"shut": True, "log": [
        ln("picked", "04:00:00", created="2026-11-10T03:00:00Z"), ln("build", "04:10:00", took=100),
        ln("test", "04:20:00", took=10, result="pass", reused=True, rerun={"n": 1}, hidden=HID), ln("filed", "04:30:00", took=9, n=2),
        ln("landed", "04:31:00", took=5, landedDiffers=True),ln("closed", "04:32:00"), ln("issue", "04:33:00", took=1, result="no")]}},
    {"card": "cE", "issue": 10, "step": "picked", "result": "", "title": "t", "x": {"log": [], "at": "landing"}},
]


class Track(unittest.TestCase):
    rows_args = ("-s", "--argjson", "max", "3", *(a for n in ("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut") for a in ("--arg", n, "-")))

    def test_pass_keeps_check_retry_and_file_selection(self):
        # Both log and track used to drop the recovery on a passing Test step.
        why = "The checks ran again: FAIL x: timed out after 30 seconds"
        line = {"card": "c1", "issue": 1, "step": "test", "time": "2026-11-10T02:05:00Z", "result": "pass",
                "reason": why, "list": {"files": 1, "why": "Changed cases only"}}
        card = json.loads(jq(source("jq/rows.jq"), line, *self.rows_args))[0]
        log = rowsview.logline(line, 0, None, {})
        self.assertEqual(card["x"]["log"][0]["reason"], why)
        self.assertEqual(log["reason"], why)
        records = json.loads(jq(source("jq/track.jq") + " track(2; null) | .records", card))
        card["x"]["log"] = [log]
        for steps in (records, track.track(card, 2, None)["records"]):
            self.assertEqual([s.get("why") for s in steps if s["name"] == "tests passed"], [why + "\nChanged cases only"])

    def test_failed_relnotes_show_the_reason_after_landing(self):
        reason = "The call timed out."
        lines = [ln("landed", "10:00:00", card="c1", issue=1, result="landed"),
                 ln("relnotes", "10:00:03", card="c1", issue=1, result="failed", reason=reason)]
        card = rowsview.rows(lines, {"max": 3})[0]
        jq_card = json.loads(jq(source("jq/rows.jq"), lines, *self.rows_args[1:]))[0]
        records = track.track(card, 2, None)["records"]
        self.assertEqual([(r["state"], r.get("why")) for r in records[-2:]], [("done", None), ("failed", reason)])
        self.assertEqual(enc(records), jq(source("jq/track.jq") + " track(2; null) | .records", jq_card))

    def test_whole_and_relnotes_cost_and_unpriced_calls_reach_both_rate_windows(self):
        cs = [{"card": k, "issue": 1, "result": "landed", "x": {"log": []},
               "steps": [ln("relnotes", "10:00:03", sec=3, **price)]} for k, price in (("c1", {"usd": 2}), ("c2", {}))]
        cs.append({"card": "whole-2", "issue": 2, "result": "kept", "x": {"log": []},
                   "steps": [ln("whole", "08:00:03", ran=3, sec=3, usd=5)]})
        # Failed reviews must not count the gap since the last card line. A failed checkout ran no model.
        cs.extend({"card": f"whole-{n}", "issue": n, "result": "failed", "x": {"log": []},
                   "steps": [ln("whole", t, sec=172740, **fields)]}
                  for n, t, fields in [(3, "06:00:03", {}), (4, "04:00:03", {"ran": False, "usd": 0})])
        py = timerates.rates(cs, {}, [], [], 60, [], NOW, NOW - 604800, NOW - 1209600, {}, {}, None)
        prog = source("jq/metrics.jq") + "\n.n as $n | rates(.cs; {}; []; []; 60; []; $n; $n - 604800; $n - 1209600; {}; {}; null)"
        for rates in (py, json.loads(jq(prog, {"n": NOW, "cs": cs}))):
            for window in ("h24", "d7"):
                r = rates[window]
                self.assertEqual((r["byStep"]["judge"]["usd"], r["usd"], r["leftOut"], r["runningHours"]),
                                 (7, 7, 2, 3), window)

    def test_track_is_jq_track(self):
        # A card's track (the six steps, the 17 of its detail, its label and records) as jq/track.jq gives it: a
        # step read into the wrong place, phase or state shows the Board a step the card did not take.
        prog = source("jq/track.jq") + " map(track($of; $perr))"
        for perr in (None, "main's push failed"):
            want = jq(prog, CARDS, "--argjson", "of", "2", "--argjson", "perr", json.dumps(perr))
            self.assertEqual(enc([track.track(c, 2, perr) for c in CARDS]), want, f"perr={perr!r}")

    def test_issue_kept_open(self):
        # Bug it catches (issue 2706): the issue line of a card that landed with Done-when items not met (open, its
        # issue left open with a comment) was labelled "issue closed" on the card's timeline, by jq and by the port.
        log = [ln("landed", "02:05:00", took=60, open=["D2: item 2"]), ln("pushed", "02:06:00", took=20),
               ln("issue", "02:07:00", took=1, result="ok", open=["D2: item 2"])]
        cards = [{"card": "cK", "issue": 7, "step": "landed", "result": "landed", "title": "t", "x": {"log": log}},
                 {"card": "cL", "issue": 8, "step": "landed", "result": "landed", "title": "t", "x": {"log": log[:2] + [ln("issue", "02:07:00", took=1, result="ok", open=[])]}}]
        want = [["issue kept open"], ["issue closed"]]
        names = [[r["name"] for r in track.track(c, 2, None)["records"] if r["name"].startswith("issue")] for c in cards]
        self.assertEqual(names, want, "the port's labels of an issue line with open items, and of one with none")
        got = json.loads(jq(source("jq/track.jq") + ' map(track(2; null) | [.records[] | .name | select(startswith("issue"))])', cards))
        self.assertEqual(got, want, "jq's labels of an issue line with open items, and of one with none")

    def test_review_the_judge_declined_keeps_its_output(self):
        # Bug it catches: a review the judge turned to GO by declining every finding lost its tail (output null), so
        # the Board's Review step drew neither the declined findings nor their raw text; a plain GO still has none.
        tail = "DECLINED: [P2] a.sh:3 x is wrong. (judge: not caused by the change)"
        cards = [{"card": c, "issue": 7, "step": "landed", "result": "landed", "title": "t", "x": {"log": [
                      ln("build", "02:00:00", took=60), ln("review", "02:05:00", took=60, result="GO", tail=t), ln("landed", "02:06:00", took=5)]}}
                 for c, t in (("cD", tail), ("cG", "No findings."))]
        want = [[tail], [None]]
        outs = [[r.get("output") for r in track.track(c, 2, None)["records"] if r["name"].startswith("review")] for c in cards]
        self.assertEqual(outs, want, "the port's output of a review the judge declined all of, and of a plain GO")
        got = json.loads(jq(source("jq/track.jq") + ' map(track(2; null) | [.records[] | select(.name | startswith("review")) | .output])', cards))
        self.assertEqual(got, want, "jq's output of a review the judge declined all of, and of a plain GO")
        # The card's log, which the track reads, keeps that tail too: rows.jq and its port (rowsview.logline).
        review = {"card": "cD", "issue": 7, "step": "review", "time": "2026-11-10T02:05:00Z", "result": "GO", "tail": tail}
        self.assertEqual(rowsview.logline(review, 0, None, {}).get("tail"), tail, "the port's log entry of the review")
        rows = json.loads(jq(source("jq/rows.jq"), review, *self.rows_args))
        self.assertEqual([x.get("tail") for x in rows[0]["x"]["log"]], [tail], "rows.jq's log entry of the review")

    def test_retry_clock_does_not_count_first_run_twice(self):
        start = ln("start", "01:00:00", of="test")
        live = {"step": "test", "before": 600, "at": "2026-11-10T01:10:00Z"}
        card = {"card": "c-test", "issue": 7, "result": "", "step": "tests", "stepAt": start["time"],
                "live": live, "x": {"at": "tests", "log": [start]}}
        got = track.track(card, 3, None)
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " track(3; null)", card))
        step = got["steps"][3]
        self.assertEqual((step["n"], step["sec"], got["since"]), (2, 600, live["at"]))

    def test_steps_after_a_passed_review(self):
        """Bug caught (#2958): after a GO review the fit check and the lint after it have no step the track knows, so
        the card was drawn on Build, running, "writing the brief", as if it went back to its build. Each card: Build
        done; fit, lint and waits must not jump to Land before Test (#4139). A lint line after a GO review with no
        start line (an older card) is between steps, no step running; a card before its build keeps the set-up's
        name. jq's track gives the same."""
        head = [ln("picked", "01:00:00"), ln("worktree", "01:01:00"), ln("brief", "01:02:00"), ln("start", "01:02:01", of="build"),
                ln("build", "01:10:00", took=400), ln("start", "01:10:01", of="review"), ln("review", "01:20:00", took=300, result="NO-GO"),
                ln("start", "01:20:01", of="fix"), ln("fix", "01:30:00", took=200), ln("start", "01:30:01", of="review"),
                ln("review", "01:40:00", took=100, result="GO")]
        tail = {"fit": [ln("start", "01:40:01", of="fit"), ln("fit", "01:40:04", result="ok", fitKind="clean")],
                "lint": [ln("fit", "01:40:04", result="ok"), ln("start", "01:40:05", of="lint")],
                "between": [ln("fit", "01:40:04", result="ok"), ln("lint", "01:40:09", result="pass")],
                "turn": [ln("test", "01:45:00", took=200, result="pass"), ln("start", "01:45:01", of="land", waitFor="turn")],
                "cap": [ln("start", "01:40:01", of="test", waitFor="cap")]}
        cards: list[dict] = [{"card": f"c-{k}", "issue": 7, "step": "brief", "result": "", "title": "t", "x": {"at": "brief", "log": head + v}} for k, v in tail.items()]
        cards.append({"card": "c-set", "issue": 7, "step": "brief", "result": "", "title": "t",
                      "x": {"at": "brief", "log": head[:3] + [ln("lint", "01:02:30", result="pass")]}})
        # Bug caught: a wait at the claim (settle(), lib/claim.sh) has a plain start line of its step, the wait only in
        # its live record (waits.on), and was drawn as Land running "landing", not getting ready, with no review chip.
        cards.append({"card": "c-claim", "issue": 7, "step": "brief", "result": "", "title": "t", "x": {"at": "brief", "log": head + [ln("start", "01:40:01", of="land")]},
                      "live": {"step": "land", "at": "2026-11-09T01:40:01Z", "waits": {"on": "c-other-9", "paths": ["a.sh"]}}})
        got = [track.track(c, 3, None) for c in cards]
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(track(3; null))", cards), "jq's track and its port")
        marks = {"done": "+", "now": ">", "skipped": "-", "failed": "!", "todo": "."}
        seen = [[t["label"], t["at"], "".join(marks[s["state"]] for s in t["steps"]), t["steps"][t["at"] or 0].get("ready"), t["lastReview"]] for t in got]
        go = {"round": 2, "verdict": "GO"}
        self.assertEqual(seen, [
            ["checking that the change still fits main", 3, "+++>..", True, go],
            ["lint", 3, "+++>..", True, go],
            ["between steps", None, "+++...", None, go],
            ["waiting for the landing turn", 4, "++++>.", True, go],
            ["waiting for room under the card cap", 3, "+++>..", True, go],
            ["writing the brief", 0, ">.....", None, None],
            ["waiting on a card that changes the same files", 3, "+++>..", True, go]])
        for t in got:
            if t["at"] == 3:
                self.assertEqual(t["steps"][3], {"name": "Test", "state": "now", "sec": None, "ready": True})
                self.assertIsNone(t["tests"])
                self.assertIsNone(t["files"])
        # A completed Test or the skip rule must keep even a new fit or lint on Land.
        later = []
        for k in ("fit", "lint", "cap"):
            for skip in (False, True):
                tests = [] if skip else [ln("test", "01:40:01", result="pass")]
                later.append({"result": "", "testSkip": skip, "x": {"log": head + tests + tail[k]}})
        tracks = [track.track(c, 3, None, testskip=c["testSkip"]) for c in later]
        self.assertEqual(enc(tracks), jq(source("jq/track.jq") + " map(track(3; null))", later))
        for t in tracks:
            self.assertEqual((t["at"], t["steps"][4].get("ready")), (4, True))
        self.assertFalse(any("writing the brief" in json.dumps(t) for t in got[:5]), "a card past its build named as writing the brief")
        self.assertEqual([t["detailAt"] for t in got], [13, 13, None, 13, 13, 4, 13], "the 17 steps' step in work")

    def test_lint_and_the_wait_for_its_fix(self):
        """Bug caught (#2990): a card whose last line was a lint line with findings, its fix not begun, read "between
        steps" (no start line) or "lint" (after its start line), so the owner took it for a stuck card. Each card: a
        start line of the lint after a fit or after a fix round is "lint"; a lint line with findings is "Lint: fix
        starts", with or without a start line before it, on the step the card had reached; a lint that passed with no
        start line is still "between steps"; a decision and a blocked card keep their own words. jq's track gives the same."""
        head = [ln("picked", "01:00:00"), ln("worktree", "01:01:00"), ln("brief", "01:02:00"), ln("start", "01:02:01", of="build"),
                ln("build", "01:10:00", took=400), ln("start", "01:10:01", of="review"), ln("review", "01:20:00", took=300, result="NO-GO"),
                ln("start", "01:20:01", of="fix"), ln("fix", "01:30:00", took=200), ln("start", "01:30:01", of="review"),
                ln("review", "01:40:00", took=100, result="GO")]
        fit, found = ln("fit", "01:40:04", result="ok"), ln("lint", "01:40:09", result="findings", gate="land")
        logs = {"fit-lint": head + [fit, ln("start", "01:40:05", of="lint")], "fix-lint": head[:9] + [ln("start", "01:30:01", of="lint")],
                "fit-found": head + [fit, found], "fix-found": head[:9] + [found], "build-found": head[:5] + [found],
                "start-found": head + [ln("start", "01:40:05", of="lint"), found], "pass": head + [fit, ln("lint", "01:40:09", result="pass")],
                "decision": head + [fit, found, ln("decision", "01:40:20")]}
        cards = [{"card": f"c-{k}", "issue": 7, "step": "brief", "result": "", "title": "t", "x": {"at": "brief", "log": v}} for k, v in logs.items()]
        cards.append({"card": "c-blocked", "issue": 7, "step": "blocked", "result": "blocked", "title": "t", "x": {"at": "brief", "log": head + [fit, found]}})
        got = [track.track(c, 3, None) for c in cards]
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(track(3; null))", cards), "jq's track and its port")
        marks = {"done": "+", "now": ">", "skipped": "-", "failed": "!", "todo": "."}
        seen = {c["card"]: [t["label"], t["at"], "".join(marks[s["state"]] for s in t["steps"])] for c, t in zip(cards, got)}
        self.assertEqual(seen, {
            "c-fit-lint": ["lint", 3, "+++>.."], "c-fix-lint": ["lint", 4, "+++.>."],
            "c-fit-found": ["Lint: fix starts", 1, "+>+..."], "c-fix-found": ["Lint: fix starts", 2, "++>..."],
            "c-build-found": ["Lint: fix starts", 0, ">....."], "c-start-found": ["Lint: fix starts", 3, "+++>.."],
            "c-pass": ["between steps", None, "+++..."], "c-decision": ["waiting for your decision", 1, "+-+..."],
            "c-blocked": ["", None, "+++..."]})
        # Bug caught: the wait for the lint fix counted a Review or Fix round that had not started (Review 3 after the
        # GO review 2, Fix 2 after fix 1), and dropped the last review (the Board's "Review 2 passed" chip).
        rounds = {f"c-{k}": [t["steps"][1]["n"], t["steps"][2]["n"], t["lastReview"]] for k, t in zip(logs, got) if k.endswith("-found")}
        self.assertEqual(rounds, {"c-fit-found": [2, 1, {"round": 2, "verdict": "GO"}], "c-fix-found": [1, 1, {"round": 1, "verdict": "NO-GO"}],
                                  "c-build-found": [0, 0, None], "c-start-found": [2, 1, {"round": 2, "verdict": "GO"}]})

    def test_lint_before_the_first_review(self):
        """Bug caught: the review gate's lint before the card's first review (its start line marked before "review",
        lintgate(), lib/lint.sh) was drawn as Land running with Review skipped, and the 17 steps' landing. Each card:
        that lint, right after the build, after its own lint line and after the lint fix at Build, is "lint" on Build,
        the Review still to come, and the 17 steps' step stays the one in work (the build, or the lint fix's). jq's track
        gives the same."""
        head = [ln("picked", "01:00:00"), ln("worktree", "01:01:00"), ln("brief", "01:02:00"), ln("start", "01:02:01", of="build"),
                ln("build", "01:10:00", took=400)]
        pre = ln("start", "01:10:01", of="lint", before="review")
        fixed = [ln("lint", "01:10:05", result="findings", gate="review"), ln("start", "01:10:06", of="fix"), ln("fix", "01:20:00", took=300)]
        logs = {"built": head + [pre], "linted": head + [pre, ln("lint", "01:10:09", result="pass", gate="review")],
                "fixed": head + fixed + [ln("start", "01:20:01", of="lint", before="review")]}
        cards = [{"card": f"c-{k}", "issue": 7, "step": "brief", "result": "", "title": "t", "x": {"at": "brief", "log": v}} for k, v in logs.items()]
        got = [track.track(c, 3, None) for c in cards]
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(track(3; null))", cards), "jq's track and its port")
        marks = {"done": "+", "now": ">", "skipped": "-", "failed": "!", "todo": "."}
        seen = {c["card"]: [t["label"], t["at"], "".join(marks[s["state"]] for s in t["steps"]), t["detailAt"]] for c, t in zip(cards, got)}
        self.assertEqual(seen, {"c-built": ["lint", 0, ">.....", 5], "c-linted": ["lint", 0, ">.....", 5], "c-fixed": ["lint", 0, ">.....", 7]})

    def test_first_lint_fix_cannot_follow_review_zero(self):
        log = [ln("picked", "01:00:00"), ln("build", "01:10:00"), ln("start", "01:10:01", of="lint", before="review"),
               ln("lint", "01:10:02", result="findings", gate="review"), ln("start", "01:10:03", of="fix")]
        card = {"card": "c-fix", "issue": 7, "step": "fix", "result": "", "x": {"at": "fix", "log": log}}
        got = track.track(card, 3, None)
        self.assertEqual((got["label"], got["steps"][1]["n"]), ("fix", 0))
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " track(3; null)", card))

    def test_lint_after_pretest_fix_does_not_count_extra_fix_round(self):
        """Self-heals entry h041438dfc35b. Bug caught: after a fix for a failed pre-review test, lintgate() writes a
        lint start marked before: review and then records findings; the track stays on Fix (six == 2) with kind lint,
        so nx stayed 2 and stepmore() counted Fix 2 before any second Fix round began (both track.py and track.jq)."""
        head = [ln("picked", "01:00:00"), ln("worktree", "01:01:00"), ln("brief", "01:02:00"), ln("start", "01:02:01", of="build"),
                ln("build", "01:10:00", took=400), ln("start", "01:10:01", of="test", before="review"),
                ln("test", "01:12:00", took=100, result="fail", before="review"),
                ln("start", "01:12:01", of="fix"), ln("fix", "01:20:00", took=300)]
        pre = ln("start", "01:20:01", of="lint", before="review")
        logs = {"running": head + [pre], "found": head + [pre, ln("lint", "01:20:05", result="findings", gate="review")]}
        cards = [{"card": f"c-{k}", "issue": 7, "step": "fix", "result": "", "title": "t", "x": {"at": "fix", "log": v}} for k, v in logs.items()]
        got = [track.track(c, 3, None) for c in cards]
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(track(3; null))", cards), "jq's track and its port")
        seen = {c["card"]: [t["label"], t["at"], t["steps"][2]["n"]] for c, t in zip(cards, got)}
        self.assertEqual(seen, {"c-running": ["lint", 2, 1], "c-found": ["Lint: fix starts", 2, 1]})

    def test_back_to_build_after_a_go(self):
        """Bug caught (#2958): a card whose change no longer fit main after a GO review rebuilds (or ports) it, and the
        track drew that on Land with "rebuilding after a conflict" and no word on why, and its timeline had no row for
        the return; then each conflict got the same fixed reason, with no word on what conflicted. Each card: a rebuild in
        work (a wait for room under the cap first, then the session's start line) is Build, running, back, with the reason
        its start line of the rebase names (the files and the issue that moved main), and one "back to Build" row with that
        reason as its chip; once the rebuild ended and its review runs, Build is no longer back and the row stays. jq's
        track gives the same."""
        why = "Conflict in a.txt and b.txt with #12"
        head = [ln("picked", "01:00:00"), ln("worktree", "01:01:00"), ln("brief", "01:02:00"), ln("start", "01:02:01", of="build"),
                ln("build", "01:10:00", took=400), ln("start", "01:10:01", of="review"), ln("review", "01:20:00", took=300, result="NO-GO"),
                ln("start", "01:20:01", of="fix"), ln("fix", "01:30:00", took=200), ln("start", "01:30:01", of="review"),
                ln("review", "01:40:00", took=100, result="GO"), ln("start", "01:40:01", of="test"), ln("test", "01:45:00", took=200, result="pass"),
                ln("start", "01:45:01", of="land"), ln("start", "01:46:00", of="rebase", waitFor="cap", took=59, reason=why),
                ln("start", "01:47:00", of="rebase", reason=why)]
        later = [ln("rebase", "01:55:00", took=480), ln("start", "01:55:01", of="review")]
        cards = [{"card": f"c-{k}", "issue": 7, "step": "brief", "result": "", "title": "t", "x": {"at": "brief", "log": v}}
                 for k, v in (("back", head), ("after", head + later))]
        got = [track.track(c, 3, None) for c in cards]
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(track(3; null))", cards), "jq's track and its port")
        marks = {"done": "+", "now": ">", "skipped": "-", "failed": "!", "todo": "."}
        seen = [[t["label"], t["at"], "".join(marks[s["state"]] for s in t["steps"]), t["steps"][0].get("back"), t["back"]] for t in got]
        self.assertEqual(seen, [
            ["rebuilding after a conflict", 0, ">+++..", True, {"reason": why}],
            ["review 3 after the rebuild", 1, "+>++..", None, None]])
        for t in got:
            rows = [r for r in t["records"] if r["name"] == "back to Build"]
            self.assertEqual(rows, [{"name": "back to Build", "state": "done", "sec": None, "at": "2026-11-10T01:46:00Z",
                                     "chip": [why, "warn"]}], "one row a rebuild, at its first start line")

    def test_held_test_before_the_first_review_skips_no_review(self):
        """Bug caught: a run before the first review that the machine held (cardfailed(): its `test held` line, marked
        before "review", then an unmarked start line of the test step while the card waits) left the track's phase at
        main, so the reviews and fixes still to come (detail slots 6 to 10, the six steps' Review and Fix) were drawn as
        skipped. jq's track gives the same."""
        log = [ln("picked", "01:00:00"), ln("worktree", "01:01:00"), ln("brief", "01:02:00"), ln("start", "01:02:01", of="build"),
               ln("build", "01:10:00", took=400), ln("start", "01:10:01", of="test", before="review"),
               ln("test", "01:20:00", took=600, result="held", before="review"), ln("start", "01:20:01", of="test")]
        cards = [{"card": "c-held", "issue": 7, "step": "start", "result": "", "title": "t", "x": {"log": log}}]
        got = [track.track(c, 3, None) for c in cards]
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(track(3; null))", cards), "jq's track and its port")
        self.assertEqual([s["state"] for s in got[0]["detail"][6:11] if s["state"] == "skipped"], [], "a review slot drawn as skipped")
        self.assertNotIn("skipped", [s["state"] for s in got[0]["steps"][1:3]], "the six steps' Review or Fix drawn as skipped")

    def test_model_steps_carry_model_effort_usd_and_cli(self):
        """Bug caught (#3053): the track's records (the Card Inspector's step rows) held no model, effort, dollars or CLI.
        Each record of a line with a priced model step has model (the priced one), effort, usd (timeline()'s) and cli
        from the line's own field alone: an OpenCode build whose tokens are under claude is opencode, not claude, and a
        review line from before the engine wrote cli is null, never guessed from its gpt model or Codex tokens. A blocked
        line takes its spent session's step; the running fix takes model, effort, usd and cli (its seatCli) from its live
        record, so a running record with no cli is caught. Two keep-warm pings written in one second (warmstop()) each
        get their own dollars, not the first's twice. The test and lint records have none of the four. jq's track gives
        the same."""
        four = ("model", "effort", "usd", "cli")
        log = [ln("picked", "01:00:00"), ln("start", "01:02:01", of="build"), ln("build", "01:20:00", took=900, cli="opencode"),
               ln("test", "01:25:00", took=60, result="pass", before="review"), ln("start", "01:25:01", of="review"),
               ln("judge", "01:29:50", of="review", sec=19, judgedAt="2026-11-10T01:29:40Z", cli="claude"),
               ln("review", "01:30:00", took=280, result="NO-GO"), ln("lint", "01:31:00", result="findings", gate="review"),
               ln("warm", "01:31:30", sec=2, pingedAt="2026-11-10T01:31:10Z", cli="claude"),
               ln("warm", "01:31:30", sec=2, pingedAt="2026-11-10T01:31:20Z", cli="claude"),
               ln("blocked", "01:32:00", failed="fix", cli="codex", reason="fix: session failed"), ln("start", "01:40:01", of="fix")]
        warm = [{"step": "warm", "time": "2026-11-10T01:31:30Z", "model": "claude-haiku-5-5", "usd": u, "tokens": {"claude": 5, "codex": 0}}
                for u in (0.01, 0.03)]
        steps = [{"step": "build", "time": "2026-11-10T01:20:00Z", "model": "opencode:prov/m", "effort": None, "usd": 0.4,
                  "tokens": {"claude": 1000, "codex": 0}},
                 {"step": "test", "time": "2026-11-10T01:25:00Z", "tokens": {"claude": 0, "codex": 0}, "usd": None},
                 {"step": "judge", "time": "2026-11-10T01:29:50Z", "model": "opus", "pricedAs": "claude-opus-5-5", "effort": "medium",
                  "usd": 0.12, "tokens": {"claude": 40, "codex": 0}},
                 {"step": "review", "time": "2026-11-10T01:30:00Z", "model": "gpt-5.5", "effort": "high", "usd": 0.65,
                  "tokens": {"claude": 0, "codex": 900}}, *warm,
                 {"step": "fix", "time": "2026-11-10T01:32:00Z", "model": "gpt-5.5", "effort": "high", "usd": 0.2, "tokens": {"codex": 9}}]
        card = {"card": "c-m", "issue": 7, "step": "start", "result": "", "title": "t", "steps": steps,
                "live": {"step": "fix", "at": "2026-11-10T01:40:01Z", "model": "claude-opus-5-5", "effort": "medium", "usd": 0.94,
                         "seatCli": "claude"},
                "x": {"at": "fix", "log": log}}
        t = track.track(card, 3, None)
        self.assertEqual(enc([t]), jq(source("jq/track.jq") + " map(track(3; null))", [card]), "jq's track and its port")
        recs = t["records"]
        self.assertEqual([[r.get(k) for k in four] for r in recs if r.get("model") == "claude-haiku-5-5"],
                         [["claude-haiku-5-5", None, 0.01, "claude"], ["claude-haiku-5-5", None, 0.03, "claude"]], recs)
        got = {r["name"] if r["state"] != "now" else "running": [r.get(k) for k in four] for r in recs
               if any(k in r for k in four) and r.get("model") != "claude-haiku-5-5"}
        self.assertEqual(got, {"building": ["opencode:prov/m", None, 0.4, "opencode"],
                               "judge": ["claude-opus-5-5", "medium", 0.12, "claude"],
                               "review 1 (NO-GO)": ["gpt-5.5", "high", 0.65, None],
                               "stopped": ["gpt-5.5", "high", 0.2, "codex"],
                               "running": ["claude-opus-5-5", "medium", 0.94, "claude"]}, recs)
        self.assertEqual(len([r for r in recs if r["name"] in ("tests passed", "lint") and not any(k in r for k in four)]), 2, recs)

    def test_conflictwhy_is_jq_conflictwhy(self):
        """Bug caught (#2958): the reason of a return to Build was one fixed text, the same for every conflict, in place of
        the reason its start line gives; or odd data on that line (no reason, as on an older card; an empty one; one that
        is no string; no line at all) broke the track. jq's conflictwhy gives the same."""
        lines = [{}, None, {"reason": ""}, {"reason": None}, {"reason": 3}, {"reason": "Conflict in a.txt"},
                 {"reason": "Conflict in a, b, c and 2 more with #12"}]
        got = [track.conflictwhy(x) for x in lines]
        self.assertEqual(got, ["The change conflicts with main"] * 5 + ["Conflict in a.txt", "Conflict in a, b, c and 2 more with #12"])
        self.assertEqual(enc(got), jq(source("jq/track.jq") + " map(conflictwhy)", lines), "jq's conflictwhy and its port")

    def test_byorigin_of_cards_picked_before_origin(self):
        # Bug it catches (self-heals list h953c3d1e2abd): a card whose picked line names no origin (picked before lines
        # named it) counted, and its spend went, under other in both Metrics windows (byOrigin of rates()), even when its
        # picked line names mainRed (m1, a main-red fix) or a noIssue "Split part of #<n>" (s1, a split slice). A line
        # that names its origin keeps it (g1); one that says neither is other (o1). The rows are the real row builder's
        # of the record lines (rowsio.rows()), each build step given its price, as the snapshot's pricing does.
        c = rowsio.consts(types.SimpleNamespace(maxreviews=3, nodeps="nd", shut="s", ownshut="o", engshut="e"), "yes", "lintyes")

        def line(card, step, t, **x):
            return json.dumps({"card": card, "issue": 0, "step": step, "time": f"2026-11-10T{t}:00Z", "result": "ok", "sha": "", "reason": "", **x})
        pk = {"m1": {"mainRed": "abcdef0123456789"}, "s1": {"noIssue": "Split part of #9"},
              "g1": {"noIssue": "Split part of #3", "origin": "github-issue"}, "o1": {"noIssue": "Suite plan"}}
        cs = rowsio.rows([y for k, x in pk.items() for y in (line(k, "picked", "10:00", **x), line(k, "build", "10:30", took=1800))]
                         + [line("s1", "landed", "10:40", sha="a1")], c)
        usd = {"m1": 2, "s1": 3, "g1": 5, "o1": 7}
        for r in cs:
            for s in r["steps"]:
                s["usd"] = usd[r["card"]]
        want = {"github-issue": [1, 0, 5], "split-slice": [1, 1, 3], "main-red": [1, 0, 2], "other": [1, 0, 7]}
        args = (snapfix.NOW, snapfix.NOW - 604800, snapfix.NOW - 1209600)
        py = timerates.rates(cs, {}, [], [], 60, [], *args, {}, {}, None)
        prog = source("jq/metrics.jq") + "\n.n as $n | rates(.cs; {}; []; []; 60; []; $n; $n - 604800; $n - 1209600; {}; {}; null)" \
            " | {h24: .h24.byOrigin, d7: .d7.byOrigin}"
        for w in ("h24", "d7"):
            got = {o: [v["cards"], v["landed"], v["usd"]] for o, v in py[w]["byOrigin"].items() if v["cards"]}
            self.assertEqual(got, want, f"{w}: each card's origin, with its count and spend")
        self.assertEqual(enc({w: py[w]["byOrigin"] for w in ("h24", "d7")}), jq(prog, {"n": snapfix.NOW, "cs": cs}), "jq's byOrigin and its port")

    def test_reviews_is_jq_reviews(self):
        # The review rounds of a card's log, as the cost rows and the landed rows read them.
        want = jq(source("jq/track.jq") + " map(reviews)", CARDS)
        self.assertEqual(enc([track.reviews(c) for c in CARDS]), want)

    def test_reviews_take_a_loopend_lines_stop(self):
        """Bug caught (review of #2903, F1): review 1's line is written with no stop before its warm-only fix round
        waits; the session went cold there, so cardfix() ended the loop as new-p2 with a loopend line after it, and the
        track's review 1 (the Board's reviews belt) had loopEnd null. cW: a review with no stop whose fix ran, then one
        that ended the loop as go, keeps loopEnd null on review 1; cE: a review line's own loopEnd wins."""
        end, go = {"stop": "new-p2", "own": 1, "rounds": 0}, {"stop": "go", "own": 2, "rounds": 1}
        cards = [{"card": "cC", "x": {"log": [ln("review", "01:00:00", result="NO-GO"), ln("loopend", "01:00:01", result="ok", loopEnd=end),
                                              ln("filed", "01:10:00", loopEnd=end)]}},
                 {"card": "cW", "x": {"log": [ln("review", "01:00:00", result="NO-GO"), ln("start", "01:00:01", of="fix"), ln("fix", "01:05:00"),
                                              ln("review", "01:10:00", result="GO", loopEnd=go)]}},
                 {"card": "cE", "x": {"log": [ln("review", "01:00:00", result="GO", loopEnd=go), ln("loopend", "01:00:01", loopEnd=end)]}}]
        got = [[r["loopEnd"] for r in track.reviews(c)] for c in cards]
        self.assertEqual(got, [[end], [None, go], [go]], "the port's loopEnd of each review round")
        self.assertEqual(enc([track.reviews(c) for c in cards]), jq(source("jq/track.jq") + " map(reviews)", cards))

    def test_a_fix_start_the_loop_ended_after_is_no_fix(self):
        """Bug caught: cardfix() writes a start line of the fix before its warm-only session waits; when that session
        went cold, a loopend line ended the loop and no fix ran, but review 1 said fixed: true. cC: that cold round;
        cR: a fix still running (its start, no loopend) and cF: a fix that ran stay fixed."""
        end = {"stop": "new-p2", "own": 1, "rounds": 0}
        cards = [{"card": "cC", "x": {"log": [ln("review", "01:00:00", result="NO-GO"), ln("start", "01:00:01", of="fix"),
                                              ln("loopend", "01:00:02", result="ok", loopEnd=end)]}},
                 {"card": "cR", "x": {"log": [ln("review", "01:00:00", result="NO-GO"), ln("start", "01:00:01", of="fix")]}},
                 {"card": "cF", "x": {"log": [ln("review", "01:00:00", result="NO-GO"), ln("start", "01:00:01", of="fix"), ln("fix", "01:05:00")]}}]
        self.assertEqual([[r["fixed"] for r in track.reviews(c)] for c in cards], [[False], [True], [True]], "the port's fixed of each review round")
        self.assertEqual(enc([track.reviews(c) for c in cards]), jq(source("jq/track.jq") + " map(reviews)", cards))




# What the bash snapshot's jq (METRICS and CARDRUNS, run by pylib/cardruns.py) gave of RUNS and SAMPLES: the sha256
# and size of the cards' line (5055 bytes, too long to keep here), and the waits.
RUNSSHA, RUNSSIZE = "842946031b17894c895beff9b120bf5250cf3743168cd93f744fda3a2d9814c0", 5055
WAITS = '[{"from":1794276000,"to":1794279600},{"from":1794292200,"to":1794294000},{"from":1794299400,"to":1794301200}]'


class Runs(unittest.TestCase):
    def test_cardruns_is_the_bash_cardruns(self):
        # Bug caught: each card with its metrics and its runs' sums, and every wait, otherwise than the bash
        # snapshot's jq (METRICS and CARDRUNS) gave them: the snapshot's cost, metrics and rates rows are all made of
        # these.
        out, waits = metrics.cardruns(RUNS, NOW, SAMPLES, 60, "needs yes:")
        b = enc(out).encode("utf-8")
        self.assertEqual((hashlib.sha256(b).hexdigest(), len(b)), (RUNSSHA, RUNSSIZE), f"the cards are not the bash snapshot's: {enc(out)[:2000]}")
        self.assertEqual(enc(waits), WAITS)


class Values(unittest.TestCase):
    def test_order_and_numbers_are_jq(self):
        # sort_by, group_by, unique_by and round in jq's order of types and its rounding, tostring as jq writes a
        # number: a list in another order moves the Board's rows, a number written otherwise changes a key.
        xs = [3, None, "b", True, [1], {"a": 1}, 2.5, -2.5, False, "a", 10**15, 0.1 + 0.2, [0], {"a": 0}, -0.5, 1.25]
        want = jq("[sort, (group_by(type) | map(length)), unique_by(type), map(numbers | round), map(tostring)]", xs)
        got = [jqv.sort_by(xs), [len(g) for g in jqv.group_by(xs, lambda v: jqv.jtype(v))], jqv.unique_by(xs, lambda v: jqv.jtype(v)),
               [jqv.jround(v) for v in xs if jqv.isnum(v)], [jqv.tostring(v) for v in xs]]
        self.assertEqual(enc(got), want)

    def test_regex_is_jq(self):
        # test, capture and sub as jq 1.8 reads a regular expression: ^ at the text's start only (a port that read it
        # at each line took a later line of an issue's body for its first), $ and \Z also before a last newline, \z
        # the end, (?m) at each line, and the flags x, i, s (single line) and p (. takes a newline too).
        pats = [("^from: Bo$", ""), ("(?m)^from: (?<l>[A-Za-z]+)$", ""), ("^FROM", "i"), ("Bo\\Z", ""), ("Bo\\z", ""),
                ("Bo$", ""), ("opened.from", "s"), ("opened.from", "p"), ("ann - b", "x"), ("(?s)opened.from", "")]
        for s in ("From: ann-b, who opened\nfrom: Bo\n", "from: Bo"):
            want = jq("[" + ", ".join(f"test({json.dumps(p)}; {json.dumps(fl)})" for p, fl in pats)
                      + ', (capture("(?m)^from: (?<l>[A-Za-z]+)$") // {} | .l), sub("\\\\s+"; "_")]', s)
            got = [jqv.test(s, p, fl) for p, fl in pats] + [(jqv.capture(s, r"(?m)^from: (?<l>[A-Za-z]+)$") or {}).get("l"),
                                                             jqv.sub(s, r"\s+", "_")]
            self.assertEqual(enc(got), want, s)


def diff(path, *hunks, head=()):
    return "\n".join([f"diff --git a/{path} b/{path}", *head, *[y for h in hunks for y in h]]) + "\n"


# The branch added line 2 of a.txt and took out line 5 ("gone") of b.txt, and renamed c.txt to d.txt.
BRANCH = diff("a.txt", ["@@ -1,0 +2 @@", "+new"]) + diff("b.txt", ["@@ -5 +4,0 @@", "-gone"]) + \
    "diff --git a/c.txt b/d.txt\nsimilarity index 90%\nrename from c.txt\nrename to d.txt\n" + diff("e.bin", head=["Binary files a/e.bin and b/e.bin differ"])


class OnMain(unittest.TestCase):
    def test_held(self):
        # Whether main still holds a branch's change (branchon(), lib/snapshot.sh): a card is said to be on main, and
        # Needs you offers to shut it, only while no change of main's undid it.
        cases = {
            "main changed another file": (diff("z.txt", ["@@ -1 +1 @@", "-a", "+b"]), True),
            "main took out the line the branch added": (diff("a.txt", ["@@ -2 +1,0 @@", "-new"]), False),
            "main put back the line the branch took out": (diff("b.txt", ["@@ -4,0 +5 @@", "+gone"]), False),
            "main added the same line elsewhere": (diff("b.txt", ["@@ -9,0 +10 @@", "+gone"]), True),
            "main deleted the renamed file": (diff("d.txt", head=["deleted file mode 100644"]), False),
            "main changed the mode of the file the branch renamed away": (diff("c.txt", head=["old mode 100644", "new mode 100755"]), False),
            "main changed the mode of the renamed file, whose mode the branch kept": (
                diff("d.txt", head=["old mode 100644", "new mode 100755"]), True),
            "main changed the branch's binary file": (diff("e.bin", head=["Binary files a/e.bin and b/e.bin differ"]), False),
            "main is empty": ("", True),
        }
        for name, (mn, want) in cases.items():
            self.assertEqual(onmain.held(BRANCH, mn), want, name)


if __name__ == "__main__":
    unittest.main()
