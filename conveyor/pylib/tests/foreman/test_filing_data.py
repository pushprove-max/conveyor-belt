# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_data.py's Data check through its Foreman callers: the filing ask (common_filing.ask, its
`written by part <k>` bullet and a checkout on the build host), the hook's _data with a checkout on the build host, and
`conveyor.sh foreman check-issue` (check_issue.main). The hook's own runs are in conveyor/foreman/filing-hook.test.sh (t_data), the engine's
in conveyor/tests/filingdata.test.sh.
Run by conveyor/unit/unit.sh when either file changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing_data.py
# unit: conveyor/pylib/foreman/common_filing.py
# unit: conveyor/pylib/foreman/check_issue.py
# unit: conveyor/pylib/foreman/filing.py
# unit: conveyor/pylib/tests/foreman/filing_data_fixture.py
# unit: conveyor/pylib/daemon.py
# unit: conveyor/pylib/tests/rpchelp.py
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from types import SimpleNamespace
from unittest import mock

from pylib.foreman import check_issue, common, common_filing, filing, plugin_issue
from pylib.tests.foreman.filing_data_fixture import RUN, TWO, checkout, ssh

ONE = "## Cause\nNo plan is stored.\nBenefit: the owner decides.\n## Done when\n- The plan is stored.\n"


class Ask(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.m = d.name

    def ask(self, k, ssh=""):
        """common_filing.ask of a split of two parts, part 2 written by k, in the record whose main is self.m, the ssh
        target ssh: (exit, stderr, the part counts askfiling was given). Nothing runs: askfiling and the plugin check
        are the seams."""
        got, err = [], io.StringIO()
        with mock.patch.object(common_filing, "askfiling", side_effect=lambda *a, **kw: got.append(a[3]) or 0), \
                mock.patch.object(plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.object(common, "host_ssh", return_value=ssh), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "45"}), redirect_stderr(err):
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)  # patch.dict puts it back
            rc, _ = common_filing.ask("alpha", self.m, "parts", "41", "--new", "Store", ONE, "Panel", TWO.replace("<k>", k))
        return rc, err.getvalue(), got

    def test_a_part_names_another_part_of_the_same_split(self):
        # Bug caught: a part that draws data its sibling part writes had no way to say so, or named a part the split
        # does not have (part 3 of 2) and was filed, so the data had no writer in a real run.
        self.assertEqual(self.ask("part 1"), (0, "", [2]))
        rc, err, got = self.ask("part 3")
        self.assertEqual((rc, got), (2, []), err)
        self.assertIn('part 2: Not run: the `## Data` bullet "- the plan (M1-M2): written by part 3; read again: page load only" names part 3', err)

    def test_a_checkout_on_the_build_host_is_left_to_the_engine(self):
        # Bug caught: with the host file's ssh target, the record's main is a path on the build host, and the ask opened
        # it here and refused each file writer before ssh ran; the engine there checks it (issueform()). A test file is
        # no writer on either machine, so it is still refused here.
        os.rmdir(self.m)
        self.assertEqual(self.ask("lib/store.sh:store_put", "build"), (0, "", [2]))
        rc, err, got = self.ask("lib/store.test.sh:store_put", "build")
        self.assertEqual((rc, got), (2, []), err)
        self.assertIn("a test is not a writer: `lib/store.test.sh`", err)

    def test_no_file_and_no_func_name_checkout_path_and_project_record(self):
        # Bug caught (#3891): NO_FILE and NO_FUNC omitted the checkout path and project record name, so a plan filed in
        # the wrong project said "the main checkout" with no hint which checkout it read.
        h = checkout(self)
        for k, want in (
            ("lib/no-writer.sh:store_put", f"which is not a file of the main checkout `{h}` (alpha-build)"),
            ("lib/store.sh:store_get", f"which is not in `lib/store.sh` of the main checkout `{h}` (alpha-build)"),
        ):
            err = io.StringIO()
            with mock.patch.object(common_filing, "askfiling", return_value=0), \
                    mock.patch.object(plugin_issue, "refusal", return_value=("", "")), \
                    mock.patch.object(common, "host_ssh", return_value=""), \
                    mock.patch.dict(os.environ, {"ASK_LIMIT": "45"}), redirect_stderr(err):
                os.environ.pop("CONVEYOR_FOREMAN_ASK", None)
                rc, _ = common_filing.ask("alpha-build", h, "parts", "41", "--new", "Store", ONE, "Panel", TWO.replace("<k>", k))
            self.assertEqual(rc, 2)
            self.assertIn(want, err.getvalue())


class Hook(unittest.TestCase):
    def setUp(self):
        self.h = checkout(self)

    def data(self, k, line=RUN, repo="example/alpha"):
        """The hook's _data of a `gh issue create -R` filing in a record whose main is on the build host "build", its
        writer k; ssh is a stub of line. The Foreman's session and the filing the hook reads are the seams."""
        f = SimpleNamespace(card=False, ti=False, refuse="", text=common.unfenced(TWO.replace("<k>", k)))
        with mock.patch.object(common, "foreman", return_value=True), \
                mock.patch.object(filing, "filing_read", return_value=f), \
                mock.patch.object(common, "host_ssh", return_value="build"), \
                mock.patch.dict(os.environ, {"PATH": ssh(self, line) + ":" + os.environ["PATH"]}):
            return filing._data([(repo, self.h)])

    def test_the_hook_reads_the_writer_on_the_build_host(self):
        # Bug caught: with the host file's ssh target, the hook checked a writer's test rule alone, so a direct
        # `gh issue create -R` filing (no issueform() runs on it) named a file the build host's checkout does not have.
        self.assertIn(f"names `lib/no-writer.sh`, which is not a file of the main checkout `{self.h}` (alpha-build)",
                      self.data("lib/no-writer.sh:store_put", repo="alpha-build"))
        self.assertIn(f"names `store_get`, which is not in `lib/store.sh` of the main checkout `{self.h}` (alpha-build)",
                      self.data("lib/store.sh:store_get", repo="alpha-build"))
        self.assertIn("a test is not a writer: `lib/store.test.sh`", self.data("lib/store.test.sh:store_put"))
        self.assertEqual(self.data("lib/store.sh:store_put"), "")

    def test_a_build_host_that_does_not_answer_refuses(self):
        # Bug caught: a writer that could not be read on the build host (ssh fails) was let through unchecked.
        self.assertIn(f"the main checkout {self.h} could not be read on the build host build (ssh ended 255)",
                      self.data("lib/store.sh:store_put", "exit 255"))


class CheckIssue(unittest.TestCase):
    def test_check_issue_catches_missing_exceptions_before_filing(self):
        with tempfile.TemporaryDirectory() as m, mock.patch.dict(os.environ, {"CONVEYOR_MAIN": m, "XDG_CONFIG_HOME": m}):
            body = m + "/body.md"
            with open(body, "w") as f:
                f.write(ONE.replace("The plan is stored.", "README.md never says X."))
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([body]), 1, err.getvalue())
            self.assertIn("Exceptions:", err.getvalue())

    def test_unreadable_target_does_not_leave_hook_prefix_on_benefit_refusal(self):
        with tempfile.TemporaryDirectory() as m, mock.patch.dict(os.environ, {"CONVEYOR_MAIN": m, "XDG_CONFIG_HOME": m}):
            body = m + "/body.md"
            with open(body, "w") as f:
                f.write(ONE.replace("Benefit:", ""))
            with mock.patch.object(common, "records", return_value=None), redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([body, "-R", "example/alpha"]), 1)
            self.assertIn("body.md: each issue you file needs", err.getvalue())
            self.assertIn("check the project records", err.getvalue())

    def test_check_issue_reports_the_data_refusal(self):
        # Bug caught: `conveyor.sh foreman check-issue` passed a body that the hook refuses for its Data section, so the
        # Foreman's check said yes to an issue that could not be filed. The writer is read in CONVEYOR_MAIN.
        # check_issue.main reads the host file: XDG_CONFIG_HOME names a folder with none.
        with tempfile.TemporaryDirectory() as m, mock.patch.dict(os.environ, {"CONVEYOR_MAIN": m, "XDG_CONFIG_HOME": m}), \
                mock.patch.object(common, "HOSTF", ""), mock.patch.object(common, "CONVEYOR_MAIN", ""):
            os.mkdir(m + "/lib")
            with open(m + "/lib/store.sh", "w") as f:
                f.write("store_put() { :; }\n")
            subprocess.run(["git", "init", "-q", m], check=True)
            subprocess.run(["git", "-C", m, "add", "lib/store.sh"], check=True)
            for name, k in (("good.md", "lib/store.sh:store_put"), ("gone.md", "lib/store.sh:store_get")):
                with open(f"{m}/{name}", "w") as f:
                    f.write(TWO.replace("<k>", k))
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/good.md"]), 0, err.getvalue())
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/gone.md"]), 1, err.getvalue())
            self.assertIn("names `store_get`, which is not in `lib/store.sh`", err.getvalue())

    def test_check_issue_reads_the_writer_on_the_build_host_as_the_hook_does(self):
        # Bug caught: check-issue never read the host file, so with its ssh target it read the writer in this machine's
        # checkout, not in the record's main on the build host as the hook does: it refused a writer the hook let
        # file, and passed one the build host does not have. This checkout has no lib/store.sh; the host's has.
        h = checkout(self)
        with tempfile.TemporaryDirectory() as m, mock.patch.object(common, "HOSTF", ""), \
                mock.patch.object(common, "CONVEYOR_MAIN", ""), \
                mock.patch.dict(os.environ, {"CONVEYOR_MAIN": m, "XDG_CONFIG_HOME": m,
                                             "PATH": ssh(self, RUN) + ":" + os.environ["PATH"]}):
            subprocess.run(["git", "init", "-q", m], check=True)
            subprocess.run(["git", "-C", m, "remote", "add", "origin", "https://example.com/example/alpha.git"], check=True)
            os.mkdir(m + "/conveyor")
            with open(m + "/conveyor/host.json", "w") as f:
                f.write(json.dumps({"ssh": "build", "records": [{"repo": "alpha", "main": h}]}))
            for name, k in (("good.md", "lib/store.sh:store_put"), ("gone.md", "lib/no-writer.sh:store_put")):
                with open(f"{m}/{name}", "w") as f:
                    f.write(TWO.replace("<k>", k))
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/good.md"]), 0, err.getvalue())
            with redirect_stderr(io.StringIO()) as err:
                self.assertEqual(check_issue.main([m + "/gone.md"]), 1, err.getvalue())
            self.assertIn("names `lib/no-writer.sh`, which is not a file of the main checkout", err.getvalue())

    def test_two_mockup_lines_refusal_names_both_lines(self):
        # Bug caught (self-heals h55aaa5093d58): a body with two `Mockup lines:` lines (both a `none` bullet and a
        # ranged bullet) returned TWO_LINES without naming either offending line.
        from pylib.foreman import filing_data
        body = ('## Cause\nThe panel shows no plan.\nBenefit: the owner decides.\n'
                'Mockup lines: M3-5\nMockup lines: M7-9\n## Controls\n- "Plan": no action\n'
                '## Data\n- none: this part draws no data\n## Done when\n- The panel shows the plan.\n')
        why = filing_data.issue_no_data(body, None)
        self.assertIsNotNone(why)
        self.assertIn("Mockup lines: M3-5", why)
        self.assertIn("Mockup lines: M7-9", why)

    def test_inline_code_colons_backticked_writers_and_multiple_writers(self):
        # Bug caught (#4688): _BULLET rejected colons inside backticks, _FILE treated backticks as part of the path,
        # and multi-writer bullets had no valid form.
        from pylib.foreman import filing_chain, filing_data
        h = checkout(self)
        os.makedirs(h + "/.claude/scripts", exist_ok=True)
        with open(h + "/.claude/scripts/dashboard_term_state.py", "w") as f:
            f.write("def term_parse_session_fields(line):\n    pass\n")
        with open(h + "/lib/cardland.sh", "w") as f:
            f.write("land_run() { :; }\n")
        subprocess.run(["git", "-C", h, "add", ".claude/scripts/dashboard_term_state.py", "lib/cardland.sh"], check=True)
        base = "## Cause\nThe panel draws stale state.\nBenefit: accurate state.\n## Controls\n- \"Plan\": no action\n## Data\n"
        dw = "\n## Done when\n- The panel shows current state.\n"
        for bullet in (
            "- `DECLINED:`, and `mask_tokens()`: written by #4679",
            "- (`usage: { tokens, limit, pct }` ...): written by #4629",
            "- Session fields: written by `.claude/scripts/dashboard_term_state.py:term_parse_session_fields`",
            "- Both: written by lib/store.sh:store_put, lib/cardland.sh:land_run",
            "- Both: written by lib/store.sh:store_put and lib/cardland.sh:land_run",
            "- Both: written by `lib/store.sh:store_put`, and `lib/cardland.sh:land_run`",
            "- Mixed: written by `lib/store.sh:store_put` and #4679",
            "- Land word: written by lib/cardland.sh:land_run",
        ):
            with self.subTest(bullet=bullet):
                self.assertIsNone(filing_data.issue_no_data(base + bullet + dw, h))
        # Multi-writer with a part writer and backticked part writer: both filing_data and filing_chain accept/see them.
        part_body = base + "- `DECLINED:`: written by `lib/store.sh:store_put` and `part 1`" + dw
        self.assertIsNone(filing_data.issue_no_data(part_body, h, part=2, parts=2))
        self.assertIn("no Chain bullet joins `DECLINED:` from part 1 to part 2", filing_chain.chain_missing([ONE, part_body]))
        chain_body = part_body + "## Chain\n- `DECLINED:`: conveyor.sh show -> shows declined\n"
        self.assertIsNone(filing_chain.chain_missing([ONE, chain_body]))
        # Refusals: missing file, missing function, test file, bad part, bare colon, unbalanced backtick, bad separators.
        for bullet, want in (
            ("- Both: written by lib/store.sh:store_put, lib/missing.sh:fn", "names `lib/missing.sh`, which is not a file"),
            ("- Both: written by lib/store.sh:store_put and lib/cardland.sh:no_fn", "names `no_fn`, which is not in `lib/cardland.sh`"),
            ("- Both: written by lib/store.sh:store_put, `lib/store.test.sh:store_put`", "a test is not a writer: `lib/store.test.sh`"),
            ("- Both: written by lib/store.sh:store_put, part 3", "names part 3"),
            ("- bare: name: written by #4679", "is not of the form"),
            ("- Unbalanced: written by `lib/store.sh:store_put", "is not of the form"),
            ("- Trailing comma: written by lib/store.sh:store_put,", "is not of the form"),
            ("- Double comma: written by lib/store.sh:store_put, , lib/cardland.sh:land_run", "is not of the form"),
            ("- Trailing and: written by lib/store.sh:store_put and", "is not of the form"),
            ("- Comma and: written by lib/store.sh:store_put, and", "is not of the form"),
            ("- Space split: written by lib/store.sh:store_put lib/cardland.sh:land_run", "is not of the form"),
            ("- Empty backticks: written by ``", "is not of the form"),
        ):
            with self.subTest(bad_bullet=bullet):
                why = filing_data.issue_no_data(base + bullet + dw, h, part=2, parts=2)
                self.assertIsNotNone(why, bullet)
                self.assertIn(want, why, bullet)

    def test_check_issue_and_cli_name_checkout_path_and_project_record(self):
        # Bug caught (#3891): check-issue and the filing_data CLI omitted the checkout path and project record name, and
        # the CLI must read locally without touching HOSTF or SSH even when host.json names an ssh target.
        from pylib.foreman import filing_data
        h = checkout(self)
        with tempfile.TemporaryDirectory() as cfg, \
                mock.patch.object(common, "HOSTF", ""), mock.patch.object(common, "CONVEYOR_MAIN", ""), \
                mock.patch.dict(os.environ, {"CONVEYOR_MAIN": h, "XDG_CONFIG_HOME": cfg}):
            os.mkdir(cfg + "/conveyor")
            with open(cfg + "/conveyor/host.json", "w") as f:
                json.dump({"records": [{"repo": "alpha-build", "main": h}]}, f)
            for k, want in (
                ("lib/no-writer.sh:store_put", f"which is not a file of the main checkout `{h}` (alpha-build)"),
                ("lib/store.sh:store_get", f"which is not in `lib/store.sh` of the main checkout `{h}` (alpha-build)"),
            ):
                body = cfg + "/body.md"
                with open(body, "w") as f:
                    f.write(TWO.replace("<k>", k))
                with redirect_stderr(io.StringIO()) as err:
                    self.assertEqual(check_issue.main([body]), 1)
                self.assertIn(want, err.getvalue())
            # Also verify CLI uses --project and reads locally (no ssh) even when host.json has an ssh target.
            with open(cfg + "/conveyor/host.json", "w") as f:
                json.dump({"ssh": "build", "records": [{"repo": "alpha-build", "main": h}]}, f)
            for k, want in (
                ("lib/no-writer.sh:store_put", f"which is not a file of the main checkout `{h}` (alpha-build)"),
                ("lib/store.sh:store_get", f"which is not in `lib/store.sh` of the main checkout `{h}` (alpha-build)"),
            ):
                with mock.patch.object(common, "askrun", side_effect=AssertionError("CLI must not SSH")), \
                        mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(TWO.replace("<k>", k).encode()))), \
                        redirect_stdout(io.StringIO()) as out:
                    self.assertEqual(filing_data.main([h, "--project", "alpha-build"]), 1)
                self.assertIn(want, out.getvalue())
                self.assertEqual(common.HOSTF, "")


class Daemon(unittest.TestCase):
    def setUp(self):
        self.daemon = __import__("pylib.daemon", fromlist=["daemon"])
        self.rpchelp = __import__("pylib.tests.rpchelp", fromlist=["rpchelp"])
        for p in (mock.patch.object(self.daemon, "REQ", None),
                  mock.patch.dict(self.daemon.MODULES),
                  mock.patch.object(sys, "stdout", sys.stdout),
                  mock.patch.object(sys, "stderr", sys.stderr)):
            p.start()
            self.addCleanup(p.stop)
        self.daemon.start()

    def rpc(self, folder, args, data):
        fs = [(b"M", b"filing_data"), (b"F", folder.encode())]
        fs += [(b"A", a.encode()) for a in args] + [(b"D", b""), (b"I", data.encode()), (b"E", b"")]
        return self.rpchelp.rpc(self.daemon, *fs)

    def standalone(self, folder, args, data):
        conveyor = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
        r = subprocess.run([sys.executable, "-S", "-m", "pylib.foreman.filing_data", folder, *args],
                           input=data, capture_output=True, text=True,
                           env=dict(os.environ, PYTHONPATH=conveyor), check=False)
        return r.returncode, r.stdout, r.stderr

    # Bug it catches: filing_data served by the daemon drifts from standalone python3 on stdout, stderr or exit code,
    # or reuses state from an earlier checkout folder.
    def test_daemon_matches_standalone_and_isolates_folders(self):
        h1 = checkout(self)
        h2 = checkout(self)
        os.remove(os.path.join(h2, "lib", "store.sh"))
        subprocess.run(["git", "-C", h2, "rm", "-q", "lib/store.sh"], check=True)
        good = TWO.replace("<k>", "lib/store.sh:store_put")
        bad = TWO.replace("<k>", "lib/no-writer.sh:store_put")

        for folder, args, body in (
            (h1, ["0", "0", "--project", "alpha"], good),
            (h1, ["0", "0", "--project", "alpha"], bad),
            (h2, ["0", "0", "--project", "beta"], good),
            (h1, ["0", "0"], "<!--\n" + good),
            (h1, ["bad"], good),
        ):
            with self.subTest(folder=os.path.basename(folder), args=args, body=body[:20]):
                self.assertEqual(self.rpc(folder, args, body), self.standalone(folder, args, body))


if __name__ == "__main__":
    unittest.main()
