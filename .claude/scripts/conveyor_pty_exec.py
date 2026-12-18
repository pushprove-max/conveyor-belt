#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Preexec-free PTY launcher helper for the threaded Board server.

Usage: conveyor_pty_exec.py [--slave-fd <fd>] [--] <program> [arg ...]

Creates a new session (setsid), acquires the PTY slave fd as the controlling
terminal (TIOCSCTTY), binds stdin/stdout/stderr to it, restores default signal
dispositions, and execs <program> via os.execvp without using preexec_fn in the
multithreaded parent process.
"""
import errno
import fcntl
import os
import signal
import sys
import termios

USAGE = 'usage: conveyor_pty_exec.py [--slave-fd <fd>] [--] <program> [arg ...]'


def _parse_args(argv):
    slave_fd = 0
    seen_fd = False
    i = 0
    n = len(argv)
    while i < n:
        arg = argv[i]
        if arg == '--':
            i += 1
            break
        if arg == '--slave-fd':
            if seen_fd or i + 1 >= n:
                raise ValueError(USAGE)
            raw = argv[i + 1]
            if not (raw.isascii() and raw.isdigit()):
                raise ValueError(f'invalid --slave-fd: {raw}')
            slave_fd = int(raw)
            seen_fd = True
            i += 2
            continue
        if arg.startswith('-'):
            raise ValueError(USAGE)
        break
    cmd = argv[i:]
    if not cmd or not cmd[0]:
        raise ValueError(USAGE)
    return slave_fd, cmd


def _acquire_ctty(slave_fd):
    try:
        is_tty = os.isatty(slave_fd)
    except OSError:
        is_tty = False
    if not is_tty:
        raise ValueError(f'fd {slave_fd} is not a TTY')
    try:
        os.setsid()
    except OSError as e:
        if e.errno != errno.EPERM or os.getsid(0) != os.getpid():
            raise
    fcntl.ioctl(slave_fd, termios.TIOCSCTTY, 0)
    for fd in (0, 1, 2):
        if fd != slave_fd:
            os.dup2(slave_fd, fd)
    if slave_fd > 2:
        os.close(slave_fd)


def _restore_signals():
    for name in ('SIGPIPE', 'SIGXFSZ'):
        sig = getattr(signal, name, None)
        if sig is not None:
            signal.signal(sig, signal.SIG_DFL)


def main(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    try:
        slave_fd, cmd = _parse_args(args)
    except ValueError as e:
        sys.stderr.write(f'conveyor_pty_exec: {e}\n')
        sys.stderr.flush()
        return 2
    try:
        _acquire_ctty(slave_fd)
    except ValueError as e:
        sys.stderr.write(f'conveyor_pty_exec: {e}\n')
        sys.stderr.flush()
        return 2
    except OSError as e:
        sys.stderr.write(f'conveyor_pty_exec: cannot set controlling terminal: {e.strerror or e}\n')
        sys.stderr.flush()
        return 1
    _restore_signals()
    try:
        os.execvp(cmd[0], cmd)
    except OSError as e:
        sys.stderr.write(f'conveyor_pty_exec: cannot exec {cmd[0]}: {e.strerror or e}\n')
        sys.stderr.flush()
        return 127 if e.errno in (errno.ENOENT, errno.ENOTDIR) else 126


if __name__ == '__main__':
    raise SystemExit(main())
