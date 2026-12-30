# SPDX-License-Identifier: Apache-2.0
"""Kept-snapshot timeout cleanup and pending-times writers for watch.py."""
import fcntl
import json
import os
import re
import subprocess
import sys
import threading
import time

HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')  # the engine folder: pylib's parent
SNAPSHOT_LIMIT = 120  # bounds the read, including a first build with no kept view

# Include counts and run flags left by older writers.
SNAP_TEMP = re.compile(r'snapshot(?:\.live)?\.json\.(?:records\.|map\.|runs\.)?([0-9]+)')


def iso(t=None):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() if t is None else t))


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
PENDING_ADD = ('import sys; sys.stdin.buffer.read(); sys.path.insert(0, sys.argv[1]); from pylib.watchsnap import pending_add; '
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
