# SPDX-License-Identifier: Apache-2.0
"""Profile one test file from the root of its checkout."""
import argparse
import json
import math
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def cases(log, file):
    rows = []
    try:
        records = sorted((log / "results").iterdir())
    except FileNotFoundError:
        return []
    for path in records:
        try:
            row = json.loads(path.read_bytes())
        except ValueError as exc:
            raise ValueError(f"{path}: {exc}") from exc
        if not isinstance(row, dict) or not isinstance(row.get("file"), str):
            raise TypeError(f"{path}: missing or invalid file")
        if row["file"] != file or len(row) == 1:  # The shell runner announces itself with {file}.
            continue
        if (not isinstance(row.get("case"), str) or not row["case"]
                or row.get("result") not in ("ok", "fail")):
            raise ValueError(f"{path}: invalid case or result")
        for key in ("sec", "cpu") if "cpu" in row else ("sec",):
            value = row.get(key)
            if type(value) not in (int, float) or not math.isfinite(value) or value < 0:
                raise ValueError(f"{path}: invalid {key}")
        rows.append({key: row.get(key) for key in ("case", "result", "sec", "cpu")})
    return sorted(rows, key=lambda row: (-row["sec"], row["case"]))


def profile(file, root):
    pack = json.loads(Path(".conveyor/project.json").read_bytes())
    test = pack.get("test") if isinstance(pack, dict) else None
    command = test.get("fileCommand") if isinstance(test, dict) else None
    if not isinstance(command, str) or not command.strip():
        raise ValueError("expected a nonempty test.fileCommand in .conveyor/project.json")
    sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    log = root / "run.testlog"
    log.mkdir()
    env = dict(os.environ, CONVEYOR_TEST_LOG=str(log), CONVEYOR_TEST_FILE=file,
               CONVEYOR_TEST_TIME=str(Path(__file__).resolve().with_name("testtime.sh")))
    for key in ("CONVEYOR_TEST_RERUN", "CONVEYOR_TEST_CASES", "CONVEYOR_SHELL_TEST_CASE"):
        env.pop(key, None)
    # A nested runner must inherit its home slot's lock, including on a numbered turn such as 12.t.
    slot = env.get("CONVEYOR_TEST_SLOT", "").partition(".")[0]
    if slot and not slot.isdecimal():
        raise ValueError("expected a descriptor in CONVEYOR_TEST_SLOT")
    # timed() reads .reported before the runner's own log files.
    with (root / "run.reported").open("wb") as output:
        start = time.monotonic()
        run = subprocess.run(["bash", "-c", command + ' "$CONVEYOR_TEST_FILE"'], env=env,
                             pass_fds=(int(slot),) if slot else (), stdin=subprocess.DEVNULL,
                             stdout=output, stderr=subprocess.STDOUT, check=False)
        wall = time.monotonic() - start
    if run.returncode:
        sys.stderr.buffer.write((root / "run.reported").read_bytes())
    times = json.loads(subprocess.check_output([
        "bash", "-c", 'HERE=$1 CODE=$1; . "$HERE/lib/session.sh" && . "$HERE/lib/testlist.sh" && timed "$2" own',
        "caseprofile", Path(__file__).resolve().parents[1], root / "run"]))
    totals = times.get(file, {})
    rows = cases(log, file)
    print(json.dumps({
        "file": file, "sha": sha, "wallSec": round(wall, 6),
        "fileSec": totals.get("sec"), "fileCpu": totals.get("cpu"),
        "caseCount": len(rows), "cases": rows, "confidence": "per-case" if rows else "file-only",
    }, separators=(",", ":")))
    return run.returncode


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    if not args.file.is_file() or args.file.is_absolute() or ".." in args.file.parts or str(args.file).startswith("-"):
        parser.error("expected one existing checkout-relative test file")
    try:
        with tempfile.TemporaryDirectory() as folder:
            sys.exit(profile(str(args.file), Path(folder).resolve()))
    except (OSError, ValueError, TypeError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
