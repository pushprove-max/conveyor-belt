# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_remote.py: isolation probe over `tailscale nc` for the userspace-networking
# managed Tailscale daemon, TLS certificate error classification, and bounded certificate wait loop.
import http.client
import ipaddress
import os
import select
import socket
import ssl
import subprocess
import threading
import time

CERT_RETRY_SECONDS = 5.0
CERT_WAIT_SECONDS = 120.0
CERT_WAIT_DETAIL = 'Getting the certificate from Tailscale'
CERT_PENDING_MSG = CERT_WAIT_DETAIL
CERT_TIMEOUT_MSG = 'Tailscale did not provide an HTTPS certificate in time.'
WRONG_HOST_MSG = "The HTTPS certificate did not match this computer's Tailscale name."
UNTRUSTED_CERT_MSG = 'The HTTPS certificate is not trusted by this computer.'
MISSING_IP_MSG = "Tailscale did not report this computer's Tailscale address."
CONN_REFUSED_MSG = 'Tailscale could not reach the Board over HTTPS.'
CONN_TIMEOUT_MSG = 'The check over Tailscale timed out.'
CONN_FAILED_MSG = 'Could not connect to the Board through Tailscale.'
READ_FAILED_MSG = 'Could not read the HTTPS response from the Board.'
SERVE_OFF_FAILED_NOTE = 'Could not turn Tailscale Serve off afterward.'

_CERT_PENDING_SSL_MARKERS = (
    'internal error',
    'unrecognized name',
    'handshake failure',
    'unexpected eof',
    'eof occurred',
    'no certificate',
)
_CERT_PENDING_REASON_MARKERS = (
    *_CERT_PENDING_SSL_MARKERS,
    'getting the certificate',
    'certificate is not ready',
    'cert not ready',
    'handshake timeout',
    'waiting for tailscale https certificate',
)
_WRONG_HOST_MARKERS = (
    'hostname mismatch',
    "doesn't match",
    'ip address mismatch',
)
_BRIDGE_BUFFER_MAX = 65536
_STDERR_MAX = 4096
_POLL_SLICE_SECONDS = 0.1
_WAIT_SLICE_SECONDS = 0.2


def pick_tailscale_ip(self_obj, data):
    """Return the first valid Tailscale IP (preferring IPv4) from `tailscale status --json`, or None."""
    raw = self_obj.get('TailscaleIPs') if isinstance(self_obj, dict) else None
    if not isinstance(raw, list) and isinstance(data, dict):
        raw = data.get('TailscaleIPs')
    if not isinstance(raw, list):
        return None
    first_v6 = None
    for item in raw:
        if not isinstance(item, str):
            continue
        try:
            addr = ipaddress.ip_address(item.strip())
        except ValueError:
            continue
        if addr.version == 4:
            return str(addr)
        if first_v6 is None:
            first_v6 = str(addr)
    return first_v6


def is_cert_pending_reason(reason):
    if not isinstance(reason, str):
        return False
    low = reason.lower()
    if low == CERT_PENDING_MSG.lower():
        return True
    return any(m in low for m in _CERT_PENDING_REASON_MARKERS)


def _stopped_kind(cancel_event, stop_event):
    if cancel_event is not None and cancel_event.is_set():
        return 'cancelled'
    if stop_event is not None and stop_event.is_set():
        return 'stopped'
    return None


def _classify_nc_exit(stderr_buf):
    text = bytes(stderr_buf).decode('utf-8', errors='replace').lower()
    if 'refused' in text:
        return CONN_REFUSED_MSG
    return CONN_FAILED_MSG


def _classify_cert_verify_error(exc):
    msg = str(exc).lower()
    if any(m in msg for m in _WRONG_HOST_MARKERS):
        return WRONG_HOST_MSG
    return UNTRUSTED_CERT_MSG


def _nc_bridge(proc, bridge_sock, stop_evt, stderr_buf, cancel_event=None, shutdown_event=None):
    """Pump bytes between bridge_sock and proc stdin/stdout while draining stderr."""
    sin, sout, serr = proc.stdin, proc.stdout, proc.stderr
    sock_fd = bridge_sock.fileno()
    in_fd = sin.fileno() if sin is not None else None
    out_fd = sout.fileno() if sout is not None else None
    err_fd = serr.fileno() if serr is not None else None
    for fd in (sock_fd, in_fd, out_fd, err_fd):
        if fd is not None:
            os.set_blocking(fd, False)
    to_proc = bytearray()
    to_sock = bytearray()
    sock_eof = False
    proc_eof = False
    err_eof = err_fd is None
    sock_wr_shut = False
    in_closed = in_fd is None
    try:
        while not stop_evt.is_set():
            if _stopped_kind(cancel_event, shutdown_event):
                try:
                    bridge_sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                break
            rlist = []
            wlist = []
            if not sock_eof and len(to_proc) < _BRIDGE_BUFFER_MAX:
                rlist.append(sock_fd)
            if not proc_eof and len(to_sock) < _BRIDGE_BUFFER_MAX:
                rlist.append(out_fd)
            if not err_eof:
                rlist.append(err_fd)
            if not in_closed and to_proc:
                wlist.append(in_fd)
            if not sock_wr_shut and to_sock:
                wlist.append(sock_fd)
            if proc_eof and sock_eof and err_eof and not to_proc and not to_sock:
                break
            if not rlist and not wlist:
                break
            try:
                readable, writable, _ = select.select(rlist, wlist, [], _POLL_SLICE_SECONDS)
            except (OSError, ValueError):
                break
            if stop_evt.is_set():
                break
            if sock_fd in readable:
                try:
                    chunk = os.read(sock_fd, 16384)
                    if chunk:
                        to_proc.extend(chunk)
                    else:
                        sock_eof = True
                except BlockingIOError:
                    pass
                except OSError:
                    sock_eof = True
            if out_fd in readable:
                try:
                    chunk = os.read(out_fd, 16384)
                    if chunk:
                        to_sock.extend(chunk)
                    else:
                        proc_eof = True
                except BlockingIOError:
                    pass
                except OSError:
                    proc_eof = True
            if err_fd in readable:
                try:
                    chunk = os.read(err_fd, _STDERR_MAX)
                    if chunk:
                        room = _STDERR_MAX - len(stderr_buf)
                        if room > 0:
                            stderr_buf.extend(chunk[:room])
                    else:
                        err_eof = True
                except BlockingIOError:
                    pass
                except OSError:
                    err_eof = True
            if in_fd in writable and to_proc:
                try:
                    n = os.write(in_fd, to_proc)
                    del to_proc[:n]
                except BlockingIOError:
                    pass
                except OSError:
                    in_closed = True
                    to_proc.clear()
            if sock_fd in writable and to_sock:
                try:
                    n = os.write(sock_fd, to_sock)
                    del to_sock[:n]
                except BlockingIOError:
                    pass
                except OSError:
                    sock_wr_shut = True
                    to_sock.clear()
            if sock_eof and not to_proc and not in_closed:
                in_closed = True
                try:
                    sin.close()
                except OSError:
                    pass
            if proc_eof and not to_sock and not sock_wr_shut:
                sock_wr_shut = True
                try:
                    bridge_sock.shutdown(socket.SHUT_WR)
                except OSError:
                    pass
    finally:
        if not sock_wr_shut:
            try:
                bridge_sock.shutdown(socket.SHUT_WR)
            except OSError:
                pass


def _nc_failed_after_exit(proc, bridge, stderr_buf):
    if proc is None:
        return None
    if proc.poll() is None:
        try:
            proc.wait(timeout=0.2)
        except subprocess.TimeoutExpired:
            return None
    if proc.returncode not in (None, 0):
        if bridge is not None:
            bridge.join(timeout=0.2)
        return _classify_nc_exit(stderr_buf)
    return None


def probe_via_nc(fqdn, port, board_port, ts_path, base_args, target_ip, timeout=10,
                 cancel_event=None, stop_event=None):
    """Probe forged-Host GET /me over `tailscale nc <target_ip> <port>` with full TLS verification.
    Returns ('status', http_code), ('error', plain_message), ('cancelled', ''), or ('stopped', '')."""
    import dashboard_server_remote_install as _install
    try:
        ip_text = str(ipaddress.ip_address(target_ip.strip())) if isinstance(target_ip, str) else None
    except ValueError:
        ip_text = None
    if not ip_text:
        return 'error', MISSING_IP_MSG

    stopped = _stopped_kind(cancel_event, stop_event)
    if stopped:
        return stopped, ''

    proc = None
    client_sock = None
    bridge_sock = None
    tls_sock = None
    conn = None
    bridge = None
    stop_evt = threading.Event()
    stderr_buf = bytearray()
    argv = [ts_path, *(base_args or []), 'nc', ip_text, str(int(port))]
    try:
        client_sock, bridge_sock = socket.socketpair()
        client_sock.settimeout(timeout)
        proc = subprocess.Popen(
            argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
            start_new_session=True,
        )
        bridge = threading.Thread(
            target=_nc_bridge,
            args=(proc, bridge_sock, stop_evt, stderr_buf, cancel_event, stop_event),
            daemon=True,
        )
        bridge.start()

        try:
            ctx = ssl.create_default_context()
            tls_sock = ctx.wrap_socket(client_sock, server_hostname=fqdn)
            client_sock = None
        except ssl.SSLCertVerificationError as e:
            return 'error', _classify_cert_verify_error(e)
        except (ssl.SSLEOFError, ssl.SSLZeroReturnError, ConnectionResetError, BrokenPipeError, TimeoutError):
            stopped = _stopped_kind(cancel_event, stop_event)
            if stopped:
                return stopped, ''
            nc_err = _nc_failed_after_exit(proc, bridge, stderr_buf)
            return 'error', nc_err or CERT_PENDING_MSG
        except ssl.SSLError as e:
            stopped = _stopped_kind(cancel_event, stop_event)
            if stopped:
                return stopped, ''
            nc_err = _nc_failed_after_exit(proc, bridge, stderr_buf)
            if nc_err:
                return 'error', nc_err
            msg = str(e).lower()
            if any(m in msg for m in _CERT_PENDING_SSL_MARKERS):
                return 'error', CERT_PENDING_MSG
            return 'error', CONN_FAILED_MSG
        except OSError:
            stopped = _stopped_kind(cancel_event, stop_event)
            if stopped:
                return stopped, ''
            nc_err = _nc_failed_after_exit(proc, bridge, stderr_buf)
            return 'error', nc_err or CONN_FAILED_MSG

        try:
            conn = http.client.HTTPConnection(fqdn, int(port), timeout=timeout)
            conn.sock = tls_sock
            tls_sock = None
            conn.putrequest('GET', '/me', skip_host=True, skip_accept_encoding=True)
            conn.putheader('Host', f'localhost:{int(board_port)}')
            conn.putheader('Connection', 'X-Forwarded-Host, X-Forwarded-For')
            conn.endheaders()
            resp = conn.getresponse()
            resp.read()
            return 'status', resp.status
        except TimeoutError:
            stopped = _stopped_kind(cancel_event, stop_event)
            if stopped:
                return stopped, ''
            return 'error', CONN_TIMEOUT_MSG
        except (OSError, ssl.SSLError, http.client.HTTPException):
            stopped = _stopped_kind(cancel_event, stop_event)
            if stopped:
                return stopped, ''
            return 'error', READ_FAILED_MSG
    except OSError:
        return 'error', CONN_FAILED_MSG
    finally:
        stop_evt.set()
        if conn is not None:
            try:
                conn.close()
            except OSError:
                pass
        elif tls_sock is not None:
            try:
                tls_sock.close()
            except OSError:
                pass
        elif client_sock is not None:
            try:
                client_sock.close()
            except OSError:
                pass
        if proc is not None:
            _install._terminate_proc(proc, grace=1.0)
        if bridge is not None:
            bridge.join(timeout=1.0)
        if bridge_sock is not None:
            try:
                bridge_sock.close()
            except OSError:
                pass
        if proc is not None:
            for pipe in (proc.stdin, proc.stdout, proc.stderr):
                if pipe is not None:
                    try:
                        pipe.close()
                    except OSError:
                        pass


def _wait_interruptible(delay, cancel_event, stop_event):
    end = time.monotonic() + delay
    while True:
        stopped = _stopped_kind(cancel_event, stop_event)
        if stopped:
            return stopped
        left = end - time.monotonic()
        if left <= 0:
            return None
        step = min(_WAIT_SLICE_SECONDS, left)
        if cancel_event is not None:
            if cancel_event.wait(step):
                return 'cancelled'
        else:
            time.sleep(step)


def probe_with_wait(probe_fn, fqdn, port, board_port, *, ts_path, base_args, target_ip,
                    timeout=10, retry_seconds=None, wait_seconds=None,
                    on_wait=None, cancel_event=None, stop_event=None):
    """Retry cert-pending isolation probe errors every retry_seconds up to wait_seconds."""
    retry_s = CERT_RETRY_SECONDS if retry_seconds is None else retry_seconds
    wait_s = CERT_WAIT_SECONDS if wait_seconds is None else wait_seconds
    deadline = time.monotonic() + wait_s
    notified = False
    while True:
        stopped = _stopped_kind(cancel_event, stop_event)
        if stopped:
            return stopped, ''
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return 'error', CERT_TIMEOUT_MSG
        try_timeout = max(0.05, min(timeout, remaining))
        kind, result = probe_fn(
            fqdn, port, board_port, timeout=try_timeout,
            ts_path=ts_path, base_args=base_args, target_ip=target_ip,
            cancel_event=cancel_event, stop_event=stop_event,
        )
        stopped = _stopped_kind(cancel_event, stop_event)
        if stopped:
            return stopped, ''
        if kind in ('status', 'cancelled', 'stopped'):
            return kind, result
        if not is_cert_pending_reason(result):
            return 'error', result
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return 'error', CERT_TIMEOUT_MSG
        if not notified and on_wait is not None:
            notified = True
            on_wait()
        stopped = _wait_interruptible(min(retry_s, remaining), cancel_event, stop_event)
        if stopped:
            return stopped, ''
