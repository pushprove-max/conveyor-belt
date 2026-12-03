# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/idle.py, the idle rule of conveyor/lib/reidle.sh for the Python side (issue 2682): idle.py and
reidle.sh give the same verdict and the same IDLETEXT on an idle snapshot, a busy one, one with each problem of
the watcher's PROBLEMS (watch_jq.py), and one with each thing the rule reads as not idle. Bug it catches: the two drifting apart,
so the watcher (reidle.sh) wakes on a project that idle-fresh.sh (idle.py) then takes out, or the reverse; and a port
that reads jq's rule by Python's truth (1 == True, [] as false) or stops on no value where jq does not. Run by
conveyor/unit/unit.sh when idle.py, reidle.sh or the watcher's PROBLEMS changes: PYTHONPATH=conveyor python3 -S -m
unittest."""
# unit: conveyor/lib/reidle.sh
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/foreman/owed.sh
import calendar
import json
import os
import re
import subprocess
import unittest

from pylib.foreman import idle, watch_jq, watch_record

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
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
T = "2026-12-03T08:00:00Z"
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))  # two hours after T: past each wait, restart and push time
# The fields of each health record (conveyor/lib/views.sh health()) that PROBLEMS needs: with no unpushed, its relfix
# rows give nothing.
H = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [], "time": "2026-12-03T09:00:00Z",
     "pushFailingSince": None}
CARD = {"card": "c1", "issue": 7, "since": T, "step": "build"}
REL = {"kind": "release", "version": "1.0.0", "step": "release-prep", "state": "failed", "since": T,
       "fixes": [{"issue": 9, "state": "landed"}]}


def snap(health=None, **top):
    """An idle snapshot with a health record that gives no problem, health's fields and the snapshot's own replaced."""
    return json.dumps({**json.loads(IDLE), "health": dict(H, **(health or {})), **top})


# (the row PROBLEMS must give, "<key> TAB <kind>" or its start, the snapshot that gives it): one problem of
# watch_jq.py PROBLEMS each, on the idle snapshot of snap(), which gives the idle row alone (the first case). The
# watcher's own arguments (PARGS, below) await #7 and #8 and owe a check for #7.
PROBLEM = (
    ("idle\tidle", snap()),
    ("waiting:c1\t", snap({"waiting": [dict(CARD, reason="r")]})),
    ("before:7\t", snap({"before": [{"issue": 7, "since": T, "title": "t"}]})),
    ("benefit:7\t", snap(open={"held": [{"issue": 7, "reasons": [{"kind": "standing", "rule": "r"}]}]})),
    ("blocked:c1\t", snap({"blocked": [dict(CARD, reason="r")]})),
    ("stopped:engine:5\t", snap({"engineStopped": {"pid": 5, "since": T}})),
    ("stopped:c1:6\t", snap({"stuck": [dict(CARD, stopped={"pid": 6, "since": T})]})),
    ("stuck:c1:stopped\t", snap({"stuck": [dict(CARD, did="stopped")]})),
    ("stuck:c1\t", snap({"stuck": [CARD]})),
    ("landed:7:a\tlanded", snap(pushedCards=[{"issue": 7, "sha": "abc"}])),
    ("owed:7:123\t", snap(metrics={"cards": [{"issue": 7, "state": "landed", "card": "c1"}]})),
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
    (f"wait:c1:{T}:12\t", snap({"waitingOnCard": [dict(CARD, waitsOn={"card": "c2"})]})),
    ("tests:7\t", snap(mainTest={"issue": 7, "cases": ["a"]})),
    ("engines:abc\t", snap(needsYou={"engine": {"commit": "abc", "reason": "r"}})),
    ("testRules\t", snap(needsYou={"testRules": {"matched": 5, "cap": 3}})),
    ("prices:m\t", snap(needsYou={"prices": {"models": ["m"]}})),
    ("unserved:x\t", snap(queue={"next": [], "unserved": [{"kind": "x", "count": 1}]})),
    ("pipeline:7\t", snap(needsYou={"pipeline": [{"issue": 7, "title": "t"}]})),
    ("farDeps:7:o/r#1\t", snap(needsYou={"farDeps": [{"issue": 7, "ref": "o/r#1", "reason": "r"}]})),
    ("shutDeps:7\t", snap(needsYou={"shutDeps": [{"issue": 7, "reason": "r"}]})),
    ("pick:7\t", snap(needsYou={"pick": [{"issue": 7, "title": "t"}]})),
    ("asks:7:c1\t", snap(needsYou={"asks": [{"issue": 7, "card": "c1", "question": "q"}]})),
)
# One bash for every snapshot, as the watcher's poll reads one: IDLETEXT, then for each snapshot jq -e's exit of
# reidle.sh's IDLE and, for the PROBLEM ones, the key and kind of each row of the real PROBLEMS (watch_jq.problems()
# with owed.sh's def, as the watcher makes it) under the watcher's arguments, its $idle reidle.sh's verdict; then
# PROBLEMS itself, after GS.
RUN = r'''. "$1" || exit 9
PROBLEMS=$3
[ -n "${PROBLEMS:-}" ] || exit 8
kinds=$4 n=$5; shift 5
printf '%s\n' "$IDLETEXT"
i=0
for s; do
  jq -e "$IDLE idle" <<<"$s" >/dev/null 2>&1; rc=$? rows=''
  [ "$i" -lt "$n" ] || rows=$(jq -r --argjson push 600 --argjson now "$NOW" --argjson poll 60 --argjson await '[[7, "a"], [8, "b"]]' \
    --argjson kept '[]' --argjson owed '[[7, "OWED: check the list beside #7", "123"]]' --slurpfile hist <(echo null) \
    --argjson idle "$([ "$rc" = 0 ] && echo true || echo false)" --arg idletext "$IDLETEXT" \
    --slurpfile kinds "$kinds" "$PROBLEMS" <<<"$s" 2>&1 | cut -f1,2 | tr '\t\n' '\036\037')
  printf '%s\t%s\n' "$rc" "$rows"
  i=$((i + 1))
done
printf '\035\n%s' "$PROBLEMS"
'''


class Idle(unittest.TestCase):
    def test_same_verdict_and_text_as_reidle_sh(self):
        # Runs reidle.sh and the watcher's PROBLEMS in bash: the test is that the bash rule and idle.py agree.
        snaps = SNAPS + tuple((f"problem {e!r}", s) for e, s in PROBLEM)
        owed = subprocess.run(["bash", "-c", '. "$1" && owed_jq', "_", f"{CODE}/foreman/owed.sh"], capture_output=True, text=True, check=False)
        r = subprocess.run(["bash", "-c", RUN, "_", f"{CODE}/lib/reidle.sh", "", watch_jq.problems(owed.stdout) if owed.stdout else "",
                            KINDS, str(len(SNAPS)), *(s for _, s in snaps)],
                           capture_output=True, text=True, check=False, env=dict(os.environ, NOW=str(NOW)))
        self.assertEqual(r.returncode, 0, f"reidle.sh, owed.sh or PROBLEMS of watch_jq.py did not load: {r.stderr}")
        head, _, problems = r.stdout.partition("\x1d\n")
        out = head.split("\n")
        self.assertEqual(idle.IDLETEXT, out[0], "idle.py IDLETEXT is not reidle.sh's")
        self.assertEqual(len(out), len(snaps) + 2, f"not one verdict a snapshot: {head!r}")
        rows = {}
        for (name, s), line in zip(snaps, out[1:], strict=False):
            rc, _, got = line.partition("\t")
            rows[name] = [x.replace("\x1e", "\t") for x in got.split("\x1f") if x]
            with self.subTest(snapshot=name):
                self.assertEqual(idle.idle(s), rc == "0", f"snapshot {s!r}: idle.py says {idle.idle(s)}, reidle.sh's jq exit {rc}")
        # Both kinds were read, so a rule that says the same of all would fail above.
        self.assertEqual({idle.idle(s) for _, s in snaps}, {True, False})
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
            kinds = {k["kind"] for k in json.load(f)} - {"waiting", "before", "blocked", "stopped"}
        self.assertGreater(len(keys), 20, f"no problem keys read from PROBLEMS: {problems[:200]!r}")
        self.assertEqual(sorted((keys | kinds) - seen), [], "problems of PROBLEMS that no snapshot here gives")
        # Bug it catches: the watcher's own path (watch_record.problems()) passes PROBLEMS an $idle that is not idle.py's
        # verdict of the snapshot (false for each, say), so an idle project never wakes while the rows above, given
        # reidle.sh's verdict directly, still pass.
        args = ("--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                "--argjson", "await", '[[7, "a"], [8, "b"]]', "--argjson", "kept", "[]",
                "--argjson", "owed", '[[7, "OWED: check the list beside #7", "123"]]', "--argjson", "hist", "[null]",
                "--slurpfile", "kinds", KINDS)
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = problems
        try:
            for name, s in snaps[len(SNAPS):]:
                rc, got = watch_record.problems(s, *args)
                with self.subTest(watcher=name):
                    self.assertEqual(rc, 0, f"snapshot {s!r}: watch_record.problems() exit")
                    self.assertEqual(["\t".join(x.split("\t")[:2]) for x in got], rows[name],
                                     f"snapshot {s!r}: watch_record.problems() rows are not those of reidle.sh's verdict")
        finally:
            watch_record.PROBLEMS = old


if __name__ == "__main__":
    unittest.main()
