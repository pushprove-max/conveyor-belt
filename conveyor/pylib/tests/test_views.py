# SPDX-License-Identifier: Apache-2.0
"""The views of the card records (pylib/views.py): what each view gives of the card lines, as jq -c writes it, a wrong
type on a known field refused by name, a newer engine's field and step kept (#2015), and the daemon's module views.
Run by conveyor/unit/unit.sh when pylib/views.py or a module named below changes (PYTHONPATH=conveyor python3 -S -m
unittest), or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_views.py. The engine's calls
of them (pyview(), lib/records.sh) are conveyor/tests/pyviews.test.sh's."""
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/schema.py
# unit: conveyor/pylib/rowsview.py
# unit: conveyor/pylib/snapshot/track.py
# unit: conveyor/pylib/cardruns.py
# unit: conveyor/pylib/tests/rpchelp.py
import contextlib
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
views = importlib.import_module("pylib.views")
daemon = importlib.import_module("pylib.daemon")
track = importlib.import_module("pylib.snapshot.track")
rpchelp = importlib.import_module("pylib.tests.rpchelp")
jqv = importlib.import_module("pylib.snapshot.jqv")
snapfix = importlib.import_module("pylib.tests.snapfix")
jq, source = snapfix.jq, snapfix.source


def line(step, time="2026-11-01T06:00:00Z", repo="r", **kw):
    return json.dumps({"card": "c1", "issue": 5, "step": step, "time": time, "tokens": {"claude": 0, "codex": 0}, "result": "ok",
                       "sha": "", "reason": "", "repo": repo, **kw}, separators=(",", ":"))


# The args of the view rows after its name: the reviews a card has, then the reasons rows.jq is given.
ROWARGS = ("3", "needs deps:", "needs yes:", "lint yes:", "shut", "owner shut", "engine shut")


def run(*args, data):
    """The view's (exit, stdout, stderr) of the card lines data (text)."""
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = views.run(list(args), data.encode())
    return code, out.getvalue(), err.getvalue()


class Steps(unittest.TestCase):
    def test_each_step_as_jq_writes_it(self):
        """Bug caught: a step spent() prices is left out or written otherwise than SPENTSTEPS writes it: a session or
        review line whole (its key order, numbers as written: 31.70, 1E+2, -0), a blocked line's spent with the line's
        time first, a judge call with sec after its line (one with no sec ran no call), and no other step's line."""
        data = "\n".join([
            line("build", usage={"output": 31.70}).replace("31.7", "31.70"),
            line("picked"),
            line("blocked", spent={"step": "fix", "model": "m", "n": 1e2, "judge": {"sec": 2, "model": "j", "tokens": {"claude": -0}}})
            .replace("100.0", "1e2").replace('"claude":0}}}', '"claude":-0}}}'),
            line("review", judge={"model": "k"}),
            line("fix", judge={"sec": None, "usage": {"output": 1}}),
            "",
        ])
        self.assertEqual(run("steps", data=data), (0, (
            '[{"card":"c1","issue":5,"step":"build","time":"2026-11-01T06:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok",'
            '"sha":"","reason":"","repo":"r","usage":{"output":31.70}},'
            '{"time":"2026-11-01T06:00:00Z","step":"fix","model":"m","n":1E+2,"judge":{"sec":2,"model":"j","tokens":{"claude":-0}}},'
            '{"step":"judge","model":"j","usage":null,"tokens":{"claude":-0},"time":"2026-11-01T06:00:00Z"},'
            + line("review", judge={"model": "k"}) + "," + line("fix", judge={"sec": None, "usage": {"output": 1}}) + ","
            '{"step":"judge","model":null,"usage":{"output":1},"tokens":null,"time":"2026-11-01T06:00:00Z"}]\n'), ""))

    def test_grown_and_fit_judge_calls_are_steps(self):
        """Bug caught: limits missed split checks with a call. Under-threshold splits cost nothing.
        Bug caught (#2942): the judge call of a grown change (growcheck(), lib/slices.sh) and of the fast resolver
        (fitrec(), lib/claim.sh) were no step spent() prices, so the card's dollar limit left them out. A grown or fit
        line with a usage is a step, whole; one with none (a stand-in judge, a fit with no judge call) is not; and
        SPENTSTEPS (lib/records.sh), the jq form, gives the same steps.
        Bug caught (review E2): a grown or fit line whose judge call's usage could not be read (unread) was no step, so
        spent() counted the card's total as whole and priced where a call ran that it could not price."""
        u = {"output": 50000}
        data = "\n".join([line("grown", result="kept", sec=4, model="m", usage=u), line("grown", result="kept"),
                          line("fit", result="failed", fitKind="judge", sec=2, model="m", usage=u),
                          line("fit", result="ok", fitKind="clean", sec=0), line("split", result="kept", sec=3, usage=u),
                          line("grown", result="kept", sec=7, model="m", unread="x"), line("fit", result="ok", fitKind="judge", sec=8, model="m", unread="x"),
                          line("hiddenauthor", result="ok", sec=5, model="m", usage=u),
                          line("hiddenauthor", result="failed", sec=6, model="m", unread="x"),
                          line("hiddenauthor", result="skipped"), line("split", result="kept"), ""])
        code, out, err = run("steps", data=data)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual([[s["step"], s.get("sec")] for s in json.loads(out)],
                         [["grown", 4], ["fit", 2], ["split", 3], ["grown", 7], ["fit", 8], ["hiddenauthor", 5], ["hiddenauthor", 6]])
        records = os.path.join(CONVEYOR, "lib", "records.sh")
        jq = subprocess.run(["bash", "-c", 'eval "$(sed -n "/^SPENTSTEPS=/,/]\'$/p" "$1")"; jq -cs "$SPENTSTEPS"', "_", records],
                            input=data, capture_output=True, text=True, check=True)
        self.assertEqual(jq.stdout, out, "SPENTSTEPS's steps of the split, grown, fit and hiddenauthor lines")

    def test_strings_as_jq_writes_them(self):
        """Bug caught: a string is escaped otherwise than jq -c escapes it: DEL as \\u007f, other text as it is."""
        self.assertEqual(views.enc(["é\x7f\x1f/<\ud800"]), '["é\\u007f\\u001f/<�"]')

    def test_newer_engines_field_and_step_pass(self):
        """#2015: a line with a field this schema does not know is given whole, field and all; a line of a step it does
        not know is no step spent() prices. Neither stops the view."""
        newer = line("build", newerField={"x": [1]})
        self.assertEqual(run("steps", data=newer + "\n" + line("newerstep") + "\n"), (0, f"[{newer}]\n", ""))

    def test_wrong_type_on_a_known_field_is_refused_by_name(self):
        """Bug caught: a known field of the wrong type reads as empty with no word (the bash form's jq), so the card's
        total leaves out what it spent. Each view fails with 1, naming the line and the field, and writes nothing."""
        for bad, field in (('"judge":"x"', "judge"), ('"spent":[1]', "spent"), ('"time":5', "time"), ('"repo":1', "repo")):
            data = line("build") + "\n" + line("build").replace('"repo":"r"', bad if field == "repo" else '"repo":"r",' + bad) + "\n"
            for view in (["steps"], ["issue", "r"], ["day", "r", "1793534400"]):
                code, out, err = run(*view, data=data)
                self.assertEqual((code, out), (1, ""), (view, bad))
                self.assertIn(f"views.py: {view[0]}: line 2 of the card lines: field {field}: ", err, (view, bad))

    def test_a_line_that_is_not_an_object_is_refused(self):
        """Bug caught: a line that is not JSON, or not one object, is skipped with no word: the view fails naming it."""
        for bad in ("{", "[1]", "NaN"):
            code, out, err = run("steps", data=line("build") + "\n\n" + bad + "\n")
            self.assertEqual((code, out), (1, ""), bad)
            self.assertIn("views.py: steps: line 3 of the card lines: ", err, bad)

    def test_no_lines_and_a_wrong_call(self):
        """Bug caught: no lines give no array (cardsteps of a card with none), or a view not known, or one with the
        wrong count of args, is read as another."""
        self.assertEqual(run("steps", data=""), (0, "[]\n", ""))
        self.assertEqual(run("issue", "r", data="\n"), (0, "[]\n", ""))
        self.assertEqual(run("rows", *ROWARGS, data=""), (0, "[]\n", ""))
        self.assertEqual(run("health", data="\n"), (0, "", ""))
        for args in ((), ("nosuch",), ("issue",), ("day", "r"), ("rows", *ROWARGS[:6]), ("rows", *ROWARGS, "/s", "x"), ("health", "x")):
            code, out, err = run(*args, data="")
            self.assertEqual((code, out), (2, ""), args)
            self.assertIn("views.py: usage:", err)


class Rows(unittest.TestCase):
    def test_manual_picks_cost_money_without_opening_a_card(self):
        """The first press lost its cost and later presses left an open, eventually stuck card."""
        server = importlib.import_module("pylib.recordserver")
        snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
        snapcost = importlib.import_module("pylib.snapshot.snapcost")
        data = "\n".join([line("seats", card="seats-5", time=f"2026-11-10T10:0{n}:00Z", usage={"output": n}, sec=2)
                          for n in (1, 2)] + [line("picked"), line("seats", usage={"output": 3}, sec=1)]) + "\n"
        lines = views.records(data.encode())
        rows = views.rows(lines, *ROWARGS)
        args = [a for k, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:]) for a in ("--arg", k, v)]
        self.assertEqual(rows, json.loads(jq(source("jq/rows.jq"), list(map(json.loads, data.splitlines())), "--argjson", "max", ROWARGS[0], *args)))
        snap = snapdefs.Snap(snapfix.inputs(rows, []))
        self.assertEqual([s["usage"]["output"] for s in snapcost.steps(snap)], [1, 2])
        self.assertEqual([c["card"] for c in snap.c], ["c1"])
        self.assertEqual([r["card"] for r in views.health(lines)], ["c1", "c1"])
        with tempfile.TemporaryDirectory() as folder, contextlib.redirect_stdout(io.StringIO()) as out:
            snapfix.write(os.path.join(folder, "cards.jsonl"), data)
            server.answer(folder, {}, ["turncards"], b"", "")
            # A newer seat charge hid the blocked dependency from ovlended.
            snapfix.write(os.path.join(folder, "cards.jsonl"), data + line("blocked") + "\n")
            deps = [{"cards": [{"id": "wait", "ovlDeps": [5]}]}, [{"number": 5}]]
            server.answer(folder, {}, ["ovlended"], json.dumps(deps).encode(), "")
        opened, ended = out.getvalue().splitlines()
        self.assertEqual(json.loads(opened)["card"], "c1")
        self.assertEqual(ended, "wait\t5")

    def test_lint_and_pretests_do_not_announce_review_before_it_starts(self):
        lines = [line("picked"), line("brief")]
        for name, result, before, slot in [
            ("build", "ok", False, 0), ("lint", "pass", True, 0), ("test", "pass", True, 3),
            ("review", "GO", False, 1), ("fit", "ok", False, 3), ("test", "pass", False, 3), ("land", None, False, 4),
        ]:
            mark = {"before": "review"} if before else {}
            for event in [line("start", of=name, **mark)] + ([line(name, result=result, **mark)] if result else []):
                lines.append(event)
                row = views.rows(views.records("\n".join(lines).encode()), *ROWARGS)[0]
                six = track.track(row, 3, None)
                self.assertEqual((row["step"], row["x"]["review"], six["at"]),
                                 (name, 1 if name == "review" else None, slot), event)
                self.assertEqual(six["steps"][1]["n"], int(name in ("review", "fit", "land") or (name == "test" and not before)), event)
        # No start records on an older card. Keep the inferred step without inventing a round.
        old = views.rows(views.records("\n".join([line("picked"), line("build")]).encode()), *ROWARGS)[0]
        self.assertEqual((old["step"], old["x"]["review"], track.track(old, 3, None)["label"]), ("review", None, "review"))

    def test_past_call_still_counts_in_hourly_cost(self):
        """The hourly jq report dropped the retired call's dollars even when the card row kept them."""
        timerates = importlib.import_module("pylib.snapshot.timerates")
        lines = [line("picked"), line("hiddenauthor", model="m", sec=5, usage={"output": 100})]
        self.assertEqual(views.schema.check(lines), [])
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines))
        self.assertEqual((code, err), (0, ""))
        rows = json.loads(out)
        step, = rows[0]["steps"]
        self.assertEqual(step["usage"], {"output": 100})
        step["usd"] = 2
        now = timerates.fromdate(step["time"]) + 60
        calls = timerates.steps(rows, now, now - 86400)
        self.assertEqual(sum(c["usd"] for c in calls), 2)
        prog = source("jq/metrics.jq") + "\n.now as $n | rates(.rows; {}; []; []; 60; []; $n; $n - 604800; $n - 1209600; {}; {}; null) | .h24.usd"
        self.assertEqual(json.loads(jq(prog, {"now": now, "rows": rows})), 2)

    def test_relnotes_preserve_landing_and_spend_through_archive_and_retry(self):
        """A note could replace the landing, disappear from history or leave an unpriced call out of spend."""
        rowsio = importlib.import_module("pylib.snapshot.rowsio")
        snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
        notes = {"built": ["Show totals.", "List calls."], "decisions": [{"kind": "Default", "text": "Use dollars."}]}
        reason = "The call timed out."
        lines = [line("picked"), line("test", result="pass"), line("landed", sha="abc", product=True, notesMissing="No result."),
                 line("relnotes", time="2026-11-01T06:01:00Z", sha="abc", releaseNotes=notes, usage={"output": 24}, sec=3),
                 line("picked", card="c2"), line("landed", card="c2", sha="def", product=True),
                 line("relnotes", card="c2", result="failed", reason=reason, unread="timeout", sec=90),
                 line("picked", card="c3"), line("landed", card="c3", sha="ghi", product=True),
                 line("picked", card="c4"), line("landed", card="c4", sha="jkl", product=True),
                 line("relnotes", card="c4", result="failed", reason="No diff."),
                 # An interrupted landing needs a notice, unlike the older c3 landing.
                 line("picked", card="c5"), line("landed", card="c5", sha="abc5", product=True, notesMissing="No result.")]
        data = "\n".join(lines)
        records = list(map(json.loads, lines))
        code, out, err = run("steps", data=data)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual(json.loads(out), [records[3], records[6]])
        self.assertEqual(json.loads(jq(snapfix.quoted("lib/records.sh", "SPENTSTEPS"), records)), json.loads(out))

        c = dict(zip(("max", "nodeps", "yes", "lintyes", "shut"), (3, *ROWARGS[1:4], ROWARGS[4:])))
        rows = rowsio.rows(lines, c)
        args = [a for k, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:]) for a in ("--arg", k, v)]
        self.assertEqual(rows, json.loads(jq(source("jq/rows.jq"), records, "--argjson", "max", ROWARGS[0], *args)))
        self.assertEqual([(r["step"], r["sha"]) for r in rows], [("landed", "abc"), ("landed", "def"), ("landed", "ghi"), ("landed", "jkl"), ("landed", "abc5")])
        self.assertEqual((rows[0]["x"]["at"], rows[0]["x"]["endAt"]), ("landing", records[2]["time"]))
        self.assertEqual([r["steps"][-1]["step"] for r in rows[:2]], ["relnotes", "relnotes"])
        self.assertEqual(rows[3]["steps"], [])
        want = [{"status": "ok", **notes}, {"status": "failed", "reason": reason}, None, {"status": "failed", "reason": "No diff."},
                {"status": "failed", "reason": "No result."}]
        self.assertEqual([r["x"]["releaseNotes"] for r in rows], want)
        ended = jq("map(select(" + snapfix.quoted("lib/archive.sh", "ENDSEL") + "))", records)
        arch = rowsio.rows(list(map(json.dumps, json.loads(ended))), c)
        metrics = importlib.import_module("pylib.snapshot.metrics")
        snap = snapdefs.Snap(snapfix.inputs(*metrics.cardruns(arch, snapfix.NOW, [], 60, c["yes"])))
        self.assertEqual([snap.landedrow(r)["releaseNotes"] for r in snap.c], want)
        retried = rowsio.withlive([], rows, {}, {}, {}, {}, {}, {})
        self.assertEqual([r["x"]["releaseNotes"] for r in retried if r["x"]["retried"]], want)

    def test_whole_after_archive_keeps_one_landing(self):
        """A whole review written after archival gave the same parent two endings."""
        rowsio = importlib.import_module("pylib.snapshot.rowsio")
        arch = [line("picked"), line("landed", sha="a" * 40)]
        live = [line("whole", time="2026-11-01T06:03:00Z", result="kept", followups=[], tokens={"claude": 9, "codex": 0}),
                line("whole", card="whole-8", issue=8, result="none")]

        def read(lines):
            code, out, err = run("rows", *ROWARGS, data="\n".join(lines))
            self.assertEqual(code, 0, err)
            return json.loads(out)

        c = dict(zip(("max", "nodeps", "yes", "lintyes", "shut"), (3, *ROWARGS[1:4], ROWARGS[4:])))
        with mock.patch.object(rowsio, "archived", return_value=arch):
            older, current, _ = rowsio.from_records(["month"], live, c)
        self.assertEqual(json.loads(jqv.enc(older + current)), read(arch + live))

    LINES = (line("picked", time="2026-11-01T06:00:00Z", title="t"),
             line("build", time="2026-11-01T06:01:00Z", tokens={"claude": 2.5, "codex": 0}).replace('"claude":2.5', '"claude":2.50'),
             line("newerstep", time="2026-11-01T06:02:00Z"),
             line("review", time="2026-11-01T06:03:00Z", result="NO-GO", newerField={"x": 1}))

    def test_a_cards_row_as_rows_jq_makes_it(self):
        """Bug caught: a card's row is not the one rows.jq makes of its lines (the answers here are jq 1.8's): a NO-GO
        review under the cap is at its fix (stage 3); the steps are its build and review, each timed from the line
        before it; a number a line holds is kept as written (2.50), and one jq adds up is written as jq writes it
        (2.5). A step or a field only a newer engine knows (#2015) stops nothing."""
        code, out, err = run("rows", *ROWARGS, data="\n".join(self.LINES) + "\n")
        self.assertEqual((code, err), (0, ""))
        r = json.loads(out)[0]
        self.assertEqual([r["step"], r["stage"], r["reviews"], r["x"]["at"], [[s["step"], s["sec"]] for s in r["steps"]], [x.get("took") for x in r["x"]["log"]]],
                         ["fix", 3, 1, "fix", [["build", 60], ["review", 60]], [None, 60, 60, 60]])
        self.assertIn('"tokens":{"claude":2.50,"codex":0}', out)
        self.assertIn('"tokens":{"claude":2.5,"codex":0}', out)

    def test_a_refused_landing_or_a_fit_leaves_the_card_at_its_stage(self):
        """Bug caught: a land refused line or a fit line (landrefused(), fitrec(), lib/claim.sh) was the card's last
        stage line, so a card past its tests and its GO review read as at the picked stage (at brief) on the Board and in
        `cards`, a start line after them too. Its row is the one with no such line: at landing. rows.jq gives the same."""
        base = [line("picked", time="2026-11-01T06:00:00Z", title="t"), line("build", time="2026-11-01T06:01:00Z"),
                line("review", time="2026-11-01T06:02:00Z", result="GO"), line("test", time="2026-11-01T06:03:00Z", result="pass")]
        more = [line("land", time="2026-11-01T06:04:00Z", result="refused", reason="stale", sec=1),
                line("start", time="2026-11-01T06:04:01Z", of="land", waitFor="cap"),
                line("fit", time="2026-11-01T06:04:02Z", fitKind="clean", sec=0)]
        got = []
        for lines in (base, base + more):
            code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
            self.assertEqual((code, err), (0, ""))
            r = json.loads(out)[0]
            got.append([r["step"], r["stage"], r["x"]["at"]])
        self.assertEqual(got[1], got[0], "the land and fit lines moved the card's stage")
        self.assertEqual(got[1][2], "landing")
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input="\n".join(base + more) + "\n", capture_output=True, text=True, check=True)
        r = json.loads(jq.stdout)[0]
        self.assertEqual([r["step"], r["stage"], r["x"]["at"]], got[0], "rows.jq's stage of the card after its land and fit lines")

    def test_landed_open_items_are_counted_on_the_row(self):
        """Bug caught: the Board must not count informational notes as items that keep an issue open.
        Only the open list on an older landed line counts. rows.jq and the view must agree."""
        head = [line("picked", time="2026-11-01T06:00:00Z", title="t"), line("build", time="2026-11-01T06:01:00Z")]
        ends = {"two": (line("landed", time="2026-11-01T06:02:00Z", open=["a", "b"]), 2),
                "notes": (line("landed", time="2026-11-01T06:02:00Z", notes=["D2: check after landing"]), None),
                "empty": (line("landed", time="2026-11-01T06:02:00Z", open=[]), None),
                "missing": (line("landed", time="2026-11-01T06:02:00Z"), None),
                "closed": (line("closed", time="2026-11-01T06:02:00Z", open=["a"]), None)}
        for name, (end, want) in ends.items():
            data = "\n".join(head + [end]) + "\n"
            code, out, err = run("rows", *ROWARGS, data=data)
            self.assertEqual((code, err), (0, ""), name)
            self.assertEqual(json.loads(out)[0]["x"]["open"], want, f"the view's open count of the card that ended {name}")
            jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                              for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                                input=data, capture_output=True, text=True, check=True)
            self.assertEqual(json.loads(jq.stdout)[0]["x"]["open"], want, f"rows.jq's open count of the card that ended {name}")

    def test_log_keeps_the_cli_of_each_line(self):
        """Bug caught (#3053): the card's log (x.log, the track's records read it) dropped the cli the engine writes on a
        session, review or judge line, so the Card Inspector could not tell the CLI that ran a step. Each line keeps its
        own cli, a blocked line its spent session's, a line with none (an older engine's, a test run) none; rows.jq
        gives the same."""
        data = "\n".join([line("picked", time="2026-11-01T06:00:00Z", title="t"),
                          line("build", time="2026-11-01T06:01:00Z", model="opencode:p/m", cli="opencode"),
                          line("test", time="2026-11-01T06:02:00Z", result="pass"),
                          line("review", time="2026-11-01T06:03:00Z", result="NO-GO", model="gpt-5.5"),
                          line("blocked", time="2026-11-01T06:04:00Z", reason="fix: x", spent={"step": "fix", "model": "m", "cli": "codex"})]) + "\n"
        code, out, err = run("rows", *ROWARGS, data=data)
        self.assertEqual((code, err), (0, ""))
        want = [None, "opencode", None, None, "codex"]
        self.assertEqual([x.get("cli") for x in json.loads(out)[0]["x"]["log"]], want, "the view's log")
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input=data, capture_output=True, text=True, check=True)
        self.assertEqual([x.get("cli") for x in json.loads(jq.stdout)[0]["x"]["log"]], want, "rows.jq's log")

    def test_grown_and_fit_judge_calls_are_billed_steps(self):
        """Bug caught (#2942): the Board billed a split line's judge call (sec) but not a grown line's (growcheck(),
        lib/slices.sh), nor the fast resolver's on a fit line (fitrec(), lib/claim.sh). A grown line with sec and a fit
        line with a usage are steps of the row, with their model and usage; a grown line with no sec (no judge asked)
        and a fit line with no usage and no unread (no judge call) are not; rows.jq gives the same steps.
        Bug caught (review E2): a fit line whose judge call's usage could not be read (unread, a judge that timed out
        before it gave token counts) was no step, so the Board showed no call where it ran one it could not price."""
        u, gr = {"output": 50000}, {"mode": "shadow", "files": 5, "limit": 3, "verdict": "keep", "why": "w"}
        lines = [line("picked", time="2026-11-01T06:00:00Z", title="t"),
                 line("grown", time="2026-11-01T06:01:00Z", result="kept", sec=4, model="m", usage=u, grown=gr),
                 line("grown", time="2026-11-01T06:02:00Z", result="kept", grown=gr),
                 line("fit", time="2026-11-01T06:03:00Z", result="ok", fitKind="judge", sec=5, model="m", usage=u),
                 line("fit", time="2026-11-01T06:04:00Z", result="ok", fitKind="clean", sec=0),
                 line("fit", time="2026-11-01T06:05:00Z", result="failed", fitKind="judge", sec=6, model="m", unread="no token usage")]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        want = [["grown", "m", u, 4], ["fit", "m", u, 5], ["fit", "m", None, 6]]
        self.assertEqual([[s["step"], s.get("model"), s.get("usage"), s.get("ran")] for s in json.loads(out)[0]["steps"]], want)
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
        self.assertEqual([[s["step"], s.get("model"), s.get("usage"), s.get("ran")] for s in json.loads(jq.stdout)[0]["steps"]], want, "rows.jq's steps")

    def test_a_fix_step_keeps_its_resume(self):
        """Bug caught (#2943): a fix line's resumedFix and resumeLost (session1(), lib/session.sh) were not on its step,
        so resumeroll() (jq/metrics.jq) read every fix as cold and every ping as unused. A fix step keeps each when
        true; a fix line with resumedFix false and a build line with resumeLost keep neither. rows.jq gives the same.
        Bug caught (review E1): a fix that failed and blocked the card (its blocked line's spent, spentline()) lost both,
        so its resume counted as cold and its lost resume not at all."""
        lines = [line("picked", time="2026-11-01T06:00:00Z", title="t"), line("build", time="2026-11-01T06:01:00Z", resumeLost=True),
                 line("fix", time="2026-11-01T06:02:00Z", resumedFix=True), line("fix", time="2026-11-01T06:03:00Z", resumeLost=True),
                 line("fix", time="2026-11-01T06:04:00Z", resumedFix=False),
                 line("blocked", time="2026-11-01T06:05:00Z", spent={"step": "fix", "resumedFix": True}),
                 line("blocked", time="2026-11-01T06:06:00Z", spent={"step": "fix", "resumeLost": True})]
        want = [["build", None, None], ["fix", True, None], ["fix", None, True], ["fix", None, None], ["fix", True, None], ["fix", None, True]]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        self.assertEqual([[s["step"], s.get("resumedFix"), s.get("resumeLost")] for s in json.loads(out)[0]["steps"]], want)
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input="\n".join(lines) + "\n", capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(jq.stdout)[0]["steps"], json.loads(out)[0]["steps"], "rows.jq's steps (the second) differ from the Python's")

    def test_a_loopend_line_gives_its_stop_and_leaves_the_card_at_its_stage(self):
        """Bug caught (review of #2903, F1): the loopend line that cardfix() (lib/card.sh) writes after review 1's
        line, with no stop, when the warm-only fix round found its session cold, gave its row no loopEnd, so the track
        showed review 1 with no stop; or it was the card's last stage line, so the card read as at another stage than
        its NO-GO review. Its row is the one with no such line, and its log line has the stop. rows.jq gives the same."""
        base = [line("picked", time="2026-11-01T06:00:00Z", title="t"), line("build", time="2026-11-01T06:01:00Z"),
                line("review", time="2026-11-01T06:02:00Z", result="NO-GO")]
        end = line("loopend", time="2026-11-01T06:02:01Z", stop="new-p2", rounds=0, **{"pass": 1})
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input="\n".join(base + [end]) + "\n", capture_output=True, text=True, check=True)
        got = []
        for lines in (base, base + [end]):
            code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
            self.assertEqual((code, err), (0, ""))
            got.append(json.loads(out)[0])
        for r in (got[1], json.loads(jq.stdout)[0]):
            self.assertEqual([r["step"], r["stage"], r["x"]["at"]], [got[0]["step"], got[0]["stage"], got[0]["x"]["at"]], "the loopend line moved the card's stage")
            self.assertEqual(r["x"]["log"][-1].get("loopEnd"), {"stop": "new-p2", "own": 1, "rounds": 0}, "the loopend line's log row has no loopEnd")

    def test_a_push_after_a_failed_filing_leaves_the_card_blocked(self):
        """Bug caught: with automatic push on, a card that landed, then failed to file its follow-ups (a blocked line
        with filing: landfile(), lib/cardland.sh), then pushed showed as landed on the Board and in `cards`, its blocked
        reason and kept review gone. rows.jq gives the same. A blocked line with no filing (a loop restart blocked a card
        that had landed) before its push still shows the card landed. Bug caught too: a filing failure recorded before
        blocked lines had filing (no filing field, the filing failure's reason and kept review) was still hidden by the
        later pushed line."""
        base = [line("picked", time="2026-11-01T06:00:00Z", title="t"), line("landed", time="2026-11-01T06:01:00Z", sha="abc", filing=True)]
        why = "the card landed, but the engine could not file its follow-ups. The findings are in the kept review: x"
        def blocked(reason=why, **kw):
            return line("blocked", time="2026-11-01T06:02:00Z", result="blocked", kept="kept/c1", reason=reason, **kw)
        pushed = line("pushed", time="2026-11-01T06:03:00Z", sha="abc")
        jqargs = ["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")]
        for lines, want in ((base + [blocked(filing=True), pushed], ["blocked", why, "kept/c1"]),
                            (base + [blocked(), pushed], ["blocked", why, "kept/c1"]),
                            (base + [blocked(reason="the loop stopped while the card ran"), pushed], ["landed", "", ""]),
                            (base + [blocked(reason=""), pushed], ["landed", "", ""])):
            code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
            self.assertEqual((code, err), (0, ""))
            r = json.loads(out)[0]
            self.assertEqual([r["step"], r["reason"], r["kept"]], want, f"rowsview.py's row of the lines {lines[2:]}")
            r = json.loads(subprocess.run(jqargs, input="\n".join(lines) + "\n", capture_output=True, text=True, check=True).stdout)[0]
            self.assertEqual([r["step"], r["reason"], r["kept"]], want, f"rows.jq's row of the lines {lines[2:]}")

    def test_a_landed_cards_asked_follow_ups_reach_its_row_and_track(self):
        """Bug caught: a card that landed, then filed only what the owner's FILE answers asked (a filed line
        {asked: [...]}, landfile(), lib/cardland.sh), lost them: its row kept no asked, so the Board and Pulse named
        no follow-up card id, and its filed log entry counted 0 follow-ups. rows.jq gives the same."""
        up = "c20261211T013310-conveyor-belt-0"
        lines = [line("picked", time="2026-11-01T06:00:00Z", title="t"), line("landed", time="2026-11-01T06:01:00Z", sha="abc"),
                 line("filed", time="2026-11-01T06:02:00Z", asked=[up, 12])]
        jqargs = ["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        rj = json.loads(subprocess.run(jqargs, input="\n".join(lines) + "\n", capture_output=True, text=True, check=True).stdout)[0]
        for name, r in (("rowsview.py", json.loads(out)[0]), ("rows.jq", rj)):
            self.assertEqual([r["step"], r["x"]["asked"], r["x"]["followups"]], ["landed", [up, 12], []], f"{name}'s row of a filed line of asked alone")
            self.assertEqual([x.get("n") for x in r["x"]["log"] if x["step"] == "filed"], [2], f"{name}'s filed log entry's count")

    def test_warm_bar_ends_at_pinged_at_in_the_python_snapshot(self):
        """Bug caught: a keep-warm ping that ended at :40 (pingedAt) and whose line warmstop() wrote at :50, after the
        judge, was drawn as ending at :50: rowsview.py did not keep pingedAt on the log, or track.py did not read it. A
        warm line with no pingedAt (an older line) still ends at its time."""
        lines = [line("picked", time="2026-11-01T00:00:00Z", title="t"),
                 line("warm", time="2026-11-01T00:00:50Z", model="m", sec=3, pingedAt="2026-11-01T00:00:40Z"),
                 line("warm", time="2026-11-01T00:00:59Z", model="m", sec=2)]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        got = [[r["at"], r["sec"]] for r in track.track(json.loads(out)[0], None, None)["records"] if r["name"].startswith("warm")]
        self.assertEqual(got, [["2026-11-01T00:00:40Z", 3], ["2026-11-01T00:00:59Z", 2]])

    def test_warm_with_no_usage_keeps_its_model_and_cli(self):
        """Bug caught (#3053 follow-up): a Claude keep-warm ping that timed out after dispatch with no usage (warmstop()
        writes its model and cli "claude") is no priced step (rowsview.py needs usage for warm), so the track's lmodel()
        (track.py and track.jq) gave its record no model and no cli. It keeps both, with no effort or dollars; a priced
        ping keeps its priced step's model (pricedAs), effort and dollars, not its line's model (a fallback taken for
        every ping would give the line's model and no dollars). The Python view then track.py, and rows.jq then
        track.jq, give the same."""
        lines = [line("picked", time="2026-11-01T00:00:00Z", title="t"),
                 line("warm", time="2026-11-01T00:00:50Z", result="failed", model="claude-haiku-5-5", sec=60, cli="claude",
                      pingedAt="2026-11-01T00:00:40Z", reason="timeout"),
                 line("warm", time="2026-11-01T00:00:59Z", model="haiku", sec=2, cli="codex",
                      usage={"input": 10, "output": 1, "read": 0, "write": 0})]
        data = "\n".join(lines) + "\n"
        four = ("model", "effort", "usd", "cli")
        want = [["claude-haiku-5-5", None, None, "claude"], ["claude-haiku-5-4", "low", 0.25, "codex"]]

        def priced(row):
            """The row with its one priced step (the ping with usage) given a priced model and dollars, as the
            snapshot's pricing gives them, and an effort the pricing never gives a ping (lib/claudelast.sh drops it):
            it shows that the track takes a priced ping's effort from its step, not from its line."""
            self.assertEqual([s["step"] for s in row["steps"]], ["warm"], "only the ping with usage is a priced step")
            row["steps"][0].update(pricedAs="claude-haiku-5-4", effort="low", usd=0.25)
            return row
        code, out, err = run("rows", *ROWARGS, data=data)
        self.assertEqual((code, err), (0, ""))
        got = [[r.get(k) for k in four] for r in track.track(priced(json.loads(out)[0]), None, None)["records"] if r["name"].startswith("warm")]
        self.assertEqual(got, want, "track.py's warm records")
        rows = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                            for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                              input=data, capture_output=True, text=True, check=True).stdout
        recs = jq(source("jq/track.jq") + " map(track(null; null))", [priced(r) for r in json.loads(rows)])
        got = [[r.get(k) for k in four] for r in json.loads(recs)[0]["records"] if r["name"].startswith("warm")]
        self.assertEqual(got, want, "track.jq's warm records")

    def test_judge_stepline_uses_elapsed_sec_and_keeps_ran(self):
        """Self-heals entry h332f235ac785: stepline() keeps a judge step's own seconds in ran (which Metrics reads via
        .ran // .sec) rather than overriding its raw sec; a warm step with no sec still keeps sec None. rowsview.py and
        rows.jq agree."""
        metrics = importlib.import_module("pylib.snapshot.metrics")
        lines = [line("picked", time="2026-11-01T00:00:00Z", title="t"),
                 line("build", time="2026-11-01T00:01:00Z", sec=40),
                 line("judge", time="2026-11-01T00:01:50Z", of="review", model="m", sec=7, usage={"output": 1}),
                 line("review", time="2026-11-01T00:02:00Z", result="GO", sec=55),
                 line("warm", time="2026-11-01T00:02:30Z", model="w", usage={"output": 1})]
        data = "\n".join(lines) + "\n"
        code, out, err = run("rows", *ROWARGS, data=data)
        self.assertEqual((code, err), (0, ""))
        py_steps = json.loads(out)[0]["steps"]
        jq_out = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0],
                                 *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                   for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                                input=data, capture_output=True, text=True, check=True).stdout
        jq_steps = json.loads(jq_out)[0]["steps"]
        self.assertEqual(py_steps, jq_steps, "rowsview.py and rows.jq steps differ")
        self.assertEqual([[s["step"], s["sec"], s.get("ran")] for s in py_steps],
                         [["build", 60, 40], ["judge", 50, 7], ["review", 60, 55], ["warm", None, None]])
        self.assertEqual([metrics.timeline(s)["sec"] for s in py_steps], [40, 7, 55, None])

    def test_judge_bar_ends_at_judged_at_in_the_python_snapshot(self):
        """Bug caught: the Python snapshot (this rows view, then snapshot/track.py) drew a judge whose call ended at :45
        (judgedAt) and whose line was written at :50, after the declined list's lock, as ending at :50: rowsview.py
        did not keep judgedAt on the log, or track.py did not read it. A judge line with no judgedAt still ends at its
        time."""
        lines = [line("picked", time="2026-11-01T00:00:00Z", title="t"),
                 line("judge", time="2026-11-01T00:00:50Z", of="review", model="m", sec=25, judgedAt="2026-11-01T00:00:45Z"),
                 line("review", time="2026-11-01T00:00:50Z", result="NO-GO"),
                 line("judge", time="2026-11-01T00:00:59Z", of="review", model="m", sec=5),
                 line("review", time="2026-11-01T00:00:59Z", result="GO")]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        got = [r["at"] for r in track.track(json.loads(out)[0], None, None)["records"] if r["name"].startswith("judge")]
        self.assertEqual(got, ["2026-11-01T00:00:45Z", "2026-11-01T00:00:59Z"])

    def test_judge_row_comes_after_the_review_it_judges(self):
        """Bug caught (#3142): reviewlines() writes a review's judge line before its review line, and the track's records
        kept that order, so the Card Inspector showed each Judge row above the review it judges. Each judge of a review
        now comes directly after its review, with the same sec and at (judgedAt) it had; a judge of a split, and a
        judge of a review with no review line after it (a pass that stopped between the two writes), keep their place.
        track.py and jq/track.jq give the same."""
        lines = [line("picked", time="2026-11-01T00:00:00Z", title="t"),
                 line("judge", time="2026-11-01T00:00:10Z", of="split", model="m", sec=3),
                 line("judge", time="2026-11-01T00:00:50Z", of="review", model="m", sec=25, judgedAt="2026-11-01T00:00:45Z"),
                 line("review", time="2026-11-01T00:00:50Z", result="NO-GO"),
                 line("fix", time="2026-11-01T00:01:20Z", took=20),
                 line("judge", time="2026-11-01T00:01:59Z", of="review", model="m", sec=5),
                 line("review", time="2026-11-01T00:01:59Z", result="GO"),
                 line("judge", time="2026-11-01T00:02:30Z", of="review", model="m", sec=7)]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        want = [["judge", 3, "2026-11-01T00:00:10Z"], ["review 1 (NO-GO)", None, "2026-11-01T00:00:50Z"],
                ["judge", 25, "2026-11-01T00:00:45Z"], ["fix 1", None, "2026-11-01T00:01:20Z"],
                ["review 2 (GO)", None, "2026-11-01T00:01:59Z"], ["judge", 5, "2026-11-01T00:01:59Z"],
                ["judge", 7, "2026-11-01T00:02:30Z"]]
        def rows(recs):
            return [[r["name"], r["sec"] if r["name"].startswith("judge") else None, r["at"]] for r in recs
                    if r["name"].split(" ")[0] in ("judge", "review", "fix")]
        self.assertEqual(rows(track.track(json.loads(out)[0], None, None)["records"]), want, "track.py's records")
        recs = jq(source("jq/track.jq") + " map(track(null; null))", json.loads(out))
        self.assertEqual(rows(json.loads(recs)[0]["records"]), want, "track.jq's records")

    def test_timeline_rows_between_a_review_and_the_landing(self):
        """Bug caught: the timeline had no row for the fit onto main, a lint run's row no result, and the waits before
        the Test step no row at all, so the time between a passed review and the landing showed as nothing (the rows
        view dropped a fit's sec and a start line's waits, or the track left them out). Rows: "fits main" with its own
        sec (not its time since the line before) and its result, "lint" with its result, "between steps" with each
        wait. A card with no fit line (an older card) gets no "fits main" row, a card with no lint line (its project's
        rule skips lint) no "lint" row, and a start line with no waits no "between steps" row. A
        failed fit is a failed row, "conflict"; an older fit line with no sec has its time since the line before.
        Bug caught (review E1): a card that waited on another card holds that wait on its fit line (settle(),
        lib/claim.sh), and the rows view dropped it, so that wait had no "between steps" row. Bug caught (review E2):
        a fitting session's fit line has the session's seconds, and its fix line before it too, so the timeline counted
        the session twice: a fit's row never reaches past the line before it. Bug caught (review E4): a wait with an
        empty name or seconds under 0 (the line schema lets both through) was drawn; it is left out, and a start line
        with only such waits has no row. rows.jq and jq/track.jq give the same records (review E3: rows.jq's own fit sec and waits)."""
        def card(c, *lines):
            return [line(s, time=f"2026-11-01T00:{t}Z", card=c, **kw) for s, t, kw in
                    [("picked", "00:00", {"title": "t"}), ("build", "10:00", {}), ("review", "20:00", {"result": "GO"}), *lines]]
        new = card("c1", ("start", "20:01", {"of": "fit"}), ("fit", "20:04", {"sec": 2, "fitKind": "clean"}),
                   ("start", "20:04", {"of": "lint"}), ("lint", "20:08", {"result": "pass"}),
                   ("start", "20:55", {"of": "test", "waits": [{"name": "turn", "sec": 40}, {"name": "main", "sec": 5}]}),
                   ("test", "21:30", {"result": "pass"}))
        old = card("c2", ("start", "20:30", {"of": "test"}), ("test", "21:00", {"result": "pass"}),
                   ("start", "21:10", {"of": "land"}))
        bad = card("c3", ("fit", "20:09", {"result": "failed", "fitKind": "threeway"}), ("lint", "20:12", {"result": "findings"}),
                   # A later step's start: with lint last, the running card's live label is "between steps" (labelof()).
                   ("start", "20:13", {"of": "test"}))
        waited = card("c4", ("start", "20:01", {"of": "land"}),("start", "20:40", {"of": "fit"}),
                      ("fit", "20:42", {"sec": 2, "fitKind": "clean", "waits": [{"name": "cards", "sec": 38}, {"name": "", "sec": 2}]}),
                      ("start", "20:42", {"of": "test", "waits": [{"name": "turn", "sec": -1}]}),
                      # A wait for a test slot after the Test start, on the test line (tests(), lib/testrun.sh; line(),
                      # lib/records.sh); a wait for the landing turn on an old Land step's start line.
                      ("test", "21:00", {"result": "pass", "waits": [{"name": "slot", "sec": 12}]}),
                      ("start", "21:05", {"of": "land", "waits": [{"name": "turn", "sec": 4}]}))
        # A review that holds its judge's wait (line(), lib/records.sh), whose call has its own row.
        session = card("c5", ("review", "20:00", {"result": "GO", "waits": [{"name": "judge", "sec": 27}]}),
                       ("start", "20:01", {"of": "fit"}), ("fix", "21:31", {}), ("fit", "21:33", {"sec": 92, "fitKind": "session"}))
        # A lint command that could not run (lintline(), lib/lint.sh: result error).
        broke = card("c6", ("start", "20:04", {"of": "lint"}), ("lint", "20:06", {"result": "error"}),
                     ("start", "20:07", {"of": "test"}))
        code, out, err = run("rows", *ROWARGS, data="\n".join(new + old + bad + waited + session + broke) + "\n")
        self.assertEqual((code, err), (0, ""))
        rows = {r["card"]: r for r in json.loads(out)}
        keep = ("name", "state", "sec", "at", "chip", "waits")
        def between(c):
            recs = track.track(rows[c], None, None)["records"]
            return [{k: r[k] for k in keep if k in r and (k != "at" or c == "c4")} for r in recs if r["name"] in ("fits main", "lint", "between steps")]
        self.assertEqual(between("c4"), [
            {"name": "between steps", "state": "done", "sec": 38, "at": "2026-11-01T00:20:40Z", "chip": ["waiting", "warn"],
             "waits": [{"name": "cards", "sec": 38}]},
            {"name": "fits main", "state": "done", "sec": 2, "at": "2026-11-01T00:20:42Z", "chip": ["fits", "ok"]},
            {"name": "between steps", "state": "done", "sec": 5, "at": "2026-11-01T00:21:05Z", "chip": ["waiting", "warn"],
             "waits": [{"name": "turn", "sec": 4}]}],
            "a wait on another card, held on the fit line, ended at the fit's start line; a start line with no wait to read "
            "has no row; a Land start's wait (review E6) a row; a test slot's wait no row (review E7)")
        tests = [r for r in track.track(rows["c4"], None, None)["records"] if r["name"] == "tests passed"]
        self.assertEqual([(r["sec"], r.get("waits")) for r in tests], [(18, [{"name": "slot", "sec": 12}])],
                         "a test slot's wait is said on the Test row it was in (review E5), and its seconds are that row's (review E7)")
        self.assertEqual(between("c5"), [{"name": "fits main", "state": "done", "sec": 2, "chip": ["fits", "ok"]}],
                         "a fitting session's seconds are its fix row's, not the fit row's again; a review's judge wait, "
                         "whose call has its own row, is no row between steps (review E8)")
        self.assertEqual(between("c1"), [
            {"name": "fits main", "state": "done", "sec": 2, "chip": ["fits", "ok"]},
            {"name": "lint", "state": "done", "sec": 4, "chip": ["pass", "ok"]},
            {"name": "between steps", "state": "done", "sec": 47, "chip": ["waiting", "warn"],
             "waits": [{"name": "turn", "sec": 40}, {"name": "main", "sec": 5}]}], "a card with a fit, a lint run and a wait")
        self.assertEqual(between("c2"), [], "an older card: no fit line, no lint line, start lines with no waits")
        self.assertEqual(between("c3"), [{"name": "fits main", "state": "failed", "sec": 9, "chip": ["conflict", "bad"]},
                                         {"name": "lint", "state": "done", "sec": 3, "chip": ["findings", "warn"]}],
                         "a failed fit with no sec of its own, and a lint run with findings")
        # Bug caught: a lint step whose command could not run showed the error chip on a Done row.
        self.assertEqual(between("c6"), [{"name": "lint", "state": "failed", "sec": 2, "chip": ["error", "bad"]}],
                         "a lint run that could not run is a failed row")
        cards = [rows[c] for c in ("c1", "c2", "c3", "c4", "c5", "c6")]
        rq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input="\n".join(new + old + bad + waited + session + broke) + "\n", capture_output=True, text=True, check=True)
        jrows = {r["card"]: r for r in json.loads(rq.stdout)}
        want = jq(source("jq/track.jq") + " map(track(null; null) | .records)", [jrows[c["card"]] for c in cards])
        self.assertEqual(jqv.enc([track.track(c, None, None)["records"] for c in cards]), want, "rows.jq and jq/track.jq's records")

    def test_wait_on_a_card_before_a_fitting_session_is_between_steps(self):
        """Bug caught (self-heals list, D1): a card that waited on another card and then needed a fitting session (the
        fast resolver did not run: settle(), lib/claim.sh) holds that wait, `cards`, on the session's fix line, the
        first line after it that holds waits, and the timeline drew it as time in the Fix step. It is a "between steps"
        row before the fix row; a wait in the fix itself (`machine`) stays on the fix row. track.py and jq/track.jq.
        Bug caught too: that row ended at the fix's start line (00:20:42Z), one second into the fit that began at
        00:20:41Z; the wait ended before the fit's start line, so its row ends there."""
        lines = [line(s, time=f"2026-11-01T00:{t}Z", **kw) for s, t, kw in
                 (("picked", "00:00", {"title": "t"}), ("build", "10:00", {}), ("review", "20:00", {"result": "GO"}),
                  ("start", "20:41", {"of": "fit"}), ("start", "20:42", {"of": "fix"}),
                  ("fix", "21:31", {"waits": [{"name": "cards", "sec": 38}, {"name": "machine", "sec": 7}]}),
                  ("fit", "21:33", {"sec": 92, "fitKind": "session"}),
                  ("landed", "22:30", {"sha": "a" * 40, "waits": [{"name": "cards", "sec": 25}]}))]
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines) + "\n")
        self.assertEqual((code, err), (0, ""))
        row = json.loads(out)[0]
        recs = track.track(row, None, None)["records"]
        # Bug caught too: a batch landing (landone(), lib/claim.sh) holds the member's wait on another card on its landed
        # line, and the timeline drew it as time in the Land step: it is a "between steps" row before the landed row.
        self.assertEqual([{k: r.get(k) for k in ("name", "sec", "at", "waits")} for r in recs[recs.index(next(r for r in recs if r["name"] == "fix 1")) - 1:]], [
            {"name": "between steps", "sec": 38, "at": "2026-11-01T00:20:41Z", "waits": [{"name": "cards", "sec": 38}]},
            {"name": "fix 1", "sec": 49, "at": "2026-11-01T00:21:31Z", "waits": [{"name": "machine", "sec": 7}]},
            {"name": "fits main", "sec": 2, "at": "2026-11-01T00:21:33Z", "waits": None},
            {"name": "between steps", "sec": 25, "at": "2026-11-01T00:21:33Z", "waits": [{"name": "cards", "sec": 25}]},
            {"name": "landing", "sec": 57, "at": "2026-11-01T00:22:30Z", "waits": None}], recs)
        self.assertEqual(jqv.enc([recs]), jq(source("jq/track.jq") + " map(track(null; null) | .records)", [row]), "jq/track.jq's records")

    def test_kept_states_give_the_rows_of_the_whole_lines(self):
        """Bug caught: a card's row from its kept state (snaprows(), lib/snapshot.sh) and the lines past it is not
        the row of all its lines, or the state given back (folded on a kept state) is not the state of all its lines,
        which the next call goes on from."""
        with tempfile.TemporaryDirectory() as d:
            empty = os.path.join(d, "none")
            open(empty, "w").close()
            whole = run("rows", *ROWARGS, empty, data="\n".join(self.LINES))
            code, out, _ = run("rows", *ROWARGS, empty, data="\n".join(self.LINES[:2]))
            self.assertEqual(code, 0)
            with open(os.path.join(d, "states"), "w") as f:
                f.write("".join(views.enc(st) + "\n" for _, st in json.loads(out, parse_float=views.Num)))
            self.assertEqual(run("rows", *ROWARGS, os.path.join(d, "states"), data="\n".join(self.LINES[2:])), whole)
        self.assertEqual(whole[0], 0)

    def test_rows_and_health_read_the_lines_through_their_records(self):
        """Bug caught: rows or health read a card line's own object, not its CardRecord (load()), so what the record
        checked is not what the view folds or writes: a record's value changed after load() shows in both views."""
        load = views.schema.load

        def marked(o):
            rec = load(o)
            rec.title, rec.sha = "from the record", "rec"
            return rec
        data = line("picked", title="t") + "\n" + line("landed", sha="abc")
        with mock.patch.object(views.schema, "load", marked):
            rows, health = run("rows", *ROWARGS, data=data), run("health", data=data)
        self.assertEqual((rows[0], json.loads(rows[1])[0]["title"]), (0, "from the record"))
        self.assertEqual((health[0], [json.loads(h).get("sha") for h in health[1].splitlines()]), (0, [None, "rec"]))

    def test_wrong_type_and_what_jq_stops_on_fail_the_view(self):
        """Bug caught: a known field of the wrong type passes as empty (rows.jq), or a line jq stops on (a blocked
        line with no reason: its stop is read of the reason), or a states file that cannot be read, gives rows
        with no word: each fails with 1, naming what it could not read, and writes nothing."""
        bad = self.LINES[0] + "\n" + line("review", judge="x")
        self.assertEqual(run("rows", *ROWARGS, data=bad)[:2], (1, ""))
        self.assertIn("views.py: rows: line 2 of the card lines: field judge: ", run("rows", *ROWARGS, data=bad)[2])
        noreason = self.LINES[0] + "\n" + line("blocked").replace(',"reason":""', "")
        self.assertEqual(run("rows", *ROWARGS, data=noreason), (1, "", "views.py: rows: null cannot be matched, as it is not a string\n"))
        code, out, err = run("rows", *ROWARGS, "/nonexistent/states", data=self.LINES[0])
        self.assertEqual((code, out), (1, ""))
        self.assertIn("views.py: rows: the states file: ", err)


class Health(unittest.TestCase):
    def test_a_line_of_what_health_reads(self):
        """Bug caught: health's line of a card line (HEALTHLINE) holds other than jq -cR makes of it: the fields of
        every line, then those of its step; a split line whose split is no object gives no line; a field only a newer
        engine knows is dropped and stops nothing (#2015)."""
        split = {"hash": "h", "mode": "on", "size": {"areas": 1, "chars": 1, "doneWhen": 1, "files": 1}, "verdict": "split", "why": "w",
                 "slices": [{"covers": [1], "dependsOn": [3], "doneWhen": ["d"], "title": "t"}], "filed": [4]}
        # A landed line keeps its filing: without it the Board's queue read an issue as landed while it still filed its
        # follow-ups (landed(), pylib/snapshot/cards.py).
        data = "\n".join([line("landed", sha="abc", filing=True, newerField=1), line("review", judge={"accepted": [1, 2]}),
                          line("split", split=split), line("split", split=None),
                          line("decision", decision={"question": "Which line?", "options": ["one", "two"]})])
        base = '{"card":"c1","issue":5,"step":"%s","of":null,"time":"2026-11-01T06:00:00Z","result":"ok","followups":null,'
        # A decision line keeps its question (#2541): health's asks name the card that waits on it, with the question.
        self.assertEqual(run("health", data=data), (0, (base % "landed") + '"sha":"abc","filing":true}\n' + (base % "review") + '"accepted":2}\n'
                                                       + (base % "split") + '"split":{"resumed":null,"filed":[4],"cards":false,"slices":[{"dependsOn":[3]}]}}\n'
                                                       + (base % "decision") + '"decision":{"question":"Which line?"}}\n', ""))

    def test_wrong_type_fails_naming_the_field(self):
        """Bug caught: a known field of the wrong type passes into health's summary as jq read it."""
        code, out, err = run("health", data=line("blocked", retriedBy=5))
        self.assertEqual((code, out), (1, ""))
        self.assertIn("views.py: health: line 1 of the card lines: field retriedBy: 5 is not of its type", err)


class Numbers(unittest.TestCase):
    def test_a_computed_number_as_jq_writes_it(self):
        """Bug caught: a number jq computes (a sum of tokens) is written as Python writes a float (3.0, 1.2e+16), not as
        jq 1.8 writes it: the answers are jq's own of the same sums."""
        cases = {3.0: "3", 0.1 + 0.2: "0.30000000000000004", 1e16: "1e+16", 1e15: "1000000000000000", 12e15: "12000000000000000",
                 1e-5: "1e-05", 1e-4: "0.0001", 1.25e20: "1.25e+20", -2.5: "-2.5", -0.0: "-0", float("inf"): "1.7976931348623157e+308"}
        self.assertEqual({v: views.enc(v) for v in cases}, cases)


class IssueAndDay(unittest.TestCase):
    def setUp(self):
        """The machine's zone is EST5 (5 hours behind UTC, no summer time); the cleanups run last first, so the zone
        is read again once the environment is back."""
        self.addCleanup(time.tzset)
        p = mock.patch.dict(os.environ, {"TZ": "EST5"})
        p.start()
        self.addCleanup(p.stop)
        time.tzset()

    def test_split_counts_for_all_limits_without_outside_sessions(self):
        """Bug caught: the limits left out the split check that the Board charged to the card."""
        split = line("split", sec=0, usage={"output": 50})
        data = "\n".join([split, line("split")] + [line(k, sec=2, usage={"output": 5})
                         for k in ("foreman", "lane", "plan", "heals")])
        for args in (("steps",), ("issue", "r"), ("day", "r", "1793534400")):
            self.assertEqual(json.loads(run(*args, data=data)[1]), [json.loads(split)], args)

    def test_issue_is_the_repositorys_alone(self):
        """Bug caught: the issue's total counts another repository's card, or a line that names none."""
        data = "\n".join([line("build", card="a"), line("build", repo="other"), line("build").replace(',"repo":"r"', "")])
        self.assertEqual(json.loads(run("issue", "r", data=data)[1]), [json.loads(line("build", card="a"))])

    def test_a_token_count_of_one_cli_or_none_passes(self):
        """Bug caught: Tokens needed both claude and codex, so the record check, steps and issue refused a session
        line of one CLI ({"claude": n} or {"codex": n}) or of none ({}), and the step's cost was not known."""
        lines = [line("build", tokens={"claude": 59575}, usage={"output": 1}), line("review", tokens={"codex": 100}),
                 line("fix", tokens={})]
        data = "\n".join(lines)
        self.assertEqual(views.schema.check(lines), [], data)
        for args in (("steps",), ("issue", "r")):
            code, out, err = run(*args, data=data)
            self.assertEqual((code, err), (0, ""), args)
            self.assertEqual([o["tokens"] for o in json.loads(out)], [{"claude": 59575}, {"codex": 100}, {}], args)

    def test_a_reviews_judge_call_is_dated_by_its_judge_line(self):
        """Bug caught: the judge call a review line holds was dated by the review line, so one whose judge line was written
        before the local midnight (EST5: 04:59:59Z) and its review line after it counted today, while the snapshot (by
        the judge line, jq/rows.jq) counted it the day before: the guard paused on a spend the Board did not show. A
        judge line of another card, or one followed by another step of the card, dates no review; a review with no
        judge line keeps its own time."""
        judge = {"model": "j", "sec": 3, "usage": {"input": 1}}
        data = "\n".join([line("judge", time="2026-11-01T04:59:59Z", of="review", model="j", sec=3, usage={"input": 1}),
                          line("judge", time="2026-11-01T04:59:58Z", card="c2", of="review", model="j", sec=3, usage={"input": 1}),
                          line("review", time="2026-11-01T05:00:01Z", judge=judge),
                          line("judge", time="2026-11-01T04:59:59Z", card="c3", of="review", model="j", sec=3, usage={"input": 1}),
                          line("fix", time="2026-11-01T05:00:02Z", card="c3"),
                          line("review", time="2026-11-01T05:00:03Z", card="c3", judge=judge),
                          line("review", time="2026-11-01T05:00:04Z", card="c4", judge=judge)])
        got = json.loads(run("day", "r", "1793534400", data=data)[1])
        self.assertEqual([[x.get("card"), x["step"], x["time"]] for x in got],
                         [["c1", "review", "2026-11-01T05:00:01Z"], ["c3", "fix", "2026-11-01T05:00:02Z"], ["c3", "review", "2026-11-01T05:00:03Z"],
                          [None, "judge", "2026-11-01T05:00:03Z"], ["c4", "review", "2026-11-01T05:00:04Z"], [None, "judge", "2026-11-01T05:00:04Z"]],
                         f"day r 1793534400 (EST5) of the lines: {data}")

    def test_unpaired_review_judge_lines_are_counted_once(self):
        """Bug caught (#3785): views.py:steps() and SPENTSTEPS dropped any step:judge (of:review) line not immediately
        paired with a review line holding judge.sec, losing attempt 1's cost on a DONE-WHEN review retry (whether attempt
        2 also ran a judge, ran none, blocked, or EOF followed). Paired judge lines still date their review's judge and
        are never double-counted."""
        j1 = {"model": "j1", "sec": 5, "usage": {"input": 100}, "tokens": {"claude": 100}}
        j2 = {"model": "j2", "sec": 3, "usage": {"input": 50}, "tokens": {"claude": 50}}
        data = "\n".join([
            line("judge", time="2026-11-01T06:00:01Z", card="c1", of="review", **j1),
            line("judge", time="2026-11-01T06:00:02Z", card="c1", of="review", **j2),
            line("review", time="2026-11-01T06:00:03Z", card="c1", result="GO", judge=j2),
            line("judge", time="2026-11-01T06:00:04Z", card="c2", of="review", **j1),
            line("review", time="2026-11-01T06:00:05Z", card="c2", result="GO"),
            line("judge", time="2026-11-01T06:00:06Z", card="c3", of="review", **j1),
            line("blocked", time="2026-11-01T06:00:07Z", card="c3", spent={"step": "review", "model": "r"}),
            line("judge", time="2026-11-01T06:00:08Z", card="c4", of="review", **j1),
            "",
        ])
        code, out, err = run("steps", data=data)
        self.assertEqual((code, err), (0, ""))
        got = [[x["step"], x.get("model"), x["time"]] for x in json.loads(out)]
        self.assertEqual(got, [
            ["judge", "j1", "2026-11-01T06:00:01Z"],
            ["review", None, "2026-11-01T06:00:03Z"],
            ["judge", "j2", "2026-11-01T06:00:02Z"],
            ["judge", "j1", "2026-11-01T06:00:04Z"],
            ["review", None, "2026-11-01T06:00:05Z"],
            ["judge", "j1", "2026-11-01T06:00:06Z"],
            ["review", "r", "2026-11-01T06:00:07Z"],
            ["judge", "j1", "2026-11-01T06:00:08Z"],
        ])
        records = os.path.join(CONVEYOR, "lib", "records.sh")
        jq = subprocess.run(["bash", "-c", 'eval "$(sed -n "/^SPENTSTEPS=/,/]\'$/p" "$1")"; jq -cs "$SPENTSTEPS"', "_", records],
                            input=data, capture_output=True, text=True, check=True)
        self.assertEqual(jq.stdout, out, "SPENTSTEPS and views.py:steps() disagreed on unpaired judge lines")

    def test_day_is_the_local_day_of_now(self):
        """Bug caught: a step that ended before the local midnight (EST5: 04:30Z is 23:30 the day before) counts toward
        today, or one after it does not; a blocked line's spent is dated by its own time when it names one; a time
        jq's fromdate does not read is no day; now that is no number is the clock now."""
        today = [line("build", time="2026-11-01T05:30:00Z"), line("blocked", time="2026-11-01T04:30:00Z", spent={"step": "fix", "time": "2026-11-01T05:00:00Z"})]
        other = [line("build", time="2026-11-01T04:30:00Z"), line("blocked", spent={"step": "fix", "time": "nope"}),
                 line("blocked", spent={"step": "fix", "time": 5}), line("build", time="2026-11-02T05:00:00Z")]
        got = json.loads(run("day", "r", "1793534400", data="\n".join(today + other))[1])
        self.assertEqual([x["time"] for x in got], ["2026-11-01T05:30:00Z", "2026-11-01T05:00:00Z"])
        now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        self.assertEqual(len(json.loads(run("day", "r", "", data=line("build", time=now))[1])), 1)
        self.assertEqual(len(json.loads(run("day", "r", "x", data=line("build", time=now))[1])), 1)


class Daemon(unittest.TestCase):
    def setUp(self):
        for p in (mock.patch.object(daemon, "REQ", None), mock.patch.dict(daemon.MODULES),
                  mock.patch.object(sys, "stdout", sys.stdout), mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)

    def rpc(self, *args, data):
        """The daemon's (exit, stdout, stderr) of a call of the module views with args and stdin data."""
        fs = [(b"M", b"views"), (b"F", b"/nowhere")] + [(b"A", a.encode()) for a in args] + [(b"D", b""), (b"I", data), (b"E", b"")]
        return rpchelp.rpc(daemon, *fs)

    def test_the_daemon_serves_the_views(self):
        """Bug caught: the daemon serves no module views, or answers it otherwise than the view run on its own: its
        stdin, its stdout, its refusal on stderr and its exit."""
        daemon.start()
        good = line("build") + "\n"
        self.assertEqual(self.rpc("steps", data=good.encode()), run("steps", data=good))
        bad = line("build", judge="x") + "\n"
        self.assertEqual(self.rpc("issue", "r", data=bad.encode()), run("issue", "r", data=bad))
        self.assertEqual(self.rpc("issue", "r", data=bad.encode())[0], 1)


class WholeReview(unittest.TestCase):
    def test_whole_line_is_a_priced_step_named_whole_review(self):
        """Bug caught (issue 3214): a parent's whole-feature review (its whole line, wrrec(), lib/whole.sh) was on no
        card page and in no cost. The engine's steps and the row's steps price it with its judge call, track.py and
        track.jq draw it as the step Whole review with its model (failed when the review did not run), and the card
        stays at the stage of its line before it."""
        lines = [line("picked", time="2026-11-01T00:00:00Z", title="t"), line("build", time="2026-11-01T00:01:00Z"),
                 line("whole", time="2026-11-02T00:00:00Z", result="kept", model="m", sec=30, usage={"output": 9}, followups=[20],
                      judge={"model": "j", "sec": 4, "usage": {"output": 1}}),
                 line("whole", time="2026-11-03T00:00:00Z", result="failed", reason="review failed", followups=[])]
        data = "\n".join(lines) + "\n"
        code, out, err = run("steps", data=data)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual([s["step"] for s in json.loads(out)], ["build", "whole", "judge", "whole"])
        records = os.path.join(CONVEYOR, "lib", "records.sh")
        spent = subprocess.run(["bash", "-c", 'eval "$(sed -n "/^SPENTSTEPS=/,/]\'$/p" "$1")"; jq -cs "$SPENTSTEPS"', "_", records],
                               input=data, capture_output=True, text=True, check=True)
        self.assertEqual(spent.stdout, out, "SPENTSTEPS's steps of the whole lines")
        code, out, err = run("rows", *ROWARGS, data=data)
        self.assertEqual((code, err), (0, ""))
        row = json.loads(out)[0]
        self.assertEqual([s["step"] for s in row["steps"]], ["build", "whole", "judge", "whole"],
                         "the Board left the whole review's judge out of daily spend")
        want = [["Whole review", "done", "m"], ["Whole review", "failed", None]]
        got = [[r["name"], r["state"], r.get("model")] for r in track.track(row, None, None)["records"] if r["name"] == "Whole review"]
        self.assertEqual(got, want, "track.py's whole records")
        recs = jq(source("jq/track.jq") + " map(track(null; null))", [row])
        got = [[r["name"], r["state"], r.get("model")] for r in json.loads(recs)[0]["records"] if r["name"] == "Whole review"]
        self.assertEqual(got, want, "track.jq's whole records")
        code, out, err = run("rows", *ROWARGS, data="\n".join(lines[:2]) + "\n")
        self.assertEqual((code, err, row["step"]), (0, "", json.loads(out)[0]["step"]), "the whole line moved the card's stage")

    def test_a_whole_line_alone_is_a_priced_step(self):
        """Bug caught (issue 3214, review E13): the whole line of a parent with no card is the first and only line of
        its card whole-<parent> (wrrun(), lib/whole.sh), and the first line was read as the card's opening alone, so
        the row had no step and the Board no price for the review. It is a step with its model and usage, which the
        Board prices; rows.jq gives the same."""
        u = {"output": 9}
        data = line("whole", time="2026-11-02T00:00:00Z", card="whole-7", issue=7, result="none", model="m", sec=30, usage=u, followups=[]) + "\n"
        want = [["whole", "m", u, 30]]
        code, out, err = run("rows", *ROWARGS, data=data)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual([[s["step"], s.get("model"), s.get("usage"), s.get("ran")] for s in json.loads(out)[0]["steps"]], want)
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input=data, capture_output=True, text=True, check=True)
        self.assertEqual([[s["step"], s.get("model"), s.get("usage"), s.get("ran")] for s in json.loads(jq.stdout)[0]["steps"]], want, "rows.jq's steps")

    def test_a_whole_line_with_ran_false_keeps_ran_false(self):
        """Bug caught (issue 3892): stepline() replaced ran with sec, so a whole line marked ran: false (failed before
        any model ran) lost ran: false before dashboard_limit_pricing.py saw it; rows.jq must match."""
        data = line("whole", time="2026-12-20T13:41:59Z", card="whole-3801", issue=3801, result="failed", ran=False, followups=[]) + "\n"
        want = [["whole", None, None, False]]
        code, out, err = run("rows", *ROWARGS, data=data)
        self.assertEqual((code, err), (0, ""))
        self.assertEqual([[s["step"], s.get("model"), s.get("usage"), s.get("ran")] for s in json.loads(out)[0]["steps"]], want)
        jq = subprocess.run(["jq", "-cs", "--argjson", "max", ROWARGS[0], *[a for n, v in zip(("nodeps", "yes", "lintyes", "shut", "ownshut", "engshut"), ROWARGS[1:])
                                                                          for a in ("--arg", n, v)], "-f", os.path.join(CONVEYOR, "jq", "rows.jq")],
                            input=data, capture_output=True, text=True, check=True)
        self.assertEqual([[s["step"], s.get("model"), s.get("usage"), s.get("ran")] for s in json.loads(jq.stdout)[0]["steps"]], want, "rows.jq's steps")


if __name__ == "__main__":
    unittest.main()
