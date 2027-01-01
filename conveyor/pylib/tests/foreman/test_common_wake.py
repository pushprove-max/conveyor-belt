# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/common_wake.py, the wake's functions ported from lib.sh and owed.sh, called directly for the cases no
command run shows at once (watch-setaside.test.sh and watch-landed.test.sh run the watcher); the status tail through
its callers, `foreman status` (watch_conveyor.status) and `hooks/units-fetch.sh foreman`. Run by conveyor/unit/unit.sh when
pylib/foreman/common_wake.py changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone, as the Test step runs it:
python3 conveyor/pylib/tests/foreman/test_common_wake.py."""
import contextlib
import importlib
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")
watch_conveyor = importlib.import_module("pylib.foreman.watch_conveyor")
R = importlib.import_module("pylib.foreman.watch_record")
idle = importlib.import_module("pylib.foreman.idle")
ROOT = os.path.dirname(CODE)
REVIVE_TRY = "the watchers ended while the session lives: starts them again from "

# foremanOf(<the fields of a units-fetch.sh foreman row>, <session>) of hooks/sources.ts, printed as JSON: node -e
# <this> <sources.ts> <the fields as JSON> <session>.
FOREMAN_OF = r"""
import { register } from 'node:module';
import { pathToFileURL } from 'node:url';
register('data:text/javascript,' + encodeURIComponent(`export async function resolve(s, c, next) {
  if (/^[.][.]?[/]/.test(s) && !/[.][a-z]+$/.test(s)) { try { return await next(s + '.ts', c) } catch {} }
  return next(s, c) }`));
const { foremanOf } = await import(pathToFileURL(process.argv[1]).href);
console.log(JSON.stringify(foremanOf(JSON.parse(process.argv[2]), process.argv[3])));
"""
N1 = "conveyor: a set-aside record of card c9 passes the record check now, but its lines have left the state"
N2 = "conveyor: a set-aside record of card c7 passes the record check now; it is back in the state"
N3 = N2.replace("c7", "c6")


class SetAsideKeep(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)

    def test_setasidekeep(self):
        # Moved from watch-setaside.test.sh (lib.sh setasidekeep is gone): a kept file with a note already woken (its
        # key in the reported keys) and one not, and the read's notes, two of them and one a copy of the kept one. Bug
        # caught: a woken note kept on would never leave the file, and one not woken dropped is lost; a note kept twice
        # would be a second row. Then all woken, and no notes: the file goes.
        f, seen = self.t + "/kept.txt", self.t + "/kept.seen"
        key = {n: common_wake.setasiderows(n)[0].split("\t")[0] for n in (N1, N2, N3)}
        with open(f, "w", encoding="utf-8") as o:
            o.write(f"{N1}\n{N2}\n")
        with open(seen, "w", encoding="utf-8") as o:
            o.write(f"beta/{key[N1]}\n")
        self.assertTrue(common_wake.setasidekeep(f, "beta", f"{N2}\n{N3}", seen))
        with open(f, encoding="utf-8") as i:
            self.assertEqual(i.read(), f"{N2}\n{N3}\n", "the woken note stays, or a note not woken is lost or kept twice")
        with open(seen, "a", encoding="utf-8") as o:
            o.write(f"beta/{key[N3]}\nbeta/{key[N2]}\n")
        self.assertTrue(common_wake.setasidekeep(f, "beta", "", seen))
        self.assertFalse(os.path.exists(f), "every note woken and none read: the file stays")


def snap(card, step, **more):
    """A kept snapshot's text whose health holds card stuck at step."""
    return json.dumps({"health": {"blocked": [], "stuck": [{"card": card, "issue": 1, "step": step, "since": "2026-12-08T09:00:00Z", **more}]}})


def stuckrow(repo, card):
    return f"{repo}\tstuck:{card}\tstuck\t#1\t#1 is stuck: no new step and no output since 2026-12-08T09:00:00Z (last step: build)"


class Restuck(unittest.TestCase):
    """restuck() through the watcher's poll (Poll.run()) of the records alpha and beta, whose reads (Record.rows(),
    stubbed) gave the rows and snapshots a case names, with `conveyor.sh health` stubbed (ask): health[repo] is the
    stuck list its read gives now, and said[repo] a note its read says on stderr. events holds, in order, ("ask", repo)
    for each health read and ("wake", text) for each wake put in pending."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (common, "PENDING"), (R, "SEEN"), (R, "HELDF"), (R, "RECS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        self.seen, self.health, self.longwait, self.said, self.events = self.t + "/seen", {}, {}, {}, []
        self.recs = [("alpha", self.t + "/alpha"), ("beta", self.t + "/beta")]
        common.FD, common.PENDING, R.SEEN, R.HELDF, R.RECS = self.t, self.t + "/pending", self.seen, self.t + "/held", self.recs

        def ask(repo, main, *args, limit=None, err=None, **_):
            self.events.append(("ask", repo))
            if repo in self.said and isinstance(err, str):
                with open(err, "a", encoding="utf-8") as o:
                    o.write(self.said[repo] + "\n")
            # Health gives each stuck entry its issue and since, as snap() does: restuck() wakes with health's text.
            stuck = [{"issue": 1, "since": "2026-12-08T09:00:00Z", **e} for e in self.health.get(repo, [])]
            return 0, json.dumps({"blocked": [], "stuck": stuck, "longWait": self.longwait.get(repo, [])})

        def put(text):
            self.events.append(("wake", text))
            return True
        for p in (mock.patch.object(common_wake, "ask", ask), mock.patch.object(common, "pending_put", put),
                  mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_SESSION_PID": ""})):
            p.start()
            self.addCleanup(p.stop)

    def poll(self, rows, snaps):
        """Poll.run() of a poll whose reads gave rows, each from its record's snapshot in snaps; its exit. Only the
        record's read (Record.rows()) is stubbed: the real Poll.records() must save the snapshot restuck() checks (bug:
        a stub of records() that set snaps itself passed with that save removed)."""
        def read(r):
            r.rec = snaps.get(r.repo, "")
            return [x for x in rows if x.split("\t")[0] == r.repo]
        with mock.patch.object(R.Record, "rows", read):
            return watch_conveyor.Poll(1000).run()

    def test_restuck_checks_the_last_record_once_an_earlier_one_waited(self):
        # Bug caught (self-heals list): restuck skipped the last record read, though its own health reads of the
        # earlier records can take minutes, in which beta's card landed: its old stuck row still woke.
        # And (review E1): alpha's row, once checked, waited for beta's health read before its wake, so a landing of
        # alpha's card in that read still woke as stuck: the row must wake before beta is asked.
        self.health = {"alpha": [{"card": "c1", "step": "build"}], "beta": []}
        snaps = {"alpha": snap("c1", "build"), "beta": snap("c2", "build")}
        rows = [stuckrow("alpha", "c1"), stuckrow("beta", "c2")]
        self.assertEqual(self.poll(rows, snaps), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("wake", watch_conveyor.wake(rows[:1])), ("ask", "beta")],
                         "alpha's checked row did not wake before beta's health read, or beta's card, landed while "
                         "alpha's health was read, still woke")
        # With no earlier record read again, the last one, read just now, is not asked again and wakes as it was read.
        os.remove(self.seen)
        self.events = []
        self.assertEqual(self.poll(rows[1:], snaps), 0)
        self.assertEqual(self.events, [("wake", watch_conveyor.wake(rows[1:]))],
                         "the last record was asked for health again with no wait before it, or its row did not wake")

    def test_restuck_drops_a_row_whose_card_is_stuck_at_a_newer_step(self):
        # Bug caught (self-heals list): restuck rechecked the kept snapshot file, which `foreman status` had rewritten
        # meanwhile with c1 stuck at test; fresh health confirmed test, and the row the poll made at build passed by
        # its card id. The poll's own snapshot (snaps) is the one its rows came from.
        with open(self.t + "/conveyor-snapshot-alpha.json", "w", encoding="utf-8") as o:
            o.write(snap("c1", "test"))
        self.health = {"alpha": [{"card": "c1", "step": "test"}]}
        self.assertEqual(self.poll([stuckrow("alpha", "c1")], {"alpha": snap("c1", "build")}), 1)
        self.assertEqual(self.events, [("ask", "alpha")], "the row of c1 stuck at build woke, though c1 is now stuck at test")

    def test_restuck_drops_a_row_whose_card_was_restarted_for_a_stall(self):
        # Bug caught (self-heals list): the engine restarted c1 for a stall at the same step while beta was read; health
        # now lists it "ended and retried" (did: a new row key), but the row kept by card id woke with the old
        # no-output reason.
        self.health = {"alpha": [{"card": "c1", "step": "build", "did": "ended and retried"}],
                       "beta": [{"card": "c2", "step": "build"}]}
        rows = [stuckrow("alpha", "c1"), stuckrow("beta", "c2")]
        self.assertEqual(self.poll(rows, {"alpha": snap("c1", "build"), "beta": snap("c2", "build")}), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("ask", "beta"), ("wake", watch_conveyor.wake(rows[1:]))],
                         "the no-output row of c1, restarted for a stall since, woke")

    def test_restuck_drops_a_row_whose_alive_process_ended(self):
        # Bug caught (self-heals list): c1's build process ended after the poll's row named it alive, before the health
        # read; health lists c1 at the same step with no alive, but the row kept by its key alone woke with "process 41
        # is alive" and the advice to shut it. A row whose process health still gives alive is kept and wakes.
        alive = "; its own process 41 is alive: `conveyor.sh shut c1` ends it, then `conveyor.sh retry 1` takes the card"
        rows = [stuckrow("alpha", "c1") + alive, stuckrow("beta", "c2")]
        snaps = {"alpha": snap("c1", "build", alive={"pid": 41, "shut": True}), "beta": snap("c2", "build")}
        self.health = {"alpha": [{"card": "c1", "step": "build", "alive": {"pid": 41, "shut": True}}],
                       "beta": [{"card": "c2", "step": "build"}]}
        self.assertEqual(self.poll(rows, snaps), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("wake", watch_conveyor.wake(rows[:1])), ("ask", "beta"),
                                       ("wake", watch_conveyor.wake(rows[1:]))], "a row whose process is alive still")
        os.remove(self.seen)
        self.events, self.health["alpha"] = [], [{"card": "c1", "step": "build"}]
        self.assertEqual(self.poll(rows, snaps), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("ask", "beta"), ("wake", watch_conveyor.wake(rows[1:]))],
                         "the row of c1 naming its ended process alive woke")

    def test_restuck_wakes_with_the_reason_fresh_health_gives(self):
        # Bug caught (review): the key matched, so restuck kept the poll's row and woke with its old reason, the
        # overdue case "old" the snapshot named, though fresh health lists case "new" overdue now.
        old = "alpha\tstuck:c1\tstuck\t#1\t#1 is stuck: its test step has had old running since 2026-12-08T09:00:00Z"
        self.health = {"alpha": [{"card": "c1", "issue": 1, "step": "test", "since": "2026-12-08T09:30:00Z", "cases": ["new"]}]}
        self.assertEqual(self.poll([old], {"alpha": snap("c1", "test", cases=["old"])}), 0)
        new = "alpha\tstuck:c1\tstuck\t#1\t#1 is stuck: its test step has had new running since 2026-12-08T09:30:00Z"
        self.assertEqual(self.events, [("ask", "alpha"), ("wake", watch_conveyor.wake([new]))],
                         "the wake did not give the reason fresh health gives (case new, since 09:30)")

    def test_restuck_adds_the_note_its_health_read_said(self):
        # Bug caught (self-heals list, D1): no test held that a set-aside note restuck's own health read says is a
        # row of this wake; without it the note woke one poll later, read from the error file.
        # And (self-heals list): the note went in the poll's last wake, not in the early stuck wake that follows the
        # read, so a waiter that relayed the stuck wake stopped the watcher before the note was put.
        self.health, self.said = {"alpha": [{"card": "c1", "step": "build"}]}, {"alpha": N1}
        row = stuckrow("alpha", "c1")
        self.assertEqual(self.poll([row], {"alpha": snap("c1", "build")}), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("wake", watch_conveyor.wake([row] + ["alpha\t" + x for x in common_wake.setasiderows(N1)]))],
                         "the note health said while restuck read it is not in the stuck wake that read put")

    def test_restuck_checks_the_last_record_before_the_idle_reread(self):
        # Bug caught (self-heals list): with alpha idle and beta's stuck row the only one to check, restuck skipped
        # beta (no earlier record waited), and reidle()'s snapshot ask of alpha, which can take minutes, came before
        # beta's wake: a landing of beta's card in that ask still woke as stuck. Beta must be checked and woken first.
        def ask(repo, main, *args, **_):
            self.events.append(("snapshot", repo))
            return 0, json.dumps({"belt": [], "queue": {"next": []}})
        self.health = {"beta": [{"card": "c2", "step": "build"}]}
        rows = [f"alpha\tidle\tidle\t\t{idle.IDLETEXT}", stuckrow("beta", "c2")]
        with mock.patch.object(R, "ask", ask):
            self.assertEqual(self.poll(rows, {"beta": snap("c2", "build")}), 0)
        self.assertEqual(self.events, [("ask", "beta"), ("wake", watch_conveyor.wake(rows[1:])), ("snapshot", "alpha"),
                                       ("wake", watch_conveyor.wake(rows[:1]))],
                         "beta's stuck row was not checked and woken before alpha's idle snapshot was asked again")

    def test_restuck_early_wake_names_a_blocked_card_not_yet_reported(self):
        # Bug caught (self-heals list): alpha's checked stuck row, the poll's only new row, woke early with no `not yet
        # reported` line for beta's older blocked card, whose wake is still pending; the poll's last wake then had no new
        # row, so no wake of the poll named beta's card, as docs/foreman.md says the next wake does.
        os.makedirs(self.t + "/pending")
        blocked = "beta\tblocked:c7\tblocked\t#7\t#7 is blocked since 1970-01-01T00:00:00Z: tests failed"
        with open(self.t + "/pending/1.wake", "w", encoding="utf-8") as o:
            o.write("Conveyor: beta: blocked: #7\nbeta: #7 is blocked since 1970-01-01T00:00:00Z: tests failed\n")
        with open(self.seen, "w", encoding="utf-8") as o:
            o.write("beta/blocked:c7\n")
        self.health = {"alpha": [{"card": "c1", "step": "build"}]}
        rows = [stuckrow("alpha", "c1"), blocked]
        self.assertEqual(self.poll(rows, {"alpha": snap("c1", "build")}), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("wake", watch_conveyor.wake(rows[:1]) + "beta: not yet reported: blocked #7 (card c7)\n")],
                         "the early stuck wake left out beta's blocked card no session has got, or a later wake repeated it")

    def test_restuck_rechecks_long_wait_rows(self):
        # Bug caught (self-heals list): _unrep() skipped rows of kind "waiting" (health.longWait), so in a group of two
        # projects a long wait on alpha whose holder landed while beta was read still woke the Foreman; and one still
        # waiting was not refreshed or woken before beta's health read.
        lw = {"card": "c1", "issue": 1, "step": "waiting", "since": "2026-12-08T09:00:00Z", "waitedMin": 31, "waitedOn": [{"card": "c2", "issue": 2}]}
        snaps = {"alpha": json.dumps({"health": {"blocked": [], "stuck": [], "longWait": [lw]}}), "beta": snap("c2", "build")}
        wrow = "alpha\tlongwait:c1\twaiting\t#1\t#1 has waited 31 minutes on #2"
        rows = [wrow, stuckrow("beta", "c2")]
        self.health = {"beta": [{"card": "c2", "step": "build"}]}
        self.longwait = {"alpha": []}
        self.assertEqual(self.poll(rows, snaps), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("ask", "beta"), ("wake", watch_conveyor.wake(rows[1:]))],
                         "alpha's long wait that ended during beta's read still woke the Foreman")
        os.remove(self.seen)
        self.events = []
        self.health = {"beta": []}
        self.longwait = {"alpha": [{**lw, "waitedMin": 35}]}
        refreshed = "alpha\tlongwait:c1\twaiting\t#1\t#1 has waited 35 minutes on #2"
        self.assertEqual(self.poll(rows, snaps), 0)
        self.assertEqual(self.events, [("ask", "alpha"), ("wake", watch_conveyor.wake([refreshed])), ("ask", "beta")],
                         "alpha's live long wait was not refreshed and woken before beta's health read")

    def test_restuck_note_goes_in_later_idle_wake_when_stuck_clears(self):
        # Bug caught (self-heals h2dace4e79bdd): alpha's health read emitted a set-aside note and cleared alpha's last
        # stuck row, so restuck() left the note only in self.cur; reidle()'s putnow() then sent beta's idle wake
        # without it, and a waiter relaying that wake could stop the watcher while gamma's snapshot still read.
        R.RECS = [("alpha", self.t + "/alpha"), ("beta", self.t + "/beta"), ("gamma", self.t + "/gamma")]
        self.health, self.said = {"alpha": []}, {"alpha": N1}
        rows = [stuckrow("alpha", "c1"), f"beta\tidle\tidle\t\t{idle.IDLETEXT}", f"gamma\tidle\tidle\t\t{idle.IDLETEXT}"]

        def ask_snap(repo, main, *args, **_):
            self.events.append(("snapshot", repo))
            return 0, json.dumps({"belt": [], "queue": {"next": []}})
        with mock.patch.object(R, "ask", ask_snap):
            self.assertEqual(self.poll(rows, {"alpha": snap("c1", "build")}), 0)
        note = "alpha\t" + common_wake.setasiderows(N1)[0]
        self.assertEqual(self.events[:4], [("ask", "alpha"), ("snapshot", "beta"),
                                           ("wake", watch_conveyor.wake([rows[1], note])), ("snapshot", "gamma")],
                         "alpha's set-aside note missed beta's idle wake before gamma's snapshot read")

    def test_restuck_unread_health_dates_cases_from_first_health_read(self):
        # Bug caught (self-heals h318c6aa41549): in a two-project poll, alpha's 09:00 snapshot listed an overdue case;
        # its first health read at 09:30 replaced it with a case started at 09:05, then restuck()'s second health read
        # timed out and stamped the 09:30 list with the 09:00 snapshotAt ("since 09:05 (as of 09:00Z)").
        snap_a = json.dumps({"snapshotAt": "2026-12-08T09:00:00Z", "recordsNewer": False, "controlNewer": False,
                             "belt": [], "queue": {"next": [{"issue": 1}]},
                             "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "time": "2026-12-08T09:00:00Z",
                                        "pushFailingSince": None, "stuck": [{"card": "c1", "issue": 1, "step": "test",
                                        "since": "2026-12-08T08:50:00Z", "late": True, "cases": ["old"], "alive": {"pid": 5}}]}})
        snap_b = json.dumps({"snapshotAt": "2026-12-08T09:31:00Z", "recordsNewer": False, "controlNewer": False,
                             "belt": [], "queue": {"next": [{"issue": 2}]},
                             "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [],
                                        "time": "2026-12-08T09:31:00Z", "pushFailingSince": None}})
        h1 = json.dumps({"time": "2026-12-08T09:30:00Z", "blocked": [], "stuck": [{"card": "c1", "issue": 1, "step": "test",
                         "since": "2026-12-08T09:05:00Z", "late": True, "cases": ["new"], "alive": {"pid": 5}}]})
        reads = [0]

        def ask_health(repo, main, *args, **_):
            reads[0] += 1
            return (0, h1) if reads[0] == 1 else (124, "")

        def ask_snap(repo, main, *args, **_):
            return 0, snap_a if repo == "alpha" else snap_b

        saved = (R.KINDS, R.PROBLEMS)
        self.addCleanup(setattr, R, "KINDS", saved[0])
        self.addCleanup(setattr, R, "PROBLEMS", saved[1])
        R.KINDS = os.path.join(ROOT, ".claude/scripts/dashboard_needs.json")
        R.PROBLEMS = importlib.import_module("pylib.foreman.watch_jq").problems()
        with open(self.t + "/conveyor-stuck-alpha.txt", "w", encoding="utf-8") as fh:
            fh.write("stuck:c1\t1796722000\n")
        with mock.patch.object(common_wake, "ask", ask_health), mock.patch.object(R, "ask", ask_snap), \
                mock.patch.object(R.Record, "asked", return_value=set()):
            self.assertEqual(watch_conveyor.Poll(1796722260).run(), 0)
        wakes = [t for k, t in self.events if k == "wake"]
        self.assertEqual(len(wakes), 1, self.events)
        self.assertIn("running since 2026-12-08T09:05:00Z (as of 09:30Z)", wakes[0], wakes[0])
        self.assertNotIn("(as of 09:00Z)", wakes[0], wakes[0])


class Recheck(unittest.TestCase):
    def test_recheck_keeps_healths_entry_of_a_stuck_card(self):
        # Bug caught (self-heals list): recheck kept the snapshot's entry of a card health still lists stuck at the
        # same step, so the watcher and `foreman status` named a process that had ended since as alive (and told the
        # owner to shut it), or missed one health now finds alive.
        for old, new in (({"alive": {"pid": 4242, "shut": True}}, {}), ({}, {"alive": {"pid": 4243, "shut": True}})):
            h = json.dumps({"blocked": [], "stuck": [{"card": "c1", "issue": 1, "step": "build", "since": "2026-12-08T09:00:00Z", **new}]})
            with mock.patch.object(common_wake, "ask", return_value=(0, h)):
                out = json.loads(common_wake.recheck("alpha", "/x", snap("c1", "build", **old), os.devnull))
            self.assertEqual(out["health"]["stuck"][0].get("alive"), new.get("alive"),
                             f"the snapshot's stuck entry {old} was kept over health's {new}")

    def test_recheck_keeps_healths_order_of_stuck_cards(self):
        # Bug caught (self-heals list): recheck mapped over the snapshot's stuck list, so `foreman status` named the
        # cards in the snapshot's order (c2, c1) in place of fresh health's (c1, c2).
        one = {"issue": 1, "step": "build", "since": "2026-12-08T09:00:00Z"}
        rec = json.dumps({"health": {"blocked": [], "stuck": [{"card": "c2", **one}, {"card": "c1", **one}]}})
        h = json.dumps({"blocked": [], "stuck": [{"card": "c1", **one}, {"card": "c2", **one}]})
        with mock.patch.object(common_wake, "ask", return_value=(0, h)):
            out = json.loads(common_wake.recheck("alpha", "/x", rec, os.devnull))
        self.assertEqual([x["card"] for x in out["health"]["stuck"]], ["c1", "c2"], "the snapshot's order was kept over health's")

    def test_recheck_drops_a_long_wait_health_no_longer_lists(self):
        # Bug caught (issue 3152): a kept snapshot with a longWait entry and no blocked or stuck card skipped the health
        # read, so the watcher and `foreman status` reported a wait that had ended since (its holder landed).
        rec = json.dumps({"health": {"blocked": [], "stuck": [], "longWait": [
            {"card": "c1", "issue": 1, "step": "waiting", "since": "2026-12-08T09:00:00Z", "waitedMin": 31, "waitedOn": [{"issue": 2}]}]}})
        with mock.patch.object(common_wake, "ask", return_value=(0, json.dumps({"blocked": [], "stuck": [], "longWait": []}))):
            out = json.loads(common_wake.recheck("alpha", "/x", rec, os.devnull))
        self.assertEqual(out["health"]["longWait"], [], "the snapshot's long wait was kept, though health lists none now")

    def test_recheck_nowblocked_skips_redundant_blocked_filter(self):
        # Bug caught (self-heals h9f8eaa653a77 / E1): with both recordsNow.blocked and recordsNow.waiting present,
        # foreman status redundantly filtered .health.blocked in recheck() before status_needs() replaced both lists
        # with NOWBLOCKED, while still needing the health read so set-aside notes (qsay) are restored and printed.
        b1 = {"card": "c1", "issue": 1, "since": "2026-12-08T09:00:00Z", "reason": "stale"}
        b2 = {"card": "c2", "issue": 2, "since": "2026-12-08T09:05:00Z", "reason": "fresh"}
        base = {"snapshotAt": "2026-12-08T09:00:00Z", "recordsNewer": True, "belt": [],
                "health": {"loop": True, "gh": True, "time": "2026-12-08T09:00:00Z", "pushFailingSince": None,
                           "blocked": [b1], "waiting": [], "stuck": []},
                "recordsNow": {"blocked": [b2], "waiting": []}}
        with mock.patch.object(common_wake, "ask", return_value=(0, json.dumps({"blocked": [], "stuck": []}))) as ask:
            out = json.loads(common_wake.recheck("alpha", "/x", json.dumps(base), os.devnull, nowblocked=True))
        ask.assert_called_once()
        self.assertEqual(out["health"]["blocked"], [b1])
        # With a stuck card too, health is read for stuck, and .health.blocked is still left for NOWBLOCKED.
        with_stuck = {**base, "health": {**base["health"], "stuck": [{"card": "c3", "issue": 3, "step": "build", "since": "2026-12-08T09:00:00Z"}]}}
        with mock.patch.object(common_wake, "ask", return_value=(0, json.dumps({"blocked": [], "stuck": []}))):
            out = json.loads(common_wake.recheck("alpha", "/x", json.dumps(with_stuck), os.devnull, nowblocked=True))
        self.assertEqual(out["health"]["stuck"], [])
        self.assertEqual(out["health"]["blocked"], [b1])
        # Without recordsNow.waiting, NOWBLOCKED does not apply, so recheck() still filters .health.blocked.
        partial = {**base, "recordsNow": {"blocked": [b2]}}
        with mock.patch.object(common_wake, "ask", return_value=(0, json.dumps({"blocked": [], "stuck": []}))):
            out = json.loads(common_wake.recheck("alpha", "/x", json.dumps(partial), os.devnull, nowblocked=True))
        self.assertEqual(out["health"]["blocked"], [])
        # Through the real caller watch_conveyor.status_one(): health is still read (so set-aside notes print via say),
        # and status prints NOWBLOCKED's c2.
        watch_jq = importlib.import_module("pylib.foreman.watch_jq")
        t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, t, True)
        for m, k in ((common, "FD"), (R, "KINDS"), (R, "PROBLEMS"), (R, "SEEN"), (R, "RECS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        common.FD, R.SEEN, R.RECS = t, t + "/conveyor-reported.txt", [("alpha", "/x")]
        R.KINDS, R.PROBLEMS = ROOT + "/.claude/scripts/dashboard_needs.json", watch_jq.problems()
        errf = t + "/err"
        open(errf, "w", encoding="utf-8").close()
        note = common_wake.HEARD + "c9 passes the record check now"

        def fake_health(_r, _m, _cmd, **_k):
            _k["err"](note)
            return 0, json.dumps({"blocked": [], "stuck": []})

        buf = io.StringIO()
        with mock.patch.object(R, "ask", return_value=(0, json.dumps(base))), \
                mock.patch.object(common_wake, "ask", side_effect=fake_health) as ask, \
                mock.patch.object(watch_conveyor.relheld, "lines", return_value=[]), \
                mock.patch.object(common, "filed_of", return_value=[]), \
                contextlib.redirect_stdout(buf):
            watch_conveyor.status_one("alpha", "/x", errf)
        ask.assert_called_once()
        self.assertIn(f"alpha: {note}", buf.getvalue())
        self.assertIn("#2 is blocked since 2026-12-08T09:05:00Z: fresh", buf.getvalue())
        self.assertNotIn("#1 is blocked", buf.getvalue())


class FreshGone(unittest.TestCase):
    def test_fresh_gone_reads_a_repo_name_with_a_colon(self):
        # Bug caught (self-heals list): with no host file the checkout's folder name is the repo's name, but FRESH_LINES
        # read a repo name with no colon, so a line of the checkout "Alpha:Work" matched no form and a wake of #7,
        # retried since, was kept as if still blocked.
        line = "Alpha:Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed"
        self.assertTrue(common_wake.fresh_gone(line, {"Alpha:Work": []}),
                        f"the line {line!r} was kept, though health of Alpha:Work holds no blocked card")

    def test_fresh_gone_reads_a_repo_name_with_colon_space(self):
        # Bug caught (self-heals list): FRESH_LINES read the repo up to the first ": ", so a line of the checkout
        # "Alpha: Work" was read as the repo "Alpha", whose health was not read, and the stale line was kept.
        line = "Alpha: Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed"
        self.assertTrue(common_wake.fresh_gone(line, {"Alpha: Work": []}),
                        f"the line {line!r} was kept, though health of 'Alpha: Work' holds no blocked card")


class OwedLines(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        self.recs = []
        for name, url in (("alpha", "https://github.com/example/alpha"), ("beta", "git@github.com:example/beta.git")):
            subprocess.run(["git", "init", "-q", f"{self.t}/{name}"], check=True)
            subprocess.run(["git", "-C", f"{self.t}/{name}", "remote", "add", "origin", url], check=True)
            self.recs.append((name, f"{self.t}/{name}"))
        saved = common.HOSTF
        self.addCleanup(setattr, common, "HOSTF", saved)
        common.HOSTF = self.t + "/no-host.json"  # no ssh host: a record is read on this machine alone

    def test_owed_lines(self):
        # The port of owed.sh owed_lines (issue 2685). Bugs caught: an issue of another project of the group, or of a
        # repository another record holds, woke this project; one line's issue named twice gave two wakes; a done item
        # or a line with no owed check gave one; a state file missing, empty or no file stopped the watcher.
        st = self.t + "/state.md"
        lines = ["- OWED: check #7 and beta #5, and #7 again", "- OWED compare example/beta#10 with example/alpha#11",
                 "- OWED check https://github.com/example/alpha/issues/12 and zed #13", "- DONE OWED check #14",
                 "  OWED check #15 (under the done item)", "- OWED checklist #16"]
        with open(st, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        got = common_wake.owed_lines(st, "alpha", self.recs)
        self.assertEqual([(n, x) for n, x, _ in got], [(7, lines[0]), (11, lines[1]), (12, lines[2]), (13, lines[2])],
                         f"owed lines of alpha in {lines}")
        self.assertEqual(len({s for _, _, s in got}), 3, "one cksum a line")
        self.assertEqual([n for n, _, _ in common_wake.owed_lines(st, "beta", self.recs)], [7, 5, 10, 13], "owed lines of beta")
        with open(self.t + "/empty.md", "w", encoding="utf-8"):
            pass
        for p in (self.t + "/missing.md", self.t + "/empty.md", self.t):
            with self.subTest(state=p):
                self.assertEqual(common_wake.owed_lines(p, "alpha", self.recs), [])


class StatusTail(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        saved = common.FD
        self.addCleanup(setattr, common, "FD", saved)
        common.FD = self.t
        with open(self.t + "/conveyor-polls.log", "w", encoding="utf-8") as f:
            f.write("2026-12-06T14:37:09Z 2026-12-06T14:37:11Z 2s alpha ok\n")

    def status(self, summaries=()):
        """The watcher and waiter lines of `foreman status` (watch_conveyor.status, the real caller of status_tail),
        with one record whose own lines (status_one, not under test here) print nothing."""
        saved = (R.RECS, signal.getsignal(signal.SIGTERM))
        self.addCleanup(signal.signal, signal.SIGTERM, saved[1])
        self.addCleanup(setattr, R, "RECS", saved[0])
        R.RECS = [("alpha", self.t)]
        out = io.StringIO()
        with mock.patch.object(watch_conveyor, "status_one"), contextlib.redirect_stdout(out):
            self.assertEqual(watch_conveyor.status(""), 0, f"status of {self.t}")
        delivery, *lines = out.getvalue().splitlines()
        self.assertEqual(json.loads(delivery.removeprefix("delivery: ")), {
            "monitoring": "off", "delivery": "none", "pendingCount": len(summaries), "pendingSummary": list(summaries)})
        return lines

    def test_status_keeps_saved_wake_visible_without_a_claim(self):
        Path(self.t, "pending").mkdir()
        Path(self.t, "pending/a.wake").write_text("blocked\nprivate details\n")
        self.status(["blocked"])

    def log(self, *lines):
        with open(self.t + "/waiter.log", "w", encoding="utf-8") as f:
            f.write("".join(x + "\n" for x in lines))

    def test_padded_ps_start_does_not_end_live_waiter(self):
        pid = str(os.getpid())
        birth = "Sat Dec 12 08:31:29 2026"
        Path(self.t, "waiter.pid").write_text(f"{pid} abc\n{birth}\n")
        start = f"2026-12-12T13:31:29Z {pid} started from /v/a"
        self.log(start)
        claim = common_wake.common_claim
        lock = claim._lockfile(self.t + "/waiter.lock", 0)
        self.assertIsNotNone(lock)
        self.addCleanup(os.close, lock)
        ps = ["bash /conveyor/foreman/waiter.sh", birth + "  "]
        with mock.patch.object(common, "_out", side_effect=ps * 2):
            self.assertEqual(self.status()[-1], "waiter: listening")
            self.assertTrue(claim.waiter_matches(pid, signaling=True))
        self.assertEqual(Path(self.t, "waiter.log").read_text(), start + "\n")

    def test_live_waiter_during_takeover(self):
        # A failed ps used to log a live waiter's death. Let the next stop publish its pid during that same probe.
        folder = Path(self.t)
        pid = folder / "waiter.pid"
        ps = folder / "ps"
        ps.write_text('#!/bin/sh\n'
                      '[ -z "$replacement" ] || echo "$replacement" > "$CONVEYOR_FOREMAN_DIR/waiter.pid"\n'
                      'exit 1\n')
        ps.chmod(0o700)
        start = f"2026-12-06T14:37:00Z {os.getpid()} started from /v/a"
        self.log(start)

        def shell_state():
            return subprocess.check_output(["bash", "-c", '. "$1" && waiter_state', "bash",
                                            CODE + "/foreman/lib.sh"], text=True).strip()

        env = {"PATH": self.t + os.pathsep + os.environ["PATH"], "CONVEYOR_FOREMAN_DIR": self.t,
               "CONVEYOR_MAIN": self.t, "HOME": self.t}
        def python_state():
            return self.status()[-1].removeprefix("waiter: ")

        for reader in (shell_state, python_state):
            for replacement, expected in (("", "down: cannot verify the waiter"),
                                          (str(os.getppid()), "starting again")):
                env["replacement"] = replacement
                with self.subTest(reader=reader.__name__, replacement=replacement), mock.patch.dict(os.environ, env):
                    pid.write_text(f"{os.getpid()}\n")
                    self.assertEqual(reader(), expected)
                    self.assertEqual(pid.read_text().strip(), replacement or str(os.getpid()))
                    self.assertEqual((folder / "waiter.log").read_text(), start + "\n")

    def test_down_since_from_the_move_to_a_new_install(self):
        # Bug caught: waiter.sh stops the watchers, logs "moves to the install <v>" and clears its EXIT trap before it
        # runs the new copy; a copy that ends before its own trap is set writes no end line, so the first end line is
        # the one the status read writes, dated now. The move line cleared the outage start, so both views showed the
        # time of that read in place of the move's. The Python view (`foreman status`) and the bash one (lib.sh
        # down_since, read by `hooks/units-fetch.sh foreman` for Pulse) must both date it from the move.
        # The move line is written out as waiter.sh writes it, so the case reads the real text, not the view's own word.
        self.log("2026-12-06T14:37:00Z 41 started from /v/a", "2026-12-06T14:37:11Z 41 moves to the install b",
                 "2026-12-06T14:37:41Z 42 " + REVIVE_TRY + "/v/b (try 1 of 10)")
        self.assertEqual(self.status()[0], "watcher: down since 2026-12-06T14:37:11Z; last poll ended "
                         "2026-12-06T14:37:11Z, took 2 s (alpha ok)", f"status of {self.t}")
        # Bugs caught (self-heals list): a new copy that ends before it starts its watchers (mktemp fails, waiter.sh)
        # started none, but a line written on its way (the --check hook's note, or "started from" when it came first)
        # cleared the outage, so both views dated it from that copy's end (14:37:13) in place of the move. And an
        # install between two moves (b) that ran its watchers ends the outage of the first move (14:30:05): the start
        # is the last move, not the first.
        # A retry line last, as `waiter.sh --revive` writes when it starts the watchers again: the time shown stays the
        # move's.
        self.log("2026-12-06T14:30:00Z 40 started from /v/a", "2026-12-06T14:30:05Z 40 moves to the install b",
                 "2026-12-06T14:30:06Z 41 started from /v/b", "2026-12-06T14:37:11Z 41 moves to the install c",
                 "2026-12-06T14:37:12Z 43 a hook of the session found no waiter running: it starts one",
                 "2026-12-06T14:37:13Z 44 ended: no temporary file could be made",
                 "2026-12-06T14:37:41Z 45 " + REVIVE_TRY + "/v/c (try 1 of 10)")
        self.assertEqual(self.status()[0], "watcher: down since 2026-12-06T14:37:11Z; last poll ended "
                         "2026-12-06T14:37:11Z, took 2 s (alpha ok)", f"status of {self.t}")
        # One CLI run, of the log above: lib.sh down_since is bash, and its one reader is units-fetch.sh's foreman line.
        os.makedirs(self.t + "/p/.conveyor")
        for name, text in (("p/.conveyor/project.json", "{}\n"), ("session", "s1 0\n")):
            with open(f"{self.t}/{name}", "w", encoding="utf-8") as f:
                f.write(text)
        run = subprocess.run(["bash", os.path.join(ROOT, "hooks/units-fetch.sh"), "foreman"], cwd=self.t + "/p",
                             env={**os.environ, "CONVEYOR_FOREMAN_DIR": self.t, "HOME": self.t},
                             capture_output=True, text=True, timeout=60, check=False)
        rows = [x.split("\t") for x in run.stdout.splitlines() if x.startswith("foreman\t")]
        self.assertEqual([r[-1] for r in rows], ["2026-12-06T14:37:11Z"], f"units-fetch.sh foreman: {run.stdout}{run.stderr}")
        # Bug caught (self-heals list, D2): Pulse (hooks/units.tsx) shows that row through foremanOf (hooks/sources.ts),
        # which could drop its last field and say only why no waiter runs. One node run of the real function: Node
        # strips the module's types, and a resolve hook gives its extensionless imports their .ts.
        shown = subprocess.run(["node", "--max-old-space-size=4096", "--no-warnings", "--input-type=module", "-e", FOREMAN_OF,
                                os.path.join(ROOT, "hooks/sources.ts"), json.dumps(rows[0][1:]), rows[0][1]],
                               capture_output=True, text=True, timeout=60, check=False)
        self.assertIn("watcher: down since 2026-12-06T14:37:11Z (", shown.stdout, f"foremanOf of {rows[0][1:]}: {shown.stderr}")
        # A new copy that did start its watchers (its "started from" line, written once they run) ends that outage:
        # the move no longer dates one.
        self.log("2026-12-06T14:37:11Z 41 moves to the install b", "2026-12-06T14:37:12Z 43 started from /v/b",
                 "2026-12-06T15:00:00Z 43 ended: the session ended")
        self.assertEqual(self.status()[0], "watcher: down since 2026-12-06T15:00:00Z; last poll ended "
                         "2026-12-06T14:37:11Z, took 2 s (alpha ok)", f"status of {self.t}")
        # Bug caught (self-heals hf6c88aa91162): a pre-fix waiter wrote "started from" before mktemp, so when mktemp
        # failed on a move its "started from" cleared the move time and both views reported the failure time instead.
        self.log("2026-12-06T14:37:11Z 41 moves to the install b", "2026-12-06T14:37:12Z 41 started from /v/b",
                 "2026-12-06T14:37:13Z 41 ended: no temporary file could be made")
        self.assertEqual(self.status()[0], "watcher: down since 2026-12-06T14:37:11Z; last poll ended "
                         "2026-12-06T14:37:11Z, took 2 s (alpha ok)", f"pre-fix mktemp failure status of {self.t}")
        run = subprocess.run(["bash", os.path.join(ROOT, "hooks/units-fetch.sh"), "foreman"], cwd=self.t + "/p",
                             env={**os.environ, "CONVEYOR_FOREMAN_DIR": self.t, "HOME": self.t},
                             capture_output=True, text=True, timeout=60, check=False)
        rows = [x.split("\t") for x in run.stdout.splitlines() if x.startswith("foreman\t")]
        self.assertEqual([r[-1] for r in rows], ["2026-12-06T14:37:11Z"], f"pre-fix mktemp units-fetch.sh: {run.stdout}{run.stderr}")

    def test_down_since_while_no_poller_runs(self):
        # Bug caught (issue 3015): with no waiter, and so no poller, running, the status gave the last poll alone and no
        # way to tell how long the watcher had been down. Its watcher line now says since when: the waiter's end time.
        # The retry line after it, with no end line last, makes the read write an end line dated now: the time shown
        # must stay the first end of the outage, not move to that read.
        self.log("2026-12-06T14:37:00Z 41 started", "2026-12-06T14:37:11Z 41 ended: its hook was ended",
                 "2026-12-06T14:37:41Z 42 " + REVIVE_TRY + "/v/abc (try 1 of 10)")
        self.assertEqual(self.status(),
                         ["watcher: down since 2026-12-06T14:37:11Z; last poll ended 2026-12-06T14:37:11Z, took 2 s (alpha ok)",
                          "waiter: starting again"], f"status of {self.t}")

    def test_down_since_while_a_held_waiter_leaves_the_poller_out(self):
        # Bug caught: a waiter that listens with watch-conveyor.sh left out (watchers.down names it) runs no poller, yet
        # the status said nothing of since when; it is down since watchers.down was written. Another watcher left out
        # does not stop the polls. The listening waiter is a sleep whose args name waiter.sh, as waiter_state reads them.
        w = subprocess.Popen([self.t + "/conveyor/foreman/waiter.sh", "60"], executable="sleep")
        self.addCleanup(w.wait)
        self.addCleanup(w.kill)
        with open(self.t + "/waiter.pid", "w", encoding="utf-8") as f:
            f.write(f"{w.pid} abc\n")
        with open(self.t + "/watchers.down", "w", encoding="utf-8") as f:
            f.write("watch-conveyor.sh\n")
        os.utime(self.t + "/watchers.down", (1796567831, 1796567831))
        self.assertEqual(self.status(), [("watcher: down since 2026-12-06T14:37:11Z; last poll ended 2026-12-06T14:37:11Z, "
                                          "took 2 s (alpha ok)"), "waiter: listening"], f"status of {self.t}")
        with open(self.t + "/watchers.down", "w", encoding="utf-8") as f:
            f.write("watch-limit.sh\n")
        self.assertEqual(self.status()[0], "watcher: last poll ended 2026-12-06T14:37:11Z, took 2 s (alpha ok)",
                         f"status of {self.t}")

    def test_common_reexports_wake_helpers(self):
        # Self-heals entry hbda6be722e35: common.py re-exports the wake helpers without a circular import.
        for name in ("recheck", "restuck", "retryable", "rrheld", "renewnotes", "setasidekeep", "status_tail"):
            self.assertIs(getattr(common, name), getattr(common_wake, name), name)
        with self.assertRaises(AttributeError):
            _ = common.no_such_wake_helper


if __name__ == "__main__":
    unittest.main()
