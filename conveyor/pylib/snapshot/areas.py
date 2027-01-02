# SPDX-License-Identifier: Apache-2.0
"""Path-to-area helpers bridging conveyor/lib/areas.sh (AREAJQ) and Python callers."""
import os
import re
import subprocess

from .facts import PackError
from .jqv import JqError, enc, loads

AREASSH = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))), "lib", "areas.sh")
LINE = re.compile(r"([A-Za-z0-9_./-]+):([0-9]{1,9})")
TICK = re.compile(r"`([A-Za-z0-9_./-]+)(?=`)")
PLAIN = re.compile(r"(?<![A-Za-z0-9_./:-])([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_./-]*)?\.[A-Za-z][A-Za-z0-9]*)(?![A-Za-z0-9_/-])")


def repopath(p, c):
    """AREAJQ's repopath($c): p as a path from the repository's root (one under the cards folder c read in its card's
    worktree); None when it is no path of a file."""
    p = p.removeprefix("./")
    if p.startswith("/"):
        if c == "" or not p.startswith(c + "/"):
            return None
        p = re.sub("^[^/]+/", "", p[len(c) + 1:], count=1)
    if p == "" or re.search(r"/\.\.?/", "/" + p + "/") or not re.search(r"/|\.[A-Za-z][A-Za-z0-9]*$", p):
        return None
    return p


def fileof(t, m, c):
    """AREAJQ's fileof($m; $c): the first file the text t names, None for none."""
    def known(f):
        return "/" in f or (isinstance(m, dict) and isinstance(m.get("paths"), dict) and f in m["paths"])
    cands = [x[1] for x in LINE.finditer(t)]
    cands += [x[1] for x in TICK.finditer(t) if known(x[1])]
    cands += [x[1] for x in PLAIN.finditer(t) if known(x[1])]
    if re.search(r"^[A-Za-z0-9_./-]+$", t):
        cands.append(t)
    for x in cands:
        p = repopath(x, c)
        if p is not None:
            return p
    return None


def areajq(expr, data, binpath=None, timeout=10):
    """Run a jq expression with the canonical AREAJQ definitions from conveyor/lib/areas.sh, passing data on stdin."""
    env = {**os.environ, "PATH": binpath} if binpath else None
    script = 'gh_run() { :; }; . "$1" && jq -c "$AREAJQ$2"'
    try:
        r = subprocess.run(
            ["bash", "-c", script, "_", AREASSH, expr],
            input=enc(data).encode("utf-8", "surrogateescape"),
            capture_output=True, timeout=timeout, env=env, check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        raise JqError(f"area lookup failed: {e}") from e
    if r.returncode != 0:
        err = r.stderr.decode("utf-8", "replace").strip().split("\n", 1)[0]
        raise JqError(f"area lookup failed: {err or f'exit {r.returncode}'}")
    try:
        return loads(r.stdout.decode("utf-8", "replace"))
    except ValueError as e:
        raise JqError(f"area lookup failed: {e}") from e


def filingareas(bodies, m, c="", binpath=None):
    """Resolve {key: text} -> {key: area label or None} via the canonical filingarea($m; $c) in conveyor/lib/areas.sh."""
    if not bodies or not isinstance(m, dict):
        return {}
    got = areajq(".m as $m | .c as $c | .bodies | map_values(tostring | filingarea($m; $c))",
                 {"m": m, "c": c, "bodies": bodies}, binpath=binpath)
    if not isinstance(got, dict):
        raise JqError("area lookup failed: expected object")
    return got


def areamap(f):
    """areamap(): the pack's labels.areaPaths, None when it has none or the pack does not read."""
    try:
        v = f.get("labels.areaPaths")
    except PackError:
        return None
    return None if v == "" else v
