# SPDX-License-Identifier: Apache-2.0
"""foreman.sh filing (PreToolUse, Bash) and filed (PostToolUse and PostToolUseFailure, Bash): an issue the Foreman
files starts held, so nothing it files is built before the owner's yes (main.py says how). Every Foreman of the host
file, and every lane's filer, files against the same records, so what filing set held is kept in one list for all
($SF/held, beside the host file), and each filing in flight adds a line to $SF/in (the session filing, the folder of
the Foreman or filer filing, whole, the Bash call's id and the time it was added in epoch seconds, tab-separated (ends
drops it 600 s on); one line per filing, so one Foreman's two at once are two, and a call's filed ends its own filing
and no other): a filing that finds a record held by another's still in flight has set nothing, and only the last
filing to end starts them in the queue again (queue_again). No shared lock: it is refused."""
import contextlib
import io
import json
import os
import re
import subprocess
import tempfile

from ..snapshot.jqv import JqError, each, g, gsub, jin, opt, tostring
from . import (
    common,
    filing_data,
    filing_fast,
    filing_target,
    lane_files,
    plugin_issue,
    run,
)
from . import common_filing as cf
from .common_filing import ask, last_line
from .filing_cause import (
    Refused,
    decision,
    files,
    filing_read,
    hook_command,
    strict_words,
)


def _sh(argv, stdin):
    """(exit, stdout less its last newlines) of argv, with stdin as its input; its stderr is this process's."""
    try:
        r = subprocess.run(argv, input=stdin.encode("utf-8", "surrogateescape"), stdout=subprocess.PIPE, check=False)
    except OSError:
        return 127, ""
    return r.returncode, run.sub(r.stdout.decode("utf-8", "surrogateescape"))


def _records():
    """(the host file's records as `records` prints them, the reason they are not understood or "")."""
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        recs = common.records()
    if recs is None:
        return None, run.sub(err.getvalue())
    return "\n".join(f"{r}\t{m}" for r, m in recs), ""


def _pairs(text):
    """[(repo, main)] of records text, as `while IFS=$'\\t' read -r repo main` reads it; a line with no repo is passed
    over."""
    out = []
    for x in text.split("\n") if text else []:
        repo, _, main = x.partition("\t")
        if repo:
            out.append((repo, main))
    return out


def deny(r):
    """Refuses the Bash call, with the reason."""
    run.say({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                    "permissionDecisionReason": r}})


def _lockfd(path, wait=300):
    """`exec {fd}>>path && flock -w <wait> $fd`: the fd once held, else None."""
    try:
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666)
    except OSError:
        return None
    if not common._flock_wait(fd, wait):
        os.close(fd)
        return None
    return fd


def _cause():
    """Refuse a failed check or a refusal from filing_cause.decision. Exit 3 means no filing."""
    try:
        rc, why = decision(run.IN + "\n")
        c = run.sub(why)
    except Exception as e:  # noqa: BLE001 - any error is the checks not made
        rc, c = 1, f"{type(e).__name__}: {e}"
    if rc not in (0, 3):
        c = (f"Not run: the filing checks did not run ({c}), so the issue could not be checked. "
             "Try again; if it fails again, tell the owner.")
    if rc != 3 and c:
        deny(c)
        return True
    return False


def _refused(early, check_only):
    """filing's first checks: whether it ends here, the call refused or not one that files an issue."""
    if early and _cause():
        return True
    if not files(run.IN):
        return True
    # A command run in the background has its filed hook as soon as it starts: the records would start new issues in
    # the queue again before it files any, and its output links none, so nothing it files would be held.
    if not check_only and any(opt(opt(v, "tool_input"), "run_in_background") is True for v in run.VALS):
        deny("Not run: a command that files an issue runs in the background, so the issues it files would not be held. "
             "Run it again in the foreground.")
        return True
    return False


def _targets(bad, check_only):
    """The records the command files in (records text), no other project's; None once the call is refused, as one
    whose project cannot be read is (filing-target.sh). Only a hold needs a nonempty list of records."""
    recs, why = _records()
    if recs is None:
        if check_only:
            deny(f"Not run: cannot check the filing target ({last_line(why)}). Check {common.HOSTF}.")
            return None
        bad.append(f"every record ({last_line(why)})")
        return ""
    if not recs:
        if not check_only:
            bad.append(f"every record (the records of {common.HOSTF} are an empty list)")
        return ""
    rc, recs = _sh(["bash", common.FHERE + "/filing-target.sh", "targets", recs], run.IN + "\n")
    if rc != 0:
        why = ("cannot check whether this project runs Conveyor" if check_only
               else "cannot set only that project's new issues to start held")
        deny(f"Not run: the project this command files an issue in could not be read ({recs[:400]}), so the hook "
             f"{why}. File each issue with gh issue create, in its "
             "project's checkout or with -R <owner>/<name>, and with no expansion in its options.")
        return None
    return recs


def _plugin(pairs):
    """plugin_issue.refusal of a `gh issue create` the hook reads (filing_read), filed in the one record of pairs:
    (refusal, note). An ask that files (card, testissue, parts, planissues) is checked by common_filing.ask, which it
    runs; a command filed in no record files in no project that runs Conveyor."""
    f = filing_read(run.IN)
    if f is None or f.card or f.ti or len(pairs) != 1:
        return "", ""
    if f.refuse:
        return f.refuse, ""
    return plugin_issue.refusal(pairs[0][0], pairs[0][1], f.repo, f.title + "\n" + f.dw)


def _data(pairs):
    """The Data check (filing_data.issue_no_data) of the issue `gh issue create` files in the one record of
    pairs, read in that record's main checkout (on the build host when the host file names
    one: no engine runs there on this filing): "" when it passes or is not this check's. An ask
    that files (card, testissue) is checked by common_filing.ask, which it runs; a command filed in no record files in
    no project that runs Conveyor."""
    if len(pairs) != 1:
        return ""
    f = filing_read(run.IN)
    if f is None or f.card or f.ti:
        return ""
    return f.refuse or filing_data.issue_no_data(f.text, pairs[0][1], project=pairs[0][0]) or ""


def _enter():
    """The shared lock, held, once this filing's line is in $SF/in; None once the call is refused for want of it."""
    sf, sl = cf.SF, None
    try:
        os.makedirs(sf, exist_ok=True)
        sl = _lockfd(sf + "/lock")
        if sl is not None:
            cf.ends()
            open(sf + "/held", "a").close()
            m = cf.in_mtime()
            with open(sf + "/in", "a", encoding="utf-8", errors="surrogateescape") as f:
                f.write(f"{run.SID}\t{common.FD}\t{cf.TID}\t{common.filing_now()}\n")
            cf.keep_mtime(m)
    except OSError:
        if sl is not None:
            os.close(sl)
        sl = None
    if sl is None:
        deny(f"Not run: the filing lock ({sf}/lock) was not had, so new issues could not be set to start held, and an "
             "issue you file could be built before the owner's yes. Try again; if it fails again, tell the owner.")
    return sl


def _bad(bad, repo, main, out, rc, what):
    """Adds to bad the record, its main and why the command failed there: the output's last line, else (none, as from
    a host that does not answer) what ran and its exit status."""
    x = last_line(out)
    if not x.strip():
        x = f"{what} printed nothing (exit {rc})"
    bad.append(f"{repo} (record main {main}: {x})")


def _set_held(repo, main, bad, kept):
    """Marks the record and sets it to start new issues held, listed in $SF/held; one held already (the owner's Held)
    goes on kept. A failure goes on bad."""
    sf = cf.SF
    rc, c = ask(repo, main, "control", capture=True, merge=True)
    c = run.sub(c)
    try:
        s = tostring(g(common.loads(last_line(c)), "start") or "")
    except (ValueError, JqError):
        s = ""
    # Marked first, held or not, listed in $SF/held or not (one a failed Queue left listed may be unmarked by hand
    # since): the loop's own hold passes over a follow-up while the record is not (common_filing.mark).
    if s not in ("held", "queue"):
        if rc == 0:
            c += "\nits start mode is not held or queue: " + last_line(c)
        _bad(bad, repo, main, c, rc, "conveyor.sh control")
        return
    rc, c = cf.mark(repo, main)
    if rc != 0:
        _bad(bad, repo, main, c, rc, "conveyor.sh control filing on")
        return
    # Listed (held by a filing): queue_again sets it back. Else held already (the owner's Held): filed holds what the
    # command files there (common_filing.kept_file).
    listed = cf.has(sf + "/held", repo)
    if s == "held":
        if not listed:
            kept.append(repo)
        return
    rc, c = ask(repo, main, "control", "start", "held", capture=True, merge=True)
    if rc != 0:
        _bad(bad, repo, main, run.sub(c), rc, "conveyor.sh control start held")
    elif not cf.has(sf + "/held", repo):
        with open(sf + "/held", "a", encoding="utf-8", errors="surrogateescape") as f:
            f.write(repo + "\n")


def filing():
    admit()
    return 0


def fast_edited():
    """Run _edited() for a non-filing PostToolUse edit in a Fast lane session."""
    if files(run.IN):
        return 0
    got = hook_command(run.IN)
    if got is None or filing_fast.fast_lane_context(got[0]) is None:
        return 0
    return _edited()


def admit(expected=None, *, check_only=False):
    """Check Foreman and lane filings first, other filings once we know the records the command files
    in (filing-target.sh targets), where a `gh issue create` about Conveyor itself in a host project is refused
    (_plugin: plugin_issue.refusal), as is one that draws data and names no writer in that project's checkout (_data),
    then, unless check_only, each record is marked and set to start new issues held, so an issue is held
    from its first sight, however long the command runs on; when a record cannot be set, or the command is to run in the background, the
    command is refused, naming each record, its main and why (filing_bad)."""
    got = hook_command(run.IN)
    internal = os.environ.get("CONVEYOR_LANE_FILER") == "1" and os.environ.get("CONVEYOR_LANE") == "research"
    fast = filing_fast.fast_lane_context(got[0]) if got and not internal else None
    if got and not internal and (os.environ.get("CONVEYOR_LANE") == "research" or fast is not None):
        if files(run.IN):
            deny(lane_files.HELP)
            return False
        if re.search(r"\bgh\b.*\bissue\b.*\bedit\b", filing_fast._FAST_STRIP_QUOTES.sub("", got[1]), re.DOTALL):
            try:
                edit = filing_fast.parse_gh_edit(strict_words(got[1]))
            except Refused:
                edit = None
            if edit and any(opt.startswith(("--body", "-b", "-F")) for opt in edit[1]):
                deny(lane_files.HELP)
                return False
            if not fast and not edit:
                deny(lane_files.HELP)
                return False
        if fast is not None:
            verdict = filing_fast.fast_check(deny)
            if verdict is not None:
                return verdict
        notes = list(lane_files.activity(*got, fast))
        if notes:
            note = "\n".join(notes)
            run.say({"systemMessage": note, "hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": note}})
    bad = []
    early = common.foreman(run.SID) or os.environ.get("CONVEYOR_LANE") in ("research", "fast")
    if _refused(early, check_only):
        return False
    recs = _targets(bad, check_only)
    if recs is None:
        return False
    pairs = _pairs(recs)
    if pairs and not early and _cause():
        return False
    if expected is not None and pairs != [expected]:
        deny("Check the project's GitHub repository and host record before filing.")
        return False
    why = _data(pairs)
    if not why:
        why, note = _plugin(pairs)
    if why:
        deny(why)
        return False
    if not check_only and not _start_holds(pairs, bad):
        return False
    if not bad:
        if note:  # the plugin-issue check did not run: the command goes on, and the Foreman and the owner are told
            run.say({"systemMessage": note, "hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": note}})
        return True
    queue_again()  # the command does not run; only the refusal is printed
    deny(f"Not run: new issues could not be set to start held in {' '.join(bad)}, so an issue you file there could be "
         "built before the owner's yes. Try again; if it fails again, tell the owner.")
    return False


def _start_holds(pairs, bad):
    sl = _enter()
    if sl is None:
        return False
    kept = []
    for repo, main in pairs:
        _set_held(repo, main, bad, kept)
    os.close(sl)
    if kept and not bad and not cf.kept_put(kept):
        bad.append(f"{' '.join(kept)} (the list {cf.kept_file()} could not be written)")
    return True


def _locks(fds):
    """queue_again's locks, each fd added to fds: the research filer's (unless this is its folder), then the shared
    one, as the filer takes them, so neither waits on the other. Whether both were had."""
    fl = os.path.realpath(os.path.join(common.FD, ".."))
    fl += "/research-filer" if os.environ.get("CONVEYOR_LANE") == "research" else "/lanes/research-filer"
    try:
        same = os.path.samefile(common.FD, fl)
    except OSError:
        same = False
    if not same:
        try:
            os.makedirs(fl, exist_ok=True)
        except OSError:
            return False
        fds.append(_lockfd(fl + "/filing.lock"))
        if fds[-1] is None:
            return False
    fds.append(_lockfd(cf.SF + "/lock"))
    return fds[-1] is not None


def _queued(repo, main):
    """Whether the record, with that main ("" for none), starts new issues in the queue again."""
    if not main:
        return False
    rc, c = ask(repo, main, "control", "start", "queue", "filed", capture=True, merge=True)
    # An engine before `control start queue filed` refuses it as a usage error (2): set Queue as it can.
    return rc == 0 or (rc == 2 and "usage: conveyor.sh control" in c
                       and ask(repo, main, "control", "start", "queue", capture=True, err=None)[0] == 0)


def _record_end(sf):
    """Leave this filing's end in $SF/ended, a file each, whole once moved there, so the next holder of $SF/lock
    removes its line from $SF/in (ends)."""
    try:
        fd, e = tempfile.mkstemp(prefix="end.", dir=sf)
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(f"{run.SID}\t{common.FD}\t{cf.TID}\n")
        os.makedirs(sf + "/ended", exist_ok=True)
        os.rename(e, f"{sf}/ended/{os.path.basename(e)}")
    except OSError:
        pass


def _drop_listed(path, drop, *, unlink_empty=False):
    """Under $SF/lock: remove every repo in drop from path, leaving other repos untouched."""
    if not drop:
        return
    rows = cf._lines(path)
    if not any(r in drop for r in rows):
        return
    left = [r for r in rows if r not in drop]
    try:
        if not left and unlink_empty:
            os.unlink(path)
        else:
            with open(path, "w", encoding="utf-8", errors="surrogateescape") as f:
                f.writelines(x + "\n" for x in left)
    except OSError:
        pass


def _detach_backgrounded(pairs):
    """When a filing command is backgrounded before completing, remove this call from $SF/in so later filings can
    restore the queue normally once the Foreman clears the manual hold, and drop this filing's records from $SF/held
    and $SF/marked so another filing does not clear them while the background command is still running."""
    sf = cf.SF
    _record_end(sf)
    try:
        os.unlink(cf.kept_file())
    except OSError:
        pass
    try:
        own = {r for r, _ in filing_target.filing_targets(run.IN, pairs)}
    except filing_target.Unknown:
        own = set()
    sl = _lockfd(sf + "/lock")
    if sl is not None:
        try:
            cf.ends()
            _drop_listed(sf + "/held", own)
            _drop_listed(sf + "/marked", own, unlink_empty=True)
        finally:
            os.close(sl)


def queue_again():
    """This filing's line is taken from $SF/in; when no other filing is in flight, every record a filing set to start
    new issues held starts them in the queue again, and each mark is taken off (common_filing.unmark); those that cannot
    stay listed, and are given back, a line each. The research lane's filer (lanes/research-file) files holding
    filing.lock in its folder (lanes/research-filer in the state folder, beside the lane's own and the Foreman's
    lanes/), and relies on new issues starting held until its issue is held, whoever set them held: the Foreman's and
    the lane's hooks start them in the queue again only once it is not filing (the filer, whose folder that is, holds
    the lock already). When the lock is not had, every record stays held. This filing's end is left in $SF/ended, a
    file each, whole once moved there; whoever next holds the shared lock takes its line from $SF/in (ends): a lock not
    had (another filing holding it long) never leaves the filing in flight for ever."""
    sf, fds = cf.SF, []
    _record_end(sf)
    sl = _lockfd(sf + "/lock")
    if sl is not None:
        cf.ends()
        os.close(sl)
    if not run.size(sf + "/held") and not run.size(sf + "/marked"):
        return ""
    try:
        if not _locks(fds):
            return run.cat(sf + "/held")
        cf.ends()
        # Another filing in flight may have found them held and set nothing: it starts them in the queue again at its end.
        if run.size(sf + "/in"):
            return ""
        out = cf.unmark()
        recs = common.records(quiet=True) or []
        left = [repo for repo in cf._lines(sf + "/held") if not _queued(repo, cf.recmain(repo, recs))]
        with open(sf + "/held", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.writelines(x + "\n" for x in left)
        return out + "".join(x + "\n" for x in left)
    finally:
        for fd in fds:
            if fd is not None:
                os.close(fd)


# The issue links an output gives, and a filing command's `issue create` calls, as filed counts them.
ISSUE = re.compile(r"github\.com/[^/\s]+/[^/\s]+/issues/[1-9][0-9]*")
CREATE = re.compile(r"(?:^|[^\w-])gh(?:-write)?(?:\s+-\S+(?:\s+[^-\s]\S*)?)*\s+issue(?:\s+-\S+(?:\s+[^-\s]\S*)?)*\s+(?:create|new)\b")
BACKGROUNDED = re.compile(r"Tool is running as a background task", re.IGNORECASE)


def _response_texts(value):
    """Yield every string value in a tool_response or error payload (str, dict values, or list items)."""
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for item in value.values():
            yield from _response_texts(item)
    elif isinstance(value, list):
        for item in value:
            yield from _response_texts(item)


def _output_text():
    """All response and error string values from run.VALS, joined by newlines."""
    parts = []
    for v in run.VALS:
        if not isinstance(v, dict):
            continue
        for x in (v.get("tool_response"), v.get("error")):
            if x is not None:
                parts.extend(_response_texts(x))
    return "\n".join(parts)


def _backgrounded():
    """Whether any tool_response reports that the command was backgrounded before completing."""
    for v in run.VALS:
        if not isinstance(v, dict):
            continue
        resp = v.get("tool_response")
        if resp is not None and any(BACKGROUNDED.search(s) for s in _response_texts(resp)):
            return True
    return False


def _linked():
    """Every issue the call's output links, as (owner/name, number) sorted, each once: two owners' repositories of one
    name are two projects. A line starting "$ " is an example in gh's help text (on a bad flag): no filed issue."""
    got = set()
    for line in _output_text().split("\n"):
        if re.match(r"\s*\$\s", line):
            continue
        for m in ISSUE.findall(line):
            w = m.split("/")
            got.add(f"{w[1]}/{w[2]} {w[4]}")
    return sorted(got)


def _made():
    """The command's `issue create` calls, counted as files.jq reads the command: by its strict read (--arg text 1),
    where a quoted text with a space is one word, so a quoted body that shows `gh \\<newline> issue create` is no call,
    and a command substitution in double quotes still is; then quotes and backslashes dropped (`gh issue 'create'`),
    and only after gh or gh-write and their flags, so a title that says "issue create" is no create. A line
    continuation (a backslash and a newline) out of quotes is dropped first, as bash drops it."""
    n = 0
    for v in run.VALS:
        try:
            r = subprocess.run(["jq", "-j", "--arg", "strict", "1", "--arg", "text", "1", "-f", common.FHERE + "/files.jq"],
                               input=json.dumps(v).encode("utf-8", "surrogateescape"), stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, check=False)
        except OSError:
            continue
        if r.returncode != 0:
            continue
        try:
            c = gsub(gsub(r.stdout.decode("utf-8", "surrogateescape"), "\\\\\n", ""), "\\$?[\"']|\\\\", "")
        except JqError:
            continue
        n += sum(len(CREATE.findall(x)) for x in c.split("\n"))
    return n


def _sorted(v, nums):
    """The issues nums, by the record v read after the adopt: (held, released, older). Held: in .held; released: seen
    (.startSeen) and not held; the others older."""
    held = opt(v, "held") if isinstance(v, dict) else None
    h = [x for x in nums if jin(int(x), held)] if isinstance(held, list) else nums
    try:
        hs, ss = list(each(g(v, "held"))), list(each(g(v, "startSeen") or []))
        r = [x for x in nums if jin(int(x), ss) and not jin(int(x), hs)]
    except JqError:
        r = []
    return h, r, [x for x in nums if x not in h + r]


def _hold(gh, nums, pairs, bad, lists):
    """filed's hold of the issues nums of GitHub repository gh in its record; what was held, released and older goes
    on lists (said, freed, old), a failure on bad."""
    # The record is found by its main checkout's GitHub repository, else by its name: a record (or the folder a host
    # file with no records names it for) may be named apart from its repository.
    rec = common.record_of(gh, pairs)
    if rec is None:
        looked = ", ".join(f"{r} (main {m})" for r, m in pairs)
        bad.append(f"{', '.join(nums)} of {gh}: no record of {common.HOSTF} is for {gh}; it looked at {looked}, and none "
                   "has a main checkout, on this machine or the host file's ssh host, whose remote (origin, or its "
                   f"pack's remote) is {gh}, nor is named {gh.split('/', 1)[1]}. Set the \"main\" of its record in "
                   f"{common.HOSTF} to its main checkout on this machine, or run conveyor.sh setup in that checkout")
        return
    repo, main = rec
    # Noted before the adopt, as the pick may hold them first: the watcher's wake of new held issues leaves them out.
    common.filed_put(repo, nums)
    rc, c = ask(repo, main, "control", "adopt", *nums, capture=True, merge=True)
    # An engine before `control adopt` (a record's pack pins its own) refuses it as a usage error (2): hold them.
    if rc == 2 and "usage: conveyor.sh control" in c:
        rc, c = ask(repo, main, "control", "hold", *nums, capture=True, merge=True)
    c = run.sub(c)
    if rc != 0:
        bad.append(f"{', '.join(nums)} of {repo} ({last_line(c)})")
        return
    # The action prints one line; the record as it now stands is `control`'s (no action). One that does not read
    # leaves each issue counted held, as _sorted says.
    c = run.sub(ask(repo, main, "control", capture=True, merge=True)[1])
    try:
        v = common.loads(last_line(c))
    except ValueError:
        v = None
    for got, to in zip(_sorted(v, nums), lists, strict=True):
        if got:
            to.append(f"{repo}: {', '.join(got)}")


def _edited_target(cmd, response):
    """Parse a successful `gh [-R r] issue [-R r] edit <n>` call and stdout URL into (slug, number, url, has_body), or None."""
    try:
        words = strict_words(cmd)
    except Refused:
        return None
    parsed = filing_fast.parse_gh_edit(words)
    stdout = response.get("stdout")
    url = stdout.strip() if isinstance(stdout, str) else ""
    if (parsed is None or not parsed[1]
            or not url.startswith("https://") or not ISSUE.fullmatch(url.removeprefix("https://"))):
        return None
    target_num, rest_opts = parsed
    owner, repo, _, number = url.split("/")[-4:]
    if number != target_num:
        return None
    has_body = any(w.split("=")[0] in ("--body", "--body-file", "-b", "-F") for w in rest_opts)
    return f"{owner}/{repo}", number, url, has_body


def _refresh_edited_body(slug, number, has_body):
    """Refresh Conveyor's release state when an issue body was edited. Returns (exit_code, block_msg)."""
    if not has_body:
        return None, ""
    records = common.records()
    if records is None:
        return 1, ""
    rec = common.record_of(slug, records)
    if rec is None:
        return None, f"Cannot check the release. No Conveyor record for {slug}."
    rc, out = common.ask(*rec, "control", "refresh", number, merge=True)
    if rc:
        return None, f"Cannot check the release of {slug}#{number}. {last_line(out)}"
    return None, ""


def _edited():
    """Use gh's success URL to route a single edit. The record checks the current body and editor under lock."""
    event, cmd = hook_command(run.IN) or ({}, "")
    response = event.get("tool_response")
    if (event.get("hook_event_name") != "PostToolUse" or event.get("error")
            or not isinstance(response, dict) or response.get("interrupted") or response.get("exitCode", 0) != 0):
        return 0
    fast = filing_fast.fast_lane_context(event)
    foreman_or_research = common.holds(run.SID) or os.environ.get("CONVEYOR_LANE") == "research"
    if not (foreman_or_research or fast is not None):
        return 0
    target = _edited_target(cmd, response)
    if target is None:
        return 0
    slug, number, url, has_body = target
    if fast is not None and not foreman_or_research and (not fast[1] or slug.lower() != fast[1].lower()):
        run.say({"decision": "block",
                 "reason": f"Refused: {url} is not in the fast lane's project ({fast[1] or 'unknown repository'})."})
        return 0
    rc_override, block_msg = _refresh_edited_body(slug, number, has_body)
    if rc_override is not None:
        return rc_override
    if fast is not None:
        err = filing_fast.log_fast_ruling(fast[0], "edit", f"edit #{number}", [int(number)])
        if err:
            block_msg = f"{block_msg} Edited #{number}, but not logged in rulings.jsonl: {err}".strip()
    if block_msg:
        run.say({"decision": "block", "reason": block_msg})
    return 0


def filed():
    """After the Bash call: holds every issue its output links in its record (control adopt), unless it was released or
    held already, or is an older issue opened in the queue, so a release given before filed runs stays, and tells the
    Foreman which it holds, which were released and which were older; then queue_again sets back the records a filing
    set to held. An output that links fewer issues than the command has `issue create` calls is told to the Foreman,
    who holds the issue it filed at once; in a record that started new issues held before the filing began, filed then
    holds every open issue opened since (common_filing.kept_hold)."""
    if not files(run.IN):
        return _edited()
    ev = run.field("hook_event_name", default="PostToolUse", strings=False)
    bad, said, freed, old = [], [], [], []
    recs, why = _records()
    if recs is None:
        bad.append(f"any issue you filed ({last_line(why)})")
        recs = ""
    pairs, n = _pairs(recs), _linked()
    for gh in dict.fromkeys(x.split(" ")[0] for x in n):
        if pairs:
            _hold(gh, [x.split(" ")[1] for x in n if x.split(" ")[0] == gh], pairs, bad, (said, freed, old))
    if _backgrounded():
        _detach_backgrounded(pairs)
        _tell_backgrounded(bad, (said, freed, old))
        return 0
    # Only once every issue is held do the records start new issues in the queue again. Of those left held, the Foreman
    # sets back only this filing's (filing-target.sh left: this filing's, then the rest; all the rest when it fails).
    left = run.sub(queue_again()).replace("\n", " ")
    rc, c = _sh(["bash", common.FHERE + "/filing-target.sh", "left", recs, left], run.IN + "\n")
    if rc != 0:
        c = "\n" + left
    own, _, other = c.partition("\n")
    other = other.split("\n", 1)[0]
    lo = (f"New issues of {other}, which another filing set held, start in the queue again when the next filing ends: "
          "change nothing there.") if other else ""
    # With no link at all, files.jq's strict read must read a filing.
    unlinked = ""
    if (not n and files(run.IN, strict=True)) or _made() > (len(n) or 1):
        unlinked = ("The output of the command shows no link for each issue it filed, so Conveyor cannot tell which issue "
                    "it filed: hold each issue it filed now (conveyor.sh control hold <issue>, in its record) unless the "
                    "owner has said yes to it. ")
    # A record held before the filing began (common_filing.kept_file): with an output that does not link each issue,
    # what it filed there is held.
    if unlinked:
        bad += cf.kept_hold(pairs)
    else:
        try:
            os.unlink(cf.kept_file())
        except OSError:
            pass
    _tell(ev, bad, own, unlinked, (said, freed, old), lo)
    return 0


def _tell_backgrounded(bad, lists):
    """filed's word when the command was backgrounded before completing: new issues stay held and the filing mark stays
    on until the background task finishes."""
    said, freed, old = lists
    reason = (
        "The filing command is still running in the background, so Conveyor kept new issues held and left the filing "
        "mark on. Once the background task finishes, hold each issue it filed (conveyor.sh control hold <issue>, in "
        "its record) unless the owner has said yes to it, then take the filing mark off (conveyor.sh control filing "
        "off) and set new issues back to the queue (conveyor.sh control start queue) unless the owner set them held. "
        + (f"Not held in Conveyor: {' '.join(bad)}. " if bad else "")
        + (f"Held in Conveyor ({' '.join(said)}). " if said else "")
        + (f"Not held, as released already ({' '.join(freed)}). " if freed else "")
        + (f"Not held, as opened before this filing or in the queue ({' '.join(old)}). " if old else "")
    ).strip()
    run.say({"decision": "block", "reason": reason})


def _tell(ev, bad, own, unlinked, lists, lo):
    """filed's word to the Foreman: a block when an issue is not held or the filing left records held, else what was
    held, released and older (lists) and the other lines."""
    said, freed, old = lists
    if bad or own:
        run.say({"decision": "block", "reason": unlinked
                 + (f"Not held in Conveyor: {' '.join(bad)}. Hold each issue you filed (conveyor.sh control hold <issue>, "
                    "in its record) unless the owner has said yes to it. " if bad else "")
                 + (f"The filing left {own} as it set them: in each, take its mark off (conveyor.sh control filing off), "
                    "and set new issues back to the queue (conveyor.sh control start queue) unless the owner set them "
                    "held. " if own else "") + lo})
    elif unlinked or said or freed or old or lo:
        run.say({"hookSpecificOutput": {"hookEventName": ev, "additionalContext": unlinked
                 + (f"Held in Conveyor ({' '.join(said)}): not built until you release it (conveyor.sh control release "
                    "<issue>, in its record), which you do only once the owner has said yes to it. " if said else "")
                 + (f"Not held, as released already ({' '.join(freed)}). " if freed else "")
                 + (f"Not held, as opened before this filing or in the queue, not by this command: left as it was "
                    f"({' '.join(old)}). " if old else "") + lo}})
