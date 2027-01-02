# SPDX-License-Identifier: Apache-2.0
"""The snapshot's lists that pylib/snapshot/parts.py reads beside the card lines: the rows' dollars when the price
table cannot run (priced()), the research lane's reports (reports()) and the whole-suite runs (fulltest(),
wholeruns()). Run by conveyor/unit/unit.sh when the module below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_partlists.py."""
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/pylib/snapshot/panels.py
import calendar
import contextlib
import fcntl
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
parts = importlib.import_module("pylib.snapshot.parts")
panels = importlib.import_module("pylib.snapshot.panels")
asmfix = importlib.import_module("pylib.tests.asmfix")
snap_panels_fix = importlib.import_module("pylib.tests.snap_panels_fix")

NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))


class Priced(unittest.TestCase):
    def test_price_table_that_cannot_run_leaves_every_dollar_out(self):
        """Bug: when the price table (dashboard_limit.py, loaded by healthin.dashboard) cannot be run, the snapshot
        failed, or kept the dollars a card's line or its running step carried. priced() gives each row with no dollars
        (the card's, each step's and live's) and no prices part, and says it priced nothing, so the totals are null.
        Here, not in views.test.sh: the snapshot loads the script in its own process, so no stub on PATH can stop it."""
        rows = [{"card": "c1", "usd": 2.0, "steps": [{"step": "build", "usd": 1.5}, {"step": "review", "usd": 0.5}]},
                {"card": "c2", "usd": 1.0, "steps": [], "live": {"step": "build", "usd": 1.0}},
                {"card": "c3", "usd": None}]
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(get=lambda k: None, clock=lambda: NOW, host=os.path.join(d, "host.json"), main=d, home=d,
                          state=os.path.join(d, "STATE"))
            with mock.patch.object(parts.healthin, "dashboard", side_effect=OSError("dashboard_limit.py does not load")):
                got = parts.priced(f, rows)
        self.assertEqual(got, ([{"card": "c1", "usd": None, "steps": [{"step": "build", "usd": None}, {"step": "review", "usd": None}]},
                                {"card": "c2", "usd": None, "steps": [], "live": {"step": "build", "usd": None}},
                                {"card": "c3", "usd": None, "steps": []}], None, False))


class Reports(unittest.TestCase):
    def test_index_is_no_report_and_gives_what_each_found(self):
        """Bugs: the research lane's reports/INDEX.md, which each session adds its report to, listed as a report, so
        Start plan's Research report could fill the brief from the index; and a report with no word of what it found,
        so its brief carried only a path the planner's worktree of main has not. found is the report's index line; a
        report the index has no line for, or a line of another shape, has none."""
        index = ("2026-12-05 reports/2026-12-05/queue.md Reduce queue snapshot latency on 500-issue repos.\n"
                 "2026-12-05 2026-12-05/plain.md\nnot a line of the index\n")
        with tempfile.TemporaryDirectory() as d:
            rw = os.path.join(d, "research")
            os.makedirs(os.path.join(rw, "reports", "2026-12-05"))
            os.makedirs(os.path.join(rw, "reports", "research"))
            for rel, text, t in (("2026-12-05/queue.md", "# Queue latency\n", NOW - 60), ("2026-12-05/plain.md", "x\n", NOW - 30),
                                 ("research/INDEX.md", "2026-12-06 next.md New finding\n", NOW),
                                 ("research/next.md", "# Next\n", NOW),
                                 ("INDEX.md", index, NOW)):
                with open(os.path.join(rw, "reports", rel), "w", encoding="utf-8") as fh:
                    fh.write(text)
                os.utime(os.path.join(rw, "reports", rel), (t, t))
            with open(os.path.join(d, "host.json"), "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"records": [{"repo": "ex", "main": d, "lanes": {"research": {"worktree": rw}}}]}))
            got = parts.reports(mock.Mock(host=os.path.join(d, "host.json"), main=d, home=d))
        self.assertEqual(got, [{"path": "reports/research/next.md", "title": "Next", "found": "New finding"},
                               {"path": "reports/2026-12-05/plain.md", "title": ""},
                               {"path": "reports/2026-12-05/queue.md", "title": "Queue latency",
                                "found": "Reduce queue snapshot latency on 500-issue repos."}])

    def test_every_report_is_listed(self):
        """Bug: the list was cut to the newest 50, so after the lane wrote 51 reports in its dated folders the oldest
        could not be picked in Start plan's Research report (the old text field took its path)."""
        with tempfile.TemporaryDirectory() as d:
            rw = os.path.join(d, "research")
            for i in range(51):
                p = os.path.join(rw, "reports", f"2026-11-{1 + i % 30:02d}", f"r{i:02d}.md")
                os.makedirs(os.path.dirname(p), exist_ok=True)
                with open(p, "w", encoding="utf-8") as fh:
                    fh.write(f"# Report {i}\n")
                os.utime(p, (NOW - 1000 + i, NOW - 1000 + i))
            with open(os.path.join(d, "host.json"), "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"records": [{"repo": "ex", "main": d, "lanes": {"research": {"worktree": rw}}}]}))
            got = parts.reports(mock.Mock(host=os.path.join(d, "host.json"), main=d, home=d))
        self.assertEqual(len(got), 51)
        self.assertEqual(got[-1], {"path": "reports/2026-11-01/r00.md", "title": "Report 0"})


class WholeRuns(unittest.TestCase):
    def test_finishing_an_older_full_test_does_not_rank_it_above_a_running_release(self):
        release = importlib.import_module("pylib.snapshot.release")
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "fulltest.jsonl")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write('{"kind":"run","started":"2026-12-07T10:00:00Z","time":"2026-12-07T12:00:00Z"}\n')
            running = {"kind": "release", "since": "2026-12-07T11:00:00Z", "ended": None}
            with mock.patch.object(release, "release", return_value=running):
                rel, full = release.suites(mock.Mock(cards=d, path=lambda k: path))
            self.assertLess(full["since"] or full["ended"], rel["since"])
            self.assertGreater(full["ended"], rel["since"])

    def test_suites_exposes_full_test_id_while_running_ended_and_dead(self):
        """Bug caught: release.suites() dropped id from running, completed, and dead full test entries, so Board
        notification readers could not match a saved same-second result to its running marker."""
        import fcntl
        release = importlib.import_module("pylib.snapshot.release")
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "fulltest.jsonl")
            f = mock.Mock(cards=d, path=lambda k: path)
            with open(path + ".running", "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"id": "run123", "how": "run", "sha": "abc", "since": "2026-12-20T02:00:00Z"}))
            with mock.patch.object(release, "release", return_value=None):
                with open(path + ".lock", "a", encoding="utf-8") as lk:
                    fcntl.flock(lk, fcntl.LOCK_EX)
                    try:
                        (running_entry,) = release.suites(f)
                    finally:
                        fcntl.flock(lk, fcntl.LOCK_UN)
                (dead_entry,) = release.suites(f)
                os.unlink(path + ".running")
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(json.dumps({"kind": "run", "id": "run123", "sha": "abc", "started": "2026-12-20T02:00:00Z", "time": "2026-12-20T02:00:00Z", "state": "passed"}) + "\n")
                (ended_entry,) = release.suites(f)
        self.assertEqual((running_entry["state"], running_entry["id"]), ("running", "run123"))
        self.assertEqual((dead_entry["state"], dead_entry["id"]), ("error", "run123"))
        self.assertEqual((ended_entry["state"], ended_entry["id"]), ("passed", "run123"))

    def test_runs_are_the_last_ten_newest_first(self):
        """Bugs: (#3062) the snapshot gave no list of whole-suite runs, so the Board could show only one starter's last
        run; and (#3062 follow-up review E1) a release killed in its suite, recorded when release-prep ran again after a
        full test had ended, is appended after that later run, so the file's order put the older end first. fullTest.runs
        is the 10 latest runs of CARDS/suite-runs.jsonl by their end (time), newest first, and of lines of one time the
        last in the file comes first: of 12 runs with no time (a bad line after run 6, left out) and 13 (10:00), 14
        (12:00) and 15 (11:00) after them, runs 14, 15 and 13, then 12 down to 6; the oldest ones, or the file's order,
        would fail it."""
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "suite-runs.jsonl"), "w", encoding="utf-8") as fh:
                fh.write("".join(f'{{"n": {i}, "kind": "release"}}\n' for i in range(1, 7)) + "not json\n"
                         + "".join(f'{{"n": {i}, "kind": "full test"}}\n' for i in range(7, 13))
                         + "".join(f'{{"n": {i}, "time": "2026-12-07T{h}:00:00Z"}}\n' for i, h in ((13, 10), (14, 12), (15, 11))))
            f = mock.Mock(cards=d, path=lambda k: os.path.join(d, "fulltest.jsonl"), get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value="true"):
                runs = parts.fulltest(f)["runs"]
        self.assertEqual([r["n"] for r in runs], [14, 15, 13, *range(12, 5, -1)])

    def test_no_file_gives_an_empty_list(self):
        """Bug (#3062): a project with no suite-runs.jsonl yet (an engine before it) must get [], not None or an error,
        so the Board falls back to fullTest.last."""
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(cards=d, path=lambda k: os.path.join(d, "fulltest.jsonl"), get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value=""):
                self.assertEqual(parts.fulltest(f)["runs"], [])

    def test_needs_you_gets_the_failures_of_a_running_suite_from_its_live_logs(self):
        """Bugs: until the first pass ended, the record of a running suite had no counts, so Push anyway named none of
        the files that had failed already; or, before its tests started, it named those in the logs of an earlier run.
        The snapshot reads the state, and the Board's panels read its record."""
        asmfix.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asmfix.fixture(d)
            head = subprocess.run(["git", "-C", os.path.join(d, "main"), "rev-parse", "HEAD"], check=True, capture_output=True,
                                  text=True).stdout.strip()
            with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as fh:
                fh.write(asmfix.line(asmfix.UNPUSHED, 6, "picked", "04:00:00", title="six") + "\n"
                         + asmfix.line(asmfix.UNPUSHED, 6, "landed", "05:00:00", sha=head, product=True) + "\n")
            asmfix.write(os.path.join(d, "cards", "fulltest", "wt.testlog", "1.log"), "TESTRUN files=3\n-- ok a.test.sh\n-- FAIL b.test.sh\n")
            conv, lim, dec, lanes, fm, _, _ = snap_panels_fix._rich_fixture()
            argv = ["--mode", "full", "--at", snap_panels_fix.AT, "--local-day", snap_panels_fix.LOCAL_DAY,
                    "--kinds", os.path.join(os.path.dirname(CONVEYOR), ".claude", "scripts", "dashboard_needs.json"),
                    "--ctl0", os.path.join(CONVEYOR, "lib", "control-defaults.json"), "--conv", os.path.join(d, "conv.json")]
            for name, value in (("lim", lim), ("dec", dec), ("lanes", lanes), ("fm", fm)):
                asmfix.write(os.path.join(d, name + ".json"), json.dumps(value))
                argv += ["--" + name, os.path.join(d, name + ".json")]
            p, started = os.path.join(st, "fulltest.jsonl"), {"suiteStarted": "2026-11-10T11:00:00Z"}
            got = []
            with open(p + ".lock", "w", encoding="utf-8") as lk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                for more in ({}, started, {**started, "counts": {"files": {"failed": ["kept.test.sh"]}}}):
                    asmfix.write(p + ".running", json.dumps({"how": "push", "since": "2026-11-10T10:59:00Z", **more}))
                    rc, out, err = asmfix.run_in(st, args)
                    self.assertEqual(rc, 0, err)
                    record = {**conv["records"][0], "snap": json.loads(out)}
                    asmfix.write(os.path.join(d, "conv.json"), json.dumps({**conv, "records": [record]}))
                    shown, why = io.StringIO(), io.StringIO()
                    with contextlib.redirect_stdout(shown), contextlib.redirect_stderr(why):
                        rc = panels.main(argv)
                    self.assertEqual(rc, 0, why.getvalue())
                    rows = json.loads(shown.getvalue())["panels"]["needs"]["data"]["cards"]["pushRuns"]
                    got.append([((r["fullTest"]["running"]["counts"] or {}).get("files") or {}).get("failed") for r in rows])
        self.assertEqual(got, [[None], [["b.test.sh"]], [["kept.test.sh"]]])

    def test_fulltest_counts_commits_behind_branch(self):
        """Bug: Push & Checks had no commit distance between the last full test run and main, so it could not show
        how many commits behind main an old run was. fulltest() sets behind on runs[0] and last only when git knows
        the count, and leaves it off when the sha is missing or unknown."""
        with tempfile.TemporaryDirectory() as d:
            repo = os.path.join(d, "repo")
            os.makedirs(repo)
            env = {**os.environ, "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
                   "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com"}

            def git_cmd(*args):
                subprocess.run(["git", "-C", repo, *args], check=True, env=env, capture_output=True)

            git_cmd("init", "-b", "main")
            git_cmd("commit", "--allow-empty", "-m", "base")
            base = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
            git_cmd("commit", "--allow-empty", "-m", "c1")
            git_cmd("commit", "--allow-empty", "-m", "c2")
            with open(os.path.join(d, "suite-runs.jsonl"), "w", encoding="utf-8") as fh:
                fh.write(f'{{"kind":"full test","sha":"{base}","state":"failed","time":"2026-12-07T10:00:00Z"}}\n')
            with open(os.path.join(d, "fulltest.jsonl"), "w", encoding="utf-8") as fh:
                fh.write(f'{{"kind":"run","sha":"{base}","state":"failed","time":"2026-12-07T10:00:00Z"}}\n')
            f = mock.Mock(cards=d, main=repo, o={"branch": "main"},
                          path=lambda k: os.path.join(d, "fulltest.jsonl"), get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value="true"):
                got = parts.fulltest(f)
            self.assertEqual(got["runs"][0]["behind"], 2)
            self.assertEqual(got["last"]["behind"], 2)
            with open(os.path.join(d, "fulltest.jsonl"), "w", encoding="utf-8") as fh:
                fh.write('{"kind":"run","sha":"deadbeefdeadbeef","state":"failed"}\n')
            with open(os.path.join(d, "suite-runs.jsonl"), "w", encoding="utf-8") as fh:
                fh.write('{"kind":"full test","state":"failed"}\n')
            with mock.patch.object(parts, "pk", return_value="true"):
                missing = parts.fulltest(f)
            self.assertNotIn("behind", missing["runs"][0])
            self.assertNotIn("behind", missing["last"])

    def test_fulltest_marks_closed_case_issues(self):
        """Bug (F3, E1): fulltest() omitted open-issue checks, then marked absent issues closed even when the open-issue
        list predated the run (the feed-cache gap) or had no read timestamp. Only a list read strictly after the run's
        time may mark an absent case issue closed=True."""
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "fulltest.jsonl")
            run = {"kind": "run", "state": "failed", "time": "2026-12-29T18:00:00Z", "cases": [
                {"case": "a: one", "verdict": "fix", "issue": 42},
                {"case": "b: two", "verdict": "fix", "issue": 77},
            ]}
            with open(p, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(run) + "\n")
            f = mock.Mock(cards=d, main=d, o={"branch": "main"}, path=lambda k: p, get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value="true"):
                fresh = parts.fulltest(f, [{"number": 42}], read_at="2026-12-29T18:00:01Z")
                stale = parts.fulltest(f, [{"number": 42}], read_at="2026-12-29T17:59:59Z")
                same_sec = parts.fulltest(f, [{"number": 42}], read_at="2026-12-29T18:00:00Z")
                no_read_at = parts.fulltest(f, [{"number": 42}], read_at=None)
                unknown = parts.fulltest(f, None, read_at="2026-12-29T18:00:01Z")
                empty_fresh = parts.fulltest(f, [], read_at="2026-12-29T18:00:01Z")
            self.assertNotIn("closed", fresh["last"]["cases"][0])
            self.assertIs(fresh["last"]["cases"][1].get("closed"), True)
            self.assertNotIn("closed", stale["last"]["cases"][1])
            self.assertNotIn("closed", same_sec["last"]["cases"][1])
            self.assertNotIn("closed", no_read_at["last"]["cases"][1])
            self.assertNotIn("closed", unknown["last"]["cases"][1])
            self.assertIs(empty_fresh["last"]["cases"][0].get("closed"), True)
            self.assertIs(empty_fresh["last"]["cases"][1].get("closed"), True)
            with open(p, "w", encoding="utf-8") as fh:
                fh.write(json.dumps({k: v for k, v in run.items() if k != "time"}) + "\n")
            with mock.patch.object(parts, "pk", return_value="true"):
                no_time = parts.fulltest(f, [{"number": 42}], read_at="2026-12-29T18:00:01Z")
            self.assertNotIn("closed", no_time["last"]["cases"][1])

    def test_fulltest_marks_closed_case_cards(self):
        """Bug (review E1): fulltest() checked only GitHub issue numbers for closed state, leaving issue-free
        Tests page fix cards (case.card) treated as open after they closed, landed, or left cards.json."""
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "fulltest.jsonl")
            run = {"kind": "run", "state": "failed", "time": "2026-12-29T18:00:00Z", "cases": [
                {"case": "a: open", "verdict": "fix", "issue": None, "card": "c-open"},
                {"case": "b: closed", "verdict": "fix", "issue": None, "card": "c-closed"},
                {"case": "c: landed", "verdict": "fix", "issue": None, "card": "c-landed"},
                {"case": "d: gone", "verdict": "fix", "issue": None, "card": "c-gone"},
            ]}
            with open(p, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(run) + "\n")
            cards = [
                {"id": "c-open", "card": "c-open-run"},
                {"id": "c-closed", "card": "c-closed-run"},
                {"id": "c-landed", "card": "c-landed-run"},
            ]
            lines = [
                {"step": "closed", "card": "c-closed-run"},
                {"step": "landed", "card": "c-landed-run"},
            ]
            f = mock.Mock(cards=d, main=d, o={"branch": "main"}, path=lambda k: p, get=lambda k: None)
            with mock.patch.object(parts, "pk", return_value="true"):
                got = parts.fulltest(f, card_lines=lines, cards=cards)["last"]["cases"]
                unknown_cards = parts.fulltest(f, card_lines=lines, cards=None)["last"]["cases"]
                unknown_lines = parts.fulltest(f, card_lines=None, cards=cards)["last"]["cases"]
            self.assertNotIn("closed", got[0])
            self.assertIs(got[1].get("closed"), True)
            self.assertIs(got[2].get("closed"), True)
            self.assertIs(got[3].get("closed"), True)
            for row in unknown_cards + unknown_lines:
                self.assertNotIn("closed", row)


class Notes(unittest.TestCase):
    def test_notes_reuses_canonical_filed_note_for_plugin_repo(self):
        """Bug: parts.notes() kept its own FILED regex matching only `filed as #<n>` directly before ` · evidence: `,
        so a note filed as `conveyor-belt #449` or `conveyor-belt #3988, held for your release. · evidence: -` stayed
        open in priceNotes/repeatNotes and left the model out of priceFiled."""
        filed_3988 = ("- 2026-12-23T15:00:00Z · card - · No built-in price for claude-new-9: the belt runs it, "
                      "filed as conveyor-belt #3988, held for your release. · evidence: -")
        filed_449 = ("- 2026-12-23T15:00:00Z · card - · No built-in price for claude-new-8: the belt runs it, "
                     "filed as conveyor-belt #449, held for your release. · evidence: -")
        other_repo = ("- 2026-12-23T15:00:00Z · card - · No built-in price for claude-new-7: the belt runs it, "
                      "filed as other-repo #12 · evidence: -")
        plain_mention = ("- 2026-12-23T15:00:00Z · card - · No built-in price for claude-new-6: see conveyor-belt #3988 "
                         "· evidence: -")
        rep_filed = ("- 2026-12-23T15:00:00Z · card c1 · Repeated block: sig-filed (3 cards in 30 days): "
                     "cause, filed as conveyor-belt #3988, held for your release. · evidence: -")
        rep_other = ("- 2026-12-23T15:00:00Z · card c2 · Repeated block: sig-open (3 cards in 30 days): "
                     "cause, filed as other-repo #12 · evidence: -")
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "plugin-bugs.md"), "w", encoding="utf-8") as fh:
                fh.write(f"{filed_3988}\n{filed_449}\n{other_repo}\n{plain_mention}\n{rep_filed}\n{rep_other}\n")
            with open(os.path.join(d, "noprice-noted"), "w", encoding="utf-8") as fh:
                fh.write("claude-new-9\nclaude-new-8\nclaude-new-7\nclaude-new-6\n")
            pn, _ = parts.notes(d, ["claude-new-9", "claude-new-8", "claude-new-7", "claude-new-6"])
        self.assertEqual(pn["notes"], [other_repo, plain_mention])
        self.assertEqual(pn["filed"], ["claude-new-8", "claude-new-9"])
        self.assertEqual(pn["repeats"], [rep_other])


if __name__ == "__main__":
    unittest.main()
