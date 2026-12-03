# SPDX-License-Identifier: Apache-2.0
"""Copies files of a checkout into a folder of the caller's own without following a link (testowners(),
lib/testfiles.sh).

  nofollow.py <checkout> <folder>

stdin: the paths, each relative to the checkout and ended by a NUL. Each path part is opened from the folder above it
with O_NOFOLLOW, so a link, or a file below one, is not copied, and the open that refuses a link is the same open that
reads the file: no check comes first that a link put in place afterwards could pass. A path with an empty, . or ..
part is not copied, nor is a file that is not a regular file (a FIFO is opened with O_NONBLOCK, so it does not block).
stdout: the paths copied, each ended by a NUL, in the order given.
"""
import os
import stat
import sys

NO = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK


def read(top, path):
    """The text of path below the folder open as top, or None when a part is a link, is missing or is not a regular file."""
    parts, fds = path.split(b"/"), []
    if any(p in (b"", b".", b"..") for p in parts):
        return None
    try:
        for p in parts[:-1]:
            fds.append(os.open(p, NO | os.O_DIRECTORY, dir_fd=fds[-1] if fds else top))
        fds.append(os.open(parts[-1], NO, dir_fd=fds[-1] if fds else top))
        if not stat.S_ISREG(os.fstat(fds[-1]).st_mode):
            return None
        with os.fdopen(os.dup(fds[-1]), "rb") as f:
            return f.read()
    except OSError:
        return None
    finally:
        for fd in fds:
            os.close(fd)


def main():
    top, out = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY), os.fsencode(sys.argv[2])
    for path in sys.stdin.buffer.read().split(b"\0"):
        text = read(top, path)
        if text is None:
            continue
        to = os.path.join(out, path)
        os.makedirs(os.path.dirname(to), exist_ok=True)
        with open(to, "wb") as f:
            f.write(text)
        sys.stdout.buffer.write(path + b"\0")


if __name__ == "__main__":  # the engine runs it as __main__ (PYMOD, lib/records.sh); tools/uncovered.py imports read()
    main()
