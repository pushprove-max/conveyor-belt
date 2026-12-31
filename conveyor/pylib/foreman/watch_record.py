# SPDX-License-Identifier: Apache-2.0
"""record(), one record's problems at a poll of the Foreman's Conveyor watcher (watch_conveyor.py says what each
problem is and when it wakes), and the helpers its poll and status share: ask, problems() (the jq PROBLEMS, its idle
verdict from idle.py), took() and keepsnap(). watch_conveyor.py main() sets the globals."""
import glob
import json
import math
import os
import re
import shlex
import sys
import time

from ..rowsview import JqError
from ..snapshot.facts import readtext
from ..snapshot.jqv import fromdate_or
from . import common, common_wake, idle, overlines, pushblock, relheld, watch_jq

# The poll's wait (POLL, s), the outage a record is unreachable after (DOWN_S), the longer read (SLOW_S) and the push
# failing that wakes (PUSH_S): the bash watcher's numbers. GAP: the last wait between two polls (waitpoll(),
# pollwait.sh), POLL until one is waited.
POLL, DOWN_S, SLOW_S, PUSH_S = 60, 120, 150, 600
GAP: int = POLL
SEEN: str = ""  # conveyor-reported.txt: "<repo>/<key>" of each problem reported and still there
HELDF: str = ""  # conveyor-held.txt (holdlandings(), watch_conveyor.py)
KINDS: str = ""  # .claude/scripts/dashboard_needs.json
RECS_TEXT: str = ""  # RECS as lib.sh mine prints them, "<repo> TAB <main>" a line
PROBLEMS: str = ""  # watch_jq.problems()
RECS: list[tuple[str, str]] = []
WS = re.compile(r"[ \t\n\v\f\r]+")  # tr's [:space:]
NUM = re.compile(r"[ \t\n]*[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][-+]?[0-9]+)?")
DIGITS = re.compile(r"[0-9]+")
BLOCKED = re.compile(r"(?P<who>[\s\S]*?) is blocked since (?P<t>[0-9T:-]+Z): (?P<why>[\s\S]*)\Z")
ASKED = r'''[group_by(.id)[] | last | select(.answeredAt == null) | .question | strings | scan("#([0-9]+)(?![0-9])") | "#" + .[0]] | unique'''


def anum(s):
    """awk's number of a string: its leading number, else 0."""
    m = NUM.match(s or "")
    return float(m.group()) if m else 0


def words(path, k):
    """`read -r w1 ... wk < path`: the first line's k words, the last the rest of the line; None when the line does not
    read (no file, or no newline after it)."""
    raw = readtext(path)
    if raw is None or "\n" not in raw:
        return None
    w = re.split(r"[ \t]+", raw.split("\n", 1)[0].strip(" \t"), maxsplit=k - 1)
    return w + [""] * (k - len(w))


def fields(row):
    return row.split("\t")


def f(row, i):
    """awk's $<i+1> of a row."""
    return common_wake.fld(row.split("\t"), i)


def key2(row):
    """awk's $1 FS $2 of a row."""
    return f"{f(row, 0)}\t{f(row, 1)}"


def seen_list():
    """The keys reported, conveyor-reported.txt's lines in order."""
    return common._read(SEEN).split("\n")


def write(path, text):
    """text written beside path and moved in; False when it was not."""
    try:
        with open(path + ".tmp", "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write(text)
        os.rename(path + ".tmp", path)
    except OSError:
        return False
    return True


def rm(path):
    try:
        os.unlink(path)
    except OSError:
        pass


def idlefile(repo):
    """The idle marker of record <repo>: a poll read it idle, so the next poll that reads it idle wakes (Record.rows(),
    Poll.reidle())."""
    return f"{common.FD}/conveyor-idle-{repo}.txt"


def touch(path):
    try:
        with open(path, "a", encoding="utf-8"):
            pass
    except OSError:
        return False
    return True


def truncate(path):
    """`: > path`."""
    try:
        with open(path, "w", encoding="utf-8"):
            pass
    except OSError:
        pass


def squeeze(text):
    """`tr -s '[:space:]' ' '` of a text."""
    return WS.sub(" ", text)


def took(s):
    """jq's took of SUITE: minutes, or hours and minutes."""
    return f"{math.floor(s / 60)}m" if s < 3600 else f"{math.floor(s / 3600)}h{math.floor(s % 3600 / 60)}m"


def now_of():
    """${CONVEYOR_FOREMAN_NOW:-$(date +%s)}: the tests' clock, else the time."""
    n = os.environ.get("CONVEYOR_FOREMAN_NOW", "")
    return int(n) if DIGITS.fullmatch(n) else int(time.time())


def ask(repo, main, *args, limit=None, err=None, merge=False, envs=None):
    """lib.sh ask, its stdout less its last newlines: limit, when given, is the text of ASK_LIMIT for this ask alone,
    as `ASK_LIMIT=$1 ask` sets it (the tests' seam sees it); else ${ASK_LIMIT:-45}."""
    e = dict(envs or {})
    lim = common.ask_limit()
    if limit is not None:
        e["ASK_LIMIT"] = str(limit)
        try:
            lim = float(limit)
        except ValueError:
            lim = 45.0
    rc, out = common.ask(repo, main, *args, limit=lim, merge=merge, err=err, envs=e)
    return rc, out.rstrip("\n")


def problems(text, *args, err=None, health=False, nowblocked=False, held=()):
    """jq PROBLEMS of a snapshot's text, with args, each value's $idle whether it has an idle row (idle.idlerow(): idle,
    or paused with released cards that wait), $idlekey and $idletext that row's: (exit, rows). health:
    of a health text, as {health: .}; nowblocked: NOWBLOCKED first (the status); held: the record's released-but-held
    parts, idlerow()'s."""
    prog = ("{health: .} | " if health else "") + PROBLEMS
    prog = (common_wake.NOWBLOCKED if nowblocked else "") + prog
    vs = common_wake.vals(text)
    one = vs is None or len(vs) <= 1
    out = []
    for t, v in [(text, (vs or [None])[0])] if one else [(json.dumps(v), v) for v in vs]:
        try:
            row = idle.idlerow({"health": v} if health else v, held) if vs else None
        except JqError as x:
            if err is not None:
                with open(err, "a", encoding="utf-8") as fh:
                    fh.write(f"jq: error (at <stdin>:0): {x}\n")
            return 5, out
        k, it = row or ("idle", idle.IDLETEXT)
        rc, o = common_wake.jq(prog, t, "-r", *args, "--argjson", "idle", json.dumps(row is not None), "--arg", "idlekey", k,
                               "--arg", "idletext", it, err=err)
        out += o.split("\n") if o else []
        if rc != 0:
            return rc, out
    return 0, out


def keepsnap(repo, rec):
    """The last snapshot of a record that read, kept ($FD/conveyor-snapshot-<repo>.json, written whole and moved in,
    readable by this user alone: it holds the accounts' email addresses): the status shows it when a new one does not
    read."""
    p = f"{common.FD}/conveyor-snapshot-{repo}.json"
    tmp = p + ".tmp"
    try:
        os.makedirs(common.FD, exist_ok=True)
        flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW
        with os.fdopen(os.open(tmp, flags, 0o600), "w", encoding="utf-8", errors="surrogateescape") as fh:
            os.fchmod(fh.fileno(), 0o600)
            fh.write(rec + "\n")
        os.replace(tmp, p)
        # Earlier watchers left a separate private copy for each interrupted process.
        for old in glob.iglob(glob.escape(p) + ".[0-9]*"):
            if DIGITS.fullmatch(old[len(p) + 1:]):
                os.unlink(old)
    except OSError as exc:
        print(f"watch-conveyor: cannot keep snapshot for {repo}: {exc}", file=sys.stderr)
        rm(tmp)


def owed_lines(repo):
    """common_wake.owed_lines of the record, as JSON text: [[<issue>, <line>, <sum>], ...] of the open owed-check
    lines of state.md."""
    return json.dumps(common_wake.owed_lines(f"{common.FD}/state.md", repo, RECS), ensure_ascii=False, separators=(",", ":"))


def _last(rec):
    """The snapshot's last value, None when it has none or a value is no object."""
    vs = common_wake.vals(rec)
    return vs[-1] if vs and all(isinstance(v, dict) for v in vs) else None


def keepkeys(rec, hist=True):
    """The reported keys that stay reported while the read cannot say whether their problem cleared, and the new held
    issues' keys always (each is named in one wake only, a closed and reopened one too): while gh did not
    list the open issues, health's before null (views.sh), the snapshot's open null (snapshot.sh); while the control
    record changed after the snapshot was made (controlNewer: idle.idle_of() calls no such snapshot idle) and the
    belt is still empty, the idle keys (a card on the belt ends the idle period: a kept key would hold the next idle
    wake), or the next two polls of the rebuilt snapshot woke again for the same idle state; while the history was
    asked for and did not read (hist False: Record.history()), the owed-check keys, or the next good history read woke
    again for the same check; while a follow-up is still in the queue (queue.cards), its file-change keys: a released
    card has no fileChanged (parts.fufiles() reads held cards only), so a hold again on the same commit woke again;
    while a card is open on the belt (belt, landed not true), its longwait:<card> key, so an intervening poll while it
    runs between waits does not drop the key and let a later wait (with carried wait time) wake again; while a push
    runs, its pushslow: keys, and while a landing is the oldest not pushed, its pushlate: keys: a kept snapshot of an
    earlier time, or a hold that came and went, woke again for a turn already told."""
    v = _last(rec)
    h = v.get("health") if v is not None else None
    # An unreadable push record hides both rows and skips the history read.
    unknown = pushblock.push_unknown(h)
    # A new held issue's key and a red remote CI full-SHA key stay always: one wake per issue / (repo, full_sha),
    # surviving red -> pending -> red and red -> unavailable -> red transitions without duplicate wakes.
    keep = ["newheld:", "remoteci:"]
    if not hist or unknown:
        keep.append("owed:")
    if unknown:
        keep.extend(["push(:|$)", "pushtimeout:", "pushbusy:", "prmerge:", "pushslow:", "pushlate:"])
    elif isinstance(h, dict):
        p, un = h.get("pushing"), h.get("unpushed")
        keep += [re.escape(f"pushslow:{p.get('started')}:{p.get('pid')}:")] if isinstance(p, dict) else []
        keep += [re.escape(f"pushlate:{un[0].get('card')}:")] if isinstance(un, list) and un and isinstance(un[0], dict) else []
    if v is None:
        return "|".join(keep)
    q = v.get("queue")
    cs = q.get("cards") if isinstance(q, dict) else None
    keep += [f"fuchanged:{re.escape(x['card'])}:" for x in cs if isinstance(x, dict) and isinstance(x.get("card"), str)
             and x["card"] != ""] if isinstance(cs, list) else []
    bl = v.get("belt")
    # A stale poll can miss a threshold or return the second review again after the fourth.
    if v.get("recordsNewer") is True or not isinstance(bl, list):
        keep.append("rounds:")
    if isinstance(bl, list):
        for x in bl:
            if isinstance(x, dict) and x.get("landed") is not True and isinstance(x.get("card"), str) and x["card"]:
                card = re.escape(x["card"])
                keep.extend([f"longwait:{card}$", f"rounds:{card}(:4)?$"])
    return "|".join(keep + ([] if not isinstance(h, dict) or h.get("before") is not None else ["before:"])
                    + (["benefit:"] if v.get("open") is None else [])
                    + (["idle"] if v.get("controlNewer") is True and v.get("belt") == [] else []))


def ghread(rec):
    """The GitHub read of the snapshot's health (ghRead), "" when it has none."""
    v = _last(rec)
    h = v.get("health") if v else None
    return h["ghRead"] if isinstance(h, dict) and isinstance(h.get("ghRead"), str) else ""


def nobefore(h):
    """"1" when health's before is null (gh did not list the open issues), else ""; None when health does not read."""
    vs = common_wake.vals(h)
    if vs is None or not all(v is None or isinstance(v, dict) for v in vs):
        return None
    return "\n".join("1" if (v or {}).get("before") is None else "" for v in vs)


class Record:
    """One record's problems at a poll (record()): rows() gives them, each "<repo> TAB <key> TAB <kind> TAB <issues>
    TAB <text>"."""

    def __init__(self, repo, main, now, awaited):
        self.repo, self.main, self.now, self.awaited = repo, main, now, awaited
        p = f"{common.FD}/conveyor-%s-{repo}"
        self.down, self.idle, self.noloop, self.ghreach, self.ghout = p % "down" + ".txt", idlefile(repo), p % "noloop" + ".txt", p % "ghreach" + ".txt", p % "ghout" + ".txt"
        self.stuckf, self.errf, self.histf = p % "stuck" + ".txt", p % "watch" + ".err", p % "history" + ".json"
        self.reading, self.notesf, self.blockf = p % "reading" + ".txt", p % "setaside" + ".txt", p % "blocked" + ".txt"
        self.owed = owed_lines(repo)
        self.rec, self.cur, self.hcur, self.nb = "", [], [], ""
        self.first, self.goes, self.fails = now, False, 0
        self.tried, self.outcome, self.used, self.histread = False, "ok", "snapshot", True
        self.snapshot_at = self.blocked_count = "unavailable"

    def args(self, health=False):
        a = ["--argjson", "push", str(PUSH_S), "--argjson", "now", str(self.now), "--argjson", "poll", str(POLL)]
        if health:
            return a + ["--argjson", "await", "[]", "--argjson", "hist", "[null]", "--slurpfile", "kinds", KINDS]
        return a

    def new(self, rows):
        """The rows whose key is not reported yet."""
        s = common_wake.lines_of(SEEN)
        return [x for x in rows if f(x, 0) != "" and f"{self.repo}/{f(x, 0)}" not in s]

    def readhealth(self):
        """`conveyor.sh health`'s blocked, waiting, before and blockpause rows (hcur), as PROBLEMS gives them, less a
        card review-retry gives back; False when health does not read."""
        rc, h = ask(self.repo, self.main, "health", err=self.errf)
        nb = nobefore(h) if rc == 0 else None
        if nb is None:
            return False
        self.nb = nb
        rc, rows = problems(h, *self.args(health=True), err=self.errf, health=True)
        if rc != 0:
            return False
        hcur = [x for x in rows if re.match(r"(blocked|waiting|before|blockpause):", f(x, 0))]
        skip = common_wake.retryable(h, ".blocked", self.repo, self.main, self.errf, SEEN)
        if skip:
            s = {"blocked:" + f(x, 0) for x in skip if f(x, 1) != "held"}
            hcur = common_wake.rrheld(skip, [x for x in hcur if f(x, 0) not in s])
        self.hcur = hcur
        return True

    def past_pushes(self, snap, hist):
        """History drops old pushes. Check missing waits on the host before allowing a closure wake."""
        opened = snap.get("open")
        issues = opened.get("issues") if isinstance(opened, dict) else None
        belt = snap.get("belt")
        if (not isinstance(issues, list) or not isinstance(belt, list)
                or snap.get("recordsNewer") is True or snap.get("controlNewer") is True):
            return
        if not all(isinstance(x, dict) and isinstance(x.get("issue"), int) for x in issues + belt):
            return
        ids, bound = overlines.issue_range(snap, issues)
        live = {x["issue"] for x in belt}
        missing = [i for i, _ in json.loads(self.awaited) if str(i) not in ids and i not in live]
        if not missing:
            return
        # Archive appends ended lines before removing live ones. Read live first so a move cannot hide a push.
        state = common.ask_line(self.repo, self.main, ("state-dir",), {})
        query = '[inputs | select(.step == "pushed" and (.issue | IN($wait[]))) | {issue,sha}]'
        cmd = (f's=$({state}) && [ -n "$s" ] && set -o pipefail && '
               '{ cat "$s/cards.jsonl" && { [ ! -e "$s/archive/ended.jsonl" ] || cat "$s/archive/ended.jsonl"; }; } | '
               f'jq -nc --argjson wait {shlex.quote(json.dumps(missing))} {shlex.quote(query)}')
        rc, out = common.askrun(cmd, common.ask_limit(), err=self.errf)
        vs = common_wake.vals(out) if rc == 0 else None
        if not vs or len(vs) != 1 or not isinstance(vs[0], list):
            why = f"exit {rc}" if rc else "expected a list of pushes"
            print(f"watch-conveyor: cannot check older pushes for {self.repo}: {why}", file=sys.stderr)
            return
        hist.setdefault("pushedCards", []).extend(vs[0])
        # Wait lines have no timestamp. Only the snapshot's highest issue can bound the listing.
        self.closed = [i for i in missing if overlines.closed(str(i), ids, [bound], None)]

    def history(self, limit, snap):
        """The history asked for when the snapshot alone does not say an awaited or owed issue pushed,
        else null; False when it was asked for and did not read."""
        rc = common_wake.jq(watch_jq.HISTNEED, self.rec, "-e", "--argjson", "await", self.awaited, "--argjson", "owed", self.owed)[0]
        hist = None
        self.closed = []
        if rc == 0:
            status, out = ask(self.repo, self.main, "history", limit=limit, err=self.errf)
            vs = common_wake.vals(out) if status == 0 else None
            if vs and len(vs) == 1 and isinstance(vs[0], dict):
                self.past_pushes(snap, vs[0])
                hist = json.dumps(vs[0], separators=(",", ":"), ensure_ascii=False)
            else:
                why = f"exit {status}" if status else "expected one JSON object"
                print(f"watch-conveyor: cannot read history for {self.repo}: {why}", file=sys.stderr)
        with open(self.histf, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write((hist or "null") + "\n")
        return rc != 0 or hist is not None

    def kept(self):
        """This record's held landings kept in conveyor-held.txt (holdlandings()), for PROBLEMS to make again those the
        read no longer lists."""
        if not os.path.exists(HELDF):
            return "[]"
        rows = [fields(x) for x in common._read(HELDF).split("\n")[1:] if f(x, 0) == self.repo]
        return json.dumps([{"key": r[1] if len(r) > 1 else None, "issues": r[3] if len(r) > 3 else None,
                            "text": r[4] if len(r) > 4 else None} for r in rows], ensure_ascii=False)

    def readsnap(self, limit):
        """The snapshot (rec), the history file and cur, the problems; nonzero when the record does not read (the
        ask's exit when it failed)."""
        if common_wake.setasidekeep(self.notesf, self.repo, common_wake.heard(common._read(self.errf)), SEEN):
            truncate(self.errf)  # emptied only once its set-aside notes not woken yet are kept: each is said once
        rc, self.rec = ask(self.repo, self.main, "snapshot", limit=limit, err=self.errf)
        if rc != 0:
            return rc
        snap = _last(self.rec) or {}
        records = snap.get("recordsNow")
        blocks = records.get("blocked") if isinstance(records, dict) else None
        at = fromdate_or(snap.get("snapshotAt"))
        # recordsNow includes blocks written after the kept build read health, even within the same second.
        refresh = isinstance(blocks, list) and any(
            isinstance(b, dict) and isinstance(b.get("card"), str) and
            (at is None or fromdate_or(b.get("since"), -1) >= at) for b in blocks
        )
        if common_wake.has_object(self.rec):
            keepsnap(self.repo, self.rec)
            if refresh:
                self.rec = common_wake.recheck(self.repo, self.main, self.rec, self.errf, refresh=True)
                snap = _last(self.rec) or {}
            else:
                self.rec = common_wake.recheck(self.repo, self.main, self.rec, self.errf)
        try:
            self.histread = self.history(limit, snap)
        except OSError as exc:
            print(f"watch-conveyor: cannot save history for {self.repo}: {exc}", file=sys.stderr)
            return 1
        kept = self.kept() if self.histread else "[]"
        # The released-but-held parts are read only for a snapshot with an idle row, idle or paused: their names go in
        # that row's text (idle.idlerow()).
        held = relheld.names(self.repo) if idle.hasrow(self.rec) else []
        rc, self.cur = problems(self.rec, *self.args(), "--argjson", "await", self.awaited, "--argjson", "kept", kept,
                                "--argjson", "closed", json.dumps(self.closed),
                                "--argjson", "owed", self.owed, "--argjson", "filed", json.dumps(common.filed_of(self.repo)), "--slurpfile", "hist", self.histf, "--slurpfile", "kinds", KINDS, err=self.errf, held=held)
        if rc == 0:
            # Count the refreshed list when a new block required a health read.
            at, health = snap.get("snapshotAt"), snap.get("health")
            blocked = health.get("blocked") if isinstance(health, dict) else None
            if isinstance(at, str) and re.fullmatch(r"[0-9T:.Z+-]+", at):
                self.snapshot_at = at
            if isinstance(blocked, list):
                self.blocked_count = str(len(blocked))
        return rc

    def reviewretry(self):
        """Each card review-retry gives back is given back with `conveyor.sh retry <issue>` on the record's host, its
        act logged; its line keeps only its key. A failed retry or unlogged act wakes as the block does, with why."""
        rr = common_wake.retryable(self.rec, ".health.blocked", self.repo, self.main, self.errf, SEEN)
        self.cur = common_wake.rrheld(rr, self.cur)
        for card, issue in ((f(x, 0), f(x, 1)) for x in rr if f(x, 0) != "" and f(x, 1) != "held"):
            rc, out = ask(self.repo, self.main, "retry", issue, limit=SLOW_S, merge=True, envs={"CONVEYOR_REVIEWRETRY": card})
            note = f"the review-retry of #{issue} failed"
            if rc == 3 and f"review-retry already gave back card {card} of issue #{issue};" in out:
                note = ""
            elif rc == 0:
                note = ""
                act, out = ask(self.repo, self.main, "auto", "act", "review-retry", f"retried #{issue}: its card {card} was blocked by its review", merge=True)
                if act != 0:
                    rc, note = act, f"#{issue} was retried (review-retry), but the act was not logged"
            out = squeeze(out + "\n").strip(" ")[:200]
            n = f"{note}: {out or f'exit {rc}'}" if note else ""
            self.cur = [_retried(x, card, n) for x in self.cur]

    def asked(self):
        """The issues an open question of the record's decision ledger names ("#<n>")."""
        d = common.ledger(self.repo, self.main)
        p = f"{d}/.claude/metrics/decisions.jsonl" if d is not None else ""
        if not p or not os.path.isfile(p):
            return set()
        rc, out = common_wake.jq(ASKED, common._read(p), "-cs")
        try:
            return set(json.loads(out)) if rc == 0 else set()
        except (ValueError, TypeError):
            return set()

    def stillblocked(self):
        """A blocked card reported and still blocked 30 minutes after a poll first listed it wakes again, then once
        each hour (watch_conveyor.py says why); conveyor-blocked-<repo>.txt holds when each was first listed."""
        asked, seen, first = self.asked(), common_wake.lines_of(SEEN), {}
        for x in common._read(self.blockf).split("\n"):
            r = fields(x)
            if len(r) == 3 and NUM.fullmatch(r[2]):
                first[f"{r[0]}\t{r[1]}"] = anum(r[2])
        keep, wake = [], []
        for x in self.cur:
            r = fields(x)
            m = BLOCKED.match(r[3]) if len(r) == 4 and r[0].startswith("blocked:") and r[3] != "" else None
            if m is None:
                continue
            card, t = r[0][len("blocked:"):], m["t"]
            fst = first.get(f"{card}\t{t}", self.now)
            keep.append(f"{card}\t{t}\t{_jnum(fst)}\n")
            e = self.now - fst - 1800
            if e >= 0 and f"{self.repo}/blocked:{card}" in seen:
                text = "" if r[2] in asked else f"{m['who']} has been blocked for {took(self.now - fromdate_or(t, fst))} (since {t}): {m['why']}"
                wake.append(f"stillblocked:{card}:{t}:{_jnum(math.floor(e / 3600))}\tstill blocked\t{r[2]}\t{text}")
        write(self.blockf, "".join(keep))
        self.cur += wake

    def outage(self):
        """The outage so far ($down: its first failed poll, the end of its last and how many failed in a row): a gap
        of more than three polls since the last failed one ended is a new outage, timed from now. goes: the last
        failed poll's outage goes on, so its reported unreachable key is still this outage's."""
        w = words(self.down, 3) or ["", "", ""]
        if DIGITS.fullmatch(w[0]) and DIGITS.fullmatch(w[1]) and self.now - int(w[1]) <= GAP * 3:
            self.first, self.goes = int(w[0]), True
            self.fails = int(w[2]) if DIGITS.fullmatch(w[2]) else 0

    def snapread(self, limit):
        touch(self.reading)
        rc = self.readsnap(limit)
        rm(self.reading)
        return rc

    def failed(self, rc):
        """A failed read: its last failed poll saved, health read again, and, from the third failed poll in a row
        over DOWN_S, the longer read; the read's exit after it."""
        self.outcome, self.used, self.fails = "slow" if rc in (124, 137) else "failed", "none", self.fails + 1
        ok = True
        if not self.goes and os.path.exists(SEEN) and f"{self.repo}/unreachable" in common_wake.lines_of(SEEN):
            ok = write(SEEN, "".join(x + "\n" for x in seen_list() if x != f"{self.repo}/unreachable"))
        if ok:
            write(self.down, f"{self.first} {self.now} {self.fails}\n")
        hnew = []
        if self.readhealth():
            self.used, hnew = "health", self.new(self.hcur)
        if not hnew and self.fails >= 3 and self.now - self.first >= DOWN_S:
            self.tried = True
            rc = self.snapread(SLOW_S)
            if rc == 0:
                self.outcome, self.used = "slow", "snapshot"
        return rc

    def read(self):
        """The record read (watch_conveyor.py says in what order and why); its exit, the poll log's line added."""
        self.outage()
        hnew = self.new(self.hcur) if os.path.exists(self.reading) and self.readhealth() else []
        if hnew:
            rc, self.outcome, self.used = 1, "skipped", "health"
        else:
            rc = self.snapread(os.environ.get("ASK_LIMIT") or "45")
            if rc != 0:
                rc = self.failed(rc)
        try:
            with open(common.FD + "/conveyor-poll.now", "a", encoding="utf-8") as fh:
                fh.write(f"{self.repo}: {self.outcome}, read {self.used}, snapshot {self.snapshot_at}, blocked {self.blocked_count}\n")
        except OSError:
            pass
        return rc

    def thirdpoll(self, key, path, hread):
        """The key left in cur only on the third poll in a row that lists it, and on each poll while it stays reported.
        Each poll that lists it saves its time, the third and later too. A key still reported is the same outage: no
        good read came since its wake, as one drops the key (ok() leaves it out of cur), and polls that did not read
        (notread()) keep it but do not time this file. Counted again after such a gap, the reported key went and the
        alert woke again three polls later."""
        if not any(x.startswith(key + "\t") for x in self.cur):
            rm(path)
            return
        w = words(path, 3) or ["", "", ""]
        n = int(w[0]) if DIGITS.fullmatch(w[0]) and DIGITS.fullmatch(w[1]) and self.now - int(w[1]) <= GAP * 3 else 0
        if not (hread and n != 0 and w[2] == hread):
            n += 1
        if f"{self.repo}/{key}" in common_wake.lines_of(SEEN):
            n = 3
        try:
            with open(path, "w", encoding="utf-8", errors="surrogateescape") as fh:
                fh.write(f"{min(n, 3)} {self.now} {hread}\n")
        except OSError:
            pass
        if n < 3:
            self.cur = [x for x in self.cur if not x.startswith(key + "\t")]

    def stuck(self):
        """A stuck or stopped card only once two snapshots in a row, at least a poll apart, list it; at once when its
        file cannot be written."""
        if not touch(self.stuckf):
            return
        t = {f(x, 0): f(x, 1) for x in common._read(self.stuckf).split("\n")}
        out, keep = [], []
        for x in self.cur:
            k = f(x, 0)
            if re.match(r"(stuck|stopped):", k):
                s = t.get(k, str(self.now))
                keep.append(f"{k}\t{s}\n")
                if self.now - anum(s) < POLL:
                    continue
            out.append(x)
        if write(self.stuckf, "".join(keep)):
            self.cur = out

    def confirm_noloop(self):
        """A noloop row only after two polls in a row and live health not reporting loop: true; kept when health fails
        to read or omits a boolean loop. Already-reported noloop stays reported without re-asking health."""
        if not any(f(x, 0) == "noloop" for x in self.cur):
            rm(self.noloop)
            return
        if f"{self.repo}/noloop" in common_wake.lines_of(SEEN):
            return
        if not os.path.exists(self.noloop) and touch(self.noloop):
            self.cur = [x for x in self.cur if f(x, 0) != "noloop"]
            return
        rc, h = ask(self.repo, self.main, "health", limit=10, err=self.errf)
        v = _last(h) if rc == 0 else None
        if isinstance(v, dict) and v.get("loop") is True:
            rm(self.noloop)
            self.cur = [x for x in self.cur if f(x, 0) != "noloop"]

    def ok(self):
        """The rows of a record that read."""
        rm(self.down)
        keep = keepkeys(self.rec, self.histread)
        p = self.repo + "/"
        # A kept key goes in once, and not when the read made its row again (an owed check whose landing the snapshot
        # still lists): else each poll wrote it to conveyor-reported.txt once more, and the next kept all its copies.
        if keep:
            have = {f(x, 0) for x in self.cur}
            for k in dict.fromkeys(x[len(p):] for x in seen_list() if x.startswith(p) and re.match(f"({keep})", x[len(p):])):
                if k not in have:
                    self.cur.append(k + "\t\t\t")
                    have.add(k)
        # Any form of the idle row (idle.idlerow(): idle, or paused with released cards that wait) needs this marker.
        if not any(idle.iskey(f(x, 0)) for x in self.cur):
            rm(self.idle)
        elif not os.path.exists(self.idle):
            touch(self.idle)
            self.cur = [x for x in self.cur if not idle.iskey(f(x, 0))]
        self.confirm_noloop()
        hread = ghread(self.rec)
        self.thirdpoll("ghreach", self.ghreach, hread)
        self.thirdpoll("gh", self.ghout, hread)
        self.stuck()
        self.reviewretry()
        self.stillblocked()
        self.cur = pushblock.pushsame(self.repo, self.rec, self.cur, SEEN)

    def notread(self):
        """The rows of a record that did not read: its reported keys stay reported, health's rows are this poll's. When
        health read, its blocked, waiting and blockpause keys and the still-blocked reminders are health's alone: the
        reminders, as stillblocked() makes them again from health's blocked rows, else a key was kept and made again,
        and written twice to conveyor-reported.txt."""
        s = common_wake.lines_of(SEEN)
        p = self.repo + "/"
        for k, path in (("idle", self.idle), ("noloop", self.noloop), ("ghreach", self.ghreach), ("gh", self.ghout)):
            if not any(x.startswith(p) and (idle.iskey(x[len(p):]) if k == "idle" else x[len(p):] == k) for x in s):
                rm(path)
        health = self.used == "health"
        self.cur = [x[len(p):] + "\t\t\t" for x in seen_list() if x.startswith(p)
                    and (x != p + "unreachable" or (not self.tried and self.goes))
                    and not (health and (re.match(r"(blocked|waiting|blockpause|stillblocked):", x[len(p):]) or (self.nb == "" and x[len(p):].startswith("before:"))))]
        self.cur += self.hcur
        if health:
            self.stillblocked()
        err = squeeze(readtext(self.errf) or "").encode("utf-8", "surrogateescape")[-200:].decode("utf-8", "surrogateescape").rstrip("\n")
        if not os.path.isfile(KINDS):
            err = (f"the Conveyor install {common.FHERE.removesuffix('/conveyor/foreman')} the Foreman's watcher runs from is gone; run "
                   f"/conveyor-belt:setup in {self.main} to install the project's engine again")
        if self.tried:
            m = abs(self.now - self.first) // 60 * (1 if self.now >= self.first else -1)
            self.cur.append(f"unreachable\tunreachable\t\tno snapshot for {m} minutes" + (f" ({err})" if err else ""))

    def rows(self):
        """The record's problems now, each line "<repo> TAB <key> TAB <kind> TAB <issues> TAB <text>"; the reads'
        set-aside notes and those kept from a poll stopped before its wake (setasidekeep()) wake once."""
        if self.read() == 0:
            self.ok()
        else:
            self.notread()
        notes = common._read(self.notesf) + "\n" + common_wake.heard(common._read(self.errf))
        return [f"{self.repo}\t{x}" for x in self.cur + common_wake.setasiderows(notes) if f(x, 0) != ""]


def _jnum(v):
    """A number as jq prints it."""
    return str(int(v)) if float(v).is_integer() and abs(v) < 1e17 else repr(v)


def _retried(row, card, note):
    """The row of the card review-retry gave back: its key alone, or its text with why the retry did not hold."""
    r = fields(row)
    if r[0] != "blocked:" + card:
        return row
    if note == "":
        return r[0] + "\t\t\t"
    r += [""] * (4 - len(r))
    r[3] += "; " + note
    return "\t".join(r)
