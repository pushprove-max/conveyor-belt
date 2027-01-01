# SPDX-License-Identifier: Apache-2.0
"""watch-conveyor.sh [--once | --status [<project>]] -- the Foreman's Conveyor watcher, run by waiter.sh. Once a minute
(every 10 minutes while the Board is idle: waitpoll()) it asks the Foreman's own record, or each record of its group
(common.mine), never another project's, for `conveyor.sh snapshot` (common.ask), or, when that read fails or is slow,
`conveyor.sh health` for the blocked, waiting and before entries (record(), watch_record.py), and, on any NEW problem,
puts one wake in pending and exits; with two records or more, a card newly blocked or waiting on the owner's yes wakes
at once, in a wake of its own, before another record or an idle record again is read (records()). The problems, each a
record's own:
  a card waiting on the owner's yes       an issue waiting on the owner's yes before its build (health's before) or its benefit (open.held)
  an issue the start rule held as new, not released (open.held, a you reason with new) that the Foreman did not
    file (filed.txt: common.filed_put()), with its number, title and author; once an issue
  a card blocked; one blocked by its review, while the standing kind review-retry is on, the watcher retries itself
    and wakes nothing for, unless that retry fails, the review marks a visible change as unapproved,
    its reason holds a word of auto.reserved or an item of the
    owner's profile, `auto reserved` fails on the record's host (no retry runs then), or its card came after an
    earlier review-retry of its issue, or of its part with no issue (each is given back once), each of which it leaves blocked (retryable(),
    common_wake.py, reviewretry()); a card still blocked 30 minutes after a poll first listed it, and once an hour after,
    while no open owner question names its issue (stillblocked()); of a snapshot made before the last change to the
    card records, only a card health still lists blocked, or, when health does not read, one the snapshot's
    recordsNow still holds blocked (recheck()). A new block refreshes the blocked and waiting lists together,
    so only lines from the old lists end in "(as of <the snapshot's time>)"
  a card stuck (health's stuck: no new step and no output, its process gone, a wait on a card that is gone, or a
    test case that hangs, by name; a session says whether any live output
    was recorded and whether its process is gone, uses no CPU, runs no session now or has a program under it that used CPU, and when; one whose own process is alive, health's alive, names its pid and, when alive.shut is true, `conveyor.sh shut <card>` as the step that ends it, after which retry takes it, else that shut leaves it to finish its step); one whose step the engine ended
    for no progress and runs once more (did) is a new problem, and says so ("ended and retried"); a second stall
    blocks the card, and its blocked alert says so; one whose process is stopped by a stop signal (health's
    stopped) names the stopped process, since when health first read it so, and the command that resumes it, in
    place of stuck, and a stopped engine (health's engineStopped), idle or not, is one item that does so for the
    engine and names the cards it holds, and the command for each of their own processes stopped too; each only once
    two polls in a row, at least a poll apart, list it, and `conveyor.sh health`, read now, too at the same step when it reads,
    with health's reason; when it does not read, only one no new live output can clear (recheck(); for a record read before the last, and then the last, again, and woken at once: restuck())
  a card that has waited on other cards, the one it waits on now alive, for more than the pack's tunables.waitLimitMin minutes in all (health's
    longWait): "<card> has waited N minutes on <cards>", the kind waiting, its key longwait:<card>, once a card (kept while open on the belt; rechecked in a group by restuck())
  a card that has waited for main to change, or on another card, for the pack's foreman.waitWake minutes (default 10), a card waited on only once it has had no new action for those minutes, is blocked or is off the belt: it names the card, what it waits on and that card's step and last action (for main, each main-red fix card
    open or blocked); once per wait, and "still waiting" after each further waitWake minutes of it
  the record unreachable: no snapshot on three polls in a row and for 2 minutes, and none from one more read with a
    longer wait (a live engine under a high machine load reads slowly)
  an awaited issue landed: $FD/await-<repo>.txt lists issue numbers, one per line, of the record <repo>, so a
    group's Foreman claimed in another checkout awaits the same issues of the same projects; one whose card has
    pushed wakes once, naming the commit when known, but while another awaited issue of the record is on the belt and not
    blocked, its wake is held, and the landings of the batch wake in one (holdlandings(); a restart of the waiter, or
    any other wake made from a snapshot, sends them). The Foreman only appends to it: what was dropped is counted in await-done-<repo>.txt
    ("<issue> <its lines in await-<repo>.txt then>"), so a line appended later awaits it again. A negative number cancels
    the wait. The watcher appends it after a wake for an issue closed without landing.
  each issue an owed-check line of state.md names (common_wake.owed_lines) landed: "a check is owed for #<n>: <the line>", once a line
  a whole-suite run (a release's or the full test's, snapshot suites) that ended: its result, commit, reasons and
    failed cases (a full test run whose process is gone, with no result: an error, with that reason)
  the fix cards of a red release run (its record's fixes): each has landed, once, with release-prep started again
    or why it did not start; one closed with no landed card, once, naming it, as the release then waits on the Foreman;
    neither once the owner stopped the run's wait (its waitStopped)
  a push that failed its check (health's pushError.kind check), at once and again for each commit it fails on: the
    loop does not push again until main moves. Only while the owner must act (pushError.fix.needsYou: no loop runs, or its fix card, redfix.sh pushred(), is blocked, closed or gone, or landed with no automatic push): that card is named; or while that card is in flight (a step of the belt), once a card: it is named with its step, and the wake asks for nothing. One with the check and error of the first block since the last push that went through names that block as a repeat; the push that went through after one woke wakes once; a new block on the same commit wakes on its own (pushblock.py pushsame())
  a push that has run for the pack's tunables.pushSlowMin minutes, in any stage (health's pushSlow), and again each time it
    has run that long again; landed work that has waited tunables.pushWaitMin minutes for a push while two pushes or more
    failed or were stopped (health's pushLate), and again each time that many minutes pass: not while automatic pushes
    are off, a release run holds pushes, or the rule Push after a combined test run holds the push (its run is not due,
    or a check of its last run failed). A poll wakes for one of these at most; the next poll wakes for the next
  a card's test step that refused a full run of its tests (health's refused: the engine's tests()), once a test line
  the machine hold (health's machineHold: the engine's mainred.sh machinehold()), once a hold, naming the controls and the cases that fail
  a merge of the landing pull request that GitHub refused (health's landingPr.merge), once a refusal, with GitHub's reason
  every other entry of the Board's Needs you: .claude/scripts/dashboard_needs.json is the one list of its kinds,
    which the Board reads too, each with the snapshot field it is read from (the whole test failing on main, an engine
    update not taken, test issues held, a pipeline change held for the owner, a dependency that cannot be read,
    a queued kind no lane takes (queue.unserved: "no lane takes test cards: 2 queued (Rules, Lanes)", once a kind),
    and any kind added to the list later, under its kind). A held pipeline change's line names it, its parent and
    its finding: "pipeline change held: #615 (follow-up of #597): <finding>"
  no loop running, a push failing for over 10 minutes or listed under the Board's blocked cards (needsYou.blocked:
  it failed twice), a control record the loop cannot read, the loop's picks paused after cards blocked in a row (health blockPause: once a reason), a dependency cycle among open issues, Conveyor idle
  (nothing on the belt and nothing to pick, in a snapshot made after the last change to the card records and to the control record: idle.py;
  or paused with released cards that wait on the pause alone, a key of its own with their count) on two
  polls in a row (with two records or more, its snapshot asked for again just before its own wake: reidle()), and,
  each on three polls in a row, gh signed out (local check failed, with health's ghWhy) and GitHub check failed
  (the live check failed or timed out after the local check passed)
Every wake names every item. Its first line lists every issue number by kind, per project:
  Conveyor: shop: needs the owner's yes: #12 #15; blocked: #7 | site: needs the owner's yes: #19
then one line per item, each cut alone if it must be; the wake as a whole is never cut.
A problem reported is not reported again until it clears and comes back: conveyor-reported.txt holds the keys,
"<repo>/<key>", of the reported problems still there, so a restart repeats nothing. While a record gives no
snapshot, its reported problems stay reported. A watcher whose waiter's session's process has ended
(CONVEYOR_FOREMAN_SESSION_PID, waiter.sh) puts no wake and marks nothing reported: it ends, and the next waiter's
watcher finds the same problems new.
A card blocked for two polls or more that no session has got yet (unreported(), below) is named again, on `foreman
status` and in the next wake: "not yet reported: blocked #N (card <id>)" (a card with no issue: its name and id, who).
A card that only moves on the belt (build to review, review to tests) wakes nothing. The second and fourth NO-GO
reviews with findings that hold the work wake once each (snapshot belt.reviewRounds, including retries).
Each poll writes one line to conveyor-polls.log in the Foreman's folder: its start, end, time taken, each record's
outcome and read, and whether it woke (main()).
--status prints the records' state for the Foreman to read, and reports nothing as seen (status()).
For tests: CONVEYOR_FOREMAN_ASK (common.ask), CONVEYOR_FOREMAN_NOW (the clock, epoch seconds), --once (one poll: exit 0
with a wake put, 1 with nothing new).
The jq programs that make each line's text are watch_jq.py's; the wait between two polls is pollwait.sh's (bash, as the
Board's service shares it), run with this watcher's POLL."""
import glob
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager

from ..snapshot.acts import Bad, lines, values
from ..snapshot.facts import old_after, readtext, snapold
from ..snapshot.jqv import fromdate_or
from . import common, common_wake, idle, live, relheld, watch_jq
from . import watch_record as R
from .watch_record import f, key2, rm, write

PLOG_MAX = 1000  # past this many lines the poll log keeps the newest half
FIRST = ["needs the owner's yes", "blocked", "stuck", "unreachable", "landed"]  # the kinds a wake's first line names first
BARE = re.compile(r" \(as of [0-9]{2}:[0-9]{2}Z\)$")
TAIL = re.compile(r"^( \(as of [0-9]{2}:[0-9]{2}Z\))?(; (the review-retry of (#[0-9]+|card [A-Za-z0-9._-]+) failed|"
                  r"(#[0-9]+|card [A-Za-z0-9._-]+) was retried \(review-retry\), but the act was not logged|review-retry left it for the owner): .*)?$")
SINCE = re.compile(r" is blocked since (?P<t>[0-9T:-]+Z):")
LATE = ("slow push", "landed work waits")  # SLOW_WAKE (stop.py) matches these in a wake
# Status lines with no "needs you". A late push is the Foreman's to handle, not the owner's.
QUIET = ("suite ended", "release started again", "kind no lane takes", "push fix in flight", "push timed out", *LATE)


def wake(rows):
    """The wake for the new problems (<repo> TAB <key> TAB <kind> TAB <issues> TAB <text> rows): the first line names
    every issue by kind, per project, then one line per item."""
    items = [x.split("\t") for x in rows if x != ""]
    parts = []
    for r in sorted({x[0] for x in items}):
        mine = [x for x in items if x[0] == r]
        segs = []
        for k in FIRST + sorted({common_wake.fld(x, 2) for x in mine} - set(FIRST)):
            ks = [x for x in mine if common_wake.fld(x, 2) == k]
            if ks:
                n = " ".join(common_wake.fld(x, 3) for x in ks if common_wake.fld(x, 3) != "")
                segs.append(k if n == "" else f"{k}: {n}")
        parts.append(f"{r}: " + "; ".join(segs))
    return "".join(x + "\n" for x in ["Conveyor: " + " | ".join(parts)] + [f"{x[0]}: {common_wake.fld(x, 4)}" for x in items])


def _cat(pattern):
    """`cat <pattern>`: the files' texts one after another, less the last newlines."""
    return "".join(readtext(p) or "" for p in sorted(glob.glob(pattern))).rstrip("\n")


def unreported(now, rows):
    """Of the problem rows (<repo> TAB <key> TAB <kind> TAB <issues> TAB <text>), each card blocked since two polls or
    more before now that no session has got: no wake was put for it (its key is not in conveyor-reported.txt: no
    watcher ran), or its wake is still in pending (no live session took it), or was relayed at the stop sent-stop names,
    which stop.sh refused (refused-stops): the waiter relays that wake again (waiter.sh). One line each, "<repo>: not
    yet reported: blocked <the card: #N, or a card's name with no issue, who> (card <id>)": by the id, the Foreman's
    stop hook (stop.sh) tells this card from an earlier one of its issue with the build host not reached. A wake line
    and a problem line are matched without the "(as of HH:MMZ)" either may end with (PROBLEMS: a snapshot behind the
    card records), as the wake and the snapshot read now can differ in it alone: the status builds its blocked lines
    from the card records now (NOWBLOCKED), with no such suffix. A wake line matches with the note reviewretry() adds
    after it ("; the review-retry of #N failed: <error>", that the act was not logged, or rrheld()'s), which the status
    line has not."""
    pend = _cat(common.PENDING + "/*.wake")
    k = (readtext(common.FD + "/sent-stop") or "").split("\n")[0].strip(" \t")
    if k and k in common_wake.lines_of(common.FD + "/refused-stops"):
        pend += "\n" + _cat(common.PENDING + "/*.wake.sent-*")
    seen, pend = common_wake.lines_of(R.SEEN), pend.split("\n")
    out = []
    for x in rows:
        r = x.split("\t")
        m = SINCE.search(common_wake.fld(r, 4)) if x != "" and common_wake.fld(r, 2) == "blocked" else None
        t = fromdate_or(m["t"]) if m else None
        if t is None:
            continue
        w = BARE.sub("", f"{r[0]}: {r[4]}", count=1)
        if now - t < 2 * R.POLL or (f"{r[0]}/{r[1]}" in seen and not any(p.startswith(w) and TAIL.search(p[len(w):]) for p in pend)):
            continue
        who = re.sub(r" is blocked since .*$", "", r[4], count=1)
        cid = r[1].removeprefix("blocked:")
        plain = re.search(r" \(card [A-Za-z0-9._-]+\)$", who) or who == cid or cid == "null" or not re.search(r"^[A-Za-z0-9._-]+$", cid)
        out.append(f"{r[0]}: not yet reported: blocked {who}{'' if plain else f' (card {cid})'}")
    return out


def heldtext(rows):
    """rows, each landing with no commit named given the text conveyor-held.txt keeps for it."""
    if not os.path.exists(R.HELDF):
        return rows
    t = {key2(x): f(x, 4) for x in (readtext(R.HELDF) or "").split("\n")[1:]}
    out = []
    for x in rows:
        r = x.split("\t")
        if (common_wake.fld(r, 1).startswith("landed:") and common_wake.fld(r, 2) in ("held landing", "landed")
                and " landed as " not in common_wake.fld(r, 4) and key2(x) in t):
            r += [""] * (5 - len(r))
            r[4] = t[key2(x)]
            x = "\t".join(r)
        out.append(x)
    return out


def heldrows(pid, rows):
    """The file's content for the held landings kept, nothing when there are none."""
    rows = [x for x in rows if x != ""]
    return [pid] + rows if rows else []


def _landed(x):
    r = x.split("\t")
    if common_wake.fld(r, 2) == "held landing":
        r[2] = "landed"
    return "\t".join(r)


def await_of(repo):
    return json.dumps(waits(repo, readtext(f"{common.FD}/await-{repo}.txt") or ""), separators=(",", ":"))


def waits(repo, text):
    """[issue, its lines in await-<repo>.txt] for each awaited issue of the record past what was dropped: the
    count is in its landed key, so an issue awaited again after its wake is a new key. A line "-<issue>" ends the wait
    for that issue's lines above it (no wake for them); a line of the issue below it awaits it again."""
    done = {}
    for x in lines(readtext(f"{common.FD}/await-done-{repo}.txt") or ""):
        w = x.split()
        done[w[0] if w else ""] = w[1] if len(w) > 1 else ""
    n, off = {}, {}
    for x in lines(text):
        if re.fullmatch(r"[1-9][0-9]*", x):
            n[x] = n.get(x, 0) + 1
        elif re.fullmatch(r"-[1-9][0-9]*", x) and x[1:] in n:
            off[x[1:]] = n[x[1:]]
    return sorted([int(i), c] for i, c in n.items() if c > R.anum(done.get(i, "")) and c > off.get(i, 0))


def end_closed(repo, closed):
    """Under claim.lock with terminal edits, end only the waits still at the count reported by this poll."""
    try:
        with open(f"{common.FD}/await-{repo}.txt", "a+", encoding="utf-8", errors="surrogateescape") as fh:
            fh.seek(0)
            text = fh.read()
            drops = [f"-{i}\n" for i, count in waits(repo, text) if (i, count) in closed]
            if drops and not text.endswith("\n"):
                fh.write("\n")
            fh.writelines(drops)
    except OSError as exc:
        print(f"watch-conveyor: cannot end waits for {repo}: {exc}", file=sys.stderr)
        return 1
    return 0


def donesave(repo):
    """await-done-<repo>.txt with each awaited issue whose landed key is reported: an awaited issue is dropped only once
    its wake is in pending or was reported before; await-<repo>.txt is never rewritten."""
    df = f"{common.FD}/await-done-{repo}.txt"
    land, closed = {}, set()
    for x in lines(readtext(R.SEEN) or ""):
        if not x.startswith(repo + "/"):
            continue
        key = x[len(repo) + 1:].split(":")
        if len(key) == 3 and key[0] == "landed":
            land[key[1]] = key[2]
        elif len(key) == 3 and key[0] == "closed":
            closed.add((int(key[1]), int(key[2])))
    if closed and common.locked(end_closed, repo, closed):
        return False
    d = {}
    for x in lines(readtext(df) or ""):
        w = x.split()
        d[w[0] if w else ""] = w[1] if len(w) > 1 else ""
    for i, v in land.items():
        if R.anum(v) > R.anum(d.get(i, "")):
            d[i] = v
    return write(df, "".join(f"{i} {v}\n" for i, v in d.items()))


def alive(pid):
    try:
        os.kill(int(pid), 0)
    except (ValueError, OSError):
        return False
    return True


def ended():
    """The waiter's session's process has ended (CONVEYOR_FOREMAN_SESSION_PID set and gone)."""
    pid = os.environ.get("CONVEYOR_FOREMAN_SESSION_PID", "")
    return pid != "" and not alive(pid)


@contextmanager
def defer_stop():
    """The waiter can send TERM as soon as the wake appears. Finish saving its keys first."""
    mask = signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGTERM])
    try:
        yield
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, mask)


class Poll:
    """One poll of every record: run() is 0 when a wake was put in pending, 2 when one was due but the session's
    process has ended, else 1."""

    def __init__(self, now):
        self.now, self.p0 = now, int(time.time())
        self.cur, self.sent, self.failed, self.hnew, self.lates, self.snaps = [], [], [], [], [], {}

    def files(self, repo):
        return [f"{common.FD}/conveyor-{k}-{repo}.txt" for k in ("down", "ghreach", "ghout")]

    def downend(self):
        """Each record that failed this poll so far (failed: record() saved the poll's start as its last failed poll)
        has it timed now, at the poll's end and before a wake put during the poll: a failed poll with the longer read,
        of that record or of any other read after it, takes over 3 minutes, so a gap timed from an earlier point made
        the next poll start a new outage, woken again; and a waiter that relays a wake put during the poll stops the
        watcher there. The same holds for each record whose failed GitHub check or signed out run this poll counted
        ($ghreach, $ghout: record() saved the poll's start there too), or the run began again at every poll and never
        woke (#1675)."""
        for p in self.failed:
            w = R.words(p, 3)
            if w is not None:
                R.write(p, f"{w[0]} {self.now + int(time.time()) - self.p0} {w[2]}\n")

    def stopped(self, *_):
        """A waiter that stops the watcher mid-poll (a stop that relays a wake or takes over a held waiter: TERM to its
        process group) ends the poll before its downend: each record whose outage file is still there, with a last
        failed poll at most three polls before this poll's start, is timed then, as the poll ends there. That is each
        record failed so far, and each one in an outage whose read is under way or not made yet: its outage is not
        over, and its last failed poll's time, kept from an earlier poll, can be over 3 minutes old by now, after slow
        reads of the records before it, so the next watcher's poll would start a new one. A file whose last failed poll
        ended over three polls before this poll's start holds an outage that is over (record()'s own test): one this
        poll's record() would start again as new, the stop having come before it saved the new one (during the first
        read, or before the last outage's unreachable key was dropped). It is left as it is, so the next failed read
        starts the new outage, whose unreachable wake comes once that outage has failed polls enough, and its old
        reported key is not kept: timed now, the old outage would go on and keep its key, and the new one never woke.
        Each failed GitHub check or signed out run file ($ghreach, $ghout) is timed the same way, by the same rule."""
        kill_live()
        for repo, _ in R.RECS:
            for p in self.files(repo):
                w = R.words(p, 3)
                if w is not None and R.DIGITS.fullmatch(w[1]) and self.now - int(w[1]) <= R.GAP * 3:
                    R.write(p, f"{w[0]} {self.now + int(time.time()) - self.p0} {w[2]}\n")
        sys.stdout.flush()
        os._exit(143)

    def putnow(self, rows, late=False):
        """The rows wake now, in a wake of their own, marked reported (in $SEEN and sent); 2 when the session's process
        has ended, 1 when the wake was not put. Unreported set-aside notes and landings held of the records read so far
        go in it too, as they go with any wake: a live waiter can relay this wake and stop the watcher before the poll
        ends, and their key would then stay unreported with no new problem left to send them with. For the same stop,
        each record failed so far is timed now (downend()). late (a wake put once the last record was read: records()'
        wake of the last record, restuck()'s and reidle()'s, each of which takes the place of run()'s own wake when no
        other row is new): the lines of reminders() go in it too, kept in lates, so a later wake of the poll leaves
        them out, unless the wake holds idle rows alone (idle_fresh.py takes an idle line out of a wake whose project
        is busy again, and a reminder left with an idle-only wake would wake under a heading with no project)."""
        if ended():
            return 2
        self.downend()
        s = common_wake.lines_of(R.SEEN)
        have = {key2(x) for x in rows}
        notes = [x for x in self.cur if f(x, 2) == "set aside" and f(x, 1) != "" and f"{f(x, 0)}/{f(x, 1)}" not in s and f(x, 4) != "" and key2(x) not in have]
        held = [_landed(x) for x in self.cur if f(x, 2) == "held landing" and f(x, 1) != "" and f"{f(x, 0)}/{f(x, 1)}" not in s and f(x, 4) != ""]
        rows = [x for x in rows + notes + heldtext(held) if x != ""]
        lt = self.reminders(rows) if late and any(not idle.iskey(f(x, 1)) for x in rows) else []
        with defer_stop():
            if not common.pending_put(wake(rows) + "".join(x + "\n" for x in lt)):
                return 1
            self.lates += lt
            try:
                with open(R.SEEN, "a", encoding="utf-8", errors="surrogateescape") as fh:
                    fh.write("".join(f"{f(x, 0)}/{f(x, 1)}\n" for x in rows))
            except OSError:
                return 1
        self.sent += rows
        return 0

    def reminders(self, rows):
        """The lines of unreported() (each blocked card an earlier wake holds that no session has got) a wake of rows
        names: the rows are this wake's own, and those woken earlier in this poll (sent) are just put, so both are left
        out, as is each line an earlier wake of this poll named (lates)."""
        k = {key2(x) for x in rows + self.sent}
        return [x for x in unreported(self.now, [x for x in self.cur if key2(x) not in k]) if x not in self.lates]

    def reidle(self):
        """For each record, in host-file order, with an idle row in cur not reported yet, the record's snapshot is asked
        for again. Still idle (idle.py), the row wakes at once, in a wake of its own (putnow()): no read of another
        record comes between that read and the wake. The reads of the records after a record can take minutes, and so
        can the reads made here, in which a `control release` or a `shut --done` can make an issue ready to pick: a wake
        sent at the poll's end, after the other records were read again, was stale. Not idle when read again, or not
        read, the row leaves cur; so does a row whose text the snapshot read again does not give (idle.idleline()): a
        pause, a resume or a new count of released cards that wait on the pause since, or a new set of released-but-held
        parts (relheld.names_snap(), using its fresh snapshot when one was built). Read and not idle, its idle marker
        (conveyor-idle-<repo>.txt, R.idlefile()) goes too, so a wake needs two idle polls in a row again (bug: the next
        poll that read it idle woke at once); else the marker stays. Returns as putnow()."""
        for repo, main in R.RECS:
            s = common_wake.lines_of(R.SEEN)
            row = [x for x in self.cur if f(x, 0) == repo and self.idlerow(x, s)]
            if not row:
                continue
            rc, snap = R.ask(repo, main, "snapshot")
            rel, newer = relheld.names_snap(repo) if rc == 0 and idle.hasrow(snap) else ((), None)
            if newer is not None:
                snap = newer
            if rc == 0 and idle.idleline(snap, rel) == f(row[0], 4):
                r = self.putnow(row, late=True)
                if r:
                    return r
            else:
                self.cur = [x for x in self.cur if not (f(x, 0) == repo and idle.iskey(f(x, 1)))]
                if rc == 0 and idle.idleline(snap) is None:
                    rm(R.idlefile(repo))
        return 0

    @staticmethod
    def idlerow(x, seen):
        """Whether the row x is an idle row not reported yet (seen: the reported keys), one reidle() reads again."""
        return idle.iskey(f(x, 1)) and f(x, 4) != "" and f"{f(x, 0)}/{f(x, 1)}" not in seen

    def holdlandings(self):
        """The landings held (record(): "held landing" rows) wait for the last awaited issue in flight to land and wake
        in one. They go at once when another new wake of the Conveyor watcher, from any project, goes in the same poll
        (an early one of poll() too: it carries those of the records read before it, and those of the records read
        after it go in the poll's last wake), or when the waiter has restarted since they were first held. Only a fresh
        row from a landing's own project's snapshot goes: a project whose snapshot did not read makes no held row, so
        its stored landing stays held, even when a new block from its health, or a wake of another project, goes in
        that poll. conveyor-held.txt keeps, while any is held, the waiter's pid from then and each held row, so its
        commit is still named when the batch ends after the snapshot's day (the snapshot lists a day's landings); the
        rows themselves are made again every poll, as nothing reports them yet; one its snapshot and history no longer
        list (it landed over 7 days ago) is made again from the kept row (record(): kept). A poll with no row for a kept
        landing (its record did not read) keeps it, while its issue is still awaited at that count. This only reads
        the file: it sets cur (the held rows left out, or made plain "landed" rows) and hnew (what the file holds next). run() writes hnew once the wake is in pending, so
        a wake that is not put (the session's process has ended, pending not written) leaves the file as it was and
        the next poll sends the same landings."""
        old, stored = "", []
        if os.path.exists(R.HELDF):
            t = common._read(R.HELDF).split("\n")
            old, stored = t[0], t[1:]
            self.cur = heldtext(self.cur)
        keys = {key2(x) for x in self.cur}
        # A kept landing whose wait the Foreman ended ("-<issue>": await_of() no longer gives it) is dropped, not kept
        # as one of a record that did not read.
        aw = {repo: {f"landed:{i}:{c}" for i, c in json.loads(await_of(repo))} for repo in {f(x, 0) for x in stored if x}}
        left = [x for x in stored if key2(x) not in keys and f(x, 1) in aw.get(f(x, 0), set())]
        held = [x for x in self.cur if f(x, 2) == "held landing"]
        if not held:
            self.hnew = heldrows(old, left)
            return
        wp = readtext(common.FD + "/waiter.pid")
        who = ((wp or "").split("\n")[0].split() or [""])[0] if wp is not None else "-"
        who = who or "-"
        old = old or who
        # A problem woken earlier in this poll (sent, already marked reported) is new here too: the landings held of
        # the records read after it go now.
        s = common_wake.lines_of(R.SEEN) - {f"{f(x, 0)}/{f(x, 1)}" for x in self.sent}
        if old != who or any(f(x, 2) != "held landing" and f(x, 1) != "" and f"{f(x, 0)}/{f(x, 1)}" not in s and f(x, 4) != "" for x in self.cur):
            self.cur, self.hnew = [_landed(x) for x in self.cur], heldrows(old, left)
        else:
            self.cur, self.hnew = [x for x in self.cur if f(x, 2) != "held landing"], heldrows(old, held + left)

    def records(self):
        """Each record read in turn; with two records or more, a card of one newly blocked or waiting for the owner's
        yes wakes at once, in a wake of its own, marked reported: another record is still to be read (which can take
        minutes: a slow snapshot, health, then the longer read), or, after the last, run() asks health of an earlier
        record again (restuck()) or reads an idle record again (reidle()), whose asks can take as long; with neither,
        the last's block waits for run()'s wake. 0, or putnow()'s exit when it was not put."""
        for n, (repo, main) in enumerate(R.RECS, 1):
            rec = R.Record(repo, main, self.now, await_of(repo))
            one = rec.rows()
            self.snaps[repo] = rec.rec  # the snapshot its rows came from, for restuck()
            self.cur += one
            self.failed += [p for p in self.files(repo) if (R.words(p, 3) or ["", ""])[1] == str(self.now)]
            if len(R.RECS) < 2:
                continue
            s = common_wake.lines_of(R.SEEN)
            last = n == len(R.RECS)
            soon = [x for x in one if f(x, 1) != "" and f"{f(x, 0)}/{f(x, 1)}" not in s and f(x, 4) != ""
                    and f(x, 2) in ("blocked", "needs the owner's yes")]
            # After the last, only a read of recheckrows() delays run()'s wake: restuck()'s health read of an earlier
            # record, or an idle row reidle() reads again; with neither, the block goes in it with the poll's other new
            # rows, in one wake.
            if last and not any(self.idlerow(x, s) for x in self.cur) and not common_wake.rereads(
                    repo, self.cur, R.RECS, R.SEEN, self.snaps):
                soon = []
            r = self.putnow(soon, last) if soon else 0
            if r:
                return r
        return 0

    def recheckrows(self):
        """A stuck card of a record read before the last (and then of the last, once those reads took time), and each
        idle record, are checked again now, as their rows are minutes old (restuck(), reidle(): each stuck or idle row
        still so wakes at once, in a wake of its own, before the next record's read). The last record is checked too
        when reidle() reads a record again after it: those reads can take minutes. Returns as putnow()."""
        if len(R.RECS) < 2:
            return 0
        s = common_wake.lines_of(R.SEEN)
        self.cur, r = common_wake.restuck(R.RECS[-1][0], self.cur, R.RECS, R.SEEN, self.snaps, lambda x: self.putnow(x, late=True),
                                          waited=any(self.idlerow(x, s) for x in self.cur))
        return r or self.reidle()

    def recheck_remoteci(self):
        """Recheck freshness for any unreported remoteci:<sha> row against conveyor.sh health before emitting."""
        s = common_wake.lines_of(R.SEEN)
        pending = {}
        for x in self.cur:
            repo, key, text = f(x, 0), f(x, 1), f(x, 4)
            if key.startswith("remoteci:") and text != "" and f"{repo}/{key}" not in s:
                pending.setdefault(repo, set()).add(key.removeprefix("remoteci:"))
        if not pending:
            return
        drop = set()
        for repo, main in R.RECS:
            shas = pending.get(repo)
            if not shas:
                continue
            rc, h = R.ask(repo, main, "health", limit=10, err=f"{common.FD}/conveyor-watch-{repo}.err")
            v = R._last(h) if rc == 0 else None
            ci = v.get("remoteCi") if isinstance(v, dict) else None
            live_ok = isinstance(ci, dict) and ci.get("mode") == "on" and ci.get("state") == "red"
            live_sha = ci.get("sha") if live_ok else None
            for sha in shas:
                if not live_ok or live_sha != sha:
                    drop.add(f"{repo}/remoteci:{sha}")
        if drop:
            self.cur = [x for x in self.cur if f"{f(x, 0)}/{f(x, 1)}" not in drop]

    def run(self):
        r = self.records()
        if r:
            return r
        self.downend()
        r = self.recheckrows()
        if r:
            return r
        self.recheck_remoteci()
        self.holdlandings()
        s = common_wake.lines_of(R.SEEN)
        new = [x for x in self.cur if f(x, 1) != "" and f"{f(x, 0)}/{f(x, 1)}" not in s and f(x, 4) != ""]
        # Each late push row is due a Foreman turn of its own: it goes in a wake of its own, marked late, and lib.sh
        # pending_run relays one such wake a turn. The other rows go in one wake that waits for none of them. All are
        # put now, as a row may be due no more at the next poll.
        rest = [x for x in new if f(x, 2) not in LATE]
        wakes = ([(rest, False)] if rest else []) + [([x], True) for x in new if f(x, 2) in LATE]
        # A new wake also names each blocked card an earlier wake holds that no session has got (reminders()).
        if new and ended():
            return 2
        late = self.reminders(new) if new else []
        # Keep reported newheld: and remoteci: keys of projects temporarily removed from the group so rejoining does not re-wake them.
        repos = {r for r, _ in R.RECS}
        kept = [x for x in R.seen_list() if "/" in x and x.split("/", 1)[0] not in repos and x.split("/", 1)[1].startswith(("newheld:", "remoteci:"))]
        seen_out = list(dict.fromkeys([f"{f(x, 0)}/{f(x, 1)}" for x in self.cur if f(x, 1) != ""] + kept))
        with defer_stop():
            for rows, alone in wakes:
                if not common.pending_put(wake(rows) + "".join(x + "\n" for x in late), **({"late": True} if alone else {})):
                    return 1
                late = []  # the first wake alone names them
            if not write(R.SEEN, "".join(x + "\n" for x in seen_out)):
                return 1
        if not (write(R.HELDF, "".join(x + "\n" for x in self.hnew)) if self.hnew else (rm(R.HELDF) or True)):
            return 1
        if not all(donesave(repo) for repo, _ in R.RECS):
            return 1
        return 0 if new or self.sent else 1


def kill_live():
    """Ends the asks under way, with their process groups: a stop's TERM does not reach them."""
    for p in list(common.LIVE):
        try:
            os.killpg(p.pid, signal.SIGTERM)
        except OSError:
            pass


def _status_stop(errf):
    """The TERM of a status (a remote ask's time limit): its asks end and its error file goes, as os._exit runs no
    finally."""
    kill_live()
    rm(errf)
    sys.stdout.flush()
    os._exit(143)


def engstate(pid):
    """The state of that process now, as ps shows it on the host the snapshot comes from (over the host file's ssh
    target, as ask runs there), with no spaces; "" when no such process runs (ps exits 1 and says nothing); None when
    the state does not read (ssh or ps failed)."""
    t = common.host_ssh()
    if t:
        rc, out = common._limited(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", t, f"LC_ALL=C ps -o stat= -p {pid}"], common.ask_limit())
    else:
        r = subprocess.run(["ps", "-o", "stat=", "-p", pid], env=dict(os.environ, LC_ALL="C"), stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
        rc, out = r.returncode, r.stdout.decode("utf-8", "surrogateescape")
    out = re.sub(r"\s", "", out)
    if rc == 0 and out:
        return out
    return "" if rc == 1 and not out else None


def engine(repo, rec):
    """The engine the snapshot names stopped (health engineStopped), read again now as ps shows it on the machine the
    snapshot came from (#1107): a snapshot made before a SIGCONT, minutes old, still names it stopped. One that runs or
    has ended is no longer a stopped engine (watch_jq.py ENGSTOP). A state that does not read changes nothing.
    (its line, the snapshot)."""
    rc, out = common_wake.jq(watch_jq.ENGPID, rec, "-r")
    ep, _, es = out.split("\n")[0].partition("\t")
    st = engstate(ep) if rc == 0 and R.DIGITS.fullmatch(ep) else None
    if st is None or st.startswith("T"):
        return "", rec
    rc, r2 = common_wake.jq(watch_jq.ENGSTOP, rec, "-c")
    if rc != 0:
        return "", rec
    return f"{repo}: the engine (pid {ep}) {f'runs (state {st} now)' if st else 'has ended'}; the snapshot had it stopped since {es.strip(chr(9))}", r2


def why(errf, rc):
    """Why a snapshot did not read, never empty and one line: the last line the engine said (a snapshot made anew says
    so before its long work; of a program's stack trace, its error), else the ask's wait it ran past (a killed run
    says nothing), else its exit."""
    said = [x for x in (readtext(errf) or "").split("\n") if x.strip(" \t\n\v\f\r") != ""]
    w = R.squeeze(said[-1] + "\n")[:200].strip(" ") if said else ""
    if w:
        return w
    if rc in (124, 137):
        return f"it took over {os.environ.get('ASK_LIMIT') or 45} s and was stopped"
    return "the answer is not a snapshot" if rc == 0 else f"exit {rc}, with nothing said"


def age(rec, now):
    """How old a kept snapshot is, by its health record's time."""
    v = R._last(rec)
    h = v.get("health") if v else None
    t = fromdate_or(h.get("time")) if isinstance(h, dict) and isinstance(h.get("time"), str) else None
    if t is None:
        return "at an unknown time"
    return "under a minute ago" if now - t < 60 else f"{R.took(now - t)} ago"


def status_snap(repo, main, errf):
    """The record's snapshot for the status, its first line printed when it is the one kept, the seconds since it
    was read (kept: 0 for one read now; for the one kept, now less its file's time, None when that does not read), as its
    snapshotAge is its age when it was read, now: the clock just after the ask, so each age the status prints counts
    the ask's own time (up to its limit) and the earlier projects' reads, and stale: whether it fell back to the saved
    snapshot file; (None, None, now, False) when there is none."""
    R.truncate(errf)
    rc, rec = R.ask(repo, main, "snapshot", err=errf)
    now = R.now_of()
    if rc != 0 or not common_wake.has_object(rec):
        w = why(errf, rc)
        p = f"{common.FD}/conveyor-snapshot-{repo}.json"
        rec = common._read(p)
        if not common_wake.has_object(rec):
            print(f"{repo}: no snapshot ({w})")
            return None, None, now, False
        try:
            kept = max(0.0, now - os.path.getmtime(p))
        except OSError:
            kept = None
        print(f"{repo}: the last snapshot, made {age(rec, now)} (a new one failed: {w}):")
        return rec, kept, now, True
    R.keepsnap(repo, rec)
    # and its notes: one said once (a set-aside record that stays: qsay(), lib/views.sh) dropped here is said by no later read
    for x in lines(readtext(errf) or ""):
        if x.strip(" \t"):
            print(f"{repo}: {x}")
    return rec, 0, now, False


def status_relheld(repo):
    """One line "<repo> released but held: <part>, ..." of the parts the Stop hook refuses a reply for
    (relheld.lines(): a card id, or #<n> for a part filed as GitHub issue n; none with no such part)."""
    rel = [c or f"#{n}" for _, _, c, n in relheld.lines([repo])]
    if rel:
        print(f"{repo} released but held: {', '.join(rel)}")


def status_one(repo, main, errf):
    """One record's lines of the status (status() says what they are), each age from the clock of its snapshot's read."""
    rec, kept, now, stale = status_snap(repo, main, errf)
    sys.stdout.flush()
    if rec is None:
        status_relheld(repo)
        return

    # Each note its health read said, printed as said: a status the ask's limit stops mid-read (over ssh) has printed
    # it already, and no later read says it.
    def say(line):
        if common_wake.HEARD in line:
            print(f"{repo}: {line}", flush=True)
    rec = common_wake.recheck(repo, main, rec, say, nowblocked=True)
    eng, rec = engine(repo, rec)
    status_belt(repo, rec, now, kept)
    if eng:
        print(eng)
    status_needs(repo, rec, now, stale=stale)


def status_belt(repo, rec, now, kept):
    """The belt's lines of the status (watch_jq STATUS_BODY). It calls the snapshot behind the card records only when
    its age now (snapshotAge, plus kept: status_snap()) is past the age the Health panel calls it Old at: old_after() of
    the engine's own period (SNAPOLD, facts.snapold()) and the snapshot's measured build time (health.snapshotBuildP95).
    A SNAPOLD that does not read is said, and the limit is old_after() with no period: the build time, at least a minute."""
    try:
        every = snapold()
    except (OSError, ValueError) as e:
        print(f"{repo}: the snapshot's age limit does not read: {e}")
        every = None
    v = R._last(rec)
    h = v.get("health") if v else None
    lim = old_after(every, h.get("snapshotBuildP95") if isinstance(h, dict) else None)
    rc, out = common_wake.jq(watch_jq.status(common_wake.healsdef()), rec, "-r", "--arg", "repo", repo, "--argjson", "now", str(now),
                             "--argjson", "oldafter", json.dumps(lim), "--argjson", "kept", json.dumps(kept))
    if out:
        print(out)
    if rc != 0:
        print(f"{repo}: the snapshot's belt does not read")


def status_lanes(repo, rec, now, stale=False):
    """The status's "waits for a lane" lines (live.lanebusy(), from the snapshot's queue.laneBusy), after its "needs
    you" lines, where the owner's yes lines are: a queue that does not start while lanes are free is a wait, not a
    fault. Then, above the held list, one line "<repo> released but held: <part>, ..." of the parts the Stop hook
    refuses a reply for (relheld.lines(): a card id, or #<n> for a part filed as GitHub issue n; none with no such
    part). Then its "held cards" lines (live.heldcards()), as the live summary gives both. None of the snapshot's lines
    for a snapshot that does not parse: the status says that above."""
    vs = [v for v in common_wake.vals(rec) or [] if isinstance(v, dict)]
    for v in vs:
        for x in live.lanebusy(repo, v, stale=stale):
            print(x)
    status_relheld(repo)
    for v in vs:
        for x in live.heldcards(repo, v, now):
            print(x)


def status_needs(repo, rec, now, stale=False):
    """The status's "needs you" lines of the snapshot, and its cards not yet reported."""
    rc, probs = R.problems(rec, "--argjson", "push", "-1", "--argjson", "now", str(now), "--argjson", "poll", str(R.POLL), "--argjson", "await",
                           "[]", "--argjson", "hist", "[null]", "--argjson", "filed", json.dumps(common.filed_of(repo)),
                           "--slurpfile", "kinds", R.KINDS, nowblocked=True)
    if rc != 0:
        print("needs you: unknown, the snapshot holds no health record")
        status_lanes(repo, rec, now, stale=stale)
        return
    for x in probs:
        if f(x, 0) != "" and f(x, 1) not in QUIET:
            print("needs you: " + f(x, 3))
    status_lanes(repo, rec, now, stale=stale)
    for x in unreported(now, [f"{repo}\t{x}" for x in probs if x != ""]):
        print(x.split(" ", 1)[-1])


def status(want):
    """--status [<project>] (`conveyor.sh foreman status`): each record's state now as short plain text, read from its
    snapshot (with `health` when `recheck()` needs it, and `relheld.lines()` reading state files plus `health` and
    `snapshot --fresh` when a released-but-held candidate is found), with no wake put and nothing marked reported: the belt (its count, "as of <snapshotAt>, the belt has
    changed since" when the card records changed after the snapshot was made, or, while the loop runs then, the count
    now (loop.json's cards and the landed cards not yet pushed, recordsNow), with "the snapshot, as of <snapshotAt>, is
    behind the card records" only once the snapshot is older than old_after() (status_belt()), and while the loop runs
    its cards against the cap, loop.json's count now while the card records changed after the snapshot was made
    (recordsNow, commands/snapshot.sh); then, while the builds since it fail (snapshotFailed,
    commands/snapshot.sh; #2609: an hour-old snapshot said the belt was paused while it ran), "the snapshot could not be
    made since <time>: <error>"; then, while the card folder's free disk is under the floor, "loop: paused: free disk
    <n> GB under the <floor> GB floor" (health's state, lib/control.sh state()); then, while the usage guard holds back
    the picks, "picks held by the usage guard: <reading>% of <guard>%; picks resume when ..." (health's guard.said,
    lib/control.sh guardhold()); then, when the snapshot names the engine stopped and ps no longer shows it stopped,
    "the engine (pid <n>) runs" or "has ended"; then a card a line: issue, or a main-red fix card's name, step ("waits
    for your decision" for step decision, a build session's question to the owner: lib/decision.sh; "answered, resumes"
    when its belt row is answered, its answer given and not yet read, "answered 2m ago, resumes" with its answeredAt), time in step,
    title cut to 60 characters), each question the Foreman put to the owner on a blocked card ("asked the owner on
    <card> at <time>: <question>") or whose answer's step worked in the last hour ("the owner answered "<answer>" on
    <card> at <time>: <question>"), the cards waiting on other issues, each queued review follow-up its parent issue's
    `Depends on:` lines hold (queue.cards fromParent: "waiting: <card> on #<n> (from #<parent>)", or "<card> on the
    Depends on: lines of #<parent>, which do not read"), each queued kind no lane takes (queue.unserved: "no lane takes
    <kind> cards: <count> queued (Rules, Lanes)"), the queued issues and unheld cards the release limit keeps off the belt (queue.order
    and queue.cards release, snapshot.sh: "waits for release <version>: #N <card id> ..."), the pinned order (control order: "pinned: #N <card
    id> ..."), the now list (control now: "now: #N <card id> ..."; both as the control record holds them now, also in a
    kept snapshot built before its last change: snapheld(), commands/snapshot.sh), "the control record changed after
    the snapshot (as of <snapshotAt>): its pinned and now lines can be behind" while controlNewer (the kept lists
    stand when the record does not read), and the held issues as issue numbers
    ("held: unknown, the open issues could not be read" while open is null), those whose
    landed card is all that holds them, open for unmet Done-when items, apart ("landed, open: #N (landed, open for <n>
    item(s))"; open.held landedOpen), the self-heals
    list's line (common_wake.healsdef), the whole-suite run under way (else the last one that ended), "release: notes card
    <id> waits for the paused loop" while the loop is paused and the release's notes card is still queued 2 minutes on,
    then every problem a wake names (the blocked cards as NOWBLOCKED gives them), the push failing at once, the suite
    that ended, a push block's fix card in flight (it asks for nothing) and each queued kind no lane takes left out
    (their lines are above), and a release-prep started again by its landed fixes (it needs no one), each "needs you:
    <text>", then each kind whose lanes are all busy (queue.laneBusy, status_lanes()), "<repo> waits for a lane: ...",
    then "<repo> released but held: <card id>, #<n>, ..." while a split part is held after its issue's release
    (relheld.lines()), then the held cards with no GitHub issue, a line a card, "<repo> held cards: <card> (<kind>, held <n> d[, its file
    changed on main <date>])" (live.heldcards()), then each card unreported() names, "not yet reported: blocked #N (card <id>)" (or a card's name and id,
    who). A record that gives no snapshot is "<repo>: no snapshot (<why>)", the why never empty and one line
    (the last the engine said: of a stack trace, its error), followed by its released-but-held line when it has one; when one read before (keepsnap), "<repo>: the last
    snapshot, made <age> ago (a new one failed: <why>):" in its place, and that snapshot's lines as above. <project>
    names one record of mine; with none, every one of them. Next comes "delivery: <JSON>" with monitoring,
    delivery, pendingCount and pendingSummary. Then the watcher's last poll, from the poll log:
    "watcher: last poll ended <time>, took <n> s (<outcomes>)", or "watcher: no poll logged yet", with "down since
    <time>; " after "watcher: " while watch-conveyor.sh does not run (common_wake.down_since). Last, the Foreman's
    waiter: "waiter: listening", "waiter: starting again" or "waiter: down: <why>" (common_wake.status_tail)."""
    n = 0
    fd, errf = tempfile.mkstemp()
    os.close(fd)
    signal.signal(signal.SIGTERM, lambda *_: _status_stop(errf))
    try:
        for repo, main in R.RECS:
            if want and repo != want:
                continue
            n += 1
            status_one(repo, main, errf)
        if n == 0:
            print(f"foreman status: {want} is none of this Foreman's projects ({' '.join(r for r, _ in R.RECS)})", file=sys.stderr)
            return 2
        common_wake.status_tail()
        return 0
    finally:
        rm(errf)


def utc(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def plog(t0, t1, rc):
    """The poll log (conveyor-polls.log): one line a poll, so a late wake can be told from the logs: its start, end,
    seconds taken, each record's outcome (record()) and whether it woke. Past PLOG_MAX lines it keeps the newest half."""
    log = common.FD + "/conveyor-polls.log"
    out = "|".join(lines(readtext(common.FD + "/conveyor-poll.now") or "")).replace("|", " | ")
    woke = ("woke" if rc == 0 else f"no wake: the session's process {os.environ.get('CONVEYOR_FOREMAN_SESSION_PID', '')} has ended"
            if rc == 2 else "no wake")
    try:
        with open(log, "a", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(f"{utc(t0)} {utc(t1)} {t1 - t0}s {out}; {woke}\n")
        text = readtext(log) or ""
        if text.count("\n") > PLOG_MAX:
            write(log, "".join(x + "\n" for x in lines(text)[-(PLOG_MAX // 2):]))
    except OSError:
        pass


def waitpoll(start):
    """Count the poll's work toward the first tick. GAP keeps the full interval for consecutive-poll checks."""
    delay = max(0, R.POLL - (time.monotonic() - start))
    r = subprocess.run(["bash", "-c", '. "$1/lib.sh" && . "$1/pollwait.sh" || exit 1; RECS=$2 POLL=$3; waitpoll "$4"; echo "$GAP"', "_",
                        common.FHERE, R.RECS_TEXT, str(R.POLL), str(delay)], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=False,
                       env=dict(os.environ, CONVEYOR_FOREMAN_DIR=common.FD))
    if r.returncode < 0:
        sys.exit(128 - r.returncode)
    gap = r.stdout.decode("utf-8", "surrogateescape").strip().split("\n")[-1]
    if r.returncode != 0 or not R.DIGITS.fullmatch(gap):
        time.sleep(delay)
        gap = str(R.POLL)
    R.GAP = int(gap)


def setup():
    """What the bash watcher read at its start: lib.sh (common.init), the Needs you kinds, the records and the
    standing words (heldin); exits 1 when one does not read."""
    common.init()
    R.SEEN, R.HELDF = common.FD + "/conveyor-reported.txt", common.FD + "/conveyor-held.txt"
    # The kinds of the Board's Needs you, the list the Board reads too: one that does not read stops the watcher here,
    # never as a record read as unreachable. Found from the plugin the wrapper ran from (its PYTHONPATH, as the bash
    # watcher's $FHERE/../..), not from common.CODE: a plugin copy that links pylib in keeps a list of its own.
    here = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    R.KINDS = os.path.join(os.path.dirname(here), ".claude/scripts/dashboard_needs.json")
    try:
        kinds = values(readtext(R.KINDS) or "x")
    except Bad:
        kinds = None
    if not kinds or not all(isinstance(k, list) and all(isinstance(x, dict) and isinstance(x.get("kind"), str) and isinstance(x.get("from"), list)
                                                          for x in k) for k in kinds):
        print(f"watch-conveyor: {R.KINDS} does not read as the list of Needs you kinds", file=sys.stderr)
        sys.exit(1)
    recs = common.mine()
    if recs is None or not common_wake.heldin():
        sys.exit(1)
    R.RECS, R.RECS_TEXT = recs, "\n".join(f"{r}\t{m}" for r, m in recs)
    R.PROBLEMS = watch_jq.problems()


def main(argv):
    setup()
    if argv[:1] == ["--status"]:
        return status(argv[1] if len(argv) > 1 else "")
    try:
        os.makedirs(common.FD, exist_ok=True)
        for p in [R.SEEN] + [f"{common.FD}/await{k}-{r}.txt" for r, _ in R.RECS for k in ("", "-done")]:
            with open(p, "a", encoding="utf-8"):
                pass
    except OSError:
        return 1
    while True:
        start = time.monotonic()
        t0 = int(time.time())
        R.truncate(common.FD + "/conveyor-poll.now")
        common_wake.renewnotes(R.RECS)  # the Foreman's notes on blocked cards
        p = Poll(R.now_of())
        signal.signal(signal.SIGTERM, p.stopped)
        rc = p.run()
        signal.signal(signal.SIGTERM, signal.SIG_DFL)
        plog(t0, int(time.time()), rc)
        if rc in (0, 2):
            return 0
        if argv[:1] == ["--once"]:
            return 1
        waitpoll(start)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
