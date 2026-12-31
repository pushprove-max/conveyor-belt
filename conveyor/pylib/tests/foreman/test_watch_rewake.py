# SPDX-License-Identifier: Apache-2.0
"""The Foreman's Conveyor watcher (pylib/foreman/watch_record.py thirdpoll(), watch_conveyor.py holdlandings(),
common_wake.py recheck()), called directly where a fix of test_watch_heals.py left a wake that came again or a card
named falsely: a GitHub alert sent again after polls that did not read, a cancelled held landing kept in
conveyor-held.txt, and stuck cards with no live process dropped when health does not read. Run by
conveyor/unit/unit.sh when one of those files changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3
conveyor/pylib/tests/foreman/test_watch_rewake.py."""
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
# unit: conveyor/pylib/foreman/common_wake.py
# unit: conveyor/pylib/snapshot/health.py
# unit: conveyor/pylib/snapshot/healthrun.py
import importlib
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")
R = importlib.import_module("pylib.foreman.watch_record")
W = importlib.import_module("pylib.foreman.watch_conveyor")
asmfix = importlib.import_module("pylib.tests.asmfix")
fx = importlib.import_module("pylib.tests.foreman.watcherfx")
Watcher, T, NOW = fx.Watcher, fx.T, fx.NOW


class ReviewRetry(Watcher):
    def poll_review(self, mark, wakes=None, replies=(), others=(), snap=None, **card):
        """One poll of a card its review blocked, and of others (the fields each has in place of its own), or of the
        snapshot snap; replies: what the commands after the snapshot answer, in turn."""
        R.RECS = [("acme", "ssh://example.com/project")]
        reason = f"the fix for [P1] {mark}a.txt:2 unapproved sentence did not hold after 1 round"
        block = {"card": "c7", "issue": 7, "since": T, "reason": reason, **card}
        snap = snap or {"snapshotAt": W.utc(NOW), "belt": [], "health": {"loop": True, "gh": True, "time": W.utc(NOW),
                "blocked": [block, *({**block, **o} for o in others)], "waiting": [], "stuck": [], "before": []}}
        answers = iter([(0, json.dumps(snap)), *replies])
        with mock.patch.object(R, "ask", side_effect=lambda *a, **k: next(answers, (0, ""))) as ask, \
                mock.patch.object(common_wake, "ask", side_effect=[(0, "- review-retry: once"), (0, "[]")]), \
                mock.patch.object(W, "ended", return_value=False), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(common, "pending_put", return_value=True) as put:
            self.assertEqual(W.Poll(NOW).run(), 0 if mark or wakes else 1)
        self.envs = [call.kwargs.get("envs") for call in ask.call_args_list]
        return [call.args[2:] for call in ask.call_args_list], put

    def built(self, name):
        """The whole snapshot the engine builds (assemble.run()) of a project whose one card, c7, was picked under name
        with no GitHub issue and blocked by its review."""
        asmfix.putback(self)
        st, args = asmfix.fixture(tempfile.mkdtemp(dir=self.t))
        asmfix.write(f"{st}/cards.jsonl", "".join(x + "\n" for x in (
            asmfix.line("c7", 0, "picked", "01:00:00", noIssue=name, entry="c7", parent=12),
            asmfix.line("c7", 0, "blocked", "02:00:00", result="blocked", reason="the fix for [P1] a.txt:2 did not hold after 1 round"))))
        asmfix.write(f"{st}/testactions/cards.json", json.dumps({"cards": [{"id": "c7", "card": "c7", "label": name, "parent": 12}]}))
        rc, out, err = asmfix.run_in(st, args)
        self.assertEqual(rc, 0, err)
        return json.loads(out)

    def retried_by_id(self, name):
        """The watcher's poll of the engine's own snapshot retries card c7 by its id and logs it by name, with no wake."""
        calls, put = self.poll_review("", snap=self.built(name))
        self.assertEqual(calls, [("snapshot",), ("retry", "c7"),
                                 ("auto", "act", "review-retry", f"retried {name} (card c7): it was blocked by its review")])
        # The log's too: `auto act` logs the retry of the card it names though the kind was turned off after it.
        self.assertEqual(self.envs[1:], [{"CONVEYOR_REVIEWRETRY": "c7"}] * 2)
        put.assert_not_called()

    def test_split_part_is_retried_by_its_id_and_logged_by_name(self):
        """Bug caught: a split part (issue 0) that its review blocked was dropped by RETRYABLE."""
        self.retried_by_id("Split part of #12")

    def test_review_followup_is_retried_by_its_id_and_logged_by_name(self):
        """Bug caught: the engine's snapshot gave a review follow-up's row no reviewRetried, so RETRYABLE dropped it."""
        self.retried_by_id("Review follow-up of #12")

    def test_no_issue_card_not_known_as_a_first_block_wakes(self):
        """Bug caught: a second block of a part (reviewRetried true), or one of a health that does not count its
        blocks (an older engine's), would be retried without end; or the first block of another part (c8), in the same
        poll, would not be retried either."""
        first = {"card": "c8", "name": "Split part of #13", "reviewRetried": False}
        for value in (True, None):
            with self.subTest(value):
                self.put("conveyor-reported.txt", "")
                calls, put = self.poll_review("", wakes=True, others=[first], issue=0, name="Split part of #12", reviewRetried=value)
                self.assertEqual(calls, [("snapshot",), ("retry", "c8"),
                                         ("auto", "act", "review-retry", "retried Split part of #13 (card c8): it was blocked by its review")])
                self.assertIn("Split part of #12 (card c7) is blocked", put.call_args.args[0])
                self.assertNotIn("card c8", put.call_args.args[0])

    def test_no_issue_retry_notes_are_read_as_notes(self):
        """Bug caught: the readers of a wake knew the notes by "#N" alone, so a note that names a card made the line of a
        card still blocked read as gone, and the line of an act not logged was dropped once its card was retried."""
        now = {"acme": [{"ref": "Split part of #12", "card": "c7", "since": T,
                         "why": "the fix for [P1] a.txt:2 unapproved sentence did not hold after 1 round"}]}
        for replies, text, held in (([(1, "no lock")], "; the review-retry of card c7 failed: no lock", now),
                                    ([(0, ""), (1, "no log")], "; card c7 was retried (review-retry), but the act was not logged: no log",
                                     {"acme": []})):
            with self.subTest(text):
                self.put("conveyor-reported.txt", "")
                _, put = self.poll_review("", wakes=True, replies=replies, issue=0, name="Split part of #12", reviewRetried=False)
                line = put.call_args.args[0].rstrip("\n").split("\n")[-1]
                self.assertTrue(line.endswith(text), line)
                self.assertFalse(common_wake.fresh_gone(line, held))
                self.assertRegex(text, W.TAIL)

    def test_missing_approval_wakes_once_instead_of_retrying(self):
        calls, put = self.poll_review("[visible-unapproved] ")
        self.assertEqual(calls, [("snapshot",)])
        put.assert_called_once()
        wake = put.call_args.args[0]
        self.assertIn("#7 is blocked", wake)
        self.assertIn("a.txt:2 unapproved sentence", wake)
        self.assertIn("review-retry left it for the owner: a visible change is not approved (card c7)", wake)
        self.assertIn("acme/blocked:c7", common_wake.lines_of(R.SEEN))

    def test_unmarked_approval_words_still_retry_once_without_wake(self):
        calls, put = self.poll_review("")
        self.assertEqual([call[:2] for call in calls], [("snapshot",), ("retry", "7"), ("auto", "act")])
        put.assert_not_called()


class GitHubAlertAfterUnreadPolls(Watcher):
    # Bug it catches: after the alert, polls whose snapshot timed out kept the reported key but did not time the file,
    # so the next good read, over 3 polls on and still in the outage, counted from 1, dropped the key and alerted again.
    def test_reported_key_outlasts_unread_polls(self):
        self.put("conveyor-ghout-acme.txt", f"3 {NOW} \n")
        self.put("conveyor-reported.txt", "acme/gh\n")
        row = "gh\tgh signed out\t\tgh is signed out"
        r = R.Record("acme", self.t, NOW + 600, "[]")
        r.cur = [row]
        r.thirdpoll("gh", self.t + "/conveyor-ghout-acme.txt", "")
        self.assertEqual(r.cur, [row], "a reported outage key read again after unread polls")


class CancelledHeldFile(Watcher):
    # Bug it catches: the cancelled landing's row in conveyor-held.txt, with no row made for it, was kept as one of a
    # record that did not read and written back after the next landing went, so the file held it on each later poll.
    def test_cancelled_wait_leaves_the_held_file(self):
        held = "acme\tlanded:1:1\theld landing\t#1\t#1 landed as abc123: your step is due"
        self.put("conveyor-held.txt", f"42\n{held}\n")
        for wait, want in (("1\n2\n", [held]), ("1\n2\n-1\n", [])):
            self.put("await-acme.txt", wait)
            p = W.Poll(NOW)
            p.cur = ["acme\tlanded:2:1\tlanded\t#2\t#2 landed as def456: your step is due"]
            p.holdlandings()
            self.assertEqual(p.hnew[1:], want, f"conveyor-held.txt next, with await-acme.txt {wait!r}")


class LastBlockedBeforeReidle(Watcher):
    # Bug it catches: in a two-project group the last record read (beta) never woke early, so its newly blocked card
    # waited for reidle()'s snapshot ask of the idle record alpha, which can hang until the ask's limit, before it
    # went in pending.
    def test_blocked_wake_goes_before_the_idle_reread(self):
        self.addCleanup(setattr, R, "RECS", R.RECS)
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        rows = {"alpha": ["alpha\tidle\tidle\t\talpha is idle"], "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        seen = []

        def put(text):
            seen.append(("put", text.split("\n")[0]))
            return True

        def ask(repo, *a, **k):
            seen.append(("ask", repo))
            return 124, ""
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(R, "ask", side_effect=ask), \
                mock.patch.object(common, "pending_put", side_effect=put), mock.patch.object(W, "ended", return_value=False):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(seen[:2], [("put", "Conveyor: beta: blocked: #7"), ("ask", "alpha")], "the poll's wakes and asks in order")


class StuckHealthUnread(Watcher):
    # Bug it catches: with health not read, the stuck list kept only entries naming a gone or stopped process or a long
    # wait, so a test step whose process is gone (health names no process for a step that is not a session), an overdue
    # test case and a wait on a gone card were dropped, though no output clears them. A silent build still running goes.
    def test_unread_health_keeps_what_no_output_clears(self):
        silent = {"card": "c1", "issue": 7, "step": "build", "since": T, "late": True, "outputAt": None, "process": "idle"}
        kept = [{"card": "c3", "issue": 9, "step": "test", "since": T, "late": True},
                {"card": "c4", "issue": 10, "step": "test", "since": T, "late": True, "cases": ["t_x"], "alive": {"pid": 5}},
                {"card": "c5", "issue": 11, "step": "waiting", "since": T, "waitsOn": {"card": "c9", "state": "gone"}}]
        rec = json.dumps({"recordsNewer": False, "health": {"blocked": [], "stuck": [silent, *kept]}})
        with mock.patch.object(common_wake, "ask", return_value=(124, "")):
            out = common_wake.recheck("acme", self.t, rec, self.t + "/err")
        self.assertEqual(json.loads(out)["health"]["stuck"], kept)

    # Bug it catches: with health not read, the overdue case kept from a snapshot of 08:00 was named as running now,
    # though the test step's .live file (no card record) can say it ended since: the line must say when it was read.
    def test_unread_health_dates_a_kept_overdue_case(self):
        case = {"card": "c4", "issue": 10, "step": "test", "since": T, "late": True, "cases": ["t_x"], "alive": {"pid": 5}}
        rec = json.dumps({"recordsNewer": False, "snapshotAt": T, "health": {
            "loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [case], "time": T, "pushFailingSince": None}})
        with mock.patch.object(common_wake, "ask", return_value=(124, "")):
            out = common_wake.recheck("acme", self.t, rec, self.t + "/err")
        rc, rows = R.problems(out, "--argjson", "push", "-1", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                              "--argjson", "await", "[]", "--argjson", "hist", "[null]", "--slurpfile", "kinds", fx.KINDS)
        self.assertEqual(rc, 0, rows)
        self.assertIn(f"stuck:c4\tstuck\t#10\t#10 is stuck: its test step has had t_x running since {T} (as of 08:00Z);",
                      rows[0], "a case read from the snapshot named as running now")


class NewHeldAcrossGroupChange(Watcher):
    # Bug it catches (self-heals h502c384bf724): when project B left the Foreman's group without changing first
    # project A, Poll.run() overwrote conveyor-reported.txt from A's rows alone and dropped B/newheld:7, so when B
    # rejoined the group the same held issue woke a second time.
    def test_newheld_key_survives_leaving_and_rejoining_group(self):
        self.addCleanup(setattr, R, "RECS", R.RECS)
        wakes = []
        rows_by_repo = {"alpha": [], "beta": ["beta\tnewheld:7\tnew, not released\t#7\t#7 (title) by someone"]}
        with mock.patch.object(R.Record, "rows", lambda r: list(rows_by_repo[r.repo])), \
                mock.patch.object(common, "pending_put", lambda text: wakes.append(text) or True), \
                mock.patch.object(W, "ended", return_value=False):
            R.RECS = [("alpha", self.t), ("beta", self.t)]
            self.assertEqual(W.Poll(NOW).run(), 0)
            self.assertEqual(len(wakes), 1, "first wake for beta's new held issue")
            # B leaves the group; A polls alone.
            R.RECS = [("alpha", self.t)]
            self.assertEqual(W.Poll(NOW + 60).run(), 1)
            self.assertIn("beta/newheld:7", common_wake.lines_of(R.SEEN), "beta's newheld key was dropped from SEEN")
            # B rejoins the group; the same held issue must not wake again.
            R.RECS = [("alpha", self.t), ("beta", self.t)]
            self.assertEqual(W.Poll(NOW + 120).run(), 1)
            self.assertEqual(len(wakes), 1, "beta's held issue woke again after rejoining the group")


if __name__ == "__main__":
    unittest.main()
