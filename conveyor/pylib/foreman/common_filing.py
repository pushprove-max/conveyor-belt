# SPDX-License-Identifier: Apache-2.0
"""The functions that foreman.sh's ask and its filing hooks use, ported from conveyor/foreman/lib.sh by the same
names (ask, benefit_line and askfiling keep a bash twin there, which says why, for the waiter's health reads and pollwait.sh's note renewals): the
whole ask (ask, with the checks of an issue the Foreman files,
benefit_line, and askfiling), and the filing hooks' shared state in the folder of filings SF for the Bash call TID
(ends, mark, unmark, kept_file, kept_put, kept_hold). SF and TID are set by the caller (main.py)."""
import contextlib
import hashlib
import os
import re
import secrets
import shlex
import stat
import sys
import tempfile
import time

from ..snapshot.jqv import todate
from . import (
    common,
    filing_actions,
    filing_data,
    filing_plan,
    plan_options,
    plugin_issue,
    run,
)
from .filing_donewhen import issueform

SF: str = ""  # the folder of filings, beside the host file
TID: str = ""  # the Bash call a filing or filed hook is for
GHWAIT = 60  # gh_write()'s own limit on gh (lib/issues.sh): a filing ask's limit is the ask limit and this more
# for each gh_write() of each issue it files: its create and the edit that takes its built label off at its hold
# (cardnew(), testissue(), lib/testaction.sh; heldissues(), commands/parts.sh), and each child also its attach to
# the parent (attachparts(), lib/slices.sh): the read of its id, then the write, each with the same limit on gh
GHWRITES = 2
GHATTACH = 2
LINK = re.compile(r"[^\s]*/issues/[0-9]+")
# The line of an issue that a split or a plan filed: its link on GitHub (ref is its number), else `conveyor: filed
# <key>[ <link>]` (heldissues(), commands/parts.sh).
FILED = re.compile(r"(?:\S*/issues/(?P<gh>[0-9]+)|conveyor: filed (?P<key>(?:#|[A-Za-z][A-Za-z0-9_]*-)(?P<no>[0-9]+))(?: \S+)?)")


def last_line(text):
    """${text##*$'\\n'}: the text after its last newline."""
    return text.rsplit("\n", 1)[-1]


def _lines(path):
    """The lines of the file as `while read -r` reads them (a last line with no newline is not read); [] with none."""
    t = common._read(path, whole=True)
    return t.split("\n")[:-1] if t else []


def has(path, line):
    """`grep -qxF -- <line> <path>`: whether a whole line of the file is line."""
    t = common._read(path, whole=True)
    return bool(t) and line in t.removesuffix("\n").split("\n")


def benefit_line(body, who=""):
    """Whether a line of body starts with `Benefit:` or `Guards:` and some text; else says so on stderr, after who (a
    split's or plan's "part <k>: " or "issue <k>: ", so the refusal names the body)."""
    if any(re.match(r"[ \t\r\f\v]*(Benefit|Guards):\s*\S", x) for x in body.split("\n")):
        return True
    print(f'foreman: not filed: {who}the body has no line "Benefit: <the live case it fixes, or the gain as measured>" or '
          '"Guards: <the risk>". Add one and file it again.', file=sys.stderr)
    return False


def _limit(lim):
    """The ask limit as `timeout` reads it: whole seconds, else a fraction of them; 45 when it is neither."""
    try:
        return int(lim)
    except ValueError:
        try:
            return float(lim)
        except ValueError:
            return 45


def _bodies(args, main, project=""):
    """The check of a filing ask's bodies: each must have a benefit line, pass issueform and then the mockup Controls
    check (filing_actions.issue_no_actions; issueform has read the body's fences) and the Data check
    (filing_data.issue_no_data, read in the main checkout main, None when it is on the build host, filing_data.here; a body of `parts` or `planissues` may name another part
    of the same ask as a writer). The number of a split's parts (`parts <parent> --new <title> <body>...`) or of a
    plan's issues (`planissues <plan file> [<options>] <title> <body>...`), 0 for one issue; None, said on stderr, when one fails."""
    if args[0] not in ("parts", "planissues"):
        if not benefit_line(args[-1]):
            return None
        ok, why, _ = issueform(args[-1])
        why = why if not ok else _drawn(common.unfenced(args[-1]), main, 0, 0, project)
        if why:
            print(f"foreman: not filed: {why}", file=sys.stderr)
            return None
        return 0
    k, w = 0, "part" if args[0] == "parts" else "issue"
    bodies = args[4::2] if args[0] == "parts" else args[plan_options.first_title(args[1:]) + 2::2]
    for b in bodies:
        k += 1
        if not benefit_line(b, f"{w} {k}: "):
            return None
        ok, why, _ = issueform(b)
        why = why if not ok else _drawn(common.unfenced(b), main, k, len(bodies), project)
        if why:
            print(f"foreman: not filed: {w} {k}: {why}", file=sys.stderr)
            return None
    return k


def _drawn(text, main, part, parts, project=""):
    """The refusal of the Controls check, else of the Data check, of a body with its fences out; None when both pass."""
    return filing_actions.issue_no_actions(text) or filing_data.issue_no_data(text, main, part, parts, project=project)


def _filing_limit(limit, parts, plan=False, umbrella=False):
    children = (parts - 1 if umbrella else 0) if plan else parts
    return limit + GHWAIT * (GHWRITES * (parts or 1) + GHATTACH * children)


def _read_plan(plan, plan_bytes=None, plan_sha=""):
    if plan_bytes is None:
        try:
            with open(plan, "rb") as f:
                data = f.read(filing_plan.PLAN_MAX + 1)
        except OSError:
            return None, f"the plan {plan} is not a file that can be read: nothing filed", 1
    else:
        data = plan_bytes
    if len(data) > filing_plan.PLAN_MAX:
        return None, f"the plan {plan} is over 1 MiB ({filing_plan.PLAN_MAX} bytes): nothing filed", 2
    if plan_sha and hashlib.sha256(data).hexdigest()[:12] != plan_sha:
        return None, f"the plan {plan} changed after approval: nothing filed", 2
    return data, "", 0


_PLAN_READER = (
    "import os,sys; n=int(sys.argv[1]); p=sys.argv[2]; "
    "fd=os.open(p,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600); r=n\n"
    "try:\n"
    " while r>0:\n"
    "  b=os.read(0,min(65536,r))\n"
    "  if not b: sys.exit('plan upload truncated')\n"
    "  v=memoryview(b)\n"
    "  while v: v=v[os.write(fd,v):]\n"
    "  r-=len(b)\n"
    "finally: os.close(fd)"
)


_BREW_BIN = ("/opt/homebrew/bin", "/usr/local/bin")


def _plan_remote_cmd(repo, main, args, e, data_len, dname, name):
    """Build one remote shell command that sets up the engine env, reads data_len plan bytes, runs planissues, and
    removes $d."""
    token = f"__CONVEYOR_PLAN_{dname}__"
    inner = common.ask_line(repo, main, (args[0], token, *args[2:]), e)
    head = common.engine_at(main) + " && "
    qtoken = shlex.quote(token)
    if not inner.startswith(head) or inner.count(qtoken) != 1:
        return ""
    run_cmd = inner.removeprefix(head).replace(qtoken, f'"$rp/"{shlex.quote(name)}', 1)
    brew_path = ":".join(shlex.quote(d) for d in _BREW_BIN)
    reader = shlex.quote(_PLAN_READER)
    qname = shlex.quote(name)
    return (
        f'td=$(cd -- "${{TMPDIR:-/tmp}}" && pwd -P) || exit; '
        f'{head}'
        f'd="$td/{dname}" && '
        'umask 077 && mkdir -- "$d" || exit; '
        'trap \'rm -rf -- "$d"\' EXIT HUP INT TERM; '
        'rp=$(cd -- "$d" && pwd -P) && '
        f'PATH={brew_path}:"$PATH" python3 -S -c {reader} {data_len} "$rp/"{qname} || exit; '
        f'{run_cmd}'
    )


def _read_mockup(infile):
    """Read optional mockup bytes (at most MOCKUP_MAX + 1); return (bytes, error, rc)."""
    if not infile:
        return b"", "", 0
    from .step import Pause

    try:
        limit = filing_plan._mockup_max()
    except Pause as exc:
        return b"", str(exc), 1
    try:
        with open(infile, "rb") as src:
            st = os.fstat(src.fileno())
            if stat.S_ISREG(st.st_mode) and st.st_size > limit:
                return b"", f"the mockup {infile} is larger than {limit} bytes: nothing filed", 2
            mockup = src.read(limit + 1)
    except OSError:
        return b"", f"the mockup {infile} is not a file that can be read: nothing filed", 1
    if len(mockup) > limit:
        return b"", f"the mockup {infile} is larger than {limit} bytes: nothing filed", 2
    return mockup, "", 0


def ask(repo, main, *args, limit=None, capture=False, merge=False, err=common.INHERIT, envs=None, host=None,
        copy_plan=False, on_plan=None, plan_bytes=None, plan_sha=""):
    """lib.sh ask: one Conveyor command of a record, where the record is (common.ask), reading the file ASK_IN names
    (else nothing). Its stdout is this process's own, or comes back with capture (stderr with it with merge, else to
    err: this process's own by default). An issue it files (card, testissue, parts <parent> --new, planissues) is refused (exit
    2, nothing filed) when a body has no benefit line (benefit_line), fails issueform, the mockup Controls check
    or the Data check (_bodies), or concerns Conveyor itself in a host project (plugin_issue.refusal).
    For planissues without --mockup, filing_plan.mockup_left checks the Claude session for a mockup or an
    owner exemption. The terminal passes host after filing_plan.terminal checks its turn history. (exit, stdout)."""
    e = dict(os.environ, **(envs or {}))
    infile = e.get("ASK_IN") or None
    lim = _limit(limit if limit is not None else e.get("ASK_LIMIT") or "45")
    target = None if e.get("CONVEYOR_FOREMAN_ASK") else (common.host_ssh() if host is None else host)

    def report(result):
        if result[0] in (124, 137) and err is common.INHERIT and not merge:
            if target:
                print(f"foreman: the local ssh call for {args[0]} ended at its {lim}-second limit; "
                      f"the remote command can still be running on {target}. "
                      f"Check it with foreman.sh ask {repo} health or ssh {target} \"ps -ef | grep '[c]onveyor.sh'\"",
                      file=sys.stderr)
            else:
                print(f"foreman: {args[0]} was stopped at its {lim}-second limit", file=sys.stderr)
        return result

    kw = {"merge": merge, "err": None if merge else err, "envs": envs, "infile": infile, "inherit": not capture}
    if e.get("CONVEYOR_FOREMAN_ASK") or not common.files_issue(args):
        return report(common.ask(repo, main, *args, limit=lim, files=True, host=target, **kw))
    if not isinstance(lim, int):
        print(f"foreman: ask: ASK_LIMIT {lim} is not a whole number of seconds", file=sys.stderr)
        return 1, ""
    k = _bodies(args, filing_data.here(main), repo)
    if k is None:
        return 2, ""
    why = "" if host is not None else filing_plan.mockup_left(args)
    if why:
        print(f"foreman: not filed: {why}", file=sys.stderr)
        return 2, ""
    plan = args[0] == "planissues"
    preview = umbrella = False
    if plan and k:
        mode, has_umbrella = plan_options.options(args[1:])
        preview = args[mode + 1] == "--check"
        umbrella = has_umbrella and not preview
    if k != 0 or args[0] not in ("parts", "planissues"):
        why, note = plugin_issue.refusal(repo, main, "", "\n".join(args[1:]), preview=preview)
        if why:
            print(f"foreman: not filed: {why}", file=sys.stderr)
            return 2, ""
        if note:
            print(f"foreman: {note}", file=sys.stderr)
    if args[0] in ("parts", "planissues") and k == 0:  # no body: nothing is filed, so it runs as any other ask
        cmd = common.ask_line(repo, main, args, e)
        return report(common.askrun(cmd, lim, err=common.INHERIT, infile=infile, inherit=True, host=target))
    if plan and (copy_plan and target or plan_bytes is not None or plan_sha):
        data, why, prc = _read_plan(args[1], plan_bytes=plan_bytes, plan_sha=plan_sha)
        if prc != 0:
            print(f"foreman: ask: planissues: {why}", file=sys.stderr)
            return prc, ""
        if copy_plan and target:
            dname = f"conveyor-plan.{secrets.token_hex(16)}"
            name = os.path.basename(args[1])
            cmd = _plan_remote_cmd(repo, main, args, e, len(data), dname, name)
            if not cmd:
                print("foreman: ask: planissues: could not build remote plan command: nothing filed", file=sys.stderr)
                return 1, ""
            mockup, err_msg, mrc = _read_mockup(infile)
            if mrc != 0:
                print(f"foreman: ask: planissues: {err_msg}", file=sys.stderr)
                return mrc, ""
            with contextlib.ExitStack() as stack:
                try:
                    tmp = stack.enter_context(tempfile.NamedTemporaryFile())
                    tmp.write(data)
                    if mockup:
                        tmp.write(mockup)
                    tmp.flush()
                except OSError as exc:
                    print(f"foreman: ask: planissues: could not stage the plan input ({exc.strerror}): nothing filed",
                          file=sys.stderr)
                    return 1, ""
                if on_plan is not None:
                    on_plan((dname, name))
                return askfiling(repo, cmd, lim, k, tmp.name, plan, umbrella=umbrella, host=host), ""
        orig_plan = os.path.realpath(args[1])
        if any(ord(c) < 32 or ord(c) == 127 for c in orig_plan):
            print(f"foreman: ask: planissues: {args[1]} is not a plan file that can be read: nothing filed",
                  file=sys.stderr)
            return 2, ""
        local_dir = tempfile.TemporaryDirectory(prefix="conveyor-plan.")
        try:
            lplan = os.path.join(os.path.realpath(local_dir.name), os.path.basename(args[1]))
            with open(lplan, "wb") as f:
                f.write(data)
            if on_plan is not None:
                on_plan(orig_plan)
            rewrite_plan = (lplan, orig_plan)
            args = (args[0], lplan, *args[2:])
            cmd = common.ask_line(repo, main, args, e)
            return askfiling(repo, cmd, lim, k, infile, plan, umbrella=umbrella, host=host,
                             rewrite_plan=rewrite_plan), ""
        finally:
            local_dir.cleanup()
    cmd = common.ask_line(repo, main, args, e)
    return askfiling(repo, cmd, lim, k, infile, plan, umbrella=umbrella, host=host), ""


def _planfailed(repo, how, rc, u, umbrella):
    """askfiling of a `planissues` that failed (rc): the issues filed before it stopped (u, "#<n>" by spaces) stay,
    and only the rest are owed. Says which were filed, or, stopped or cut off before a link, to look for them; rc."""
    if u:
        print(f"foreman: the plan's filing {how} after it filed {u}: do not file those again. Check each is held, "
              "and tell the owner which issues of the plan are not filed: a second planissues run checks the plan "
              "against its own bodies only", file=sys.stderr)
    elif rc in (124, 137, 255):
        print(f"foreman: the plan's filing {how} before it printed an issue link: look for its issues in {repo} "
              "before you file them again", file=sys.stderr)
    else:
        return rc
    if umbrella:
        print(f"foreman: check the umbrella and attach any missing children with "
              f"foreman.sh ask {repo} parts <parent> <issue>...", file=sys.stderr)
    return rc


def askfiling(repo, cmd, limit, parts, infile, plan=False, *, umbrella=False, host=None, rewrite_plan=None):
    """lib.sh askfiling: allow GHWAIT for each gh call to file issues and attach children
    (parts: a split's number of parts, a plan's number of issues, or 0 for one issue).
    It prints the command's output; failed after the issue's link (or a split's
    parts, or a plan's issues), it says what was filed and must not be filed again."""
    lim = _filing_limit(limit, parts, plan, umbrella)
    rc, out = common.askrun(cmd, lim, err=common.INHERIT, infile=infile, host=host, merge=host is not None)
    out = out.rstrip("\n")
    if rewrite_plan and out:
        src, dst = rewrite_plan
        prefix = f"Plan filed: {src} "
        out = "\n".join(f"Plan filed: {dst} {line[len(prefix):]}" if line.startswith(prefix) else line
                        for line in out.split("\n"))
    if out:
        print(out, flush=True)
    links = [x for x in out.split("\n") if LINK.fullmatch(x)] if out else []
    # Each issue it filed, ended well or not, is the Foreman's own: the watcher's wake of new held issues leaves it out.
    filed = [m for x in out.split("\n") if (m := FILED.fullmatch(x))]
    common.filed_put(repo, [m["gh"] or m["no"] for m in filed])
    if rc == 0:
        return 0
    how = {124: f"was stopped at its {lim}-second limit", 137: f"was stopped at its {lim}-second limit",
           255: "lost its connection to the host"}.get(rc, f"ended {rc}")
    u = " ".join(m["key"] or "#" + m["gh"] for m in filed)  # the issues a split or a plan filed, "#<n>" or the key each
    if parts and plan:
        return _planfailed(repo, how, rc, u, umbrella)
    if parts:  # `parts --new`: the parts filed before it stopped stay; only the rest are owed
        if u:
            print(f"foreman: the split {how} after it filed {u}: do not file those again. Check each is attached to the "
                  "parent and held, file only the parts after them (each with a Depends on: line on the one before it), "
                  f"and attach each one you file before you hold it, with foreman.sh ask {repo} parts <parent> <issue>...",
                  file=sys.stderr)
        elif rc in (124, 137, 255):
            print(f"foreman: the split {how} before it printed an issue link: look for its parts in {repo} before you "
                  "file them again", file=sys.stderr)
        return rc
    if links:  # a line that is the link alone: a title can end in one
        u = links[-1]
        print(f"foreman: the filing {how} after it filed {u}: do not file it again. Its hold may not be in: hold it "
              f"(foreman.sh ask {repo} control hold {u.rsplit('/', 1)[1]}) unless the owner has said yes, and take its "
              "built label off", file=sys.stderr)
        return 0
    if any(x.startswith("Card queued with no GitHub issue: ") for x in out.split("\n")):
        print(f"foreman: the filing {how} after it queued its card with no GitHub issue: the card is in the record, do "
              "not order it again", file=sys.stderr)
        return 0
    if rc in (124, 137, 255):
        print(f"foreman: the filing {how} before it printed an issue link: look for the issue in {repo} before you "
              "file it again", file=sys.stderr)
    return rc


def recmain(repo, recs):
    """The main of the record named repo in recs, [(repo, main)]; "" with none."""
    return next((m for r, m in recs if r == repo), "")


def _ended(fin):
    """ends' first part: each end left in $SF/ended takes the first line of fin that is it (its first 3 fields), and
    is removed once fin is written."""
    try:
        ended = sorted(os.listdir(SF + "/ended"))
    except OSError:
        ended = []
    for n in ended:
        f = f"{SF}/ended/{n}"
        if not os.path.isfile(f):
            continue
        end = common._read(f)
        try:
            with open(fin, encoding="utf-8", errors="surrogateescape") as o:
                rows = o.read()
        except OSError:
            continue
        rows = rows.removesuffix("\n").split("\n") if rows else []
        i = next((j for j, x in enumerate(rows) if x == end or x.startswith(end + "\t")), None)
        ins = "\n".join(rows if i is None else rows[:i] + rows[i + 1:]).rstrip("\n")
        try:
            with open(fin, "w", encoding="utf-8", errors="surrogateescape") as o:
                o.write(ins + "\n" if ins else "")
            os.unlink(f)
        except OSError:
            pass


def _at(line):
    """The time a line of $SF/in was added (its 4th field, epoch seconds); None for an older engine's, with none."""
    f = line.split("\t")
    return int(f[3]) if len(f) > 3 and re.fullmatch(r"[0-9]+", f[3]) else None


def in_mtime():
    """$SF/in's mtime, epoch seconds; None when it does not read."""
    try:
        return int(os.stat(SF + "/in").st_mtime)
    except OSError:
        return None


def keep_mtime(m):
    """After this engine wrote $SF/in, its mtime is m again (its mtime before the write) while an older engine's line
    is in it: such a line has no time and takes its age from the mtime, so a write of this engine must not make it young
    (a refused filing's line would then keep start held for good while filings come under 600 s apart)."""
    if m is None:
        return
    try:
        rows = common._read(SF + "/in", whole=True)
    except OSError:
        return
    if any(_at(x) is None for x in rows.split("\n") if x):
        try:
            os.utime(SF + "/in", (m, m))
        except OSError:
            pass


def _seen_read(path):
    """First-seen epoch seconds recorded for older engines' 3-field rows in $SF/in ({row: epoch})."""
    out = {}
    for x in common._read(path, whole=True).split("\n"):
        row, sep, ts = x.rpartition("\t")
        if sep and row and re.fullmatch(r"[0-9]+", ts):
            out[row] = int(ts)
    return out


def _seen_sync(path, seen):
    """Persist first-seen times for remaining 3-field rows, or remove path when none remain."""
    try:
        if not seen:
            os.unlink(path)
        else:
            with open(path, "w", encoding="utf-8", errors="surrogateescape") as o:
                o.writelines(f"{k}\t{v}\n" for k, v in seen.items())
    except OSError:
        pass


def ends():
    """Under the shared lock: each end left in $SF/ended takes its line from $SF/in (its first 3 fields); a line added
    over 600 s ago (its 4th field, epoch seconds; with none, as an older engine's, the earliest of the file's mtime,
    which this engine's writes leave as it was via keep_mtime(), and the first-seen time kept in $SF/seen so a pinned
    older engine's later write without keep_mtime() cannot make a seen row young again) is dropped, said on
    stderr (a call another hook refused gets no filed hook); a line kept is kept whole, as an older engine ends its own
    by the whole line."""
    fin, fseen = SF + "/in", SF + "/seen"
    m = in_mtime()
    _ended(fin)
    keep_mtime(m)
    try:
        rows = common._read(fin, whole=True)
    except OSError:
        rows = ""
    if not rows or m is None:
        _seen_sync(fseen, {})
        return
    now, seen, next_seen, keep, gone = common.filing_now(), _seen_read(fseen), {}, [], []
    for x in rows.removesuffix("\n").split("\n"):
        at = _at(x)
        eff = (min(m, seen[x]) if x in seen else m) if at is None else at
        if now - eff > 600:
            gone.append(x.split("\t")[0])
        else:
            keep.append(x)
            if at is None:
                next_seen[x] = eff
    if not gone:
        _seen_sync(fseen, next_seen)
        return
    try:
        with open(fin, "w", encoding="utf-8", errors="surrogateescape") as o:
            o.writelines(x + "\n" for x in keep)
    except OSError:
        return
    _seen_sync(fseen, next_seen)
    keep_mtime(m)
    print(f"foreman filing: a filing of session {' '.join(gone)} had no filed hook in 600 s (another hook refused its "
          f"call, or its session ended); it no longer holds new issues ({SF}/in)", file=sys.stderr)


def mark(repo, main):
    """Before a command that may file an issue runs, marks the record (control filing on), listed in $SF/marked, so
    its loop holds every issue opened from now on from its first sight, a follow-up too (adopted(), lib/control.sh),
    which it otherwise passes over: else it could pick a follow-up the command filed before filed holds it. An engine
    before the mark (the record's pin) refuses it as a usage error (2): its loop reads no mark and passes over a
    follow-up, so that is not marked either. (0, "") once marked; else (the record command's status, 124 at the ask
    limit, and why it is not marked)."""
    rc, c = ask(repo, main, "control", "filing", "on", capture=True, merge=True)
    c = c.rstrip("\n")
    if rc != 0:
        if rc == 2 and "usage: conveyor.sh control" in c:
            c = "its engine has no control filing; update the engine it runs"
        return rc, last_line(c)
    f = SF + "/marked"
    if not has(f, repo):
        try:
            with open(f, "a", encoding="utf-8", errors="surrogateescape") as o:
                o.write(repo + "\n")
        except OSError:
            return 1, ""
    return 0, ""


def unmark():
    """Under the shared lock, once no filing is in flight (queue_again): takes each listed mark off (control filing
    off, which holds what was opened since it was set, a follow-up too); a record in $SF/held is passed over, as its
    Queue (control start queue filed) takes the mark off too. The records whose mark stays, still listed, each a line."""
    left = []
    recs = common.records(quiet=True) or []
    for repo in _lines(SF + "/marked"):
        if not repo or has(SF + "/held", repo):
            continue
        main = recmain(repo, recs)
        ok = False
        if main:
            rc, c = ask(repo, main, "control", "filing", "off", capture=True, merge=True)
            ok = rc == 0 or rc == 2 and "usage: conveyor.sh control" in c
        if not ok:
            left.append(repo)
    try:
        if not left:
            os.unlink(SF + "/marked")
        else:
            with open(SF + "/marked", "w", encoding="utf-8", errors="surrogateescape") as o:
                o.writelines(x + "\n" for x in left)
    except OSError:
        pass
    return "".join(x + "\n" for x in left)


def kept_file():
    """This filing's list of the records that started new issues held before it began (the owner's Held): the UTC
    time it began on its first line, a record a line after. No filing ends that Held, so no Queue of filed's holds what
    the command files there, and once its mark is off (unmark) the loop's own hold passes over a follow-up (adopted(),
    lib/control.sh): kept_hold holds them."""
    # Terminal call numbers repeat across projects sharing the host's filing folder.
    key = f"{run.SID}-{TID}" if common.terminal(run.SID) else TID
    return f"{SF}/kept-{re.sub(r'[^A-Za-z0-9_-]', '_', key)}"


def kept_put(recs):
    """Writes the list, timed now (CONVEYOR_NOW when it is a number), before the command runs; False when not."""
    try:
        t = float(os.environ.get("CONVEYOR_NOW", ""))
    except ValueError:
        t = time.time()
    try:
        with open(kept_file(), "w", encoding="utf-8", errors="surrogateescape") as o:
            o.write(todate(t) + "\n" + "".join(x + "\n" for x in recs))
    except OSError:
        return False
    return True


def kept_hold(recs):
    """In each record of the list, every open issue opened since the filing began is held (control adopt since); a
    line for each record where it was not. The list is removed."""
    k, out = kept_file(), []
    t = common._read(k, whole=True)
    if t:
        rows = t.removesuffix("\n").split("\n")
        for repo in rows[1:]:
            main, c = recmain(repo, recs), "no record of that name"
            if main:
                rc, c = ask(repo, main, "control", "adopt", "since", rows[0], capture=True, merge=True)
                if rc == 0:
                    continue
            out.append(f"the issues filed in {repo} since {rows[0]} ({last_line(c.rstrip(chr(10)))})")
    try:
        os.unlink(k)
    except OSError:
        pass
    return out
