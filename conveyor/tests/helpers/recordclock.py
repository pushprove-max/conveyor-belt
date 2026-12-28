# SPDX-License-Identifier: Apache-2.0
"""Inserted before runpy in the pick fixture. Advance both clocks without delaying the pick."""
import itertools
import os
import sys
import threading

if sys.argv[1] == "pylib.daemon":
    from pylib import daemon, recordserver

    case = os.environ["RECORD_CASE"]
    if case == "stuck":
        daemon.IDLE = 2
    if sys.argv[2] == "--ask":
        if case == "busy" and sys.argv[5] in ("upnext", "revive"):
            now = 0
            frame = daemon.frame

            def timed_frame(*args):
                global now
                kind, data = frame(*args)
                if kind == b"H":
                    now += 5
                if kind == b"X":
                    assert now >= 40, f"only {now} seconds of progress"
                return kind, data

            daemon.frame = timed_frame
            daemon.monotonic = lambda: now
        sys.exit(daemon.ask(*sys.argv[3:]))

    read = recordserver.read

    def slow_read(folder, cache, source):
        if source == "ended":
            print("reading ended", file=sys.stderr)
            if case == "killed":
                os.kill(os.getpid(), 9)
            threading.Event().wait()
        return read(folder, cache, source)

    if case == "busy":
        daemon.monotonic = itertools.count(0, 5).__next__
        queued = threading.Event()

        def picking(folder, cache, source):
            if source == "ended":
                # Observe revive queueing before each five-second unit of archive work.
                turn = daemon.REQ.turn
                wait = turn.wait

                def waiting():
                    queued.set()
                    return wait()

                turn.wait = waiting
                with open(os.path.join(os.environ["STUB"], "picking"), "w") as pipe:
                    print("ready", file=pipe)
                for _ in range(8):
                    assert queued.wait(10), "revive did not queue behind upnext"
                    queued.clear()
                    recordserver.progress()
                turn.wait = wait
                recordserver.read = read
            return read(folder, cache, source)

        recordserver.read = picking
    else:
        recordserver.read = slow_read
    sys.exit(daemon.serve(sys.argv[3], int(sys.argv[4]), sys.argv[5:]))
