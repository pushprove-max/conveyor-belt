# SPDX-License-Identifier: Apache-2.0
"""The functions of conveyor/foreman/lib.sh that the Foreman's ported scripts use, by the same names in snake case,
each doing what its bash twin does (lib.sh says why); parts 2 to 4 of the port add to it. The bash copy of each stays
in lib.sh while a bash file calls it.

init() is what sourcing lib.sh sets up: CONVEYOR_MAIN (exported), HOSTF, FD, NAME, MARK and PENDING. A script calls it
first; a failure there exits 1, as `. lib.sh || exit 1` does. The tests set the globals directly."""
import fcntl
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import time

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))  # conveyor/
FHERE = os.path.join(CODE, "foreman")
ENGINE = os.path.join(CODE, "conveyor.sh")
CONVEYOR_MAIN = HOSTF = FD = NAME = MARK = PENDING = ""

REPO_RE = re.compile(r"[A-Za-z0-9._-]+")
MAIN_RE = re.compile(r"/[A-Za-z0-9._/-]+")
SSH_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._@-]*")
PIN = '.commit | select(type == "string" and test("^[0-9a-f]{40}$"))'
PINNED = '.plugin.commit | select(type == "string" and test("^[0-9a-f]{40}$"))'


def _env(k, default=""):
    """${k:-default}: the variable, or default when it is unset or empty."""
    return os.environ.get(k) or default


def _home():
    return os.environ.get("HOME", "")


def _out(argv, env=None, err=subprocess.DEVNULL):
    """$(argv): its stdout less its last newlines, None when it fails or cannot start; stderr dropped, or to err."""
    try:
        r = subprocess.run(argv, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err, check=False)
    except OSError:
        return None
    return r.stdout.decode("utf-8", "surrogateescape").rstrip("\n") if r.returncode == 0 else None


def _hostjson():
    """The host file as JSON (ValueError or OSError when it does not read, as jq fails on it)."""
    with open(HOSTF, encoding="utf-8") as f:
        return json.loads(f.read())


def _field(v, k):
    """jq's .k inside a `//`: an error of a value that is no object is taken as null."""
    return v.get(k) if isinstance(v, dict) else None


def git_main():
    """The main checkout of the checkout this runs in (its common git folder less /.git); "" outside one."""
    return (_out(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"]) or "").removesuffix("/.git")


def init():
    """What sourcing lib.sh sets: CONVEYOR_MAIN (the launcher's, else this checkout's main, exported), HOSTF, FD (the
    Foreman's folder: CONVEYOR_FOREMAN_DIR, else `foreman` in the state folder of the first project mine names, when its
    main is a folder here, else of CONVEYOR_MAIN), NAME, MARK and PENDING. Exits 1 when the state folder is not named."""
    global CONVEYOR_MAIN, HOSTF, FD, NAME, MARK, PENDING
    CONVEYOR_MAIN = _env("CONVEYOR_MAIN") or git_main()
    os.environ["CONVEYOR_MAIN"] = CONVEYOR_MAIN
    HOSTF = os.path.join(_env("XDG_CONFIG_HOME", _home() + "/.config"), "conveyor", "host.json")
    FD = _env("CONVEYOR_FOREMAN_DIR")
    if not FD:
        m = mine(quiet=True)
        fm = m[0][1] if m and os.path.isdir(m[0][1]) else CONVEYOR_MAIN
        st = _out(["bash", ENGINE, "state-dir"], env=dict(os.environ, CONVEYOR_MAIN=fm), err=None)
        if st is None:
            sys.exit(1)
        FD = st + "/foreman"
    try:
        n = _field(_field(_hostjson(), "foreman"), "name")
    except (OSError, ValueError):
        n = None
    NAME = n if isinstance(n, str) and n else "Foreman"
    MARK = FD + "/session"
    PENDING = FD + "/pending"


def records(quiet=False):
    """Every record of the host file, [(repo, main)]; with no records, the main checkout this runs for, named for its
    folder. None, with the reason on stderr, when the records are not understood (or the host file does not read)."""
    try:
        recs = _field(_hostjson(), "records")
    except (OSError, ValueError):
        recs = False
        ok = False
    else:
        if recs is None or recs is False:
            recs = [{"repo": CONVEYOR_MAIN.split("/")[-1], "main": CONVEYOR_MAIN}]
        ok = (isinstance(recs, list) and len(recs) > 0
              and all(isinstance(r, dict) and isinstance(r.get("repo"), str) and REPO_RE.fullmatch(r["repo"])
                      and isinstance(r.get("main"), str) and MAIN_RE.fullmatch(r["main"]) for r in recs)
              and len({r["repo"] for r in recs}) == len(recs))
    if not ok:
        if not quiet:
            print(f"the records of {HOSTF} are not understood", file=sys.stderr)
        return None
    return [(r["repo"], r["main"]) for r in recs]


def repo_name(m=None):
    """The repository name of checkout m (default CONVEYOR_MAIN), from the address of the remote its pack names
    (.remote, default origin); "" when there is none."""
    m = m or CONVEYOR_MAIN
    try:
        with open(os.path.join(m, ".conveyor/project.json"), encoding="utf-8") as f:
            r = _field(json.loads(f.read()), "remote")
    except (OSError, ValueError):
        r = None
    r = r if isinstance(r, str) and r else "origin"
    u = _out(["git", "-C", m, "remote", "get-url", "--", r])
    if u is None:
        return ""
    u = re.split(r"[/:]", u.removesuffix("/").removesuffix(".git"))[-1]
    return u if REPO_RE.fullmatch(u) else ""


def ledger(repo, main):
    """The checkout whose .claude/metrics/decisions.jsonl is the record's ledger: main when it is a checkout here, else
    this one when the record is named for its repository; None when neither is."""
    if os.path.lexists(os.path.join(main, ".git")):
        return main
    if repo and repo == repo_name() and os.path.isdir(CONVEYOR_MAIN):
        return CONVEYOR_MAIN
    return None


def _real(p):
    """`cd p && pwd -P`, else p."""
    return os.path.realpath(p) if p and os.path.isdir(p) and os.access(p, os.X_OK) else p


def mine(quiet=False):
    """The records this checkout's Foreman watches, [(repo, main)], as lib.sh mine says; None, with the reason on
    stderr, when the records or foreman.groups are not understood."""
    recs = records(quiet)
    if recs is None:
        return None
    rs = [{"repo": r, "main": m, "real": _real(m)} for r, m in recs]
    real = _real(CONVEYOR_MAIN)
    n = repo_name()
    try:
        gs = _field(_field(_hostjson(), "foreman"), "groups")
    except (OSError, ValueError):
        gs = 0  # not understood
    gs = [] if gs is None or gs is False else gs
    if not isinstance(gs, list) or not all(isinstance(g, list) for g in gs):
        gs = [[0]]  # not understood
    flat = [x for g in gs for x in g]
    if not all(isinstance(x, str) for x in flat) or len(set(flat)) != len(flat):
        if not quiet:
            print(f"the Foreman's records in {HOSTF} are not understood (foreman.groups must name each project once at most)",
                  file=sys.stderr)
        return None
    own = next((r for r in rs if r["main"] == CONVEYOR_MAIN or r["real"] == real), None) \
        or next((r for r in rs if n and r["repo"] == n), None)
    if own is None:
        return [(CONVEYOR_MAIN.split("/")[-1], CONVEYOR_MAIN)]
    g = next((g for g in gs if own["repo"] in g), [own["repo"]])
    return [(r["repo"], r["main"]) for x in g for r in rs if r["repo"] == x]


def marked():
    """The marked session's id, the first word of $FD/session; "" when there is none."""
    try:
        with open(MARK, encoding="utf-8", errors="surrogateescape") as f:
            w = f.readline().split()
    except OSError:
        return ""
    return w[0] if w else ""


def cc_pid():
    """The pid (a string) of the Claude Code process this runs under: the nearest ancestor with a sessions/<pid>.json;
    None when there is none."""
    cc = _env("CLAUDE_CONFIG_DIR", _home() + "/.claude")
    try:
        ps = subprocess.run(["ps", "-A", "-o", "pid=", "-o", "ppid="], env=dict(os.environ, LC_ALL="C"),
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    except OSError:
        return None
    pp = {}
    for line in ps.stdout.decode().splitlines():
        w = line.split()
        if len(w) == 2:
            pp[w[0]] = w[1]
    p, seen = str(os.getppid()), set()
    while p.isdigit() and int(p) > 1 and p not in seen:
        seen.add(p)
        if os.path.isfile(f"{cc}/sessions/{p}.json"):
            return p
        p = pp.get(p, "")
    return None


def host_ssh():
    """The host file's ssh target; "" when it names none, or one that is not a plain host name."""
    try:
        t = _field(_hostjson(), "ssh")
    except (OSError, ValueError):
        return ""
    return t if isinstance(t, str) and SSH_RE.fullmatch(t) else ""


def engine_at(main):
    """A shell command that goes to the record's main checkout and sets e to the engine ask runs there."""
    return (f"cd {shlex.quote(main)} && if jq -e \".plugin == null\" .conveyor/project.json >/dev/null 2>&1; then "
            "e=$PWD/conveyor/conveyor.sh; else p=$(if jq -e .plugin.follow .conveyor/project.json >/dev/null 2>&1; "
            f"then jq -er {shlex.quote(PIN)} .git/conveyor-engine.json; else jq -er {shlex.quote(PINNED)} "
            ".conveyor/project.json; fi) && e=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$p/conveyor/conveyor.sh; fi")


def _limited(argv, limit=None, merge=False, env=None):
    """Runs argv with no stdin, as `timeout -k 2 <limit>` does with a limit: its process group is sent TERM at the limit
    (exit 124) and KILL 2 s after (exit 137). (exit, stdout); stderr on stdout with merge, else dropped."""
    try:
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT if merge else subprocess.DEVNULL, env=env, start_new_session=True)
    except OSError:
        return 127, ""
    try:
        out, _ = p.communicate(timeout=limit)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGTERM)
        rc = 124
        try:
            out, _ = p.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL)
            out, _ = p.communicate()
            rc = 137
    return rc, out.decode("utf-8", "surrogateescape")


def askrun(cmd, limit=45, merge=False):
    """Runs the shell command where the record is (over ssh when the host file names a target), stopped at the limit.
    (exit, stdout), stderr as _limited takes it."""
    t = host_ssh()
    argv = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", t, cmd] if t else ["bash", "-c", cmd]
    return _limited(argv, limit, merge)


def ask(repo, main, *args, limit=45, merge=False):
    """`conveyor.sh <args>` of the record repo, whose main checkout is main, where the record is (askrun), or by
    CONVEYOR_FOREMAN_ASK, the tests' seam, with no limit. (exit, stdout). The filing asks (card, testissue, parts
    --new), which check the issue's form first, are lib.sh ask's alone: no ported script files."""
    if args[0] in ("card", "testissue") or args[:1] == ("parts",) and len(args) > 2 and args[2] == "--new":
        raise ValueError(f"ask {args[0]} files an issue: lib.sh ask runs it")
    fm = "CONVEYOR_FOREMAN=1 " if args[0] in ("testissue", "suite-plan") else ""
    if _env("CONVEYOR_REVIEWRETRY"):
        fm += f"CONVEYOR_REVIEWRETRY={shlex.quote(os.environ['CONVEYOR_REVIEWRETRY'])} "
    if args[0] == "retry":
        fm += "CONVEYOR_RETRYBY=foreman "
    if _env("CONVEYOR_FOREMAN_ASK"):
        env = dict(os.environ, CONVEYOR_REPO=repo, CONVEYOR_MAIN=main, CONVEYOR_CMD=" ".join(args))
        return _limited(["bash", "-c", os.environ["CONVEYOR_FOREMAN_ASK"]], None, merge, env)
    cmd = f'{engine_at(main)} && {fm}CONVEYOR_MAIN={shlex.quote(main)} bash "$e"' + "".join(" " + shlex.quote(a) for a in args)
    return askrun(cmd, limit, merge)


def _turn():
    """Writes this process's turn to claim.turn: its pid and the time, as bash's "$BASHPID $EPOCHREALTIME"."""
    with open(FD + "/claim.turn", "w", encoding="utf-8") as f:
        f.write(f"{os.getpid()} {time.time():.6f}\n")


def _read(p):
    try:
        with open(p, encoding="utf-8", errors="surrogateescape") as f:
            return f.read().rstrip("\n")
    except OSError:
        return ""


class _Late(Exception):
    pass


def _flock_wait(fd, sec):
    """flock -w sec on fd: True once held, False when sec went by first."""
    def late(*_):
        raise _Late
    old = signal.signal(signal.SIGALRM, late)
    signal.setitimer(signal.ITIMER_REAL, sec)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        return True
    except _Late:
        return False
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, old)


def lockturn(fd):
    """Takes claim.lock on fd after however many turns before it and writes its turn; False only when no turn was
    written in a whole wait of CONVEYOR_FOREMAN_LOCK_WAIT seconds (30): one holder kept the lock all that time."""
    try:
        wait = float(_env("CONVEYOR_FOREMAN_LOCK_WAIT", "30"))
    except ValueError:
        return False
    was = _read(FD + "/claim.turn")
    while not _flock_wait(fd, wait):
        now = _read(FD + "/claim.turn")
        if now == was:
            return False
        was = now
    _turn()
    return True


def lockfree(fd):
    """Writes a new turn while it still holds claim.lock, then lets it go."""
    try:
        _turn()
    finally:
        os.close(fd)


def locked(fn, *a):
    """fn(*a) holding claim.lock, as a claim or an off of the role takes it; fn's result, or 1 when the lock was not
    taken."""
    os.makedirs(FD, exist_ok=True)
    fd = os.open(FD + "/claim.lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666)
    try:
        ok = lockturn(fd)
    except BaseException:
        os.close(fd)
        raise
    if not ok:
        os.close(fd)
        return 1
    try:
        return fn(*a)
    finally:
        lockfree(fd)


def pending_put(text):
    """text becomes one pending wake, made beside its place and moved in; False when it is not written."""
    tmp = ""
    try:
        os.makedirs(PENDING, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".put.", dir=PENDING)
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode("utf-8", "surrogateescape"))
        stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
        os.rename(tmp, f"{PENDING}/{stamp}-{os.getpid()}-{os.path.basename(tmp)[len('.put.'):]}.wake")
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False
    return True


def recmain(repo):
    """The main checkout of the record named repo, of mine first, then of every record; None when none names it."""
    for r, m in (mine(quiet=True) or []) + (records(quiet=True) or []):
        if r == repo and m:
            return m
    return None
