# SPDX-License-Identifier: Apache-2.0
"""Read interactive Foreman delivery without claiming or acknowledging wakes."""
import json
import os
import sys
import time
from pathlib import Path

from .procs import alive


def read(folder, name):
    try:
        return json.loads(Path(folder, name).read_text())
    except FileNotFoundError:
        return {}


def generation(mark):
    return f"{mark.st_ino}-{mark.st_mtime_ns}"


HANDOFF_GRACE = 15 * 60


def evaluate(folder, lease, now):
    consumer = read(folder, "wait-consumer.json")
    healthy = handoff = False
    if consumer and consumer["session"] == lease["session"] and consumer["generation"] == lease["generation"]:
        lease["heartbeat"] = consumer["heartbeat"]
        if "files" in consumer:
            handoff = now - lease["heartbeat"] < HANDOFF_GRACE
        else:
            healthy = now - lease["heartbeat"] < 60 and alive(consumer["pid"], consumer["started"])
    else:
        consumer = {}
    if healthy:
        lease["state"] = "ACTIVE"
    elif not handoff and (now - lease["activity"] >= 4 * 3600 or now - lease["heartbeat"] >= 60 + 90 * 60):
        lease["state"] = "EXPIRED"
    else:
        lease["state"] = "DEGRADED"
    return consumer


def status(folder, now=None):
    monitoring, delivery = "off", "none"
    summaries = []
    lease = read(folder, "delivery.json") if folder else None
    if lease:
        try:
            with open(Path(folder, "session")) as mark:
                current = mark.readline().split()[:1] == [lease["session"]] and generation(os.fstat(mark.fileno())) == lease["mark"]
        except FileNotFoundError:
            current = False
        if current:
            evaluate(folder, lease, int(time.time()) if now is None else now)
            monitoring = "expired" if lease["state"] == "EXPIRED" else "running"
            delivery = "armed" if lease["state"] == "ACTIVE" else "missing"
    if folder:
        for path in sorted(Path(folder, "pending").glob("*.wake")):
            if path.is_symlink() or not path.is_file():
                continue
            try:
                with path.open() as wake:
                    summaries.append(wake.readline(200).rstrip("\n"))
            except FileNotFoundError:
                continue  # The owner drained it after the directory read.
    result = {"monitoring": monitoring, "delivery": delivery, "pendingCount": len(summaries), "pendingSummary": summaries}
    if folder:
        requests = [read(folder, p.name) for p in Path(folder).glob("push-request-*.json") if not p.is_symlink()]
        if requests:
            result["pushRequests"] = requests
    return result


if __name__ == "__main__":
    print(json.dumps(status(sys.argv[1])))
