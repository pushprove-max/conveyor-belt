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


if __name__ == "__main__":
    unittest.main()
