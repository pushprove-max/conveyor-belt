# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) right before dashboard_server_term_ws.py,
# not a module of its own: active WebSocket PTY attachment tracking, wake pipe, and eviction ranking.
import os
import threading
import time

TERM_ATTACH_LOCK = threading.Lock()
TERM_ATTACHMENTS = set()
TERM_WS_SHUTTING_DOWN = False
TERM_WS_SHUTDOWN_DRAIN = 1.4  # close-frame flush budget on SIGTERM (headroom under 2 s exit limit)
TERM_WS_SHUTDOWN_EXIT = 1.6   # total wait budget on SIGTERM before closing the server and exiting
_TERM_ATTACH_SEQ = 0


class _TermAttachment:
    """Tracked active WebSocket PTY attachment with staleness metadata and immediate eviction wake pipe."""

    def __init__(self, session_id, user, seq):
        now = time.monotonic()
        self.session_id = session_id
        self.user = user
        self.seq = seq
        self.created_at = now
        self.last_activity = now
        self.stall_since = None
        self.disconnected = False
        self.evicting = False
        self.evicted = threading.Event()
        self.shutdown = threading.Event()
        self.shutdown_deadline = None
        self.released = threading.Event()
        self._wake_lock = threading.Lock()
        self.wake_r = -1
        self.wake_w = -1

    def touch(self):
        self.last_activity = time.monotonic()

    def attach_wake_pipe(self):
        """Create and return the nonblocking read fd used to wake selector.select()."""
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        with self._wake_lock:
            if self.evicted.is_set() or self.shutdown.is_set():
                close_now = True
            else:
                self.wake_r = r_fd
                self.wake_w = w_fd
                close_now = False
        if close_now:
            os.close(r_fd)
            os.close(w_fd)
            return -1
        return r_fd

    def wake(self):
        """Wake the pump's selector.select() loop immediately."""
        with self._wake_lock:
            if self.wake_w >= 0:
                try:
                    os.write(self.wake_w, b'1')
                except (BlockingIOError, OSError):
                    pass

    def trigger_evict(self):
        """Mark this attachment evicted and wake its selector loop immediately."""
        self.evicted.set()
        self.wake()

    def trigger_shutdown(self, deadline):
        """Mark this attachment for server-restart close (1012) and wake its selector loop immediately."""
        self.shutdown_deadline = deadline
        self.shutdown.set()
        self.wake()

    def close_wake_pipe(self):
        """Close the wake pipe fds once (idempotent)."""
        with self._wake_lock:
            r_fd, w_fd = self.wake_r, self.wake_w
            self.wake_r = -1
            self.wake_w = -1
        for fd in (r_fd, w_fd):
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass


def _term_evict_rank(att):
    """Order attachment candidates for eviction: disconnected first, then longest-stalled, then stalest/oldest."""
    if att.disconnected:
        return (0, att.last_activity, att.created_at, att.seq)
    if att.stall_since is not None:
        return (1, att.stall_since, att.created_at, att.seq)
    return (2, att.last_activity, att.created_at, att.seq)


def term_attached_session_ids():
    """Return session IDs with an active non-evicting WebSocket attachment."""
    with TERM_ATTACH_LOCK:
        return frozenset(att.session_id for att in TERM_ATTACHMENTS if not att.evicting)


def term_ws_begin_shutdown(deadline):
    """Refuse new WS slots, trigger close 1012 on every active slot, and return the active slot snapshot."""
    global TERM_WS_SHUTTING_DOWN
    with TERM_ATTACH_LOCK:
        TERM_WS_SHUTTING_DOWN = True
        active = list(TERM_ATTACHMENTS)
        for att in active:
            att.evicting = True
    for att in active:
        att.trigger_shutdown(deadline)
    return active


def term_ws_wait_drained(slots, deadline):
    """Wait until every slot in slots releases, bounded by monotonic deadline."""
    for att in slots:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not att.released.wait(timeout=remaining):
            return False
    return True
