# SPDX-License-Identifier: Apache-2.0
"""Bug: a condition that names failure() but can hold in a green run let a skipped deployment count as a pass."""
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
skips = importlib.import_module("pylib.ghchecks_skips")
only_after_failure = skips.only_after_failure


class OnlyAfterFailure(unittest.TestCase):
    def test_asks_for_a_failure_in_every_part(self) -> None:
        for cond in ("failure()", "${{ failure() && runner.os == 'Linux' }}", "failure() || cancelled()"):
            self.assertTrue(only_after_failure(cond), cond)

    def test_can_hold_in_a_green_run(self) -> None:
        for cond in (None, True, "always()", "!failure()", "failure() || runner.os == 'Windows'",
                     "!(failure() && true)", "runner.os == 'failure()'", "success()"):
            self.assertFalse(only_after_failure(cond), cond)


WORKFLOW = """
on: workflow_dispatch
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Report
        run: ./report.sh
  deploy:
    runs-on: ubuntu-latest
    strategy:
      matrix: {zone: [a, b]}
    steps:
      - name: Deploy
        run: ./deploy.sh
      - name: Report
        if: failure()
        run: ./report.sh
"""


class StepsOfTheirJob(unittest.TestCase):
    """Bug: a step's condition was read from every job, so a step of one name in two jobs refused a good deployment."""

    def jobs(self, build: str, deploy: str, name: str) -> list:
        return [{"name": "build", "conclusion": "success", "steps": [{"name": "Report", "conclusion": build}]},
                {"name": name, "conclusion": "success", "steps": [
                    {"name": "Deploy", "conclusion": "success"}, {"name": "Report", "conclusion": deploy}]}]

    def test_a_step_name_in_two_jobs(self) -> None:
        for name in ("deploy", "deploy (a)"):
            self.assertTrue(skips.verdict(WORKFLOW, self.jobs("success", "skipped", name))["ok"], name)

    def test_a_skip_no_failure_explains_stays_refused(self) -> None:
        self.assertEqual(skips.verdict(WORKFLOW, self.jobs("skipped", "skipped", "deploy"))["job"], "build")
        # A name that tells no job of the file: the conditions of all jobs count.
        self.assertFalse(skips.verdict(WORKFLOW, self.jobs("success", "skipped", "zone a"))["ok"])


# %s: the name of the staging job, then of its deployment step. The run is on Linux, so that step is skipped.
RESOLVED = """
on: workflow_dispatch
jobs:
  build:
    name: Build
    runs-on: ubuntu-latest
    steps:
      - name: Compile
        run: make
      - name: Deploy
        if: failure()
        run: ./report.sh
      - name: Report
        if: failure()
        run: ./report.sh
  staging:
    name: %s
    runs-on: ubuntu-latest
    steps:
      - name: Report
        if: failure()
        run: ./report.sh
      - name: %s
        if: runner.os == 'Windows'
        run: ./deploy.sh
"""


class NamesMadeByAnExpression(unittest.TestCase):
    """Bug: a skipped deployment was excused by the failure() of another job or step, when GitHub shows a name made by an
    expression that reads like that one's name."""

    def staging(self, job: str, step: str, shown_job: str, shown_step: str) -> dict:
        def steps(*items: tuple) -> list:
            return [{"name": name, "conclusion": concl} for name, concl in items]
        return skips.verdict(RESOLVED % (job, step), [
            {"name": "Build", "conclusion": "success", "steps": steps(("Compile", "success"), ("Deploy", "skipped"), ("Report", "skipped"))},
            {"name": shown_job, "conclusion": "success", "steps": steps(("Report", "skipped"), (shown_step, "skipped"))}])

    def test_a_job_name_that_looks_like_a_matrix_job(self) -> None:
        got = self.staging("${{ format('Build ({0})', 'staging') }}", "Deploy", "Build (staging)", "Deploy")
        self.assertEqual((got["ok"], got["job"], got["step"]), (False, "Build (staging)", "Deploy"))
        self.assertIn("runner.os == 'Windows'", got["reason"])

    def test_a_job_name_that_is_another_jobs_name(self) -> None:
        self.assertFalse(self.staging("${{ format('{0}', 'Build') }}", "Deploy", "Build", "Deploy")["ok"])

    def test_a_step_name_that_is_another_steps_name(self) -> None:
        self.assertFalse(self.staging("Staging", "${{ format('{0}', 'Report') }}", "Staging", "Report")["ok"])

    def test_a_skipped_job_that_an_expression_can_name(self) -> None:
        text = """
on:
  workflow_dispatch:
    inputs:
      job: {type: string}
jobs:
  report:
    name: Report
    if: failure()
    runs-on: ubuntu-latest
    steps:
      - run: ./report.sh
  build:
    name: Build
    runs-on: ubuntu-latest
    steps:
      - name: Compile
        run: make
  deploy:
    name: ${{ inputs.job }}
    if: github.ref == 'refs/heads/production'
    runs-on: ubuntu-latest
    steps:
      - run: ./deploy.sh
"""
        ran = [{"name": "Report", "conclusion": "skipped"},
               {"name": "Build", "conclusion": "success", "steps": [{"name": "Compile", "conclusion": "success"}]}]
        self.assertFalse(skips.verdict(text, [*ran, {"name": "Report", "conclusion": "skipped"}])["ok"])
        # The report job alone has its name: its failure() still excuses it beside a job that an expression names.
        deployed = {"name": "zone a", "conclusion": "success", "steps": [{"name": "Run ./deploy.sh", "conclusion": "success"}]}
        self.assertTrue(skips.verdict(text, [*ran, deployed])["ok"])

    def test_a_matrix_job_beside_a_job_that_an_expression_names(self) -> None:
        """Bug: a matrix deployment that passed was refused, as its skipped failure report was read as the step of that
        name of the other job, which an expression names and which the run shows by itself."""
        text = """
on: workflow_dispatch
jobs:
  build:
    name: Build
    strategy:
      matrix:
        os: [linux, macos]
    runs-on: ubuntu-latest
    steps:
      - name: Deploy
        run: ./deploy.sh
      - name: Report
        if: failure()
        run: ./report.sh
  staging:
    name: ${{ format('{0}', 'Staging') }}
    runs-on: ubuntu-latest
    steps:
      - name: Report
        run: ./report.sh
"""
        def run(staging: str, *zones: str) -> dict:
            built = [{"name": f"Build ({zone})", "conclusion": "success", "steps": [
                {"name": "Deploy", "conclusion": "success"}, {"name": "Report", "conclusion": "skipped"}]} for zone in zones]
            return skips.verdict(text, [*built, {"name": staging, "conclusion": "success", "steps": [{"name": "Report", "conclusion": "success"}]}])
        self.assertEqual(run("Staging", "linux", "macos"), {"ok": True, "reason": "", "job": "", "step": ""})

    def test_a_job_with_an_expression_name_that_reads_like_one_of_the_matrix(self) -> None:
        """Bug: a matrix deployment that passed was refused, as only the names told the jobs apart, so its skipped
        report was read as that of the staging job, which shows as "build (staging)"."""
        text = """
on: workflow_dispatch
jobs:
  build:
    strategy:
      matrix:
        os: [linux, macos]
    runs-on: ubuntu-latest
    steps:
      - name: Deploy
        run: ./deploy.sh
      - name: Report
        if: failure()
        run: ./report.sh
  staging:
    name: ${{ format('build ({0})', 'staging') }}
    runs-on: ubuntu-latest
    steps:%s
      - name: Report
        run: ./report.sh
"""
        def job(name: str, *steps: tuple) -> dict:
            own = [("Set up job", "success"), *steps, ("Complete job", "success")]
            return {"name": name, "conclusion": "success", "steps": [{"name": step, "conclusion": concl} for step, concl in own]}
        built = [job(f"build ({zone})", ("Deploy", "success"), ("Report", "skipped")) for zone in ("linux", "macos")]
        self.assertEqual(skips.verdict(text % "", [*built, job("build (staging)", ("Report", "success"))]),
                         {"ok": True, "reason": "", "job": "", "step": ""})
        # Bug: a skip was excused when the two jobs have the same steps, so nothing tells whose report was skipped.
        same = "\n      - name: Deploy\n        run: ./deploy.sh"
        self.assertFalse(skips.verdict(text % same, [*built, job("build (staging)", ("Deploy", "success"), ("Report", "success"))])["ok"])
        # Bug: a skipped deployment was excused, as the staging job was ruled out by a step whose name GitHub shows in
        # another form than the parser: its Deploy was read as the matrix's, which asks for failure().
        failing = text.replace("- name: Deploy\n", "- name: Deploy\n        if: failure()\n")
        for own, name in (("name: >-\n          Audit\n          trail\n        run: ./audit.sh", "Audit trail"),
                          # GitHub cuts the name at a line break that YAML keeps: at a blank line, or in a literal text.
                          ("name: >-\n          Audit\n\n          trail\n        run: ./audit.sh", "Audit"),
                          ("name: |-\n          Audit\n          trail\n        run: ./audit.sh", "Audit"),
                          ("run: >\n          ./audit.sh\n          --all", "Run ./audit.sh --all"),
                          # GitHub keeps the spaces at the end of the line it shows, and cuts at no other character.
                          ('run: "./audit.sh  \\n./trail.sh"', "Run ./audit.sh  "),
                          ("run: >\n          ./audit.sh\n          --all  ", "Run ./audit.sh --all  "),
                          # Whether the API keeps them is not known: a run that shows none is read without them.
                          ('run: "./audit.sh  \\n./trail.sh"', "Run ./audit.sh"),
                          # A header that states the indent: these lines stand deeper, so YAML does not join them.
                          ("run: >1\n          ./audit.sh\n          --all", "Run ./audit.sh"),
                          # A tab before the header's comment: the text folds, and a stated indent counts, as without it.
                          ("run: >\t# audit\n          ./audit.sh\n          --all", "Run ./audit.sh --all"),
                          ("run: >1\t# audit\n          ./audit.sh\n          --all", "Run ./audit.sh"),
                          # A comment less deep than the text, but deeper than its key, ends the text.
                          ("run: >\n          ./audit.sh  \n         #audit", "Run ./audit.sh  "),
                          ('run: "./audit.sh\\u2028./trail.sh"', "Run ./audit.sh\u2028./trail.sh"),
                          ("name: !!str Audit\n        run: ./audit.sh", "Audit")):
            staging = f"\n      - {own}\n      - name: Deploy\n        if: ${{{{ false }}}}\n        run: ./deploy.sh"
            answer = skips.verdict(failing % staging, [job("build (linux)", ("Deploy", "skipped"), ("Report", "skipped")),
                                                       job("build (staging)", (name, "success"), ("Deploy", "skipped"), ("Report", "success"))])
            self.assertEqual((answer["ok"], answer["step"]), (False, "Deploy"), own)
        # Bug: the same skip was excused when the staging job's own name has two lines and spaces at its end.
        named = (failing % same.replace("run:", "if: ${{ false }}\n        run:")).replace(
            "${{ format('build ({0})', 'staging') }}", '"build (staging)\\neast  "')
        answer = skips.verdict(named, [job("build (staging)\neast  ", ("Deploy", "skipped"), ("Report", "success"))])
        self.assertEqual((answer["ok"], answer["step"]), (False, "Deploy"))

    def test_folded_step_names_with_one_first_line(self) -> None:
        """Bug: a deployment that passed was refused, as each of two folded names was read as its first line and any
        text, so the skipped `Notify failure` was read as `Notify success` too."""
        text = """
jobs:
  deploy:
    steps:
      - name: >-
          Notify
          failure
        if: failure()
        run: ./notify.sh failure
      - name: >-
          Notify
          success
        run: ./notify.sh success
"""
        steps = [{"name": "Notify failure", "conclusion": "skipped"}, {"name": "Notify success", "conclusion": "success"}]
        self.assertEqual(skips.verdict(text, [{"name": "deploy", "conclusion": "success", "steps": steps}]),
                         {"ok": True, "reason": "", "job": "", "step": ""})

    def test_a_script_is_read_by_the_one_name_github_gives_it(self) -> None:
        """Bug: a deployment that passed was refused, as its script also counted under names GitHub never gives it (its
        lines joined, or its end spaces dropped), and one of them was the name of the skipped failure report."""
        text = """
jobs:
  deploy:
    steps:
      - run: %s
      - name: ${{ format('Run {0}', inputs.report) }}
        if: failure()
        run: ./report.sh
"""
        for run, script, report in (('":\\necho deployed  "', "Run :", "Run : echo deployed  "),
                                    ("|\n          :\n          echo deployed", "Run :", "Run : echo deployed"),
                                    (">\n          :\n          echo deployed", "Run : echo deployed", "Run :"),
                                    ('"./deploy.sh  \\n./log.sh"', "Run ./deploy.sh  ", "Run ./deploy.sh")):
            steps = [{"name": script, "conclusion": "success"}, {"name": report, "conclusion": "skipped"}]
            self.assertEqual(skips.verdict(text % run, [{"name": "deploy", "conclusion": "success", "steps": steps}]),
                             {"ok": True, "reason": "", "job": "", "step": ""}, run)

    def test_a_failure_report_whose_script_starts_with_a_line_of_spaces(self) -> None:
        """Bug: a deployment that passed was refused, as the skipped report's script was cut at its first line break
        before the start was trimmed, so its name was read as `Run ` alone."""
        text = """
jobs:
  deploy:
    steps:
      - name: Deploy
        run: ./deploy.sh
      - run: %s
        if: failure()
"""
        steps = [{"name": "Deploy", "conclusion": "success"}, {"name": "Run ./report.sh", "conclusion": "skipped"}]
        for run in ('" \\n./report.sh"', "|2\n            \n          ./report.sh"):
            self.assertEqual(skips.verdict(text % run, [{"name": "deploy", "conclusion": "success", "steps": steps}]),
                             {"ok": True, "reason": "", "job": "", "step": ""}, run)


if __name__ == "__main__":
    unittest.main()
