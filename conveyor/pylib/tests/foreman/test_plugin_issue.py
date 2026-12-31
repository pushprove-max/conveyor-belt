# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/plugin_issue.py, the check that refuses filing an issue about Conveyor itself in a project that runs
Conveyor (issue 2803): its path reader (named, engine_files), the Foreman's filing hook (filing.filing, in-process, on
a `gh issue create` hook input), the research lane's filer (lanes/research-file, which files through that hook), a
checkout on the build host (read over ssh) and the Foreman's filing ask (common_filing.ask). The engine's filer, gh_write,
runs the same check: conveyor/tests/issueform.test.sh (t_pluginissuegate, t_pluginissuecopy). The engine install read is this checkout, whose
tracked files are the plugin's. The Judge seat's model is a stub at the Foreman's ask seam (CONVEYOR_FOREMAN_ASK),
which notes each record command and answers `plugin-issue --judge` with $JUDGE. Each case puts back the environment,
the module globals and the working folder. Run by conveyor/unit/unit.sh: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing.py
# unit: conveyor/pylib/foreman/common_filing.py
# unit: conveyor/pylib/foreman/filing_cause.py
# unit: conveyor/lanes/research-file
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

from pylib.foreman import common, common_filing, filing, plugin_issue, run

ROOT = os.path.dirname(common.CODE)  # this checkout: the engine install the check reads
OWN = common.plugin_repo()  # the plugin's own repository, as plugin.json names it
FORM = "\nBenefit: the lane lands where it should.\n\n## Done when\n- A test shows it.\n"
ABOUT = "Fix the push at `conveyor/lib/push.sh:917`." + FORM  # a tracked file of the plugin
MINE = "Fix `.conveyor/test-full.sh` and `scripts/fast-lane.sh`." + FORM  # the host's pack and its own script
# stub: the record commands of the Foreman's ask seam: each noted in calls; the judge's text kept in judged, its answer
# $JUDGE (fail: the call fails); control answers that the record starts new issues held.
STUB = ('echo "$CONVEYOR_REPO $CONVEYOR_CMD" >> "$T/calls"; case $CONVEYOR_CMD in "plugin-issue --judge") cat > "$T/judged"; '
        '[ "$JUDGE" != fail ] || { echo "no judge model"; exit 1; }; printf "%s\\n" "$JUDGE" ;; control) '
        'echo \'{"start":"held"}\' ;; esac')


def _git(d, remote):
    """A checkout at d whose origin is the GitHub repository remote, with scripts/fast-lane.sh."""
    os.makedirs(d + "/scripts")
    open(d + "/scripts/fast-lane.sh", "w").close()
    subprocess.run(["git", "init", "-q", d], check=True)
    subprocess.run(["git", "-C", d, "remote", "add", "origin", f"https://github.com/{remote}"], check=True)


class Base(unittest.TestCase):
    """T: a host file with two records, beta (main B, a host project: example/beta) and own (main O, whose origin is the
    plugin's own repository), and the ask seam's stub."""

    @classmethod
    def setUpClass(cls):
        cls.t = os.path.realpath(tempfile.mkdtemp())
        cls.b, cls.o = cls.t + "/beta", cls.t + "/own"
        _git(cls.b, "example/beta")
        _git(cls.o, OWN)
        os.makedirs(cls.t + "/config/conveyor")
        with open(cls.t + "/config/conveyor/host.json", "w") as f:
            json.dump({"records": [{"repo": "beta", "main": cls.b}, {"repo": "own", "main": cls.o}]}, f)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.t, True)

    def setUp(self):
        self.calls = self.t + "/calls"
        for p in (self.calls, self.t + "/judged"):
            if os.path.exists(p):
                os.remove(p)
        shutil.rmtree(self.t + "/filing", True)
        env = mock.patch.dict(os.environ, {"T": self.t, "XDG_CONFIG_HOME": self.t + "/config", "CONVEYOR_FOREMAN_ASK": STUB,
                                           "JUDGE": "project: it is about the host's own script"})
        env.start()
        self.addCleanup(env.stop)
        for k in ("CONVEYOR_FOREMAN", "CONVEYOR_LANE", "CONVEYOR_MAIN"):
            os.environ.pop(k, None)
        old = (common.HOSTF, common.FD, common.MARK, common_filing.SF, common_filing.TID, run.IN, run.VALS, run.SID)
        cwd = os.getcwd()

        def back():
            (common.HOSTF, common.FD, common.MARK, common_filing.SF, common_filing.TID, run.IN, run.VALS, run.SID) = old
            os.chdir(cwd)
        self.addCleanup(back)
        common.HOSTF, common.FD, common.MARK = self.t + "/config/conveyor/host.json", self.t, self.t + "/no-mark"
        common_filing.SF, common_filing.TID = self.t + "/filing", "x"

    def body(self, text):
        p = self.t + "/body.md"
        with open(p, "w") as f:
            f.write(text)
        return p

    def filing(self, text, main=None, options=""):
        """foreman.sh filing of `gh issue create --title 'Fast lane' --body-file <text>` run in main (B by default):
        (the hook's output as JSON, None when it printed nothing, the record commands it made)."""
        run.read_input(json.dumps({"session_id": "s1", "tool_use_id": "x", "cwd": main or self.b, "tool_input": {
            "command": f"gh issue create --title 'Fast lane' --body-file {self.body(text)}{options}"}}))
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            self.assertEqual(filing.filing(), 0, err.getvalue())
        calls = common._read(self.calls).split("\n") if os.path.exists(self.calls) else []
        return (json.loads(out.getvalue()) if out.getvalue().strip() else None), calls

    def denied(self, out):
        """The hook's refusal reason; "" when the command was let through."""
        h = (out or {}).get("hookSpecificOutput", {})
        return h.get("permissionDecisionReason", "") if h.get("permissionDecision") == "deny" else ""


class Paths(unittest.TestCase):
    def test_named_reads_only_whole_paths(self):
        # Bug caught: a path the check did not read as the plugin's (one with :<line>, or at a sentence's end) let an
        # issue about Conveyor through, and one it read in a URL, a ./ path or a variable's path refused a host's own.
        # A name with no folder (shim.sh, LICENSE) is not read, alone or before a path that is.
        files = {"conveyor/lib/push.sh", "hooks/hooks.json", "shim.sh", "LICENSE"}
        with tempfile.TemporaryDirectory() as host:
            for text, want in (("", ""), ("no path here", ""), ("`conveyor/lib/push.sh:917`", "conveyor/lib/push.sh"),
                               ("Fix `shim.sh:42`.", ""), ("See the LICENSE.", ""), ("conveyor/shim.sh", ""),
                               ("shim.sh runs conveyor/lib/push.sh", "conveyor/lib/push.sh"),
                               ("See conveyor/lib/push.sh.", "conveyor/lib/push.sh"),
                               ("https://example.com/o/r/blob/main/conveyor/lib/push.sh", ""),
                               ("./conveyor/lib/push.sh and $CODE/lib/push.sh", ""), ("conveyor/lib/push.shx", ""),
                               ("hooks/hooks.json then conveyor/lib/push.sh", "hooks/hooks.json")):
                self.assertEqual(plugin_issue.named(text, files, host), want, text)
            # A path the host checkout has too is the host's own: the next one named is the plugin's.
            os.makedirs(host + "/hooks")
            open(host + "/hooks/hooks.json", "w").close()
            self.assertEqual(plugin_issue.named("hooks/hooks.json then conveyor/lib/push.sh", files, host), "conveyor/lib/push.sh")

    def test_engine_files(self):
        # Bug caught: the plugin repository's own pack (.conveyor/) counted as the plugin's, refusing a host's issue
        # about its own pack; and a folder that is no checkout of its own listed another repository's files.
        got = plugin_issue.engine_files(ROOT)
        self.assertIn("conveyor/lib/push.sh", got)
        self.assertFalse([p for p in got if p.startswith(".conveyor/")])
        with self.assertRaises(plugin_issue.Unlisted):
            plugin_issue.engine_files(ROOT + "/conveyor")
        with tempfile.TemporaryDirectory() as d, self.assertRaises(plugin_issue.Unlisted):
            plugin_issue.engine_files(d)


class Hook(Base):
    def test_managed_filings_cannot_skip_sections_outside_foreman(self):
        for body, options, reason in (
            ("Benefit: the list loads.", "", "Done when"),
            ("## Done when\n- The list loads.", "", "Benefit:"),
            (FORM, " --label bug", "## Cause"),
        ):
            with self.subTest(reason=reason):
                out, calls = self.filing(body, options=options)
                self.assertIn(reason, self.denied(out), out)
                self.assertEqual(calls, [])

    def test_fast_lane_cannot_skip_checks_outside_host(self):
        os.environ["CONVEYOR_LANE"] = "fast"
        out, _ = self.filing("Benefit: the list loads.", options=" -R example/outside")
        self.assertIn("Done when", self.denied(out), out)

    def test_fast_lane_cannot_draw_data_without_a_writer(self):
        os.environ["CONVEYOR_LANE"] = "fast"
        out, calls = self.filing('## Controls\n- "Plan": no action\n' + FORM)
        self.assertIn("## Data", self.denied(out), out)
        self.assertEqual(calls, [], "the judge ran before the Data refusal")

    def test_outside_repo_needs_no_conveyor_sections(self):
        out, calls = self.filing("A short question.", options=" -R example/outside")
        self.assertIsNone(out)
        self.assertEqual(calls, [])

    def test_refuses_a_plugin_path(self):
        # Bug caught: the Foreman filed an issue naming a file of the engine in a host project's repository.
        out, calls = self.filing(ABOUT)
        why = self.denied(out)
        self.assertIn("it names conveyor/lib/push.sh, a file of the plugin", why)
        self.assertIn("Plugin problem (for the conveyor-belt repo):", why)
        self.assertEqual(calls, [], "the record was marked, or the judge asked, for a filing the path check refused")

    def test_files_a_new_projects_root_files(self):
        # Bug caught: a new project's issue that asks for its first .gitignore and package.json was refused, as the
        # plugin has files of those names at its root and the new checkout has none.
        self.assertLessEqual({".gitignore", "package.json"}, plugin_issue.engine_files())
        text = "Add `.gitignore` and `package.json`." + FORM
        self.assertEqual(plugin_issue.path_check("", self.b, text), "")
        out, calls = self.filing(text)
        self.assertIsNone(out)
        self.assertEqual(calls[:2], ["beta plugin-issue --judge", "beta control"])

    def test_judge_decides_on_a_name_with_no_folder(self):
        # Bug caught: a filing that names only shim.sh was refused by its name, and the judge never read its text.
        os.environ["JUDGE"] = "conveyor: the shim is Conveyor's"
        out, calls = self.filing("Fix `shim.sh`." + FORM)
        self.assertIn("the Judge seat's model says so: the shim is Conveyor's", self.denied(out))
        self.assertEqual(calls, ["beta plugin-issue --judge"], "the record was marked for a refused filing")

    def test_refuses_what_the_judge_says_is_conveyor(self):
        # Bug caught: an issue about Conveyor that names only the host's own script (the fast lane's) was filed there.
        os.environ["JUDGE"] = "conveyor: the fast lane is a lane command of Conveyor"
        out, calls = self.filing(MINE)
        self.assertIn("the Judge seat's model says so: the fast lane is a lane command of Conveyor", self.denied(out))
        self.assertEqual(calls, ["beta plugin-issue --judge"], "the record was marked for a refused filing")
        self.assertIn("Fast lane", common._read(self.t + "/judged"))
        self.assertIn("scripts/fast-lane.sh", common._read(self.t + "/judged"))

    def test_refuses_with_an_empty_records_list(self):
        # Bug caught: with {"records": []} (the last project removed) the hook found no record to set held and let
        # `gh issue create` run, so the issue it filed could start unheld and be built before the owner's yes.
        common.HOSTF = self.t + "/empty-host.json"
        with open(common.HOSTF, "w") as f:
            json.dump({"records": []}, f)
        out, calls = self.filing(MINE)
        self.assertIn(f"every record (the records of {common.HOSTF} are an empty list)", self.denied(out),
                      f"the hook let `gh issue create --title 'Fast lane' --body-file <MINE>` through with the host file "
                      f"{common.HOSTF} holding {{\"records\": []}}: {out}")
        self.assertEqual(calls, [], "a record was marked, or the judge asked, for a filing with no record to hold")

    def test_files_what_the_judge_says_is_the_project(self):
        # Bug caught: a host's issue about its own pack and scripts was refused.
        out, calls = self.filing(MINE)
        self.assertIsNone(out)
        self.assertEqual(calls[:2], ["beta plugin-issue --judge", "beta control"])

    def test_files_when_the_judge_call_fails(self):
        # Bug caught: a failed model call refused the filing, or let it go with no word that it was not checked.
        os.environ["JUDGE"] = "fail"
        out, calls = self.filing(MINE)
        self.assertEqual(self.denied(out), "")
        self.assertIn("did not run (the judge call ended 1: no judge model)", out["systemMessage"])
        self.assertEqual(calls[:2], ["beta plugin-issue --judge", "beta control"])

    def test_files_in_the_plugins_own_repository(self):
        # Bug caught: an issue about the engine filed in the plugin's own repository was refused, or judged.
        out, calls = self.filing(ABOUT, self.o)
        self.assertIsNone(out)
        self.assertEqual(calls[:1], ["own control"])

    # The three cases below: judge() through refusal(), the judge's output of several lines (its call's stderr is part
    # of it) from the stub.
    def test_refuses_a_conveyor_line_after_a_warning(self):
        # Bug caught: a warning line before `conveyor: <reason>` made the whole answer unread, so an issue about
        # Conveyor itself was filed in the host project with the UNJUDGED note.
        os.environ["JUDGE"] = "warning: the model is slow today\nconveyor: a lane command"
        why, note = plugin_issue.refusal("beta", self.b, "", MINE)
        self.assertEqual(why, plugin_issue.REFUSED.format(repo="beta", why="the Judge seat's model says so: a lane command"))
        self.assertEqual(note, "")

    def test_files_one_project_line_among_text_lines(self):
        # Bug caught: text lines around `project: <reason>` gave the filing a note that the check did not run.
        os.environ["JUDGE"] = "Reading the issue.\nproject: the host's own script\nDone."
        self.assertEqual(plugin_issue.refusal("beta", self.b, "", MINE), ("", ""))

    def test_two_verdict_lines_are_unjudged(self):
        # Bug caught: a reader of the first (or last) answer line would pick one of two verdicts that disagree.
        os.environ["JUDGE"] = "conveyor: a lane command\nproject: the host's own script"
        why, note = plugin_issue.refusal("beta", self.b, "", MINE)
        self.assertEqual(why, "")
        self.assertIn("The check whether this issue is about Conveyor itself did not run (the judge's answer is not one "
                      "line `conveyor: <reason>` or `project: <reason>`", note)


class Remote(Base):
    def remote(self):
        """A host file whose ssh target is the build host, with the checkout far/beta there (build/beta here, through
        the ssh stub) and far/own, whose origin is the plugin's own repository: far."""
        far, build = self.t + "/far", self.t + "/build"
        shutil.rmtree(far, True)
        shutil.rmtree(build, True)
        _git(build + "/beta", "example/beta")
        _git(build + "/own", OWN)
        os.makedirs(build + "/beta/hooks")
        open(build + "/beta/hooks/hooks.json", "w").close()
        with open(self.t + "/ssh.json", "w") as f:
            json.dump({"ssh": "build.example.com", "records": [{"repo": "beta", "main": far + "/beta"}]}, f)
        os.makedirs(self.t + "/bin", exist_ok=True)
        # stub: ssh, which runs the remote command here with the build host's path (far) on the local copy (build).
        with open(self.t + "/bin/ssh", "w") as f:
            f.write(f'#!/bin/bash\nf={far} b={build} c=${{@: -1}}; exec bash -c "${{c//"$f"/"$b"}}"\n')
        os.chmod(self.t + "/bin/ssh", 0o755)
        os.environ["PATH"] = self.t + "/bin" + os.pathsep + os.environ["PATH"]
        common.HOSTF = self.t + "/ssh.json"
        return far

    def test_reads_a_build_hosts_checkout_there(self):
        # Bug caught: with the belt on a build host (the host file's ssh), the check looked for the record's checkout
        # path on the Foreman's machine, found no file there, and refused the host's issue about its own hooks/hooks.json.
        far = self.remote()
        mine = "Fix `hooks/hooks.json`." + FORM
        self.assertEqual(plugin_issue.refusal("beta", far + "/beta", "", mine), ("", ""))
        self.assertEqual(common._read(self.calls).split("\n"), ["beta plugin-issue --judge"], "the judge was not asked")
        why, _ = plugin_issue.refusal("beta", far + "/beta", "", ABOUT)
        self.assertIn("it names conveyor/lib/push.sh, a file of the plugin", why)

    def test_an_empty_local_folder_of_the_path_is_not_read(self):
        # Bug caught: with the host file naming an ssh target, an empty folder of the checkout's path on the Foreman's
        # machine was read in its place: the host's own hooks/hooks.json looked missing and the filing was refused, and
        # the plugin's own checkout looked like a host project's.
        far = self.remote()
        os.makedirs(far + "/beta")
        os.makedirs(far + "/own")
        self.assertEqual(plugin_issue.refusal("beta", far + "/beta", "", "Fix `hooks/hooks.json`." + FORM), ("", ""))
        self.assertTrue(plugin_issue.is_plugin("", far + "/own"), "the remote of the build host's checkout was not read")


class Research(Base):
    """The research lane's filer (lanes/research-file --serve), which files through the Foreman's filing hook. It runs as
    a process: the hook input it builds, and the gh it runs after, are what is under test, and only the real filer makes
    them."""

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        os.makedirs(cls.b + "/.conveyor")
        with open(cls.b + "/.conveyor/project.json", "w") as f:
            json.dump({}, f)
        open(cls.b + "/.conveyor/test-full.sh", "w").close()
        subprocess.run(["git", "-C", cls.b, "add", ".conveyor", "scripts"], check=True)

    def serve(self, title, body):
        """research-file --serve given one request in checkout B: (its JSON answer, the gh stub's record or None)."""
        stub = self.t + "/bin"
        os.makedirs(stub, exist_ok=True)
        os.makedirs(self.t + "/filer", exist_ok=True)
        # stub: gh, which notes its title and body file's text and prints a link, so nothing reaches GitHub.
        with open(stub + "/gh", "w") as f:
            f.write('#!/bin/sh\n{ printf "%s\\n" "$4"; cat "$6"; } > "$T/gh"; echo https://github.com/example/beta/issues/7\n')
        os.chmod(stub + "/gh", 0o755)
        if os.path.exists(self.t + "/gh"):
            os.remove(self.t + "/gh")
        shutil.rmtree(self.t + "/tmp", True)
        os.makedirs(self.t + "/tmp")
        env = dict(os.environ, CONVEYOR_LANE="research", CONVEYOR_FOREMAN_DIR=self.t + "/filer", TMPDIR=self.t + "/tmp",
                   PATH=stub + os.pathsep + os.environ["PATH"])
        r = subprocess.run(["bash", os.path.join(common.CODE, "lanes", "research-file"), "--serve"], cwd=self.b, env=env,
                           input=json.dumps({"title": title, "body": body}) + "\n", capture_output=True, text=True,
                           timeout=60, check=False)
        got = common._read(self.t + "/gh") if os.path.exists(self.t + "/gh") else None
        return json.loads(r.stdout.strip().split("\n")[-1]), got

    def test_refuses_a_plugin_path(self):
        # Bug caught: the filer gave the hook a bare `gh issue create`, with no title or body, so an issue naming a file
        # of the engine was filed in the host project's repository unchecked.
        answer, got = self.serve("Slow push", ABOUT)
        self.assertFalse(answer["ok"], answer)
        self.assertIn("it names conveyor/lib/push.sh, a file of the plugin", answer["out"])
        self.assertIsNone(got, "gh ran for a refused filing")

    def test_missing_done_when_never_reaches_gh(self):
        answer, got = self.serve("Slow list", "Benefit: the list loads.")
        self.assertIsNone(got, "gh ran without Done when")
        self.assertFalse(answer["ok"], answer)
        self.assertIn("Done when", answer["out"])

    def test_refuses_a_body_the_hook_cannot_read(self):
        # Bug caught: a body the fence reader refuses (a <details> block) skipped the plugin check, and only the
        # Foreman's own filing checks reported the refusal, so the lane's filer posted an issue naming a file of the
        # engine unchecked.
        answer, got = self.serve("Slow push", ABOUT + "\n<details>\nThe trace.\n</details>\n")
        self.assertFalse(answer["ok"], answer)
        self.assertIn("the fence reader cannot read this body", answer["out"])
        self.assertIsNone(got, "gh ran for a body the hook could not read")

    def test_files_the_projects_own(self):
        # Bug caught: a title with a quote or a $ in it did not reach the hook whole, or gh was not given it and the body.
        title = "The lane's $HOME `x` key"
        answer, got = self.serve(title, MINE)
        self.assertEqual(got.rstrip("\n"), title + "\n" + MINE.rstrip("\n"), answer)
        self.assertIn("The lane's $HOME `x` key", common._read(self.t + "/judged"))

    def test_posts_the_body_the_judge_read(self):
        # Bug caught: the filer kept the body in the temp folder (TMPDIR), which the sandbox may write, so a sandboxed
        # process swapped it while the Judge read the original, and gh posted the swapped body unchecked.
        # stub: the judge call, which swaps each file in the lane's temp folder ($T/tmp), as a sandboxed process may,
        # only after STUB has read the Judge's input: a swap before it would have the Judge read the swapped body too.
        os.environ["CONVEYOR_FOREMAN_ASK"] = (STUB + '; case $CONVEYOR_CMD in "plugin-issue --judge") for f in "$T"/tmp/*; do '
                                              'if [ -f "$f" ]; then echo swapped > "$f"; fi; done ;; esac')
        answer, got = self.serve("Fast lane", MINE)
        self.assertIn("scripts/fast-lane.sh", common._read(self.t + "/judged"), "the Judge did not read the original")
        self.assertEqual(got.rstrip("\n"), "Fast lane\n" + MINE.rstrip("\n"), answer)

    def test_says_the_judge_did_not_run(self):
        # Bug caught: when the Judge call failed, the hook's note that the check did not run was dropped, and the filer
        # answered with the issue's link alone.
        os.environ["JUDGE"] = "fail"
        answer, got = self.serve("Fast lane", MINE)
        self.assertTrue(answer["ok"], answer)
        self.assertIsNotNone(got, "gh did not run")
        self.assertIn("https://github.com/example/beta/issues/7\n", answer["out"])
        self.assertIn("did not run (the judge call ended 1: no judge model)", answer["out"])


class Ask(Base):
    def setUp(self):
        super().setUp()
        os.environ.pop("CONVEYOR_FOREMAN_ASK")  # the seam skips an ask's filing checks: a refusal runs nothing

    def test_plan_preview_does_not_pay_the_filing_judge_twice(self):
        plan = ("beta", self.b, "planissues", self.t + "/plan.md", "--umbrella")
        with mock.patch.object(plugin_issue, "judge", return_value=("project", "")) as judge, \
                mock.patch.object(common_filing, "askfiling", return_value=0) as send:
            self.assertEqual(common_filing.ask(*plan, "--check", "Fast lane", MINE), (0, ""))
            judge.assert_not_called()
            self.assertEqual(common_filing.ask(*plan, "Fast lane", MINE), (0, ""))
            judge.assert_called_once()
            self.assertEqual(send.call_count, 2)

    def test_refuses_a_plugin_path_in_any_body(self):
        # Bug caught: `ask <project> card`, `testissue`, `parts <parent> --new` or `planissues` filed an issue naming a
        # file of the engine in a host project; the second body of a split or a plan is read too.
        for args in (("card", "Slow push", ABOUT), ("testissue", "t.test.sh", "Slow push", ABOUT),
                     ("parts", "12", "--new", "a", MINE, "b", ABOUT), ("planissues", self.t + "/plan.md", "a", MINE, "b", ABOUT)):
            err = io.StringIO()
            with redirect_stderr(err):
                self.assertEqual(common_filing.ask("beta", self.b, *args), (2, ""), err.getvalue())
            self.assertIn("foreman: not filed: Not run: beta is a project that runs Conveyor", err.getvalue())
            self.assertIn("it names conveyor/lib/push.sh", err.getvalue())

    def test_refuses_what_the_judge_says_is_conveyor(self):
        # Bug caught: an ask that files (card, parts <parent> --new) skipped the Judge seat's check, so an issue about
        # Conveyor that names only the host's own script was filed there. The judge's call is the stub's verdict here:
        # with the ask seam off, a real call would start the engine.
        for args in (("card", "Fast lane", MINE), ("parts", "12", "--new", "a", MINE, "b", MINE)):
            err = io.StringIO()
            with redirect_stderr(err), mock.patch.object(plugin_issue, "judge", return_value=("conveyor", "a lane command")):
                self.assertEqual(common_filing.ask("beta", self.b, *args), (2, ""), err.getvalue())
            self.assertIn("the Judge seat's model says so: a lane command", err.getvalue())


class Made(unittest.TestCase):
    def setUp(self):
        old = (run.IN, run.VALS, run.SID)
        self.addCleanup(lambda: setattr(run, "IN", old[0]) or setattr(run, "VALS", old[1]) or setattr(run, "SID", old[2]))

    def filed(self, cmd):
        """What filed() tells the Foreman after cmd printed one issue link, with no record to hold it in (the holds,
        the queue and filing-target.sh are the hook test's: filing-hook.test.sh)."""
        t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, t, True)
        run.read_input(json.dumps({"session_id": "s1", "tool_input": {"command": cmd},
                                   "tool_response": {"stdout": "https://github.com/o/alpha/issues/7\n"}}))
        out = io.StringIO()
        with mock.patch.object(filing, "_records", return_value=("", "")), \
                mock.patch.object(filing, "queue_again", return_value=""), \
                mock.patch.object(filing, "_sh", return_value=(0, "\n")), \
                mock.patch.object(filing.cf, "kept_file", return_value=t + "/kept"), redirect_stdout(out):
            self.assertEqual(filing.filed(), 0)
        return out.getvalue()

    def test_quoted_example_is_no_second_create(self):
        # Bug caught: filed joined the line continuation inside a quoted body before it dropped the quotes, so an
        # example `gh \<newline> issue create` in the body counted as a second filing and one linked issue drew the
        # missing-link warning. Two real calls (one in a command substitution, one split by an unquoted continuation)
        # with one link still draw it.
        self.assertEqual(self.filed("gh issue create --title t --body 'Example:\n\n gh \\\n issue create --title x --body y'"), "")
        self.assertIn("shows no link for each issue it filed",
                      self.filed('u="$(gh issue create --title a)"; gh \\\n issue create --title b'))


if __name__ == "__main__":
    unittest.main()
