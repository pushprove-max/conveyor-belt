# SPDX-License-Identifier: Apache-2.0
"""Read each UTC hook log incrementally for both the range and its chart."""
import json
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median

from .cardruns import epoch, isnum
from .perfstreams import cached
from .pickhist import stat_key
from .snapshot.facts import writeatomic
from .snapshot.linesum import sha


def rows(source):
    for line in source:
        try:
            row = json.loads(line)
        except (ValueError, UnicodeError):
            continue  # As with fromjson?, ignore malformed log lines.
        if isinstance(row, dict) and isnum(row.get("ms_body")) and isinstance(row.get("timestamp"), str):
            stamp = row["timestamp"]
            at = epoch(stamp)
            yield (stamp if at is None else at), row["ms_body"]


def day_counts(path, cache):
    exists, size, inode, stamp = stat_key(path)
    if not exists:
        return []
    offset = 0
    counts = Counter()
    key = [str(path), inode]
    previous = cached(cache, key)
    if previous is not None:
        (length, modified), saved = previous
        if (length, modified) == (size, stamp):
            return saved
        if size > length:
            offset = length
            counts.update({(at, ms): n for at, ms, n in saved})
    # The writer appends one complete line per call. Stop at the size we
    # sampled so a concurrent append belongs to this read or the next, once.
    with path.open("rb") as source:
        source.seek(offset)
        chunk = source.read(size - offset)
    if len(chunk) != size - offset:
        raise OSError(f"perf: {path} shrank while reading hook rows")
    counts.update(rows(chunk.splitlines()))
    saved = [[at, ms, n] for (at, ms), n in counts.items()]
    if chunk.endswith(b"\n"):
        data = json.dumps([key, [size, stamp], saved], separators=(",", ":"))
        if not writeatomic(cache, sha(data.encode()) + "\n" + data):
            raise OSError(f"perf: could not save {cache}")
    return saved


def readings(folder, since, now, keep, override):
    if override:
        path = Path(override)
        if path.exists():
            with path.open("rb") as source:
                for at, ms in rows(source):
                    yield at, ms, 1
        return
    folder.mkdir(exist_ok=True)
    day = 86400
    first = (now - keep) // day
    for file in folder.glob("*.json"):
        if file.stem.isdecimal() and int(file.stem) < first:
            file.unlink(missing_ok=True)
    logs = Path.home() / ".claude" / "hook-fire-log"
    for index in range(since // day, now // day + 1):
        date = time.strftime("%Y-%m-%d", time.gmtime(index * day))
        yield from day_counts(logs / f"conveyor.{date}.jsonl", folder / f"{index}.json")


def report(folder, since, now, step, keep, override):
    total = Counter()
    points = defaultdict(Counter)
    start = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(since))
    for at, ms, count in readings(folder, since, now, keep, override):
        # The summary compares timestamp strings and has no upper bound.
        # The series requires a parseable timestamp in the closed interval.
        if isinstance(at, str):
            if at >= start:
                total[ms] += count
        elif at >= since:
            total[ms] += count
            if at <= now:
                points[at // step * step][ms] += count
    return {"median": median(total.elements()) if total else None,
            "points": {t: median(c.elements()) for t, c in points.items()}}


if __name__ == "__main__":
    print(json.dumps(report(Path(sys.argv[1]), *map(int, sys.argv[2:6]), sys.argv[6])))
