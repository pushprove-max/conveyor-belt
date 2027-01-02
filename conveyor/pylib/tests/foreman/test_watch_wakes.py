# SPDX-License-Identifier: Apache-2.0
"""The Foreman's Conveyor watcher (pylib/foreman/watch_conveyor.py Poll, watch_record.py Record.ok()), called directly
where a poll's wake left out a reminder or its reported keys grew: the last record's early block wake with no "not
yet reported" line, a kept owed-check key added again on each history timeout, and the wake of new held issues the
Foreman did not file. Run by conveyor/unit/unit.sh when
one of those files changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3
conveyor/pylib/tests/foreman/test_watch_wakes.py."""
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/common_wake.py
# unit: conveyor/foreman/pollwait.sh
# unit: .claude/scripts/dashboard_service.sh
# unit: conveyor/pylib/foreman/watch_conveyor.py
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/foreman/common_filing.py
import calendar
import importlib
import io
import json
import os
import shutil
import signal
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from functools import partial
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")
common_filing = importlib.import_module("pylib.foreman.common_filing")
R = importlib.import_module("pylib.foreman.watch_record")
W = importlib.import_module("pylib.foreman.watch_conveyor")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))


class Watcher(unittest.TestCase):
    """The watcher's globals in a folder of the test's own; each given back at its end."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (common, "PENDING"), (R, "SEEN"), (R, "HELDF"), (R, "RECS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        common.FD, common.PENDING = self.t, self.t + "/pending"
        R.SEEN, R.HELDF = self.t + "/conveyor-reported.txt", self.t + "/conveyor-held.txt"
        os.makedirs(common.PENDING)

    def put(self, name, text):
        with open(f"{self.t}/{name}", "w", encoding="utf-8") as fh:
            fh.write(text)


class ReviewRounds(Watcher):
    def setUp(self):
        super().setUp()
        R.RECS = [("alpha", "ssh://example.com/project")]
        self.fx = importlib.import_module("pylib.tests.snapfix")
        self.rowsio = importlib.import_module("pylib.snapshot.rowsio")
        self.snapshot = importlib.import_module("pylib.snapshot.snapmain")
        self.first = self.fx.ln("review", "09:00:00", result="NO-GO", tail="[P2] a:1 First.")
        self.old = [self.first, self.fx.ln("blocked", "09:30:00", result="blocked", reason="limit", retriedAt="2026-11-10T09:55:00Z")]
        self.last = self.fx.ln("review", "11:59:00", result="NO-GO",
                               tail="[P1] a.sh:3 The guard `if ! grep -q x f` accepts ``a. `b` ? c`` in error. It must refuse. Proof: run x.\n"
                                    "[P0] c:3 Missing lock Proof: details\n[P3] d:4 Style.")

    def poll(self, reviews, old=(), issue=12, entry=None, stale=False):
        fx = self.fx
        i = fx.inputs([], [])
        i["hs"].update(loop=True, gh=True, blocked=[], waiting=[], stuck=[], before=[])

        def rows(card, start, log, key):
            lines = [fx.ln("picked", start, result="ok", **({"entry": key} if key else {})), *log]
            return self.rowsio.rows([json.dumps(dict(v, card=card, issue=issue)) for v in lines],
                                    dict(i, nodeps="", shut=i["shuts"]))

        active = rows("c2", "10:00:00" if old else "08:50:00", reviews, entry)
        retry = rows("c1", "08:50:00", old, "item" if entry else None) if old else []
        cards = self.rowsio.withlive(active, retry, {}, {}, {}, {}, {}, {})
        metrics = importlib.import_module("pylib.snapshot.metrics")
        i["all"] = metrics.cardruns(cards, fx.NOW, [], i["every"], i["yes"])
        snap = self.snapshot.out(i)
        snap["recordsNewer"] = stale

        def ask(repo, main, command, *args, **kwargs):
            self.assertEqual(command, "snapshot")
            return 0, json.dumps(snap)

        with mock.patch.object(R, "KINDS", f"{CODE}/../.claude/scripts/dashboard_needs.json"), \
                mock.patch.object(R, "PROBLEMS", watch_jq.problems()), mock.patch.object(R, "ask", ask), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", return_value=True) as put:
            W.Poll(fx.NOW).run()
        return [call.args[0] for call in put.call_args_list]

    def test_second_and_fourth_wake_once(self):
        # Movement alone must stay quiet, but a repeated NO-GO used to go unnoticed for hours.
        reviews = [self.first]
        self.assertEqual(self.poll(reviews), [])
        reviews.append(self.last)
        wake, = self.poll(reviews)
        # A stop inside code used to cut off the claim. An inline proof must still stay out.
        self.assertIn("#12 (card c2): 2 reviews with NO-GO in 3 h 10 min; the last: "
                      "[P1] a.sh:3 The guard `if ! grep -q x f` accepts ``a. `b` ? c`` in error.; [P0] c:3 Missing lock", wake)
        self.assertNotIn("Proof:", wake)
        self.assertNotIn("[P3]", wake)
        self.assertIn("alpha/rounds:c2", common_wake.lines_of(R.SEEN))
        self.assertEqual(self.poll(reviews), [])
        reviews.append(self.last)
        self.assertEqual(self.poll(reviews), [])
        reviews.append(self.last)
        wake, = self.poll(reviews)
        self.assertIn("4 reviews with NO-GO", wake)
        self.assertEqual(self.poll(reviews), [])

    def test_stale_snapshot_neither_wakes_nor_forgets_a_wake(self):
        # A stale belt may still show a card that has ended, or lack its latest review.
        reviews = [self.first, self.last]
        self.assertEqual(self.poll(reviews, stale=True), [])
        self.assertEqual(len(self.poll(reviews)), 1)
        self.assertEqual(self.poll([self.first], stale=True), [])
        self.assertEqual(self.poll(reviews), [])

    def test_block_and_retry_keep_the_first_review_and_pick(self):
        # A stop for money must not reset either the count or the clock.
        wake, = self.poll([self.last], self.old)
        self.assertIn("#12 (card c2): 2 reviews with NO-GO in 3 h 10 min", wake)

    def test_entries_without_issues_do_not_share_reviews(self):
        # Grouping on issue zero would count a different entry's block.
        self.assertEqual(self.poll([self.last], self.old, 0, "other"), [])
        wake, = self.poll([self.last], self.old, 0, "item")
        self.assertIn("2 reviews with NO-GO in 3 h 10 min", wake)

    def test_only_holding_findings_count(self):
        # A severity alone misses cleanup identified by the judge or a leading tag.
        cleanup = "[P2] b:2 Unused."
        self.assertEqual(self.poll([self.first, dict(self.last, tail="[P3] a:1 Style."),
                                    dict(self.last, tail="[P2][cleanup] a:1 Unused."),
                                    dict(self.last, tail=cleanup, judge={"accepted": [{"finding": cleanup, "effect": "cleanup"}]})]), [])


class PollLog(Watcher):
    def test_waiter_stop_cannot_lose_a_published_key(self):
        """A waiter can stop the watcher as soon as the wake appears, making the next poll repeat it."""
        R.RECS = []
        seen_at_stop = []
        original = common.pending_put

        def publish(text):
            self.assertTrue(original(text))
            signal.raise_signal(signal.SIGTERM)
            return True

        def stop(*_):
            seen_at_stop.append(common_wake.lines_of(R.SEEN))

        previous = signal.signal(signal.SIGTERM, stop)
        self.addCleanup(signal.signal, signal.SIGTERM, previous)
        for repo in ("early", "last"):
            with self.subTest(repo=repo), mock.patch.object(W, "ended", return_value=False):
                poll = W.Poll(NOW)
                poll.cur = [f"{repo}\tidle\tidle\t\t{repo} is idle"]
                send = partial(poll.putnow, poll.cur) if repo == "early" else poll.run
                key = f"{repo}/idle"
                with mock.patch.object(common, "pending_put", return_value=False):
                    self.assertEqual(send(), 1)
                    self.assertNotIn(key, common_wake.lines_of(R.SEEN))
                with mock.patch.object(common, "pending_put", publish):
                    self.assertEqual(send(), 0)
                self.assertIn(key, seen_at_stop.pop())

    def test_stale_health_delays_a_new_block_but_a_refresh_must_not_repeat_its_wake(self):
        R.RECS = [("alpha", self.t)]
        block = {"card": "c1", "issue": 7, "since": W.utc(NOW - 1), "reason": "tests failed"}
        calls = []

        def ask(repo, main, command, *args, **kwargs):
            if command == "health":
                calls.append(command)
                return 0, json.dumps({"blocked": [dict(block, reason="fresh reason")], "waiting": []})
            if command != "snapshot":
                return 1, ""
            calls.append(command)
            self.assertFalse(args, "a full snapshot build can time out and count as an outage")
            at = W.utc(NOW - 120)
            return 0, json.dumps({"snapshotAt": at, "belt": [], "recordsNewer": True,
                                  "recordsNow": {"blocked": [block], "waiting": []},
                                  "health": {"loop": True, "gh": True, "time": at, "blocked": [],
                                             "waiting": [], "stuck": [], "before": []}})

        with mock.patch.object(R, "KINDS", f"{CODE}/../.claude/scripts/dashboard_needs.json"), \
                mock.patch.object(R, "PROBLEMS", watch_jq.problems()), mock.patch.object(R, "ask", ask), \
                mock.patch.object(common_wake, "ask", ask), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", return_value=True) as put:
            rc = W.Poll(NOW).run()
            W.plog(NOW, NOW + 1, rc)
            self.assertEqual(calls, ["snapshot", "health"])
            self.assertIn(f"snapshot {W.utc(NOW - 120)}, blocked 1; woke", common._read(self.t + "/conveyor-polls.log"))
            self.assertIn("fresh reason", put.call_args.args[0])
            self.assertIn("alpha: #7 is blocked", put.call_args.args[0])
            W.Poll(NOW + 1799).run()
            put.assert_called_once()
            W.Poll(NOW + 1800).run()
            self.assertIn("#7 has been blocked", put.call_args.args[0])

    def test_poll_work_does_not_add_to_the_minute_between_starts(self):
        self.addCleanup(setattr, R, "GAP", R.GAP)
        # Only the real pollwait.sh shows whether both branches pass the remaining time to sleep.
        self.put("env", 'if [[ $0 == */units-feed-dir.sh ]]; then echo "$BOARD"; exit; fi\n'
                        'sleep() { echo "${FUNCNAME[1]:-} $1" >> "$CONVEYOR_FOREMAN_DIR/delays"; }\n')
        with mock.patch.object(W.time, "monotonic", return_value=125), \
                mock.patch.dict(os.environ, BASH_ENV=self.t + "/env", BOARD=self.t, HOME=self.t):
            W.waitpoll(100)
            os.environ["BOARD"] = ""
            W.waitpoll(50)
            self.assertEqual(common._read(self.t + "/delays").splitlines(), ["pause 35", "waitpoll 0"])

    def test_refused_saved_token_does_not_blame_gh_auth_status(self):
        from pylib.snapshot import healthin
        from pylib.tracker import auth

        R.RECS = [("alpha", self.t)]
        facts = mock.Mock(main=self.t, github="")
        facts.get.side_effect = {"tracker.type": "github", "tracker.authRef": "saved"}.get

        def ask(repo, main, command, *args, **kwargs):
            if command != "snapshot":
                return 1, ""
            ok, why, read = healthin.ghok(facts)
            self.assertTrue(ok, why)
            with mock.patch("pylib.forge.github.subprocess.run") as gh:
                gh.return_value = mock.Mock(returncode=1, stderr="HTTP 401: Bad credentials")
                reached = healthin.ghreach(facts)
                self.assertEqual(gh.call_args.args[0][:3], ["gh", "api", "user"])
                self.assertEqual(gh.call_args.kwargs["env"]["GH_TOKEN"], "revoked")
            at = W.utc(NOW + poll * 60)
            return 0, json.dumps({"snapshotAt": at, "belt": [], "health": {
                "time": at, "loop": True, "gh": ok, "ghReached": reached, "ghRead": read,
                "blocked": [], "waiting": [], "stuck": [], "before": []}})

        with (
            mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": self.t, "PATH": os.environ["PATH"]}, clear=True),
            mock.patch.object(R, "KINDS", f"{CODE}/../.claude/scripts/dashboard_needs.json"),
            mock.patch.object(R, "PROBLEMS", watch_jq.problems()),
            mock.patch.object(R, "ask", ask),
            mock.patch.object(W, "ended", return_value=False),
            mock.patch.object(R.Record, "asked", return_value=set()),
            mock.patch.object(common, "pending_put", return_value=True) as put,
        ):
            auth.set_ref("saved", tracker_type="github", method="token", token="revoked")
            for poll in range(3):
                put.assert_not_called()
                W.Poll(NOW + poll * 60).run()
            put.assert_called_once()
            wake = put.call_args.args[0]
            self.assertNotIn("gh auth status", wake)
            self.assertIn("GitHub check failed", wake)

    def test_new_block_wakes_and_log_identifies_the_snapshot_and_count_per_project(self):
        # A late wake could not be traced to a stale snapshot or a block the watcher had already seen.
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        at = "2026-12-03T09:59:00Z"
        block = {"card": "c1", "issue": 7, "since": at, "reason": "tests failed"}
        snap = json.dumps({"snapshotAt": at, "belt": [], "health": {"loop": True, "gh": True, "time": at,
                           "blocked": [block], "waiting": [], "stuck": [], "before": []}})

        def ask(repo, main, command, *args, **kwargs):
            return (0, snap) if repo == "alpha" and command == "snapshot" else (1, "")

        with mock.patch.object(R, "KINDS", f"{CODE}/../.claude/scripts/dashboard_needs.json"), \
                mock.patch.object(R, "PROBLEMS", watch_jq.problems()), mock.patch.object(R, "ask", ask), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", return_value=True) as put:
            rc = W.Poll(NOW).run()
            W.plog(NOW, NOW + 1, rc)
        self.assertIn("alpha: #7 is blocked", put.call_args.args[0])
        self.assertIn(f"alpha: ok, read snapshot, snapshot {at}, blocked 1 | beta: failed, read none, "
                      "snapshot unavailable, blocked unavailable; woke", common._read(self.t + "/conveyor-polls.log"))


class LastBlockedReminds(Watcher):
    # Bug it catches: the last record's new block woke at once, in place of the poll's own end wake, with no
    # "not yet reported" line for alpha's block whose wake still waits in pending, so the Foreman lost that reminder.
    # alpha's idle row makes run() read alpha again after beta, so beta's block wakes early, in putnow()'s wake.
    def test_last_block_wake_names_the_unreported_block(self):
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        old = "#5 is blocked since 2026-12-03T08:00:00Z: tests failed"
        self.put("pending/1.wake", f"alpha: {old}\n")
        self.put("conveyor-reported.txt", "alpha/blocked:c5\n")
        rows = {"alpha": [f"alpha\tblocked:c5\tblocked\t#5\t{old}", "alpha\tidle\tidle\t\talpha is idle"],
                "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        puts = []
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(W, "ended", return_value=False), \
                mock.patch.object(R, "ask", return_value=(1, "")), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(len(puts), 1, puts)
        self.assertIn("beta: #7 is blocked", puts[0])
        self.assertIn("alpha: not yet reported: blocked #5 (card c5)\n", puts[0])

    def test_last_block_wakes_before_an_earlier_records_stuck_reread(self):
        # Bug it catches (review): with a new stuck row of alpha and no idle row, beta's new block waited for
        # restuck()'s health read of alpha, which can take minutes (its timeout), in place of waking before it.
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        rows = {"alpha": ["alpha\tstuck:c2:build\tstuck\t#2\t#2 is stuck at build"],
                "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        puts, at = [], []

        def rows_of(r):
            r.rec = json.dumps({"health": {"stuck": [{"card": "c2"}]}})
            return rows[r.repo]
        with mock.patch.object(R.Record, "rows", rows_of), mock.patch.object(W, "ended", return_value=False), \
                mock.patch.object(common_wake, "recheck", side_effect=lambda *a: at.append(list(puts)) or "{}"), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(len(at), 1, "restuck() did not ask alpha's health again")
        self.assertTrue(any("beta: #7 is blocked" in x for x in at[0]), f"beta's block was not put before the read: {at[0]}")

    def test_last_block_shares_the_wake_of_the_polls_other_rows_with_no_idle_reread(self):
        # Bug it catches (self-heals list): with no idle record read again after it, the last record's new block still
        # woke at once, and its owed check, new in the same poll, went in a second wake.
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        rows = {"alpha": [], "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked", "beta\towed:7:1\tcheck owed\t#7\ta check is owed for #7"]}
        puts = []
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(W, "ended", return_value=False), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(puts, [W.wake(rows["beta"])], "the block and the owed check went in two wakes")


class SessionEnded(Watcher):
    # Bug it catches: a poll that checked the session's process (ended()) after it put its wake left that wake in
    # pending, with poll's 2 and nothing marked reported; no session would relay it. With the process gone the poll puts
    # no wake: pending holds none, and conveyor-reported.txt holds no key of the block.
    def test_ended_session_puts_no_wake(self):
        R.RECS = [("beta", self.t)]
        rows = {"beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(W, "ended", return_value=True):
            self.assertEqual(W.Poll(NOW).run(), 2)
        self.assertEqual([x for x in os.listdir(common.PENDING) if x.endswith(".wake")], [])
        self.assertNotIn("beta/blocked:c1", common_wake.lines_of(R.SEEN))


class OwedKeyOnce(Watcher):
    # Bug it catches: with the history not read, each reported owed-check key was added to the rows again, also when
    # the snapshot made its row and when conveyor-reported.txt held it twice, so each poll wrote it once more.
    def test_history_timeout_adds_each_owed_key_once(self):
        R.RECS = [("acme", self.t)]
        self.put("conveyor-reported.txt", "acme/owed:5:1\nacme/owed:6:2\nacme/owed:6:2\n")
        r = R.Record("acme", self.t, NOW, "[]")
        r.rec, r.histread = json.dumps({"belt": [], "open": {"held": []}, "health": {"before": []}}), False
        r.cur = ["owed:5:1\tcheck owed\t#5\ta check is owed for #5: x"]
        with mock.patch.object(R, "ask", return_value=(124, "")), mock.patch.object(R.Record, "asked", return_value=set()):
            r.ok()
        self.assertEqual(sorted(R.f(x, 0) for x in r.cur if R.f(x, 0).startswith("owed:")), ["owed:5:1", "owed:6:2"], r.cur)


class NewHeldOnce(Watcher):
    def test_held_card_without_issue_wakes_once_with_both_commands(self):
        R.RECS = [("alpha", self.t)]
        card = "c20261203T090000-alpha-0"
        snap = json.dumps({"belt": [], "queue": {"next": [7]},
                           "needsYou": {"heldCards": [{"card": card, "title": "Check logs"}]},
                           "health": {"loop": True, "gh": True, "time": W.utc(NOW), "blocked": [],
                                      "waiting": [], "stuck": [], "before": [], "unpushed": []}})
        with mock.patch.object(R, "KINDS", f"{CODE}/../.claude/scripts/dashboard_needs.json"), \
                mock.patch.object(R, "PROBLEMS", watch_jq.problems()), \
                mock.patch.object(R, "ask", side_effect=lambda repo, main, cmd, *a, **k: (0, snap) if cmd == "snapshot" else (1, "")), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", return_value=True) as put:
            W.Poll(NOW).run()
            W.Poll(NOW + 60).run()
        put.assert_called_once()
        wake = put.call_args.args[0]
        self.assertIn(f"held card, not released: {card}: Check logs", wake)
        self.assertIn(f"control release {card}", wake)
        self.assertIn(f"shut {card}", wake)

    def test_status_names_waiting_slices_instead_of_an_owner_hold(self):
        cards = ["ca", "cb"]
        held = {"issue": 7, "reasons": [{"kind": "split", "cards": cards, "waiting": 2}],
                "sliceCards": [{"card": c, "state": "waiting"} for c in cards]}
        out = io.StringIO()
        with redirect_stdout(out):
            W.status_belt("acme", json.dumps({"belt": [], "open": {"held": [held]}}), NOW, 0)
        self.assertIn("held as the umbrella of a split: waits for ca cb", out.getvalue())
        self.assertNotIn("your hold", out.getvalue())

    def test_finished_split_does_not_promise_a_loop_turn(self):
        held = {"issue": 7, "reasons": [{"kind": "split", "cards": ["ca", "cb"], "waiting": 0}],
                "sliceCards": [{"card": "ca", "state": "landed"}, {"card": "cb", "state": "ended"}]}
        out = io.StringIO()
        with redirect_stdout(out):
            W.status_belt("acme", json.dumps({"belt": [], "open": {"held": [held]}}), NOW, 0)
        self.assertIn("each slice landed or was shut", out.getvalue())
        self.assertNotIn("next turn", out.getvalue())

    def test_benefit_wake_and_status_use_short_text_even_for_old_long_rule(self):
        # Bug (#3954): the benefit wake printed .rule whole, so a paragraph appeared in wakes; status must name the rule in three words.
        old = 'no live benefit: a "Benefit:" or "Guards:" line says "Not measured" or "No live case"; long details'
        held = [{"issue": 12, "reasons": [{"kind": "standing", "rule": old}]}]
        out = io.StringIO()
        with redirect_stdout(out):
            W.status_belt("acme", json.dumps({"belt": [], "open": {"held": held}}), NOW, 0)
        self.assertIn("rule no live benefit:", out.getvalue())
        self.assertNotIn('a "Benefit:"', out.getvalue())
        for m, k in ((R, "KINDS"), (R, "PROBLEMS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        R.KINDS, R.PROBLEMS, R.RECS = f"{CODE}/../.claude/scripts/dashboard_needs.json", watch_jq.problems(), [("acme", self.t)]
        health = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [], "before": [],
                  "time": "2026-12-03T09:00:00Z", "pushFailingSince": None}
        snap = json.dumps({"belt": [], "queue": {"next": []}, "open": {"held": held}, "health": health})
        puts = []
        with mock.patch.object(R, "ask", side_effect=lambda repo, main, *a, **k: (0, snap) if a[0] == "snapshot" else (1, "")), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            W.Poll(NOW).run()
        self.assertEqual(len(puts), 1, puts)
        want = ('#12 waits for the owner\'s yes: its text says that the gain is not measured or that no live case is known. '
                'On a yes, run control release 12 in its record or comment "Benefit approved: <reason>" on the issue.')
        self.assertIn(want, puts[0])
        self.assertNotIn('a "Benefit:"', puts[0])

    # Bug it catches: an issue the start rule held as new, not released, that another session filed woke nothing, so
    # the Foreman could not ask the owner; the wake must also leave out the issues the Foreman's filing hook filed
    # (filed.txt) and name each issue once. Polls of the real Record read, the snapshot asked through ask(). Review bugs
    # it catches too: #44 closed for one poll (its reported key dropped) and reopened, still held as new, woke again; a
    # record name with a space ("my acme", a checkout folder's) lost the Foreman's own #42; `foreman status`
    # (status_needs()) named #42 as one the Foreman did not file.
    def test_new_held_issues_wake_once_less_the_foremans_own(self):
        for m, k in ((R, "KINDS"), (R, "PROBLEMS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        R.KINDS, R.PROBLEMS, R.RECS = f"{CODE}/../.claude/scripts/dashboard_needs.json", watch_jq.problems(), [("my acme", self.t)]
        common.filed_put("my acme", ["42"])
        common.filed_put("acme", ["41"])  # another record's issue 41 is not my acme's
        new = [{"kind": "you", "new": True}]
        held = [{"issue": 41, "title": "Log  each\naudit read", "by": {"login": "other-agent", "role": "you"}, "reasons": new,
                 "mockupNote": "Mockup: none (data only)"},
                {"issue": 44, "title": "Rotate keys", "by": {"login": "phone-user", "role": "you"}, "reasons": new},
                {"issue": 42, "title": "Foreman's own", "by": {"login": "other-agent", "role": "you"}, "reasons": new},
                {"issue": 43, "title": "Held by you", "by": {"login": "other-agent", "role": "you"}, "reasons": [{"kind": "you"}]}]
        health = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [], "before": [],
                  "time": "2026-12-03T09:00:00Z", "pushFailingSince": None}
        snaps = [json.dumps({"belt": [], "queue": {"next": [7]}, "open": {"held": h}, "health": health})
                 for h in (held, [x for x in held if x["issue"] != 44], held)]
        puts, at = [], [0]
        with mock.patch.object(R, "ask", side_effect=lambda repo, main, *a, **k: (0, snaps[at[0]]) if a[0] == "snapshot" else (1, "")), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            for at[0] in range(3):
                W.Poll(NOW + 60 * at[0]).run()
        self.assertEqual(len(puts), 1, puts)
        lines = puts[0].split("\n")
        self.assertEqual(lines[0], "Conveyor: my acme: new, not released: #41 #44", puts[0])
        self.assertIn("Mockup: none (data only)", puts[0])
        self.assertIn("my acme: #41 is held as new, not released, and the Foreman did not file it: Log each audit read "
                      "(opened by @other-agent)", puts[0])
        self.assertIn("#44 is held as new, not released, and the Foreman did not file it: Rotate keys (opened by @phone-user)", puts[0])
        self.assertNotIn("#42", puts[0])
        self.assertNotIn("#43", puts[0])
        out = io.StringIO()
        with redirect_stdout(out):
            W.status_needs("my acme", snaps[0], NOW)
        self.assertIn("needs you: #41 is held as new, not released", out.getvalue())
        self.assertNotIn("#42", out.getvalue())

    def test_an_issue_filed_through_ask_is_the_foremans_own(self):
        # Review bug it catches: an issue the Foreman filed with `foreman.sh ask <project> card` (askfiling(), not the
        # gh issue create hook) was not noted in filed.txt, so the watcher woke for it as one the Foreman did not file.
        link = "https://github.com/example/acme/issues/45"
        with mock.patch.object(common, "askrun", return_value=(0, f"Filed: Rotate keys\n{link}\n")), redirect_stdout(io.StringIO()):
            self.assertEqual(common_filing.askfiling("my acme", "cmd", 45, 0, None), 0)
        self.assertEqual(common.filed_of("my acme"), [45])

    def test_status_through_the_ask_leaves_out_the_sent_filed_issues(self):
        # Issue 3294. Bug it catches: `foreman status` run through the ask, where the record is and no filed.txt is,
        # named the Foreman's own held issue #41 as one it did not file, though the ask sent CONVEYOR_FOREMAN_FILED.
        # A value that is not numbers between commas leaves the line there.
        for m, k in ((R, "KINDS"), (R, "PROBLEMS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        R.KINDS, R.PROBLEMS = f"{CODE}/../.claude/scripts/dashboard_needs.json", watch_jq.problems()
        health = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [], "before": [],
                  "time": "2026-12-03T09:00:00Z", "pushFailingSince": None}
        held = [{"issue": 41, "title": "Rotate keys", "by": {"login": "other-agent", "role": "you"}, "reasons": [{"kind": "you", "new": True}]}]
        snap = json.dumps({"belt": [], "queue": {}, "open": {"held": held}, "health": health})
        line = "needs you: #41 is held as new, not released, and the Foreman did not file it"
        for v, shown in ((None, True), ("7,41", False), ("41;x", True), ("41,", True)):
            with mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_FILED": v} if v else {}), redirect_stdout(io.StringIO()) as out:
                if v is None:
                    os.environ.pop("CONVEYOR_FOREMAN_FILED", None)
                W.status_needs("acme", snap, NOW)
            self.assertEqual(line in out.getvalue(), shown, f"CONVEYOR_FOREMAN_FILED={v}: {out.getvalue()}")
        self.assertFalse(os.path.exists(f"{self.t}/filed.txt"))


class NoLoopConfirm(Watcher):
    # Bug caught (issue 3792): Record.ok() let noloop wake on a single transient loop=false snapshot during a brief
    # loop restart without a second poll or live health confirmation.
    def _rec(self, cur):
        r = R.Record("alpha", self.t, NOW, "[]")
        r.rec = json.dumps({"belt": [], "open": {"held": []}, "health": {"before": []}})
        r.cur = list(cur)
        return r

    def _noloop(self):
        return "noloop\tno loop\t\tno loop is running"

    def test_single_transient_noloop_is_suppressed_and_cleared_on_recovery(self):
        mark = f"{self.t}/conveyor-noloop-alpha.txt"
        r = self._rec([self._noloop()])
        with mock.patch.object(R, "ask", side_effect=AssertionError("poll 1 should not call health")):
            r.ok()
        self.assertEqual([R.f(x, 0) for x in r.cur], [])
        self.assertTrue(os.path.exists(mark))
        r2 = self._rec([])
        with mock.patch.object(R, "ask", side_effect=AssertionError("recovery should not call health")):
            r2.ok()
        self.assertFalse(os.path.exists(mark))

    def test_second_poll_confirms_noloop_against_live_health(self):
        mark = f"{self.t}/conveyor-noloop-alpha.txt"
        open(mark, "w", encoding="utf-8").close()
        # Live health reports loop=true: drop noloop and clear marker.
        r = self._rec([self._noloop()])
        with mock.patch.object(R, "ask", return_value=(0, '{"loop": true}')) as ask:
            r.ok()
        ask.assert_called_once()
        self.assertEqual([R.f(x, 0) for x in r.cur], [])
        self.assertFalse(os.path.exists(mark))
        # Live health reports loop=false, omits boolean loop, or fails: keep noloop.
        for resp in ((0, '{"loop": false}'), (0, '{"blocked": []}'), (0, '{"loop": "true"}'), (1, "")):
            with self.subTest(resp=resp):
                open(mark, "w", encoding="utf-8").close()
                r = self._rec([self._noloop()])
                with mock.patch.object(R, "ask", return_value=resp):
                    r.ok()
                self.assertEqual([R.f(x, 0) for x in r.cur], ["noloop"])

    def test_reported_noloop_stays_without_calling_health_and_notread_marker_cleanup(self):
        mark = f"{self.t}/conveyor-noloop-alpha.txt"
        open(mark, "w", encoding="utf-8").close()
        self.put("conveyor-reported.txt", "alpha/noloop\n")
        r = self._rec([self._noloop()])
        with mock.patch.object(R, "ask", side_effect=AssertionError("already reported noloop should not call health")):
            r.ok()
        self.assertEqual([R.f(x, 0) for x in r.cur], ["noloop"])
        # Reported noloop keeps marker on unreadable poll; unreported removes it.
        r.notread()
        self.assertTrue(os.path.exists(mark))
        os.remove(R.SEEN)
        r.notread()
        self.assertFalse(os.path.exists(mark))


if __name__ == "__main__":
    unittest.main()
