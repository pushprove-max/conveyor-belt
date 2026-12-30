#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""watch.py <state folder> <cards folder> <main checkout> -- `conveyor.sh watch`: the Conveyor stream.

It prints one JSON object a line on stdout, each line whole, until its reader goes (ssh closed: the write fails and it
ends). Every line has `type` and `at` (when it was printed):

  snapshot  {why: start | record | control | loop | github | refresh, snap (`conveyor.sh snapshot`), took (seconds from
            when the snapshot's build began to this line, the kept snapshot's age included: what it read, the control
            record too, is that much older than the line), repoUrl (the checkout's GitHub address, null for none),
            lastPushAt (when the last push that worked was recorded, null for none)}. The first line is one; a new one
            follows a snapshot publication or a control-mode patch (refreshmode_file()), a new record line, a retry, a push, a new guard reading, the
            test map's run or map, a change to loop.json, as the loop starts, a Foreman's note (record), a control change (control), the
            loop's process ending, which changes no file (loop), and a new answer from GitHub (github: each issue's
            readAt, when the read began, is not part of the answer; every read has a new one). None is
            built fresh: the snapshot's health.loop is read from loop.json and its process at each print (snapprint).
            Changes that come while one is built give one more after it, not one each. With no other for REFRESH
            seconds while a card of the last snapshot's belt is in flight (not landed), or IDLE_REFRESH seconds while
            none is, one is made anyway (refresh): what counts on the clock alone (a card stuck for want of output,
            today's totals at midnight, a loop that ended in a way no notification shows) never stands still, and an
            empty belt is not read again every REFRESH seconds. A snapshot is sent only on a change: when the sha256
            of the snapshot less snapshotAt, snapshotAge and recordsReadAt (UNSENT: new at every read), with repoUrl
            and lastPushAt, differs from the last line's; the reader keeps the last one it got (a same line dates it). The first one of
            a stream (each connection is a stream of its own) is always sent.
            A snapshot past SNAPSHOT_LIMIT gives a line with no snap: {why, lag (the whole seconds since the snapshotAt
            of the snapshot last sent or dated, or kept when the feed started), loopNow (as a loop line has it; none when it cannot be read)}; its reader
            keeps the last snapshot it got, with loopNow's counts over its own. With no kept snapshot it is an error line. Either way the killed build's
            files are removed and the timeout is recorded for the next read (snapshot_timed_out), with its line in snapshot.json.times; the lag line then has
            it too, as snapshotFailed {since, error}, and the next snapshot goes as a whole snapshot line, never a same line.
  belt      {cards}: running cards from new records, at most once a second until a snapshot replaces them.
            A snapshot carries running when records changed the belt during its read.
  same      {why, took, snapshotAt, every}: a snapshot read whose content is the last snapshot line's: no snap: the new
            snapshotAt, with why, took and every, as a snapshot line has them. Its reader keeps the last snapshot and its live fields,
            dated by this snapshotAt, so a current one does not show as old, nor as behind after a lag line.
            A snapshot line with snap, and each same line, has every: the seconds after this read's build began that
            the next refresh comes (REFRESH or IDLE_REFRESH, as refresh_every() says now): an unchanged snapshot is
            dated again only that often, and its reader shows it as old only once that time is past.
  live      {cards: {<card>: {tokens, usd, usdKnown, notPriced, reading, atEnd, live: {step, turns, lastOutputAt, action, actionAt}, files}}}: the running steps'
            live records (conveyor.sh keeps <worktree>.live up to date every LIVE seconds), laid over the last
            snapshot's belt as that snapshot would have them (tokens and dollars so far, the step's own included).
            Every card with a running step is in it; one whose step ended is left out. At most one a second, and only
            when something in it changed, and one right after every snapshot (its reader drops the live fields with
            each snapshot, which holds them as they were when it began).
  loop      {loopNow: {loop, building, waitingCount}}: what loop.json says now, when that changed since the last loop or lag line (watchloop.py).
  issuesNow {issues: [{issue, title, priority, areas, held, now}]}: open issues absent from the last snapshot or whose
            hold differs, sent when the issue list or control.json changes, with no build and no added GitHub call
            (watchissues.py). Closed issues, pull requests, umbrellas and label-rule-excluded issues are left out.
  retried   {cards: [{card, issue, at, held}]}: the blocked cards `retry` gave back, the newest RETRIED_KEEP of
            retried.jsonl's last RETRIED_TAIL bytes (at: retriedAt, null when not recorded); held: true for one whose
            issue the control record holds: Hold gives a card back as retry does, and a held issue waits for its
            release, not its turn, but its Foreman's note (conveyor.sh foreman note) ended all the same. Sent at the start and whenever retried.jsonl or control.json changes, before the snapshot that
            follows: after a retry rewrote the card records, that snapshot reads them whole and can take long, and until it comes the Board shows a card
            retry gave back as retried, not as blocked, and one held as blocked, with no Foreman's note.
  beat     nothing more, every BEAT seconds: the stream is alive though nothing changed.
  error     {error}: a card record read failed, a snapshot failed (the end of what it said), or timed out with no kept snapshot; the stream goes
            on, and the next change tries again.

What it watches, by looking every POLL seconds (one way on every system; each look is a stat of a few files): the state folder (cards.jsonl, retried.jsonl, control.json, pushed, maintest.json,
limit.jsonl, issues.json, declined.jsonl, foreman-notes: the Foreman's notes, snapshot.live.json: the kept snapshot, loop.json: what the running loop makes of the control record, and loop.wake: the loop's wake file), the cards folder (each *.live), the
main checkout's .conveyor folder (MAP_FILES: the test map and its run's progress, the snapshot's testMap) and its own GitHub folder. GitHub is asked by `conveyor.sh github <folder>`
every GITHUB_EVERY seconds, and at once when loop.wake is touched, in a thread of its own, and every snapshot runs with CONVEYOR_GITHUB naming that folder:
the snapshot reads GitHub's last answers and never waits on GitHub. The first snapshot waits for the first answer, at
most GITHUB_FIRST seconds, and not at all once a record, control or live record change comes: that change is on its way at once,
and GitHub's answer follows as a snapshot of its own. A snapshot also never asks for a new weekly limit reading (the loop takes those): it reads
the last one.
Whether the loop runs is whether the process loop.json names (its pid and start time, as `ps -o lstart=` gives it:
lib/portable.sh's p_started) is alive: looked at with each poll, and its start time asked of ps with each beat and
whenever loop.json changes, so a pid used again by another process is not taken for the loop.
Test seams: CONVEYOR_WATCH_BEAT, CONVEYOR_WATCH_GITHUB (GITHUB_EVERY), CONVEYOR_WATCH_GITHUB_FIRST,
CONVEYOR_WATCH_REFRESH (REFRESH and IDLE_REFRESH both).
"""
import datetime
import fcntl
import hashlib
import importlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from typing import ClassVar

from .snapshot.cleanup import cleanup
from .watchbelt import Belt
from .watchissues import IssuesNow
from .watchloop import UNREAD, LoopLines, read_loop
from .watchpoll import Poll

HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')  # the engine folder: pylib's parent
SH = os.path.join(HERE, 'conveyor.sh')
sys.path.insert(0, os.path.join(HERE, '..', '.claude', 'scripts'))
try:  # by name at run time: .claude/scripts is on the path only from the line above, not in ty's import root (ty.toml)
    card_costs = importlib.import_module('dashboard_limit').card_costs  # the one price table: the snapshot prices with it too
except Exception:  # noqa: BLE001 -- no table: the live dollars are unknown, never guessed
    card_costs = None

BEAT = float(os.environ.get('CONVEYOR_WATCH_BEAT') or 10)
GITHUB_EVERY = float(os.environ.get('CONVEYOR_WATCH_GITHUB') or 60)
GITHUB_FIRST = float(os.environ.get('CONVEYOR_WATCH_GITHUB_FIRST') or 10)
REFRESH = float(os.environ.get('CONVEYOR_WATCH_REFRESH') or 30)  # while a card is in flight
IDLE_REFRESH = float(os.environ.get('CONVEYOR_WATCH_REFRESH') or 300)  # while none is: the empty belt does no work
# New at every read of the same kept snapshot (commands/snapshot.sh snapsame dates it when it looked; snapprint dates
# each read of recordsNow): no change of its content, so left out of the hash that decides whether a snapshot line goes (Stream.content).
UNSENT = ('snapshotAt', 'snapshotAge', 'recordsReadAt')
LIVE_EVERY = 1.0
RETRIED_TAIL = 262144  # the end of retried.jsonl the retried line reads: retry appends, so the newest are there
RETRIED_KEEP = 50
PROOF_LIVE = '.unfixed.live'  # mainrun/<card>.unfixed.live: the live record of a bug card's proof run (testrun.sh)
POLL = 0.5
PUSH_EVERY = 2
SNAPSHOT_LIMIT = 120  # bounds the read, including a first build with no kept view
KILL_GRACE = 5  # after SIGTERM, the seconds a timed-out snapshot's process group has before SIGKILL
STATE_FILES = {'cards.jsonl': 'record', 'retried.jsonl': 'record', 'pushed': 'record', 'limit.jsonl': 'record', 'maintest.json': 'record', 'control.json': 'control',
               'pushing': 'push', 'pushlast': 'push', 'landingpr.json': 'push',
               'record.error': 'record', 'dispatch.jsonl': 'record',
               'issues.json': 'record', 'loop.json': 'record', 'declined.jsonl': 'record', 'snapshot.live.json': 'kept',
               # The Foreman's notes on blocked cards (commands/foreman-note.sh): a note goes before a retry takes its card out.
               'foreman-notes': 'record',
               # Suite timings (SUITERUNS, lib/testlist.sh) feed snapinputs() in commands/snapshot-inputs.sh.
               'suiteruns.jsonl': 'record',
               # The loop's wake file (waketouch(), wakeloop(), lib/control.sh): wakes githubs() without asking for a snapshot.
               'loop.wake': 'wake'}
# In the main checkout's .conveyor folder (lib/testmap.sh mappath(), mapprogpath(), mapbuildpath()): a run's progress,
# a waiting or finished build record, and the map it makes. Each change asks for a snapshot (record), so the snapshot's
# testMap, which Pulse and the Board read from the live feed, follows the run.
MAP_FILES = ('test-map.build.json', 'test-map.run.json', 'test-map.json')
# Only github checks both the local inputs and GitHub's answers.
RANK = {None: -1, 'kept': 0, 'refresh': 1, 'github': 4}


# The leader of a snapshot's session: it runs the snapshot (argv[3:]) and holds the read end of a pipe (argv[1]) whose
# write end only the watch process holds. The Board ends a feed with SIGKILL to the watch's process group, which no
# longer holds the snapshot: so when that pipe ends (the watch process is gone), the guard sends SIGTERM to its own
# group, then SIGKILL after the grace (argv[2] s). It stays for that SIGKILL: SIGTERM to the group is for the snapshot.
GUARD = r'''
import os, signal, subprocess, sys, threading, time
fd, grace = int(sys.argv[1]), float(sys.argv[2])
gone = threading.Event()
signal.signal(signal.SIGTERM, lambda *_: None)
c = subprocess.Popen(sys.argv[3:], stdin=subprocess.DEVNULL)
def watch_gone():
    while os.read(fd, 64):
        pass
    gone.set()
    os.killpg(0, signal.SIGTERM)
    time.sleep(grace)
    os.killpg(0, signal.SIGKILL)
t = threading.Thread(target=watch_gone, daemon=True)
t.start()
rc = c.wait()
if gone.is_set():
    t.join()
sys.exit(rc if rc >= 0 else 128 - rc)
'''


def run_snapshot(env, state):
    """`conveyor.sh snapshot --live` in a session of its own, led by GUARD. For a read past SNAPSHOT_LIMIT its process group is
    ended (end_group), what it leaves in the state folder <state> is cleared and recorded (snapshot_timed_out), and
    SnapshotTimeout (a TimeoutExpired) is raised: a child it started (a gh or git read) does not live on and hold its pipes. When this
    process ends first, GUARD ends the group. Return the process result and any wait the feed owes in seconds
    (zero to join the build lock)."""
    cmd = ['bash', SH, 'snapshot', '--live']
    before, began = kept_key(state), time.monotonic()
    # The build's stages so far: the shell's in stages (commands/snapshot-times.sh snaptime), the Python build's in
    # stages.py (procs.stage()), for the times line of a build killed here. Out.end removes the folder too: a stop of
    # the feed ends it with os._exit, which runs no finally. Bug: each stop during a build left the folder behind.
    tmp = tempfile.mkdtemp(prefix='conveyor-snapstages.')
    Out.temps.add(tmp)
    try:
        stages = os.path.join(tmp, 'stages')
        r, w = os.pipe()  # both ends close on exec: only GUARD, through pass_fds, gets r
        try:
            p = subprocess.Popen([sys.executable, '-I', '-c', GUARD, str(r), str(KILL_GRACE)] + cmd, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=dict(env, CONVEYOR_SNAPSTAGES=stages),
                                 start_new_session=True, pass_fds=(r,))
        except BaseException:
            os.close(w)
            raise
        finally:
            os.close(r)
        try:
            # The limit protects the feed's read. A separate refresh can outlive it.
            out, err = p.communicate(timeout=None if env.get('CONVEYOR_SNAPREFRESH') else SNAPSHOT_LIMIT)
            try:
                with open(stages + '.owed', encoding='ascii') as f:
                    delay = int(f.read())
            except FileNotFoundError:
                delay = None
        except subprocess.TimeoutExpired as e:
            end_group(p)
            t = SnapshotTimeout(cmd, e.timeout)  # the feed's error line names the snapshot, not GUARD's text
            t.failed = snapshot_timed_out(state, p.pid, before, time.monotonic() - began, stages)
            raise t from None
        finally:
            os.close(w)
    finally:
        Out.temps.discard(tmp)
        shutil.rmtree(tmp, ignore_errors=True)
    return subprocess.CompletedProcess(cmd, p.returncode, out, err), delay


class SnapshotTimeout(subprocess.TimeoutExpired):
    """run_snapshot's TimeoutExpired, with failed: the record snapshot_timed_out wrote ({since, error}), None with none."""
    failed = None


# Include counts and run flags left by older writers.
SNAP_TEMP = re.compile(r'snapshot(?:\.live)?\.json\.(?:records\.|map\.|runs\.)?([0-9]+)')


def kept_key(state, name='snapshot.live.json'):
    """What says a kept file was replaced or dated again: its (inode, mtime, size), None with none."""
    try:
        st = os.stat(os.path.join(state, name))
    except OSError:
        return None
    return st.st_ino, st.st_mtime_ns, st.st_size


def clear_build_files(state, group):
    """Removes each build file (SNAP_TEMP) in <state> whose process is gone or was of process group <group>; False
    when <state> cannot be listed."""
    try:
        names = os.listdir(state)
    except OSError:
        return False
    for name in names:
        m = SNAP_TEMP.fullmatch(name)
        if not m:
            continue
        try:
            if os.getpgid(int(m.group(1))) != group:
                continue
        except ProcessLookupError:
            pass
        except (OSError, OverflowError):  # a pid it may not ask of, or not a pid: not this snapshot's
            continue
        try:
            os.remove(os.path.join(state, name))
        except FileNotFoundError:
            pass
    return True


def snapshot_timed_out(state, group, before, took=None, stages=None):
    """After the snapshot of process group <group> was ended at SNAPSHOT_LIMIT: a build killed there removes nothing
    and records nothing, so each build file (SNAP_TEMP) in <state> whose process is gone or was of that group is
    removed (a live build of another caller keeps its own), and the failure is recorded as snapfailed (commands/
    snapshot.sh) records one: snapshot.live.json.failed, the one line {since, error} that snapfailjson reads, since the kept
    snapshot's time (its mtime, null with none), written whole (writeatomic). It is recorded as snapfailed records it,
    under the kept snapshot's lock (snapshot.json.lock), and only while no other build holds that lock and the kept
    snapshot is still the one of <before> (kept_key when the snapshot began): a call that waited for the lock, and
    kept a snapshot since, has a snapshot that did not fail, and a build that holds the lock records its own outcome.
    Returns the record ({since, error}), None when none was written. Bug (#2863): killed builds left 53 files on one
    host, and a feed stayed behind for 90 minutes with nothing that said why.
    With took (the seconds from the snapshot's start to its kill), the build's line (killed_line: the stages it
    finished, from the files of <stages>, then total) goes to snapshot.json.times under the lock, whether or not the
    record is written: a call that took the lock at the kill records its own outcome, not this build's line. While
    another build holds the lock, the line goes whole to snapshot.json.times.<group>.pending, which the next build's
    snaptimesadd (commands/snapshot-times.sh) adds under the lock: it is kept if the feed ends before that build does
    (#2865 review: a `snapshot --fresh` waiting at the kill took the lock, and the killed build got no line). The
    build that holds the lock may have looked for pending files before this one was written, so a process that outlives
    the feed (pending_wait), started before the file is written, waits for the lock too and adds the line itself when no
    build took it first."""
    # Here: the feed's start does not pay for the snapshot's modules.
    from .snapshot.facts import killed_line, times_said, writeatomic

    if not clear_build_files(state, group):
        return None
    shared = os.path.join(state, 'snapshot.json')
    kept = os.path.join(state, 'snapshot.live.json')
    failed = kept + '.failed'
    error = f'timed out after {SNAPSHOT_LIMIT:g} s'
    line = None if took is None else killed_line(iso(), group, error, took, stages)
    try:
        lock = os.open(shared + '.lock', os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
    except OSError as e:
        print(f'conveyor: {shared}.lock could not be opened; the timeout is not recorded: {e}', file=sys.stderr)
        return None
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:  # another build holds it: that build keeps a snapshot or records why not
        os.close(lock)
        if line is not None:
            pending_publish(state, shared, line, group)
        return None
    try:
        rec = None
        if kept_key(state) == before:  # else another call kept a snapshot (or dated it again) after this one began
            try:
                st = os.stat(kept)
                since = iso(st.st_mtime) if st.st_size > 0 else None
            except OSError:
                since = None
            rec = {'since': since, 'error': error}
            if not writeatomic(failed, json.dumps(rec, separators=(',', ':')) + '\n'):
                print(f'conveyor: {failed} could not be written', file=sys.stderr)
                rec = None
        if line is not None:
            times_said(state, line)
        return rec
    finally:
        os.close(lock)


def pending_publish(state, kept, line, group):
    """snapshot_timed_out()'s line <line> of process group <group> while another build holds the lock: written whole to
    snapshot.json.times.<group>.pending, with its waiter (pending_wait) started before the write, so a stop of the feed
    after the write leaves the waiter running."""
    from .snapshot.facts import writeatomic

    pend = f'{kept}.times.{group}.pending'
    waiter = pending_wait(state, kept, pend, line, group)
    try:
        if not writeatomic(pend, line + '\n'):
            print(f'conveyor: {pend} could not be written; the timeout has no times line', file=sys.stderr)
    finally:
        if waiter is not None:
            waiter.stdin.close()  # the waiter's go: the pending file is written, or will not be


# pending_wait()'s program: once its stdin ends, pending_add() of argv[2:], with the engine folder argv[1] (HERE) on
# the path.
PENDING_ADD = ('import sys; sys.stdin.buffer.read(); sys.path.insert(0, sys.argv[1]); from pylib.watch import pending_add; '
               'pending_add(*sys.argv[2:])')


def pending_wait(state, kept, pend, line, group):
    """snapshot_timed_out()'s wait for the build lock that another build held, to add the pending file <pend>
    (pending_add): in a process of its own session, which the Board's stop of the feed (SIGKILL to the feed's process
    group, GUARD) does not end. It has none of the feed's stdout or stderr, so a reader of those (ssh, the Board) gets
    their end when the feed ends. Its stdin is a pipe of its own, which the caller closes once it has written <pend> (or
    failed to): the waiter starts before the file is published and waits for that end, or the feed's, before the lock,
    so a stop of the feed between the two leaves no pending file with no waiter. A thread of the feed, snaptimes-<group>,
    reaps it. Returns the process, None when it cannot start: the pending file then stays for the next build. Bug
    (review): a thread of the feed waited for the lock itself, and a stop of the feed before that build let the lock go
    ended it, so the line stayed pending until another build ran; and the waiter started after the file was written, so
    a stop between the two left it so too."""
    try:
        p = subprocess.Popen([sys.executable, '-I', '-c', PENDING_ADD, HERE, state, kept, pend, line], stdin=subprocess.PIPE,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError as e:
        print(f'conveyor: the wait to add {pend} could not start; it is left for the next build: {e}', file=sys.stderr)
        return None
    threading.Thread(target=p.wait, name=f'snaptimes-{group}', daemon=True).start()
    return p


def pending_add(state, kept, pend, line):
    """pending_wait()'s process: once it has the build lock, the pending file <pend> that is still there (no build
    added it: that build looked for pending files before it was written) gives its line to snapshot.json.times and is
    removed, both under the lock, so a line is added once. When the lock or the times cannot be opened or written, the
    pending file stays for the next build. Bug: the line waited for a later build, and with none it never reached the
    times."""
    from .snapshot.facts import times_add

    try:
        lock = os.open(kept + '.lock', os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
    except OSError:
        return
    try:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not os.path.exists(pend):
            return  # a build added it
        if not times_add(state, line):
            return
        try:
            os.remove(pend)
        except OSError:
            pass
    finally:
        os.close(lock)


def end_group(p):
    """SIGTERM to p's process group, then SIGKILL to what is left of it after KILL_GRACE seconds; p is reaped."""
    def signal_group(sig):
        try:
            os.killpg(p.pid, sig)
            return True
        except ProcessLookupError:  # the group has no process left
            return False
    alive = signal_group(signal.SIGTERM)
    end = time.monotonic() + KILL_GRACE
    while alive and time.monotonic() < end:
        time.sleep(0.1)
        p.poll()  # reaped, the leader no longer counts as a member of its group
        alive = signal_group(0)
    if alive:
        signal_group(signal.SIGKILL)
    try:
        p.communicate(timeout=KILL_GRACE)  # reaps p and closes its pipes
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()


def iso(t=None):
    return datetime.datetime.fromtimestamp(time.time() if t is None else t, datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


class Out:
    """One line at a time on stdout. A write that fails means the reader has gone: the stream ends."""
    lock = threading.Lock()
    temps: ClassVar[set[str]] = set()  # the GitHub folder and a running build's stage folder (run_snapshot), removed however the stream ends

    @classmethod
    def end(cls, *_):
        for tmp in list(cls.temps):
            shutil.rmtree(tmp, ignore_errors=True)
        os._exit(0)

    @classmethod
    def send(cls, kind, **fields):
        line = json.dumps(dict(type=kind, at=iso(), **fields), separators=(',', ':')) + '\n'
        with cls.lock:
            try:
                sys.stdout.write(line)
                sys.stdout.flush()
            except (BrokenPipeError, OSError, ValueError):
                cls.end()


def started(pid):
    """When <pid> started, as ps says it, the way lib/portable.sh's p_started asks: the two must match."""
    try:
        return subprocess.run(['ps', '-o', 'lstart=', '-p', str(pid)], capture_output=True, text=True, timeout=5,
                              env=dict(os.environ, LC_ALL='C')).stdout.strip() or None
    except (OSError, subprocess.TimeoutExpired):
        return None


class Stream:
    def __init__(self, state, cards, main, host=None):
        self.state, self.cards, self.main, self.host = state, cards, main, host  # host: the host file (lib/paths.sh HOST)
        self.github = tempfile.mkdtemp(prefix='conveyor-watch-')
        self.env = dict(os.environ, CONVEYOR_MAIN=main, CONVEYOR_CARDS=cards, CONVEYOR_GITHUB=self.github)
        self.cond = threading.Condition()
        self.emit = threading.RLock()  # a snapshot line and the live line after it go out together
        self.pending = None   # the reason of the snapshot asked for and not yet begun
        self.owed = None
        self.refreshing = False
        self.belt = {}        # the last snapshot's belt, by card: what a live line is laid over
        self.running = Belt(state)
        self.models = None  # None until the first snapshot
        self.prices = {}  # the project's own prices (the snapshot's prices.overrides): a running step is priced with them too
        self.sent_live = None
        self.sent_retried = None
        self.repo_url = self.origin()
        self.started = False  # the first snapshot is asked for
        self.first_github = threading.Event()  # GitHub's first answer is in (or failed)
        self.github_wake = threading.Event()  # loop.wake touched: read GitHub at once instead of waiting GITHUB_EVERY
        self.issues_now = IssuesNow(state, main, self.github)
        self.loop_pid = None  # the pid of loop.json whose start time ps last confirmed
        self.loop = self.loop_runs(True)  # whether the loop's process ran when last looked
        self.loops = LoopLines(state)  # the loopNow of the last loop or lag line
        self.snapped = time.monotonic()  # when the last snapshot began: REFRESH counts from it
        self.sent_at = self.kept_at()  # the snapshotAt of the snapshot the reader has (kept_lag)
        self.sent_hash = None  # the content of the last snapshot line sent (content): None, so the first always goes

    # ---- the pieces of a snapshot line that conveyor.sh snapshot does not give ----
    def origin(self):
        """The GitHub/GHES link of the main checkout's origin, read by the engine's one parser of it (ghparse(),
        lib/ghremote.sh); None for another URL. Bug: a parser of its own here gave None for a URL that ends in /."""
        try:
            script = (
                'HERE=$1; MAIN=$2; [ -f "$MAIN/.conveyor/project.json" ] && . "$HERE/lib/packread.sh" 2>/dev/null || :; '
                '. "$HERE/lib/ghremote.sh" && ghparse "$(git -C "$MAIN" remote get-url origin 2>/dev/null)"'
            )
            r = subprocess.run(['bash', '-c', script, 'origin', HERE, self.main],
                               capture_output=True, text=True, timeout=10, check=False)
        except (OSError, subprocess.TimeoutExpired):
            return None
        host, sep, slug = r.stdout.strip().partition('\t')
        return f'https://{host}/{slug}' if r.returncode == 0 and sep and host and slug else None

    def last_push(self):
        try:
            return iso(os.stat(os.path.join(self.state, 'pushed')).st_mtime)
        except OSError:
            return None

    # ---- snapshots: one at a time, in a thread of their own, so live lines keep coming while one is built ----
    def ask(self, why):
        with self.cond:
            if RANK.get(self.pending, 3) < RANK.get(why, 3):
                self.pending = why
            self.cond.notify_all()

    # ---- the loop's process: the one loop.json names ----
    def loop_runs(self, ask_ps):
        """True while it runs, False when no loop.json names a running one, None when loop.json cannot be read.
        A pid whose start time ps confirmed is taken as the loop while it lives, until ask_ps. The read it made is
        loop_read, for check_loop's counts."""
        self.loop_read = said = read_loop(self.state)
        if said is None:
            return None
        pid = said.get('pid') if isinstance(said, dict) else None
        if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
            return False
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            self.loop_pid = None
            return False
        except PermissionError:
            pass
        if ask_ps or self.loop_pid != pid:
            self.loop_pid = pid if started(pid) == said.get('started') else None
        return self.loop_pid == pid

    def check_loop(self, ask_ps):
        # Read and sent as one: a lag line (snapshots) reads loop.json under emit too, so a read made before a newer
        # lag line can never be sent after it and lay older counts over its newer ones. Returns True when it asked for
        # a snapshot (a change in whether the loop runs).
        asked = False
        with self.emit:
            self.loop_read = UNREAD  # loop_runs sets it to the loop.json it read: the counts come from that one read
            runs = self.loop_runs(ask_ps)
            if runs is not None and runs != self.loop:
                self.loop = runs
                if self.started:
                    self.ask('loop')
                    asked = True
            # A loop line when what loop.json says changed since the last loop or lag line (watchloop.py).
            if self.started and (now := self.loops.changed(self.loop, self.loop_read)) is not None:
                Out.send('loop', loopNow=now)
        return asked

    def refreshes(self, why):
        """Only this worker waits on a build or its rest. Publications stay on the read thread."""
        while True:
            delay = None
            try:
                run, delay = run_snapshot(dict(self.env, CONVEYOR_SNAPWHY=why, CONVEYOR_SNAPREFRESH='1'), self.state)
                if run.returncode:
                    Out.send('error', error=f'the snapshot refresh failed: {run.stderr.strip()[-250:]}')
                    self.ask('kept')
                if delay == 0:
                    with open(os.path.join(self.state, 'snapshot.json.lock'), 'a') as lock:
                        fcntl.flock(lock, fcntl.LOCK_EX)
            except (OSError, ValueError) as e:
                delay = None
                Out.send('error', error=f'cannot refresh the snapshot: {e}')
            with self.cond:
                if delay is not None:
                    self.cond.wait_for(lambda: self.owed is not None, delay)
                    if RANK.get(self.owed, 3) < RANK.get(why, 3):
                        self.owed = why
                why, self.owed = self.owed, None
                if why is None:
                    self.refreshing = False
                    return

    def snapshots(self):
        while True:
            with self.cond:
                self.cond.wait_for(lambda: self.pending is not None)
                why, self.pending = self.pending, None
                self.snapped = began = time.monotonic()
                if why != 'kept' and kept_key(self.state):
                    if not self.refreshing:
                        self.refreshing = True
                        threading.Thread(target=self.refreshes, args=(why,), daemon=True).start()
                    elif RANK.get(self.owed, 3) < RANK.get(why, 3):
                        self.owed = why
                        self.cond.notify_all()
            self.running.begin()
            try:
                run, _ = run_snapshot(dict(self.env, CONVEYOR_SNAPWHY='kept'), self.state)
                snap = json.loads(run.stdout) if run.returncode == 0 else None
            except subprocess.TimeoutExpired as e:
                # A rebuild past the limit: the reader's board stays the last snapshot it got, and the line says how
                # far the kept one is behind (lag). With no kept snapshot there is none to be behind: an error line.
                # The failure it recorded goes with the line (snapshotFailed), as a later build can remove that
                # record before the reader reads again; the next snapshot then goes whole (no same line), and its
                # snap, with no snapshotFailed, replaces the reader's. The kept counts are as old: loopNow goes with it.
                lag, failed = self.kept_lag(), e.failed if isinstance(e, SnapshotTimeout) else None
                if lag is not None:
                    with self.emit:
                        self.sent_hash = self.sent_hash if failed is None else None
                        Out.send('snapshot', why=why, lag=lag, **({} if failed is None else {'snapshotFailed': failed}), **self.loops.lag(self.loop))
                    continue
                run, snap = None, None
                err = str(e)
            except (OSError, ValueError) as e:
                run, snap = None, None
                err = str(e)
            if not isinstance(snap, dict):
                if run is not None:
                    err = (run.stderr.strip().splitlines() or ['exit %d' % run.returncode])[-1]
                Out.send('error', error=('the snapshot failed: %s' % err)[:300])
                if not os.path.exists(SH):  # this engine's folder is gone, so no read can work: the reader starts the feed again
                    Out.end()
                continue
            self.send_snapshot('control' if why == 'kept' else why, began, snap)

    @staticmethod
    def content(snap, extra):
        """The sha256 of what a snapshot line tells its reader: the snapshot less UNSENT, and the line's extra fields."""
        body = {k: v for k, v in snap.items() if k not in UNSENT}
        return hashlib.sha256(json.dumps([body, extra], sort_keys=True, separators=(',', ':')).encode()).hexdigest()

    def send_snapshot(self, why, began, snap):
        """The snapshot line of <snap>, whose build began at <began> (monotonic), asked for as <why>; a same line (its why,
        took, snapshotAt and every, no content) when its content is the last line's: the reader already has it."""
        extra = {'repoUrl': self.repo_url, 'lastPushAt': self.last_push()}
        # The snapshot holds the live records as they were when it began; a live line sent while it was built is
        # newer, and the reader drops its live fields with each snapshot. So the live fields as they are now
        # follow it at once, and no live line comes between the two.
        with self.emit:
            took, age = time.monotonic() - began, snap.get('snapshotAge')
            if isinstance(age, (int, float)) and not isinstance(age, bool) and age >= 0:
                took = age
            digest = self.content(snap, extra)
            if digest == self.sent_hash:
                self.running.during = None
                # The reader keeps the last one, and its live fields; only its date is new. A same line gives that
                # date, or the reader shows a current snapshot as Old, and as rebuilding after a lag line.
                self.sent_at = time.time() - took
                Out.send('same', why=why, took=round(took, 3), snapshotAt=snap.get('snapshotAt'), every=self.refresh_every())
                return
            self.sent_hash = digest
            running = self.running.reset(snap)
            with self.cond:
                self.belt = {b.get('card'): b for b in snap.get('belt') or [] if isinstance(b, dict)}
                self.models = (snap.get('health') or {}).get('models') or {}
                self.prices = (snap.get('prices') or {}).get('overrides') or {}
                self.sent_live = None
            self.sent_at = time.time() - took
            self.issues_now.note_snapshot(snap)
            Out.send('snapshot', why=why, took=round(took, 3), snap=snap, every=self.refresh_every(), **extra, **running)
            self.send_live()
            self.send_issues_now()

    def refresh_every(self):
        """The seconds with no other snapshot after which one is made (refresh): REFRESH while a card of the last
        snapshot sent is in flight (on the belt and not landed: a landed one waits only for its push, a record
        change), or before one was sent; IDLE_REFRESH when none is."""
        with self.cond:
            if self.models is None:
                return REFRESH
            return REFRESH if any(not b.get('landed') for b in self.belt.values()) else IDLE_REFRESH

    def kept_at(self):
        """The kept snapshot's snapshotAt as a time: snapshot.live.json's mtime, as commands/snapshot.sh dates it; None when
        there is none."""
        try:
            return os.stat(os.path.join(self.state, 'snapshot.live.json')).st_mtime
        except OSError:
            return None

    def kept_lag(self):
        """The whole seconds since the snapshotAt of the snapshot the reader shows: the last one this feed sent or
        dated (a same line), or,
        before it sent one, the one kept when it started (sent_at). Never snapshot.live.json as it is now: the read that
        timed out can have replaced it, and the reader does not have that one. None with no snapshot; a snapshotAt
        after now is 0 behind."""
        if self.sent_at is None:
            return None
        return max(0, int(time.time() - self.sent_at))

    # ---- GitHub, on its own timer ----
    def read_github(self):
        before = self.github_files()
        previous = kept_key(self.github, 'issues')
        try:
            subprocess.run(['bash', SH, 'github', self.github], capture_output=True, env=dict(self.env, CONVEYOR_GITHUB=''),
                           timeout=max(60, GITHUB_EVERY), stdin=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired) as err:
            # github() publishes issues before it checks login, pull requests and host CLIs.
            current = kept_key(self.github, 'issues')
            if current is not None and current != previous:
                Out.send('error', error=f'The tracker update failed after the issue list was saved. {err}')
            else:
                if current is not None:
                    os.unlink(os.path.join(self.github, 'issues'))
                Out.send('error', error=f'The tracker issue read failed. {err}')
        return self.github_files() != before

    def github_files(self):
        """GitHub's answers as they are compared from one read to the next. Each issue's readAt (openissues(),
        lib/issues.sh) is when the read began, new at every read: kept, each read was a change, a github snapshot came
        every GITHUB_EVERY seconds, and each one took the place of the change a stale kept snapshot still owed."""
        out = {}
        for name in ('issues', 'labelled', 'gh', 'ghreach', 'cardfar', 'cardparents', 'issuesread', 'ci'):  # issuesread: an empty list's read time, the state folder's issuesread.json (ISSUESREAD, lib/paths.sh), written only by a read that found none, can clear a card's wait (readat, DEPS). Bug: unseen, the Board kept the wait.
            try:
                with open(os.path.join(self.state, 'issuesread.json') if name == 'issuesread' else os.path.join(self.github, name), 'rb') as f:
                    out[name] = f.read()
            except OSError:
                out[name] = None
        raw = out['issues']
        try:
            issues = json.loads(raw) if isinstance(raw, bytes) else None
        except ValueError:  # not JSON: compared as the bytes it is
            issues = None
        if isinstance(issues, list):
            out['issues'] = [{k: v for k, v in i.items() if k != 'readAt'} if isinstance(i, dict) else i for i in issues]
        return out

    def send_issues_now(self):
        with self.emit:
            issues = self.issues_now.changed()
            if issues is not None:
                Out.send('issuesNow', issues=issues)

    def githubs(self):
        changed = self.read_github()
        self.first_github.set()
        if changed and self.started:
            self.send_issues_now()
            self.ask('github')  # the first snapshot went without it
        while True:
            self.github_wake.wait(GITHUB_EVERY)
            self.github_wake.clear()
            if self.read_github():
                if self.started:
                    self.send_issues_now()
                self.ask('github')

    def start(self):
        if not self.started:
            self.started = True
            self.send_retried()
            self.ask('start')

    # ---- the cards given back: read from retried.jsonl itself, which no snapshot has to read first ----
    def send_retried(self):
        try:
            with open(os.path.join(self.state, 'retried.jsonl'), 'rb') as f:
                f.seek(0, os.SEEK_END)
                cut = max(0, f.tell() - RETRIED_TAIL)
                f.seek(cut)
                data = f.read()
        except OSError:
            cut, data = 0, b''
        try:
            with open(os.path.join(self.state, 'control.json'), 'rb') as f:
                held = json.loads(f.read()).get('held')
        except (OSError, ValueError, AttributeError):
            held = None
        held = set(n for n in held if isinstance(n, int)) if isinstance(held, list) else set()
        cards = []
        # Whole lines only: the first may begin before the part read, the last may be being written.
        for line in data.split(b'\n')[1 if cut else 0:-1]:
            try:
                x = json.loads(line)
            except ValueError:
                continue
            if isinstance(x, dict) and x.get('step') == 'blocked' and isinstance(x.get('card'), str):
                cards.append({'card': x['card'], 'issue': x.get('issue'), 'at': x.get('retriedAt'),
                              'held': isinstance(x.get('issue'), int) and x['issue'] in held})
        cards = cards[-RETRIED_KEEP:]
        if cards != self.sent_retried:
            self.sent_retried = cards
            Out.send('retried', cards=cards)

    # ---- live records ----
    def live_cards(self):
        """{card: the belt fields its live record changes}, for every card of the last snapshot with a running step."""
        out = {}
        with self.cond:
            belt, models, prices = dict(self.belt), dict(self.models or {}), dict(self.prices or {})
        try:
            names = [n for n in os.listdir(self.cards) if n.endswith('.live')]
        except OSError:
            names = []
        lives = {}
        for name in names:
            card = name[:-5]
            entry = belt.get(card)
            if not entry or entry.get('landed'):
                continue
            try:
                with open(os.path.join(self.cards, name)) as f:
                    live = json.load(f)
            except (OSError, ValueError):
                continue
            if isinstance(live, dict):
                lives[card] = live
        for card, live in lives.items():
            done = belt[card].get('done') or {}
            if live.get('step') != done.get('step'):
                continue  # a live record counts only while the card's last line is the start of that step
            # A wait the card on the other side chose later is stale, as the snapshot reads it (waitof(),
            # snapshot/snapbelt.py): its action, which names that wait, does not show. Bug: the Board's "now:" said the
            # card waited on a card that waits on it.
            wt = live.get('waits')
            on = wt.get('on') if isinstance(wt, dict) else None
            if isinstance(on, str) and on in lives:
                # Here: the feed's start does not pay for the snapshot's modules.
                from .snapshot.snapbelt import stalewait

                if stalewait(card, live, lives[on]):
                    live = dict(live, action=None)
            out[card] = self.lay(live, done, models, prices)
        # A bug card's proof run (bugproof.sh bugproof()) has a live record of its own, in mainrun/<card>.unfixed.live;
        # it counts while the last snapshot shows that card's proof (snapshot.sh: no step started, the record there).
        try:
            names = [n for n in os.listdir(os.path.join(self.cards, 'mainrun')) if n.endswith(PROOF_LIVE)]
        except OSError:
            names = []
        for name in names:
            card = name[:-len(PROOF_LIVE)]
            entry = belt.get(card)
            if not entry or entry.get('step') != 'proof' or card in out:
                continue
            try:
                with open(os.path.join(self.cards, 'mainrun', name)) as f:
                    live = json.load(f)
            except (OSError, ValueError):
                continue
            if isinstance(live, dict):
                out[card] = self.lay(dict(live, usage=None), entry.get('done') or {}, models, prices)  # it runs no model
        return out

    @staticmethod
    def lay(live, done, models, prices=None):
        from .snapshot.snapbelt import activity
        u = live.get('usage') if isinstance(live.get('usage'), dict) else None
        tokens = dict(done.get('tokens') or {'claude': 0, 'codex': 0})
        if u:
            n = lambda k: u.get(k) if isinstance(u.get(k), (int, float)) else 0  # noqa: E731
            if live.get('step') == 'review':
                tokens['codex'] = tokens.get('codex', 0) + n('input') + n('output')
            else:
                tokens['claude'] = tokens.get('claude', 0) + n('input') + n('write') + n('write1h') + n('output')
        reading = bool(done.get('reading')) or bool(u and sum(v for v in u.values() if isinstance(v, (int, float))) > 0)
        live_usd = None
        if u and card_costs is not None:
            try:
                live_usd = card_costs({'cards': [{'steps': [], 'models': models, 'live': dict(live)}], 'prices': dict(prices or {})})['cards'][0]['live']['usd']
            except Exception:  # noqa: BLE001
                live_usd = None
        base = done.get('usd')
        usd = None if not reading or base is None or (u is not None and live_usd is None) else round(base + (live_usd or 0), 4)
        # The known dollars and the gap, as the snapshot gives them (snapshot.sh sofar): the running step counts as a step
        # priced, or one not, once it holds a usage.
        known = done.get('usdKnown')
        known = round(known + (live_usd or 0), 4) if isinstance(known, (int, float)) and not isinstance(known, bool) else None
        gap = done.get('notPriced') if isinstance(done.get('notPriced'), int) and not isinstance(done.get('notPriced'), bool) else 0
        gap += 1 if u is not None and live_usd is None else 0
        # atEnd: no reading, and the running Claude session's answers all report usage 0 (session.sh's zero): its
        # route gives the cost only when the step ends (#391).
        return {'tokens': tokens, 'usd': usd, 'usdKnown': known, 'notPriced': gap, 'reading': reading, 'atEnd': not reading and live.get('zero') is True,
                'live': activity(live),
                'files': live.get('files') if isinstance(live.get('files'), dict) else None}

    def send_live(self):
        with self.emit:  # read and sent as one, so a line laid over an older snapshot never follows a newer one
            cards = self.live_cards()
            with self.cond:
                if self.models is None or cards == self.sent_live:  # nothing before the first snapshot: it holds them
                    return
                self.sent_live = cards
            Out.send('live', cards=cards)

    def own_map_path(self):
        """Each build writes the path of the project's own map to the first line of KEPTMAP."""
        try:
            with open(os.path.join(self.state, 'snapshot.live.json.map'), encoding='utf-8') as f:
                return f.readline().rstrip('\n')
        except (OSError, ValueError):
            return ''

    # ---- the stream ----
    def run(self):
        files = Poll()
        os.makedirs(self.cards, exist_ok=True)
        files.add(self.state, 'state', STATE_FILES)
        files.add(self.cards, 'cards', lambda n: n.endswith('.live'))
        files.add(os.path.join(self.cards, 'mainrun'), 'proof', lambda n: n.endswith(PROOF_LIVE))
        files.add(os.path.join(self.main, '.conveyor'), 'map', MAP_FILES)
        # Other kept snapshot inputs (snapinputs in commands/snapshot-inputs.sh) each ask for a snapshot (as a
        # record): a reader's print alone does not see them. Bug: they showed only at the next refresh (IDLE_REFRESH on
        # an idle belt). The test actions' records (TESTACTS, lib/testaction.sh: a suite plan's progress), but for
        # neverloads, which the build itself writes; the host file (testTmpfs); a card's answered mark (decideanswer(),
        # lib/decision.sh: snapprint takes its question out of Needs you); the pack; the release run; and the map the
        # project keeps itself.
        files.add(os.path.join(self.state, 'testactions'), 'tests', lambda n: not n.startswith('neverloads'))
        cache = os.environ.get('XDG_CACHE_HOME') or os.path.expanduser('~/.cache')
        files.add(os.path.join(cache, 'conveyor'), 'update', ('update-check.json',))
        if self.host:
            hostdir, hostname = os.path.split(self.host)
            files.add(hostdir, 'host', (hostname,))
        files.add(self.cards, 'answered', lambda n: n.endswith('.answered'))
        files.add(os.path.join(self.main, '.conveyor'), 'pack', ('project.json',))
        files.add(os.path.join(self.cards, 'release'), 'release', ('run.json',))
        files.add(self.own_map_path, 'ownmap', None)
        files.read()  # what is there now is no change
        self.running.baseline(files.seen.get(('state', 'cards.jsonl')))
        proofs = {n for k, n in files.seen if k == 'proof'}  # the proof runs' live records there now
        threading.Thread(target=self.snapshots, daemon=True).start()
        threading.Thread(target=self.githubs, daemon=True).start()
        # The first snapshot waits for GitHub's first answer (a snapshot without it has no queue) for at most
        # GITHUB_FIRST seconds, and never holds up a change: the notifications are read meanwhile, and the first one
        # starts it.
        first_by = time.monotonic() + GITHUB_FIRST
        live_due, live_last, beat = False, 0.0, time.monotonic() + BEAT
        push_due, push_next = False, 0.0
        while True:
            now = time.monotonic()
            if not self.started and (self.first_github.is_set() or now >= first_by):
                self.start()
            wait = min(beat, self.snapped + self.refresh_every(), now + POLL) - now
            if live_due:
                wait = min(wait, live_last + LIVE_EVERY - now)
            if push_due:
                wait = min(wait, push_next - now)
            if not self.started:
                wait = min(wait, 0.05)
            time.sleep(max(0.0, wait))
            loop_checked = False
            changes = files.read()
            with self.emit:
                self.running.poll(changes, Out.send, LIVE_EVERY)
            for kind, name in changes:
                if kind == 'state':
                    if name == 'loop.wake':
                        self.github_wake.set()
                        continue
                    if name == 'loop.json':
                        loop_checked = True
                        if self.check_loop(True):  # reads loop.json once; its snapshot follows when the run state did not ask
                            continue
                    if name in ('retried.jsonl', 'control.json') and self.started:
                        self.send_retried()  # before the snapshot, which can take long after a retry
                    if name == 'control.json' and self.started:
                        self.send_issues_now()
                    if STATE_FILES[name] == 'push' and self.started:
                        push_due = True
                    elif STATE_FILES[name] == 'kept':
                        # A publication or mode patch only asks for a read.
                        if self.started:
                            self.ask('kept')
                    elif self.started:
                        self.ask(STATE_FILES[name])
                    else:
                        self.start()  # the change goes now, in the first snapshot
                elif kind not in ('cards', 'proof'):  # the test map, its run, or another input (above)
                    if self.started:
                        self.ask('record')
                    else:
                        self.start()
                else:
                    if not self.started:
                        self.start()  # a running step's fields go now, in the live line right after the first snapshot
                    elif kind == 'proof' and ((kind, name) in files.seen) != (name in proofs):
                        self.ask('record')  # a proof run began or ended: the belt's step changes, which only a snapshot says
                    if kind == 'proof':
                        proofs = {n for k, n in files.seen if k == 'proof'}
                    live_due = True
            now = time.monotonic()
            beat_due = now >= beat
            if push_due and now >= push_next:
                push_due, push_next = False, now + PUSH_EVERY
                self.ask('kept')
            if not loop_checked:
                self.check_loop(beat_due)  # a loop whose process ended changes no file; on beat, ps checks pid reuse
            if live_due and now >= live_last + LIVE_EVERY:
                live_due, live_last = False, now
                self.send_live()
            if self.started and now >= self.snapped + self.refresh_every():
                self.snapped = now  # asked once: the snapshot thread sets it again when it begins
                self.ask('refresh')
            if beat_due:
                beat = now + BEAT
                Out.send('beat')


def main(argv):
    if len(argv) not in (5, 6):
        sys.exit('usage: watch.py <state folder> <cards folder> <main checkout> <host file> [<engine folder>]')
    state, cards, main, host = argv[1:5]
    if not os.path.isdir(state):
        sys.exit('conveyor: no state folder at %s' % state)
    cleanup(state)
    s = Stream(state, cards, main, host)
    Out.temps.add(s.github)
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, Out.end)
    try:
        s.run()
    except Exception as e:  # noqa: BLE001 -- said, never a silent end of the stream
        sys.stderr.write('conveyor: watch stopped: %s\n' % e)
        shutil.rmtree(s.github, ignore_errors=True)
        os._exit(1)


if __name__ == '__main__':
    main(sys.argv)
