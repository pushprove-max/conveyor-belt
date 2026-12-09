# SPDX-License-Identifier: Apache-2.0
"""The snapshot's serena (serenastatus() and serenakey(), lib/serena.sh, kept as snappart() keeps it) and bench
(board.json of `conveyor.sh bench swe` with the versions now: swe_versionsnow(), swe_solokey() and swe_solomodel(),
bench/swe.sh), each as the shell makes it; the comments there say what each field holds. The engine's source is the
benchsource key (CONVEYOR_BENCH_SOURCE), else this checkout's origin."""
import os
import re
import subprocess

from . import hostcli
from .acts import Bad, values
from .facts import readtext, writeatomic
from .jqv import enc, jcmp, ltrimstr, sort_by, sub, test, todate, tonumber, tostring
from .parts import git, keptpart

# lib/serena.sh

def filekey(p):
    """p_filekey (lib/portable.sh) of the file p with no path: its size, mtime, ctime and inode; "" when it is not
    there."""
    try:
        s = os.stat(p)
    except OSError:
        return ""
    return f"{s.st_size} {s.st_mtime_ns // 10 ** 9}.{s.st_mtime_ns % 10 ** 9:09d} {s.st_ctime_ns // 10 ** 9}.{s.st_ctime_ns % 10 ** 9:09d} {s.st_ino}"


def serenakey(p):
    """serenakey(): the serena on PATH and p_filekey of the file it leads to."""
    if not p:
        return "serena  "
    r = os.path.realpath(p)
    fk = filekey(r)
    return f"serena {p} {fk} {r}" if fk else f"serena {p} "


def serenastatus(p):
    """serenastatus(): {installed, path, version}; version the first line `serena --version` prints in 10 seconds."""
    v = ""
    if p:
        try:
            out = subprocess.run([p, "--version"], stdin=subprocess.DEVNULL, capture_output=True, timeout=10, check=False).stdout
        except subprocess.TimeoutExpired as e:
            out = e.stdout or b""  # what it printed before the limit, as $() keeps it
        except OSError:
            out = b""
        v = out.decode("utf-8", "replace").rstrip("\n").split("\n")[0]
    return {"installed": p != "", "path": p or None, "version": v or None}


def serena(f):
    """serena: the serena on the caller's PATH now (f.which: the daemon has not the caller's PATH), kept while the
    file it leads to stays the same."""
    p = f.which("serena") or ""
    return keptpart(f, "serena", serenakey(p), lambda: serenastatus(p))


# bench/swe.sh

def swedir(f):
    return os.path.join(f.st, "bench", "swe")


def src(f):
    """swe_src(): the engine's source, "" with none."""
    s = f.o.get("benchsource") or git(f, "-C", f.code, "remote", "get-url", "origin") or ""
    return s.rstrip("\n")


def vkey(f, s):
    """swe_vkey(): the source and the hour now."""
    return f"{s} {todate(f.clock())[:13]}"


def kept(f):
    """versions.json's values; None when it is not there or does not read, or a value is no object."""
    t = readtext(os.path.join(swedir(f), "versions.json"))
    if t is None:
        return None
    try:
        vs = values(t)
    except Bad:
        return None
    return vs if all(v is None or isinstance(v, dict) for v in vs) else None


def keyed(vs, s):
    """The values of versions.json kept for the source s (any hour)."""
    return [v for v in vs or [] if isinstance(v, dict) and isinstance(v.get("key"), str) and v["key"].startswith(s + " ")]


def one(xs):
    """A list jq prints as one JSON text: the only one, else None."""
    return xs[0] if len(xs) == 1 else None


def vlist(text, m="refs/heads/main"):
    """swe_vlist(): [{name, commit}] of `<commit> <ref>` lines, main first, then the releases newest first."""
    vs = []
    for y in text.split("\n"):
        w = [x for x in re.split("[ \t]+", y) if x != ""]
        if not w:
            continue
        r = w[1] if len(w) > 1 else ""
        n = sub("refs/heads/main" if r == m else r, "^refs/(tags|heads)/", "")
        vs.append({"name": sub(n, r"\^\{\}$", ""), "commit": w[0], "peeled": n.endswith("^{}")})
    vs = [v for v in vs if v["name"] == "main" or test(v["name"], r"^v[0-9]+\.[0-9]+\.[0-9]+$")]
    groups = {}
    for v in sort_by(vs, lambda v: v["name"]):
        groups.setdefault(v["name"], []).append(v)
    out = [{"name": x["name"], "commit": x["commit"]} for x in (sort_by(gr, lambda v: v["peeled"])[-1] for gr in groups.values())]
    rel = sort_by([x for x in out if x["name"] != "main"], lambda x: [tonumber(n) for n in ltrimstr(x["name"], "v").split(".")])
    return [x for x in out if x["name"] == "main"] + rel[::-1]


def putversions(f, k, v):
    """swe_put of versions.json: {key, versions}, its failure ignored."""
    try:
        os.makedirs(swedir(f), exist_ok=True)
        writeatomic(os.path.join(swedir(f), "versions.json"), enc({"key": k, "versions": v}) + "\n")
    except OSError:
        pass


def versions(f, s):
    """swe_versions(): the source's versions read with ls-remote, kept in versions.json; None when it cannot be read."""
    out = git(f, "ls-remote", s, "refs/heads/main", "refs/tags/v*", timeout=20) if s else None
    if out is None:
        return None
    vs = vlist(out)
    putversions(f, vkey(f, s), vs)
    return vs


def versionsnow(f):
    """swe_versionsnow(): the versions now, read with no network call where the source is on this machine; None when
    no list can be read."""
    s = src(f)
    if not s:
        return None
    d, m, own = s.removeprefix("file://"), "refs/heads/main", False
    if not os.path.isdir(d):
        d, m, own = (f.code, "refs/remotes/origin/main", True) if not f.o.get("benchsource") else ("", m, False)
    if d:
        pre = []
        if own:
            vs, k = kept(f), vkey(f, s)
            try:
                pre = [f"{tostring(x.get('commit'))} " + ("refs/heads/main" if _named(x) == "main" else f"refs/tags/{tostring(x.get('name'))}")
                       for v in keyed(vs, s) if isinstance(v.get("versions"), list)
                       for x in v["versions"] if _named(x) != "main" or v["key"] == k]
            except TypeError:
                pre = []
        out = git(f, "-C", d, "for-each-ref", "--format=%(objectname) %(refname)%(if)%(*objectname)%(then)%0a%(*objectname) %(refname)^{}%(end)",
                  "refs/tags/v*", m)
        return None if out is None else vlist("\n".join([out, *pre]), m)
    k = vkey(f, s)
    vs = kept(f)
    got = [v.get("versions") if isinstance(v.get("versions"), list) else None for v in vs or [] if v is not None and jcmp(v.get("key"), k) == 0]
    if got:
        return one(got)
    v = versions(f, s)
    if v is not None:
        return v
    last = [v["versions"] for v in keyed(vs, s) if isinstance(v.get("versions"), list)]
    putversions(f, k, one(last))
    return one(last)


def _named(x):
    """.name of a kept version: TypeError (jq's error, which leaves the list unread) for one that is no object."""
    if not isinstance(x, dict):
        raise TypeError("a kept version is no object")
    return x.get("name")


def solokey(h):
    """swe_solokey "$(swe_solomodel)": the arm key of the builder seat's model, when it is Claude."""
    st = hostcli.seat(h, "builder") if h is not None else None
    md = st.get("model") if isinstance(st, dict) and st.get("agent") == "claude" else None
    md = "" if md is None or md is False else tostring(md)
    return re.sub("[^A-Za-z0-9._-]", "-", f"solo-{md or 'default'}")


def gone(pids):
    """Whether kill -0 of the one pid printed fails (no process, one not ours, or more than one pid)."""
    if len(pids) != 1 or not re.fullmatch("-?[0-9]+", pids[0]):
        return True
    try:
        os.kill(int(pids[0]), 0)
    except (OSError, OverflowError):
        return True
    return False


def board(f, h):
    """board.json as the snapshot carries it: a run whose process is gone shown stopped, soloKey now, and runsKey, the
    runs file's filekey(), so a run archived, restored or deleted by hand changes the part the Board keeps its runs for
    (bench_tag(), .claude/scripts/dashboard_server_pages.py); None when there is none or it does not read."""
    p = os.path.join(swedir(f), "board.json")
    t = readtext(p)
    if not t:
        return None
    try:
        vs = values(t)
    except Bad:
        return None
    pids = [tostring(x["live"]["pid"]) for x in vs if isinstance(x, dict) and isinstance(x.get("live"), dict)
            and x["live"].get("state") == "running" and isinstance(x["live"].get("pid"), (int, float))
            and not isinstance(x["live"]["pid"], bool)]
    stop, bk, out = bool(pids) and gone(pids), solokey(h), []
    rk = filekey(os.path.join(swedir(f), "runs.jsonl"))
    for v in vs:
        if stop:
            v = {} if v is None else v
            lv = v.get("live") if isinstance(v, dict) else None
            if not isinstance(v, dict) or not (lv is None or isinstance(lv, dict)):
                return None
            v = {**v, "live": {**(lv or {}), "state": "stopped", "current": None, "active": None}}
        elif not isinstance(v, dict):
            continue
        out.append({**v, "soloKey": bk, **({"runsKey": rk} if rk else {})})
    return out[0] if out else None


def bench(f, h):
    """bench: board.json with the versions now in place of those it kept; versions null when no list can be read now
    (board.json's is the list of the source of its last `bench swe versions`, which may be another one)."""
    b, bv = board(f, h), versionsnow(f)
    if b is None and bv is None:
        return None
    return {**(b if isinstance(b, dict) else {}), "versions": bv}


def parts(f, h):
    """{serena, bench} now (h: the host's CLIs and seats, hostcli.Host)."""
    return {"serena": serena(f), "bench": bench(f, h)}
