# SPDX-License-Identifier: Apache-2.0
"""archive.py <state.md> -- the Foreman's saved state kept small with no hand trim (foreman.sh start and each stop, stop.sh state, run it).

Every item whose line starts `- DONE` (or starts `- ` and ends ` - DONE`), with its indented continuation lines, is appended to
state-archive-<YYYY-MM-DD>.md beside state.md under one timestamp line, then state.md is swapped in one step with a
temp file of the rest (renameat2 RENAME_EXCHANGE on Linux, renamex_np RENAME_SWAP on macOS). The archive is written
first, and it and its folder are synced to disk (F_FULLFSYNC on macOS); a failed sync fails the run with state.md
left as it is: a kill between the two repeats an item, never loses one, and state.md is never absent.
Writers take no lock. The temp file is written as .state.md.writing.*,
then renamed .state.md.archiving.<hash of the rest>.<hash of what was read>.<random> for the swap; once swapped, it
is renamed .state.md.before-archive.<hash of what it holds>.<random>. If state.md no longer holds what was read, it
is swapped back and the run fails, so the next run archives again. Every run checks both later names and fails
naming one whose content matches no hash in its name. This catches writes through a descriptor opened before the
swap while the copy is still there. Only its own run ever renames an .archiving file, and no run deletes one:
deleting by name could remove the file another run had just swapped in.
On Linux a run deletes a matching .before-archive file only under a write lease. The kernel grants it only when
no other descriptor is open and holds back new opens until the delete. On macOS there is no lease. A run deletes
a matching copy only if its last status change (including the rename) was more than seven days ago.
"""
import ctypes
import fcntl
import hashlib
import os
import sys
import tempfile
import time

# The engine's shared drive sync (pylib/tables.py), from the conveyor folder above this one.
sys.path.append(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
from pylib.tables import syncerror

path = sys.argv[1]
folder = os.path.dirname(os.path.abspath(path))
KEPT = ".state.md.before-archive."
SWAPPING = ".state.md.archiving."
WRITING = ".state.md.writing."
MAC_RETENTION = 7 * 86400
def read(name):
    with open(name, "rb") as f:
        return f.read()
def digest(body):
    return hashlib.sha256(body).hexdigest()[:16]
def kept_as(body):
    return KEPT + digest(body) + "."
for name in sorted(os.listdir(folder)):
    if name.startswith(SWAPPING):
        held = os.path.join(folder, name)
        try:
            body = read(held)
        except FileNotFoundError:
            continue
        if digest(body) not in name[len(SWAPPING):].split(".")[:2]:
            sys.exit(f"{held} was written while an archive run had it as state.md: once no archive run is going, copy what it holds into state.md, then delete it")
    elif name.startswith(KEPT):
        held = os.path.join(folder, name)
        fd = os.open(held, os.O_RDONLY)
        try:
            if sys.platform == "darwin":
                remove = os.fstat(fd).st_ctime < time.time() - MAC_RETENTION
            else:
                try:
                    fcntl.fcntl(fd, fcntl.F_SETLEASE, fcntl.F_WRLCK)
                    remove = True
                except (AttributeError, OSError):
                    remove = False
            with os.fdopen(os.dup(fd), "rb") as f:
                body = f.read()
            if not name.startswith(kept_as(body)):
                sys.exit(f"{held} was written after it was swapped out of state.md: copy what it holds into state.md, then delete it")
            if remove:
                os.unlink(held)
        finally:
            os.close(fd)
libc = ctypes.CDLL(None, use_errno=True)
def swap(a, b):
    if sys.platform == "darwin":
        rc = libc.renamex_np(a.encode(), b.encode(), 2)
    else:
        rc = libc.renameat2(-100, a.encode(), -100, b.encode(), 2)
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), path)
seen = read(path)
kept, done, inside = [], [], False
for line in seen.splitlines(keepends=True):
    if line.startswith(b"- DONE") or (line.startswith(b"- ") and line.rstrip().endswith(b" - DONE")):
        inside = True
    elif not line.startswith((b" ", b"\t")):
        inside = False
    (done if inside else kept).append(line)
if not done:
    sys.exit(0)
if not done[-1].endswith(b"\n"):
    done[-1] += b"\n"
kept = b"".join(kept)
fd, tmp = tempfile.mkstemp(dir=folder, prefix=WRITING)
suffix = os.path.basename(tmp)[len(WRITING):]
swapped = False
try:
    with os.fdopen(fd, "wb") as f:
        f.write(kept)
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
    # Named for the check only once whole, so a run checking it never reads a partial write.
    whole = os.path.join(folder, SWAPPING + digest(kept) + "." + digest(seen) + "." + suffix)
    os.rename(tmp, whole)
    tmp = whole
    if read(path) != seen:
        sys.exit("state.md changed while its DONE items were archived; left as it is")
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z").encode()
    archive = os.path.join(folder, time.strftime("state-archive-%Y-%m-%d.md"))
    # On disk, the file and then its folder, before state.md loses the items: F_FULLFSYNC on macOS (syncerror()). Its
    # error is in the exit line, the one line the Foreman's stop and start show (stop.py _archive, context.py).
    with open(archive, "ab") as f:
        f.write(b"## Archived " + stamp + b" from state.md\n" + b"".join(done))
        err = syncerror(f, folder)
    if err is not None:
        sys.exit(f"{archive} or its folder could not be synced to disk ({err}), so state.md is left as it is")
    # Swapped, never replaced: whatever state.md was at that instant, even a file renamed onto it, is now at tmp.
    swap(tmp, path)
    swapped = True
    if read(tmp) == seen:
        os.rename(tmp, os.path.join(folder, kept_as(seen) + suffix))
    else:
        # Swapped back, tmp again holds the rest, unless a write reached it while it was state.md.
        swap(tmp, path)
        os.rename(tmp, os.path.join(folder, kept_as(kept) + suffix))
        sys.exit("state.md was written while its DONE items were archived; that write is back in state.md, so the next run archives them again")
finally:
    if not swapped and os.path.exists(tmp):
        os.unlink(tmp)
