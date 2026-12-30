# SPDX-License-Identifier: Apache-2.0
"""The Foreman's Conveyor watcher (pylib/foreman/watch_record.py, watch_jq.py PROBLEMS, common_wake.py recheck() and
restuck()), called directly at each point where a wake was made again, named a card falsely or was dropped: a
still-blocked reminder written twice to conveyor-reported.txt, a cancelled wait that still woke for a landing already
held, a GitHub alert sent again in one outage, a stuck line kept from an old snapshot, and a stopped card's wake
dropped at the health recheck. Run by conveyor/unit/unit.sh when one of those
files changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3
conveyor/pylib/tests/foreman/test_watch_heals.py."""
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
# unit: conveyor/pylib/foreman/overlines.py
# unit: conveyor/pylib/tests/foreman/filing_data_fixture.py
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/foreman/common_wake.py
import importlib
import json
import os
import sys
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")
watch_conveyor = importlib.import_module("pylib.foreman.watch_conveyor")
R = importlib.import_module("pylib.foreman.watch_record")
fx = importlib.import_module("pylib.tests.foreman.watcherfx")
host = importlib.import_module("pylib.tests.foreman.filing_data_fixture")
KINDS, T, NOW = fx.KINDS, fx.T, fx.NOW


class Watcher(fx.Watcher):
    """The shared watcher fixture (watcherfx.py), with acme the one record the watcher reads (R.RECS)."""

    def setUp(self):
        super().setUp()
        R.RECS = [("acme", self.t)]


class StillBlockedOnHealth(Watcher):
    # Bug it catches: a poll read from health (the snapshot timed out) after a card's 30-minute reminder kept the
    # reminder's reported key and made it again in stillblocked(), so the poll wrote it twice to conveyor-reported.txt.
    def test_reminder_key_once(self):
        key = f"stillblocked:c1:{T}:0"
        with open(R.SEEN, "w", encoding="utf-8") as fh:
            fh.write(f"acme/blocked:c1\nacme/{key}\n")
        r = self.record()
        with open(r.blockf, "w", encoding="utf-8") as fh:
            fh.write(f"c1\t{T}\t{NOW - 1900}\n")
        r.used, r.hcur = "health", [f"blocked:c1\tblocked\t#7\t#7 is blocked since {T}: its review failed"]
        with mock.patch.object(R.Record, "asked", return_value=set()):
            r.notread()
        self.assertEqual([R.f(x, 0) for x in r.cur].count(key), 1, f"the reminder's key, in the rows the poll writes: {r.cur}")


class CancelledHeldLanding(Watcher):
    # Bug it catches: a landing held in conveyor-held.txt (landed:1:1) was made again from the kept row after the
    # Foreman appended "-1" (await_of() then gives no [1, 1]), so the next wake still named #1.
    def rows(self, awaited):
        kept = [{"key": "landed:1:1", "issues": "#1", "text": "#1 landed as abc123: your step is due"}]
        snap = json.dumps({"belt": [], "queue": {"next": []}, "recordsNewer": False, "controlNewer": False,
                           "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [],
                                      "time": T, "pushFailingSince": None}})
        rc, out = R.problems(snap, "--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                             "--argjson", "await", awaited, "--argjson", "kept", json.dumps(kept), "--argjson", "owed", "[]",
                             "--argjson", "hist", "[null]", "--slurpfile", "kinds", KINDS)
        self.assertEqual(rc, 0, out)
        return [R.f(x, 0) for x in out if x]

    def test_cancelled_wait_drops_the_kept_landing(self):
        self.assertIn("landed:1:1", self.rows("[[1,1]]"), "a kept landing still awaited is made again")
        self.assertNotIn("landed:1:1", self.rows("[]"), "a kept landing whose wait the Foreman ended")


class HistoryWaits(Watcher):
    def setUp(self):
        super().setUp()
        R.RECS = [("acme", "remote/project")]
        os.makedirs(self.t + "/remote/project/.conveyor")
        os.makedirs(self.t + "/remote/project/conveyor")
        os.makedirs(self.t + "/archive")
        self.put("remote/project/.conveyor/project.json", "{}")
        self.put("remote/project/conveyor/conveyor.sh", '[ "$1" = state-dir ] && echo "$TEST_STATE"\n')
        self.put("cards.jsonl", "")
        self.path = host.ssh(self, 'cd "$TEST_STATE" || exit 1\n' + host.RUN) + ":" + os.environ["PATH"]
        self.snap: dict = {"belt": [], "open": {"issues": []}, "recordsNewer": False, "controlNewer": False,
                           "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "time": T}}
        self.history = {"metrics": {"cards": []}, "pushedCards": []}
        self.reads = 0
        self.status = 0

    def ask(self, repo, main, what, *args, **kwargs):
        if what == "history":
            self.reads += 1
            return self.status, json.dumps(self.history)
        return 0, json.dumps(self.snap if what == "snapshot" else self.snap["health"])

    def poll(self, deliver):
        with mock.patch.object(R, "ask", side_effect=self.ask), mock.patch.object(common_wake, "ask", side_effect=self.ask), \
                mock.patch.object(common, "host_ssh", return_value="example.com"), \
                mock.patch.dict(os.environ, PATH=self.path, TEST_STATE=self.t), \
                mock.patch.object(common, "pending_put", side_effect=deliver), mock.patch.object(watch_conveyor, "ended", return_value=False), \
                mock.patch.object(R.Record, "asked", return_value=set()):
            return watch_conveyor.Poll(NOW).run()

    def test_closed_wait_repeats_history_forever(self):
        self.put("await-acme.txt", "1\n2\n3\n4\n1")
        self.snap["open"]["issues"] = [{"issue": 2}]
        self.snap["belt"] = [{"issue": 3, "card": "c3"}]
        self.history["pushedCards"] = [{"issue": 4, "sha": "abcd"}]
        wakes = []

        def deliver(text):
            wakes.append(text)
            return True

        self.assertEqual(self.poll(deliver), 0)
        self.assertEqual(common._read(self.t + "/await-acme.txt", whole=True), "1\n2\n3\n4\n1\n-1\n")
        self.assertEqual(watch_conveyor.await_of("acme"), "[[2,1],[3,1]]")
        self.assertIn("#4 landed as abcd", wakes[0])
        self.snap.update(belt=[], pushedCards=[{"issue": 2}, {"issue": 3}])
        self.assertEqual(self.poll(deliver), 0)
        self.assertEqual(self.reads, 1)
        self.assertEqual("".join(wakes).count("#1 closed without landing"), 1)
        self.assertEqual(watch_conveyor.await_of("acme"), "[]")

    def test_unread_lists_or_a_later_wait_must_not_cancel_the_issue(self):
        self.put("await-acme.txt", "5\n")
        self.status = 1
        self.poll(self.fail)
        self.status = 0
        self.snap["open"] = None
        self.poll(self.fail)
        self.snap["open"] = {"issues": [{"issue": 6}]}

        def renew(text):
            self.assertIn("#5 closed without landing", text)
            with open(self.t + "/await-acme.txt", "a", encoding="utf-8") as fh:
                fh.write("5\n")
            return True

        self.assertEqual(self.poll(renew), 0)
        self.assertEqual(watch_conveyor.await_of("acme"), "[[5,2]]")

    def test_unknown_push_cannot_consume_a_wait_as_closed(self):
        self.put("await-acme.txt", "7\n")
        self.snap["open"] = {"issues": [{"issue": 10}]}
        self.snap["health"].update(pushing={"unknown": "Cannot read push records"}, unpushed=None)
        self.snap["metrics"] = {"cards": [{"issue": 7, "state": "landed", "card": "c7"}]}
        self.assertEqual(self.poll(self.fail), 1)  # No wake.
        self.assertEqual(self.reads, 0)
        self.assertEqual(watch_conveyor.await_of("acme"), "[[7,1]]")

    def test_wait_filed_after_the_issue_read_loses_its_landing(self):
        # The feed has read through #199 when the Foreman starts waiting for the newly filed #200.
        self.snap["open"] = {"issues": [{"issue": 199}]}
        self.put("await-acme.txt", "200\n")
        self.poll(self.fail)
        self.assertEqual(watch_conveyor.await_of("acme"), "[[200,1]]")
        self.snap["pushedCards"] = [{"issue": 200, "sha": "def"}]
        wake = mock.Mock(return_value=True)
        self.assertEqual(self.poll(wake), 0)
        self.assertIn("#200 landed as def", wake.call_args.args[0])

    def test_pushes_older_than_history_are_reported_as_closed(self):
        self.snap["open"] = {"issues": [{"issue": 10}]}
        self.put("await-acme.txt", "7\n8\n9\n")
        # The watcher was down until both pushes aged out. The archive has moved only the first.
        for i, path in ((7, "archive/ended.jsonl"), (8, "cards.jsonl")):
            self.put(path, json.dumps({"step": "pushed", "issue": i, "sha": f"abc{i}", "time": "2026-11-01T00:00:00Z"}) + "\n")
        wake = mock.Mock(return_value=True)
        self.assertEqual(self.poll(wake), 0)
        self.assertIn("#7 landed as abc7", wake.call_args.args[0])
        self.assertIn("#8 landed as abc8", wake.call_args.args[0])
        self.assertEqual(common._read(self.t + "/await-acme.txt"), "7\n8\n9\n-9")

    def test_failed_archive_read_cannot_prove_closure(self):
        self.snap["open"] = {"issues": [{"issue": 10}]}
        self.put("await-acme.txt", "7\n")
        self.put("archive/ended.jsonl", "broken\n")
        self.poll(self.fail)
        self.assertEqual(watch_conveyor.await_of("acme"), "[[7,1]]")

    def test_interrupted_snapshot_leaves_private_copies(self):
        name = "conveyor-snapshot-acme.json"
        path = self.t + "/" + name
        self.put(name + ".tmp", "partial")
        self.put(name + ".123", "old")
        self.put(name + ".123.keep", "keep")
        partial = os.stat(path + ".tmp")
        self.poll(lambda text: True)
        self.assertTrue(os.path.samestat(partial, os.stat(path)))
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(common._read(path)), self.snap)
        self.assertFalse(os.path.exists(path + ".123"))
        self.assertTrue(os.path.exists(path + ".123.keep"))


class GitHubAlertOnce(Watcher):
    # Bug it catches: the third bad poll (the alert) did not save its time, so a bad poll over 3 polls after the
    # second one began the count again, the key left the rows and its reported key went: the same outage alerted again.
    def test_outage_keeps_the_key(self):
        path = self.t + "/conveyor-ghout-acme.txt"
        row = "gh\tgh signed out\t\tgh is signed out"
        kept = []
        for now in (NOW, NOW + 60, NOW + 120, NOW + 300):
            r = self.record(now)
            r.cur = [row]
            r.thirdpoll("gh", path, "")
            kept.append(r.cur == [row])
        self.assertEqual(kept, [False, False, True, True], "polls 1 to 4 of one outage: the key in the rows")


# A snapshot's stuck entries: a build with no output and its process alive, and one whose process is gone.
SILENT = {"card": "c1", "issue": 7, "step": "build", "since": T, "late": True, "outputAt": None, "process": "idle"}
GONE = {"card": "c2", "issue": 8, "step": "build", "since": T, "late": True, "outputAt": None, "process": "gone"}


class StuckRecheck(Watcher):
    def stuck(self, snap_stuck, health):
        rec = json.dumps({"recordsNewer": False, "health": {"blocked": [], "stuck": snap_stuck}})
        with mock.patch.object(common_wake, "ask", return_value=health):
            out = common_wake.recheck("acme", self.t, rec, self.t + "/err")
        return json.loads(out)["health"]["stuck"]

    # Bug it catches: health, read now, lists the card at the same step as restarted for a stall ("ended and retried"),
    # but the status kept the snapshot's older no-output reason, as the recheck matched by card alone.
    def test_health_reason_replaces_the_old_one(self):
        now = dict(SILENT, since="2026-12-03T09:00:00Z", did="ended and retried")
        del now["process"], now["outputAt"]
        self.assertEqual(self.stuck([SILENT], (0, json.dumps({"stuck": [now]}))), [now])

    # Bug it catches (#1784's D1): with health not read (it timed out) and no card record newer, a build whose live
    # output came after the snapshot was still named stuck from it; one whose process is gone writes nothing, and stays.
    def test_health_unread_keeps_no_live_process(self):
        self.assertEqual(self.stuck([SILENT, GONE], (124, "")), [GONE])

    # Bug it catches (review E1): health lists c1's own stopped process 5 with alive 5 too; the stopped row's text names
    # no process alive, so restuck() matched it with health's alive pid, its key never matched, and in a Foreman of two
    # projects the wake with the command that resumes the process was dropped.
    def test_restuck_keeps_a_stopped_row_whose_entry_gives_alive_too(self):
        entry = {"card": "c1", "issue": 7, "step": "build", "since": T, "late": True,
                 "stopped": {"pid": 5, "since": T}, "alive": {"pid": 5, "shut": True}}
        health = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [entry], "time": T, "pushFailingSince": None}
        rec = json.dumps({"recordsNewer": False, "snapshotAt": T, "health": health})
        rc, rows = R.problems(rec, "--argjson", "push", "-1", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                              "--argjson", "await", "[]", "--argjson", "hist", "[null]", "--slurpfile", "kinds", KINDS)
        self.assertEqual(rc, 0, rows)
        row = "alpha\t" + rows[0]
        self.assertTrue(row.startswith("alpha\tstopped:c1:5\tstopped\t"), row)
        woke = []
        with mock.patch.object(common_wake, "ask", return_value=(0, json.dumps(health))):
            out = common_wake.restuck("beta", [row], [("alpha", self.t), ("beta", self.t)], self.t + "/seen",
                                      {"alpha": rec}, lambda now: woke.append(now) or 0)
        self.assertEqual(out, ([row], 0))
        self.assertEqual(woke, [[row]], "the stopped row of c1, still listed by health, did not wake")

    # Bug it catches (self-heals list): c1's stopped process 5 resumed during the read and stays stuck at build;
    # restuck() kept the old stopped row by card alone, so the wake still gave the kill -CONT advice.
    def test_restuck_drops_a_stopped_row_whose_process_resumed(self):
        entry = {"card": "c1", "issue": 7, "step": "build", "since": T, "late": True, "stopped": {"pid": 5, "since": T}}
        health = {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [entry], "time": T, "pushFailingSince": None}
        rec = json.dumps({"recordsNewer": False, "snapshotAt": T, "health": health})
        rc, rows = R.problems(rec, "--argjson", "push", "-1", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                              "--argjson", "await", "[]", "--argjson", "hist", "[null]", "--slurpfile", "kinds", KINDS)
        self.assertEqual(rc, 0, rows)
        row = "alpha\t" + rows[0]
        self.assertTrue(row.startswith("alpha\tstopped:c1:5\tstopped\t"), row)
        resumed = dict(health, stuck=[{k: v for k, v in entry.items() if k != "stopped"}])
        woke = []
        with mock.patch.object(common_wake, "ask", return_value=(0, json.dumps(resumed))):
            out = common_wake.restuck("beta", [row], [("alpha", self.t), ("beta", self.t)], self.t + "/seen",
                                      {"alpha": rec}, lambda now: woke.append(now) or 0)
        self.assertEqual((out, woke), (([], 0), []), "the stopped row of c1, whose process resumed, still woke")


class KeptKeys(Watcher):
    """Record.rows() of a snapshot read whole that cannot say whether a reported problem cleared: its key stays in the
    rows the poll writes to conveyor-reported.txt, so the next poll that lists the problem does not wake again."""

    def keys(self, snap, seen):
        with open(R.SEEN, "w", encoding="utf-8") as fh:
            fh.write(seen)
        snap = dict(snap, recordsNewer=False, queue=snap.get("queue", {"next": []}), open={"held": []},
                    health={"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "time": T,
                            **snap.get("health", {})})

        def ask(repo, main, what, *a, **k):
            return (0, json.dumps(snap)) if what == "snapshot" else (124, "")
        with mock.patch.object(R, "ask", side_effect=ask), mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.object(R, "owed_lines", return_value='[[5, "OWED check the pane", 123]]'):
            r = self.record()
            rows = r.rows()
        self.assertEqual(r.outcome, "ok", f"the snapshot read whole: {common._read(r.errf)}")
        return [R.f(x, 1) for x in rows]

    def test_unknown_push_keeps_reported_checks_and_blocks_from_waking_again(self):
        # Bug caught (E1): unreadable push records null pushError/pushFailingSince/landingPr, so pushtimeout, pushbusy
        # and prmerge keys were dropped from conveyor-reported.txt and woke the Foreman again on the next readable poll.
        snap = {"belt": [], "health": {"pushing": {"unknown": "Cannot read push records"},
                                       "unpushed": None, "pushFailingSince": None, "pushError": None, "landingPr": None}}
        reported = ["owed:5:123", "push", "push:abc123", "pushtimeout:abc123:2026-12-29T00:00:00Z",
                    "pushbusy:abc123", "prmerge:7:2026-12-29T00:00:00Z"]
        seen = "".join(f"acme/{key}\n" for key in reported + ["pushok:abc123:old"])
        keys = self.keys(snap, seen)
        for key in reported:
            self.assertIn(key, keys)
        self.assertNotIn("pushok:abc123:old", keys)

    # Bug it catches (#1961's follow-up): a snapshot built before a control change (controlNewer) has no idle row, so
    # the reported idle key left conveyor-reported.txt with its marker, and two polls of the rebuilt snapshot woke the
    # Foreman again for the same idle belt.
    def test_control_change_keeps_the_idle_key(self):
        open(f"{self.t}/conveyor-idle-acme.txt", "w", encoding="utf-8").close()
        self.assertIn("idle", self.keys({"controlNewer": True, "belt": []}, "acme/idle\n"))
        self.assertTrue(os.path.exists(f"{self.t}/conveyor-idle-acme.txt"), "the idle marker")

    # Bug it catches: after an idle wake, `control now` starts a card and the kept snapshot (controlNewer) shows it on
    # the belt; the idle key stayed reported, so when that card ended before the rebuilt snapshot read, the new idle
    # period sent no wake.
    def test_control_change_with_a_card_on_the_belt_drops_the_idle_key(self):
        open(f"{self.t}/conveyor-idle-acme.txt", "w", encoding="utf-8").close()
        self.assertNotIn("idle", self.keys({"controlNewer": True, "belt": [{"issue": 9, "step": "build"}]}, "acme/idle\n"))
        self.assertFalse(os.path.exists(f"{self.t}/conveyor-idle-acme.txt"), "the idle marker")

    # Bug it catches: a history read that timed out dropped the owed-check row woken before (its issue pushed only in
    # the history), so its key left conveyor-reported.txt and the next good history read woke the same check again.
    def test_history_timeout_keeps_the_owed_key(self):
        self.assertIn("owed:5:123", self.keys({"controlNewer": False, "belt": [{"issue": 9, "step": "build"}]}, "acme/owed:5:123\n"))

    # Bug it catches: a held follow-up woken for a file change, then released (no fileChanged: only held cards get one)
    # and held again on the same commit woke again, as the released card's poll dropped its key. A card that left the
    # queue drops it, so a new hold of it later can wake.
    def test_released_follow_up_keeps_its_file_change_key(self):
        seen = "acme/fuchanged:f1:abcdef1\n"
        q = {"next": [], "cards": [{"card": "f1", "held": False}]}
        self.assertIn("fuchanged:f1:abcdef1", self.keys({"controlNewer": False, "belt": [], "queue": q}, seen))
        self.assertNotIn("fuchanged:f1:abcdef1", self.keys({"controlNewer": False, "belt": [], "queue": {"next": [], "cards": []}}, seen))


class LongWaitOnce(Watcher):
    # Bug it catches (self-heals list): a card that crossed waitLimitMin, ran tests during an intervening poll, and
    # waited again before landing woke the Foreman a second time because the intervening poll dropped its reported key.
    # Keeping its longwait:<card> key while open on the belt prevents the second wake without shadowing health.waiting
    # ("needs the owner's yes", key waiting:<card>) if the card later stops for the owner's yes.
    def test_long_wait_wakes_once_across_gap_and_does_not_shadow_owner_yes(self):
        lw1 = {"card": "c1", "issue": 1, "step": "waiting", "since": T, "waitedMin": 31, "waitedOn": [{"card": "c2", "issue": 2}]}
        lw2 = {"card": "c1", "issue": 1, "step": "waiting", "since": T, "waitedMin": 35,
               "waitedOn": [{"card": "c2", "issue": 2}, {"card": "c3", "issue": 3}]}
        yes = {"card": "c1", "issue": 1, "since": T, "reason": "it changes lint policy"}
        snaps = [
            {"belt": [{"card": "c1", "issue": 1, "landed": False}], "queue": {"next": []}, "recordsNewer": False, "controlNewer": False,
             "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "longWait": [lw1], "time": T, "pushFailingSince": None}},
            {"belt": [{"card": "c1", "issue": 1, "landed": False}], "queue": {"next": []}, "recordsNewer": False, "controlNewer": False,
             "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "longWait": [], "time": T, "pushFailingSince": None}},
            {"belt": [{"card": "c1", "issue": 1, "landed": False}], "queue": {"next": []}, "recordsNewer": False, "controlNewer": False,
             "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "longWait": [lw2], "time": T, "pushFailingSince": None}},
            {"belt": [], "queue": {"next": []}, "recordsNewer": False, "controlNewer": False,
             "health": {"loop": True, "gh": True, "blocked": [], "waiting": [yes], "stuck": [], "longWait": [], "time": T, "pushFailingSince": None}},
        ]
        wakes = []
        cur = [snaps[0]]

        def ask(repo, main, what, *a, **k):
            return 0, json.dumps(cur[0] if what == "snapshot" else cur[0]["health"])

        with mock.patch.object(R, "ask", side_effect=ask), mock.patch.object(common_wake, "ask", side_effect=ask), \
                mock.patch.object(common, "pending_put", side_effect=lambda text: wakes.append(text) or True), \
                mock.patch.object(R.Record, "asked", return_value=set()), \
                mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_SESSION_PID": ""}):
            rcs = []
            for i, sp in enumerate(snaps):
                cur[0] = sp
                rcs.append(watch_conveyor.Poll(NOW + i * 60).run())
        self.assertEqual(rcs, [0, 1, 1, 0], f"polls: first wait wakes, gap & second wait do not, owner's yes wakes; wakes={wakes}")
        self.assertEqual(len(wakes), 2, wakes)
        self.assertIn("#1 has waited 31 minutes on #2", wakes[0])
        self.assertIn("#1 needs the owner's yes", wakes[1])


if __name__ == "__main__":
    unittest.main()
