# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: loopback peer-process lookup (lsof on macOS, /proc on Linux) used while
# Conveyor's managed userspace-networking tailscaled runs, failing closed when the peer cannot be identified.
import ipaddress
import os
import shutil
import subprocess
import sys

LSOF_PATHS = ('/usr/sbin/lsof', '/usr/bin/lsof')
LSOF_TIMEOUT = 2.0


def _host_os():
    env_os = os.environ.get('CONVEYOR_HOST_OS')
    if env_os:
        return env_os
    return 'Darwin' if sys.platform == 'darwin' else ('Linux' if sys.platform.startswith('linux') else sys.platform)


def find_lsof():
    found = shutil.which('lsof')
    if found:
        return found
    for path in LSOF_PATHS:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


def _norm_abs(path):
    return os.path.realpath(path) if isinstance(path, str) and path else ''


def _is_tailscaled_name(name):
    if not isinstance(name, str) or not name:
        return False
    base = os.path.basename(name).lower()
    return base == 'tailscaled' or base == 'tailscaled.bin'


def _norm_ip(raw):
    if not isinstance(raw, str):
        return None
    try:
        ip = ipaddress.ip_address(raw)
    except ValueError:
        return None
    return getattr(ip, 'ipv4_mapped', None) or ip


def _proc_ip_port(hex_addr, is_v6):
    ip_hex, sep, port_hex = hex_addr.partition(':')
    if not sep:
        return None, None
    try:
        port = int(port_hex, 16)
        raw = bytes.fromhex(ip_hex)
        if not is_v6 and len(raw) == 4:
            ip = ipaddress.IPv4Address(raw[::-1])
        elif is_v6 and len(raw) == 16:
            words = b''.join(raw[i:i + 4][::-1] for i in range(0, 16, 4))
            ip = ipaddress.IPv6Address(words)
            ip = getattr(ip, 'ipv4_mapped', None) or ip
        else:
            return None, None
    except ValueError:
        return None, None
    return ip, port


def _linux_find_socket_inode(peer_ip, peer_port, server_ip, server_port, proc_root='/proc'):
    """Find TCP ESTABLISHED socket inode matching client (peer -> server) in /proc/net/tcp{,6}."""
    want_peer = _norm_ip(peer_ip)
    want_srv = _norm_ip(server_ip)
    if want_peer is None or want_srv is None:
        return None
    inodes = set()
    for fname, is_v6 in (('tcp', False), ('tcp6', True)):
        path = os.path.join(proc_root, 'net', fname)
        try:
            with open(path, encoding='utf-8') as f:
                lines = f.readlines()[1:]
        except OSError:
            continue
        for line in lines:
            parts = line.split()
            if len(parts) < 10 or parts[3] != '01':
                continue
            lip, lport = _proc_ip_port(parts[1], is_v6)
            rip, rport = _proc_ip_port(parts[2], is_v6)
            if lip == want_peer and lport == int(peer_port) and rip == want_srv and rport == int(server_port):
                inodes.add(parts[9])
    if len(inodes) != 1:
        return None
    return next(iter(inodes))


def _linux_pid_is_tailscaled(pid_dir, managed_exe, managed_sock):
    try:
        with open(os.path.join(pid_dir, 'comm'), encoding='utf-8', errors='replace') as f:
            comm = f.read().strip()
        if _is_tailscaled_name(comm):
            return True
    except OSError:
        return None
    try:
        exe = os.readlink(os.path.join(pid_dir, 'exe'))
        if _is_tailscaled_name(exe) or (managed_exe and _norm_abs(exe) == managed_exe):
            return True
    except OSError:
        return None
    try:
        with open(os.path.join(pid_dir, 'cmdline'), 'rb') as f:
            args = [a.decode('utf-8', errors='replace') for a in f.read().split(b'\x00') if a]
    except OSError:
        return None
    if args and _is_tailscaled_name(args[0]):
        return True
    return bool(managed_sock and any(arg == f'--socket={managed_sock}' for arg in args))


def _identify_peer_linux(peer_ip, peer_port, server_ip, server_port, proc_root='/proc'):
    import dashboard_server_remote_install as _install
    inode = _linux_find_socket_inode(peer_ip, peer_port, server_ip, server_port, proc_root=proc_root)
    if not inode:
        return None
    target = f'socket:[{inode}]'
    pids = []
    try:
        entries = os.listdir(proc_root)
    except OSError:
        return None
    for name in entries:
        if not name.isascii() or not name.isdigit():
            continue
        fd_dir = os.path.join(proc_root, name, 'fd')
        try:
            fds = os.listdir(fd_dir)
        except OSError:
            continue
        for fd in fds:
            try:
                if os.readlink(os.path.join(fd_dir, fd)) == target:
                    pids.append(int(name))
                    break
            except OSError:
                continue
    if not pids:
        return None
    managed_exe = _install._managed_tailscaled_path()
    managed_sock = _install.ts_socket_path()
    for pid in pids:
        hit = _linux_pid_is_tailscaled(os.path.join(proc_root, str(pid)), managed_exe, managed_sock)
        if hit is None:
            return None
        if hit:
            return {'pids': pids, 'isTailscaled': True}
    return {'pids': pids, 'isTailscaled': False}


def _parse_lsof_endpoint(text):
    text = text.strip()
    if text.startswith('['):
        end = text.find(']')
        if end < 1 or end + 2 > len(text) or text[end + 1] != ':':
            return None, None
        host, port_s = text[1:end], text[end + 2:]
    else:
        host, sep, port_s = text.rpartition(':')
        if not sep:
            return None, None
    if not port_s.isascii() or not port_s.isdigit():
        return None, None
    ip = _norm_ip(host)
    return (ip, int(port_s)) if ip is not None else (None, None)


def _identify_peer_macos(peer_ip, peer_port, server_ip, server_port):
    want_peer = _norm_ip(peer_ip)
    want_srv = _norm_ip(server_ip)
    lsof = find_lsof()
    if not lsof or want_peer is None or want_srv is None:
        return None
    peer_arg = f'[{want_peer.compressed}]' if want_peer.version == 6 else want_peer.compressed
    try:
        proc = subprocess.run(
            [lsof, '-nP', f'-iTCP@{peer_arg}:{int(peer_port)}', '-sTCP:ESTABLISHED', '-F', 'pcn'],
            capture_output=True, text=True, timeout=LSOF_TIMEOUT, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0 or not proc.stdout.strip():
        return None
    cur_pid = None
    cur_cmd = ''
    matches = []
    for line in proc.stdout.splitlines():
        if not line:
            continue
        tag, val = line[0], line[1:]
        if tag == 'p' and val.isascii() and val.isdigit():
            cur_pid = int(val)
            cur_cmd = ''
        elif tag == 'c':
            cur_cmd = val
        elif tag == 'n' and '->' in val and cur_pid is not None:
            left, _, right = val.partition('->')
            lip, lport = _parse_lsof_endpoint(left)
            rip, rport = _parse_lsof_endpoint(right)
            if lip == want_peer and lport == int(peer_port) and rip == want_srv and rport == int(server_port):
                matches.append((cur_pid, cur_cmd))
    if not matches:
        return None
    for _pid, cmd in matches:
        if _is_tailscaled_name(cmd):
            return {'pids': [p for p, _ in matches], 'isTailscaled': True}
    return {'pids': [p for p, _ in matches], 'isTailscaled': False}


def identify_loopback_peer(peer_ip, peer_port, server_ip, server_port):
    """Identify the program that opened a loopback TCP connection. Returns {'pids', 'isTailscaled'} or None."""
    if _host_os() == 'Darwin':
        return _identify_peer_macos(peer_ip, peer_port, server_ip, server_port)
    return _identify_peer_linux(peer_ip, peer_port, server_ip, server_port)
