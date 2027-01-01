# SPDX-License-Identifier: Apache-2.0
"""The Foreman's shared functions, ported from conveyor/foreman/lib.sh by the same names in snake case, with
common_wake.py, common_claim.py (the claim of the role) and common_filing.py (the filing ask and the filing hooks'
shared state). lib.sh keeps only the functions a bash file still calls (the hooks that stay bash: waiter.sh, its
pollwait.sh, units-fetch.sh, rulings.sh); each of those does what its twin here does, and lib.sh says why. Each other
function is here alone (issue 2685: pylib/tests/foreman/test_lib_callers.py fails on a lib.sh function no bash calls).

init() sets what sourcing lib.sh sets up, CONVEYOR_MAIN (exported), HOSTF, FD, MARK and PENDING, and NAME, the
Foreman's name (the host file's foreman.name, default "Foreman"). A script calls it first; a failure there exits 1, as
`. lib.sh || exit 1` does. The tests set the globals directly."""
import fcntl
import json
import os
import re
import shlex
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time

from .. import fences
from .. import local_checkout as _local_checkout
from ..cardruns import isnum
from ..snapshot.acts import values
from ..snapshot.jqv import (
    JqError,
    fromdate_or,
    g,
    loads,
    opt,
)
from .common_health import _cardrow, _health, _reason

CODE =os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))  # conveyor/
FHERE = os.path.join(CODE, "foreman")
ENGINE = os.path.join(CODE, "conveyor.sh")
CONVEYOR_MAIN = HOSTF = FD = NAME = MARK = PENDING = ""

REPO_RE = re.compile(r"[A-Za-z0-9._-]+")
OWNREPO_RE = re.compile(r"[^\t\n]+")  # the folder name records() gives a checkout no host record names: a record line holds it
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


def worktree_protocol_allow(d, gd=None):
    """Read protocol.allow from <git-dir>/config.worktree without scanning sibling worktrees."""
    if gd is None:
        gd = _out(["git", "-C", d, "rev-parse", "--path-format=absolute", "--git-dir"])
    if not gd:
        return None
    cfg = os.path.join(gd, "config.worktree")
    return _out(["git", "-C", d, "config", "--file", cfg, "--get", "protocol.allow"]) if os.path.isfile(cfg) else None


def _hostjson():
    """The host file as JSON (ValueError or OSError when it does not read, as jq fails on it)."""
    with open(HOSTF, encoding="utf-8") as f:
        return json.loads(f.read())


def _field(v, k):
    """jq's .k inside a `//`: an error of a value that is no object is taken as null."""
    return v.get(k) if isinstance(v, dict) else None


MODEL_NAME = re.compile(r"[A-Za-z0-9._:-]+")


def subagent_model():
    """The host file's choice, before setup checks it against the served project."""
    try:
        return _field(_hostjson().get("foreman"), "subagentModel")
    except (OSError, ValueError, AttributeError):
        return None


def subagent_models():
    """The served project's Claude list, or None when unreadable."""
    try:
        own = mine(quiet=True, own_only=True)
        if not own:
            raise ValueError("no project record")
        errors = []
        rc, text = ask(*own[0], "clis", err=errors.append)
        if rc:
            raise ValueError(f"clis exited with {rc}")
        # hostcli._publish keeps the previous list when a probe fails. clis reports the fault on stderr.
        for line in errors:
            if line.startswith("claude did not give its models:"):
                raise ValueError(line)
        models = _field(json.loads(text), "claude")
        if not isinstance(models, list) or not models or not all(isinstance(m, str) and m for m in models):
            raise ValueError("clis gave no valid Claude model list")
        return models
    except ValueError as e:
        print(f"foreman: cannot check the subagent model: {e}", file=sys.stderr)
        return None


def subagent_model_missing(model):
    models = subagent_models()
    return models is not None and model not in models


def host_file():
    """The host file: host.json in conveyor/ of $XDG_CONFIG_HOME (default ~/.config)."""
    return os.path.join(_env("XDG_CONFIG_HOME", _home() + "/.config"), "conveyor", "host.json")


def git_main():
    """The main checkout of the checkout this runs in (its common git folder less /.git); "" outside one."""
    return (_out(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"]) or "").removesuffix("/.git")


def init():
    """What sourcing lib.sh sets: CONVEYOR_MAIN (the launcher's, else this checkout's main, exported), HOSTF, FD (the
    Foreman's folder: CONVEYOR_FOREMAN_DIR, else `foreman` in the state folder of the first project mine names; when
    pylib.local_checkout.is_remote_host() is true, resolved via common_local.local_checkout(), which delegates to
    pylib.local_checkout.local_checkout() with remote-identities.json caching; otherwise its main when that folder
    exists here; else of CONVEYOR_MAIN), MARK and PENDING, and NAME. Exits 1 when the state folder is not named."""
    global CONVEYOR_MAIN, HOSTF, FD, NAME, MARK, PENDING
    CONVEYOR_MAIN = _env("CONVEYOR_MAIN") or git_main()
    os.environ["CONVEYOR_MAIN"] = CONVEYOR_MAIN
    HOSTF = host_file()
    try:
        cfg = _hostjson()
    except (OSError, ValueError):
        cfg = {}
    FD = _env("CONVEYOR_FOREMAN_DIR")
    if not FD:
        m = mine(quiet=True)
        if m:
            if _local_checkout.is_remote_host(cfg):
                from . import common_local
                fm = common_local.local_checkout(m[0][0], m[0][1]) or CONVEYOR_MAIN
            else:
                fm = m[0][1]
            if not os.path.isdir(fm):
                fm = CONVEYOR_MAIN
        else:
            fm = CONVEYOR_MAIN
        st = _out(["bash", ENGINE, "state-dir"], env=dict(os.environ, CONVEYOR_MAIN=fm), err=None)
        if st is None:
            sys.exit(1)
        FD = st + "/foreman"
    n = _field(_field(cfg, "foreman"), "name")
    NAME = n if isinstance(n, str) and n else "Foreman"
    MARK = FD + "/session"
    PENDING = FD + "/pending"


def records(quiet=False, *, require_record=False):
    """Every record of the host file, [(repo, main)]; with no records key, or no host file (as the engine's projects() in
    lib/machine.sh reads it), the main checkout this runs for, named for its folder, any name with no tab or line break
    (OWNREPO_RE: a space too; a host record's name matches REPO_RE), its path any that starts with / (a host record's
    main matches MAIN_RE); [] for an empty records list (the last project removed), which the filing hook
    refuses only for holds (filing._targets). None, with the reason on stderr, when the records are not understood (or a host
    file that is there does not read)."""
    try:
        recs = _field(_hostjson(), "records")
    except FileNotFoundError:
        recs, read = None, True
    except (OSError, ValueError):
        recs, read = False, False
        ok = False
    else:
        read = True
    if read:
        own = recs is None or recs is False
        if own and require_record:
            return []
        if own:
            recs = [{"repo": CONVEYOR_MAIN.split("/")[-1], "main": CONVEYOR_MAIN}]
        ok = (isinstance(recs, list)
              and all(isinstance(r, dict) and isinstance(r.get("repo"), str) and (OWNREPO_RE if own else REPO_RE).fullmatch(r["repo"])
                      and isinstance(r.get("main"), str)
                      and (r["main"].startswith("/") if own else MAIN_RE.fullmatch(r["main"])) for r in recs)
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
    return record_find(slug, recs)[0]


def record_find(slug, recs, *, on_host=False):
    """(record_of, [the records of recs whose main was read neither here nor on the host file's ssh target]): with
    the record None and such a record listed, that record may hold the repository (as one named apart from it does).
    on_host, for a write to the ssh target: only a main read there counts, as a checkout at the same path here, or a
    record's name, can be of another project."""
    n, other, unread = slug.lower(), set(), []
    for rec, main in recs:
        if not main:
            continue
        # A folder here with no checkout in it (as an empty folder at a path of the belt's host is) is read on the host.
        s = repo_slug(main) if not on_host and os.path.exists(os.path.join(main, ".git")) else None
        s = s or host_slug(main)
        if not s:
            if host_ssh():
                unread.append(rec)
            continue
        if s == n:
            return (rec, main), []
        other.add(rec)
    if on_host:
        return None, unread
    name = n.split("/", 1)[-1]
    found = next(((rec, main) for rec, main in recs if rec.lower() == name and rec not in other), None)
    return found, ([] if found else unread)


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
    """The checkout whose .claude/metrics/decisions.jsonl is the record's ledger: main when it is a checkout here (it
    has .git: an empty folder at a path of the belt's host is none), else this one when the record is named for its
    repository or its saved identity is this one's (as mine matches it: the Foreman writes and answers its decisions
    here); None when neither is: its ledger is not on this machine."""
    if os.path.lexists(os.path.join(main, ".git")):
        return main
    from . import common_local
    if repo and os.path.isdir(CONVEYOR_MAIN) and (repo == repo_name() or repo in common_local.saved_here([(repo, main)])):
        return CONVEYOR_MAIN
    return None


def _real(p):
    """`cd p && pwd -P`, else p."""
    return os.path.realpath(p) if p and os.path.isdir(p) and os.access(p, os.X_OK) else p


def mine(quiet=False, own_only=False, *, require_record=False):
    """The records this checkout's Foreman watches, [(repo, main)], as lib.sh mine says; with own_only, this
    checkout's own record alone, never its group (lib.sh mine own). None, with the reason on stderr, when the records
    or foreman.groups are not understood. With require_record, launch requires a host record for this exact checkout,
    or on a remote-SSH setup, the record matching its repository, by name or by the git identity saved for the record,
    whose main is not a local checkout here and does not disagree on that identity."""
    from . import common_local
    recs = records(quiet, require_record=require_record)
    if recs is None:
        return None
    rs = [{"repo": r, "main": m, "real": _real(m)} for r, m in recs]
    real = _real(CONVEYOR_MAIN)
    n = repo_name()
    try:
        gs = _field(_field(_hostjson(), "foreman"), "groups")
    except FileNotFoundError:
        gs = None  # no host file: no groups, as records() reads it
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
    own = next((r for r in rs if r["main"] == CONVEYOR_MAIN or r["real"] == real), None)
    if own is None:
        # A saved identity names the Git host and the owner too, so it goes before the name alone.
        saved = common_local.saved_here(recs)
        own = min((r for r in rs if r["repo"] in saved), key=lambda r: r["repo"] != n, default=None) \
            or next((r for r in rs if n and r["repo"] == n), None)
    if require_record and (own is None or (own["real"] != real and not common_local.remote_record_ok(own))):
        return []
    if own is None:
        return [(CONVEYOR_MAIN.split("/")[-1], CONVEYOR_MAIN)]
    if own_only:
        return [(own["repo"], own["main"])]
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


CLIENTS = ("codex", "opencode", "antigravity")


def terminal(sid):
    return bool(sid and re.fullmatch(r"fm-(" + "|".join(CLIENTS) + r")-[0-9a-f]{32}", sid))


def terminal_live(sid, *, retire=False):
    """Only an exclusive lock blocks a shared probe. Retire under claim.lock after the mark moves."""
    if not terminal(sid):
        return False
    path = f"{FD}/{sid}.lock"
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return False
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size:
            return False
        try:
            fcntl.flock(fd, (fcntl.LOCK_EX if retire else fcntl.LOCK_SH) | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
        if retire and marked() != sid:
            os.unlink(path)
        return False
    finally:
        os.close(fd)


def holds(sid):
    return bool(sid and sid == marked() and (not terminal(sid) or terminal_live(sid)))


def cc_pid(seen=None):
    """The pid (a string) of the Claude Code process this runs under: the nearest ancestor with a sessions/<pid>.json
    (Claude Code's file for a running session); None when there is none. It reads the process table once and walks the
    ancestors in it, saving them in seen for note's waiter check. Bug: one ps for each ancestor made a claim or start slow on a busy
    machine (under the test step's strace, foreman-size.test.sh ran past its time limit)."""
    cc = _env("CLAUDE_CONFIG_DIR", _home() + "/.claude")
    ps = _out(["ps", "-A", "-o", "pid=", "-o", "ppid="], env=dict(os.environ, LC_ALL="C"))
    if not ps:
        return None
    pp = {}
    for line in ps.splitlines():
        w = line.split()
        if len(w) == 2:
            pp[w[0]] = w[1]
    if seen is None:
        seen = set()
    p = str(os.getppid())
    while p in pp and p.isdigit() and int(p) > 1 and p not in seen:
        seen.add(p)
        if os.path.isfile(f"{cc}/sessions/{p}.json"):
            return p
        p = pp[p]
    return None


def host_ssh(*, strict=False):
    """The host file's ssh target. A checked action cannot fall back to local on a broken target."""
    try:
        t = _field(_hostjson(), "ssh")
    except (OSError, ValueError):
        if strict:
            raise
        return ""
    if isinstance(t, str) and SSH_RE.fullmatch(t):
        return t
    if strict and t not in (None, ""):
        raise ValueError(f"Check ssh in {HOSTF}.")
    return ""


def engine_at(main):
    """A shell command that goes to the record's main checkout and sets e to the engine ask runs there. A Mac's SSH shell
    has no Homebrew folder on its PATH, and jq runs before the engine can set its own (as in remote_url_command())."""
    return (f"cd {shlex.quote(main)} && PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\" && "
            "if jq -e \".plugin == null\" .conveyor/project.json >/dev/null 2>&1; then "
            "e=$PWD/conveyor/conveyor.sh; else p=$(if jq -e .plugin.follow .conveyor/project.json >/dev/null 2>&1; "
            f"then jq -er {shlex.quote(PIN)} .git/conveyor-engine.json; else jq -er {shlex.quote(PINNED)} "
            ".conveyor/project.json; fi) && e=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/$p/conveyor/conveyor.sh; fi")


# The processes _limited waits on now: a watcher stopped by TERM (watch_conveyor.py) ends them with it, as one with a
# limit has a process group of its own (start_new_session), which the TERM a stop sends to the watcher's does not reach.
LIVE = []


def _errpipe(err):
    """The stderr of a run that sends it to err: (the fd the run writes, the fd read, or None, the file to close)."""
    if callable(err):
        r, w = os.pipe()
        return w, r
    try:
        return os.open(err, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666), None
    except OSError:
        return subprocess.DEVNULL, None


def _hear(r, sink):
    """Calls sink with each line read from fd r (less its newline) as it comes, until the pipe ends."""
    with os.fdopen(r, "rb") as f:
        for line in f:
            sink(line.decode("utf-8", "surrogateescape").rstrip("\n"))


INHERIT = object()  # err=INHERIT: the run's stderr is this process's own, as a bash command's is


class _NoInput(OSError):
    """The file a run's stdin comes from could not be opened: bash ends such a command 1, before it runs."""


def _start(argv, infile, inherit, w, env, limit):
    """Starts argv for _limited, its stdin the file infile names (else none), its stderr w, which is closed here once
    the run has it, as is the stdin file."""
    try:
        try:
            sin = open(infile, "rb") if infile else subprocess.DEVNULL  # noqa: SIM115 - closed below, once the run has it
        except OSError as e:
            print(f"bash: {infile}: {e.strerror}", file=sys.stderr)
            raise _NoInput(e.errno, e.strerror) from e
        try:
            return subprocess.Popen(argv, stdin=sin, stdout=None if inherit else subprocess.PIPE, stderr=w, env=env,
                                    start_new_session=limit is not None)
        finally:
            if not isinstance(sin, int):
                sin.close()
    finally:
        if isinstance(w, int) and w >= 0:
            os.close(w)


def _limited(argv, limit=None, merge=False, env=None, err=None, infile=None, inherit=False):
    """Runs argv with no stdin (or the file infile names, as `< "$ASK_IN"`), as `timeout -k 2 <limit>` does with a
    limit: in a process group of its own, which is sent TERM at the limit (exit 124) and KILL 2 s after (exit 137);
    with no limit, in this process's group, as bash runs a command, so a TERM to the group (a waiter's stop of the
    watcher, sent from an ask of the tests' seam too) reaches both. (exit, stdout); with inherit, stdout is this
    process's own and comes back "". stderr on stdout with merge, else to err: dropped (None), this process's own
    (INHERIT), added to the file err names, or each line given to the function err as it comes (`2> >(...)`)."""
    w, r = ((subprocess.STDOUT, None) if merge else (subprocess.DEVNULL, None) if err is None
            else (None, None) if err is INHERIT else _errpipe(err))
    try:
        p = _start(argv, infile, inherit, w, env, limit)
    except OSError as e:
        if r is not None:
            os.close(r)
        return (1 if isinstance(e, _NoInput) else 127), ""
    hear = None
    if r is not None:
        hear = threading.Thread(target=_hear, args=(r, err), daemon=True)
        hear.start()
    LIVE.append(p)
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
    finally:
        LIVE.remove(p)
    if hear is not None:
        hear.join(2)  # a process left under the run can hold the pipe open: its lines after that are not waited for
    return rc, (out or b"").decode("utf-8", "surrogateescape")


def askrun(cmd, limit=45, merge=False, err=None, infile=None, inherit=False, *, host=None):
    """Runs the shell command where the record is (over ssh when the host file names a target), stopped at the limit.
    (exit, stdout); stdin, stdout and stderr as _limited takes them."""
    t = host_ssh() if host is None else host
    argv = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", t, cmd] if t else ["bash", "-c", cmd]
    return _limited(argv, limit, merge, err=err, infile=infile, inherit=inherit)


def ask_limit():
    """The ask limit in seconds when none is given: ${ASK_LIMIT:-45}, as `timeout` reads it."""
    try:
        return float(_env("ASK_LIMIT", "45"))
    except ValueError:
        return 45.0


def files_issue(args):
    """Whether the ask's arguments file an issue (card, testissue, parts <parent> --new, planissues), which the
    issue's form is checked for first (common_filing.ask)."""
    return (args[0] in ("card", "testissue", "planissues")
            or args[:1] == ("parts",) and len(args) > 2 and args[2] == "--new")


def ask_line(repo, main, args, e):
    """The shell command an ask of args runs where the record is, in the environment e: the record's engine, with the
    Foreman's mark for control, testissue, suite-plan and push-stop, CONVEYOR_REVIEWRETRY when e sets it, the Foreman's name as the
    retry's for retry (lib.sh ask says why), and for `foreman status` CONVEYOR_FOREMAN_FILED, the newest 500 issues
    this machine's filed.txt notes for the record repo: the status runs where the record is, which has no filed.txt,
    and leaves them out of its Needs-you lines (filed_of())."""
    fm = "CONVEYOR_FOREMAN=1 " if args[0] in ("testissue", "suite-plan", "control", "push-stop") else ""
    if e.get("CONVEYOR_REVIEWRETRY"):
        fm += f"CONVEYOR_REVIEWRETRY={shlex.quote(e['CONVEYOR_REVIEWRETRY'])} "
    if args[0] == "retry":
        fm += "CONVEYOR_RETRYBY=foreman "
    if args[0] == "snapshot" and args[1:] in ((), ("--fresh",)):
        args = ("snapshot", "--live", *args[1:])
    # An unqualified status would apply this record's issue numbers to every project on the host.
    if args == ("foreman", "status"):
        args = (*args, repo)
    if args[:3] == ("foreman", "status", repo):
        filed = filed_of(repo, env=False)[-500:]
        if filed:
            fm += f"CONVEYOR_FOREMAN_FILED={','.join(map(str, filed))} "
    return f'{engine_at(main)} && {fm}CONVEYOR_MAIN={shlex.quote(main)} bash "$e"' + "".join(" " + shlex.quote(a) for a in args)


def ask(repo, main, *args, limit=45, merge=False, err=None, envs=None, infile=None, inherit=False, files=False, host=None):
    """`conveyor.sh <args>` of the record repo, whose main checkout is main, where the record is (askrun), or by
    CONVEYOR_FOREMAN_ASK, the tests' seam, with no limit. (exit, stdout); stdin, stdout and stderr as _limited takes
    them. envs: variables set for this ask alone, as `ASK_LIMIT=10 ask ...` sets them in bash (the seam sees them).
    An ask that files an issue (files_issue) is common_filing.ask's alone, which checks the issue's form first and
    passes files=True: any other caller is refused."""
    if files_issue(args) and not files:
        raise ValueError(f"ask {args[0]} files an issue: common_filing.ask runs it")
    e = dict(os.environ, **(envs or {}))
    if e.get("CONVEYOR_FOREMAN_ASK"):
        env = dict(e, CONVEYOR_REPO=repo, CONVEYOR_MAIN=main, CONVEYOR_CMD=" ".join(args))
        return _limited(["bash", "-c", e["CONVEYOR_FOREMAN_ASK"]], None, merge, env, err, infile, inherit)
    return askrun(ask_line(repo, main, args, e), limit, merge, err, infile, inherit, host=host)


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


def pending_put(text, *, directory=None, late=False):
    """text becomes one pending wake, made beside its place and moved in; False when it is not written. Its name sorts
    after the earlier ones of this process, and ends in -late for a wake due a turn of its own (lib.sh pending_run)."""
    tmp = ""
    folder = PENDING if directory is None else directory
    try:
        os.makedirs(folder, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".put.", dir=folder)
        with os.fdopen(fd, "wb") as f:
            f.write(text.encode("utf-8", "surrogateescape"))
        sec, ns = divmod(time.time_ns(), 10 ** 9)
        name = f"{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime(sec))}-{os.getpid()}-{ns:09d}-{os.path.basename(tmp)[len('.put.'):]}"
        os.rename(tmp, f"{folder}/{name}{'-late' if late else ''}.wake")
    except OSError:
        if tmp:
            try:
                os.unlink(tmp)
            except OSError:
                pass
        return False
    return True


def filed_put(repo, nums):
    """Notes in filed.txt, "<record> <issue>" a line, each issue nums names that the Foreman filed in the record repo
    (its filing hook: filing.py _hold(); `foreman.sh ask`: common_filing.askfiling()), so the Conveyor watcher names no
    such issue as a new held one it did not file (filed_of()). Nothing is said when it cannot be written: that issue then wakes as one the Foreman did not file."""
    if not FD or not nums:
        return
    try:
        with open(FD + "/filed.txt", "a", encoding="utf-8", errors="surrogateescape") as f:
            f.write("".join(f"{repo} {n}\n" for n in nums))
    except OSError:
        pass


def filed_of(repo, env=True):
    """The issue numbers filed.txt notes for the record repo (filed_put()), a list of ints; a line of another shape is
    not read. The number is the last word: a record's name can hold a space (a checkout folder's name). With env, the
    numbers of CONVEYOR_FOREMAN_FILED come first: the Foreman's own filed.txt for this record, which its ask sends
    with `foreman status` (ask_line()); a value that is not numbers between commas is ignored."""
    v = os.environ.get("CONVEYOR_FOREMAN_FILED", "") if env else ""
    out = [int(n) for n in v.split(",")] if re.fullmatch(r"[1-9][0-9]*(,[1-9][0-9]*)*", v) else []
    for x in _read(FD + "/filed.txt", whole=True).split("\n"):
        w = x.rsplit(" ", 1)
        if len(w) == 2 and w[0] == repo and re.fullmatch(r"[1-9][0-9]*", w[1]):
            out.append(int(w[1]))
    return out


def recmain(repo):
    """The main checkout of the record named repo, of mine first, then of every record; None when none names it."""
    for r, m in (mine(quiet=True) or []) + (records(quiet=True) or []):
        if r == repo and m:
            return m
    return None


def foreman(sid):
    """Whether session sid is the Foreman: the marked one, or, while no session was ever marked, any when the launcher
    set CONVEYOR_FOREMAN=1."""
    return holds(sid) or (not terminal(sid) and not os.path.exists(MARK) and os.environ.get("CONVEYOR_FOREMAN") == "1")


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
    c = _local_checkout.remote_url_command(main)
    rc, u = _limited(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", t, c], 10)
    return slug_of(u.rstrip("\n")) if rc == 0 else None


def plugin_repo(root=None):
    """The plugin's own repository, owner/name in lower case (slug_of), as the plugin.json of the plugin folder root
    (this plugin's by default) names it (its repository, a URL or {url}); None when it names none or does not read."""
    try:
        with open(os.path.join(root or os.path.join(CODE, ".."), ".claude-plugin", "plugin.json"), encoding="utf-8") as f:
            u = _field(json.loads(f.read()), "repository")
    except (OSError, ValueError):
        return None
    u = _field(u, "url") if isinstance(u, dict) else u
    return slug_of(u) if isinstance(u, str) else None


def plugin_home():
    """Whether one of the Foreman's projects (mine) is the plugin's own repository: its checkout's remote (ledger) is
    the one this plugin's plugin.json names (plugin_repo), owner and name alike (case aside). A record whose main is on
    another host (its belt runs there) is read from the checkout this runs for. There the Foreman files a plugin problem
    itself (stop.py, context.py)."""
    want = plugin_repo()
    if not want:
        return False
    for repo, main in mine(quiet=True) or []:
        m = ledger(repo, main) if main else None
        if m is not None and repo_slug(m) == want:
            return True
    return False


# The open lines of state.md (archive.py's split): an item starts at a line beginning '- DONE', or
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
    """Whether the line names an owed check (common_wake.owed_lines): the word OWED in capitals, and "check",
    "beside", "compare" or "list differences", each a whole word ("checklist" names no check)."""
    return bool(re.search(r"(?:^|[\W_])OWED(?:[\W_]|$)", line)
                and re.search(r"(?:^|[\W_])(?:check|beside|compare|list differences)(?:[\W_]|$)", line.lower()))


def blocked_now(repos, both=False):
    """The blocked cards of each record named, as `conveyor.sh health` reads them now: {<repo>: [{ref, card, since,
    why}]}, each followed by health's asks (why "asks: <the question, its first 200 characters>"). A record whose health
    does not read, or gives no blocked list, is not in it. With both: {blocked: that, waiting: the same of the cards
    health holds waiting for the owner's yes}."""
    now, wnow = {}, {}
    for repo in repos:
        main = recmain(repo) if repo else None
        rc, out = ask(repo, main, "health") if main else (1, "")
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
    if rn is not None and _fresh(s):
        hb = [x for x in rn["blocked"] if isinstance(x, dict) and isinstance(x.get("card"), str)]
    return {r: [_cardrow(x, _reason(x)) for x in (hb if isinstance(hb, list) else []) if isinstance(x, dict)]}


def _fresh(s):
    """Whether _kept reads the blocked cards of the kept value s from its recordsNow alone (it has both lists, and a
    health object), read when the status printed it, not when the snapshot was built."""
    rn = g(s, "recordsNow")
    return isinstance(rn, dict) and all(isinstance(rn.get(k), list) for k in ("blocked", "waiting")) \
        and isinstance(g(s, "health"), dict)


def _read_at(s, saved):
    """When the host read the blocked cards of the kept value s, as an epoch second: for a value _fresh reads, its
    recordsReadAt (snapprint, commands/snapshot.sh, takes that time just before it reads recordsNow, so it is never
    after the read), or for an older engine's print with none, its snapshotAt: the kept file's time, which snapprint
    reads before recordsNow. Not snapshotAt + snapshotAge: snapprint takes snapshotAge after recordsNow is read, so
    that print time can fall after a wake that came after the read. Else its health time, and the file's save time
    (saved) only for a value with neither."""
    if _fresh(s):
        read, at = g(s, "recordsReadAt"), fromdate_or(g(s, "snapshotAt"))
        if isnum(read) and read > 0:
            return read
        if at is not None:
            return at
    return fromdate_or(g(s, "health", "time"), saved)


def keptblocked(live, repos, after=None):
    """The blocked cards of the watcher's kept snapshot ($FD/conveyor-snapshot-<repo>.json) of each record named that
    live (blocked_now's object) does not hold, in blocked_now's form; a record with no snapshot kept gives nothing, nor,
    when after (an epoch second) is given, a value the host did not read after it (_read_at): by the time its blocked
    cards were read, which a slow status can save long after: a records read of the status's own (recordsNow) is dated
    by its recordsReadAt, not by the older health time of the build."""
    out = {}
    for r in repos:
        if not r or r in live:
            continue
        try:
            with open(f"{FD}/conveyor-snapshot-{r}.json", encoding="utf-8", errors="surrogateescape") as f:
                saved, vs = os.fstat(f.fileno()).st_mtime, values(f.read(), whole=False)
        except OSError:
            continue
        for v in vs:
            try:
                if after is not None and not (_read_at(v, saved) > after):
                    continue
                out.update(_kept(v, r))
            except JqError:
                pass
    return out


def report_term_state(state, detail="", *, prompt=None, clear_prompt=None):
    """Report live Foreman terminal state to conveyor-term tmux options."""
    if not (os.environ.get("TMUX") and os.environ.get("TMUX_PANE")):
        return
    script = os.path.join(os.path.dirname(CODE), "hooks", "term-state.sh")
    argv = ["bash", script, "set"]
    if prompt is not None:
        argv.extend(["--prompt", json.dumps(prompt, separators=(",", ":"))])
    if clear_prompt is not None:
        argv.extend(["--clear-prompt", clear_prompt])
    argv.append(state)
    if detail:
        argv.append(detail)
    try:
        subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=2, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass


_WAKE_EXPORTS = frozenset({"recheck", "renewnotes", "restuck", "retryable", "rrheld", "setasidekeep", "status_tail"})


def __getattr__(name):
    """Re-export the wake and local-checkout helpers without circular imports at module load time."""
    if name in _WAKE_EXPORTS:
        from . import common_wake
        return getattr(common_wake, name)
    if name == "local_checkout":
        from . import common_local
        return common_local.local_checkout
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
