# SPDX-License-Identifier: Apache-2.0
"""What the pylib unit tests share of a call of the daemon (pylib/daemon.py), as the stdb_rpc client makes one: no
cases of its own. A test file imports it as pylib.tests.rpchelp."""
import socket
import struct


def frames(*fs):
    """The stdb_rpc frames (type, payload) as the client sends them: type byte, 4-byte big-endian length, payload."""
    return b"".join(t + struct.pack(">I", len(p)) + p for t, p in fs)


def rpc(daemon, *fs):
    """daemon.request()'s answer, in this process, to the call of frames fs sent on one end of a socket pair: (exit,
    stdout, stderr)."""
    a, b = socket.socketpair()
    with a:
        a.sendall(frames(*fs))
        daemon.request(b)
        got = b""
        while x := a.recv(1 << 16):
            got += x
    return answer(got)


def answer(got):
    """The answer in the bytes got, the frames the daemon sent (each 'O' and 'R' frame joined to the one before of its
    type): (exit, stdout, stderr)."""
    out = {b"O": b"", b"R": b"", b"X": b""}
    while got:
        n = struct.unpack(">I", got[1:5])[0]
        out[got[:1]] += got[5:5 + n]
        got = got[5 + n:]
    return struct.unpack(">I", out[b"X"])[0], out[b"O"].decode(), out[b"R"].decode()
