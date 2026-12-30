# SPDX-License-Identifier: Apache-2.0
"""state.py append's refusal of a misspelled or mistyped card line, state.py check, and the readers of pylib/schema.py.
Run by conveyor/unit/unit.sh when pylib/state.py or a module named below changes (PYTHONPATH=conveyor python3 -S -m
unittest), or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_state.py."""
# unit: conveyor/lib/control-defaults.json
# unit: conveyor/lib/control.sh
# unit: conveyor/pylib/controlrecord.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/recordserver.py
# unit: conveyor/pylib/hiddenrec.py
# unit: conveyor/pylib/tables.py
# unit: conveyor/pylib/tests/rpchelp.py
import contextlib
import importlib
import io
import json
import os
import socket
import struct
import sys
import tempfile
import threading
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
schema = importlib.import_module("pylib.schema")
state = importlib.import_module("pylib.state")
daemon = importlib.import_module("pylib.daemon")
rpchelp = importlib.import_module("pylib.tests.rpchelp")

T ="2026-03-01T00:00:00Z"
ANSWER = {"decided": T, "read": T, "kept": None}  # a build start line's answerAt, a time not known as null


def line(step, result="ok", **kw):
    return {"card": "c1", "issue": 1, "step": step, "time": T, "tokens": {"claude": 0, "codex": 0}, "result": result,
            "sha": "", "reason": "", **kw}


# One whole line of each record kind the record check checks, each with the fields that kind carries.
GOOD = [
    line("picked", repo="r", lane=2, cardKind="issue", lockSec=0.012, serverSec=0.14, dependsOn=[6, "o/r#2", "c20261101T000000-r-7"], entry="e", noIssue="Split part", testFile="t.test.sh", tip="a" * 40, parent=7, rootIssue=5,
         queueReadAt="2026-01-01T00:00:00Z", overlap="partial coverage", overlapAhead="used", beyond="control now", now=True, pick={
             "by": "auto", "choice": {"model": "m", "effort": None}, "group": "g", "mode": "on", "judged": True,
             "seats": {"reviewer": {"model": "m", "effort": "high"}},
             "asked": {"model": "j", "guard": None,
                       "builder": {"model": "m", "effort": "e", "why": None, "asked": {"model": "m", "effort": "e"}, "clamp": "c"},
                       "reviewer": {"why": "w", "asked": 1, "clamp": "none allowed"},
                       "judge": {"model": "m", "effort": None, "why": "w", "asked": {"model": None, "effort": None}}}}),
    line("landed", sha="abc", product=True, rollout=[{"action": "a", "fails": "f", "place": "p"}], waitSec=3,
         passedOn="a" * 40, diff={"files": 1, "added": 2, "removed": 0},
         testedits=[{"file": "a", "read": True, "removedAsserts": 0, "changedExpected": 1, "skipsAdded": 0, "timeoutsRaised": 0,
                     "casesDeleted": 0},
                    {"file": "b", "read": False, "removedAsserts": None, "changedExpected": None, "skipsAdded": None,
                     "timeoutsRaised": None, "casesDeleted": None}]),
    line("landed", done="main"),
    line("split", "split", split={"hash": "h", "mode": "on", "size": {"areas": 1, "chars": 2, "doneWhen": 3, "files": 4},
                                  "verdict": "split", "why": "w", "filed": [5], "cards": ["c"], "held": True, "labels": {"c": ["l"]},
                                  "slices": [{"title": "t", "covers": [1], "dependsOn": [], "doneWhen": ["d"]}],
                                  "forced": True, "resumed": "c0", "answer": "a", "first": {"why": "w0", "answer": "a0"}}),
    line("lint", "findings", lint={"asInstalled": True, "gate": "review", "commands": [
        {"findings": 1, "n": 1, "result": "findings", "run": "ruff", "sec": 0.5, "why": None,
         "reported": [{"file": "a.py", "line": 3, "text": "E1"}]}]}),
    line("grown", "kept", grown={"files": 9, "limit": 8, "mode": "shadow", "verdict": "keep", "why": "w", "core": ["a"], "after": 2,
                                 "withdrawn": [], "filed": [], "cards": [], "answer": "",
                                 "slices": [{"title": "t", "dependsOn": [], "doneWhen": [], "files": ["a"]}]}),
    line("amend", amend={"card": None, "entry": "e", "old": ["a"], "new": ["b"]}),
    line("decision", decision={"question": "q", "options": ["a", "b"]}),
    line("build", wontfix="option 1: WONT-FIX: leave it"),
    line("build", mutationResumes=2, mutation=[{"file": "a", "seed": 1, "tried": 3, "killed": 2, "noresult": 0, "score": 66,
                                                "survived": [{"source": "s", "line": 3, "kind": "k", "before": "b", "after": "c"}]}]),
    line("start", of="file", plan={"cards": True, "split": {"verdict": "split", "slices": []}}, replaces=[{"n": 1, "files": ["a"], "open": True}],
         slices=[{"files": ["a"]}], handed=[{"n": 1, "files": ["a"], "to": [2]}]),
    line("start", of="land", waitFor="turn", reloadSec=1.25),
    line("test", "fail", hidden={"commit": "a" * 40, "patchId": None, "files": [{"path": "t/h.test.sh", "rc": 1, "seconds": 2}], "pass": False}),
    # A card that blocked after a session named the store (hiddenblocked(), lib/hidden.sh): the last hidden record, seen true.
    line("blocked", "blocked", hidden={"commit": "a" * 40, "patchId": None, "files": [{"path": "t/h.test.sh", "rc": 1, "seconds": 2}], "pass": False, "seen": True}),
    line("start", of="build", answerAt=ANSWER),
    line("build", willcheckLockSec=1.25, willcheckSec=2.5, buildPrompt="lean"),
    line("fix", willcheckSec=1, fixSession="lost", fixResumeMiss="age"),
    line("start", of="test", before="review"),
    line("test", "fail", reused=False, brokeMain="c0", skipped="owner", checks=True, ended="failed", before="review",
         refused="refused full run: x", wait=1, slotWait=None, run=2, slotsFree=0, carried=[], partial=[], ran=["a"],
         failures={"of": 3, "timeout": {"file": "a", "sec": 9}, "stopped": ["b"], "notRun": [], "ownLimit": ["c"],
                   "files": [{"file": "a", "cases": [{"name": "n", "line": "4", "expected": "1", "actual": "2"}]}]},
         rerun={"exit": 1, "failures": {"of": None, "files": [], "timeout": None}, "tail": "t"},
         list={"mode": "changed", "files": 2, "by": "map", "age": 3},
         coverage={"checked": 1, "count": 2, "uncovered": [{"file": "a", "lines": "1-2"}]},
         selected={"files": 1, "filesOf": 2, "cases": None, "casesOf": None, "kept": 1},
         slow=[{"file": "a", "sec": 1, "budget": 2, "changed": True, "cpu": None, "from": "x"}], timed=[{"file": "a", "sec": 1, "cpu": None}],
         times={"a": 1}, clocks={"a": 2}, why={"a": ["changed"]}, wholeSuite=True, ranCases={"a": ["c"]}, ranWhole=["a"], caseTotal=3,
         verdicts=[{"case": "c", "verdict": "flaky"}], mainRun={"sha": "s", "sec": 1, "exit": 0}),
    line("review", "nogo", stop="max-reviews", rounds=0, trust=True, scope="fix", proofLines={"match": 1, "differs": 0, "none": 2}, rollout=[], bookSec=4.25,
         reused="2026-02-01T00:00:00Z", survived=[{"id": "f1", "rounds": 2}], sameClass=True, doneLines=["D1 met: x"],
         answers=[{"id": "f1", "answer": "a", "first": {}}], excerpts=[{"at": "a:1", "from": 1, "lines": ["x"], "side": "new"}],
         doneWhen={"items": 2, "met": 1, "failed": ["D2"], "notes": ["n"]}, doneWhenItems=[{"n": 1, "text": "t", "said": None}],
         doneWhenHolds=[1], judge={"sec": 2}, counts={"P0": 0, "P1": 1, "P2": 0, "P3": 0}, route="subscription",
         misses={"prefix": {"n": 1, "tokens": 2}, "tool": {"n": 0, "tokens": 0}, "wait": {"n": 0, "tokens": 0}},
         cacheFirst={"read": 1, "write": 2}, diag={"toolsExposed": 3, "toolsExtra": {"TodoWrite": 0}, "compactions": 1, "toolOutMax": 4, "toolOutBytes": 5, "cli": "2.1.334", "serviceTier": "flex"}, alsoUsed=[{"model": "m", "usage": {}, "stats": {}}], spent={"step": "review", "usd": 1},
         waits=[{"name": "slot", "sec": 3}], **{"pass": 2}),
    line("review", "go", portDiff=True),  # the one review of a port (cardreview()): refused, its line was set aside
    line("bugproof", speed={"file": "a", "before": 1, "after": None, "fix": "split", "into": ["b"]}),
    line("bugproof", "wide", wide={"command": "c", "given": 1, "ran": 9}),
    line("bugproof", "skipped"),
    line("filed", outside=[{"finding": "f", "issue": 12}, {"finding": "g", "issue": "c2"}], stop="go", rounds=1, followups=[3], asked=[5, "c2"],
         **{"pass": 1}),
    line("pushed", flaky={"files": ["a"], "issues": []}, pr=4, kind="check", check="c", log="l"),
    line("blocked", "fail", waitsOn="c0", retriedAt=T, retriedWhy="w", speedcheck=2, **{"class": "build"}),
    line("judge", of="review"),
    line("judge", of="split"),  # the split judge's usage of a card depsback() gave back (lib/pick.sh): refused, the line was lost
    line("warm", pingedAt=T),
    line("rebase", port=True),
    line("land", "refused", reason="stale", sec=3),
    line("land", "refused", reason="redgone", sec=1),
    line("fit", fitKind="threeway", sec=1),
    line("loopend", stop="new-p2", rounds=0, **{"pass": 1}),
]
ODD = {"x": [1]}
# A wontfix off a build ok line (on a fix line, or on a failed build): bug caught, a schema took a WONT-FIX choice that
# only a build that ended ok records.
WONTFIXBAD = [json.dumps(line("fix", wontfix="option 1: WONT-FIX: leave it")), json.dumps(line("build", "fail", wontfix="option 1: WONT-FIX: x"))]
# willcheck()'s times as willtimed() must never write them: below 0, not a number, or off a build or fix line.
WILLBAD = [json.dumps(line("build", willcheckLockSec=-1)), json.dumps(line("fix", willcheckSec="1")),
           json.dumps(line("review", willcheckSec=1)), json.dumps(line("picked", willcheckLockSec=1))]
# The land refused and fit lines (landrefused(), fitrec(), lib/claim.sh) as they are never written: a reason or kind
# that is none of theirs, a result other than refused (land) or ok and failed (fit), no or negative seconds, a fitKind
# off a fit line, and a push failure's kind on one.
FITBAD = [json.dumps(line("land", "refused", reason="conflict", sec=1)), json.dumps(line("land", "ok", reason="stale", sec=1)),
          json.dumps(line("land", "refused", reason="stale")), json.dumps(line("land", "refused", reason="stale", sec=-1)),
          json.dumps(line("fit", fitKind="check", sec=1)), json.dumps(line("fit", "refused", fitKind="clean", sec=1)),
          json.dumps(line("fit", fitKind="union")), json.dumps(line("fit", fitKind="judge", sec=-1)), json.dumps(line("fit", sec=1)),
          json.dumps(line("fit", fitKind="clean", kind="check", sec=1)), json.dumps(line("pushed", fitKind="union"))]
PORTBAD = [json.dumps(line("review", portDiff=True, scope="whole")), json.dumps(line("picked", portDiff=True))]
# The loopend line (cardfix(), lib/card.sh) as it is never written: with no stop, a stop other than new-p2, or a result
# other than ok. Bug caught: the check took a loopend line that the review readers would read as some other stop.
LOOPBAD = [json.dumps(line("loopend")), json.dumps(line("loopend", stop="go", rounds=0, **{"pass": 1})),
           json.dumps(line("loopend", "fail", stop="new-p2", rounds=0, **{"pass": 1}))]
# The pick's dependsOn (depsback(), lib/pick.sh) as the pick never writes it: an item that is no #N, repository issue or
# card id, a lone value, or off a picked line.
DEPSBAD = [json.dumps(line("picked", dependsOn=[True])), json.dumps(line("picked", dependsOn="#6")), json.dumps(line("worktree", dependsOn=[6]))]
# A build start line's answerAt (anstimes(), lib/decision.sh) as askowner() never writes it: a time that is no date, one
# left out, or on another line than a build's start.
ANSBAD = [json.dumps(line("start", of="build", answerAt={**ANSWER, "read": "03:00"})), json.dumps(line("start", of="build", answerAt={"decided": T})),
          json.dumps(line("start", of="fix", answerAt=ANSWER)), json.dumps(line("build", answerAt=ANSWER))]


def generated():
    """Each fixture line made of GOOD, as (tag, line): each field of a GOOD line left out ('<step> -<field>') or of a
    wrong type ('<step> <field>=odd'), the same for each key of an object field ('<step> -<field>.<key>'), and each
    field of the schema on a picked line as null, false and of a wrong type ('null <field>', 'false <field>',
    'odd <field>')."""
    out = []
    for g in GOOD:
        s = g["step"]
        for k, v in g.items():
            out += [(f"{s} -{k}", {x: w for x, w in g.items() if x != k}), (f"{s} {k}=odd", {**g, k: ODD})]
            items = v if isinstance(v, dict) else v[0] if isinstance(v, list) and v and isinstance(v[0], dict) else {}
            for kk in items:
                inner = [(f"{s} -{k}.{kk}", {x: w for x, w in items.items() if x != kk}), (f"{s} {k}.{kk}=odd", {**items, kk: ODD})]
                out += [(tg, {**g, k: i if isinstance(v, dict) else [i] + v[1:]}) for tg, i in inner]
    for k in schema.FIELDS:
        out += [(f"{n} {k}", {**GOOD[0], k: x}) for n, x in (("null", None), ("false", False), ("odd", ODD))]
    return out


def fixtures():
    """The fixture lines: GOOD, the generated() lines, each of them again on step future, and lines of no record at
    all (EXTRA)."""
    out = list(GOOD) + [o for _, o in generated()]
    # Each of them again on a step only a newer engine knows: each field's type is all that tells such a line's kind,
    # so each field of a wrong type here must be bad.
    out += [{**o, "step": "future"} for o in out if isinstance(o.get("step"), str)]
    return [json.dumps(o) for o in out] + EXTRA


def futureodd(texts, gen):
    """Of the fixtures() lines <texts>, the copies on step future of the generated() lines <gen> whose odd field (not
    step, which the copy sets) is not of its own type, as {line number from 1: the generated() tag}."""
    out = {}
    for j, tg in enumerate(tg for tg, o in [("GOOD", g) for g in GOOD] + gen if isinstance(o.get("step"), str)):
        i, f = len(GOOD) + len(gen) + j + 1, tg.split(" ")[-1].split("=")[0].split(".")[0]
        if (tg.endswith("=odd") or tg.startswith("odd ")) and f != "step" and not schema.conform(schema.FIELDS[f], json.loads(texts[i - 1])[f]):
            out[i] = tg
    return out


# The fixture lines last in fixtures(), in this order: the check refuses each one but those of EXTRATAKEN.
EXTRA = ["", "not json", "[]", "1", '{"a":1}{"b":2}', json.dumps(line("future")), json.dumps(line("future", issue="1")),
         json.dumps(line("picked", newField=1)), json.dumps(line("review", scope="partial")), json.dumps(line("picked", scope="fix")), json.dumps(line("picked", pingedAt=T)),
         *PORTBAD, json.dumps(line("picked", time=" 2026-3-1T0:0:0Z")),
         json.dumps(line("picked", time="2026-02-30T00:00:00Z")), json.dumps(line("picked", time="2026-03-01T00:00:00.5Z")),
         json.dumps(line("picked", lane=1.5)),
         # Legacy mutationResumes on a test line (0 is no false in jq), with no mutation, or not whole.
         json.dumps(line("test", mutation=[], mutationResumes=0)), json.dumps(line("build", mutationResumes=1)),
         json.dumps(line("fix", mutation=[], mutationResumes=1.5)), json.dumps(line("picked", tip="a" * 40 + "\n")), json.dumps({"": 1, **GOOD[0]}),
         # A hidden run (hiddentest(), lib/hidden.sh) off a test or blocked line, with no file, or with no pass.
         json.dumps(line("build", hidden={"commit": "a", "patchId": "b", "files": [{"path": "p", "rc": 0, "seconds": 1}], "pass": True})),
         json.dumps(line("test", hidden={"commit": "a", "patchId": "b", "files": [], "pass": True})),
         json.dumps(line("test", hidden={"commit": "a", "patchId": "b", "files": [{"path": "p", "rc": 0, "seconds": 1}]})),
         *WONTFIXBAD, *WILLBAD, *FITBAD, *DEPSBAD, *LOOPBAD, *ANSBAD,
         json.dumps(line("start", of="build", reloadSec=-1)), json.dumps(line("start", of="build", reloadSec="1")), json.dumps(line("picked", reloadSec=1)),
         json.dumps(line("review", bookSec=-1)), json.dumps(line("review", bookSec="1")), json.dumps(line("picked", bookSec=1)),
         json.dumps(line("picked", lockSec=-1)), json.dumps(line("picked", lockSec="1")), json.dumps(line("worktree", lockSec=1))]
# The EXTRA lines the check takes, as jq read them (schema.py's DATE and commit()): fromdate takes spaces and one-digit
# numbers and any day up to 31, and test("...$") a line end after the commit.
EXTRATAKEN = {json.dumps(line("picked", time=" 2026-3-1T0:0:0Z")), json.dumps(line("picked", time="2026-02-30T00:00:00Z")),
              json.dumps(line("picked", tip="a" * 40 + "\n"))}
# The generated() lines the check takes, by tag: for the fields check.jq knew, the same that check.jq took before
# state.py's check replaced it: a field or a key the step does not need left out, a key of an open object (review's
# judge) of any type, and the schema fields of no fixed type. A field added since check.jq was removed (picked's
# dependsOn, build's buildPrompt) is held the same way, by schema.py and the line the engine writes, not by check.jq. Each other '<step> ...' and 'odd ...' line is refused, and each line on step future.
TAKEN = {f"{s} {f}" for s, fs in {
    "blocked": "-class -retriedAt -retriedWhy -speedcheck -waitsOn -hidden",
    "build": "-buildPrompt -mutationResumes -willcheckLockSec -willcheckSec -wontfix",
    "filed": "-asked -followups -outside",
    "fix": "-fixResumeMiss -fixSession -willcheckSec",
    "grown": "-grown.after -grown.answer -grown.cards -grown.core -grown.filed -grown.slices -grown.withdrawn",
    "landed": "-diff -rollout -testedits -waitSec -passedOn",
    "lint": "-lint.gate",
    "odd": "firstTry judge kept leftover of product stats title usage",
    "picked": "-beyond -cardKind -dependsOn -entry -lane -lockSec -noIssue -now -overlap -overlapAhead -parent -pick -pick.asked -pick.judged -pick.seats -queueReadAt -rootIssue -serverSec -repo -testFile -tip",
    "pushed": "-check -flaky -kind -log -pr",
    "rebase": "-port",
    "review": "-alsoUsed -alsoUsed.stats -answers -bookSec -cacheFirst -counts -diag -diag.cli -diag.compactions -diag.serviceTier"
              " -diag.toolOutBytes -diag.toolOutMax -diag.toolsExposed -diag.toolsExtra -doneLines -doneWhen -doneWhen.notes"
              " -doneWhenHolds -doneWhenItems -excerpts -judge -judge.sec -misses -portDiff -proofLines -reused -rollout -route"
              " -sameClass -scope -spent -spent.usd -survived -trust -waits alsoUsed.stats=odd alsoUsed.usage=odd answers.first=odd"
              " judge.sec=odd judge=odd spent.usd=odd",
    "split": "-split.answer -split.cards -split.filed -split.first -split.forced -split.held -split.labels -split.resumed -split.slices",
    "start": "-answerAt -before -handed -handed.to -plan -reloadSec -replaces.open -slices -waitFor",
    "test": "-before -brokeMain -carried -caseTotal -checks -clocks -clocks.a -coverage -ended -failures -failures.notRun"
            " -failures.ownLimit -failures.stopped -list -list.age -mainRun -partial -ran -ranCases -ranCases.a -ranWhole -refused"
            " -rerun -rerun.tail -reused -run -selected -selected.kept -skipped -slotWait -slotsFree -slow -slow.cpu -slow.from -timed"
            " -times -times.a -verdicts -wait -wholeSuite -why -why.a -hidden",
    "warm": "-pingedAt",
}.items() for f in fs.split()}
# The generated() tags of a line with one CLI's token count left out, taken on every step: a session runs on one CLI,
# so its line has that CLI's count alone (schema.py Tokens).
ONECLI = (" -tokens.claude", " -tokens.codex")
# The schema fields the check refuses as null or as false on a picked line: as check.jq did for the fields it knew, and
# as schema.py and the line the engine writes have it for those added since (buildPrompt); it takes each other one so.
NULLBAD = {"card", "issue", "reason", "result", "sha", "step", "time", "tokens", "pass", "rounds", "pingedAt", "sameClass", "trust", "judgeSkipped",
           "scope", "portDiff", "caseTotal", "lockSec", "serverSec", "reloadSec", "answerAt", "bookSec", "willcheckLockSec", "willcheckSec", "stop", "waits", "healsFix", "now", "codexCorrection",
           "queueReadAt", "dependsOn", "overlap", "overlapAhead", "key", "parent", "rootIssue", "offService", "filing", "ownerLand", "zeroTests", "landedDiffers", "batchChecks", "passedOn", "fixSession", "fixResumeMiss", "buildPrompt", "hidden", "timedOut", "releaseNotes", "notesMissing", "carriedSec"}
FALSEBAD = {"card", "issue", "reason", "result", "sha", "step", "time", "tokens", "pass", "rounds", "outside", "commitonly", "asked", "pingedAt",
            "sameClass", "trust", "scope", "portDiff", "wait", "slotWait", "slotWaitAt", "runEnd", "run", "slotsFree", "caseTotal", "testFile",
            "noIssue", "now", "lockSec", "serverSec", "reloadSec", "answerAt", "bookSec", "willcheckLockSec", "willcheckSec", "speed", "wide", "split", "grown",
            "rollout", "plan", "pick", "lint", "stop", "flaky", "waitFor", "healsFix", "brokeMain", "class", "waitsOn", "port", "misses",
            "proofLines", "waits", "before", "replaces", "slices", "handed", "tip", "done", "amend", "decision", "skipped", "wontfix",
            "queueReadAt", "dependsOn", "overlap", "overlapAhead", "key", "url", "parent", "rootIssue", "offService", "excerpt", "fitKind", "filing", "ownerLand", "zeroTests", "landedDiffers", "fixSession", "fixResumeMiss", "buildPrompt", "hidden",
            "timedOut", "passedOn", "batchChecks", "releaseNotes", "judgeSkipped", "notesMissing", "codexCorrection", "carriedSec"}


class Folder(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.folder = self._tmp.name

    def call(self, *args, data=b""):
        """state.py <folder> <args> in this process, its stdin data: (exit, stdout, stderr). The database connections
        the call opened are closed after it, as its process's end closes them."""
        out, err, dbs, real = io.StringIO(), io.StringIO(), [], state.tables.connect
        with mock.patch.object(state, "stdin", return_value=data), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
                mock.patch.object(state.tables, "connect", side_effect=lambda f: dbs.append(real(f)) or dbs[-1]):
            try:
                rc = state.main(["state.py", self.folder, *args])
            except SystemExit as e:
                rc = e.code
            finally:
                for db in dbs:
                    db.close()
        return rc, out.getvalue(), err.getvalue()

    def file(self, t):
        with open(os.path.join(self.folder, state.TABLES[t]), "rb") as f:
            return f.read()


class Append(Folder):
    def test_refuses_a_misspelled_or_mistyped_field_and_writes_nothing(self):
        """Bug: a card line with a misspelled field (isue) or a field of the wrong type (issue "7") was written, and
        the record check set it aside unread later. The append refuses it, names its line and field, and the file and the
        table keep only what they had, the good line beside it in the same append too."""
        rc, _, err = self.call("append", "cards", data=(json.dumps(GOOD[0]) + "\n").encode())
        self.assertEqual(rc, 0, err)
        before = self.file("cards")
        for bad, field in ((dict(GOOD[0], isue=1), "isue"), (dict(GOOD[0], issue="7"), "issue"), (dict(GOOD[0], step="biuld"), "step"),
                           (dict(GOOD[2], lint={"commands": []}), "lint")):
            data = (json.dumps(GOOD[1]) + "\n" + json.dumps(bad) + "\n").encode()
            rc, _, err = self.call("append", "cards", data=data)
            self.assertEqual(rc, 2, f"append cards of {data!r}: {err}")
            self.assertIn(f"line 2 of the card lines to append: field {field}:", err, f"append cards of {data!r}")
            self.assertEqual(self.file("cards"), before, f"append cards of {data!r} changed cards.jsonl")
        rc, out, err = self.call("ask", "lines", "cards")
        self.assertEqual(out.splitlines(), [json.dumps(GOOD[0])], f"the table after the refused appends: {err}")
        rc, _, err = self.call("append", "cards", data=b"not json\n")
        self.assertEqual((rc, "line 1 of the card lines to append: not JSON" in err), (2, True), err)

    def test_takes_a_partial_card_line_and_any_line_of_another_table(self):
        """A card line with only some of its fields is the check's to report, not the append's; and the retried
        lines are not refused, as retry moves lines an older engine wrote (one with a field this schema dropped)."""
        partial = b'{"card":"c3","issue":3,"step":"picked"}\n'
        old = b'{"card":"c4","issue":4,"step":"picked","branchPatch":"x"}\n'
        self.assertEqual(self.call("append", "cards", data=partial)[0], 0)
        self.assertEqual(self.call("append", "retried", data=old)[0], 0)
        self.assertEqual(self.call("append", "cards", data=b"")[0], 0)
        self.assertEqual((self.file("cards"), self.file("retried")), (partial, old))


class Check(Folder):
    def test_relnotes_requires_bullets_or_a_failure_reason(self):
        """Reject misplaced or incomplete notes and failures that could look like successful notes."""
        notes = {"built": ["Show the total."], "decisions": [{"kind": "Default", "text": "Use dollars."}]}
        ok = line("relnotes", sha="abc", releaseNotes=notes)
        failed = line("relnotes", "failed", reason="The diff could not be read.")
        landed = line("landed", sha="abc", product=True, notesMissing="No result.")
        valid = [ok, failed, landed, {**ok, "releaseNotes": {**notes, "decisions": []}}]
        bad = [line("picked", releaseNotes=notes), line("relnotes"), line("relnotes", "failed"),
               {**landed, "notesMissing": " "}, line("picked", notesMissing="No result."),
               {**failed, "releaseNotes": notes}, {**failed, "releaseNotes": None}, {**ok, "result": "other"},
               *[{**ok, "releaseNotes": value} for value in (None, {"built": ["x"]}, {**notes, "built": []},
                                                            {**notes, "decisions": [{"kind": "Default"}]})]]
        data = "\n".join(map(json.dumps, valid + bad)) + "\n"
        rc, out, err = self.call("check", "-", data=data.encode())
        self.assertEqual((rc, err), (0, ""))
        self.assertEqual([int(s.split("\t")[0]) for s in out.splitlines()], list(range(len(valid) + 1, len(valid + bad) + 1)))

    def test_checks_every_fixture_line_from_the_table_and_from_stdin(self):
        """Bug: state.py had no check of a table's lines. state.py check prints each refused fixture line (line, field,
        kind) and exits 1 on a bad one; check - (the engine's reccheck(), lib/records.sh) prints the same lines of the
        same text on stdin and exits 0. Bug it catches: the stdin form numbered or read its lines otherwise than the
        table, so the engine set aside or skipped other lines than the check names."""
        texts = fixtures()
        data = "".join(t + "\n" for t in texts)
        with open(os.path.join(self.folder, "cards.jsonl"), "w", encoding="utf-8") as f:
            f.write(data)
        rc, out, err = self.call("check", "cards")
        got = out.splitlines()
        self.assertEqual(self.call("check", "-", data=data.encode()), (0, out, ""), f"state.py check - of {len(texts)} fixture lines")
        refused = {int(x.split("\t")[0]) for x in got}
        self.assertFalse(refused & set(range(1, len(GOOD) + 1)), f"the check refused a GOOD fixture line: {got[:3]} {err}")
        # Bug caught: the check takes an EXTRA line the engine never writes (lane 1.5, a field named "") and the asserts
        # below miss it, as they name only some EXTRA lines; or it no longer reads a time or a tip as jq read it.
        extra = set(range(len(texts) - len(EXTRA) + 1, len(texts) + 1))
        self.assertEqual({texts[i - 1] for i in extra - refused}, EXTRATAKEN, "the EXTRA fixture lines the check took")
        # Bug caught: the check takes a generated() line it should refuse (a GOOD line with card left out, or a field
        # of the wrong type), or one on step future; or it refuses one it should take (TAKEN, ONECLI, NULLBAD,
        # FALSEBAD). These follow check.jq for the fields it knew, and schema.py and the line the engine writes for
        # those added after check.jq was removed (buildPrompt).
        gen = generated()
        fut = range(len(GOOD) + len(gen) + 1, len(texts) - len(EXTRA) + 1)
        want = {len(GOOD) + j + 1 for j, (tg, _) in enumerate(gen) if tg not in TAKEN and not tg.endswith(ONECLI) and not (
            tg.startswith("null ") and tg[5:] not in NULLBAD or tg.startswith("false ") and tg[6:] not in FALSEBAD)} | set(fut)
        own = set(range(len(GOOD) + 1, len(GOOD) + len(gen) + 1)) | set(fut)
        tag = {len(GOOD) + j + 1: tg for j, (tg, _) in enumerate(gen)}
        self.assertEqual((sorted(tag.get(i, texts[i - 1]) for i in want - refused), sorted(tag[i] for i in own & refused - want)),
                         ([], []), "the generated() fixture lines the check took though TAKEN, ONECLI, NULLBAD and FALSEBAD refuse them,"
                                   " and those it refused though those lists take them")
        # A review line's scope other than whole, fix or reused (bug: a scope cardreview() never writes, taken by the check).
        scope = texts.index(json.dumps(line("review", scope="partial"))) + 1
        self.assertIn(scope, refused, f"the check tooka review line of scope partial: {texts[scope - 1]}")
        # A valid scope on a line other than review (bug: the check lost the review-step limit).
        scope = texts.index(json.dumps(line("picked", scope="fix"))) + 1
        self.assertIn(scope, refused, f"the check tooka picked line of scope fix: {texts[scope - 1]}")
        # A ping's end time off a warm line (bug: a pingedAt warmping() never writes there, taken by the check).
        ping = texts.index(json.dumps(line("picked", pingedAt=T))) + 1
        self.assertIn(ping, refused, f"the check tooka picked line with pingedAt: {texts[ping - 1]}")
        # portDiff with a scope, or off a review line (bug: a mark cardreview() never writes, taken by the check).
        port = {texts.index(t) + 1 for t in PORTBAD}
        self.assertEqual(port - refused, set(), f"the check tooka bad portDiff fixture line: {[texts[i - 1] for i in sorted(port - refused)]}")
        # A wontfix on a fix line and on a failed build line (bug: a WONT-FIX choice off the build ok line that records
        # it, taken by the check).
        self.assertEqual([t for t in WONTFIXBAD if texts.index(t) + 1 not in refused], [], "the check took a wontfix off a build ok line")
        # willcheck()'s times of -1 and "1" on a build or fix line, and one on a review and a picked line (bug: a time
        # that is no count of seconds, or one off the build or fix line willtimed() puts it on, taken by the check).
        self.assertEqual([t for t in WILLBAD if texts.index(t) + 1 not in refused], [], "the check took a bad willcheck time fixture line")
        # A picked line's dependsOn of the wrong shape, or one off a picked line (bug: a dependsOn the pick never writes,
        # which depsback() would block the card on at its build, taken by the check).
        deps = {texts.index(t) + 1 for t in DEPSBAD}
        self.assertEqual(deps - refused, set(), f"the check tooka bad dependsOn fixture line: {[texts[i - 1] for i in sorted(deps - refused)]}")
        # A build start line's answerAt of the wrong shape, or off that line (bug: times anstimes() never writes taken).
        self.assertEqual([t for t in ANSBAD if texts.index(t) + 1 not in refused], [], "the check took a bad answerAt fixture line")
        # The last three fixture lines carry a lockSec of -1 and of "1" on a picked line, and one on a worktree line:
        # each must be refused (bug: a lockSec off a picked line).
        lock = set(range(len(texts) - 2, len(texts) + 1))
        self.assertEqual(lock - refused, set(), f"the check tooka bad lockSec fixture line: {[texts[i - 1] for i in sorted(lock - refused)]}")
        # The three before them carry a bookSec of -1 and of "1" on a review line, and one on a picked line (bug: a bookSec
        # that is no count of seconds, or one off the review line bookstamp() writes it on, taken by the check).
        book = set(range(len(texts) - 5, len(texts) - 2))
        self.assertEqual(book - refused, set(), f"the check tooka bad bookSec fixture line: {[texts[i - 1] for i in sorted(book - refused)]}")
        # The three before them carry a reloadSec of -1 and of "1" on a start line, and one on a picked line (bug: a
        # reloadSec that is no count of seconds, or one off the start line began() writes it on, taken by the check).
        # GOOD's land start line carries one, which the check may not refuse. Each is refused by its field reloadSec, so a
        # line refused for another field (a start line with no of) cannot stand in for the reloadSec check.
        reload = set(range(len(texts) - 8, len(texts) - 5))
        byreload = {int(x.split("\t")[0]) for x in got if x.split("\t")[1] == "reloadSec"}
        self.assertEqual(reload - byreload, set(), f"the check tooka bad reloadSec fixture line: {[texts[i - 1] for i in sorted(reload - byreload)]}")
        self.assertEqual({x.split("\t")[2] for x in got}, {"unknown", "bad"})
        # Each refused line's kind. Bug caught: a malformed line (lane 1.5, a field of the wrong type) refused as unknown,
        # not bad: quarantine() (lib/views.sh) sets aside only bad lines, so it stayed in the records. Unknown is only a
        # line a newer engine may write: a step or a field this schema does not know (a field named "" is left out here).
        kind = {int(x.split("\t")[0]): x.split("\t")[2] for x in got}
        odd = {len(GOOD) + j + 1 for j, (tg, _) in enumerate(gen) if tg.endswith("=odd") or tg.startswith("odd ")}
        self.assertEqual([tag[i] for i in sorted(odd & refused) if kind[i] != "bad"], [], "the generated() lines of a field of the wrong type refused as other than bad")
        # The same of their copies on step future (in fixtures() order, after the generated() lines) whose odd field's
        # own type refuses its value (a field typed Any is checked by step, and on a step this schema does not know is
        # unknown: kind(), schema.py). Bug caught: a future-step picked line with lane=ODD refused as unknown, so kept.
        futodd = futureodd(texts, gen)
        self.assertIn("picked lane=odd", futodd.values(), "no step future copy of the picked line with lane=ODD")
        self.assertTrue(all(json.loads(texts[i - 1])["step"] == "future" for i in futodd), "the step future fixture lines are not where fixtures() puts them")
        self.assertEqual([f"future {futodd[i]}" for i in sorted(futodd) if kind.get(i) != "bad"], [], "the step future copies of the generated() lines of a field of the wrong type refused as other than bad")
        newer = {json.dumps(line("future")), json.dumps(line("picked", newField=1))}
        self.assertEqual({texts[i - 1]: kind[i] for i in extra & refused if texts[i - 1] in newer}, dict.fromkeys(newer, "unknown"))
        self.assertEqual([texts[i - 1] for i in sorted(extra & refused) if texts[i - 1] not in newer | {json.dumps({"": 1, **GOOD[0]})} and kind[i] != "bad"], [],
                         "the EXTRA fixture lines refused as other than bad")
        self.assertEqual(rc, 1)

    def test_tolerates_a_newer_engines_line_and_refuses_another_table(self):
        """A line only a newer engine writes (a field or a step this schema does not know, #2015) is reported unknown,
        not bad: the check exits 0. A table of no card lines has no schema to check by."""
        with open(os.path.join(self.folder, "cards.jsonl"), "w", encoding="utf-8") as f:
            f.write(json.dumps(line("picked", newField=1)) + "\n" + json.dumps(line("future")) + "\n" + json.dumps(GOOD[0]) + "\n")
        self.assertEqual(self.call("check", "cards"), (0, "1\tnewField\tunknown\n2\tstep\tunknown\n", ""))
        rc, _, err = self.call("check", "samples")
        self.assertEqual(rc, 2)
        self.assertIn("check reads the card lines (cards, retried) alone: samples", err)

    def test_refuses_a_newer_engines_line_with_a_known_field_of_the_wrong_type(self):
        """Bug: a line of a step only a newer engine knows was unknown whatever its known fields held, so sec "9" was
        kept unread and state.py check exited 0. Such a line is bad (the quarantine sets it aside).
        Bug: the check named the step as the field that broke it, which the Board shows, and not sec."""
        texts = [json.dumps(line("future", sec="9")), json.dumps(line("future", sec=9))]
        with open(os.path.join(self.folder, "cards.jsonl"), "w", encoding="utf-8") as f:
            f.write("".join(t + "\n" for t in texts))
        self.assertEqual(self.call("check", "cards"), (1, "1\tsec\tbad\n2\tstep\tunknown\n", ""), f"state.py check of {texts}")

    def test_an_older_engine_leaves_the_land_and_fit_lines(self):
        """Bug caught: the fit line's kind went in the push failure's field kind, which the engine before the land and
        fit lines types as check or transport alone: that engine's check read `fit ok clean` as bad, and the quarantine
        moved it out of the card records. That engine's schema here: no land or fit step, no fitKind, kind as it was.
        Each land and fit line of GOOD is unknown to it (left for a newer reader), not bad."""
        older = {k: v for k, v in schema.FIELDS.items() if k != "fitKind"}
        older["kind"] = schema.Annotated[schema.Literal["check", "transport"], schema.ALT]
        texts = [json.dumps(x) for x in GOOD if x["step"] in ("land", "fit")]
        self.assertGreaterEqual(len(texts), 2, "GOOD has no land or no fit line")
        with mock.patch.object(schema, "STEPS", tuple(s for s in schema.STEPS if s not in ("land", "fit"))), \
                mock.patch.object(schema, "FIELDS", older):
            self.assertEqual([schema.kind(json.loads(t)) for t in texts], ["unknown"] * len(texts), f"an older engine's kind of {texts}")

    def test_checks_stdin_with_no_database_and_odd_lines(self):
        """check - reads its card lines from stdin alone (reccheck(), lib/records.sh: the copies the engine checks are no
        table). Bugs it catches: it made or read the folder's database; an empty stdin gave a line; a last line with no
        newline was not checked, or a newline at the end counted as an empty line; a blank line or bytes that are not
        UTF-8 were skipped, not refused as not JSON, so the numbers of the lines after them moved; or a bad line made it
        exit 1, which the engine reads as a check that did not run."""
        self.assertEqual(self.call("check", "-", data=b""), (0, "", ""), "state.py check - of no stdin")
        good, bad = json.dumps(GOOD[0]), json.dumps(line("future", sec="9"))
        data = f"{good}\n\n\xff\n{bad}\n{good}\n{bad}".encode("latin-1")
        self.assertEqual(self.call("check", "-", data=data),
                         (0, "2\t(not JSON)\tbad\n3\t(not JSON)\tbad\n4\tsec\tbad\n6\tsec\tbad\n", ""), f"state.py check - of {data!r}")
        self.assertEqual(self.call("check", "-", data=(good + "\n").encode()), (0, "", ""), "state.py check - of one good line")
        self.assertEqual(os.listdir(self.folder), [], "state.py check - made a file in the state folder")

    def test_requires_booleans_for_resume_flags(self):
        """Bug: generated() checks null, false, and a dict across schema fields, not True or scalar lookalikes.
        resumedFix, resumeLost, and resumedEmpty must accept True and reject "yes" and 1 as bad (not unknown) across
        state.py check -, schema.refused(), and schema.load()."""
        for step, field in (("fix", "resumedFix"), ("fix", "resumeLost"), ("build", "resumedEmpty")):
            good = line(step, **{field: True})
            self.assertEqual(self.call("check", "-", data=(json.dumps(good) + "\n").encode()), (0, "", ""), f"check - {field}=True")
            self.assertIs(getattr(schema.load(good), field), True, f"schema.load {field}=True")
            self.assertIsNone(schema.refused(good), f"schema.refused {field}=True")
            for bad_val in ("yes", 1):
                bad = line(step, **{field: bad_val})
                self.assertEqual(self.call("check", "-", data=(json.dumps(bad) + "\n").encode()),
                                 (0, f"1\t{field}\tbad\n", ""), f"check - {field}={bad_val!r}")
                msg = schema.refused(bad)
                self.assertIsNotNone(msg, f"schema.refused {field}={bad_val!r}")
                self.assertIn(field, msg, f"schema.refused {field}={bad_val!r}")
                with self.assertRaises(schema.SchemaError, msg=f"schema.load {field}={bad_val!r}") as err:
                    schema.load(bad)
                self.assertEqual(err.exception.field, field, f"schema.load {field}={bad_val!r}")


class Declined(Folder):
    def test_answers_a_cards_declines_alone_on_issue_0_and_refuses_a_bad_ask(self):
        """`ask declined` on a card with no issue (0): the card's lines alone, not those of the other no-issue cards of
        the repo (issue 0 is no issue to share). A missing list is no line; an issue that is not a number, or a
        missing argument, is refused, named. Bug caught: the issue part matched issue 0, and a no-issue card's judge
        was given every no-issue card's declines."""
        self.assertEqual(self.call("ask", "declined", "c1", "0", "r"), (0, "", ""))
        mine, other = json.dumps({"card": "c1", "issue": 0, "repo": "r"}), json.dumps({"card": "c2", "issue": 0, "repo": "r"})
        self.assertEqual(self.call("append", "declined", data=f"{other}\n{mine}\nnot json\n".encode())[0], 0)
        self.assertEqual(self.call("ask", "declined", "c1", "0", "r"), (0, mine + "\n", ""))
        for bad in (("c1", "x", "r"), ("c1", "-1", "r"), ("c1", "0")):
            rc, _, err = self.call("ask", "declined", *bad)
            self.assertEqual(rc, 2, f"ask declined {bad}")
            self.assertIn(" ".join(bad), err, f"ask declined {bad}")


class Daemon(Folder):
    """daemon.request() in this process, on one end of a socket pair, with the daemon's state as start() makes it
    before its first request (each case calls start(), after the modules it registers); that state, the environment
    and sys.stdout and sys.stderr are put back after each case."""
    def setUp(self):
        super().setUp()
        for p in (mock.patch.object(daemon, "REQ", None), mock.patch.object(state, "DAEMON", None),
                  mock.patch.object(state.tables, "MEMLOCK", state.tables.MEMLOCK), mock.patch.object(state.tables, "NEWLOCK", state.tables.NEWLOCK),
                  mock.patch.dict(state.MEMS, clear=True), mock.patch.dict(os.environ), mock.patch.dict(daemon.MODULES),
                  mock.patch.object(sys, "stdout", sys.stdout), mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(lambda: [e[0].close() for e in state.MEMS.values() if e[0]])

    def rpc(self, *fs):
        """The daemon's answer to the call of frames fs: (exit, stdout, stderr)."""
        return rpchelp.rpc(daemon, *fs)

    def call_of(self, *args, module=None, data=None):
        """The frames of a call of args in this case's folder: 'M' <module> first when module is given, stdin when
        data is."""
        fs = ([(b"M", module)] if module is not None else []) + [(b"F", self.folder.encode())]
        fs += [(b"A", a.encode()) for a in args] + [(b"D", b"")]
        return fs + ([(b"I", data), (b"E", b"")] if data is not None else [])

    def test_dispatches_to_state_with_or_without_the_module_frame(self):
        """Bug caught: the daemon moved out of state.py answers state's calls otherwise than state.py --daemon did. A
        call with no 'M' frame (the stdb_rpc client's) and one that names the module state both reach state.main(),
        stdin and all, and commit the same on-disk rows a standalone reader sees."""
        daemon.start()
        self.assertEqual(self.rpc(*self.call_of("append", "samples", data=b'{"x":1}\n')), (0, "", ""))
        self.assertEqual(self.rpc(*self.call_of("ask", "lines", "samples", module=b"state")), (0, '{"x":1}\n', ""))
        self.assertEqual(self.file("samples"), b'{"x":1}\n')
        with contextlib.closing(state.connect(self.folder)) as db:
            self.assertEqual(db.execute("SELECT line FROM samples").fetchone(), ('{"x":1}',))
        rc, _, err = self.rpc(*self.call_of("ask", "-o", "rel", "lines", "samples"))
        self.assertEqual(rc, 2, f"ask -o rel through the daemon: {err}")
        self.assertIn("not an absolute path outside /dev and /proc: rel", err)

    def test_daemon_keeps_wal_between_appends_but_reopens_deleted_database(self):
        daemon.start()
        raw = (state.dumps(line("picked")) + "\n").encode()
        self.assertEqual(self.rpc(*self.call_of("append", "cards", data=raw)), (0, "", ""))
        path = os.path.join(self.folder, "state.db")
        self.assertGreater(os.path.getsize(path + "-wal"), 0)
        os.unlink(path)
        self.assertEqual(self.rpc(*self.call_of("ask", "lines", "cards")), (0, raw.decode(), ""))
        with contextlib.closing(state.connect(self.folder)) as db:
            self.assertEqual(db.execute("SELECT card FROM card").fetchall(), [("c1",)])

    def test_progress_cannot_extend_the_total_limit(self):
        """An endless stream of complete heartbeats must stop at five minutes."""
        with mock.patch("socket.socket") as sock, mock.patch.object(daemon, "monotonic") as clock, \
                contextlib.redirect_stderr(io.StringIO()) as err:
            recv = sock.return_value.__enter__.return_value.recv
            recv.side_effect = [daemon.wire((b"H", b""))] * 61
            clock.side_effect = lambda: recv.call_count * 5
            self.assertEqual(daemon.ask("sock", self.folder, "turncards"), 69)
            self.assertIn("timed out", err.getvalue())
            self.assertEqual(clock(), 300)

    def test_record_server_refresh(self):
        """An append must decode only the new line. A rewrite between unchanged edges must drop stale steps."""
        daemon.start()
        ask = self.call_of("cards", "c1", module=b"records")
        edge = state.dumps(line("picked", card="other", reason="x" * state.tables.EDGE)) + "\n"
        first = state.dumps(line("picked")) + "\n"
        last = state.dumps(line("landed")) + "\n"
        initial = (edge + first + edge).encode()
        self.assertEqual(self.rpc(*self.call_of("rewrite", "cards", data=initial)), (0, "", ""))
        self.assertEqual(self.rpc(*ask), (0, first, ""))
        with mock.patch.object(schema, "load", wraps=schema.load) as decode:
            self.assertEqual(self.rpc(*self.call_of("append", "cards", data=last.encode())), (0, "", ""))
            decode.reset_mock()
            self.assertEqual(self.rpc(*ask), (0, first + last, ""))
            self.assertEqual(decode.call_count, 1)
        replacement = (edge + last + edge + last).encode()
        self.assertEqual(self.rpc(*self.call_of("rewrite", "cards", data=replacement)), (0, "", ""))
        self.assertEqual(self.rpc(*ask), (0, last + last, ""))

    def test_record_server_bad_append(self):
        """A bad append must name the file line and never leave half the batch in memory."""
        daemon.start()
        ask = self.call_of("cards", "c1", module=b"records")
        first = state.dumps(line("picked")) + "\n"
        last = state.dumps(line("landed")) + "\n"
        path = os.path.join(self.folder, state.TABLES["cards"])
        with open(path, "w") as f:
            f.write(first)
        self.assertEqual(self.rpc(*ask), (0, first, ""))
        with open(path, "a") as f:
            f.write(last + "{}\n")
        rc, out, err = self.rpc(*ask)
        self.assertEqual((rc, out), (1, ""))
        self.assertIn(f"{path}: line 3", err)
        with open(path, "w") as f:
            f.write(first + last)
        self.assertEqual(self.rpc(*ask), (0, first + last, ""))

    def test_record_server_history(self):
        """A legacy card without a repo must remain visible in both retried and archived history."""
        daemon.start()
        old = state.dumps(line("blocked")) + "\n"
        os.mkdir(os.path.join(self.folder, "archive"))
        for source in ("retried", "ended"):
            with open(state.pickhist.source_path(self.folder, source), "w") as f:
                f.write(old)
            self.assertEqual(self.rpc(*self.call_of(source, "c1", module=b"records")), (0, old, ""))

    def pick_records(self):
        daemon.start()
        path = os.path.join(self.folder, "cards.jsonl")
        with open(path, "w") as f:
            for row in (line("picked", lane=1), line("landed", issue=21, card="a", followups=[22]),
                        line("landed", issue=22, card="b", followups=[23])):
                print(state.dumps(row), file=f)
        with open(os.path.join(self.folder, "retried.jsonl"), "w") as f:
            print(state.dumps(line("picked", issue=7, card="old")), file=f)
        with open(os.path.join(self.folder, "landed.tsv"), "w") as f:
            print("archived\t2", file=f)
        return path

    def pick_request(self):
        def issue(n, **fields):
            return {"number": n, "authorAssociation": "OWNER", "labels": [], "createdAt": T, **fields}

        ctl = {"order": [8, "part"], "now": [9, "now"], "held": [6], "cap": 3, "lanes": [[], ["test"], []]}
        entries = [{"id": "held", "held": True}, {"id": "review", "label": "Review follow-up of #24", "parent": 24},
                   {"id": "part", "label": "Split part of #24", "parent": 24}, {"id": "now", "file": "t"},
                   {"id": "test", "file": "t"}]
        issues = [issue(2), issue(4), issue(3), issue(6), issue(7), issue(8), issue(9), issue(10, body="Depends on: #6"),
                  issue(23, parts=[{"number": 24}]), issue(24, createdAt="2000-01-01T00:00:00Z")]
        opts = {"ctl": ctl, "entries": entries, "issues": issues, "reds": [{"sha": "fix", "cases": [{"case": "x"}]}],
                "own": ["c1"], "live": {"c1": {"waits": {"on": "old-7"}}}, "release": None, "mode": "",
                "now": 0, "nowMax": 3, "cap0": 3, "lmax": 100, "sh": 1, "fu": "follow-up", "prio": ["P1", "P2"],
                "area": "area:", "np": [], "guarded": [], "ow": [], "built": "built", "nobenefit": "benefit",
                "shuts": [], "off": [], "far": {}, "parents": {"24": ""}}

        def ask(**changes):
            data = json.dumps({**opts, **changes}).encode()
            rc, out, err = self.rpc(*self.call_of("upnext", module=b"records", data=data))
            self.assertEqual((rc, err), (0, ""), err)
            answer = json.loads(out)
            return {x["id"]: x.get("lane") for x in answer["ready"]}, {x["id"]: x for x in answer["waiting"]}

        return opts, ask

    def test_record_server_pick_order(self):
        """A separate issue queue missed urgent retries, now entries, repair priority and changes after a pick."""
        path = self.pick_records()
        opts, ask = self.pick_request()
        ctl, entries = opts["ctl"], opts["entries"]
        # A push already on the remote and a document-only failure must not take the repair slot.
        stale = [{"sha": "sent", "push": {"check": "push"}, "cases": []},
                 {"sha": "doc", "cases": [{"file": "readme.md", "case": "doc"}]}]
        ready, waits = ask(reds=stale + opts["reds"], pushed=["sent"])
        self.assertEqual(list(ready), ["fix", 7, "now", 9, 8, "part", "test", 24, 4, 3])
        self.assertEqual((ready["test"], ready[4], ready[9]), (2, 3, None))
        self.assertEqual({k: x["reason"] for k, x in waits.items()},
                         {6: "held", "held": "held", 10: "dependencies", "review": "dependencies"})
        self.assertEqual((waits[10]["waitsFor"], waits["review"]["waitsFor"]), ([6], ["part"]))
        # A follow-up of a follow-up leads to the umbrella's part and its no-issue cards.
        ready, waits = ask(only=[21])
        self.assertEqual(list(ready), ["part", 24])
        self.assertEqual((waits[7]["reason"], waits["fix"]["reason"]), ("--only", "--only"))
        ready, waits = ask(release={"issues": [4], "cards": ["part"]})
        self.assertEqual(list(ready), ["fix", "part", 4])
        self.assertEqual((waits[9]["reason"], waits["now"]["reason"]), ("release limit", "release limit"))
        # A failed release lifts an owner pause for its fixes alone, never a sign-in hold.
        paused = {**ctl, "mode": "pause"}
        fixes = {"release": {"issues": [4], "cards": ["part"]}, "releaseRun": {"state": "failed", "ended": T}}
        ready, waits = ask(ctl=paused, **fixes)
        self.assertEqual(list(ready), ["part", 4])
        self.assertEqual(waits["fix"]["reason"], "paused")
        self.assertEqual(ask(ctl={**paused, "signin": "login"}, **fixes)[1][4]["reason"], "paused")
        # A red commit still precedes now when a busy repair prevents a beyond-cap pick.
        busy = [{"sha": "busy", "card": "c1"}, *opts["reds"]]
        self.assertEqual(list(ask(reds=busy)[0])[:3], [7, "fix", "now"])
        # A held lane leaves the test lane free. Lending must wait for the last test to leave.
        narrow = {**ctl, "cap": 2, "lanes": [[], ["test"]], "laneLend": True, "now": []}
        ready, waits = ask(ctl=narrow)
        self.assertEqual(list(ready), ["now", "test", 7])
        self.assertEqual(waits[4]["reason"], "no free lane")
        self.assertEqual(ask(ctl=narrow, entries=[])[0][4], 2)
        # No issue lane is free, but now can start the urgent retry without one.
        self.assertEqual(list(ask(ctl={**narrow, "now": [7]})[0]), [7, "now", "test"])
        # At the cap, only the repair, urgent retry and now list can go past it.
        full = {**ctl, "cap": 1}
        ready, waits = ask(ctl=full)
        self.assertEqual(list(ready), ["fix", 7, "now", 9])
        self.assertEqual(waits[4]["reason"], "no free slot")
        repair = {"id": "repair", "file": "t", "title": "Fix t on main", "foreman": True}
        ready, waits = ask(ctl=full, reds=[], entries=[*entries, repair],
                           release={"issues": [7, 9], "cards": ["now", "test"]},
                           live={"c1": {**opts["live"]["c1"], "mainWait": {"cases": ["t: case"]}}})
        self.assertEqual(list(ready), ["repair", 7, "now", 9])
        self.assertEqual(waits["test"]["reason"], "no free slot")
        quiet = {**ctl, "rules": {"quiet": "22:00-06:00"}}
        ready, waits = ask(ctl=quiet)
        self.assertEqual((ready, waits[4]["reason"]), ({}, "paused by quiet hours (until 06:00 UTC)"))
        self.assertIn(4, ask(ctl=quiet, now=21600)[0])
        with open(path, "a") as f:
            print(state.dumps(line("picked", card="new", issue=4)), file=f)
            print(state.dumps(line("picked", card="beyond", issue=30, beyond="control now")), file=f)
        self.assertNotIn(4, ask()[0])
        self.assertEqual(list(ask(ctl=full, nowMax=1, own=["c1", "beyond"])[0]), ["fix", 7])
        self.assertEqual(list(ask(mode="retried")[0]), [7])

    def test_record_server_turn(self):
        """An ended card must not occupy a slot or demand a pick. A split and an adopted card can still do both."""
        daemon.start()
        split = next(x for x in GOOD if x["step"] == "split")
        paid = line("build", repo="r", time="2026-11-01T00:00:00Z", model="claude-opus-5-5",
                    usage={"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 50000})
        rows = [
            line("picked", lane=2), line("worktree", pid=21, started="old"),
            line("picked", card="blocked", issue=2, lane=1), line("blocked", card="blocked", issue=2),
            line("picked", card="split", issue=3, lane=3),
            line("start", card="split", issue=3, of="split", pid=31, started="then"),
            dict(split, card="split", issue=3),
            line("worktree", card="filing", issue=4, pid=41, started="past"),
            line("landed", card="filing", issue=4, sha="aaa", filing=True),
            line("picked", card="done", issue=5), line("landed", card="done", issue=5, sha="bbb"),
            line("push", card="done", sha="bbb"), line("push", "fail", card="filing", kind="check",
                                                       sha="bbb", reason="ran all: test"),
            line("worktree", pid=22, started="adopted"), paid, line("start", of="test"),
        ]
        os.mkdir(os.path.join(self.folder, "archive"))
        for name, records in (("cards.jsonl", rows), ("archive/ended.jsonl", [line("closed", card="archive")]),
                              ("retried.jsonl", [dict(paid, card="old", issue=6), line("blocked", card="old", issue=6)])):
            with open(os.path.join(self.folder, name), "w") as f:
                for row in records:
                    print(state.dumps(row), file=f)

        def ask(q, *args, data=None):
            payload = None if data is None else json.dumps(data).encode()
            rc, out, err = self.rpc(*self.call_of(q, *args, module=b"records", data=payload))
            self.assertEqual((rc, err), (0, ""), q + ": " + err)
            return out.splitlines()

        live = {"c1": {"waits": {"on": "r-7"}, "mainWait": {"cases": ["x"]}},
                "blocked": {"waits": {"on": "r-9"}}, "split": {"waits": {"on": "done"}}}
        reds = [{"card": "c1", "sha": "busy"}, {"card": "archive", "sha": "past", "cases": [{"case": "x"}]},
                {"sha": "other", "cases": [{"case": "y"}]}, {"sha": "fix", "cases": [{"case": "x"}]}]
        entries = {"cards": [{"id": "wait", "ovlDeps": ["done", "blocked", "old", 1, 2, 3, 8]}]}
        cases = [
            ("revive", (), None, ["c1\t1\t22\tadopted\ttest\tfalse", "split\t3\t31\tthen\tsplit\ttrue"]),
            ("revivefiling", (), None, ["filing\t4\t41\tpast"]),
            ("filingopen", ("filing",), None, ["true"]),
            ("cardsother", (), None, ["c1\t1\t22\tadopted", "split\t3\t31\tthen"]),
            ("owed", (), None, [f"{T} done 5 bbb"]),
            ("checkheld", ("bbb", "ran ", "all: ", "true", "true", ""), None, ["true"]),
            ("checkheld", ("bbb", "ran ", "all: ", "true", "false", ""), None, ["false"]),
            ("urgent", ("null",), live, ["[7]"]),
            ("urgent", ("[9]",), live, []),
            ("redfix", ("c1",), [{"reds": reds}, live], ["fix"]),
            ("ovlended", (), [entries, [{"number": i} for i in (1, 2, 3)]],
             ["wait\tblocked", "wait\told", "wait\t2", "wait\t8"]),
        ]
        for q, args, data, expected in cases:
            with self.subTest(question=q, args=args):
                self.assertEqual(ask(q, *args, data=data), expected)
        opened = [json.loads(x) for x in ask("turncards")]
        self.assertEqual([(x["card"], x["step"], x.get("of"), x["pid"]) for x in opened],
                         [("c1", "start", "test", 22), ("split", "split", None, 31)])
        spend, = ask("dayspent", "r", "1793491200", "1793577600", data={})
        self.assertEqual(json.loads(spend), {"usd": 2, "unpriced": 0})

    def test_refuses_a_module_it_does_not_serve(self):
        """Bug caught: a call that names a module no card has added yet (or an empty name) runs as a state call, or
        hangs; the daemon refuses it with 2 at its 'M' frame, before it reads one more, names the module and the ones
        it serves, and writes nothing. Only the 'M' frame is sent: a socket closed with frames left unread is reset,
        and its answer lost."""
        daemon.start()
        for name in (b"routes", b""):
            rc, out, err = self.rpc((b"M", name))
            self.assertEqual((rc, out), (2, ""), f"module {name!r}: {err}")
            self.assertIn(f"the daemon serves no module {name.decode()!r}, only: claim control records snapshot state views", err)
        self.assertEqual(os.listdir(self.folder), [])

    def test_serves_a_module_a_later_card_registers(self):
        """Bug caught: a module can only be served by changing the daemon. One register() call, before start(), adds
        it: start() runs its setup() once, as it does state's, its calls reach its run(), with stdin when its reads()
        asks for it, and state's calls still reach state."""
        setups = []

        def run(folder, args):
            print(folder, *args, daemon.stdin().decode().strip(), *setups)
            return 7
        daemon.register("echo", run, lambda args: args == ["in"], lambda: setups.append("set"))
        daemon.start()
        self.assertEqual((setups, state.DAEMON), (["set"], daemon), "start() did not run each module's setup once")
        self.assertEqual(self.rpc(*self.call_of("in", module=b"echo", data=b"hi")), (7, f"{self.folder} in hi set\n", ""))
        self.assertEqual(self.rpc(*self.call_of("ask", "lines", "samples")), (0, "", ""))

    def test_gives_stderr_as_it_is_written(self):
        """Bug caught: the daemon kept a call's stderr until the call ended, so a snapshot it built gave its notice
        that it is made from the whole card records only after the slow work it warns of (#282). The module writes a
        line, then waits until the caller has read it: the caller must get it in 'R' frames while the call still runs
        (a socket timeout of 10 s fails the case in place of a hang)."""
        go = threading.Event()

        def run(folder, args):
            print("conveyor: a notice", file=sys.stderr)
            return 0 if go.wait(10) else 1
        daemon.register("live", run)
        daemon.start()
        a, b = socket.socketpair()
        t = threading.Thread(target=daemon.request, args=(b,))
        t.start()
        try:
            with a, a.makefile("rb") as f:
                a.settimeout(10)
                a.sendall(rpchelp.frames(*self.call_of(module=b"live")))
                got = b""
                while got != b"conveyor: a notice\n":
                    head = f.read(5)
                    self.assertEqual(head[:1], b"R", f"a frame other than stderr came while the call ran, after {got!r}: {head!r}")
                    got += f.read(struct.unpack(">I", head[1:])[0])
                go.set()
                self.assertEqual(rpchelp.answer(f.read()), (0, "", ""))
        finally:
            go.set()
            t.join()

    def test_serve_keeps_running_after_py39_socket_timeout(self):
        """Bug caught: on Python 3.9 and older, socket.timeout is not TimeoutError, so accept() timing out after 5 s
        with no request left serve() uncaught and removed the socket. With socket.timeout not a TimeoutError, serve()
        keeps accepting connections and exits cleanly when its parent pid changes."""
        class Py39Timeout(OSError):
            pass

        sock_path = os.path.join(self.folder, "d.sock")
        a, b = socket.socketpair()
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        timeouts = []
        calls = 0

        class FakeServer:
            def bind(self, p):
                with open(p, "w"):
                    pass

            def listen(self, n):
                pass

            def settimeout(self, t):
                timeouts.append(t)

            def accept(self):
                nonlocal calls
                calls += 1
                if calls == 1:
                    raise Py39Timeout("timed out")
                return b, ""

            def close(self):
                pass

        ppids = iter([100, 100, 1])
        ready = io.StringIO()
        a.sendall(rpchelp.frames(*self.call_of("cards", "c1", module=b"records")))
        with mock.patch.object(socket, "timeout", Py39Timeout), \
             mock.patch.object(socket, "socket", return_value=FakeServer()), \
             mock.patch.object(os, "getppid", side_effect=lambda: next(ppids)), \
             mock.patch("signal.signal"), \
             mock.patch.object(sys, "__stdout__", ready):
            daemon.serve(sock_path, parent=100)
        with a.makefile("rb") as f:
            a.settimeout(10)
            self.assertEqual(rpchelp.answer(f.read()), (0, "", ""))
        self.assertEqual(timeouts, [5])
        self.assertEqual(calls, 2)
        self.assertEqual(ready.getvalue(), "ready\n")
        self.assertFalse(os.path.exists(sock_path))


class Load(unittest.TestCase):
    def test_keeps_unknown_fields_and_steps_and_refuses_a_wrong_type(self):
        """#2015: a newer engine's field and step are kept as they are; a known field of the wrong type, even on a step
        this schema does not know, raises SchemaError naming that field."""
        r = schema.load(line("future", newField={"a": 1}, **{"class": "x"}))
        self.assertEqual((r.step, r.class_, r.extra), ("future", "x", {"newField": {"a": 1}}))
        self.assertIs(schema.load(GOOD[0]).sec, schema.ABSENT)
        for bad, field in ((line("future", sec="9"), "sec"), (line("picked", issue="1"), "issue"), (line("landed", lint=[]), "lint"), ([], "(not an object)")):
            with self.assertRaises(schema.SchemaError, msg=f"load({bad!r})") as e:
                schema.load(bad)
            self.assertEqual(e.exception.field, field, f"load({bad!r})")

    def test_reads_the_control_record(self):
        """The seed's control record reads whole; a key a newer engine added is kept; a known key of the wrong type
        raises SchemaError naming it."""
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            seed = json.load(f)
        del seed["defaults"]  # Only the control seed goes into the record.
        # Catch new defaults that fall into extra unchecked, as guard5h once did.
        c = schema.load_control(seed)
        self.assertEqual(c.extra, {})
        for k, value in seed.items():
            with self.subTest(key=k):
                self.assertEqual(getattr(c, k), value)
                with self.assertRaises(schema.SchemaError) as error:
                    # No control field accepts a list containing null.
                    schema.load_control({**seed, k: [None]})
                self.assertEqual(error.exception.field, k)

        c = schema.load_control({**seed, "laterKey": 1})
        self.assertEqual((c.mode, c.held, c.extra), (seed["mode"], seed["held"], {"laterKey": 1}))
        # Bug: guard5h went into extra, so even a text threshold passed the schema check.
        for k, v in (("mode", "running"), ("cap", "6"), ("guard5h", "80"), ("held", ["7"]), ("model", {"effort": "high"}), ("judgeLight", {"effort": "low"})):
            with self.assertRaises(schema.SchemaError, msg=f"load_control of {k}: {v!r}") as e:
                schema.load_control({**seed, k: v})
            self.assertEqual(e.exception.field, k)

    def test_reads_the_control_records_objects_by_their_fields(self):
        """Bug: rules, cards, startHeld, released, onboarded, suiteMachine and preset were read as any
        object, so a setting of the wrong type inside one (rules.push "yes", which ctlcheck() refuses) read as good. Each
        of their shapes ctlcheck() accepts still reads, and a rule a newer engine added is kept."""
        with open(os.path.join(CONVEYOR, "lib", "control-defaults.json"), encoding="utf-8") as f:
            seed = json.load(f)
        choice = {"model": "m", "effort": "high"}
        good = {**seed, "rules": {**seed["rules"], "laterRule": 1}, "cards": {"7": {"builder": {"model": "m"}, "judge": choice}},
                "startHeld": [{"from": 1, "to": 2}, {"from": 3, "to": None}], "released": {"7": "t", "8": {"at": "t", "sum": "0" * 64}},
                "onboarded": {"at": "t", "rules": ["push"]},
                "preset": {"at": "t", "id": "p", "set": {}, "version": 1, "was": None}}
        for machine in ({"kind": "local"}, {"kind": "devbox", "idleStop": "1h", "size": "s", "tag": "t", "box": "b"},
                        {"kind": "ssh", "dir": "~/x", "target": "h"}):
            self.assertEqual(schema.load_control({**good, "suiteMachine": machine}).suiteMachine, machine)
        # Bug: load_control() took the rules but dropped the rule a newer engine added.
        self.assertEqual(schema.load_control(good).rules, good["rules"], "load_control dropped rules.laterRule")
        for k, v in (("rules", {**seed["rules"], "push": "yes"}), ("rules", {"serena": ["lint"]}), ("cards", {"7": {"builder": {"model": 1}}}),
                     ("cards", {"7": {"tester": choice}}), ("startHeld", [{"from": "1", "to": None}]), ("released", {"7": 5}),
                     ("released", {"7": {"at": "t"}}), ("onboarded", {"at": 1, "rules": []}),
                     ("suiteMachine", {"kind": "cloud"}),
                     ("suiteMachine", {"kind": "ssh", "dir": "~/x"}), ("preset", {"at": "t", "id": "p", "set": {}, "version": "1"})):
            with self.assertRaises(schema.SchemaError, msg=f"load_control of {k}: {v!r}") as e:
                schema.load_control({**good, k: v})
            self.assertEqual(e.exception.field, k, f"load_control of {k}: {v!r}")

    def test_reads_a_union_in_a_types_text_with_no_uniontype(self):
        """Bug: jsontype.py imported types.UnionType and read the `X | Y` of its types with Python's own `|`, both of
        Python 3.10, so on the older Python 3 the engine runs on (lib/records.sh) state.py append cards failed at the
        import. A copy of jsontype.py loaded with no types.UnionType reads `X | Y` in a field's text as Union[X, Y]."""
        import types
        import typing
        from importlib.util import module_from_spec, spec_from_file_location
        kept = vars(types).get("UnionType")
        name = "jsontype_no_uniontype"
        self.addCleanup(sys.modules.pop, name, None)
        try:
            if kept is not None:
                del types.UnionType
            loader = spec_from_file_location(name, os.path.join(CONVEYOR, "pylib", "jsontype.py"))
            assert loader and loader.loader
            jt = module_from_spec(loader)
            sys.modules[name] = jt
            loader.loader.exec_module(jt)
        finally:
            if kept is not None:
                types.UnionType = kept
        shape = type("Probe", (jt.Shape,), {"__module__": name, "__annotations__": {"n": "float | None", "m": "dict[str, str | list[float]]"}})
        (_, n, *_), (_, m, *_) = jt.spec(shape)
        self.assertIs(typing.get_origin(n), typing.Union)
        self.assertEqual([jt.conform(n, v) for v in (1, None, "1")], [True, True, False])
        self.assertEqual([jt.conform(m, v) for v in ({"a": "b", "c": [1]}, {"a": 1})], [True, False])
        self.assertTrue(jt.shaped(shape, {"n": None, "m": {}}))
        # Bug: schema.py or controlrecord.py (what state.py append cards imports) lost its postponed annotations, so
        # on Python 3.9 their `X | Y` fields fail at the import; on a newer Python only text annotations show that.
        from dataclasses import fields, is_dataclass
        record = importlib.import_module("pylib.controlrecord")
        for mod in (schema, record):
            shapes = [c for c in vars(mod).values() if is_dataclass(c) and c.__module__ == mod.__name__]
            self.assertTrue(shapes, f"{mod.__name__} has no Shape")
            for c in shapes:
                for f in fields(c):
                    self.assertIsInstance(f.type, str, f"{mod.__name__}.{c.__name__}.{f.name}: its type is no text")
                self.assertEqual(len(jt.spec(c)), len([f for f in fields(c) if not f.metadata.get("extra")]), c.__name__)


class SyncFolder(unittest.TestCase):
    def test_folder_and_its_entry(self):
        # Self-heals entry hfcf9bc5370fa. Bug it catches: `state.py sync` took a regular file alone, so block()'s new
        # kept/<card> folder could not be synced, and its entry in kept/ was lost in a power cut. A folder flushes
        # itself, then the folder it is in.
        with tempfile.TemporaryDirectory() as t:
            k = os.path.join(t, "kept", "c7")
            os.makedirs(k)
            seen = []
            with mock.patch.object(state.tables, "flushed", side_effect=lambda fd: seen.append(os.fstat(fd).st_ino)):
                self.assertEqual(state.tables.syncfile(k), 0)
            self.assertEqual(seen, [os.stat(k).st_ino, os.stat(os.path.dirname(k)).st_ino])


if __name__ == "__main__":
    unittest.main()
