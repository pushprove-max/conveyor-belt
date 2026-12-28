# SPDX-License-Identifier: Apache-2.0
"""Drift watch totals and the snapshot cache."""
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/bench/drift.sh
import calendar
import importlib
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
release = importlib.import_module("pylib.snapshot.release")
enc = importlib.import_module("pylib.snapshot.jqv").enc

# Two engine commits; the later one's card landed after a 120 s wait (waitSec) and a retried one closed after 60 s;
# a line with no card, an empty retried file and a quote in a title are the odd data.
DRIFTCARDS = [json.dumps(o, separators=(",", ":")) for o in (
    {"card": "a", "issue": 1, "step": "worktree", "time": "2026-11-10T01:00:00Z", "engine": "aaaa1111", "tokens": {"claude": 1}},
    {"card": "a", "issue": 1, "step": "landed", "time": "2026-11-10T01:30:00Z", "waitSec": 30, "tokens": {"claude": 5}},
    {"card": "b", "issue": 2, "step": "worktree", "time": "2026-11-10T02:00:00Z", "engine": "bbbb2222", "title": "say \"hi\""},
    {"card": "b", "issue": 2, "step": "review", "time": "2026-11-10T02:10:00Z", "tokens": {"codex": 3}},
    {"card": "b", "issue": 2, "step": "landed", "time": "2026-11-10T02:30:00Z", "waitSec": 120},
    {"issue": 3, "step": "landed", "time": "2026-11-10T02:40:00Z"})]
DRIFTOLD = [json.dumps(o, separators=(",", ":")) for o in (
    {"card": "c", "issue": 4, "step": "worktree", "time": "2026-11-10T03:00:00Z", "engine": "bbbb2222"},
    {"card": "c", "issue": 4, "step": "closed", "time": "2026-11-10T03:20:00Z", "waitSec": 60})]


def cli_drift(cards):
    script = os.path.join(CONVEYOR, "bench", "drift.sh")
    cli = subprocess.run(["bash", script, "--json", "-"], input="\n".join(cards), text=True, capture_output=True, check=True)
    return json.loads(cli.stdout)


class Drift(unittest.TestCase):
    def test_blocked_reviews_keep_spent_checks_without_doubling_copied_tokens(self):
        part = {"usage": {"input": 1000, "write": 0, "output": 10, "read": 9000}}
        spent = {"step": "review", "tokens": {"codex": 1100}, "stats": {"approvals": {"parts": [part]}}}

        def blocked(card, engine):
            return [enc({"card": card, "step": "worktree", "engine": engine, "time": f"2026-11-10T0{card}:00:00Z"}),
                    enc({"card": card, "step": "blocked", "time": f"2026-11-10T0{card}:30:00Z",
                         "tokens": spent["tokens"], "spent": spent})]

        old, current = blocked("1", "aaaa1111"), blocked("2", "bbbb2222")
        with tempfile.TemporaryDirectory() as t:
            f = mock.Mock(state=os.path.join(t, "state"))
            # The old key already included the blocked lines, but its totals missed spent checks.
            key = release.cksum(("\n".join([*map(enc, current), *old]) + "\n").encode())
            stale = {group: {"tokens": 1100, "waited": 0} for group in ("before", "after")}
            with open(f.state + ".drift", "w", encoding="utf-8") as cache:
                cache.write(f"{key}\n{enc(stale)}\n")
            got = release.driftof(f, current, old)
        self.assertEqual([r[group]["tokens"] for r in (got, cli_drift(old + current)) for group in ("before", "after")],
                         [2110, 2110, 2110, 2110])

    def test_drift_counts_safety_checks_added_after_caching(self):
        review = json.loads(DRIFTCARDS[3])
        part = {"usage": {"input": 1000, "write": 2, "output": 10, "read": 9000}}
        review["stats"] = {"approvals": {"parts": [part, part]}}
        cards = DRIFTCARDS.copy()
        cards[3] = enc(review)
        with tempfile.TemporaryDirectory() as t:
            f = mock.Mock(state=os.path.join(t, "state"))
            release.driftof(f, DRIFTCARDS, [])
            got = release.driftof(f, cards, [])
        self.assertEqual((got["after"]["tokens"], cli_drift(cards)["after"]["tokens"]), (2027, 2027))

    def test_driftof(self):
        """driftof() keys STATE.drift by `<cksum> <bytes>` of the lines it reads (bug: a zlib crc32 key, never that
        form, so the key never matched and the drift was made again at each build) and keeps each closing line's
        waitSec and each worktree line's engine (bug: both were dropped, so every wait was missing and no card had an
        engine). The keys and values are the ones the bash driftof() (DRIFTLINE, DRIFTIN, lib/snapshot.sh) gave."""
        before = ('"before":{"engine":"aaaa1111","cards":1,"landed":1,"blocked":0,"tokens":6,"minutes":30,"reviews":0,"fixes":0,"waits":0.5,"waited":1,'
                  '"spread":{"tokens":null,"minutes":null,"reviews":null,"fixes":null,"waits":null}}')
        want = {
            # card b's 120 s wait, with c's 60 s when retried
            "retried": ("3632169699 747", '{' + before + ',"after":{"engine":"bbbb2222","cards":2,"landed":1,"blocked":0,"tokens":2,"minutes":25,'
                        '"reviews":1,"fixes":0,"waits":1.5,"waited":2,"spread":{"tokens":2.1,"minutes":7.1,"reviews":null,"fixes":0,"waits":0.7}},'
                        '"small":["before","after"]}'),
            "none": ("965270094 574", '{' + before + ',"after":{"engine":"bbbb2222","cards":1,"landed":1,"blocked":0,"tokens":3,"minutes":30,'
                     '"reviews":1,"fixes":0,"waits":2,"waited":1,"spread":{"tokens":null,"minutes":null,"reviews":null,"fixes":null,"waits":null}},'
                     '"small":["before","after"]}')}
        for name, old in (("retried", DRIFTOLD), ("none", [])):
            with tempfile.TemporaryDirectory() as t:
                f = mock.Mock(state=os.path.join(t, "state"))
                got = release.driftof(f, DRIFTCARDS, old)
                with open(f.state + ".drift", encoding="utf-8") as kf:
                    self.assertEqual((kf.readline().strip(), enc(got)), want[name], name)

    def test_driftof_reuses_the_shells_kept_drift(self):
        """Bug caught: driftof() made the drift again though STATE.drift kept one under the key the bash driftof() wrote
        for the same lines ("965270094 574": DRIFTCARDS, no retried line), so each side made it again at each build.
        The kept value is served as it is, and drift() is not run."""
        kept = {"before": {"engine": "aaaa1111", "waited": 7}, "after": {"engine": "bbbb2222", "waited": 7}, "small": []}
        with tempfile.TemporaryDirectory() as t:
            f = mock.Mock(state=os.path.join(t, "state"))
            with open(f.state + ".drift", "w", encoding="utf-8") as kf:
                kf.write(f"965270094 574\n{enc(kept)}\n")
            with mock.patch.object(release, "drift", side_effect=AssertionError("the drift was made again")):
                self.assertEqual(release.driftof(f, DRIFTCARDS, []), kept)

    def test_driftof_remakes_a_drift_kept_with_no_wait_count(self):
        """Bug caught: after an upgrade, STATE.drift kept under the same key a drift with no waited count, and driftof()
        served it, so the Board showed Minutes waited as not judged until a card line changed."""
        with tempfile.TemporaryDirectory() as t:
            f = mock.Mock(state=os.path.join(t, "state"))
            old = {"before": {"engine": "aaaa1111", "cards": 1}, "after": {"engine": "bbbb2222", "cards": 1}, "small": []}
            with open(f.state + ".drift", "w", encoding="utf-8") as kf:
                kf.write(f"{release.driftkey(DRIFTCARDS, [])}\n{enc(old)}\n")
            got = release.driftof(f, DRIFTCARDS, [])
        self.assertEqual((got["before"]["waited"], got["after"]["waited"]), (1, 1), got)

    def test_driftin_gives_drift_sh_answer(self):
        """Bug caught (#1564 review): the drift watch gave bench/drift.sh the whole copy of the card records each time a
        card started or ended. It gives what drift.sh reads of each line (driftin()) instead, and the answer must be
        bench/drift.sh's own from the whole lines: four cards on two engine commits, with tokens, reviews, fixes,
        waits, a blocked card, a card still running and fields drift.sh does not read."""
        t0 = calendar.timegm((2026, 3, 1, 0, 0, 0))
        lines = []
        for i in range(1, 6):
            steps = [("picked", {}), ("worktree", {"engine": "aaaa1111" if i < 3 else "bbbb2222", "pid": 9}), ("review", {"reason": "P1 x"}),
                     ("fix", {}), ("review", {})]
            steps += [] if i == 5 else [("blocked", {"waitSec": 120})] if i == 4 else [("landed", {"waitSec": i * 60, "sha": "abc"})]
            for n, (s, x) in enumerate(steps):
                lines.append({"card": f"c{i}", "issue": i, "step": s, "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t0 + i * 3600 + n * 300)),
                              "tokens": {"claude": i * 10 + n, "codex": n}, "result": "ok", **x})
        with tempfile.TemporaryDirectory() as t:
            p = os.path.join(t, "cards.jsonl")
            with open(p, "w", encoding="utf-8") as fh:
                fh.write("".join(json.dumps(o) + "\n" for o in lines))
            whole = json.loads(subprocess.run(["bash", os.path.join(CONVEYOR, "bench", "drift.sh"), "--json", p], capture_output=True, check=True).stdout)
        self.assertEqual((whole["before"]["cards"], whole["after"]["cards"], whole["after"]["blocked"], whole["before"]["fixes"]), (2, 2, 1, 1),
                         f"the fixture does not give two groups with tokens, fixes and waits: {whole}")
        self.assertGreater(whole["before"]["waits"], 0, whole)
        self.assertEqual(enc(release.drift([release.driftin(o) for o in lines])), enc(whole))


if __name__ == "__main__":
    unittest.main()
