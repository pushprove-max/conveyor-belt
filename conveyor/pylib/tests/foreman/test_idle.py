# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/idle.py, the idle rule of the Foreman (issue 2682; its one copy since lib/reidle.sh was removed,
issue 2685): its verdict on an idle snapshot, a busy one, one with each problem of the watcher's PROBLEMS
(watch_jq.py), and one with each thing the rule reads as not idle, each verdict the one jq gave by the rule's `def
idle` (`jq -e`). Bug it catches: a port that reads jq's rule by Python's truth (1 == True, [] as false), stops on no
value where jq does not, or reads a value other than the last. Run by conveyor/unit/unit.sh when idle.py or the
watcher's PROBLEMS changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone, as the Test step runs it
(.conveyor/test-file.sh, with the checkout's conveyor/ on PYTHONPATH): PYTHONPATH=conveyor python3
conveyor/pylib/tests/foreman/test_idle.py."""
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/snapshot/snapbelt.py
# unit: conveyor/pylib/snapshot/rellimit.py
import calendar
import contextlib
import importlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone with `python3 <file>` the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
idle = importlib.import_module("pylib.foreman.idle")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
watch_record = importlib.import_module("pylib.foreman.watch_record")
KINDS = f"{CODE}/../.claude/scripts/dashboard_needs.json"
IDLE = '{"belt": [], "queue": {"next": []}, "recordsNewer": false, "controlNewer": false}'
# (name, snapshot text): each way the rule reads a snapshot, idle or not.
SNAPS = (
    ("idle", IDLE),
    ("idle, from an engine with no recordsNewer or controlNewer", '{"belt": [], "queue": {"next": []}}'),
    ("idle, recordsNewer 1 (only true is a change)", '{"belt": [], "queue": {"next": []}, "recordsNewer": 1}'),
    ("busy: a card on the belt", '{"belt": [{"card": "c1"}], "queue": {"next": []}}'),
    ("busy: an issue to pick", '{"belt": [], "queue": {"next": [12]}}'),
    ("no belt", '{"queue": {"next": []}}'),
    ("no queue", '{"belt": []}'),
    ("queue with no next", '{"belt": [], "queue": {}}'),
    ("next false", '{"belt": [], "queue": {"next": false}}'),
    ("queue a string (jq stops on .next)", '{"belt": [], "queue": "x"}'),
    ("queue a string behind a busy belt (jq never reads it)", '{"belt": [1], "queue": "x"}'),
    ("card records changed since", '{"belt": [], "queue": {"next": []}, "recordsNewer": true}'),
    ("control record changed since", '{"belt": [], "queue": {"next": []}, "controlNewer": true}'),
    ("an array", "[]"),
    ("null", "null"),
    ("a string", '"idle"'),
    ("empty", ""),
    ("no JSON", "snapshot: no lock"),
    ("cut JSON", IDLE[:-1]),
    ("a busy value, then an idle one (the last tells)", '{"belt": [1]} ' + IDLE),
    ("an idle value, then a busy one", IDLE + '\n{"belt": [1]}'),
    ("an idle value, then one jq stops on", IDLE + '\n{"belt": [], "queue": 3}'),
)
# The snapshots of SNAPS jq's rule reads as idle; it reads each other one as not idle.
IDLE_NAMES = {"idle", "idle, from an engine with no recordsNewer or controlNewer", "idle, recordsNewer 1 (only true is a change)",
              "a busy value, then an idle one (the last tells)"}
T = "2026-12-03T08:00:00Z"
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))  # two hours after T: past each wait, restart and push time
# The fields of each health record (conveyor/lib/views.sh health()) that PROBLEMS needs: with no unpushed, its relfix
# rows give nothing.
H = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [], "time": "2026-12-03T09:00:00Z",
     "pushFailingSince": None}
CARD = {"card": "c1", "issue": 7, "since": T, "step": "build"}
COVERED = {"card": "cQ", "title": "t", "reason": "Already done", "sha": "abc123"}
REL = {"kind": "release", "version": "1.0.0", "step": "release-prep", "state": "failed", "since": T,
       "fixes": [{"issue": 9, "state": "landed"}]}


def watcher(tc):
    """The watcher's globals for a status or a poll of the record acme in the test case tc, each given back at its end."""
    # Imported here, after CODE is on the path, as the modules above.
    from pylib.foreman import common, watch_conveyor

    t = tempfile.mkdtemp()
    tc.addCleanup(shutil.rmtree, t, True)
    for m, k in ((common, "FD"), (watch_record, "KINDS"), (watch_record, "PROBLEMS"), (watch_record, "SEEN"), (watch_record, "RECS")):
        tc.addCleanup(setattr, m, k, getattr(m, k))
    common.FD, watch_record.SEEN, watch_record.RECS = t, t + "/conveyor-reported.txt", [("acme", t)]
    watch_record.KINDS, watch_record.PROBLEMS = KINDS, watch_jq.problems()
    return watch_conveyor


def snap(health=None, **top):
    """An idle snapshot with a health record that gives no problem, health's fields and the snapshot's own replaced."""
    return json.dumps({**json.loads(IDLE), "health": dict(H, **(health or {})), **top})


# (the row PROBLEMS must give, "<key> TAB <kind>" or its start, the snapshot that gives it): one problem of
# watch_jq.py PROBLEMS each, on the idle snapshot of snap(), which gives the idle row alone (the first case). The
# watcher's own arguments (PARGS, below) await #7 and #8 and owe a check for #7.
CLOSED = snap(open={"issues": [{"issue": 8}]})
PROBLEM = (
    # Old snapshots with cost notices must still yield only the idle row.
    ("idle\tidle", snap(cost={"alerts": [{"card": f"c{i}", "title": "old notice"} for i in range(7)]})),
    ("waiting:c1\t", snap({"waiting": [dict(CARD, reason="r")]})),
    ("before:7\t", snap({"before": [{"issue": 7, "since": T, "title": "t"}]})),
    ("benefit:7\t", snap(open={"held": [{"issue": 7, "reasons": [{"kind": "standing", "rule": "r"}]}]})),
    ("newheld:7\tnew, not released", snap(open={"held": [{"issue": 7, "title": "t", "reasons": [{"kind": "you", "new": True}]}]})),
    ("blocked:c1\t", snap({"blocked": [dict(CARD, reason="r")]})),
    ("stopped:engine:5\t", snap({"engineStopped": {"pid": 5, "since": T}})),
    ("stopped:c1:6\t", snap({"stuck": [dict(CARD, stopped={"pid": 6, "since": T})]})),
    ("stuck:c1:stopped\t", snap({"stuck": [dict(CARD, did="stopped")]})),
    ("stuck:c1\t", snap({"stuck": [CARD]})),
    ("landed:7:a\tlanded", snap(pushedCards=[{"issue": 7, "sha": "abc"}])),
    ("closed:7:a\tclosed without landing", CLOSED),
    ("owed:7:123\t", snap(metrics={"cards": [{"issue": 7, "state": "landed", "card": "c1"}]})),
    ("fuchanged:f1:abcdef1\tcheck owed", snap(queue={"next": [], "cards": [{"card": "f1", "held": True, "fileChanged": {
        "file": "a.sh", "commit": "abcdef1", "date": T}}]})),
    ("landed:7:a\theld landing", snap(belt=[{"issue": 8, "card": "c2"}], pushedCards=[{"issue": 7, "sha": "abc"}])),
    (f"suite:full:{T}\t", snap(suites=[{"kind": "full", "ended": T, "state": "passed", "sha": "abc"}])),
    (f"relfix:1.0.0:{T}\t", snap(suites=[{"kind": "release", "version": "1.0.0", "by": "fixes landed", "ended": None, "since": T}])),
    (f"relfix:1.0.0:{T}:restart\t", snap(suites=[dict(REL, restarted=T)])),
    (f"relfix:1.0.0:{T}:push\t", snap({"unpushed": [{"card": "c3"}]}, suites=[REL], control={"rules": {"push": False}})),
    (f"relfix:1.0.0:{T}:merge\t", snap({"landingPr": {"number": 5}}, suites=[REL], control={"landAs": "pr", "prMerge": "button"})),
    (f"relfix:1.0.0:{T}:merged\t", snap({"landingMerged": {"number": 5, "issues": [9]}}, suites=[REL])),
    (f"relfix:1.0.0:{T}:wait\t", snap(suites=[REL])),
    ("relfixclosed:1.0.0:9\t", snap(suites=[dict(REL, fixes=[{"issue": 9, "state": "closed"}])])),
    ("noloop\t", snap({"loop": False})),
    ("push\t", snap({"pushFailingSince": T, "pushError": {"reason": "r"}})),
    ("push:abc\t", snap({"pushFailingSince": T, "pushError": {"kind": "check", "sha": "abc"}})),
    # The push block's fix card in a step of the belt, with a loop running: its own row and kind, not push blocked.
    ("push:abc:c9:flight\tpush fix in flight", snap({"pushFailingSince": T, "pushError": {
        "kind": "check", "sha": "abc", "fix": {"card": "c9", "state": "build", "needsYou": False}}})),
    # A push the pre-push hook's own time budget ended: once a failure, then once a commit from the third in a row.
    (f"pushtimeout:abc:{T}\tpush timed out", snap({"pushFailingSince": T, "pushError": {"kind": "timeout", "sha": "abc", "time": T, "timeouts": 1}})),
    ("pushbusy:abc\tpush too busy", snap({"pushFailingSince": T, "pushError": {"kind": "timeout", "sha": "abc", "time": T, "timeouts": 3}})),
    (f"pushslow:{T}:5:1\tslow push", snap({"pushing": {"pid": 5, "started": T, "sha": "abc", "stage": "hook", "ahead": 1},
                                          "pushSlow": {"minutes": 20, "turn": 1, "running": [], "failed": []}})),
    ("pushlate:c1:1\tlanded work waits", snap({"pushLate": dict(CARD, sha="abc", minutes=60, turn=1, tries=[])})),
    (f"pushflaky:{T}\t", snap({"pushFlaky": {"time": T, "issues": [7], "files": ["a.test.sh"]}})),
    (f"refused:c1:{T}\t", snap({"refused": [dict(CARD, reason="r")]})),
    (f"machine:{T}\t", snap({"machineHold": {"since": T, "controls": ["x"]}})),
    (f"prmerge:5:{T}\t", snap({"landingPr": {"number": 5, "merge": {"result": "refused", "time": T}}})),
    (f"quarantined:3:{T}\t", snap({"quarantined": [{"line": 3, "time": T, "field": "x"}]})),
    ("gh\t", snap({"gh": False})),
    ("ghreach\t", snap({"ghReached": False})),
    ("control\t", snap({"state": "control record unreadable"})),
    ("blockpause:3 cards blocked\t", snap({"blockPause": "3 cards blocked"})),
    ("cycle:1-2\t", snap({"cycles": [[1, 2]]})),
    ("longwait:c1\twaiting", snap({"longWait": [dict(CARD, step="waiting", waitedMin=31, waitedOn=[{"card": "c2", "issue": 2}])]})),
    ("rounds:c1\tNO-GO", snap(belt=[dict(CARD, reviewRounds={"count": 2, "since": T, "last": ["[P1] a:1 Lost."]})])),
    (f"wait:c1:{T}:12\t", snap({"waitingOnCard": [dict(CARD, waitsOn={"card": "c2"})]})),
    ("tests:7\t", snap(mainTest={"issue": 7, "cases": ["a"]})),
    ("engines:abc\t", snap(needsYou={"engine": {"commit": "abc", "reason": "r"}})),
    # Ignoring a field must not wake the Foreman for a refused engine update.
    ("pack:abc\tunknown pack fields", snap(needsYou={"engine": {"commit": "abc", "packNotice": True, "reason": ".review.future"}})),
    ("testRules\t", snap(needsYou={"testRules": {"matched": 5, "cap": 3}})),
    (f"nightly:{T}\t", snap(needsYou={"nightly": {"title": "t", "reason": "r", "since": T, "time": T}})),
    ("prices:m\t", snap(needsYou={"prices": {"models": ["m"]}})),
    ("unserved:x\t", snap(queue={"next": [], "unserved": [{"kind": "x", "count": 1}]})),
    ("pipeline:7\t", snap(needsYou={"pipeline": [{"issue": 7, "title": "t"}]})),
    ("heldCards:c1\theld card, not released", snap(needsYou={"heldCards": [{"card": "c1", "title": "t"}]})),
    ("covered:cQ\tcovered", snap(needsYou={"heldCards": [], "covered": [COVERED]})),
    ("farDeps:7:o/r#1\t", snap(needsYou={"farDeps": [{"issue": 7, "ref": "o/r#1", "reason": "r"}]})),
    ("shutDeps:7\t", snap(needsYou={"shutDeps": [{"issue": 7, "reason": "r"}]})),
    ("whole:7\t", snap(needsYou={"whole": [{"issue": 7, "title": "The whole-feature review of #7 did not run: r"}]})),
    ("pick:7\t", snap(needsYou={"pick": [{"issue": 7, "title": "t"}]})),
    ("asks:7:c1\t", snap(needsYou={"asks": [{"issue": 7, "card": "c1", "question": "q"}]})),
    (f"remoteci:{'a' * 40}\tremote checks failed", snap(remoteCi={"mode": "on", "sha": "a" * 40, "names": ["ci-gate"], "state": "red", "reason": "failed", "url": "https://github.com/example/app/actions/runs/1", "checks": [], "unpushed": 0})),
)
# One bash for every PROBLEM snapshot, as the watcher's poll reads one: the key and kind of each row of the real
# PROBLEMS (watch_jq.problems(), as the watcher makes it) under the watcher's arguments, its $idle idle.py's verdict
# (given before each snapshot); then PROBLEMS itself, after GS.
HIST = '[{"metrics":{"cards":[]},"pushedCards":[]}]'
RUN = r'''PROBLEMS=$1
[ -n "${PROBLEMS:-}" ] || exit 8
kinds=$2 idletext=$3 hist=$4; shift 4
while [ $# -gt 0 ]; do
  v=$1 key=$2 s=$3 closed=$4; shift 4
  rows=$(jq -r --argjson push 600 --argjson now "$NOW" --argjson poll 60 --argjson await '[[7, "a"], [8, "b"]]' \
    --argjson kept '[]' --argjson owed '[[7, "OWED: check the list beside #7", "123"]]' --argjson hist "$hist" --argjson closed "$closed" \
    --argjson idle "$v" --arg idlekey "$key" --arg idletext "$idletext" \
    --slurpfile kinds "$kinds" "$PROBLEMS" <<<"$s" 2>&1 | cut -f1,2 | tr '\t\n' '\036\037')
  printf '%s\n' "$rows"
done
printf '\035\n%s' "$PROBLEMS"
'''
# The watcher's arguments to PROBLEMS, for watch_record.problems().
ARGS = ("--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
        "--argjson", "await", '[[7, "a"], [8, "b"]]', "--argjson", "kept", "[]",
        "--argjson", "owed", '[[7, "OWED: check the list beside #7", "123"]]', "--argjson", "hist", HIST,
        "--slurpfile", "kinds", KINDS)


class Idle(unittest.TestCase):
    def test_idle_counts_a_covered_card_once_and_does_not_recount_a_held_issue(self):
        needs = {"heldCards": [], "covered": [COVERED]}
        self.assertEqual(idle.idleline(snap(needsYou=needs)), idle.IDLETEXT + "; 1 held card(s) waiting for release")
        both = {"heldCards": [], "covered": [COVERED, {"issue": 5}]}
        held = [{"issue": 5, "reasons": [{"kind": "you"}]}]
        self.assertEqual(idle.idleline(snap(needsYou=both, open={"held": held})),
                         idle.IDLETEXT + "; 2 held card(s) waiting for release")

    def test_idle_counts_only_cards_and_issues_waiting_for_owner_release(self):
        from pylib.foreman import idle_fresh
        issues = [{"issue": 7, "reasons": [{"kind": "you"}]}, {"issue": 8, "reasons": [{"kind": "split"}]}]
        line = idle.idleline(snap(needsYou={"heldCards": [{"card": "c1"}]}, open={"held": issues}))
        self.assertEqual(line, idle.IDLETEXT + "; 2 held card(s) waiting for release")
        self.assertEqual(idle_fresh.lineof(f"acme: {line}"), ("acme", line))
        self.assertEqual(idle.idleline(snap(needsYou={"heldCards": []}, open={"held": issues[1:]})), idle.IDLETEXT)

    def test_verdict_of_each_snapshot(self):
        # Bug it catches: idle.py's verdict not jq's on a snapshot of SNAPS (IDLE_NAMES), or the same for all.
        for name, s in SNAPS:
            with self.subTest(snapshot=name):
                self.assertEqual(idle.idle(s), name in IDLE_NAMES, f"snapshot {s!r}")
        self.assertEqual(len(IDLE_NAMES & {n for n, _ in SNAPS}), len(IDLE_NAMES), "a name of IDLE_NAMES is no snapshot of SNAPS")

    def test_problems_of_each_snapshot(self):
        # Runs the watcher's PROBLEMS in jq, with idle.py's verdict as $idle, as the watcher gives it.
        snaps = tuple((f"problem {e!r}", s, "[7]" if s == CLOSED else "[]") for e, s in PROBLEM)
        # An unreadable push record woke both the awaited and the owed step for an unpushed landing.
        unknown = snap({"pushing": {"unknown": "Cannot read push records"}, "unpushed": None},
                       metrics={"cards": [{"issue": 7, "state": "landed", "card": "c1"}]})
        snaps += (("unknown push", unknown, "[]"),)
        r = subprocess.run(["bash", "-c", RUN, "_", watch_jq.problems(), KINDS, idle.IDLETEXT, HIST,
                            *(x for _, s, closed in snaps for x in (json.dumps(idle.idle(s)), (idle.idlerow(json.loads(s)) or ("", ""))[0], s, closed))],
                           capture_output=True, text=True, check=False, env=dict(os.environ, NOW=str(NOW)))
        self.assertEqual(r.returncode, 0, f"PROBLEMS of watch_jq.py did not run: {r.stderr}")
        head, _, problems = r.stdout.partition("\x1d\n")
        out = head.split("\n")
        self.assertEqual(len(out), len(snaps) + 1, f"not one line of rows a snapshot: {head!r}")
        rows = {name: [x.replace("\x1e", "\t") for x in got.split("\x1f") if x] for (name, _, _), got in zip(snaps, out, strict=False)}
        self.assertFalse(any(x.startswith(("landed:7:", "owed:7:")) for x in rows["unknown push"]), rows["unknown push"])
        # Each PROBLEM snapshot gives its problem in the real PROBLEMS, so the corpus holds the problem it names; the
        # first gives the idle row alone, so each other row comes from what its snapshot adds.
        for e, s in PROBLEM:
            got = rows[f"problem {e!r}"]
            with self.subTest(problem=e):
                self.assertTrue(any(x.startswith(e) for x in got), f"snapshot {s!r}: PROBLEMS gave {got}, not {e!r}")
        self.assertEqual(rows[f"problem {PROBLEM[0][0]!r}"], ["idle\tidle"], f"snapshot {PROBLEM[0][1]!r}")
        # Bug it catches: a problem of PROBLEMS with no snapshot here (a key it names, a fixed end of a key such as
        # push's ":flight", or a Needs you kind of KINDS), so D3's "each problem" goes untested; a new problem must come
        # with its snapshot.
        seen = {p for got in rows.values() for x in got for p in re.split("[:\t]", x)}
        keys = set(re.findall(r'\["([A-Za-z]+)[:"]', problems)) | set(re.findall(r'\):([a-z]+)"', problems))
        with open(KINDS, encoding="utf-8") as f:
            kinds = {k["kind"] for k in json.load(f)} - {"waiting", "before", "blocked", "stopped", "remoteCi"}
        self.assertGreater(len(keys), 20, f"no problem keys read from PROBLEMS: {problems[:200]!r}")
        self.assertEqual(sorted((keys | kinds) - seen), [], "problems of PROBLEMS that no snapshot here gives")
        # Bug it catches: the watcher's own path (watch_record.problems()) passes PROBLEMS an $idle that is not idle.py's
        # verdict of the snapshot (false for each, say), so an idle project never wakes while the rows above, given
        # idle.py's verdict directly, still pass.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = problems
        try:
            for name, s, closed in snaps:
                rc, got = watch_record.problems(s, *ARGS, "--argjson", "closed", closed)
                with self.subTest(watcher=name):
                    self.assertEqual(rc, 0, f"snapshot {s!r}: watch_record.problems() exit")
                    # A file that passed alone before the push used to blame a hook that never failed.
                    for row in got:
                        if row.startswith("pushflaky:"):
                            self.assertIn("push went on: failed tests: a.test.sh, flaky: passed alone", row)
                    self.assertEqual(["\t".join(x.split("\t")[:2]) for x in got], rows[name],
                                     f"snapshot {s!r}: watch_record.problems() rows are not those of idle.py's verdict")
        finally:
            watch_record.PROBLEMS = old

    def test_noloop_row_names_the_daily_limit(self):
        # Issue 3044. Bug it catches: with no loop and the daily limit's pause in health.state, the wake said only "no
        # loop is running", an order to start a loop that would pick no card. A live loop (a paused `serve` reads as
        # one: test_snapshot_more.py's test_loopruns_reads_a_loop_paused_by_the_daily_limit) gives no noloop row.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        paused = "no loop is running, and the daily limit pauses picks: a loop started now picks no card"
        # dayEnds: the build host's next local midnight (healthrun.py), here after NOW (10:00Z), as UTC times, so the
        # cases read the same in any zone the runner has.
        ends = "2026-12-04T00:00:00Z"
        try:
            for health, want in [({"loop": True, "state": "paused by daily limit", "dayEnds": ends}, []),
                                 ({"loop": False, "state": "paused by daily limit", "dayEnds": ends}, [paused]),
                                 ({"loop": False, "state": "paused by all-projects daily limit", "dayEnds": ends}, [paused]),
                                 ({"loop": False, "state": "running", "dayEnds": ends}, ["no loop is running"]),
                                 # Bug it catches: a kept snapshot of the day before still said the daily limit pauses
                                 # picks after midnight, when today's spend starts again at none. Recorded at 04:59Z,
                                 # before the build host's midnight (dayEnds, 05:00Z for a host in UTC-5), and polled at
                                 # NOW (10:00Z, after dayEnds, on the same UTC date): comparing health.time instead of
                                 # $now against dayEnds would still show yesterday's pause.
                                 ({"loop": False, "state": "paused by daily limit", "time": "2026-12-03T04:59:00Z", "dayEnds": "2026-12-03T05:00:00Z"}, ["no loop is running"]),
                                 # Bug it catches (self-heals h47e5baf3995c): projects pinned to an older engine write
                                 # no dayEnds, so requiring dayEnds dropped their daily-limit warning on fresh snapshots
                                 # (within 6 * $poll = 360 s of NOW).
                                 ({"loop": False, "state": "paused by daily limit", "time": "2026-12-03T09:55:00Z"}, [paused]),
                                 ({"loop": False, "state": "paused by all-projects daily limit", "time": "2026-12-03T09:55:00Z"}, [paused]),
                                 # Bug it catches (review E1): a kept no-dayEnds snapshot from the evening before (or
                                 # at/past 6 * $poll old) must not carry yesterday's pause after midnight.
                                 ({"loop": False, "state": "paused by daily limit", "time": "2026-12-02T23:55:00Z"}, ["no loop is running"]),
                                 ({"loop": False, "state": "paused by daily limit", "time": "2026-12-03T09:54:00Z"}, ["no loop is running"]),
                                 ({"loop": False, "state": "paused by daily limit", "time": "2026-12-03T09:55:00Z", "dayEnds": None}, ["no loop is running"])]:
                rc, got = watch_record.problems(snap(health), *ARGS)
                with self.subTest(health=health):
                    self.assertEqual(rc, 0, f"health {health}: watch_record.problems() exit")
                    self.assertEqual([x.split("\t")[3] for x in got if x.startswith("noloop\t")], want, f"health {health}: rows {got}")
        finally:
            watch_record.PROBLEMS = old

    def test_relfix_wait_wakes_at_the_second_held_look(self):
        # Issue 3122. Bug it catches: all fixes landed, no card on the belt and no push owed woke the Foreman at the
        # engine's first look that held for a fix commit, which its next look ends by itself once the push is done; the
        # wake at the second look did not name the commits. held null (`relfixes record`, the release limit's read,
        # wrote all fixes landed before the loop's first look) woke with today's text while a loop ran, though the
        # remote held the commit; with no loop running nothing looks again, so it wakes. Bug it catches too: that wake
        # said a fix commit was missing, though `run` may have landed it on main and ended: it says no loop looks.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        hd, fix = "1234567890abcdef1234", "fedcba0987654321fedc"
        today = "the commit the suite runs on does not hold each fix card's commit yet (a landing pull request not merged, or the remote not read)"
        nolook = "no loop is running to look at the fix cards' commits and start it again: start the loop"
        start = "every fix card of release 1.0.0's failed suite has landed (#9), but release-prep 1.0.0 did not start again"
        none = object()  # no held field at all: an older engine's record
        try:
            for held, loop, want in [({"reason": "commit", "head": hd, "missing": [fix], "looks": 1}, True, []),
                                     ({"reason": "commit", "head": hd, "missing": [fix], "looks": 2}, True,
                                      [f"{start} after 2 looks: the commit the suite runs on ({hd[:12]}) does not hold {fix[:12]}"]),
                                     (none, True, [f"{start}: {today}"]),
                                     (None, True, []),
                                     (None, False, [f"{start}: {nolook}"])]:
                rel = REL if held is none else dict(REL, held=held)
                rc, got = watch_record.problems(snap({"loop": loop}, suites=[rel]), *ARGS)
                with self.subTest(held=held, loop=loop):
                    self.assertEqual(rc, 0, f"held {held}, loop {loop}: watch_record.problems() exit")
                    self.assertEqual([x.split("\t")[3] for x in got if x.startswith(f"relfix:1.0.0:{T}:wait\t")], want,
                                     f"held {held}, loop {loop}: rows {got}")
        finally:
            watch_record.PROBLEMS = old

    def test_relfix_reads_fix_cards_with_no_issue(self):
        # Bug it catches: the watcher kept only fixes with an issue number, so a Tests page fix card (relfixes() writes
        # issue null and its card) was dropped: held twice with only such a fix woke nothing, a landed numbered fix hid
        # an open one with no issue, and a closed one with no issue gave no relfixclosed row.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        held = {"reason": "commit", "head": "1234567890abcdef1234", "missing": ["fedcba0987654321fedc"], "looks": 2}
        card = {"issue": None, "card": "c20261208T1-belt-1", "ids": ["c20261208T1-belt-1"]}
        try:
            for fixes, want in [([dict(card, state="landed")], [f"relfix:1.0.0:{T}:wait"]),
                                ([{"issue": 9, "state": "landed"}, dict(card, state="open")], []),
                                ([{"issue": 9, "state": "landed"}, dict(card, state="closed")], ["relfixclosed:1.0.0:c20261208T1-belt-1"])]:
                rc, got = watch_record.problems(snap(suites=[dict(REL, fixes=fixes, held=held)]), *ARGS)
                rows = [x.split("\t") for x in got if x.startswith("relfix")]
                with self.subTest(fixes=fixes):
                    self.assertEqual(rc, 0, f"fixes {fixes}: watch_record.problems() exit")
                    self.assertEqual([r[0] for r in rows], want, f"fixes {fixes}: rows {got}")
                    self.assertTrue(all("c20261208T1-belt-1" in r[3] for r in rows), f"fixes {fixes}: a row names not the card: {rows}")
        finally:
            watch_record.PROBLEMS = old

    def test_relfix_merged_names_a_fix_card_with_no_issue(self):
        # Bug it catches: landingMerged held only issue numbers, so a merged landing pull request that carried a Tests
        # page fix card (issue null) never matched it, and the wake said the suite's commit lacked the fix (wait), not
        # that the pull request was merged. A pull request that did not carry the card still gives the wait.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        fixes = [{"issue": 9, "state": "landed"}, {"issue": None, "card": "c20261208T1-belt-1", "ids": ["c20261208T1-belt-0", "c20261208T1-belt-1"], "state": "landed"}]
        try:
            for cards, want in [(["c20261208T1-belt-1"], "merged"), (["c20261208T1-belt-2"], "wait")]:
                lm = {"number": 5, "issues": [9], "cards": cards}
                rc, got = watch_record.problems(snap({"landingMerged": lm}, suites=[dict(REL, fixes=fixes)]), *ARGS)
                with self.subTest(cards=cards):
                    self.assertEqual(rc, 0, f"landingMerged {lm}: watch_record.problems() exit")
                    self.assertEqual([x.split("\t")[0] for x in got if x.startswith("relfix")], [f"relfix:1.0.0:{T}:{want}"], f"landingMerged {lm}: rows {got}")
        finally:
            watch_record.PROBLEMS = old

    def test_suite_ended_after_fixes_landed_says_what_ended(self):
        # Issue 3169. Bug it catches: the release-prep that the fix cards' restart started (by "fixes landed") woke
        # with "release 1.0.0 passed", which reads as if the release was out, though a prep run releases nothing. A
        # prep run says it was the suite and that nothing was released; a full run that released says released.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        run = {"kind": "release", "version": "1.0.0", "by": "fixes landed", "since": T, "ended": T, "sha": "abc"}
        try:
            for rec, want in [(dict(run, step="release-prep", state="passed"), f"suite of release 1.0.0 passed on abc at {T}, nothing released"),
                              (dict(run, step="release", state="released", full=True), f"release 1.0.0 released on abc at {T}")]:
                rc, got = watch_record.problems(snap(suites=[rec]), *ARGS)
                with self.subTest(rec=rec):
                    self.assertEqual(rc, 0, f"{rec}: watch_record.problems() exit")
                    self.assertEqual([x.split("\t")[3] for x in got if x.startswith(f"suite:release:{T}\t")], [want], f"{rec}: rows {got}")
        finally:
            watch_record.PROBLEMS = old

    def test_relfix_hand_run_is_the_kind_of_the_failed_run(self):
        # Issue 3169. Bug it catches: after a full release-run failed, the wakes for a closed fix card and for a restart
        # with no run told the owner to run `release-run prep`, which never releases the ordered release.
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        closed = dict(REL, fixes=[{"issue": 9, "state": "closed"}])
        try:
            for rec, key in [(closed, "relfixclosed:1.0.0:9\t"), (dict(REL, restarted=T), f"relfix:1.0.0:{T}:restart\t")]:
                for full, want in [(True, "`conveyor.sh release-run 1.0.0`"), (None, "`conveyor.sh release-run prep 1.0.0`")]:
                    one = dict(rec, full=True) if full else rec
                    rc, got = watch_record.problems(snap(suites=[one]), *ARGS)
                    with self.subTest(key=key, full=full):
                        self.assertEqual(rc, 0, f"{one}: watch_record.problems() exit")
                        rows = [x.split("\t")[3] for x in got if x.startswith(key)]
                        self.assertTrue(len(rows) == 1 and want in rows[0], f"{one}: want {want} in rows {rows}")
        finally:
            watch_record.PROBLEMS = old

    def test_status_names_the_pause_and_its_released_cards(self):
        # Issue 3131. Bug it catches: with mode pause and a released card or GitHub issue queued, `foreman status` (and
        # the idle wake, the same row) said "nothing to pick", or for an issue (in queue.next) no line at all, while a
        # card was there to pick once the belt resumed. The held card, the card that waits on another and the card the
        # release limit keeps off the belt are not counted. Also: the count was cut at queue.next's 10 issues (eleven
        # released issues read as 10), counted cards of a kind no lane takes (queue.unserved: still no start after the
        # resume), named the pause while a red release lifts it and the pick takes its fix card now, and named no pause
        # after a release failed with no fix card filed (the release limit off: nothing starts until the resume).
        watch_conveyor = watcher(self)
        card = {"held": False, "rule": None, "waitsFor": []}
        cards = [dict(card, card="r1"), dict(card, card="h1", held=True), dict(card, card="w1", waitsFor=["r1"]),
                 dict(card, card="v1", release="1.0.0")]
        eleven = [{"issue": n, "title": "t"} for n in range(1, 12)]
        red = [{"kind": "release", "version": "1.0.0", "state": "failed", "ended": T}]
        refused = [{"kind": "release", "step": "release", "version": "1.0.0", "state": "refused", "ended": T}]
        unserved = [{"kind": "test", "count": 2, "cards": [12, "r1"]}]
        # (name, mode, queue, the release run's suites, the line foreman status must print or None for no paused line)
        for name, mode, queue, suites, want in [
                ("a released card", "pause", {"next": [], "order": [], "cards": cards}, [], "paused: 1 released card(s) wait"),
                ("eleven released issues", "pause", {"next": eleven[:10], "order": eleven, "cards": []}, [],
                 "paused: 11 released card(s) wait"),
                ("no lane takes them", "pause", {"next": [{"issue": 12}], "order": [{"issue": 12}], "cards": cards,
                                                 "unserved": unserved}, [], None),
                ("a red release lifts the pause", "pause", {"next": [{"issue": 12}], "order": [{"issue": 12}], "cards": [],
                                                            "releaseLimit": {"issues": [12], "cards": [], "version": "1.0.0"}},
                 red, None),
                # A red release with no fix card filed: the limit is off, so the pick takes nothing until the resume.
                ("a red release with no fix card", "pause", {"next": [{"issue": 12}], "order": [{"issue": 12}], "cards": [],
                                                             "releaseLimit": None}, red, "paused: 1 released card(s) wait"),
                ("a refused release lifts the pause", "pause", {"next": [{"issue": 12}], "order": [{"issue": 12}], "cards": [],
                                                                "releaseLimit": {"issues": [12], "cards": [], "version": "1.0.0"}},
                 refused, None),
                ("a refused release with no fix card", "pause", {"next": [{"issue": 12}], "order": [{"issue": 12}], "cards": [],
                                                                 "releaseLimit": None}, refused, "paused: 1 released card(s) wait"),
                ("a refused release-prep stays paused", "pause", {"next": [{"issue": 12}], "order": [{"issue": 12}], "cards": [],
                                                                  "releaseLimit": None},
                 [{"kind": "release", "step": "release-prep", "version": "1.0.0", "state": "refused", "ended": T}],
                 "paused: 1 released card(s) wait"),
                ("not paused", "run", {"next": [], "order": [], "cards": cards}, [], idle.IDLETEXT)]:
            with contextlib.redirect_stdout(io.StringIO()) as o:
                watch_conveyor.status_needs("acme", snap(control={"mode": mode}, queue=queue, suites=suites), NOW)
            lines = o.getvalue().splitlines()
            with self.subTest(queue=name):
                if want is None:
                    self.assertFalse([x for x in lines if "paused:" in x], f"{name}: foreman status printed {lines!r}")
                else:
                    self.assertIn(f"needs you: {want}", lines, f"{name}, mode {mode}: foreman status printed {lines!r}")

    def test_reidle_wakes_a_pause_after_idle_and_drops_a_line_no_longer_true(self):
        # Issue 3131. Bugs it catches: the paused line had the idle line's key, so with acme/idle reported (an empty
        # belt woke as idle) a pause with a released card that waits never woke; and reidle() sent the paused line
        # when the snapshot read again had a second released card, or the belt resumed with the card on it.
        watch_conveyor = watcher(self)
        with open(watch_record.SEEN, "w", encoding="utf-8") as fh:
            fh.write("acme/idle\n")
        card = {"held": False, "rule": None, "waitsFor": []}
        paused = snap(control={"mode": "pause"}, queue={"next": [], "order": [], "cards": [dict(card, card="r1")]})
        rc, rows = watch_record.problems(paused, *ARGS)
        self.assertEqual(rc, 0, f"watch_record.problems() of the paused snapshot: {rows}")
        row = [f"acme\t{x}" for x in rows if x.startswith("idle")]
        self.assertEqual([x.split("\t")[1] for x in row], ["idle:paused:1"], f"rows of the paused snapshot: {rows}")
        for name, now, put in [("the same pause", paused, [row]),
                               ("a second card released since", snap(control={"mode": "pause"}, queue={
                                   "next": [], "order": [], "cards": [dict(card, card="r1"), dict(card, card="r2")]}), []),
                               ("resumed, the card on the belt", snap(belt=[{"card": "r1"}], control={"mode": "run"}), [])]:
            p, got = watch_conveyor.Poll(NOW), []
            p.cur = list(row)
            with mock.patch.object(watch_record, "ask", lambda *a, now=now, **k: (0, now)), \
                    mock.patch.object(p, "putnow", lambda rows, late=False, got=got: got.append(rows) or 0):
                r = p.reidle()
            with self.subTest(snapshot=name):
                self.assertEqual(r, 0, f"{name}: reidle() exit")
                self.assertEqual(got, put, f"{name}: rows woken by reidle()")
                self.assertEqual(p.cur, row if put else [], f"{name}: rows left in cur")

    def test_reidle_not_idle_resets_the_two_polls(self):
        # Bug caught: reidle() read a project no longer idle (an issue released during another record's read), dropped
        # its idle row and kept its idle marker (conveyor-idle-<repo>.txt), so the next poll that read it idle woke at
        # once, not on the second idle poll in a row. A reread that finds work removes the marker; one that could not
        # read the snapshot proves nothing, and the marker stays.
        watch_conveyor = watcher(self)
        from pylib.foreman import common
        mark = f"{common.FD}/conveyor-idle-acme.txt"
        row = [f"acme\tidle\t\t\t{idle.IDLETEXT}"]
        for name, ask, kept in [("work on the belt", (0, snap(belt=[{"card": "r1"}])), False), ("the read failed", (1, ""), True)]:
            open(mark, "w", encoding="utf-8").close()
            p = watch_conveyor.Poll(NOW)
            p.cur = list(row)
            with mock.patch.object(watch_record, "ask", lambda *a, ask=ask, **k: ask), \
                    mock.patch.object(p, "putnow", lambda rows, late=False, name=name: self.fail(f"{name}: reidle() woke {rows}")):
                r = p.reidle()
            with self.subTest(reread=name):
                self.assertEqual(r, 0, f"{name}: reidle() exit")
                self.assertEqual(p.cur, [], f"{name}: rows left in cur")
                self.assertEqual(os.path.exists(mark), kept, f"{name}: the idle marker {mark} kept")

    def test_reidle_idle_wake_names_no_blocked_card(self):
        # Bug caught (review): reidle()'s idle wake also named a blocked card not yet reported (unreported()); once a
        # `control release` made acme busy before delivery, idle_fresh.py took acme's idle line out and left the
        # reminder under a heading with no project. The idle wake holds the idle row alone.
        watch_conveyor = watcher(self)
        from pylib.foreman import common
        row, got = [f"acme\tidle\t\t\t{idle.IDLETEXT}"], []
        p = watch_conveyor.Poll(NOW)
        p.cur = list(row)
        with mock.patch.object(watch_record, "ask", lambda *a, **k: (0, snap())), \
                mock.patch.object(watch_conveyor, "unreported", lambda *a: ["beta: not yet reported: blocked #7 (card c7)"]), \
                mock.patch.object(common, "pending_put", lambda text: got.append(text) or True), \
                mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_SESSION_PID": ""}):
            self.assertEqual(p.reidle(), 0, "reidle() exit")
        self.assertEqual(got, [watch_conveyor.wake(row)], "reidle()'s idle wake named a blocked card not yet reported")

    def test_reidle_idle_wake_with_held_landing_names_blocked_card(self):
        # Bug caught (self-heals h4418e25e68f4): reidle() called putnow(row) without late=True, so when putnow() bundled
        # a held landing with alpha's idle row, the non-idle-only wake dropped gamma's unreported blocked-card reminder.
        watch_conveyor = watcher(self)
        from pylib.foreman import common
        idle_row = f"acme\tidle\tidle\t\t{idle.IDLETEXT}"
        held_row = "beta\tlanded:12:1\theld landing\t#12\t#12 landed as abc123: your step is due"
        landed_row = "beta\tlanded:12:1\tlanded\t#12\t#12 landed as abc123: your step is due"
        reminder = "gamma: not yet reported: blocked #9 (card c9)"
        got = []
        p = watch_conveyor.Poll(NOW)
        p.cur = [idle_row, held_row]
        with mock.patch.object(watch_record, "ask", lambda *a, **k: (0, snap())), \
                mock.patch.object(watch_conveyor, "unreported", lambda *a: [reminder]), \
                mock.patch.object(common, "pending_put", lambda text: got.append(text) or True), \
                mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_SESSION_PID": ""}):
            self.assertEqual(p.reidle(), 0, "reidle() exit")
        self.assertEqual(got, [watch_conveyor.wake([idle_row, landed_row]) + reminder + "\n"],
                         "reidle() wake with a held landing dropped the blocked-card reminder")


class ReleasedHeldIdle(unittest.TestCase):
    """The idle row of acme, idle, with split part PART of #7 filed held at 18:27 and #7 released at 23:00 (relheld.py:
    the owner's release did not reach the part, #3233)."""
    PART = "c20261210T182707-acme-0"
    HELDLINE = "Conveyor is idle, but 1 released card(s) are held: c20261210T182707-acme-0"

    def setUp(self):
        from pylib.foreman import common, relheld
        self.watch_conveyor = watcher(self)
        self.waiting, self.snap = [], snap()
        part = {"id": self.PART, "held": True, "filedheld": True, "label": "Split part of #7", "parent": 7,
                "time": "2026-12-10T18:27:07Z"}
        for m, name, value in ((common, "recmain", lambda repo: "/m"),
                               (common, "blocked_now", lambda repos, both=False: {"waiting": {"acme": self.waiting}}),
                               (relheld, "hostread", lambda main: {"cards": {"cards": [part]}, "moved": None, "splits": [],
                                                                   "ctl": {"released": {"7": "2026-12-10T23:00:00Z"}}}),
                               (relheld, "freshwaits", lambda repo, main: None),
                               (watch_record, "ask", lambda repo, main, *a, **k: (0, self.snap) if a[:1] == ("snapshot",) else (1, ""))):
            p = mock.patch.object(m, name, value)
            p.start()
            self.addCleanup(p.stop)

    def test_the_poll_names_the_part_and_a_part_held_for_its_own_reason_keeps_todays_line(self):
        # Bug it catches: the idle wake said "nothing to pick" while the released part sat held for hours (#3233 D4);
        # and a part that waits for the owner's yes to a visible change is not counted, so the wake keeps today's line.
        for waiting, want in [([], [f"idle:held:{self.PART}\tidle\t\t{self.HELDLINE}"]),
                              ([{"ref": "Slice 1", "card": self.PART, "why": "Visible change"}], [f"idle\tidle\t\t{idle.IDLETEXT}"])]:
            self.waiting = waiting
            r = watch_record.Record("acme", "/m", NOW, "[]")
            with self.subTest(waiting=waiting):
                self.assertEqual(r.readsnap("45"), 0, "readsnap() exit")
                self.assertEqual([x for x in r.cur if x.startswith("idle")], want, f"rows {r.cur}")

    def test_idle_fresh_and_reidle_keep_the_held_line(self):
        # Bug it catches: idle_fresh.py's check before delivery, and reidle()'s read again, made the idle line without
        # the held parts, so the held line read as stale and was taken out of the wake before the Foreman saw it.
        from pylib.foreman import common, idle_fresh
        with mock.patch.object(common, "ask", lambda repo, main, *a, **k: (0, snap())):
            self.assertEqual(idle_fresh.busy("acme", set()), (1, self.HELDLINE), "idle_fresh.busy()")
        row, got = [f"acme\tidle:held:{self.PART}\tidle\t\t{self.HELDLINE}"], []
        p = self.watch_conveyor.Poll(NOW)
        p.cur = list(row)
        with mock.patch.object(p, "putnow", lambda rows, late=False: got.append(rows) or 0):
            self.assertEqual(p.reidle(), 0, "reidle() exit")
        self.assertEqual(got, [row], "rows woken by reidle()")

    def test_the_paused_line_names_the_part(self):
        # Bug it catches: with the belt paused and a released card that waits on the pause, the idle wake said
        # "paused: 1 released card(s) wait" alone and left out the part that stays held after the resume too.
        from pylib.foreman import idle_fresh
        self.snap = snap(control={"mode": "pause"}, queue={"next": [], "order": [],
                                                           "cards": [{"card": "r1", "held": False, "rule": None, "waitsFor": []}]})
        line = f"paused: 1 released card(s) wait, and 1 released card(s) are held: {self.PART}"
        r = watch_record.Record("acme", "/m", NOW, "[]")
        self.assertEqual(r.readsnap("45"), 0, "readsnap() exit")
        self.assertEqual([x for x in r.cur if x.startswith("idle")], [f"idle:paused:1:held:{self.PART}\tidle\t\t{line}"],
                         f"rows {r.cur}")
        self.assertEqual(idle_fresh.lineof("acme: " + line), ("acme", line), "IDLERE of the paused held line")

    def test_resume_during_relheld_fresh_snapshot_drops_paused_wake(self):
        # Bug it catches (self-heals h43c4af9d1de8): relheld.names() ran `snapshot --fresh` and discarded it, so a
        # `control resume` during that build left idle_fresh.busy() and Poll.reidle() checking the older paused snapshot
        # and relaying a stale paused wake.
        from pylib.foreman import common, idle_fresh, relheld
        paused = snap(control={"mode": "pause"}, queue={"next": [], "order": [],
                                                        "cards": [{"card": "r1", "held": False, "rule": None, "waitsFor": []}]})
        resumed = snap(control={"mode": "auto"}, queue={"next": [{"issue": 1}], "order": [{"issue": 1}], "cards": [], "holding": []})
        line = f"paused: 1 released card(s) wait, and 1 released card(s) are held: {self.PART}"

        # The control record changes between the idle read and the held-part check.
        stale = json.dumps(dict(json.loads(paused), controlNewer=True))
        replies = iter([paused, stale, resumed, paused, stale, resumed])

        def ask(repo, main, *args, **kw):
            return 0, next(replies)

        with mock.patch.object(relheld, "freshwaits", relheld._FRESHWAITS if hasattr(relheld, "_FRESHWAITS") else relheld.freshwaits), \
                mock.patch.object(common, "ask", ask), mock.patch.object(watch_record, "ask", ask):
            self.assertEqual(idle_fresh.busy("acme", set()), (0, None), "idle_fresh.busy() relayed a stale paused wake")
            row, got = [f"acme\tidle:paused:1:held:{self.PART}\tidle\t\t{line}"], []
            p = self.watch_conveyor.Poll(NOW)
            p.cur = list(row)
            with mock.patch.object(p, "putnow", lambda rows, *a, **k: got.append(rows) or 0):
                self.assertEqual(p.reidle(), 0, "reidle() exit")
            self.assertEqual(got, [], "reidle() woke with a stale paused wake after resume")


# The pack of the fixture main of RedRelease.
PACK = {"owner": {"name": "ex-owner"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "true"}, "push": {"env": {}}, "models": {}}
# stub: gh as GitHub would answer a repository with no open issue: no network in a test, and this machine's gh never asked.
GH = """#!/bin/sh
[ "$1 $2" = "issue list" ] && { echo '[]'; exit 0; }
[ "$1 $2" = "api graphql" ] && { echo '{"data": {"repository": {"nameWithOwner": "ex/ex", "issues": {"nodes": [], "pageInfo": {"hasNextPage": false, "endCursor": null}}}}}'; exit 0; }
exit 1
"""


class RedRelease(unittest.TestCase):
    """`foreman status` of a real snapshot (assemble.run()) of a paused belt after release 1.0.0 failed, with a plain
    released card queued. A real snapshot, as no direct check shows that the snapshot's queue.releaseLimit is the
    release limit the pick reads and that pausewaits() reads it."""

    def status(self, fix, state="failed", step="release", signin=None):
        """The paused lines `foreman status` prints, a fix card of 1.0.0 queued too when fix."""
        from pylib.snapshot import assemble
        from pylib.tests import snapfix
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        main, st = f"{d}/main", f"{d}/main/conveyor/state"
        snapfix.write(f"{main}/.conveyor/project.json", json.dumps(PACK))
        snapfix.write(f"{main}/.gitignore", "conveyor/\n")
        snapfix.write(f"{main}/a.sh", "a\n")
        env = {"PATH": f"{d}/bin:{os.environ.get('PATH', '')}", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        cs = [{"id": "c20261109T120000-ex-0", "time": "2026-11-09T12:00:00Z", "title": "plain", "body": "x\n"}]
        if fix:
            cs.append({"id": "c20261109T130000-ex-0", "time": "2026-11-09T13:00:00Z", "title": "fix", "body": "Release fix: 1.0.0\n",
                       "release": "1.0.0"})
        snapfix.write(f"{st}/testactions/cards.json", json.dumps({"cards": cs}))
        ctl = {"mode": "pause"} if signin is None else {"mode": "pause", "signin": signin}
        snapfix.write(f"{st}/control.json", json.dumps(ctl))
        snapfix.write(f"{d}/cards/release/run.json", json.dumps({"kind": "release", "step": step, "version": "1.0.0", "state": state,
                                                                  "started": "2026-11-09T10:00:00Z", "ended": "2026-11-09T11:00:00Z"}))
        snapfix.write(f"{d}/bin/gh", GH)
        os.chmod(f"{d}/bin/gh", 0o755)
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, env):
            snapfix.gitdo(d, "init", "-q", "-b", "main", main)
            snapfix.gitdo(main, "add", "-A")
            snapfix.gitdo(main, "commit", "-qm", "c")
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = assemble.run(st, snapfix.snapargs(main, d, {"fd": 7, "tam": 3, "tdx": 3, "tdl": 2700}))
        self.assertEqual(rc, 0, err.getvalue()[-2000:])
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watcher(self).status_needs("acme", out.getvalue(), snapfix.NOW)
        return [x for x in o.getvalue().splitlines() if "paused:" in x]

    def test_no_fix_card_names_the_pause(self):
        # Issue 3131. Bug it catches: after a failed release with no fix card filed, the pause read as lifted and the
        # plain released card (which the pick starts only after `control resume`) was not named.
        self.assertEqual(self.status(False), ["needs you: paused: 1 released card(s) wait"])

    def test_fix_card_lifts_the_pause(self):
        # Issue 3131. Bug it catches: with a fix card of the failed release queued, the pick takes it now and the
        # release limit holds the plain card, yet the pause was named; or queue.releaseLimit was not the pick's limit.
        self.assertEqual(self.status(True), [])

    def test_refused_release_fix_card_lifts_the_pause(self):
        # Bug it catches (#3992 E1): with a refused release step and a fix card queued, snapshot rellimit returned off
        # and idle.lifted() returned False, so foreman status reported both cards waiting on the pause.
        self.assertEqual(self.status(True, state="refused"), [])
        self.assertEqual(self.status(False, state="refused"), ["needs you: paused: 1 released card(s) wait"])

    def test_refused_release_under_signin_pause_keeps_all_waiting(self):
        # Bug it catches (#3992 E3): snapshot rellimit turned on the refused release's limit during a sign-in pause,
        # marking the plain card as waiting for the release so foreman status counted only the fix card instead of both.
        self.assertEqual(self.status(True, state="refused", signin="build: failed"),
                         ["needs you: paused: 2 released card(s) wait"])


if __name__ == "__main__":
    unittest.main()
