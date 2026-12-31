# SPDX-License-Identifier: Apache-2.0
"""Foreman watcher remote CI wakes (watch_jq.py, watch_record.py, watch_conveyor.py):
one wake per (repo, full_sha) on red, surviving red -> pending -> red and red -> unavailable -> red,
never waking on pending, unavailable, off, unconfigured, missing, none, green, or unknown,
and rechecking freshness against conveyor.sh health before emitting.
Run alone: python3 conveyor/pylib/tests/foreman/test_watch_remoteci.py."""
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
import importlib
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
watch_conveyor = importlib.import_module("pylib.foreman.watch_conveyor")
R = importlib.import_module("pylib.foreman.watch_record")

NOW = 1796338200
SHA1 = "a" * 40
SHA2 = "b" * 40
URL = "https://github.com/example/app/actions/runs/1002"
KINDS = os.path.join(os.path.dirname(CODE), ".claude", "scripts", "dashboard_needs.json")


def snap(remote_ci):
    return {
        "belt": [],
        "queue": {},
        "remoteCi": remote_ci,
        "health": {
            "loop": True,
            "gh": True,
            "time": "2026-12-03T22:48:00Z",
            "pushFailingSince": None,
            "state": "running",
            "blocked": [],
            "waiting": [],
            "stuck": [],
            "remoteCi": remote_ci,
        },
    }


def ci(state, sha=SHA1, url=URL, mode="on"):
    if mode != "on":
        return {"mode": mode} if mode in ("off", "unconfigured") else {"mode": mode, "state": state, "reason": "unavailable"}
    return {
        "mode": "on",
        "sha": sha,
        "names": ["ci-gate"],
        "state": state,
        "reason": f"ci-gate is {state}",
        "url": url,
        "checks": [],
        "unpushed": 0,
    }


class RemoteCiWatchTest(unittest.TestCase):
    def setUp(self):
        td = tempfile.TemporaryDirectory()
        self.addCleanup(td.cleanup)
        self.fd = td.name
        os.makedirs(os.path.join(self.fd, "pending"), exist_ok=True)
        for mod, attr, val in [
            (common, "FD", self.fd),
            (common, "PENDING", os.path.join(self.fd, "pending")),
            (R, "SEEN", os.path.join(self.fd, "conveyor-reported.txt")),
            (R, "HELDF", os.path.join(self.fd, "conveyor-held.txt")),
            (R, "KINDS", KINDS),
            (R, "RECS", [("app", "/tmp/app")]),
            (R, "PROBLEMS", watch_jq.problems()),
        ]:
            self.addCleanup(setattr, mod, attr, getattr(mod, attr))
            setattr(mod, attr, val)
        open(R.SEEN, "w", encoding="utf-8").close()

    def poll_once(self, snap_ci, health_ci=None):
        h_ci = snap_ci if health_ci is None else health_ci

        def fake_ask(_repo, _main, *args, **_kw):
            if args[0] == "snapshot":
                return 0, json.dumps(snap(snap_ci))
            if args[0] == "health":
                return 0, json.dumps({"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "remoteCi": h_ci})
            return 1, ""

        with mock.patch.object(R, "ask", side_effect=fake_ask), mock.patch.object(watch_conveyor, "ended", return_value=False):
            return watch_conveyor.Poll(NOW).run()

    def wakes(self):
        pend = os.path.join(self.fd, "pending")
        files = sorted(f for f in os.listdir(pend) if f.endswith(".wake"))
        out = []
        for name in files:
            p = os.path.join(pend, name)
            with open(p, encoding="utf-8") as fh:
                out.append(fh.read())
            os.unlink(p)
        return out

    def test_red_transitions_emit_once_per_repo_full_sha(self):
        # Bug caught: dropping remoteci:<sha> from conveyor-reported.txt on pending/unavailable polls caused duplicate wakes
        # when the same full SHA returned to red.
        self.assertEqual(self.poll_once(ci("red", SHA1)), 0)
        ws = self.wakes()
        self.assertEqual(len(ws), 1)
        self.assertIn("app: remote checks failed", ws[0])
        self.assertIn(f"remote checks failed on {SHA1}", ws[0])
        self.assertIn(URL, ws[0])

        # red -> pending -> red on same SHA
        self.assertEqual(self.poll_once(ci("pending", SHA1)), 1)
        self.assertEqual(self.wakes(), [])
        self.assertEqual(self.poll_once(ci("red", SHA1)), 1)
        self.assertEqual(self.wakes(), [])

        # red -> unavailable -> red on same SHA
        self.assertEqual(self.poll_once(ci("unavailable", SHA1)), 1)
        self.assertEqual(self.wakes(), [])
        self.assertEqual(self.poll_once(ci("red", SHA1)), 1)
        self.assertEqual(self.wakes(), [])

        # New full SHA going red emits exactly one new wake
        self.assertEqual(self.poll_once(ci("red", SHA2)), 0)
        ws2 = self.wakes()
        self.assertEqual(len(ws2), 1)
        self.assertIn(SHA2, ws2[0])

        # Already-seen SHA2 stays suppressed even if seen file is read again
        with open(R.SEEN, encoding="utf-8") as fh:
            seen = set(fh.read().splitlines())
        self.assertIn(f"app/remoteci:{SHA1}", seen)
        self.assertIn(f"app/remoteci:{SHA2}", seen)

    def test_never_wakes_on_non_red_states_or_off(self):
        # Bug caught: pending, unavailable, off, unconfigured, missing, none, green, unknown, or short SHA emitted a wake.
        for payload in (
            ci("pending"),
            ci("unavailable"),
            ci("missing"),
            ci("none", sha=""),
            ci("green"),
            ci("red", sha="a3f9c21"),
            ci("off", mode="off"),
            ci("unconfigured", mode="unconfigured"),
            ci("unknown", mode="unknown"),
        ):
            self.assertEqual(self.poll_once(payload), 1, f"unexpected wake for {payload}")
            self.assertEqual(self.wakes(), [], f"unexpected wake text for {payload}")

    def test_freshness_recheck_drops_stale_wake_and_does_not_mark_seen(self):
        # Bug caught: watcher emitted a stale remote checks wake after live health reported pending/green/off.
        self.assertEqual(self.poll_once(ci("red", SHA1), health_ci=ci("green", SHA1)), 1)
        self.assertEqual(self.wakes(), [])
        with open(R.SEEN, encoding="utf-8") as fh:
            self.assertNotIn(f"app/remoteci:{SHA1}", fh.read().splitlines())

        # When live health confirms red on SHA1, the wake is emitted and persisted.
        self.assertEqual(self.poll_once(ci("red", SHA1), health_ci=ci("red", SHA1)), 0)
        ws = self.wakes()
        self.assertEqual(len(ws), 1)
        self.assertIn(SHA1, ws[0])

    def test_url_kept_when_reason_is_long_and_non_https_dropped(self):
        # Bug caught: long failure reason truncated the run URL, or a non-https URL slipped into the wake line.
        long_ci = ci("red", SHA1, url=URL)
        long_ci["reason"] = "x" * 350
        self.assertEqual(self.poll_once(long_ci), 0)
        ws = self.wakes()
        self.assertEqual(len(ws), 1)
        self.assertIn(URL, ws[0])

        bad_url = ci("red", SHA2, url="javascript:alert(1)")
        self.assertEqual(self.poll_once(bad_url), 0)
        ws2 = self.wakes()
        self.assertEqual(len(ws2), 1)
        self.assertNotIn("javascript:", ws2[0])

    def test_repair_status_in_wake_and_no_double_wake_on_needsyou(self):
        # Bug caught: Foreman wake omitted whether a fix card was filed (or why none was), or truncated repair status
        # behind a long reason, or emitted a duplicate wake from needsYou.remoteCi.
        def snap_with_needs(rci):
            s = snap(rci)
            s["needsYou"] = {
                "remoteCi": [{
                    "name": "ci-gate",
                    "title": "Remote check ci-gate is still red after 2 landed fixes",
                    "reason": "2 landed fixes failed",
                    "url": URL,
                    "sha": SHA1,
                    "card": "c1",
                    "since": "2026-12-03T22:48:00Z",
                    "landedInRow": 2,
                }]
            }
            return s

        cases = [
            (SHA1, {"enabled": True, "checks": {"ci-gate": {"status": "filed", "card": "c-fix-1", "landedInRow": 0, "needsYou": False, "url": URL, "reason": "fix card c-fix-1 filed"}}}, "fix card c-fix-1 filed for ci-gate"),
            (SHA2, {"enabled": False, "checks": {"ci-gate": {"status": "off", "card": None, "landedInRow": 0, "needsYou": False, "url": URL, "reason": "automatic check repair is off"}}}, "no fix card filed: automatic check repair is off"),
            ("c" * 40, {"enabled": True, "checks": {"ci-gate": {"status": "limit", "card": None, "landedInRow": 2, "needsYou": True, "url": URL, "reason": "2 landed fixes in a row failed (Needs you)"}}}, "2 landed fixes in a row failed (Needs you)"),
            ("d" * 40, {"enabled": True, "checks": {"ci-gate": {"status": "error", "card": None, "landedInRow": 0, "needsYou": False, "url": URL, "reason": "cannot read card records"}}}, "no fix card filed for ci-gate: cannot read card records"),
            ("e" * 40, {"enabled": True, "checks": {"ci-gate": {"status": "error", "card": "c-fix-9", "landedInRow": 0, "needsYou": False, "url": URL, "reason": "cannot write ci-repair.json; state was not saved"}}}, "fix card c-fix-9 filed for ci-gate (cannot write ci-repair.json; state was not saved)"),
        ]
        for sha, rep, expect in cases:
            payload = ci("red", sha, url=URL)
            payload["reason"] = "x" * 350
            payload["repair"] = rep

            def fake_ask(_repo, _main, *args, _p=payload, **_kw):
                if args[0] == "snapshot":
                    return 0, json.dumps(snap_with_needs(_p))
                if args[0] == "health":
                    return 0, json.dumps({"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "remoteCi": _p})
                return 1, ""

            with mock.patch.object(R, "ask", side_effect=fake_ask), mock.patch.object(watch_conveyor, "ended", return_value=False):
                self.assertEqual(watch_conveyor.Poll(NOW).run(), 0)
            ws = self.wakes()
            self.assertEqual(len(ws), 1, f"expected single wake for {sha}: {ws}")
            self.assertEqual(len(ws[0].strip().splitlines()), 2, f"expected header + 1 row for {sha}: {ws[0]}")
            self.assertIn(expect, ws[0])
            self.assertIn(URL, ws[0])


if __name__ == "__main__":
    unittest.main()
