# SPDX-License-Identifier: Apache-2.0
# Run a command on a PTY via Python stdlib pty/select (no sleeps), answering matching prompts. It ends with 124 after
# 30 seconds with no output, as at a prompt with no answer: a whole setup can take longer than that on a busy machine.
pty_run() {
  python3 - "$@" <<'PY'
import json, os, pty, select, subprocess, sys, time
cwd, mode, pairs = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
mfd, sfd = pty.openpty()
ifd = sfd if mode == "pty" else os.open(os.devnull, os.O_RDONLY)
p = subprocess.Popen(sys.argv[4:], cwd=cwd, stdin=ifd, stdout=sfd, stderr=sfd, close_fds=True)
os.close(sfd)
if mode != "pty": os.close(ifd)
buf = pend = b""
idx, end, eof = 0, time.monotonic() + 30.0, False
while True:
    rem = end - time.monotonic()
    if rem <= 0:
        p.kill(); p.wait()
        sys.stderr.write("pty_run timed out\n" + buf.decode("utf-8", "replace"))
        sys.exit(124)
    r, _, _ = select.select([mfd], [], [], min(rem, 1.0))
    if not r:
        if p.poll() is not None: break
        continue
    try: chunk = os.read(mfd, 4096)
    except OSError: break
    if not chunk: break
    buf += chunk; pend += chunk
    end = time.monotonic() + 30.0
    while mode == "pty" and idx < len(pairs):
        needle, reply = pairs[idx]
        if needle.encode() not in pend: break
        if reply is None:
            if not eof: os.write(mfd, b"\x04"); eof = True
            idx = len(pairs)
        else:
            os.write(mfd, (reply + "\n").encode()); idx += 1
        pend = b""
os.close(mfd)
rc = p.wait()
sys.stdout.write(buf.decode("utf-8", "replace"))
sys.exit(rc)
PY
}
