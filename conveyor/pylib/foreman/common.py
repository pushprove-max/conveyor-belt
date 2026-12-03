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

from .. import fences
from ..snapshot.acts import values
from ..snapshot.jqv import (
    JqError,
    capture,
    each,
    g,
    gsub,
    jcmp,
    jin,
    loads,
    opt,
    startswith,
    sub,
    test,
    tostring,
)

CODE =os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))  # conveyor/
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


def host_file():
    """The host file: host.json in conveyor/ of $XDG_CONFIG_HOME (default ~/.config)."""
    return os.path.join(_env("XDG_CONFIG_HOME", _home() + "/.config"), "conveyor", "host.json")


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
    HOSTF = host_file()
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


def _remote_url(m):
    """The address of the remote checkout m's pack names (.remote, default origin); None when there is none."""
    try:
        with open(os.path.join(m, ".conveyor/project.json"), encoding="utf-8") as f:
            r = _field(json.loads(f.read()), "remote")
    except (OSError, ValueError):
        r = None
    r = r if isinstance(r, str) and r else "origin"
    return _out(["git", "-C", m, "remote", "get-url", "--", r])


def repo_name(m=None):
    """The repository name of checkout m (default CONVEYOR_MAIN), from the address of the remote its pack names
    (.remote, default origin); "" when there is none."""
    u = _remote_url(m or CONVEYOR_MAIN)
    if u is None:
        return ""
    u = re.split(r"[/:]", u.removesuffix("/").removesuffix(".git"))[-1]
    return u if REPO_RE.fullmatch(u) else ""


def record_of(slug, recs):
    """The record, (repo, main) of recs, that holds an issue of the GitHub repository slug (owner/name): the first whose
    main checkout has that repository, owner and name (repo_slug of a checkout on this machine, a worktree of it too;
    else host_slug, read on the host its belt runs on); else the one named <name> (so a record whose main cannot be read
    either way is still found by its name), unless its main has another repository: that is another project. Letter
    case aside, as GitHub prints a repository's name in its own case. None when none is."""
    n, other = slug.lower(), set()
    for rec, main in recs:
        if not main:
            continue
        # A folder here with no checkout in it (as an empty folder at a path of the belt's host is) is read on the host.
        s = repo_slug(main) if os.path.exists(os.path.join(main, ".git")) else None
        s = s or host_slug(main)
        if not s:
            continue
        if s == n:
            return rec, main
        other.add(rec)
    name = n.split("/", 1)[-1]
    return next(((rec, main) for rec, main in recs if rec.lower() == name and rec not in other), None)


# The Markdown section reader of the filing checks (filing_cause, filing_exceptions, filing_donewhen, check_issue;
# filing_target reads the command alone, never the body). A heading is a whole line `## <name>`, up to three spaces
# before it, its name the text after the blanks, less those at its end; a `#` or `##` line that is no such heading (`#
# Title`, a bare `##`) ends the section, and a `###` line is in it.
HEADING = re.compile(r" {0,3}##[ \t]+(.*[^ \t])[ \t]*")
SECTION_END = re.compile(r" {0,3}##?(?:[ \t]|$)")
# UNFENCED_WHY: the refusal of a body the fence reader (pylib/fences.py) does not read; %s is its refusal, which names
# the line. Its bash twin is in lib/issueform.sh, for gh_write and conveyor.sh parts.
UNFENCED_WHY = ("Not run: the fence reader cannot read this body (%s), so its sections could not be checked. Change that "
                "line and file it again.")


def unfenced(body):
    """body with its fenced code blocks out, read by the one fence reader (pylib/fences.py; a CRLF line end is read as
    LF first, the last line's too, as GitHub reads it; a CR anywhere else is refused). Raises fences.Unparsed, whose
    text names the line, on a body the reader does not read."""
    return fences.unfenced(body.replace("\r\n", "\n").removesuffix("\r") + "\n")


def sections(text, heads=False):
    """The sections of text, which must be a body with its fenced code taken out (unfenced() above, so a
    heading in a fence is no heading): [(name, lines)], in order, name None for the lines before the first heading and
    after a line that ends a section with none (HEADING, SECTION_END). With heads, [(name, the line that starts the
    section, None for the first, lines)]."""
    out = [(None, None, [])]
    for line in text.split("\n"):
        m = HEADING.fullmatch(line)
        if m:
            out.append((m.group(1), line, []))
        elif SECTION_END.match(line):
            out.append((None, line, []))
        else:
            out[-1][2].append(line)
    return out if heads else [(n, ls) for n, _, ls in out]


def has_heading(text, title):
    """Whether text (as sections() takes it) has a `## <title>` heading, the title in its letter case."""
    return any(n == title for n, _ in sections(text))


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


def _read(p, whole=False):
    """The file's text, less its last newlines unless whole; "" when it does not read."""
    try:
        with open(p, encoding="utf-8", errors="surrogateescape") as f:
            t = f.read()
    except OSError:
        return ""
    return t if whole else t.rstrip("\n")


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


def foreman(sid):
    """Whether session sid is the Foreman: the marked one, or, while no session was ever marked, any when the launcher
    set CONVEYOR_FOREMAN=1."""
    if sid and sid == marked():
        return True
    return not os.path.exists(MARK) and os.environ.get("CONVEYOR_FOREMAN") == "1"


def filing_now():
    """Epoch seconds now: CONVEYOR_NOW when it is a number."""
    n = os.environ.get("CONVEYOR_NOW", "")
    return int(n) if re.fullmatch(r"[0-9]+", n) else int(time.time())


def stop_key(path):
    """The uuid of the transcript's last assistant entry (the reply that stops), which names one stop; "" with none.
    Only lines that hold "type":"assistant" are read, as jq reads them: it stops at a line that does not read."""
    if not path or not os.path.isfile(path):
        return ""
    lines = [x for x in _read(path).split("\n") if '"type":"assistant"' in x]
    key = ""
    for v in values("\n".join(lines), whole=False):
        u = opt(v, "uuid")
        if opt(v, "type") == "assistant" and isinstance(u, str):
            key = u
    return key


def refused_put(key):
    """Notes a stop a hook refused in $FD/refused-stops, which keeps the last 20; the waiter reads it."""
    if not key:
        return
    f = FD + "/refused-stops"
    try:
        os.makedirs(FD, exist_ok=True)
        with open(f, "a", encoding="utf-8", errors="surrogateescape") as o:
            o.write(key + "\n")
        keep = _read(f).split("\n")[-20:]
        with open(f"{f}.{os.getpid()}", "w", encoding="utf-8", errors="surrogateescape") as o:
            o.write("\n".join(keep) + "\n")
        os.replace(f"{f}.{os.getpid()}", f)
    except OSError:
        pass


def slug_of(s):
    """"owner/name" of git@host:owner/name.git or https://host/owner/name, lower case; None for none, as for a remote
    that is a folder on this machine."""
    s = s.removesuffix("/")
    if s.startswith(("/", ".", "~", "file:")):
        return None
    s = s.removesuffix(".git").replace(":", "/")
    if s.count("/") < 2:
        return None
    head, n = s.rsplit("/", 1)
    s = (head.rsplit("/", 1)[-1] + "/" + n).lower()
    return s if re.fullmatch(r"[a-z0-9._-]+/[a-z0-9._-]+", s) else None


def repo_slug(m):
    """slug_of the remote checkout m's pack names; None when there is none."""
    u = _remote_url(m)
    return None if u is None else slug_of(u)


def host_slug(main):
    """repo_slug of a main checkout on the host file's ssh target; None when it names none, or the host does not answer
    within 10 s."""
    t = host_ssh()
    if not t:
        return None
    c = (f"cd {shlex.quote(main)} || exit 1; r=$(jq -r {shlex.quote('.remote // \"origin\" | strings')} "
         '.conveyor/project.json 2>/dev/null); git remote get-url -- "${r:-origin}"')
    rc, u = _limited(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", t, c], 10)
    return slug_of(u.rstrip("\n")) if rc == 0 else None


def plugin_home():
    """Whether one of the Foreman's projects (mine) is the plugin's own repository: its checkout's remote (ledger) is
    the one this plugin's plugin.json names, owner and name alike."""
    try:
        with open(os.path.join(CODE, "..", ".claude-plugin", "plugin.json"), encoding="utf-8") as f:
            u = _field(json.loads(f.read()), "repository")
    except (OSError, ValueError):
        return False
    u = _field(u, "url") if isinstance(u, dict) else u
    want = slug_of(u) if isinstance(u, str) else None
    if not want:
        return False
    for repo, main in mine(quiet=True) or []:
        m = ledger(repo, main) if main else None
        if m is not None and repo_slug(m) == want:
            return True
    return False


# The open lines of state.md (owed.sh OPENAWK, archive.py's split): an item starts at a line beginning '- DONE', or
# beginning '- ' and ending ' - DONE', and runs over the indented lines after it; those items are left out.
DONE_ITEM = re.compile(rb"- DONE|- .* - DONE[ \t]*\Z")


def open_lines(path):
    """The open lines of the state file at path, each with its newline, as bytes (their count is the cap's); None
    when it does not read."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return None
    lines = data.split(b"\n")
    if lines[-1] == b"":
        lines.pop()  # awk's records: a last newline ends a line, and starts none
    out, skip = [], False
    for x in lines:
        if DONE_ITEM.match(x):
            skip = True
        elif x[:1] in (b" ", b"\t"):
            out += [] if skip else [x + b"\n"]
        else:
            skip = False
            out.append(x + b"\n")
    return b"".join(out)


def owed_is(line):
    """owed.sh owed_is: whether the line names an owed check (the word OWED in capitals, and "check", "beside",
    "compare" or "list differences", each a whole word)."""
    return bool(re.search(r"(?:^|[\W_])OWED(?:[\W_]|$)", line)
                and re.search(r"(?:^|[\W_])(?:check|beside|compare|list differences)(?:[\W_]|$)", line.lower()))


def _cardrow(x, why):
    """A blocked card as blocked_now gives it: {ref, card, since, why}, its ref its name or "#<issue>"."""
    n = x.get("name")
    return {"ref": n if isinstance(n, str) else "#" + tostring(x.get("issue")), "card": x.get("card"),
            "since": x.get("since"), "why": why}


def _reason(x):
    return gsub(tostring(x.get("reason")), r"\s+", " ")[:240]


def _health(h):
    """blocked_now's lists of one record's health: (blocked and asks, or None; waiting, or None)."""
    b = w = None
    if isinstance(h.get("blocked"), list):
        asks = h.get("asks") if isinstance(h.get("asks"), list) else []
        b = [_cardrow(x, _reason(x)) for x in h["blocked"] if isinstance(x, dict)] + [
            _cardrow(x, "asks: " + gsub(x["question"], r"\s+", " ")[:200]) for x in asks
            if isinstance(x, dict) and isinstance(x.get("question"), str)]
    if isinstance(h.get("waiting"), list):
        w = [_cardrow(x, _reason(x)) for x in h["waiting"] if isinstance(x, dict)]
    return b, w


def blocked_now(repos, both=False):
    """The blocked cards of each record named, as `conveyor.sh health` reads them now: {<repo>: [{ref, card, since,
    why}]}, each followed by health's asks (why "asks: <the question, its first 200 characters>"). A record whose health
    does not read, or gives no blocked list, is not in it. With both: {blocked: that, waiting: the same of the cards
    health holds waiting for the owner's yes}."""
    now, wnow = {}, {}
    for repo in repos:
        main = recmain(repo) if repo else None
        rc, out = ask(repo, main, "health", limit=10) if main else (1, "")
        try:
            h = loads(out) if rc == 0 else None
        except ValueError:
            h = None
        if isinstance(h, dict):
            b, w = _health(h)
            now.update({} if b is None else {repo: b})
            wnow.update({} if w is None else {repo: w})
    return {"blocked": now, "waiting": wnow} if both else now


def _kept(s, r):
    """keptblocked's reading of one value of a kept snapshot (NOWBLOCKED: the cards recordsNow holds blocked when it
    has both lists): {r: [blocked_now's rows]}; JqError where jq stops."""
    rn = g(s, "recordsNow")
    rn = rn if isinstance(rn, dict) else None
    hb = g(s, "health", "blocked")
    if g(s, "recordsNewer") is True and isinstance(hb, list) and rn is not None and isinstance(rn.get("blocked"), list):
        c = [g(x, "card") for x in rn["blocked"] if isinstance(x, dict)]
        hb = [x for x in hb if jin(g(x, "card"), c)]
    if rn is not None and all(isinstance(rn.get(k), list) for k in ("blocked", "waiting")) \
            and isinstance(g(s, "health"), dict):
        hb = [x for x in rn["blocked"] if isinstance(x, dict) and isinstance(x.get("card"), str)]
    return {r: [_cardrow(x, _reason(x)) for x in (hb if isinstance(hb, list) else []) if isinstance(x, dict)]}


def keptblocked(live, repos):
    """The blocked cards of the watcher's kept snapshot ($FD/conveyor-snapshot-<repo>.json) of each record named that
    live (blocked_now's object) does not hold, in blocked_now's form; a record with no snapshot kept gives nothing."""
    out = {}
    for r in repos:
        if not r or r in live:
            continue
        try:
            with open(f"{FD}/conveyor-snapshot-{r}.json", encoding="utf-8", errors="surrogateescape") as f:
                vs = values(f.read(), whole=False)
        except OSError:
            continue
        for v in vs:
            try:
                out.update(_kept(v, r))
            except JqError:
                pass
    return out


# FRESH (lib.sh): the forms of a wake's card line, each with its kind.
FRESH_YES = "needs the owner's yes"
FRESH_LINES = (
    ((r"^(?<r>[A-Za-z0-9._-]+): (?<ref>(?:(?! is blocked since | has been blocked for ).)+?) needs the owner's yes "
      r"since (?<t>[0-9T:-]+Z): (?<why>.*)$"), FRESH_YES),
    ((r"^(?<r>[A-Za-z0-9._-]+): (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))? is blocked since (?<t>[0-9T:-]+Z): "
      r"(?<why>.*)$"), "blocked"),
    ((r"^(?<r>[A-Za-z0-9._-]+): (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))? has been blocked for [0-9hm]+ "
      r"\(since (?<t>[0-9T:-]+Z)\): (?<why>.*)$"), "still blocked"),
    (r"^(?<r>[A-Za-z0-9._-]+): not yet reported: blocked (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))?$", None))


def _fresh_same(c, i):
    """Whether health's entry i still holds the card of line c (FRESH's capture) as the line says."""
    if startswith(tostring(g(i, "why")), "asks: ") or jcmp(g(i, "ref"), c["ref"]):
        return False
    if c.get("id") is not None and jcmp(g(i, "card"), c["id"]) or c.get("t") is not None and jcmp(g(i, "since"), c["t"]):
        return False
    w = c.get("why")
    if w is not None and c["k"] != FRESH_YES:
        w = sub(sub(w, r"; (the review-retry of #[0-9]+ failed|review-retry left it for the owner): [\s\S]*$", ""),
                r" \(as of [0-9]{2}:[0-9]{2}Z\)$", "")
    return w is None or jcmp(w, g(i, "why")) == 0


def fresh_gone(line, now, wnow=None):
    """FRESH's card test (lib.sh): whether a wake line names a card its record no longer holds as the line says,
    by health read now (now: blocked_now's object; wnow: its waiting one, for a needs-the-yes line). A line of no card
    form, a record not read, or a review-retry line that was not logged is kept. JqError where jq stops."""
    c = next((dict(d, k=k) for p, k in FRESH_LINES if (d := capture(line, p)) is not None), None)
    if c is None or c.get("why") is not None and test(c["why"], r"; #[0-9]+ was retried \(review-retry\), but the act "
                                                               r"was not logged: "):
        return False
    cur = opt(wnow if c["k"] == FRESH_YES else now, c["r"])
    return cur is not None and not any(_fresh_same(c, i) for i in each(cur))


def act_row(v):
    """ACTROW (lib.sh): a standing act's row of a ruling log, not void, and not the engine's log of a follow-up (its
    findings can name any card)."""
    if not isinstance(v, dict) or v.get("source") != "standing" or v.get("void") is True or v.get("by") == "engine":
        return False
    a = v.get("answer")
    return not (v.get("kind") == "review-followup" and isinstance(a, str)
                and re.search(r" was not held: [^:]* only files of that card.s change: ", a))


def act_rows(text):
    """The acts (act_row) of a ruling log's text, one JSON row a line, as {utc, answer}."""
    out = []
    for x in text.split("\n"):
        try:
            v = loads(x)
        except ValueError:
            continue
        if act_row(v):
            out.append({"utc": v.get("utc"), "answer": v.get("answer")})
    return out


def hostacts(main):
    """The acts (act_rows) in the ruling log of the record's host, where ask runs, read as it is (rulings.sh
    rulings_log), so an older pinned engine's acts count too; none with no log."""
    log = ('. "${1%/conveyor/conveyor.sh}/.claude/hooks/lib/rulings.sh" && l=$(rulings_log) && [ -n "$l" ] && '
           '{ [ ! -e "$l" ] || cat -- "$l"; }')
    return act_rows(askrun(f'{engine_at(main)} && CONVEYOR_MAIN={shlex.quote(main)} bash -c {shlex.quote(log)} _ "$e"',
                           10)[1])


# AUTOWAITAWK: the "- ask-" lines an auto log (commands/auto.sh) lists under its "## Waiting for the owner" heading
# alone, the questions auto decide left for the owner; autowait() is its reading here, the awk text the host's.
AUTOWAITAWK = '/^## / { on = ($0 == "## Waiting for the owner"); next } on && /^- ask-/'


def autowait(text):
    on, out = False, []
    for x in text.split("\n"):
        if x.startswith("## "):
            on = x == "## Waiting for the owner"
        elif on and x.startswith("- ask-"):
            out.append(x)
    return "\n".join(out)


def hostautowait(main):
    """AUTOWAITAWK's lines of the auto log on the record's host, where ask runs, as the auto mode of the record's state
    folder there names it; nothing while auto is off there."""
    cmd = (f'{engine_at(main)} && s=$(CONVEYOR_MAIN={shlex.quote(main)} bash "$e" state-dir) && '
           '. "${e%/conveyor.sh}/lib/standing.sh" && l=$(automode "$s/auto/mode.json" | jq -re .log) && '
           f'awk {shlex.quote(AUTOWAITAWK)} "$l"')
    return askrun(cmd, 10)[1].rstrip("\n")
