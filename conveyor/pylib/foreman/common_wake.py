# SPDX-License-Identifier: Apache-2.0
"""The rest of common.py, kept apart for the size of a file: the functions and defs of the wake ported from lib.sh,
the lines it puts (FRESH, the acts and the auto log's questions, read by unreported.py) and the Foreman's Conveyor
watcher's poll (watch_conveyor.py and the modules it imports). common.init() sets the globals they read (common.FD)."""
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import time

from ..rowsview import reviewblock
from ..snapshot import wakes
from ..snapshot.acts import Bad, values
from ..snapshot.facts import readtext, writeatomic
from ..snapshot.jqv import (
    capture,
    each,
    g,
    jcmp,
    loads,
    opt,
    startswith,
    sub,
    test,
    tostring,
)
from ..snapshot.release import cksum
from . import common, common_claim, note, watch_jq
from .common import (
    CODE,
    _errpipe,
    _out,
    _read,
    ask,
    ask_limit,
    askrun,
    engine_at,
)

# FRESHFORMS (lib.sh): the forms of a wake's card line after its "<repo>: ", each with its kind.
FRESH_YES = "needs the owner's yes"
FRESH_LINES = (
    ((r"^(?<ref>(?:(?! is blocked since | has been blocked for ).)+?) needs the owner's yes "
      r"since (?<t>[0-9T:-]+Z): (?<why>.*)$"), FRESH_YES),
    ((r"^(?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))? is blocked since (?<t>[0-9T:-]+Z): "
      r"(?<why>.*)$"), "blocked"),
    ((r"^(?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))? has been blocked for [0-9hm]+ "
      r"\(since (?<t>[0-9T:-]+Z)\): (?<why>.*)$"), "still blocked"),
    (r"^not yet reported: blocked (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))?$", None))


def _fresh_same(c, i):
    """Whether health's entry i still holds the card of line c (FRESH's capture) as the line says."""
    if startswith(tostring(g(i, "why")), "asks: ") or jcmp(g(i, "ref"), c["ref"]):
        return False
    if c.get("id") is not None and jcmp(g(i, "card"), c["id"]) or c.get("t") is not None and jcmp(g(i, "since"), c["t"]):
        return False
    w = c.get("why")
    if w is not None and c["k"] != FRESH_YES:
        w = sub(sub(w, r"; (the review-retry of (#[0-9]+|card [A-Za-z0-9._-]+) failed|review-retry left it for the owner): [\s\S]*$", ""),
                r" \(as of [0-9]{2}:[0-9]{2}Z\)$", "")
    return w is None or jcmp(w, g(i, "why")) == 0


def fresh_gone(line, now, wnow=None, known=None):
    """FRESH's card test (lib.sh): whether a wake line names a card its record no longer holds as the line says,
    by health read now (now: blocked_now's object; wnow: its waiting one, for a needs-the-yes line). A line of no card
    form, a record not read, or a review-retry line that was not logged is kept. Its repo is the split at a ": ", the
    longest repo first, whose rest has a card form and whose repo is in known (the records' repos, whether or not
    their health read; with none given, the repos of now and wnow): a checkout no record names is named for its folder,
    which can hold ": " (FRESHFORMS splits), and a read record "Alpha" must not take the line of a checkout
    "Alpha: Work" whose read failed. JqError where jq stops."""
    if known is None:
        known = {*(now or {}), *(wnow or {})}
    p = line.split(": ")
    c = r = None
    for n in range(len(p) - 1, 0, -1):
        r, rest = ": ".join(p[:n]), ": ".join(p[n:])
        c = next((dict(d, k=k) for f, k in FRESH_LINES if (d := capture(rest, f)) is not None), None)
        if c is not None and r in known:
            break
        c = None
    if c is None or c.get("why") is not None and test(c["why"], r"; (#[0-9]+|card [A-Za-z0-9._-]+) was retried "
                                                               r"\(review-retry\), but the act was not logged: "):
        return False
    cur = opt(wnow if c["k"] == FRESH_YES else now, r)
    return cur is not None and not any(_fresh_same(c, i) for i in each(cur))


def act_row(v):
    """A standing act's row of a ruling log (lib/standing.sh standinglog), not void, and not the engine's log of a
    follow-up (lib/fufile.sh: its findings can name any card), by "engine" or, from an older pin, unmarked."""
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
    log = ('. "${1%/conveyor/conveyor.sh}/conveyor/guards/lib/rulings.sh" && l=$(rulings_log) && [ -n "$l" ] && '
           '{ [ ! -e "$l" ] || cat -- "$l"; }')
    return act_rows(askrun(f'{engine_at(main)} && CONVEYOR_MAIN={shlex.quote(main)} bash -c {shlex.quote(log)} _ "$e"',
                           10)[1])


# RETRIEDJQ: the times `retry` gave back the blocked card $c, or with no $c each blocked card of the issue $n, from the
# lines of retried.jsonl (retry moves a card's lines there, its blocked line marked retriedAt: lib/issues.sh MOVETAG),
# one a line; a line that does not read is skipped.
RETRIEDJQ = ('fromjson? | select(type == "object" and .step == "blocked" and '
             'if $c != "" then .card == $c else (.issue | tostring) == $n end) | .retriedAt | strings')


def hostretried(main, card, issue=""):
    """The times (RETRIEDJQ) `retry` gave back the card, or with no card each card of the issue, in the state folder of
    the record's host, where ask runs; none when the folder or its retried.jsonl does not read."""
    if not card and not issue:
        return []
    cmd = (f'{engine_at(main)} && s=$(CONVEYOR_MAIN={shlex.quote(main)} bash "$e" state-dir) && [ -n "$s" ] && '
           f'{{ [ ! -e "$s/retried.jsonl" ] || jq -rR --arg c {shlex.quote(card)} --arg n {shlex.quote(issue)} '
           f'{shlex.quote(RETRIEDJQ)} "$s/retried.jsonl"; }}')
    rc, out = askrun(cmd, 10)
    return [x for x in out.split("\n") if x] if rc == 0 else []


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


# The twins of the lib.sh functions and defs the Foreman's Conveyor watcher (watch_conveyor.py) uses.

def jq(prog, text, *args, err=None):
    """`jq <args> <prog> <<<"$text"`: (exit, its stdout less its last newlines); stderr dropped, or added to the file
    err names. 127 when jq cannot start."""
    w = subprocess.DEVNULL if err is None else _errpipe(err)[0]
    try:
        r = subprocess.run(["jq", *args, prog], input=(text + "\n").encode("utf-8", "surrogateescape"),
                           stdout=subprocess.PIPE, stderr=w, check=False)
    except OSError:
        return 127, ""
    finally:
        if w >= 0:
            os.close(w)
    return r.returncode, r.stdout.decode("utf-8", "surrogateescape").rstrip("\n")


def vals(text):
    """The values of a JSON text (snapshot.acts values()), None when one does not read."""
    try:
        return values(text)
    except Bad:
        return None


def has_object(text):
    """`jq -e objects <<<"$text"`: some value of text is an object, and each reads."""
    return any(isinstance(v, dict) for v in vals(text) or [])


def fld(row, i):
    """awk's $<i+1> of a row split at its tabs: "" past its last field."""
    return row[i] if i < len(row) else ""


def lines_of(path):
    """The lines of a file, as a set (awk's `FILENAME == ARGV[1] { s[$0] }`); none when it does not read."""
    t = readtext(path)
    return set() if t is None else set(t.split("\n"))


def last_line(text):
    """`tail -n 1` of a text, less its newline."""
    return text.removesuffix("\n").rsplit("\n", 1)[-1]


# healsdef: the jq def healsline, the Foreman status's self-heals line (watch_jq.py STATUS) of a snapshot's selfheals
# (snapshot.sh): its count, and when the sort of the queued follow-ups ran; none when the list is empty and no sort ran.
# The list is no one's work now (an area's batch card, filed from the Board, fixes it), so the line is never a "needs you".
HEALSDEF = r'''def healsline: ([.areas[]?.count | numbers] | add // 0) as $n | select($n > 0 or .sorted != null)
  | "self-heals list: \($n) finding(s) for the batch cards of their areas, filed from the Board (nothing to act on now)"
    + (if .sorted then "; the sort of the queued follow-ups ran at \(.sorted.time) and moved \(.sorted.moved) of \(.sorted.items)"
         + (if .sorted.failed then " (its judge failed: \(.sorted.failed))" else "" end)
       else "; the sort of the queued follow-ups has not run" end);'''


def healsdef():
    return HEALSDEF


# The snapshot as the status reads its problems: while it is behind the card records (recordsNow, commands/snapshot.sh),
# its health's blocked and waiting cards are the ones the records hold blocked now, and of them those stopped for the
# owner's yes, so a card blocked or stopped for the yes since the snapshot was made is named as such, and one retried
# or landed since is not (#1101); being read now, their lines carry no "(as of <time>)" (blockedNow). The watcher's
# polls refresh both lists together when the records show a new block.
HAS_NOWBLOCKED = r'(((.recordsNow | objects | [.blocked, .waiting] | all(type == "array")) // false) and (.health | type) == "object")'
NOWBLOCKED = (f"(if {HAS_NOWBLOCKED} then\n"
              r'''    .health.blocked = [.recordsNow.blocked[] | objects | select(.card | type == "string")]
    | .health.waiting = [.recordsNow.waiting[] | objects | select(.card | type == "string")] | .blockedNow = true
  else . end) | ''')

RECHECK_NEED = r'''(.recordsNewer == true and (.health.blocked | arrays | length > 0)) or (.health.stuck | arrays | length > 0)
  or (.health.longWait | arrays | length > 0)'''
RECHECK = (r'''([$h | fromjson? | objects] | first) as $h | (.recordsNewer == true) as $n | ([$h.blocked, .recordsNow.blocked? | arrays] | first) as $b | ([.recordsNow.lines? | arrays] | first) as $l
      | ([$h.stuck | arrays | map(objects)] | first) as $s
      | if $refresh and $b then
          .health.blocked = $b | .health.waiting = (if ($h.blocked | type) == "array" then $h.waiting else .recordsNow.waiting end // [])
          | .blockedNow = true
        ''' + f"elif (($nowblocked and {HAS_NOWBLOCKED}) | not) and $n and $b"
           r''' and (.health.blocked | type) == "array" then .health.blocked |= map(select(.card | IN($b[] | objects | .card))) else . end
      | if (.health.stuck | type) != "array" then .
        elif $s then [.health.stuck[] | objects | {card, step}] as $k
          | .health.stuck = [$s[] | select({card, step} | IN($k[]))]
          | .stuckAt = ([$h.time | strings | select(. != "")] | first // null)
        else .health.stuck |= map(objects | select(.late == true and .process != "gone" and ((.process | type) == "string" or (.alive | type) == "object")
            and ([.stopped, .waitsOn, .cases, .did] | all(. == null)) | not))
          | (if has("stuckAt") then [.stuckAt | strings | select(. != "")] else [.snapshotAt | strings | select(. != "")] end | first) as $at
          | if $at then .health.stuck |= map(if (.cases | type) == "array" then .casesAsOf = $at else . end) else . end
          | if $n and $l then .health.stuck |= map(select(.card | IN($l[]) | not)) else . end end
      | ([$h.longWait | arrays | map(objects)] | first) as $w
      | if (.health.longWait | type) != "array" or $w == null then . else .health.longWait |= map(objects | .card as $k | first($w[] | select(.card == $k)) // empty) end''')


def recheck(repo, main, rec, err, refresh=False, nowblocked=False):
    """The snapshot rec refreshed from `conveyor.sh health`, read now from the card records, the retried lines and the
    live records.
    By default (refresh=False), health is read only when RECHECK_NEED holds: blocked cards on a snapshot behind the
    records (recordsNewer; #1114: a card retried since was named blocked again), stuck cards always, as new live output
    (.live) changes no card record (#1784: a card in its test step was named stuck from an older snapshot), or long-wait
    entries (longWait). In that path, blocked cards are filtered to those health (or recordsNow.blocked) still lists,
    unless nowblocked=True and HAS_NOWBLOCKED holds (because status_needs() replaces both lists with NOWBLOCKED; health
    is still read so its side effects and stderr notes stay unchanged).
    With refresh=True (used when recordsNow shows a block written at or after snapshotAt), health is always read and,
    when health (or recordsNow when health did not read) provides a blocked array, its whole blocked and waiting lists
    replace the snapshot's lists (which can add cards absent from the snapshot) and blockedNow is set true.
    Stuck cards are kept only at the step the snapshot names (one stuck since at a newer step is not the stuck card the
    snapshot's line names), given as health gives them now, reason and alive process included (one restarted since for a
    stall is "ended and retried", no longer the snapshot's no output). A long wait (longWait) is kept only while health
    lists it, as health gives it now (issue 3152); when health does not read, the snapshot's are kept. When health does
    not read, blocked cards use the snapshot's recordsNow (commands/snapshot.sh) and stuck cards keep only those no new
    live output can clear: each but one late for silence alone (no stop, wait, overdue test case or stall retry named)
    whose own process is alive (a session's process not gone, or another step's alive): a live process is never named
    stuck from an old snapshot, and a card whose process is gone, in any step, still is. An overdue test case kept so
    gets casesAsOf, the last health read's time when an earlier recheck() replaced stuck (stuckAt), else the snapshot's
    snapshotAt, as the step's .live file can have changed its cases since without a card record: its line says when it
    was read (watch_jq PROBLEMS). And of a snapshot older than the records, only those with no line since
    (recordsNow's lines); rec itself when health is not needed or the snapshot does not read so. Health's stderr goes
    to err, as _limited takes it: a file its notes are added to, or a function given each line as it comes: its read
    marks a moved card's note said (qsay(), lib/views.sh; over ssh too), and only a file the next poll reads (heard())
    keeps one a stop mid-read cuts."""
    if not refresh and jq(RECHECK_NEED, rec, "-e")[0] != 0:
        return rec
    rc, h = ask(repo, main, "health", limit=ask_limit(), err=err)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", errors="surrogateescape", suffix=".health") as f:
        f.write(h.rstrip("\n") if rc == 0 else "")
        f.flush()
        rc, out = jq(RECHECK, rec, "-c", "--rawfile", "h", f.name, "--argjson", "refresh", "true" if refresh else "false",
                     "--argjson", "nowblocked", "true" if nowblocked else "false")
    return out if rc == 0 else rec


HEARD = "conveyor: a set-aside record of card "


def heard(text):
    """The notes of a set-aside record (qsay(), lib/views.sh) in a read's stderr, a line each."""
    return "\n".join(x for x in text.split("\n") if HEARD in x)


def setasiderows(notes):
    """A poll row (<key> TAB <kind> TAB <issues> TAB <text>) for each note heard() gave, once each, its key the note's
    cksum: the next poll, which does not hear it again, drops the key, so each note wakes once."""
    rows, done = [], set()
    for x in notes.split("\n"):
        if x and x not in done:
            rows.append(f"setaside:{cksum((x + chr(10)).encode('utf-8', 'surrogateescape')).replace(' ', '-')}\tset aside\t\t{x}")
        done.add(x)
    return rows


def setasidekeep(path, repo, notes, seen):
    """path then holds each note of path and notes whose wake is not put yet (no key of its row in the file seen), and
    is removed with none left; False when it was not written (the stderr file that holds notes must not be emptied)."""
    try:
        with open(seen, encoding="utf-8", errors="surrogateescape") as f:
            s = set(f.read().split("\n"))
    except OSError:
        return False
    keep = [fld(r.split("\t"), 3) for r in setasiderows(_read(path) + "\n" + notes) if f"{repo}/{r.split(chr(9))[0]}" not in s]
    try:
        if not keep:
            if os.path.lexists(path):
                os.unlink(path)
            return True
        with open(path + ".tmp", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write("".join(k + "\n" for k in keep))
        os.rename(path + ".tmp", path)
    except OSError:
        return False
    return True


def restuck(last, rows, recs, seen, snaps, put, waited=False):
    """(rows, 0): rows (the poll's, "<repo> TAB <key> TAB <kind> TAB <issues> TAB <text>") less each stuck, stopped or
    long-wait ("waiting") card, not reported yet, of a record read before last that recheck() of its snapshot of this poll (snaps, by repo:
    the one its rows came from, not the kept file, which `foreman status` can rewrite with the card at a newer step),
    made now, no longer lists stuck at the same step with the row's key (watch_jq.STUCKKEY): the reads of the records
    after it can take minutes, in which the card can land or move on, or be restarted for a stall (a new key, "ended and
    retried", whose row the next poll makes; the old row's text is the no-output reason), or its own process can end (a
    row that names it alive is kept only while health gives the same pid alive: _stuckalive()); a row kept so takes the
    text health gives its key now (_refresh()), as its reason can have changed since. The record last is checked
    so too once an earlier one was, or when waited is true (the caller makes a slow read after this one: reidle()'s
    snapshot reads): those reads take as long. Each such row health still lists wakes at once, put(<its rows>), as reidle() does: the next record's health
    read, or reidle()'s snapshot reads, come after its wake, not between its check and its wake; (rows, put's exit)
    when put does not give 0. A record with no snapshot of this poll that reads keeps its rows. recheck()'s stderr goes
    to the record's error file, which the next poll keeps the notes of (setasidekeep()); each set-aside note that
    recheck's health read said adds its row once, and goes in the next such wake of rows it puts, as a live waiter can
    relay that wake and stop the watcher before the poll's last wake (else the note waited for the next poll)."""
    notes = []
    for repo, main in [x for x in recs if x[0] != last] + [x for x in recs if x[0] == last]:
        if repo == last and not waited:
            continue
        s = lines_of(seen)
        snap = snaps.get(repo, "")
        if not _reads(repo, rows, s, snap):
            continue
        waited = True
        err = f"{common.FD}/conveyor-watch-{repo}.err"
        rc, keep = jq(watch_jq.REF + watch_jq.ONE + watch_jq.STUCKKEY + watch_jq.STUCKROW + watch_jq.LONGWAITROW
                      + " ((.health.stuck | arrays | .[] | objects | select(.card | strings) | ([stuckrow] | first // null) as $r"
                      r' | "\(stuckkey)\t\((.alive.pid? | numbers) // "")\t\($r // [] | .[1:] | join("\t"))"),'
                      + " (.health.longWait | arrays | .[] | objects | longwaitrow"
                      r' | "\(.[0])\t\t\(.[1:] | join("\t"))"))',
                      recheck(repo, main, snap, err), "-r")
        k = {"\t".join(r.split("\t")[:2]) for r in rows}
        said = [f"{repo}\t{x}" for x in setasiderows(heard(_read(err))) if f"{repo}\t{x.split(chr(9))[0]}" not in k]
        rows, notes = rows + said, notes + said
        if rc != 0:
            continue
        ents = [x.split("\t") for x in keep.split("\n") if x]
        kept = {"\t".join(x[:2]) for x in ents}
        keys = {x[0] for x in ents}
        fresh = {x[0]: x[2:5] for x in ents if len(x) >= 5 and x[2] != ""}
        rows = [_refresh(r, fresh) if _unrep(r, repo, s) else r for r in rows
                if not _unrep(r, repo, s) or _stuckalive(r, keys, kept)]
        now = [r for r in rows if _unrep(r, repo, s)]
        r = put(now + notes) if now else 0
        if r:
            return rows, r
        notes = [] if now else notes
    return rows, 0


def _reads(repo, rows, s, snap):
    """Whether restuck() asks health of the record repo (snap: its snapshot of this poll): a stuck, stopped or
    long-wait row of it is not reported yet (s: the reported keys), and the snapshot reads."""
    return any(_unrep(r, repo, s) for r in rows) and has_object(snap)


def rereads(last, rows, recs, seen, snaps):
    """Whether restuck() (its arguments) asks health of a record read before last: a read that can take minutes."""
    s = lines_of(seen)
    return any(_reads(repo, rows, s, snaps.get(repo, "")) for repo, _ in recs if repo != last)


# The end of a stuck row's text that names the card's own process alive (watch_jq PROBLEMS's $alive), its pid the group.
ALIVE_RE = re.compile(r"; its own process ([0-9]+) is alive[,:][^;]*\Z")


def _stuckalive(r, keys, kept):
    """Whether restuck() keeps a stuck or stopped row: health now gives its key (keys), and, when its text names a
    process alive, gives that key with that pid alive (kept: "<key> TAB <alive pid, or empty>" of each entry). Bug: a
    process that ended before the read was still named alive, with the advice to shut it. A row whose text names no
    process alive (a stopped row, whose entry can give alive too) is kept by its key alone."""
    f = r.split("\t")
    m = ALIVE_RE.search(fld(f, 4))
    return fld(f, 1) in keys and (m is None or f"{fld(f, 1)}\t{m.group(1)}" in kept)


def _refresh(r, fresh):
    """The row r that restuck() keeps, its kind, issues and text those health gives its key now (fresh: key to
    [kind, issues, text], watch_jq.STUCKROW). Bug: the row kept by its key woke with the poll's old reason, such as
    other overdue test cases than health lists now. A key health gives no row of keeps r as it is."""
    f = r.split("\t")
    return "\t".join(f[:2] + fresh[fld(f, 1)]) if fld(f, 1) in fresh else r


def _unrep(r, repo, seen):
    """A row of the record repo of a stuck, stopped or long-wait card (not the stopped engine) not reported yet."""
    f = r.split("\t")
    return (f[0] == repo and fld(f, 2) in ("stuck", "stopped", "waiting") and not fld(f, 1).startswith("stopped:engine:")
            and f"{f[0]}/{fld(f, 1)}" not in seen)


RETRYABLE = r''' | arrays | .[] | objects | select(((.issue | numbers) > 0 and .reviewRetried != true or .issue == 0 and .reviewRetried == false)
    and (.reason | strings | test($rb)))
    | if .issue > 0 then "\(.card)\t\(.issue)" else "\(.card)\t\(.card)\t\(who | squeeze)" end'''
HELDNAMES = r''' | arrays | .[] | objects | (.reason | strings) as $why
    | if $why | approvalblock then "\(.card)\theld\ta visible change is not approved (card \(.card))"
      else ($why | heldnames($r)) as $n
        | select($n != []) | "\(.card)\theld\tits reason names \($n | join(", ") | gsub("[\t\r\n]+"; " "))" end'''
_HELDIN = []


def heldin():
    """HELDIN, the jq defs of lib/standing.sh (heldnames()), read from that file once; "" when it does not read."""
    if not _HELDIN:
        r = _out(["bash", "-c", '. "$1" >/dev/null 2>&1 && printf "%s\\n" "$HELDIN"', "_", os.path.join(CODE, "lib/standing.sh")])
        _HELDIN.append(r or "")
    return _HELDIN[0]


def retryable(text, path, repo, main, err, seen, *, host=None):
    """The cards of the blocked list at path (".blocked" of a health text, ".health.blocked" of a snapshot's) that the
    standing kind review-retry gives back, each "<card> TAB <issue>", or for a card with no GitHub issue "<card> TAB
    <card> TAB <name> (card <card>)" (who, watch_jq.REF). A repeated finding that blocks the card
    (cardfix) waits for the owner if the review marked a visible change as unapproved or the reason names a
    reserved word or profile item (HELDIN, lib/standing.sh). Return "<card> TAB held TAB <why>" even for a
    reported card so reminders say why. Retry only unreported cards, once per issue, or per part or other work with no
    issue (health's reviewRetried, lib/views.sh: false on a card of issue 0 whose earlier cards can be found, so one
    without it is never retried): the second block waits for the owner, who
    has it in Needs you (an issue's with a decision, lib/needsask.sh needsask) even with auto on. None unless
    the kind is on in the pack now, as `conveyor.sh auto standing` on the record's host reads it: a kept snapshot's
    standing can be from before the owner turned it off, and health has none. The asks' stderr goes to the file err."""
    _, cards = jq(watch_jq.REF + watch_jq.ONE + path + RETRYABLE, text, "-r", "--arg", "rb", reviewblock())
    s = lines_of(seen)
    c = [(f[0], "\t".join(f), "" if f"{repo}/blocked:{f[0]}" in s else "new") for f in (x.split("\t") for x in cards.split("\n")) if f[0]]
    if not c:
        return []
    rc, st = ask(repo, main, "auto", "standing", limit=ask_limit(), err=err, host=host)
    if rc != 0 or not re.search(r"(?m)^- review-retry:", st):
        return []
    rc, res = ask(repo, main, "auto", "reserved", limit=ask_limit(), err=err, host=host)
    if rc != 0 or jq("arrays", res, "-e")[0] != 0:
        return []
    rc, held = jq(heldin() + path + HELDNAMES, text, "-r", "--argjson", "r", res)
    if rc != 0:
        return []
    names = {f[0]: fld(f, 2) for f in (x.split("\t") for x in held.split("\n"))}
    return [f"{card}\theld\t{names[card]}" if card in names else row for card, row, new in c if card in names or new]


def retryacts(rows):
    """Of retryable()'s rows, each card to give back, not one held: (card, what `retry` takes, how a line names it, the
    end of `retry`'s "already gave back card <card>", the act to log)."""
    for f in (x.split("\t") for x in rows):
        card, target = f[0], fld(f, 1)
        if card == "" or target == "held":
            continue
        if target == card:
            yield card, card, f"card {card}", "", f"retried {fld(f, 2)}: it was blocked by its review"
        else:
            yield card, target, f"#{target}", f" of issue #{target}", f"retried #{target}: its card {card} was blocked by its review"


def rrheld(rr, rows):
    """rows (<key> TAB ... with the wake's text in the fourth field), each of a card retryable() holds for the owner
    (rr, its lines) ending "; review-retry left it for the owner: <why>". Bug (issue 1657): that
    wake read as a block review-retry takes, so the Foreman took no step and the owner was never asked."""
    n = {"blocked:" + f[0]: fld(f, 2) for f in (x.split("\t") for x in rr) if fld(f, 1) == "held"}
    out = []
    for r in rows:
        f = r.split("\t")
        if f[0] in n and fld(f, 3) != "":
            f += [""] * (4 - len(f))
            f[3] += "; review-retry left it for the owner: " + n[f[0]]
            r = "\t".join(f)
        out.append(r)
    return out


def _renew(sid, repo, main):
    """Under claim.lock, since a late renewal can erase the next holder's notes."""
    if not common.holds(sid):
        return
    if not common.terminal(sid):
        pid = _read(common.FD + "/claude.pid").split("\n")[0].strip(" \t")
        if not re.fullmatch(r"[1-9][0-9]*", pid):
            return
        try:
            os.kill(int(pid), 0)
        except (OSError, OverflowError, ValueError):
            return
        if note.session_of(pid) != sid:
            return
    rc, out = ask(repo, main, "foreman", "note", sid, "renew", limit=10, envs={"ASK_LIMIT": "10"})
    if rc == 0:
        _answers(sid, repo, out)


def _answers(sid, repo, out):
    """The owner's answers on the blocked cards of repo that go to the Foreman (foremanback(), lib/foremanfirst.sh), one
    wake each for this holder: ANSWERED in its folder has the session on line 1, then "<repo> <card> <time>" for each
    one sent. The wake is written first: a stop between the two sends it again, and never loses it."""
    path = common.FD + "/answered"
    sent = _read(path).split("\n")
    if sent[0] != sid:
        sent = [sid]
    for line in out.split("\n"):
        if not line.strip():
            continue
        row = json.loads(line)
        key = f"{repo} {row['card']} {row['at']}"
        if key in sent:
            continue
        if not common.pending_put(f"The owner answered on the blocked card {row['card']} ({repo}) at {row['at']}. The question: "
                                  f"{json.dumps(row['question'], ensure_ascii=False)}. The answer, in the owner's words: "
                                  f"{json.dumps(row['answer'], ensure_ascii=False)}. Do what it says, or ask again with "
                                  f"foreman.sh note {row['card']} --ask <question> --options <file>.\n"):
            print(f"watch-conveyor: the owner's answer on {row['card']} could not be put in {common.PENDING}", file=sys.stderr)
            return
        sent.append(key)
        if not writeatomic(path, "\n".join(sent) + "\n"):
            print(f"watch-conveyor: {path} cannot be written", file=sys.stderr)
            return


def renewnotes(recs):
    """Each record of the holder's learns that a Foreman runs, and its notes stand (commands/foreman-note.sh)."""
    sid = common.marked()
    if sid:
        for repo, main in recs:
            common.locked(_renew, sid, repo, main)


def _cut(line, pat):
    """${line#<pat>} of a glob whose words are * (shortest prefix): pat is its regex, each * as .*?."""
    return re.sub("^" + pat, "", line, count=1, flags=re.DOTALL)


# The start of each line `waiter.sh --revive` writes to waiter.log for a try to start the watchers again.
REVIVE_TRY = "the watchers ended while the session lives: starts them again from "
# The start of the line a waiter writes to waiter.log when it has stopped its watchers to run a newer install's copy
# (waiter.sh moved): that copy may end before it writes an end line, so the outage starts at this line.
MOVES = "moves to the install "
# The start of the line a waiter writes once its watchers run (waiter.sh): the one line that ends an outage, as a
# waiter may end before it starts them.
STARTED = "started from "


def _ended(line):
    """True for a waiter.log end line, "<time> <pid> ended: <why>" (waiter.sh's, or waiter_state's for a waiter
    killed with no time to say why)."""
    return _cut(line, ".*? .*? ").startswith("ended: ")


def _waiter_pid():
    return (_read(common.FD + "/waiter.pid").split("\n")[0].split() or [""])[0]


def _waiter_may_be_alive(pid):
    if not re.fullmatch("[1-9][0-9]*", pid):
        return False
    try:
        os.kill(int(pid), 0)
    except (ProcessLookupError, OverflowError, ValueError):
        return False
    except OSError:
        return True
    return True


def waiter_state():
    """The Foreman's waiter now, one line: "listening", "starting again" or "down: <why>" (lib.sh waiter_state)."""
    pid = _waiter_pid()
    matches = common_claim.waiter_matches(pid)
    if matches:
        return "listening"
    log = common.FD + "/waiter.log"

    def last_waiter_line():
        return next((line for line in reversed(_read(log).splitlines())
                     if not re.match(r"^[^ ]+ [0-9]+ Claude limit ", line)), "")

    line = last_waiter_line()
    # A takeover can change the pid during the check. A reused pid can still pass kill -0.
    if _waiter_pid() != pid:
        return "starting again"
    if matches is None and _waiter_may_be_alive(pid):
        return "down: cannot verify the waiter"
    if not line:
        return "down: no waiter has run yet; the end of the next turn starts one"
    if not _ended(line):
        try:
            with open(log, "a", encoding="utf-8", errors="surrogateescape") as f:
                f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {pid or '-'} ended: it was killed with no "
                        f"time to say why (its last line: {_cut(line, '.*? .*? ')})\n")
        except OSError:
            pass
    line = last_waiter_line()
    try:
        t = int(os.stat(log).st_mtime)
    except OSError:
        t = 0
    if int(time.time()) - t <= 60:
        return "starting again"
    return "down: " + _cut(line, ".*? .*? ended: ")


# The issue references of an owed-check line, each the leftmost and then the longest of: "<project or owner/name>",
# "'s", " issue" and "#<n>" (the blanks before "issue" and "#" may be more than one, as the stop's matcher,
# unreported.py names(), reads them); a link ".../<owner>/<name>/issues/<n>"; "#<n>". OWED_LINK and OWED_REF then read
# the project or repository (empty for none) and the issue of one.
OWED_FINDS = (re.compile(r"(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+(?:'s)?(?:[ \t\n\v\f\r]+issue)?[ \t\n\v\f\r]*#[1-9][0-9]*"),
              re.compile(r"[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/issues/[1-9][0-9]*"), re.compile(r"#[1-9][0-9]*"))
OWED_LINK = re.compile(r"(.+)/issues/([0-9]+)")
OWED_REF = re.compile(r"([A-Za-z0-9./_-]*)(?:'s)?(?:[ \t\n\v\f\r]+issue)?[ \t\n\v\f\r]*#([0-9]+)")


def _owed_refs(line):
    """Each issue reference of the line (OWED_FINDS), in its order."""
    i = 0
    while i < len(line):
        m = max((p.match(line, i) for p in OWED_FINDS), key=lambda x: x.end() if x else -1)
        if m:
            yield m.group()
            i = m.end()
        else:
            i += 1


def _owed_of(w, repo, recs, of):
    """Whether an issue reference with the project or repository w (empty for none) is of the project repo: of each
    project with none, or with a name no record of recs has; of that record alone with a record's name; with a
    repository (owner/name), of the record that holds its issues alone (common.record_of, read once a repository in
    of)."""
    if "/" in w:
        if w not in of:
            r = common.record_of(w, recs)
            of[w] = r[0] if r else ""
        return of[w] == repo
    return not w or w == repo or w not in {r for r, _ in recs}


def owed_lines(path, repo, recs):
    """[[<issue>, <line>, <sum>], ...]: each issue (#<n>, n > 0) of the project repo that an open owed-check line
    (common.open_lines, common.owed_is) of the state file at path names, in the file's order, with the line and its
    cksum, so each line of an issue has a wake of its own that stays with the line when lines are added or moved; []
    when there are none or the file does not read. An issue with a project of the group (recs, [(repo, main)]) before it
    ("beta #5", "beta's #5", "beta issue #5") is of that project alone; one of a repository ("example/beta#5",
    "example/beta #5", a link ".../example/beta/issues/5") is of the record that holds that repository's issues
    (common.record_of) alone, and of none when no record does; any other is of each project. An owed-check line names a
    check the Foreman owes once an issue lands: the landing does not end it (overlines.py never names it as over), and
    the landing of each issue it names wakes the Foreman (watch_jq.py OWED). Bug (#2042): such a line was named as over
    when its issue landed, so the check was marked done and never made."""
    text = common.open_lines(path)
    if text is None:
        return []
    of, out, seen = {}, [], set()
    for b in text.split(b"\n")[:-1]:
        line = b.decode("utf-8", "replace")
        if not common.owed_is(line):
            continue
        s = cksum(b).split(" ")[0]
        for ref in _owed_refs(line):
            x = OWED_LINK.fullmatch(ref) or OWED_REF.fullmatch(ref)
            if not x or not _owed_of(x.group(1), repo, recs, of):
                continue
            n = x.group(2)
            if (n, s) not in seen:
                seen.add((n, s))
                out.append([int(n), line, s])
    return out


def down_since(state):
    """Since when the watcher that writes the poll log (watch-conveyor.sh) is down, UTC; "" while it runs or when the
    time is unknown (lib.sh down_since). state is waiter_state()'s, read first, as it writes the end line of a waiter
    killed with no time to say why. With the waiter listening: the time watchers.down was written, when it names
    watch-conveyor.sh (the waiter gave up on it, or a held waiter leaves it out). With none: the time of the first end
    line or move line (MOVES: the watchers stopped, and the new copy may end with no end line) after the last start
    line (STARTED, written once the watchers run; a pre-fix waiter wrote STARTED before mktemp, so when that pid ends
    with `ended: no temporary file could be made`, its watchers never ran and the outage time from before that STARTED
    line is kept). Each other line (a try of `waiter.sh --revive`, a hook's note, a waiter that ends before it starts
    its watchers) leaves it as it is, so it does not move the start of one outage."""
    if state == "listening":
        p = common.FD + "/watchers.down"
        if "watch-conveyor.sh" not in _read(p).split("\n"):
            return ""
        try:
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(os.stat(p).st_mtime))
        except OSError:
            return ""
    since = prev = spid = ""
    for line in _read(common.FD + "/waiter.log").split("\n")[-100:]:
        rest = _cut(line, ".*? .*? ")
        parts = line.split(" ", 2)
        pid = parts[1] if len(parts) > 1 else ""
        if _ended(line):
            # A pre-fix waiter wrote "started from" before mktemp, so its mktemp failure never ran watchers.
            if rest == "ended: no temporary file could be made" and spid and pid == spid:
                since = since or prev or parts[0]
            else:
                since = since or parts[0]
            prev = spid = ""
        elif rest.startswith(MOVES):
            since = since or parts[0]
            prev = spid = ""
        elif rest.startswith(STARTED):
            prev, spid, since = since, pid, ""
    return since


def status_tail():
    """Delivery and the watcher's last poll (conveyor-polls.log), after "down since
    <time>; " while the watcher is down (down_since), and the waiter."""
    print("delivery: " + json.dumps(wakes.status(common.FD), ensure_ascii=False))
    state = waiter_state()
    since = down_since(state)
    w = re.split(r"[ \t\n]+", last_line(_read(common.FD + "/conveyor-polls.log")).strip(" \t\n"), maxsplit=3)
    poll = (f"last poll ended {w[1]}, took {w[2].removesuffix('s')} s ({w[3]})" if len(w) == 4 and w[3]
            else "no poll logged yet")
    print(f"watcher: down since {since}; {poll}" if since else f"watcher: {poll}")
    print("waiter: " + state)
