# SPDX-License-Identifier: Apache-2.0
"""Read the live dispatch log newest first for history, doctor and the Board."""
import json
import math
import sys


def backwards(log):
    pos = log.seek(0, 2)
    carry = b""
    while pos:
        size = min(pos, 65536)
        pos -= size
        log.seek(pos)
        lines = (log.read(size) + carry).split(b"\n")
        carry = lines.pop(0)
        yield from reversed(lines)
    yield carry


def dispatches(path):
    try:
        with open(path, "rb") as log:
            for line in backwards(log):
                if not line:
                    continue
                try:
                    row = json.loads(line)
                    if not (isinstance(row, dict) and row.get("action") in ("start", "push")
                            and all(isinstance(row.get(k), str) for k in ("card", "kind"))
                            and all(type(row.get(k)) in (int, float) and math.isfinite(row[k])
                                    for k in ("event", "choice", "started"))):
                        raise ValueError("missing or invalid dispatch fields")
                except (ValueError, OverflowError) as exc:
                    print(f"conveyor: {path}: skipped a dispatch: {exc}", file=sys.stderr)
                    continue
                seconds = (row["started"] - row["event"]) / 1000000
                row["wait"] = int(seconds) if seconds.is_integer() else seconds
                yield row
    except FileNotFoundError:
        return  # The first dispatch creates the log.


def latest(path):
    waits = {}
    for row in dispatches(path):
        waits.setdefault(row["action"], row["wait"])
        if len(waits) == 2:
            break
    return waits


if __name__ == "__main__":
    try:
        if len(sys.argv) == 3:
            limit = int(sys.argv[2])
            for index, item in enumerate(dispatches(sys.argv[1]), 1):
                print(json.dumps(item))
                if index == limit:
                    break
        else:
            for action, wait in latest(sys.argv[1]).items():
                print(f"Last {action} wait: {wait:.6f}".rstrip("0").rstrip(".") + " s")
    except OSError as error:
        sys.exit(str(error))
