# SPDX-License-Identifier: Apache-2.0
"""The Foreman's role at a session's start and by claim: foreman.sh start, claim, off and words (main.py says what
each does). A terminal holds its lock. Without a Claude Code sessions/<pid>.json holder, a verified waiter and its
live session process hold the role. Interactive Antigravity uses its delivery lease instead.
A Claude holder is gone when its transcript (projects/*/<id>.jsonl) has not been written
for GONE seconds: 24 hours, as its waiter wakes a live Foreman at least every 23 (waiter.sh)."""
import contextlib
import glob
import io
import json
import os
import re
import subprocess
import sys
import time

from ..snapshot.facts import research_reports, research_worktree
from ..snapshot.jqv import opt, timegm, tostring
from ..snapshot.timesplan import bashq
from . import common, common_claim, common_wake, lane_files, run, step
from .common_claim import claim, claim_, claude_rec, told
from .context import browser_line, context, mockup_steps_line, owner_rules_update

GONE = 86400


def plugin_root():
    """The plugin's folder: CLAUDE_PLUGIN_ROOT, else the one this engine is in."""
    return os.environ.get("CLAUDE_PLUGIN_ROOT") or os.path.realpath(os.path.join(common.CODE, ".."))


def _first(path):
    """`read -r x < <path>`: the file's first line, its outer blanks dropped; "" when it does not read."""
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            return f.readline().strip(" \t\n")
    except OSError:
        return ""


def _json(path):
    """The first JSON value of the file; None when it does not read."""
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            return json.JSONDecoder().raw_decode(f.read().lstrip())[0]
    except (OSError, ValueError):
        return None


def _alive(pid):
    """`kill -0 <pid>`: whether pid (a string) is a process this user may signal."""
    if not re.fullmatch(r"[1-9][0-9]*", pid or ""):
        return False
    try:
        os.kill(int(pid), 0)
    except (OSError, OverflowError, ValueError):
        return False
    return True


def _date(t, fmt="%Y-%m-%d %H:%M %Z"):
    """p_date of epoch seconds t, in local time."""
    return time.strftime(fmt, time.localtime(t))


# --- whether the marked session runs ------------------------------------------------------------------------------

def holders(sid):
    """[(pid, started in epoch seconds or "")] for each running Claude process holding the session."""
    out = []
    for f in sorted(glob.glob(glob.escape(run.cc()) + "/sessions/*.json")):
        if f'"{sid}"' not in run.cat(f):
            continue
        v = _json(f)
        p = opt(v, "pid")
        if not isinstance(v, dict) or v.get("sessionId") != sid or not isinstance(p, (int, float)) or isinstance(p, bool) \
                or p <= 0:
            continue
        s = v.get("startedAt")
        st = str(int(s // 1000)) if isinstance(s, (int, float)) and not isinstance(s, bool) else ""
        pid = tostring(p)
        if _alive(pid) and "Z" not in (common._out(["ps", "-o", "stat=", "-p", pid]) or ""):
            out.append((pid, st))
    return out


def written(sid):
    """When the session's transcript was last written (epoch seconds), None with none."""
    n = 0
    for f in glob.glob(glob.escape(run.cc()) + "/projects/*/" + glob.escape(sid) + ".jsonl"):
        try:
            n = max(n, int(os.stat(f).st_mtime))
        except OSError:
            pass
    return n or None


def _waiter_for(sid):
    fields = _first(common.FD + "/waiter.pid").split()
    return (fields[0], fields[2]) if len(fields) == 4 and fields[3] == sid else ("", "")


def running(sid):
    """Whether the session is not gone."""
    if common.terminal(sid):
        return common.terminal_live(sid)
    from . import native
    lease = native.current(sid)
    if lease:
        native._status(lease, int(time.time()))
        return lease["state"] != "EXPIRED"
    if holders(sid):
        w = written(sid)
        return w is None or int(time.time()) - w <= GONE
    # Clients without Claude's session files can still have a waiter.
    pid, session = _waiter_for(sid)
    if not _alive(session):
        return False
    stat = common._out(["ps", "-o", "stat=", "-p", session])
    return bool(stat) and "Z" not in stat and common_claim.waiter_matches(pid) is True


# --- names ----------------------------------------------------------------------------------------------------------

def title():
    """The Foreman session's name, "<first project mine names> - foreman" (a group's Foreman takes its first
    project's)."""
    m = common.mine(quiet=True)
    return f"{m[0][0] if m else run.MAIN.rsplit('/', 1)[-1]} - foreman"


def titled(sid):
    """Notes in $FD/titled that Conveyor has named the session, so the words hook names a session that took the role
    by claim (a Bash command, which no hook output can name) once, at its next prompt, and no later one."""
    if not sid:
        return
    t = f"{common.FD}/titled.{os.getpid()}"
    try:
        os.makedirs(common.FD, exist_ok=True)
        with open(t, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(sid + "\n")
        os.replace(t, common.FD + "/titled")
    except OSError:
        pass


def named():
    """The Foreman's name in brackets, only when the host file gives it one other than "Foreman", so a start line
    never reads "the Foreman (Foreman)"."""
    return "" if common.NAME == "Foreman" else f" ({common.NAME})"


# --- start ----------------------------------------------------------------------------------------------------------

def start():
    """start writes the session to $FD/started when it ends, marked or not, so the waiter's SessionStart hook beside it
    (waiter.sh --start) reads the mark only once this hook's claim has ended, and ends at once in a session not marked."""
    if run.field("agent_id"):
        return 0
    rc = start_()
    if run.SID:
        t = f"{common.FD}/started.{os.getpid()}"
        try:
            os.makedirs(common.FD, exist_ok=True)
            with open(t, "w", encoding="utf-8", errors="surrogateescape") as f:
                f.write(run.SID + "\n")
            os.replace(t, common.FD + "/started")
        except OSError:
            pass
    return rc


def _launched():
    """Whether this is the launcher's first start: its launch file, consumed here."""
    lid = os.environ.get("CONVEYOR_FOREMAN_LAUNCH", "")
    if lid and common._read(common.FD + "/launch") == lid:
        try:
            os.unlink(common.FD + "/launch")
            return True
        except OSError:
            pass
    return False


def _launch(sid, takeover=False):
    m = common.marked()
    if m and m != sid and running(m):
        if takeover:
            return claim_(sid, observed=m)
        return m
    return claim_(sid)


def _take(sid, src):
    """The claim, adoption or clear the start makes for the session: 0, or 1 when it failed. The launcher's first start
    returns the live holder's mark for the picker or marks its session, fresh or resumed. A /clear or /resume later in that
    session, after a claim elsewhere or off, does not. CONVEYOR_FOREMAN_TAKEOVER=1 transfers a live holder's claim
    under claim.lock only on that first start (launched)."""
    launched = _launched()
    takeover = os.environ.pop("CONVEYOR_FOREMAN_TAKEOVER", "") == "1" and launched
    if os.environ.get("CONVEYOR_FOREMAN") == "1" and sid and (src == "startup" or launched):
        return common.locked(_launch, sid, takeover)
    if src in ("resume", "fork") and sid:
        return 1 if common.locked(adopt_, sid, run.field("transcript_path")) != 0 else 0
    if src == "clear" and sid:
        return 1 if common.locked(cleared_, sid) != 0 else 0
    return 0


def _pending_notice(sid, prompt):
    former = common._read(common.FD + "/former").splitlines()
    if sid in former:
        return sid
    other = sid + (" warned" if prompt else " off")
    return other if other in former else ""


def _reclaim(sid, holder, pid):
    if pid and (not re.fullmatch(r"[1-9][0-9]{0,9}", pid) or int(pid) > 2147483647):
        return 0
    # A --check can start a waiter without claim.lock. Keep waiter.lock from the PID read through the claim.
    lock = common_claim._lockfile(common.FD + "/waiter.lock", 0)
    if lock is None:
        return 0
    try:
        if _waiter_for(holder)[1] != pid:
            return 0
        if claim_(sid, waiter_locked=True):
            return 1
    finally:
        os.close(lock)
    common_claim.waiter_check(sid)
    restarted = common_claim.waiter_matches(_waiter_for(sid)[0]) is True
    result = "watchers restarted." if restarted else "could not restart the watchers. Run /conveyor-belt:foreman."
    _say_notice("UserPromptSubmit", f"Reclaimed Foreman role from ended session {holder}. {result}")
    return 0 if restarted else 1


def _say_notice(event, m):
    run.say({"systemMessage": m, "hookSpecificOutput": {"hookEventName": event, "additionalContext": "# " + m}})


def _notice(sid, prompt):
    # A claim or another hook can change the record while we wait for claim.lock.
    pending = _pending_notice(sid, prompt)
    if not pending:
        return 0
    if prompt:
        holder = common.marked()
        if not step.valid_id(holder) or holder == sid:
            return 0
        pid = _waiter_for(holder)[1]
        live = running(holder)
        if not live and not common_wake._waiter_may_be_alive(pid):
            return _reclaim(sid, holder, pid)
        if pending != sid:
            return 0
        m = f"This session no longer holds the Foreman role. The role moved to live session {holder}."
        event = "UserPromptSubmit"
    else:
        m = ("This session is no longer the Foreman: the role moved to another session or was turned off. "
             "/conveyor-belt:foreman makes it the Foreman again.")
        event = "SessionStart"
    if told(sid):
        return 1
    _say_notice(event, m)
    return 0


def start_():
    sid, src = run.SID, run.field("source")
    taken = _take(sid, src)
    if isinstance(taken, str):
        return picker(taken)
    if taken:
        return 1
    if common.foreman(sid):
        run.say({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": run.sub(context()),
                                        "sessionTitle": title()}})
        titled(sid)
        return 0
    if sid and _pending_notice(sid, False):
        return common.locked(_notice, sid, False)
    if fastlane():
        return 0
    if researchlane():
        return 0
    if (src == "startup" and step.valid_id(sid) and not os.environ.get("CONVEYOR_CARD")
            and not os.environ.get("CONVEYOR_LANE") and inmain()):
        return auto()
    return 0


def fastlane():
    """Whether the session's folder (the hook input's cwd) is in the project's fast lane, a worktree with the lane's
    push refusal in its own config (lib/lane.sh laneseal), once it printed the line that tells the session how to send
    the Foreman a message (`conveyor.sh lane fast tell`, tell.sh). Bug (issue 1641): the lane had no way to. The command
    runs through the plugin's shim, which finds the project's engine at each call: this install's path could be pruned
    (lib/install.sh prune) while the session is open. The lane's line on where its code is: lanes/follow.sh."""
    d = run.field("cwd") or "."
    if common.worktree_protocol_allow(d) != "never":
        return False
    at = ""
    if run.field("source") != "compact":
        try:
            r = subprocess.run(["bash", "-c", '. "$1/../lanes/follow.sh" && fastfollow "$(git -C "$2" rev-parse --show-toplevel)"',
                                "_", common.FHERE, d], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, check=False)
            at = run.sub(r.stdout.decode("utf-8", "surrogateescape"))
        except OSError:
            pass
    c = f"{bashq(plugin_root())}/shim.sh conveyor/conveyor.sh lane fast tell"
    bline = browser_line()
    steps = mockup_steps_line(bool(bline))
    run.say({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext":
             f"# Fast lane: send a message to the project's {common.NAME} (a finding, a question, a card to file or watch) "
             f"with {c} '<message>'. It reaches the {common.NAME} in its next wake, named as the fast lane's."
             + "\n" + bline + (f"# {steps}\n" if steps else "")
             + lane_files.HELP.replace("research-file", bashq(os.path.join(common.FHERE, "../lanes/research-file")))
             + (f"\n{at}" if at else "")}})
    return True


def _claude_research_start(top):
    """Whether <top>/.claude/settings.local.json already runs conveyor/lanes/research.sh start at SessionStart."""
    cfg = _json(os.path.join(top, ".claude", "settings.local.json"))
    groups = opt(opt(cfg, "hooks"), "SessionStart")
    if not isinstance(groups, list):
        return False
    for group in groups:
        hooks = opt(group, "hooks")
        for hook in hooks if isinstance(hooks, list) else ():
            if not isinstance(hook, dict):
                continue
            args = hook.get("args")
            if isinstance(args, list) and "conveyor/lanes/research.sh" in args and "start" in args:
                return True
            cmd = hook.get("command")
            if isinstance(cmd, str) and "conveyor/lanes/research.sh" in cmd and "start" in cmd:
                return True
    return False


def _research_worktree(d, main):
    """The path of d's git worktree when it is the project's research lane, else ""."""
    if not main or not os.path.isdir(main):
        return ""
    top = common._out(["git", "-C", d, "rev-parse", "--show-toplevel"])
    if not top or not os.path.isdir(top):
        return ""
    real_top, real_main = os.path.realpath(top), os.path.realpath(main)
    if real_top == real_main:
        return ""
    wt_common = common._out(["git", "-C", top, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    main_common = common._out(["git", "-C", main, "rev-parse", "--path-format=absolute", "--git-common-dir"])
    if not wt_common or not main_common or os.path.realpath(wt_common) != os.path.realpath(main_common):
        return ""
    if common._out(["git", "-C", top, "symbolic-ref", "-q", "HEAD"]) is not None:
        return ""
    recorded = research_worktree(common.HOSTF, main, common._home())
    if recorded and os.path.isdir(recorded) and os.path.realpath(recorded) == real_top:
        return top
    default_match = (os.path.realpath(main.rstrip("/") + "-research") == real_top
                     or real_main + "-research" == real_top)
    if default_match:
        folder = research_reports()
        if any(os.path.isfile(os.path.join(top, path, ".gitignore")) for path in (folder, os.path.dirname(folder))):
            return top
    return ""


def researchlane():
    """Whether the session's folder (the hook input's cwd) is in the project's research lane: a detached linked
    worktree of this project matching the host record's lanes.research.worktree or <main>-research with
    a current or old report marker. Delegates to conveyor/lanes/research.sh start for main-follow and rules, skipping duplicate
    injection when Claude already invokes research.sh start via CONVEYOR_LANE=research or .claude/settings.local.json."""
    d = run.field("cwd") or "."
    main = run.MAIN or common.CONVEYOR_MAIN
    top = _research_worktree(d, main)
    if not top:
        return False
    if os.environ.get("CONVEYOR_LANE") == "research":
        return True
    if not os.environ.get("CONVEYOR_INTERACTIVE_CLI") and _claude_research_start(top):
        return True
    script = os.path.join(common.CODE, "lanes/research.sh")
    payload = json.dumps({"source": run.field("source"), "cwd": d})
    env = dict(os.environ, CONVEYOR_LANE="research", CONVEYOR_MAIN=main)
    out = ""
    try:
        r = subprocess.run(["bash", script, "start"], input=payload.encode("utf-8", "surrogateescape"),
                           stdout=subprocess.PIPE, env=env, check=False)
        if r.returncode == 0:
            out = run.sub(r.stdout.decode("utf-8", "surrogateescape"))
    except OSError:
        pass
    if out:
        run.say({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": out}})
    return True


def inmain():
    """Whether this runs in a project's main checkout (one with a pack, .conveyor/project.json), never a worktree (a
    card's, a lane's)."""
    top = common._out(["git", "rev-parse", "--show-toplevel"])
    if not top or not os.path.isdir(top) or not os.path.isdir(run.MAIN):
        return False
    return os.path.realpath(top) == os.path.realpath(run.MAIN) and os.path.isfile(run.MAIN + "/.conveyor/project.json")


def auto_(sid):
    """(under claim.lock) (0, the marked session) when it is live; else claims the role for this one: (its status, "")."""
    m = common.marked()
    if m and m != sid and running(m):
        return 0, m
    return claim_(sid), ""


def auto():
    """A new session in the main checkout takes the role, or is told to ask the owner whether to take it over."""
    r = common.locked(auto_, run.SID)
    if r == 1 or r[0] != 0:
        m = (f"foreman: this session could not take the Foreman role at its start ({common.MARK}); /conveyor-belt:foreman "
             "tries again.")
        run.say({"systemMessage": m, "hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": "# " + m}})
        return 1
    m = r[1]
    if not m:
        out = (f"This session is now the Foreman{named()}: no live session held the role, so it took it at its start; its "
               "watchers start at once, with no turn needed.\n\n" + run.sub(context()))
        run.say({"systemMessage": out.split("\n", 1)[0], "hookSpecificOutput": {
            "hookEventName": "SessionStart", "additionalContext": out, "sessionTitle": title()}})
        titled(run.SID)
        return 0
    return picker(m)


def picker(m):
    st = "" if common.terminal(m) else next((s for _, s in holders(m) if s), "")
    if st:
        st = _date(int(st))
    else:
        at = (common._read(common.MARK).split("\n")[0].split(None, 1) + ["", ""])[1].strip()
        try:
            st = _date(timegm(at)) if at else _date(time.time())  # the claim's time, as claim_ writes it
        except ValueError:
            st = "unknown"
    w = None if common.terminal(m) else written(m)
    w = _date(w) if w else "unknown"
    p = ", ".join(r for r, _ in common.mine(quiet=True) or []) or "this project"
    cmd = f"{bashq(plugin_root())}/shim.sh conveyor/foreman/foreman.sh claim {bashq(run.SID)} {bashq(m)}"
    if os.environ.get("CONVEYOR_INTERACTIVE_CLI") == "agy":
        cmd = "CONVEYOR_INTERACTIVE_CLI=agy " + cmd
    out = ("# Foreman: another live session holds the role, so this session did not take it. As your first act, before "
           "anything else, ask the owner by the picker (AskUserQuestion), with this question and two options, \"Take "
           "over\" and \"Leave it\" (default):\n"
           f"Session {m[:8]} (started {st}, last active {w}) is the Foreman of {p}. Make this session the Foreman instead?\n"
           f"- On \"Take over\": run `{cmd}`. Its first line says this session is now the Foreman (the other session's "
           "watchers stop): reply with that one line, and with the line on the prompt cache time when there is one, and "
           "from then on work by the rest of its output as the Foreman. When it fails, show its message and stop.\n"
           "- On \"Leave it\": this session stays a normal session; do not ask again in it.\n"
           "Then go on with what the owner asked, if anything.")
    run.say({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": out}})
    return 0


def _holds(transcript, m):
    """Whether a JSON line of the transcript is the session m's, or forked from it (forkedFrom); False at a value that
    does not read, or is no object, before one is, as jq stops there."""
    try:
        with open(transcript, encoding="utf-8", errors="surrogateescape") as f:
            text = f.read()
    except OSError:
        return False
    dec, i = json.JSONDecoder(), 0
    while True:
        while i < len(text) and text[i] in " \t\n\r":
            i += 1
        if i >= len(text):
            return False
        try:
            v, i = dec.raw_decode(text, i)
        except ValueError:
            return False
        if v is not None and not isinstance(v, dict):
            return False
        if opt(v, "sessionId") == m or opt(opt(v, "forkedFrom"), "sessionId") == m:
            return True


def adopt_(sid, transcript):
    """(under claim.lock, so an off or a claim made meanwhile is never undone) A resume or a fork (--fork-session,
    source fork) that gave the session a new id takes the mark when its transcript holds the Foreman session's
    entries, copied (forkedFrom). A session that held the role and lost it (former) gets it back only by a claim. The
    marked session itself reopened in a new Claude process moves the process record to that process only when the
    recorded process no longer runs it; any other session opened in the recorded process (a /resume there) ends the
    record, so a /clear after it never takes the role (cleared_)."""
    m = common.marked()
    if common.terminal(m):
        return 0
    if m and m == sid:
        rec = _first(common.FD + "/claude.pid")
        # The record stays with a running process that still holds the marked session, so a second process that
        # reopens it (and may end first) never takes the record from the Foreman.
        v = _json(f"{run.cc()}/sessions/{rec}.json") if _alive(rec) else None
        if not (isinstance(v, dict) and v.get("pid") == int(rec) and v.get("sessionId") == m):
            claude_rec()
        return 0
    if m and os.path.isfile(transcript) and not _former(sid) and _holds(transcript, m):
        return claim_(sid)
    rec = _first(common.FD + "/claude.pid")
    if rec and rec == common.cc_pid():
        try:
            os.unlink(common.FD + "/claude.pid")
        except OSError:
            pass
    return 0


def cleared_(sid):
    """(under claim.lock, as adopt_) A /clear (source clear) gives the session a new id in the same Claude Code
    process; the new one takes the mark when that process (cc_pid) holds the marked Foreman: its sessions/<pid>.json
    still names the marked session, or, as Claude Code writes it before this hook runs, names the new one while the
    process is the one recorded at the mark ($FD/claude.pid). A /clear in any other process, or after off, changes
    nothing."""
    m = common.marked()
    if not m or m == sid or common.terminal(m):
        return 0
    p = common.cc_pid()
    if not p:
        return 0
    rec = _first(common.FD + "/claude.pid")
    v = _json(f"{run.cc()}/sessions/{p}.json")
    if not (isinstance(v, dict) and v.get("pid") == int(p)
            and (v.get("sessionId") == m or v.get("sessionId") == sid and rec == p)):
        return 0
    return claim_(sid)


# --- claim, off and words -------------------------------------------------------------------------------------------

def board_open():
    try:
        r = subprocess.run(["bash", "-c", '. "$1" && board_open "$2"', "_",
                            os.path.join(common.CODE, "guards/lib/board-open.sh"), run.MAIN],
                           stdin=subprocess.DEVNULL, capture_output=True, check=False)
        sys.stderr.write(r.stderr.decode("utf-8", "surrogateescape"))
        return run.sub(r.stdout.decode("utf-8", "surrogateescape"))
    except OSError:
        return ""


def claim_cmd(sid, claim_add=0, observed=None):
    """claim <session id> (/conveyor-belt:foreman): this session becomes the Foreman and starts its waiter.
    A session that was not the Foreman before asks board_open to open the Board, which opens it at most once per
    Claude Code process (a claim after a /clear, or in a process whose start opened it, opens no tab), and never with
    boardAutoOpen false or Open at start Off. The Foreman's own session does not ask. When the Board is not running,
    one line says so and the Board is started from this checkout (conveyor.sh board), then opened; the claim stands.
    claim_add: the bytes a caller adds around the output (words), which the start's text leaves room for."""
    was = common.marked()
    if claim(sid, observed) != 0:
        run.out(f"foreman: this session could not be made the Foreman ({common.MARK})\n")
        return 1
    common_claim.waiter_check(sid)
    pre = f"This session is now the Foreman{named()}: its watchers start at the end of this turn."
    # A claimed session keeps the cache time it started with; setup's settings.local.json gives a restarted one 1h.
    ttl = os.environ.get("CLAUDE_CODE_PROMPT_CACHE_TTL", "")
    if ttl and ttl != "1h":
        pre += (f"\nThe Foreman runs with the prompt cache time {ttl}, not 1h: a restart of this session takes the 1-hour "
                f"cache from {run.MAIN}/.claude/settings.local.json, which /conveyor-belt:setup --foreman writes.")
    if was != sid:
        b = board_open()
        if b:
            pre += "\n" + b
    run.out(pre + "\n\n")
    if claim_add:
        run.CTX_LIMIT -= claim_add + run.nb(pre + "\n\n")
    run.out(context(record_sid=sid))
    return 0


def _former(sid):
    return any(line.split()[:1] == [sid] for line in common._read(common.FD + "/former").splitlines())


def off(sid=None):
    """off (/conveyor-belt:foreman off): ends the role."""
    def off_():
        holder = common.marked()
        if holder and sid and holder != sid and (common.terminal(sid) or _former(sid)):
            return 1
        return claim_("")

    if common.locked(off_) != 0:
        run.out(f"foreman: Foreman mode could not be turned off ({common.MARK})\n")
        return 1
    run.out("Foreman mode is off: no session is the Foreman, and its watchers have stopped.\n")
    return 0


def words():
    """In a project's main checkout, the owner's words for the role claim it: its reply the claim's first line and its
    cache-time line if any (a prompt hook's additionalContext), and the session's name with it; any other prompt names,
    once, a Foreman session that start did not name (title), sends owner rules again once when they changed, or warns a
    former Foreman or reclaims from an ended one."""
    if not inmain():
        return 0
    if run.WORDS or (os.environ.get("CONVEYOR_INTERACTIVE_CLI") == "agy" and common.marked() == run.SID):
        if not common.foreman(run.SID):
            return common.locked(_notice, run.SID, True) if _pending_notice(run.SID, True) else 0
        hook_out = {"hookEventName": "UserPromptSubmit"}
        if common._read(common.FD + "/titled") != run.SID:
            titled(run.SID)
            hook_out["sessionTitle"] = title()
        updated = owner_rules_update(run.SID)
        if updated:
            hook_out["additionalContext"] = updated
        if len(hook_out) > 1:
            run.say({"hookSpecificOutput": hook_out})
        return 0
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
        rc = claim_cmd(run.SID, run.WORDS_ADD)
    out = run.sub(buf.getvalue())
    if rc == 0:
        # The claim's line on a cache time other than 1h is part of the reply, so the owner sees it; it comes only there
        # (bug: said again below, it took the room of the saved state).
        ttl = next((x for x in out.split("\n") if x.startswith("The Foreman runs with the prompt cache time ")), "")
        n = "these two lines" if ttl else "this one line"
        rest = out.split("\n", 1)[1] if "\n" in out else out
        if ttl:
            rest = rest.removeprefix(ttl + "\n")
        out = (f"The owner asked, in words, for this session to be the Foreman, and it now is. Reply with only {n}: "
               f"{out.split(chr(10), 1)[0]}" + (f"\n{ttl}" if ttl else "")
               + "\nFrom this turn on, work by the rest of this as the Foreman.\n\n" + rest)
        run.say({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": out,
                                        "sessionTitle": title()}})
        titled(run.SID)
    else:
        # A failed claim makes no Foreman, so it names no session.
        run.say({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext":
                 "The owner asked, in words, for this session to be the Foreman, and the claim failed. Show the owner "
                 "this and stop: " + out}})
    return 0

