# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: safe OpenSSH ControlMaster socket setup, stale-master teardown and host_argv() for
# interactive Board-to-host SSH calls.
import os
import re
import selectors
import shlex
import stat
import subprocess
import time

SSH_MUX_RE = re.compile(r'^[A-Za-z0-9/._-]+$')
SSH_MUX_MAX = 45  # /%C (41) + OpenSSH temp suffix (17) + 45 = 103 < 104-byte Unix socket limit (macOS/Linux)
SSH_MUX_FALLBACK = '/tmp'


def ssh_mux_dir(*, terminal_poll=False):
    """A private 0700 folder owned by this user for OpenSSH ControlMaster sockets, else None (fallback to plain ssh).
    Checks XDG_CACHE_HOME (or ~/.cache)/conveyor/board-ssh, then <SSH_MUX_FALLBACK>/conveyor-board-ssh-<uid>.
    Terminal polls use term-poll in place of board-ssh. Rejects
    non-absolute paths, unsafe characters (spaces, %, $, etc.), '..' segments, paths over SSH_MUX_MAX bytes, symlinks
    and directories owned by another user."""
    uid = os.getuid()
    cache = (os.environ.get('XDG_CACHE_HOME') or (os.path.join(os.environ['HOME'], '.cache') if os.environ.get('HOME') else '')).rstrip('/')
    name = 'term-poll' if terminal_poll else 'board-ssh'
    candidates = ([os.path.join(cache, 'conveyor', name)] if cache else []) + [
        os.path.join(SSH_MUX_FALLBACK, f'conveyor-{name}-{uid}')]
    for sockd in candidates:
        if not sockd.startswith('/') or len(sockd) > SSH_MUX_MAX or not SSH_MUX_RE.match(sockd) or '..' in sockd.split('/'):
            continue
        try:
            if os.path.islink(sockd):
                continue
            parent = os.path.dirname(sockd)
            if parent and parent != '/':
                os.makedirs(parent, mode=0o700, exist_ok=True)
            try:
                os.mkdir(sockd, 0o700)
            except FileExistsError:
                pass
            fd = os.open(sockd, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            try:
                st = os.fstat(fd)
                if not stat.S_ISDIR(st.st_mode) or st.st_uid != uid:
                    continue
                os.fchmod(fd, 0o700)
            finally:
                os.close(fd)
        except OSError:
            continue
        return sockd
    return None


def _ssh_control_path(argv):
    """The ControlPath value from a muxed ssh argv, else None."""
    if not argv or argv[0] != 'ssh' or len(argv) < 3:
        return None
    for i in range(1, len(argv) - 2):
        if argv[i] == '-o' and argv[i + 1].startswith('ControlPath='):
            cp = argv[i + 1][len('ControlPath='):]
            return cp if cp and cp != 'none' else None
    return None


def _ssh_mux_live(base, target, sp, env):
    """Whether a ControlMaster at base is absent (False -> no exit needed) or healthy (True -> keep); None means
    wedged and ready for -O exit."""
    try:
        chk = sp.run(base + ['-O', 'check', target], stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL, timeout=2, env=env)
        if chk.returncode != 0:
            return False
        live = sp.run(base + [target, 'true'], stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL, timeout=2, env=env)
        return True if live.returncode == 0 else None
    except sp.TimeoutExpired:
        return None


def ssh_mux_clear(argv, probe=False, env=None):
    """Best-effort teardown of a broken or wedged OpenSSH ControlMaster after a failed (exit 255) or timed-out muxed
    ssh call; never replays the command. When probe is True (after a command timeout), tears down the master only if it
    answers -O check (or times out on -O check) yet fails a bounded 2 s liveness probe, leaving a healthy shared master
    intact."""
    cp = _ssh_control_path(argv)
    if not cp:
        return
    sp = subprocess
    try:
        with os.scandir(os.path.dirname(cp)) as entries:
            if not any(entries):
                return
    except OSError:
        return
    target = argv[-2]
    base = ['ssh', '-o', 'BatchMode=yes', '-o', f'ControlPath={cp}']
    try:
        if probe and _ssh_mux_live(base, target, sp, env) is not None:
            return
        sp.run(base + ['-O', 'exit', target], stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL, timeout=2, env=env)
    except (sp.SubprocessError, OSError):
        pass


def ssh_mux_options(sockd):
    return ['-o', 'ControlMaster=auto', '-o', 'ControlPersist=60', '-o', f'ControlPath={sockd}/%C']


def answer_first_line(p, stdin, timeout, reply):
    """Write stdin to the process p and give its first output line to reply(). Returns (that line, the rest of its input
    from reply(), the rest of the timeout). Raises TimeoutExpired when no line comes in time."""
    end = time.monotonic() + timeout
    try:
        p.stdin.write(stdin)
        p.stdin.flush()
    except BrokenPipeError:
        pass  # it ended early, as communicate() also allows: its exit status and error output say why
    with selectors.DefaultSelector() as sel:
        sel.register(p.stdout, selectors.EVENT_READ)
        if not sel.select(timeout):
            try:
                p.stdin.close()
            except BrokenPipeError:
                pass
            p.stdin = None  # a later communicate() would flush the closed file
            raise subprocess.TimeoutExpired(p.args, timeout)
    line = p.stdout.readline()
    return line, reply(line), max(end - time.monotonic(), 0)


def host_argv(target, script):
    """The command that runs script on the Conveyor host: by bash here on one machine (no target), else over ssh to
    target (conveyor_host()), reusing a ControlMaster connection when a safe private socket folder is available."""
    if target is None:
        return ['bash', '-c', script]
    argv = ['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=3']
    sockd = ssh_mux_dir()
    if sockd is not None:
        argv += ssh_mux_options(sockd)
    return argv + [target, 'bash -c ' + shlex.quote(script)]
