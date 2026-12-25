# SPDX-License-Identifier: Apache-2.0
"""Hand the broker one private stream per ask, even when callers share a shell."""
import os
import socket
import subprocess
import sys
import threading


def ask():
    client, server = socket.socketpair()
    with socket.socket(fileno=int(os.environ["CONVEYOR_ASK_FD"])) as channel, server:
        socket.send_fds(channel, [b"?"], [server.fileno()])
    with client:
        client.sendall(sys.stdin.buffer.read())
        client.shutdown(socket.SHUT_WR)
        with client.makefile("rb") as reply:
            answer = reply.readline()
            if not answer:
                sys.exit("research-ask: the broker gave no answer")
            sys.stdout.buffer.write(answer)


def serve(stream):
    with stream:
        subprocess.run(["bash", os.path.join(os.path.dirname(__file__), "research-ask"), "--serve-one"],
                       stdin=stream, stdout=stream, check=True)


def launch(top, command):
    channel, broker = socket.socketpair()
    if os.fork():
        broker.close()
        channel.set_inheritable(True)
        os.environ["CONVEYOR_ASK_FD"] = str(channel.fileno())
        os.execvp(command[0], command)
    channel.close()
    os.chdir(top)
    os.close(6)
    os.close(7)
    with open(os.devnull, "r+b") as null:
        os.dup2(null.fileno(), 0)
        os.dup2(null.fileno(), 1)
        os.dup2(null.fileno(), 2)
    with broker:
        while True:
            data, fds, flags, _ = socket.recv_fds(broker, 1, 1)
            if not data:
                return
            if data != b"?" or flags & socket.MSG_CTRUNC or len(fds) != 1:
                sys.exit("research-ask: invalid stream request")
            stream = socket.socket(fileno=fds[0])
            if stream.family != socket.AF_UNIX or stream.type != socket.SOCK_STREAM:
                sys.exit("research-ask: expected a local stream")
            threading.Thread(target=serve, args=(stream,)).start()


if sys.argv[1] == "ask":
    ask()
else:
    launch(sys.argv[2], sys.argv[3:])
