# SPDX-License-Identifier: Apache-2.0
"""The cards not yet reported (stop.py reply): the stop is refused, at every stop, while a card of this Foreman's
projects is not yet reported and the turn took no step on it. Retrying or shutting the card is always open (asking the
owner too, unless auto is on in full), so the turn can always end.
A card the wake names "<repo>: not yet reported: blocked <ref>" (watch-conveyor.sh unreported), or names in its own
first wake as "<repo>: <ref> is blocked since <time>: <why>" (watch-conveyor.sh record, read as the same line), needs,
since it blocked, a change of its state (health no longer holds it blocked as the line says: common.blocked_now and
fresh_gone), an act logged under a standing kind (a row of a ruling log written at or after the block time health gives,
and not marked void, nor the engine's log of a follow-up it let through: common_wake.act_row), a retry of the card id
the line or health gives, or with neither, of a card of the issue the line names (its blocked line in retried.jsonl of
the record's host, given back at or after that block time, or else the block time the line's first wake gives, or else
the wake's time: common_wake.hostretried, read also
when health does not read; issue 2712) or an AskUserQuestion of this
turn whose one question names it and whose result is no error (one a hook denied never reached the owner). The lines
are read from last-wake.txt only in a turn that the wake opens (a meta entry that holds it), and only for a project
this Foreman watches (mine): wake text the owner pastes or quotes in a prompt is no wake, and another Foreman's
project is not this one's. A line under this checkout's folder name, queued before a record named the checkout, is
read as that record's (folder_alias). A card whose record's health does not read (the build host not reached) is still held,
unless the snapshot the watcher kept of that record was read on the host after the wake and no longer holds it as the line says
(a retry in another session moved it). Its block time is then read from the snapshot the watcher kept of that record
for the card id its line names, and only
when that snapshot does not list that card does its act count from the block time the line's first wake gives, or,
with none, from the wake's time (last-wake.txt's).
The ruling logs read are this Foreman's own ($FD/rulings.jsonl) and the one of the record's host (common_wake.hostacts). A
text names the card only by its id, or, for a card the line names by its issue ("#<n>"), by its project with that issue
written together ("<project> #<n>", "<project> issue #<n>", not after a "/"), or by the GitHub repository of the
record's main checkout where its belt runs (common.host_slug on the host file's ssh target, else repo_slug here),
owner and name, with the issue: "<owner>/<name>#<n>" or the issue's link. Not by "#<n>" alone, nor by a fork's link:
two projects can each have an issue #7, and the Foreman's records share one ruling log on a machine.
A card `foreman status` names "not yet reported" is held so too, whatever opened the turn: one health lists blocked for
two of the watcher's polls (2 x 60 s) or more that no wake was put for (its key is not in conveyor-reported.txt), or
that a wake still pending, or one relayed at a stop a hook refused, names (bug, issue 1657: the status named such a card
while the Foreman replied "Idle"). So is a card health lists in its asks for 2 minutes or more, named "not yet
reported: asks <ref> (card <id>)": only the owner's answer clears it: this turn's AskUserQuestion that names it, or an
owner's ruling (source "ask", not void) since it asked whose question names it; a standing act does not. With auto on in
full the owner is away and the picker is refused, so its question listed for the owner in the auto log clears it too
(bug, issue 2675). Its age is read on the clock common.filing_now gives (CONVEYOR_NOW when set).
A split part held under an issue released after the hold is held so too, at every stop, as "not yet reported: released
but held <card id> (issue #<n>)" (relheld.py)."""
import glob
import os
import re

from ..cardruns import epoch
from ..snapshot.acts import Bad, values
from ..snapshot.jqv import (
    JqError,
    each,
    g,
    jcmp,
    loads,
    test,
    todate,
    tostring,
    truth,
    unique,
)
from . import common, common_wake, relheld


def line_repo(line, repos):
    """The project of repos a line starts with as "<repo>: ", the longest first, or None: a checkout no record names is
    named for its folder, which can hold ": ", so the project is not read from the line's text alone."""
    return max((r for r in repos if line.startswith(r + ": ")), key=len, default=None)


def folder_alias():
    """{<this checkout's folder name>: <its own record's name>} (mine own; lib.sh fresh_alias calls this too): a wake
    the checkout queued under its folder name before a record named it is that record's. {} when no record is this
    checkout's, or the folder name is a record's own name."""
    f = common.CONVEYOR_MAIN.split("/")[-1]
    recs, own = common.records(quiet=True), common.mine(quiet=True, own_only=True)
    if not f or not recs or not own or any(r == f for r, _ in recs) or own[0][0] == f:
        return {}
    return {f: own[0][0]}


def wake_data(turn):
    """A later wake can replace last-wake.txt while a terminal turn is still open."""
    if "waked" in turn:
        return turn["opening"], turn["waked"]
    path = common.FD + "/last-wake.txt"
    try:
        waked = os.stat(path).st_mtime
    except OSError:
        waked = None
    return common._read(path), waked


def wake_lines(text, repos, alias=None):
    """Each "not yet reported" line of the wake of the projects repos, in order, with the block time its first
    wake gives it ("<repo>: <ref> is blocked since <time>: <why>", a time of the full form "YYYY-MM-DDTHH:MM:SSZ" that
    epoch() reads), or "" when the line gives none (watch-conveyor.sh unreported's) or gives it in another form. A line
    under a name of alias (folder_alias) whose record is in repos is given under that record's name."""
    out, cut = [], " is blocked since "
    alias = {k: v for k, v in (alias or {}).items() if v in repos}
    for x in text.split("\n"):
        r = line_repo(x, [*repos, *alias])
        n = len(r) + 2 if r is not None else 0
        line, t = (x if r is not None and re.fullmatch(r"not yet reported: blocked .+", x[n:]) else ""), ""
        # The phrase is looked for after the project's name alone: a checkout's own name can hold it.
        i = x.find(cut, n) if r is not None else -1
        tm = re.match(r"([0-9T:-]+Z): ", x[i + len(cut):]) if i > n else None
        if tm:
            line = x[:n] + "not yet reported: blocked " + x[n:i]
            t = tm.group(1) if epoch(tm.group(1)) is not None else ""
        line = alias[r] + line[len(r):] if line and r in alias else line
        out += [(line, t)] if line else []
    return out


def _cat(pattern):
    """cat of the files a glob names, in order, less its last newlines ("" with none)."""
    return "".join(common._read(p, whole=True) for p in sorted(glob.glob(pattern))).rstrip("\n")


def pending():
    """The wakes still pending, and, when the waiter relayed them at a stop a hook refused, those relayed then, a line
    apiece."""
    pend = _cat(common.PENDING + "/*.wake")
    k = common._read(common.FD + "/sent-stop").split("\n", 1)[0]
    if k and k in common._read(common.FD + "/refused-stops").split("\n"):
        pend += "\n" + _cat(common.PENDING + "/*.wake.sent-*")
    return pend.split("\n")


def _status_line(r, i, seen, pend):
    """`foreman status`'s line of the blocked entry i of record r, or None when it is reported."""
    why = i.get("why") if isinstance(i.get("why"), str) else ""
    ref, card, since = tostring(i.get("ref")), tostring(i.get("card")), i["since"]
    if why.startswith("asks: "):
        return f"{r}: not yet reported: asks {ref} (card {card})"
    nr, byissue = f"{r}: not yet reported: blocked {ref}", test(i.get("ref"), "^#[0-9]+$")
    if f"{r}/blocked:{card}" not in seen or any(
            byissue and (p.startswith(f"{r}: {ref} is blocked since {since}:") or p == nr)
            or p.startswith(f"{r}: {ref} (card {card}) is blocked since {since}:") or p == f"{nr} (card {card})"
            for p in pend):
        return f"{nr} (card {card})"
    return None


def status_left(left, nowall):
    """left, then each other card `foreman status` names "not yet reported" (nowall: blocked_now's object, with the
    kept snapshot's cards of a record whose health does not read), sorted. JqError where jq stops."""
    seen = common._read(common.FD + "/conveyor-reported.txt").split("\n")
    pend, t, out = pending(), common.filing_now(), []
    for r, items in nowall.items():
        for i in each(items):
            s = epoch(i.get("since")) if isinstance(i, dict) and isinstance(i.get("since"), str) else False
            if s is not False and t - (t if s is None else s) >= 120:
                out += [x for x in [_status_line(r, i, seen, pend)] if x is not None]
    return left + unique([x for x in out if x not in left])


def _line_kind(line, repos):
    """The kind ("blocked" or "asks") of a "not yet reported" line of repos, read only after "<repo>: " so a
    checkout name holding ": not yet reported: asks " or ": not yet reported: blocked " is never mistaken for it."""
    r = line_repo(line, repos)
    if r is None:
        return None
    rest = line[len(r) + 2:]
    if rest.startswith("not yet reported: blocked "):
        return "blocked"
    if rest.startswith("not yet reported: asks "):
        return "asks"
    return None


def names(texts, c, r, n, slug, aliases=()):
    """Whether a text names the card id c, or the issue n with the project r (or a folder alias of r from the relayed
    wake), or with the repository slug ("owner/name"), written together; a word is matched whole, as #7 is not #70,
    c7 is not c70 and alpha is not alpha-2, and a project's name not after a "/", as fork/alpha is another repository."""
    def word(w):
        return r"(?<![A-Za-z0-9._-])" + w + r"(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-])"
    pats = [re.compile(word(re.escape(c)))] if c else []
    if n:
        for p in (r, *aliases):
            if p:
                pats.append(re.compile(word(r"(?<!/)(`?)" + re.escape(p) + r"\1(?:'s)?(?:\s+issue)?\s*#" + n)))
        pats += [re.compile(r"(?:^|[^A-Za-z0-9._/-]|://[A-Za-z0-9.-]+/)" + re.escape(slug) + r"(?:#|/issues/)" + n
                            + r"(?![0-9])", re.IGNORECASE)] if slug else []
    return any(p.search(x) for x in texts if isinstance(x, str) for p in pats)


def record_slug(r):
    """The repository of the record r where its belt runs: "" when it does not read."""
    m = common.recmain(r)
    return ((common.host_slug(m) if common.host_ssh() else common.repo_slug(m)) or "") if m else ""


def _since(rows, since):
    return [x.get("answer") for x in rows if isinstance(x.get("utc"), str) and x["utc"] >= since]


def _json(x):
    """fromjson? of a line: None when it does not read."""
    try:
        return loads(x)
    except ValueError:
        return None


def _norm(s):
    return re.sub(r" $", "", re.sub(r"^ ", "", re.sub(r"\s+", " ", s), count=1), count=1)


def automode(path):
    """lib/standing.sh automode, read for its log: the log of the auto mode at path when it is on in full; None when
    it is off, narrow or does not read."""
    try:
        vs = values(common._read(path))
    except Bad:
        return None
    logs = [v["log"] for v in vs if isinstance(v, dict) and v.get("scope") == "full" and isinstance(v.get("since"), str)
            and isinstance(v.get("log"), str)]
    return "\n".join(logs) if logs else None


class Cards:
    """What the stop reads, once each, to judge the cards: the turn, health now, this Foreman's ruling log, the
    record's slug, its host's acts and its auto log's lines; repos are the projects this Foreman watches (mine)."""

    def __init__(self, turn, now, repos, lines, waked, alias=None):
        self.turn, self.now, self.repos = turn, now, repos
        self.aliases = {}
        for k, v in (alias or {}).items():
            self.aliases.setdefault(v, []).append(k)
        log = common._read(common.FD + "/rulings.jsonl")
        # This Foreman's own ruling log: rows of an act, {utc, answer}; and its owner's live rulings, {utc, answer: the
        # question}: a row of the owner's answer to a picker (.claude/hooks/ruling-log.sh, source "ask") with an answer
        # given, a question as text, and no void mark other than false or null (as ruling-cite-gate.sh ruling_id_ok
        # reads one): a ruling the owner withdrew answers nothing.
        self.acts = common_wake.act_rows(log)
        self.own = [{"utc": v.get("utc"), "answer": v["question"]} for v in map(_json, log.split("\n"))
                    if isinstance(v, dict) and v.get("source") == "ask" and not truth(v.get("void"))
                    and isinstance(v.get("answer"), str) and v["answer"] and isinstance(v.get("question"), str)]
        # The wake's time, as a ruling row's utc: the time an act counts from when neither health nor the line's first
        # wake (self.ws below) gives a block time.
        self.wt = todate(int(waked)) if waked is not None else ""
        # The block time each line of the wake gives (wake_lines), read before the wake's time: a waiter delivers a
        # wake after the card blocked, and a step taken between the two is a step on it (issue 2712 review). A line the
        # wake holds twice takes the later time, and none when a copy of it gives none.
        ws = {}
        for line, t in lines:
            ws.setdefault(line, []).append(t)
        self.ws = {k: max(v) if all(v) else "" for k, v in ws.items()}
        self.slug, self.hostacts, self.hostwait, self.hostretried = {}, {}, {}, {}
        self.auto, self.autoread = None, False

    def _slug(self, r):
        """The repository of the record where its belt runs, read once: "" when it does not read."""
        if r not in self.slug:
            self.slug[r] = record_slug(r)
        return self.slug[r]

    def entry(self, r, ref, c, kind, kept):
        """(since, card, why) health gives for the card, or else the kept snapshot's for the card of the line's id
        alone: a snapshot kept before the card was retried names the card before it (each retry is a new card), whose
        block time is older and whose act is no step on this one. An asks line takes the entry of the card's asking."""
        rows = self.now.get(r) if truth(self.now.get(r)) else (kept.get(r) if c else None)
        try:
            for x in each(rows, True):
                if jcmp(g(x, "ref"), ref) == 0 and (not c or jcmp(g(x, "card"), c) == 0) and (
                        kind != "asks" or isinstance(g(x, "why"), str) and x["why"].startswith("asks: ")):
                    return tuple(x.get(k) if isinstance(x.get(k), str) else "" for k in ("since", "card", "why"))
        except JqError:
            pass
        return "", "", ""

    def autowait(self, r, c):
        """With auto on in full in this session's project (its state folder's auto/mode.json), the auto log's lines of
        the questions `auto decide` left for the owner, and, with an ssh build host, those of the host's log, where the
        engine there runs auto decide; None while auto is not on in full."""
        if not self.autoread:
            self.autoread = True
            t = common._out(["bash", common.ENGINE, "state-dir"])
            log = automode(f"{t}/auto/mode.json") if t is not None else None
            self.auto = common_wake.autowait(common._read(log)) if log is not None else None
        if self.auto is None:
            return None
        if c and r not in self.hostwait:
            m = common.recmain(r) if common.host_ssh() else None
            self.hostwait[r] = common_wake.hostautowait(m) if m else ""
        return self.auto + ("\n" + self.hostwait[r] if self.hostwait.get(r) else "")

    def left_for_owner(self, r, c, hw):
        """Whether `auto decide` listed the question the card asks now under "## Waiting for the owner" ("- ask-<card
        id>: Card <card id> (#<issue>) asks: <question> (<why>)", as commands/auto.sh hold writes it), compared on the
        length both have: a line left from an older asking of the card clears nothing."""
        w = self.autowait(r, c)
        if not w or not c or not hw.startswith("asks: "):
            return False
        q, p = _norm(hw[len("asks: "):]), f"- ask-{c}: Card {c} (#"
        for x in w.split("\n"):
            m = re.match(r"[^)]*\) asks: ", x[len(p):]) if x.startswith(p) else None
            if m:
                y = _norm(re.sub(r" \([^()]*\)$", "", x[len(p) + m.end():], count=1).removesuffix("…"))
                k = min(len(y), len(q))
                if k > 0 and y[:k] == q[:k]:
                    return True
        return False

    def cleared(self, line, kept):
        """Whether the turn took a step on the card of the line: asked the owner about it, logged an act naming it
        or retried it since it blocked (blocked), or had the owner's answer naming it since it asked (asks)."""
        r = line_repo(line, self.repos)
        m = re.fullmatch(r"not yet reported: (blocked|asks) (.+)", line[len(r) + 2:]) if r is not None else None
        if not m:
            return True
        kind, ref = m.groups()
        cm = re.fullmatch(r"(.+) \(card ([A-Za-z0-9._-]+)\)", ref)
        ref, c = (cm.group(1), cm.group(2)) if cm else (ref, "")
        # Only a line that names the card by its issue gives one: a named card's issue (a follow-up's) is its parent's.
        nm = re.fullmatch(r"#([0-9]+)", ref)
        n = nm.group(1) if nm else ""
        slug = self._slug(r) if n else self.slug.get(r, "")
        al = self.aliases.get(r, ())
        since, hc, hw = self.entry(r, ref, c, kind, kept)
        since, c = since or self.ws.get(line, "") or self.wt, c or hc
        if names(self.turn["asks"], c, r, n, slug, al):
            return True
        if kind == "asks":
            return bool(since) and names(_since(self.own, since), c, r, n, slug, al) or self.left_for_owner(r, c, hw)
        if not since:
            return False
        if r not in self.hostacts:
            m = common.recmain(r)
            self.hostacts[r] = common_wake.hostacts(m) if m else []
        return names(_since(self.acts + self.hostacts[r], since), c, r, n, slug, al) or self.retried(r, c, n, since)

    def retried(self, r, c, n, since):
        """Whether `retry` gave back the card c at or after since, its block time (retried.jsonl on the record's host),
        read even when its health does not (issue 2712: a kept snapshot from before the retry held it). A line that
        names the card by its issue n alone, with no card id from it or health, takes a retry of any card of that issue
        since the block time its first wake gives, or else since the wake's time: the card the wake named was that
        issue's blocked one. A line
        that names neither has none: a name can be shared."""
        if not c and not n:
            return False
        if (r, c, n) not in self.hostretried:
            m = common.recmain(r)
            self.hostretried[r, c, n] = common_wake.hostretried(m, c, "" if c else n) if m else []
        return any(t >= since for t in self.hostretried[r, c, n])


def unreported(turn, w):
    """The refusal of a stop that leaves a card not yet reported, "" when none is left."""
    repos = [r for r, _ in common.mine(quiet=True) or []]
    alias = folder_alias() if repos else {}
    text, waked = wake_data(turn)
    lines = wake_lines(text, repos, alias)
    opened = w and turn["meta"] and w in turn["opening"]
    left = list(dict.fromkeys(line for line, _ in lines)) if opened else []
    now = None
    # A released-but-held part (relheld.py) is cleared by this turn's question that names its card id, or, for a part
    # filed as GitHub issue n, n with its project or repository: a bare #n is another project's issue too. Its release
    # or the owner's new hold takes it off the list itself.
    rel = relheld.refusal([x for x, r, c, n in relheld.lines(repos)
                           if not names(turn["asks"], c, r if n else "", n, record_slug(r) if n else "")])
    if repos:
        now = common.blocked_now(repos)
        try:
            left = status_left(left, {**common.keptblocked(now, repos), **now})
        except JqError:
            pass
    if not left:
        return rel
    lrepos = sorted({r for x in left if (r := line_repo(x, repos)) is not None})
    now = common.blocked_now(lrepos) if now is None else now
    # A record whose health does not read is judged by its kept snapshot when the host read that after the wake (the
    # time common._read_at gives it: recordsReadAt of its recordsNow, or an older print's snapshotAt, never its print
    # time): the card had blocked by then, so a
    # snapshot that no longer holds it shows it moved (a retry in another session). One read before the wake can
    # predate the block, so its lack of the card says nothing, also when a slow status saved it after the wake.
    after = common.keptblocked(now, lrepos, after=waked) if waked is not None else {}
    try:
        known = {*repos, *(r for r, _ in common.records(quiet=True) or [])}
        left = [x for x in left if not common_wake.fresh_gone(x, {**after, **now}, known=known)]
    except JqError:
        pass
    cards, kept = Cards(turn, now, repos, lines, waked, alias=alias), common.keptblocked(now, lrepos)
    keep = [x for x in left if not cards.cleared(x, kept)]
    kb = "; ".join(x for x in keep if _line_kind(x, repos) == "blocked")
    ka = "; ".join(x for x in keep if _line_kind(x, repos) == "asks")
    t = (f"A blocked card is not yet reported: {kb}. Before the turn ends, take a step on each one: retry or shut it, or "
         "take a standing kind and log it with `auto act <kind> \"<what you did>\"`, or ask the owner with "
         "AskUserQuestion. Name the card in the act or the question by its card id, or, for a card named here by its "
         "issue, by its project with its issue written together, as `<project> #<n>`. A plan to do it later is not a "
         "step.") if kb else ""
    a = (f"A card that asks the owner a decision is not yet reported: {ka}. Before the turn ends, ask the owner its "
         "question with AskUserQuestion, or answer its decision so that the card leaves its decision step. Name the card "
         "in the question by its card id. With auto on in full, run `auto decide`: a question it lists under \"## "
         "Waiting for the owner\" in the auto log waits for the owner, and the turn can end.") if ka else ""
    return " ".join(x for x in (t, a, rel) if x)
