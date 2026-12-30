# SPDX-License-Identifier: Apache-2.0
"""Batch the cache reads and writes for perf_streams. Only misses go through the shell's session parser."""
import json
import os
import sys
from pathlib import Path

from .pickhist import stat_key
from .snapshot.facts import writeatomic
from .snapshot.linesum import sha

# Bump when perf_streamread() changes what it extracts from a session output.
READER_VERSION = 2


def cached(file, key):
    try:
        check, _, data = file.read_bytes().partition(b"\n")
        if check != sha(data).encode():
            raise ValueError("incomplete or damaged reading")
        saved, checksum, reading = json.loads(data)
        if saved == key:
            return checksum, reading
    except FileNotFoundError:
        pass
    except ValueError as exc:
        print(f"perf: reading {file} again: {exc}", file=sys.stderr)
    return None


def scan(folder, hits, since, cutoff, cards, running):
    folder.mkdir(exist_ok=True)
    live = set(json.loads(running).values())
    present = set()
    with open(hits, "w", encoding="utf-8") as out:
        for index, raw in enumerate(sys.stdin.buffer.read().split(b"\0")):
            if not raw:
                continue
            path = os.fsdecode(raw)
            exists, size, _, ns = stat_key(path)
            if not exists:
                continue
            file = folder / sha(raw)
            present.add(file)
            mt = ns // 10**9
            if mt < since:
                continue
            base = os.path.basename(path)
            active = (os.path.dirname(path) == cards and base.endswith((".out", ".events"))
                      and base.split(".")[0] in live)
            key = [path, size, ns, READER_VERSION]
            hit = None if active else cached(file, key)
            if hit is None:
                meta = json.dumps([index, key, None if active else file.name])
                print(meta, mt, path, sep="\0", end="\0")
            else:
                print(json.dumps([index, *hit]), file=out)
    for file in folder.iterdir():
        if file not in present and len(file.name) == 64:
            try:
                if file.stat().st_mtime < cutoff:
                    file.unlink()
            except FileNotFoundError:
                continue  # Another range expired it.


def store(folder):
    for line in sys.stdin:
        meta, checksum, text = line.split("\t", 2)
        index, key, name = json.loads(meta)
        reading = json.loads(text)
        if name:
            path, size, ns, _ = key
            exists, length, _, stamp = stat_key(path)
            if exists and (size, ns) == (length, stamp):
                data = json.dumps([key, checksum, reading])
                file = folder / name
                if not writeatomic(file, sha(data.encode()) + "\n" + data, mtime_ns=ns):
                    raise OSError(f"perf: could not save {file}")
        print(json.dumps([index, checksum, reading]))


if __name__ == "__main__":
    root = Path(sys.argv[1])
    if len(sys.argv) == 2:
        store(root)
    else:
        scan(root, sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), *sys.argv[5:])
