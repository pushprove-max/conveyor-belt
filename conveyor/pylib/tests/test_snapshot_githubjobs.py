# SPDX-License-Identifier: Apache-2.0
"""Real-caller snapshot tests for health.githubJobs, concurrent release prep in release.suites(), and snapshot-inputs.sh."""
# unit: conveyor/pylib/snapshot/githubjobs.py
# unit: conveyor/pylib/snapshot/healthin.py
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/pylib/views.py
# unit: conveyor/commands/snapshot-inputs.sh
import calendar
import fcntl
import importlib
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

githubjobs = importlib.import_module("pylib.snapshot.githubjobs")
healthin = importlib.import_module("pylib.snapshot.healthin")
healthrun = importlib.import_module("pylib.snapshot.healthrun")
release = importlib.import_module("pylib.snapshot.release")

NOW = calendar.timegm((2027, 1, 2, 12, 0, 0))


def _rec(card, issue, step, result="ok", at="2027-01-02T11:55:00Z", **extra):
    return {
        "card": card,
        "issue": issue,
        "step": step,
        "result": result,
        "sha": "",
        "reason": "",
        "repo": "example/app",
        "time": at,
        "tokens": {"claude": 0, "codex": 0},
        **extra,
    }


def _health_body(st, cards_lines, retried_lines=(), now=NOW):
    fake_f = mock.Mock(main="/repo", cards="/nonexistent", st=st, repo="example/app", nowmax=3)
    fake_f.get.return_value = None
    fake_f.o = {}
    fake_f.tun.return_value = 60
    fake_f.names.return_value = (None, "", "")
    fake_f.path.return_value = "/nonexistent-file"
    fake_th = {"type": "github", "ok": True, "reached": True, "why": None, "readAt": "1"}
    raw_lines = [json.dumps(x) for x in cards_lines]
    old_lines = [json.dumps(x) for x in retried_lines]
    r = healthrun.healthlines(raw_lines)
    old = healthrun.healthlines(old_lines)
    quiet = {k: mock.Mock(return_value=None) for k in ("blocknow", "pushing", "pushlast", "mhost", "guardhold", "capnow")}
    with mock.patch.multiple(
        healthin,
        loopruns=mock.Mock(return_value=False),
        machinedaywhy=mock.Mock(return_value=None),
        trackerhealth=mock.Mock(return_value=("github", fake_th)),
        ghok=mock.Mock(return_value=(True, "", "1")),
        ghreach=mock.Mock(return_value=True),
        machineinfo=mock.Mock(return_value=(None, None)),
        machinerefuses=mock.Mock(return_value=False),
        remoteci=mock.Mock(return_value={"mode": "unconfigured"}),
        **quiet,
    ), mock.patch.multiple(
        healthrun.procs,
        snaphook=mock.Mock(),
        dfk=mock.Mock(return_value=None),
    ), mock.patch.multiple(
        healthrun.hostcli,
        inforce=mock.Mock(return_value={"models": {}, "efforts": {}}),
        homes=mock.Mock(return_value=[]),
        routesnow=mock.Mock(return_value={}),
        guardaccts=mock.Mock(return_value=[]),
    ), mock.patch.object(healthrun, "timesadd", side_effect=lambda _f, d: d):
        m = healthrun.Machine(fake_f, {}, None, lambda: None, now)
        k = mock.Mock(redpush=[], cards="\n".join(raw_lines) + ("\n" if raw_lines else ""), unknown=None)
        v = {
            "m": m, "now": now, "files": {"live": {}, "proof": {}, "testout": {}}, "gone": [],
            "st": {"engine": None, "cards": {}}, "ahead": [], "nt": [], "has_base": False, "own": {},
            "guard": None, "pool": None, "host": None, "cyc": [], "bf": [], "pl": None, "lp": None, "lm": None,
        }
        return healthrun.body(fake_f, k, {}, r, old, v)


class GithubJobsSnapshotTest(unittest.TestCase):
    def test_all_four_sources_and_secret_exclusion(self):
        """Bug caught: healthrun.body() omitted githubJobs, leaked kind==write drafts/YAML/secrets, attached runVoid
        run IDs, rejected future drop-in kinds/states, or dropped github card check fields in views.health()."""
        with tempfile.TemporaryDirectory() as d:
            ghc = os.path.join(d, "github-checks")
            os.makedirs(ghc)
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "new", "state": "done", "step": "test",
                    "adds": True, "url": "https://github.com/example/app/actions/runs/10",
                    "workflow": None, "reason": "", "startedAt": "2027-01-02T11:50:00Z",
                    "endedAt": "2027-01-02T11:52:00Z", "secrets": ["TOKEN"], "workflowYaml": "name: secret",
                }, fh)
            with open(os.path.join(ghc, "card-setup.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "wfPath": ".github/workflows/conveyor-card-checks.yml",
                    "pr": 12, "prUrl": "https://github.com/example/app/pull/12",
                    "headSha": "a" * 40, "step": "done", "runId": "r-card-1", "runGh": "10", "runAt": 1798890600,
                }, fh)
            # Local agent drafting must be excluded.
            with open(os.path.join(ghc, "deploy-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"purpose": "deploy", "kind": "write", "state": "running"}, fh)
            with open(os.path.join(ghc, "deploy-draft.json"), "w", encoding="utf-8") as fh:
                json.dump({"workflow": "name: draft\nsecrets: SECRET_KEY"}, fh)
            # Future drop-in with runVoid setup must not attach voided run metadata.
            with open(os.path.join(ghc, "voided-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"purpose": "voided", "kind": "setup", "state": "failed", "reason": "bad"}, fh)
            with open(os.path.join(ghc, "voided-setup.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "voided", "wfPath": ".github/workflows/voided.yml", "step": "done",
                    "runVoid": True, "runId": "stale-run", "runGh": "99", "runAt": 1700000000,
                }, fh)
            # Arbitrary future drop-in runner with unknown kind and state, plus one omitting optional id.
            with open(os.path.join(ghc, "future-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "id": "future-1", "kind": "canary-matrix", "label": "Canary",
                    "workflow": ".github/workflows/canary.yml", "sha": "b" * 40,
                    "state": "awaiting-quorum", "url": "https://github.com/example/app/actions/runs/55",
                    "startedAt": "2027-01-02T11:58:00Z", "endedAt": None,
                    "done": 2, "of": 5, "unit": "shards", "job": "shard-3", "jobStep": "Verify",
                    "reason": "waiting on shard 3", "secretEnv": "MUST_NOT_LEAK",
                }, fh)
            with open(os.path.join(ghc, "canary-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"kind": "canary", "state": "queued"}, fh)
            probe_in = {
                "blob": "deadbeef", "runId": "probe-1", "at": "2027-01-02T11:50:00Z",
                "state": "passed", "url": "https://github.com/example/app/actions/runs/77",
                "checkedAt": "2027-01-02T11:51:00Z", "extra": "ignored",
            }
            with open(os.path.join(d, "suite-actions-probe.json"), "w", encoding="utf-8") as fh:
                json.dump(probe_in, fh)
            cards = [
                _rec("c-pass", 1, "github", "pass", at="2027-01-02T11:55:00Z", runId="101",
                     url="https://github.com/example/app/actions/runs/101", commit="c" * 40, branch="conveyor/ci/c-pass"),
                _rec("c-skip", 2, "github", "skipped", at="2027-01-02T11:55:00Z", skippedBy="owner", reason="skipped by owner"),
                _rec("c-old-pass", 3, "github", "pass", at="2027-01-02T11:40:00Z"),
                _rec("c-old-fail-open", 4, "github", "fail", at="2027-01-02T10:00:00Z",
                     workflow="ci.yml", job="linux", jobStep="Build", fixRound=1, fixRounds=3),
                _rec("c-old-fail-open", 4, "start", of="fix", at="2027-01-02T10:01:00Z"),
                _rec("c-old-fail-landed", 5, "github", "fail", at="2027-01-02T10:00:00Z"),
                _rec("c-old-fail-landed", 5, "landed", at="2027-01-02T10:05:00Z", sha="d" * 40),
            ]
            # Retried card whose recent github fail moved to retried.jsonl (E6) must still appear within 10 minutes.
            retried = [
                _rec("c-retried-fail", 6, "github", "fail", at="2027-01-02T11:56:00Z", reason="ci red"),
                _rec("c-retried-fail", 6, "blocked", at="2027-01-02T11:56:30Z", retriedAt="2027-01-02T11:57:00Z", reason="ci red"),
            ]
            out = _health_body(d, cards, retried_lines=retried)
            gj = out["githubJobs"]
            by_id = {j["id"]: j for j in gj["jobs"] if "id" in j}
            self.assertEqual(set(by_id), {"card", "future-1", "voided"})
            # Future drop-in omitting optional id must stay without id (E4).
            no_id = [j for j in gj["jobs"] if "id" not in j]
            self.assertEqual(no_id, [{"kind": "canary", "state": "queued"}])
            self.assertNotIn("secrets", by_id["card"])
            self.assertNotIn("workflowYaml", by_id["card"])
            self.assertEqual(by_id["card"]["runId"], "r-card-1")
            self.assertEqual(by_id["card"]["runGh"], "10")
            self.assertEqual(by_id["card"]["pr"], 12)
            # voided setup must not leak stale run metadata
            self.assertNotIn("runId", by_id["voided"])
            self.assertNotIn("runGh", by_id["voided"])
            self.assertNotIn("runAt", by_id["voided"])
            # future drop-in passed verbatim without closed allowlist
            self.assertEqual(by_id["future-1"]["kind"], "canary-matrix")
            self.assertEqual(by_id["future-1"]["state"], "awaiting-quorum")
            self.assertEqual((by_id["future-1"]["done"], by_id["future-1"]["of"], by_id["future-1"]["unit"]), (2, 5, "shards"))
            self.assertNotIn("secretEnv", by_id["future-1"])
            # probe projected to allowed fields only
            self.assertEqual(gj["probe"], {k: probe_in[k] for k in githubjobs.PROBE_FIELDS})
            # card checks: unresolved first, then recent (including retried) sorted on (time, card)
            self.assertEqual([c["card"] for c in gj["cardChecks"]], ["c-old-fail-open", "c-retried-fail", "c-pass", "c-skip"])
            self.assertTrue(gj["cardChecks"][0]["unresolved"])
            self.assertFalse(gj["cardChecks"][1]["unresolved"])
            self.assertEqual(gj["cardChecks"][1]["result"], "fail")
            self.assertEqual((gj["cardChecks"][0]["workflow"], gj["cardChecks"][0]["job"], gj["cardChecks"][0]["fixRound"]),
                             ("ci.yml", "linux", 1))
            self.assertEqual(gj["cardChecks"][2]["runId"], "101")
            self.assertEqual(gj["cardChecks"][3]["skippedBy"], "owner")

    def test_mismatched_setup_does_not_attach_run_id(self):
        """Bug caught (E3, E12): a direct CLI setup replacing card-setup.json, or an earlier failed setup left at
        dispatch when a new workflow starts, attached the wrong setup's runId/pr/wfPath to the job."""
        with tempfile.TemporaryDirectory() as d:
            ghc = os.path.join(d, "github-checks")
            os.makedirs(ghc)
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "use", "state": "done", "step": "test",
                    "adds": True, "url": "https://github.com/example/app/actions/runs/10",
                    "workflow": ".github/workflows/old.yml", "reason": "",
                    "startedAt": "2027-01-02T11:50:00Z", "endedAt": "2027-01-02T11:52:00Z",
                }, fh)
            with open(os.path.join(ghc, "card-setup.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "mode": "use", "wfPath": ".github/workflows/new.yml",
                    "pr": 99, "prUrl": "https://github.com/example/app/pull/99",
                    "headSha": "e" * 40, "step": "done", "runId": "r-direct-2", "runGh": "20",
                    "runAt": 1798890900, "at": "2027-01-02T11:55:00Z",
                }, fh)
            got = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
            self.assertEqual(got["url"], "https://github.com/example/app/actions/runs/10")
            self.assertEqual(got["workflow"], ".github/workflows/old.yml")
            self.assertNotIn("runId", got)
            self.assertNotIn("runGh", got)
            self.assertNotIn("pr", got)
            # E12: old.yml failed at dispatch, then new.yml starts with workflow=null, url=null, endedAt=null.
            with open(os.path.join(ghc, "card-setup.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "mode": "use", "wfPath": ".github/workflows/old.yml",
                    "pr": 12, "prUrl": "https://github.com/example/app/pull/12",
                    "headSha": "a" * 40, "step": "dispatch", "runId": "r-old-1", "runGh": "10",
                    "runAt": 1798890600, "at": "2027-01-02T11:50:00Z",
                }, fh)
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "use", "arg": "new.yml",
                    "state": "running", "step": "add", "adds": True, "url": None,
                    "workflow": None, "reason": "",
                    "startedAt": "2027-01-02T11:55:00Z", "endedAt": None,
                }, fh)
            got_new = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
            self.assertIsNone(got_new["workflow"])
            self.assertNotIn("runId", got_new)
            self.assertNotIn("runGh", got_new)
            self.assertNotIn("pr", got_new)
            self.assertNotIn("prUrl", got_new)
            # Even with matching workflow (e.g. mode=new, different OS), a setup written before startedAt must not attach.
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "use", "arg": "old.yml",
                    "state": "running", "step": "add", "adds": True, "url": None,
                    "workflow": None, "reason": "",
                    "startedAt": "2027-01-02T11:55:00Z", "endedAt": None,
                }, fh)
            got_stale_start = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
            self.assertNotIn("runId", got_stale_start)
            self.assertNotIn("pr", got_stale_start)
            # Bug caught (E17): retrying the same failed setup after dispatch keeps step=done without runVoid while
            # writing a new startedAt; the snapshot must keep the link to the saved GitHub run.
            with open(os.path.join(ghc, "card-setup.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "mode": "use", "wfPath": ".github/workflows/checks.yml",
                    "pr": 15, "prUrl": "https://github.com/example/app/pull/15",
                    "headSha": "c" * 40, "step": "done", "runId": "r-retry-1", "runGh": "30",
                    "runAt": 1798890600, "at": "2027-01-02T11:50:00Z",
                }, fh)
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "use", "arg": "checks.yml",
                    "state": "running", "step": "add", "adds": True, "url": None,
                    "workflow": None, "reason": "",
                    "startedAt": "2027-01-02T11:55:00Z", "endedAt": None,
                }, fh)
            got_retry = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
            self.assertEqual(got_retry["runId"], "r-retry-1")
            self.assertEqual(got_retry["runGh"], "30")
            self.assertEqual(got_retry["pr"], 15)
            # After the retry finds the run and completes, the saved run link must still attach.
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "use", "arg": "checks.yml",
                    "state": "done", "step": "test", "adds": True,
                    "url": "https://github.com/example/app/actions/runs/30",
                    "workflow": ".github/workflows/checks.yml", "reason": "",
                    "startedAt": "2027-01-02T11:55:00Z", "endedAt": "2027-01-02T11:56:00Z",
                }, fh)
            got_retry_done = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
            self.assertEqual(got_retry_done["runId"], "r-retry-1")
            self.assertEqual(got_retry_done["runGh"], "30")
            # A voided step=done setup predating startedAt (started a different setup) must still not attach.
            with open(os.path.join(ghc, "card-setup.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "mode": "new", "wfPath": ".github/workflows/conveyor-card-checks.yml",
                    "pr": 16, "prUrl": "https://github.com/example/app/pull/16",
                    "headSha": "d" * 40, "step": "done", "runVoid": True, "runId": "r-void-1", "runGh": "31",
                    "runAt": 1798890600, "at": "2027-01-02T11:50:00Z",
                }, fh)
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "purpose": "card", "kind": "setup", "mode": "new", "arg": "windows",
                    "state": "running", "step": "add", "adds": True, "url": None,
                    "workflow": None, "reason": "",
                    "startedAt": "2027-01-02T11:55:00Z", "endedAt": None,
                }, fh)
            got_voided = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
            self.assertNotIn("runId", got_voided)
            self.assertNotIn("pr", got_voided)

    def test_new_setup_racing_snapshot_never_inherits_previous_run(self):
        """Bug caught (E19): reading *-setup.json before *-job.json (or without verifying the job stayed unchanged
        across the setup read) let a new windows setup inherit an unvoided completed linux setup's runId/pr."""
        def run_real_ghc_job_start(st):
            script = (
                'set -euo pipefail; '
                f'STATE={os.path.join(st, "cards.jsonl")!r}; '
                f'CODE={CONVEYOR!r}; HERE={CONVEYOR!r}; '
                'clock() { echo "2027-01-02T11:55:00Z"; }; '
                'cc_gh() { :; }; '
                '. "$CODE/lib/githubchecks.sh"; '
                '. "$CODE/lib/ghcjobs.sh"; '
                'ghc_job_start card setup new windows >/dev/null; '
                'wait'
            )
            subprocess.run(["bash", "-c", script], check=True)

        for pause_file in ("card-job.json", "card-setup.json"):
            with self.subTest(pause_before=pause_file), tempfile.TemporaryDirectory() as d:
                ghc = os.path.join(d, "github-checks")
                os.makedirs(ghc)
                job_path = os.path.join(ghc, "card-job.json")
                setup_path = os.path.join(ghc, "card-setup.json")
                target_path = os.path.join(ghc, pause_file)
                with open(setup_path, "w", encoding="utf-8") as fh:
                    json.dump({
                        "purpose": "card", "mode": "new", "wfPath": ".github/workflows/conveyor-card-checks.yml",
                        "pr": 16, "prUrl": "https://github.com/example/app/pull/16",
                        "headSha": "d" * 40, "step": "done", "runId": "r-linux-1", "runGh": "31",
                        "runAt": 1798890600, "at": "2027-01-02T11:50:00Z",
                    }, fh)
                with open(job_path, "w", encoding="utf-8") as fh:
                    json.dump({
                        "purpose": "card", "kind": "setup", "mode": "new", "arg": "linux",
                        "state": "done", "step": "test", "adds": True,
                        "url": "https://github.com/example/app/actions/runs/31",
                        "workflow": ".github/workflows/conveyor-card-checks.yml", "reason": "",
                        "startedAt": "2027-01-02T11:49:00Z", "endedAt": "2027-01-02T11:52:00Z",
                    }, fh)
                fired = False
                real_open = os.open

                def open_with_start_race(path, flags, *args, _st=d, _target=target_path, _real_open=real_open, **kwargs):
                    nonlocal fired
                    if path == _target and not fired:
                        fired = True
                        run_real_ghc_job_start(_st)
                    return _real_open(path, flags, *args, **kwargs)

                with mock.patch("os.open", side_effect=open_with_start_race):
                    got = healthin.githubjobs(mock.Mock(st=d), [], NOW)["jobs"][0]
                self.assertTrue(fired)
                self.assertEqual(got["startedAt"], "2027-01-02T11:55:00Z")
                self.assertIsNone(got["url"])
                self.assertNotIn("runId", got)
                self.assertNotIn("runGh", got)
                self.assertNotIn("pr", got)
                self.assertNotIn("prUrl", got)

    def test_dead_lock_detection_never_creates_lock_and_rereads_under_lock(self):
        """Bug caught (E11): probing a running job created missing lock files via append mode, missed dead processes
        with a free lock, or failed to reread under the lock after a real writer finished under the same lock."""
        with tempfile.TemporaryDirectory() as d:
            ghc = os.path.join(d, "github-checks")
            os.makedirs(ghc)

            def write_job(name, state):
                p = os.path.join(ghc, f"{name}-job.json")
                with open(p, "w", encoding="utf-8") as fh:
                    json.dump({"purpose": name, "kind": "setup", "state": state, "reason": ""}, fh)
                return p

            write_job("nolock", "running")
            write_job("dead", "running")
            open(os.path.join(ghc, "dead-job.lock"), "w").close()
            write_job("live", "running")
            live_lock_path = os.path.join(ghc, "live-job.lock")
            card_lock_path = os.path.join(ghc, "card-job.lock")
            stub_here = os.path.join(d, "here")
            os.makedirs(stub_here)
            with open(os.path.join(stub_here, "conveyor.sh"), "w", encoding="utf-8") as fh:
                fh.write(
                    'test "$1" = control && test "$2" = card-checks '
                    '&& test "$3" = workflow && test "$4" = .github/workflows/conveyor-card-checks.yml\n'
                )
            writer_err = os.path.join(d, "writer.err")
            ready_r, ready_w = os.pipe()
            go_r, go_w = os.pipe()
            # Stub only external I/O (ghc_setup, ghc_job_test, HERE/conveyor.sh) so the real
            # ghc_job_start -> ghc_job_run -> ghc_job_set path holds the lock and records done.
            writer_script = (
                'set -euo pipefail; '
                f'exec {{READY_FD}}>&{ready_w} {{GO_FD}}<&{go_r}; '
                f'STATE={os.path.join(d, "cards.jsonl")!r}; '
                f'CODE={CONVEYOR!r}; HERE={stub_here!r}; '
                'clock() { echo "2027-01-02T11:55:00Z"; }; '
                'cc_gh() { "$@"; }; '
                '. "$CODE/lib/githubchecks.sh"; '
                '. "$CODE/lib/ghcjobs.sh"; '
                'ghc_setup() { '
                'ghc_save_state "$(ghc_setup_file "$1")" \'{"wfPath":".github/workflows/conveyor-card-checks.yml"}\'; '
                'printf "locked\\n" >&"$READY_FD"; '
                'IFS= read -r _ <&"$GO_FD" || true; '
                '}; '
                'ghc_job_test() { :; }; '
                'ghc_job_start card setup new linux >/dev/null; '
                'wait "$!"'
            )
            released = False
            writer_proc = None
            with open(writer_err, "w", encoding="utf-8") as err_fh:
                try:
                    writer_proc = subprocess.Popen(
                        ["bash", "-c", writer_script],
                        pass_fds=(ready_w, go_r),
                        stderr=err_fh,
                    )
                    os.close(ready_w)
                    ready_w = -1
                    os.close(go_r)
                    go_r = -1
                    ready = os.read(ready_r, 64)
                    if ready != b"locked\n":
                        err_fh.flush()
                        with open(writer_err, "r", encoding="utf-8", errors="replace") as rf:
                            self.fail(f"ghc_job_run did not reach barrier: got {ready!r}; stderr={rf.read()}")

                    reader_tid = threading.get_ident()
                    real_open = os.open

                    def open_after_writer(path, flags, *args, **kwargs):
                        nonlocal released, go_w
                        if path == card_lock_path and threading.get_ident() == reader_tid and not released:
                            # Pause at the OS open boundary after the real caller read running and before it probes the lock.
                            released = True
                            os.write(go_w, b"go\n")
                            os.close(go_w)
                            go_w = -1
                            writer_proc.wait(timeout=5)
                            self.assertEqual(writer_proc.returncode, 0)
                        return real_open(path, flags, *args, **kwargs)

                    with open(live_lock_path, "w") as live_lk:
                        fcntl.flock(live_lk, fcntl.LOCK_EX)
                        with mock.patch("os.open", side_effect=open_after_writer):
                            got = healthin.githubjobs(mock.Mock(st=d), [], NOW)
                finally:
                    for fd in (ready_r, ready_w, go_r, go_w):
                        if fd >= 0:
                            os.close(fd)
                    if writer_proc is not None and writer_proc.poll() is None:
                        writer_proc.terminate()
                        writer_proc.wait(timeout=5)
            self.assertTrue(released)
            by_id = {j["id"]: j for j in got["jobs"]}
            self.assertFalse(os.path.exists(os.path.join(ghc, "nolock-job.lock")), "reading a running job created a lock file")
            self.assertEqual(by_id["nolock"]["state"], "running")
            self.assertEqual(by_id["dead"]["state"], "failed")
            self.assertEqual(by_id["dead"]["reason"], "it stopped before it ended")
            self.assertEqual(by_id["live"]["state"], "running")
            self.assertEqual(by_id["card"]["state"], "done")
            self.assertEqual(by_id["card"]["workflow"], ".github/workflows/conveyor-card-checks.yml")
            self.assertEqual(by_id["card"]["endedAt"], "2027-01-02T11:55:00Z")

    def test_corrupt_job_and_probe_are_isolated(self):
        """Bug caught (E1, E2, E5): corrupt JSON, invalid UTF-8, NaN constants, or nested objects inside allowed fields
        crashed the snapshot, leaked secrets, or dropped healthy sibling jobs."""
        with tempfile.TemporaryDirectory() as d:
            ghc = os.path.join(d, "github-checks")
            os.makedirs(ghc)
            with open(os.path.join(ghc, "bad-job.json"), "w", encoding="utf-8") as fh:
                fh.write("{not valid json")
            with open(os.path.join(ghc, "list-job.json"), "w", encoding="utf-8") as fh:
                fh.write('["not", "a", "dict"]')
            with open(os.path.join(ghc, "utf8-job.json"), "wb") as fh:
                fh.write(b"\xff")
            with open(os.path.join(ghc, "utf8-setup.json"), "wb") as fh:
                fh.write(b"\xff")
            with open(os.path.join(ghc, "nan-job.json"), "w", encoding="utf-8") as fh:
                fh.write('{"id":"nan-1","done":NaN}')
            with open(os.path.join(ghc, "nested-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"id": "nested-1", "state": "running", "reason": {"secret": "PRIVATE"}}, fh)
            with open(os.path.join(ghc, "ok-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"id": "ok-1", "kind": "custom", "state": "running"}, fh)
            with open(os.path.join(d, "suite-actions-probe.json"), "w", encoding="utf-8") as fh:
                json.dump({"state": "passed", "url": {"secret": "PRIVATE"}}, fh)
            out = _health_body(d, [])
            gj = out["githubJobs"]
            self.assertEqual(gj["jobs"], [
                {"id": "bad", "state": "unreadable", "reason": "could not be read"},
                {"id": "list", "state": "unreadable", "reason": "could not be read"},
                {"id": "nan", "state": "unreadable", "reason": "could not be read"},
                {"id": "nested", "state": "unreadable", "reason": "could not be read"},
                {"id": "ok-1", "kind": "custom", "state": "running"},
                {"id": "utf8", "state": "unreadable", "reason": "could not be read"},
            ])
            self.assertNotIn("PRIVATE", json.dumps(gj))
            self.assertEqual(gj["probe"], {"state": "unreadable", "reason": "could not be read"})

    def test_card_checks_bounded_with_unresolved_preserved(self):
        """Bug caught: cardChecks grew unbounded, evicted unresolved failures behind newer passing cards, or let newer
        blocked failures evict an older open/repairing failure (E1)."""
        cards = [
            _rec("old-fail", 1, "github", "fail", at="2027-01-02T09:00:00Z"),
            *[_rec(f"pass-{i:02d}", i + 2, "github", "pass", at="2027-01-02T11:59:00Z") for i in range(60)],
        ]
        got = healthin.githubjobs(mock.Mock(st=""), cards, NOW)["cardChecks"]
        self.assertEqual(len(got), githubjobs.MAX_CARD_CHECKS)
        self.assertEqual(got[0]["card"], "old-fail")
        self.assertTrue(got[0]["unresolved"])
        self.assertEqual(got[1]["card"], "pass-00")

        blocked_cards = [
            _rec("old-repair", 1, "github", "fail", at="2027-01-02T09:00:00Z"),
            _rec("old-repair", 1, "start", of="fix", at="2027-01-02T09:01:00Z"),
        ]
        for i in range(githubjobs.MAX_CARD_CHECKS - 1):
            t = f"2027-01-02T10:{i:02d}:00Z"
            blocked_cards.append(_rec(f"blk-{i:02d}", i + 2, "github", "fail", at=t))
            blocked_cards.append(_rec(f"blk-{i:02d}", i + 2, "blocked", "blocked", at=t,
                                      reason="github: the check failed (ci: test), and the repair of a failed check is off (cardChecksRepair); nothing landed"))
        blocked_cards.append(_rec(
            "blk-tmo", githubjobs.MAX_CARD_CHECKS + 2, "blocked", "blocked", at="2027-01-02T10:55:00Z",
            reason="github: the run of ci.yml ended after the time limit of a test run, 3600 s (testTimeout); nothing landed",
        ))
        got_blk = healthin.githubjobs(mock.Mock(st=""), blocked_cards, NOW)["cardChecks"]
        self.assertEqual(len(got_blk), githubjobs.MAX_CARD_CHECKS)
        self.assertEqual(got_blk[0]["card"], "old-repair")
        self.assertTrue(got_blk[0]["unresolved"])
        self.assertEqual(got_blk[1]["card"], "blk-tmo")
        self.assertTrue(got_blk[1]["unresolved"])
        self.assertNotIn("blk-00", [c["card"] for c in got_blk])

    def test_concurrent_release_prep_in_suites_keeps_primary_first(self):
        """Bug caught: suites() ignored CARDS/release/prep.json beside an active deployment test, or created prep.lock
        when missing, or displaced the primary release record from index 0."""
        with tempfile.TemporaryDirectory() as d:
            rd = os.path.join(d, "cards", "release")
            os.makedirs(rd)
            ft = os.path.join(d, "fulltest.jsonl")
            f = mock.Mock(main=d, cards=os.path.join(d, "cards"), o={"branch": "main"},
                          get=lambda _k: None, path=lambda _k: ft)
            primary = {"kind": "release", "step": "release", "version": "1.1.0", "state": "running",
                       "sha": "a" * 40, "ended": None, "deploy": {"status": "running"}}
            prep = {"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "running",
                    "sha": "b" * 40, "ended": None}
            with open(os.path.join(rd, "run.json"), "w", encoding="utf-8") as fh:
                json.dump(primary, fh)
            # Without prep.json, suites() returns only the primary release.
            with open(os.path.join(rd, "lock"), "a") as lk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                got_alone = release.suites(f)
            self.assertEqual([x["version"] for x in got_alone], ["1.1.0"])
            self.assertFalse(os.path.exists(os.path.join(rd, "prep.lock")))
            # With prep.json and missing prep.lock, prep reads stopped without creating prep.lock.
            with open(os.path.join(rd, "prep.json"), "w", encoding="utf-8") as fh:
                json.dump(prep, fh)
            with open(os.path.join(rd, "lock"), "a") as lk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                got_nolock = release.suites(f)
            self.assertEqual([(x["version"], x["state"]) for x in got_nolock], [("1.1.0", "running"), ("1.2.0", "stopped")])
            self.assertFalse(os.path.exists(os.path.join(rd, "prep.lock")))
            # With both locks held, primary stays at index 0 and concurrent prep reads running.
            with open(os.path.join(rd, "lock"), "a") as lk, open(os.path.join(rd, "prep.lock"), "a") as plk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                fcntl.flock(plk, fcntl.LOCK_EX)
                got_both = release.suites(f)
            self.assertEqual([(x["version"], x["state"]) for x in got_both], [("1.1.0", "running"), ("1.2.0", "running")])
            # Bug caught (E13): prep finishing between the initial read and prep.lock acquisition reported stopped.
            prep_path = os.path.join(rd, "prep.json")
            prep_lock_path = os.path.join(rd, "prep.lock")
            writer_locked = threading.Event()
            reader_read_prep = threading.Event()

            def finish_prep_writer():
                with open(prep_lock_path, "a") as wlk:
                    fcntl.flock(wlk, fcntl.LOCK_EX)
                    writer_locked.set()
                    reader_read_prep.wait(timeout=5)
                    tmp = prep_path + ".tmp"
                    with open(tmp, "w", encoding="utf-8") as fh:
                        json.dump({**prep, "state": "passed", "ended": "2027-01-02T11:58:00Z"}, fh)
                    os.replace(tmp, prep_path)

            writer = threading.Thread(target=finish_prep_writer, daemon=True)
            writer.start()
            self.assertTrue(writer_locked.wait(timeout=5))
            reader_tid = threading.get_ident()
            real_open = os.open

            def open_after_prep_finish(path, flags, *args, **kwargs):
                if path == prep_lock_path and threading.get_ident() == reader_tid and not reader_read_prep.is_set():
                    reader_read_prep.set()
                    writer.join(timeout=5)
                    self.assertFalse(writer.is_alive())
                return real_open(path, flags, *args, **kwargs)

            with open(os.path.join(rd, "lock"), "a") as lk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                with mock.patch("os.open", side_effect=open_after_prep_finish):
                    got_raced = release.suites(f)
            self.assertEqual([(x["version"], x["state"]) for x in got_raced], [("1.1.0", "running"), ("1.2.0", "passed")])
            self.assertEqual(got_raced[1]["ended"], "2027-01-02T11:58:00Z")

    def test_concurrent_prep_ignores_stale_wt_logs_and_old_completed_prep(self):
        """Bug caught (E9, E10): concurrent prep read the primary release's older wt.testlog before prep started its
        own suite, and an old completed prep stayed in suites() when a newer release ran."""
        with tempfile.TemporaryDirectory() as d:
            rd = os.path.join(d, "cards", "release")
            wt_log = os.path.join(rd, "wt.testlog")
            os.makedirs(wt_log)
            ft = os.path.join(d, "fulltest.jsonl")
            f = mock.Mock(main=d, cards=os.path.join(d, "cards"), o={"branch": "main"},
                          get=lambda _k: None, path=lambda _k: ft)
            with open(os.path.join(wt_log, "a.log"), "w", encoding="utf-8") as fh:
                fh.write("TESTRUN cases=2\n-- ok a.test.sh\n")
            os.utime(os.path.join(wt_log, "a.log"), (NOW - 120, NOW - 120))
            os.utime(wt_log, (NOW - 120, NOW - 120))
            primary = {"kind": "release", "step": "release", "version": "1.1.0", "state": "running",
                       "sha": "a" * 40, "since": "2027-01-02T11:55:00Z", "ended": None, "deploy": {"status": "running"}}
            with open(os.path.join(rd, "run.json"), "w", encoding="utf-8") as fh:
                json.dump(primary, fh)
            # Prep without suiteStarted (or suiteStarted newer than wt.testlog) must not read primary's logs.
            for suite_started in (None, "2027-01-02T11:59:00Z"):
                prep = {"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "running",
                        "sha": "b" * 40, "since": "2027-01-02T11:58:30Z", "ended": None}
                if suite_started:
                    prep["suiteStarted"] = suite_started
                with open(os.path.join(rd, "prep.json"), "w", encoding="utf-8") as fh:
                    json.dump(prep, fh)
                with open(os.path.join(rd, "lock"), "a") as lk, open(os.path.join(rd, "prep.lock"), "a") as plk:
                    fcntl.flock(lk, fcntl.LOCK_EX)
                    fcntl.flock(plk, fcntl.LOCK_EX)
                    got = release.suites(f)
                self.assertEqual((got[1]["done"], got[1]["of"], got[1]["files"]["done"]), (0, None, 0))
            # Once wt.testlog is updated at or after suiteStarted, prep reads real progress.
            os.utime(os.path.join(wt_log, "a.log"), (NOW - 30, NOW - 30))
            with open(os.path.join(rd, "lock"), "a") as lk, open(os.path.join(rd, "prep.lock"), "a") as plk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                fcntl.flock(plk, fcntl.LOCK_EX)
                got_live = release.suites(f)
            self.assertEqual((got_live[1]["of"], got_live[1]["files"]["done"]), (2, 1))
            # Completed old prep must not appear beside a newer release (E10).
            old_prep = {"kind": "release", "step": "release-prep", "version": "1.2.0", "state": "passed",
                        "sha": "b" * 40, "since": "2027-01-02T11:00:00Z", "ended": "2027-01-02T11:10:00Z"}
            new_rel = {"kind": "release", "step": "release-prep", "version": "1.3.0", "state": "running",
                       "sha": "c" * 40, "since": "2027-01-02T11:55:00Z", "ended": None}
            with open(os.path.join(rd, "prep.json"), "w", encoding="utf-8") as fh:
                json.dump(old_prep, fh)
            with open(os.path.join(rd, "run.json"), "w", encoding="utf-8") as fh:
                json.dump(new_rel, fh)
            with open(os.path.join(rd, "lock"), "a") as lk:
                fcntl.flock(lk, fcntl.LOCK_EX)
                got_new = release.suites(f)
            self.assertEqual([x["version"] for x in got_new], ["1.3.0"])

    def test_snapshot_inputs_detects_removals_and_snapsame_expires_cardchecks(self):
        """Bug caught (E7, E8): removing a watched JSON file kept the old entry in snapinputs(), and idle snapsame()
        kept reporting a card check after its 10-minute window expired."""
        with tempfile.TemporaryDirectory() as d:
            st = os.path.join(d, "state")
            cards = os.path.join(d, "cards")
            ghc = os.path.join(st, "github-checks")
            rel = os.path.join(cards, "release")
            os.makedirs(ghc)
            os.makedirs(rel)
            os.makedirs(os.path.join(cards, "mainrun"))
            kept = os.path.join(st, "snapshot.live.json")
            open(kept, "w").close()
            old_ts = NOW - 100
            os.utime(kept, (old_ts, old_ts))
            watched = (
                os.path.join(ghc, "card-job.json"),
                os.path.join(ghc, "card-setup.json"),
                os.path.join(st, "suite-actions-probe.json"),
                os.path.join(rel, "prep.json"),
            )
            for p in watched:
                open(p, "w").close()
                os.utime(p, (old_ts, old_ts))
            base = (
                f'ST={st!r}; STATE="$ST/cards.jsonl"; CARDS={cards!r}; MAIN={d!r}; '
                'RETRIED="$ST/retried.jsonl"; CONTROL="$ST/control.json"; ISSUESREAD="$ST/issuesread.json"; '
                f'DISPATCHLOG="$ST/dispatch.jsonl"; HOST={os.path.join(d, "host.json")!r}; TESTACTS="$ST/testactions"; '
                f'GHLIMIT="$ST/ghlimit"; KEPT={kept!r}; HERE={CONVEYOR!r}; '
                f'export XDG_CACHE_HOME={os.path.join(d, "cache")!r}; DEFAULT_VERSION="$ST/dv"; '
                '. "$HERE/commands/snapshot-inputs.sh"; '
            )
            # Save the initial presence manifest via snapghclist (matching snapmake()).
            subprocess.run(["bash", "-c", base + 'snapghclist > "$KEPTGHC"'], check=True)
            self.assertNotEqual(subprocess.run(["bash", "-c", base + "snapinputs"], check=False).returncode, 0)
            # Adding or removing ignored files must not trigger a rebuild.
            for ign in (os.path.join(ghc, "card-job.log"), os.path.join(ghc, "card-job.lock"), os.path.join(ghc, "deploy-draft.json")):
                open(ign, "w").close()
                os.utime(ign, (old_ts, old_ts))
                self.assertNotEqual(subprocess.run(["bash", "-c", base + "snapinputs"], check=False).returncode, 0, ign)
                os.unlink(ign)
                self.assertNotEqual(subprocess.run(["bash", "-c", base + "snapinputs"], check=False).returncode, 0, ign)
            # Removing each watched JSON file must trigger a rebuild (rc == 0).
            for p in watched:
                os.unlink(p)
                rc = subprocess.run(["bash", "-c", base + "snapinputs"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode
                self.assertEqual(rc, 0, f"removing {os.path.basename(p)} did not trigger snapinputs()")
                open(p, "w").close()
                os.utime(p, (old_ts, old_ts))
            # Run the real snapsame() from commands/snapshot.sh against fresh vs expired cardChecks (E7).
            subprocess.run(["git", "init", "-q", d], check=True)
            remotes_dir = os.path.join(d, ".git", "refs", "remotes")
            os.makedirs(remotes_dir, exist_ok=True)
            now_real = int(time.time())
            os.utime(remotes_dir, (now_real - 60, now_real - 60))
            with open(os.path.join(st, "loop.json"), "w", encoding="utf-8") as fh:
                fh.write('{"cards":[]}\n')
            with open(kept + ".gh", "w", encoding="utf-8") as fh:
                fh.write("sum\n")
            fresh_t = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now_real - 60))
            expired_t = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now_real - 601))
            os.utime(kept + ".gh", (now_real, now_real))
            snapsame_cmd = (
                f'MAIN={d!r}; CARDS={cards!r}; ST={st!r}; KEPT={kept!r}; GHLIMIT={os.path.join(d, "ghlimit")!r}; SNAPIDLE=900; NOW_REAL={now_real}; '
                'p_mtimes() { printf "%s 0\\n" "$NOW_REAL"; }; p_newer() { true; }; snapghsame() { true; }; '
                'packget() { on=off; }; surveyon() { echo off; }; '
                f'eval "$(awk \'/^snapsame\\(\\)/{{p=1}} p{{print}} p&&/^}}$/{{exit}}\' {os.path.join(CONVEYOR, "commands", "snapshot.sh")!r})"; '
                'snapsame'
            )
            with open(kept, "w", encoding="utf-8") as fh:
                json.dump({"health": {"githubJobs": {"cardChecks": [{"time": fresh_t, "unresolved": False}]}}}, fh)
            os.utime(kept, (now_real + 1, now_real + 1))
            self.assertEqual(
                subprocess.run(["bash", "-c", snapsame_cmd], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode,
                0,
                "snapsame() did not keep a snapshot with a cardCheck still inside its 10-minute window",
            )
            with open(kept, "w", encoding="utf-8") as fh:
                json.dump({"health": {"githubJobs": {"cardChecks": [{"time": expired_t, "unresolved": False}]}}}, fh)
            os.utime(kept, (now_real + 1, now_real + 1))
            self.assertNotEqual(
                subprocess.run(["bash", "-c", snapsame_cmd], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode,
                0,
                "snapsame() reused a snapshot whose cardCheck aged past its 10-minute window",
            )

    def test_snapshot_inputs_matches_only_json_state_files(self):
        """Bug caught: snapshot-inputs.sh missed *-job.json/*-setup.json/probe/prep.json or triggered on log/lock files."""
        with tempfile.TemporaryDirectory() as d:
            st = os.path.join(d, "state")
            cards = os.path.join(d, "cards")
            ghc = os.path.join(st, "github-checks")
            rel = os.path.join(cards, "release")
            os.makedirs(ghc)
            os.makedirs(rel)
            kept = os.path.join(st, "snapshot.live.json")
            open(kept, "w").close()
            old_ts = NOW - 100
            os.utime(kept, (old_ts, old_ts))
            script = (
                f'ST={st!r}; STATE="$ST/cards.jsonl"; CARDS={cards!r}; MAIN={d!r}; '
                'RETRIED="$ST/retried.jsonl"; CONTROL="$ST/control.json"; ISSUESREAD="$ST/issuesread.json"; '
                f'DISPATCHLOG="$ST/dispatch.jsonl"; HOST={os.path.join(d, "host.json")!r}; TESTACTS="$ST/testactions"; '
                f'GHLIMIT="$ST/ghlimit"; KEPT={kept!r}; HERE={CONVEYOR!r}; '
                f'export XDG_CACHE_HOME={os.path.join(d, "cache")!r}; DEFAULT_VERSION="$ST/dv"; '
                '. "$HERE/commands/snapshot-inputs.sh"; snapinputs'
            )

            def check(path, want):
                # Touch path newer than kept and test snapinputs().
                open(path, "w").close()
                os.utime(path, (NOW, NOW))
                os.utime(ghc, (NOW, NOW))
                rc = subprocess.run(["bash", "-c", script], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode
                os.unlink(path)
                self.assertEqual(rc == 0, want, f"snapinputs() for {os.path.basename(path)} returned rc={rc}, expected match={want}")

            for hit in (
                os.path.join(ghc, "card-job.json"),
                os.path.join(ghc, "card-setup.json"),
                os.path.join(ghc, "future-job.json"),
                os.path.join(st, "suite-actions-probe.json"),
                os.path.join(rel, "prep.json"),
            ):
                check(hit, True)
            for miss in (
                os.path.join(ghc, "card-job.log"),
                os.path.join(ghc, "card-job.lock"),
                os.path.join(ghc, "card-job.err"),
                os.path.join(ghc, "deploy-draft.json"),
                os.path.join(rel, "prep.lock"),
            ):
                check(miss, False)


if __name__ == "__main__":
    unittest.main()
