# SPDX-License-Identifier: Apache-2.0
"""The plugin-problem lines of the Foreman's reply (stop.py reply): a line in the form PLUG, "Plugin problem (for the
conveyor-belt repo): <the command or step>, <what it did>, <what was expected>", reports a suspected defect in Conveyor
itself. Each such line that is not filed yet is noted once in $FD/plugin-bugs.md (time, card, what was seen, evidence
path) before any check, so the finding outlives a refused or short reply; a filed line removes its note (Notes.drop),
so hooks/units-fetch.sh and the Board count only the problems still to file.
A line may carry a part "cause not checked: <text>" before its card and evidence: a guess at the cause. No line is
refused for [likely]: a clause that holds it outside that part is noted moved into the part (plug_cause), with the
clauses before it that it goes on (one with no subject, "is stale", or a hedge word, "maybe", takes the clause before
it), so the marker is never lost and the report shows the text as a cause that was not checked."""
import json
import os
import re
import shutil
import time

from ..snapshot.facts import writeatomic
from . import common

PLUG = r"^[\s*_>-]*plugin problem \(for the conveyor-belt repo\):[\s*_]*"
TAILRE = re.compile(r"card\s+(?:c[0-9]{8}T[0-9]{6}-\S+|-)|evidence\s+(?:\S*/\S*|-)|filed as #.*", re.IGNORECASE)
HEDGE = re.compile(r"(?:is|are|was|were|has|have|had|seems?|may|might|can|could|will|would|does|do|did)(?:\s|$)"
                   r"|(?:maybe|perhaps|probably|possibly|likely|apparently|presumably|supposedly|seemingly|evidently)$")
NOISSUE = re.compile(r"[,;]?\s*filed as #[0-9]+(?:[^0-9].*)?$", re.IGNORECASE)
FILED = re.compile(r"[,;]?\s*filed as #([1-9][0-9]*)(?:[^0-9]|$)", re.IGNORECASE)
CARDFIELD = re.compile(r"\s*card\s+(-|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*[A-Za-z0-9])\s*", re.IGNORECASE)
CARDID = re.compile(r"(?:^|[^/])\b(c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*[A-Za-z0-9])")
EVIDENCE = re.compile(r"""(?:~|\.{1,2})?/[^\s,;()'"`]+|[A-Za-z0-9._-]+/[^\s,;()'"`]+""")
EVIDFIELD = re.compile(r"(?:^|[,;])\s*evidence\s+([^\s,;]+)\s*(?:[,;]|$)", re.IGNORECASE)  # the line's evidence field
NOTE_HEAD = "# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n"
ASCIILOWER = str.maketrans("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz")  # awk's tolower in the C locale


def plug_join(*parts):
    """The non-empty parts, each trimmed, joined with ", "."""
    return ", ".join(x for x in (p.strip(" \t\n\r\f\v") for p in parts) if x)


def plug_untag(s):
    """The text without any [likely] tag, trimmed."""
    while "[likely]" in s.lower():
        p = s.lower().split("[likely]", 1)[0]
        s = s[:len(p)] + s[len(p) + 8:]
    return plug_join(s)


class _Cause:
    """plug_cause's state as it reads the clauses of a line in turn."""

    def __init__(self):
        self.head, self.tail, self.cause = [], [], ""
        self.moved = self.incause = self.intail = self.tailtag = False
        self.fixed = 0  # the clauses at the head's start that stay there: a tagged first clause, already in the cause

    def tagged(self, c, p, before):
        """A clause that holds [likely]: the clause to keep in place, or None when it went into the cause."""
        self.moved, after = True, plug_untag(c[len(p) + 8:])
        if TAILRE.fullmatch(before):  # a card, evidence or filed clause keeps its text before the tag
            # A tag that ends a field has no claim of its own to mark: it marks the line's text before the fields.
            if after:
                self.cause = plug_join(self.cause, after)
            else:
                self.tailtag = True
            return before
        # A tagged clause with no subject of its own ("is stale") or a hedge word ("maybe") goes on the clause before
        # it, so that clause is part of the same guess and goes into the cause too ("the cache, maybe, is stale"). A
        # one-word guess that is no hedge ("timeout") has its own subject: the clause before it stays outside.
        c = first = plug_untag(c)
        while len(self.head) > self.fixed and not self.intail and HEDGE.match(first.lower()):
            first = self.head.pop()
            c = plug_join(first, c)
        self.cause = plug_join(self.cause, c)
        return None

    def read(self, c):
        p = c.lower().split("[likely]", 1)[0]
        before = plug_join(c[:len(p)])
        if c.lower().startswith("cause not checked:"):
            self.incause, self.cause = True, plug_join(self.cause, c.split(":", 1)[1])
            return
        if self.incause and not TAILRE.fullmatch(before):
            self.cause = plug_join(self.cause, plug_untag(c))
            return
        self.incause = False
        if "[likely]" in c.lower():
            c = self.tagged(c, p, before)
            if c is None:
                return
        self.intail = self.intail or bool(TAILRE.fullmatch(c))
        (self.tail if self.intail else self.head).append(c)


def plug_cause(text):
    """(BODY, BASE): the text with each clause that holds [likely] moved into its "cause not checked: <text>" part (put
    before the card, evidence and filed clauses), and the text without that part (where the card and the evidence path
    are read). A text with neither [likely] nor that part is both, as it is. Clauses end at ", " or "; ". A card,
    evidence or filed clause is only one that has the field's own shape (a card id or "-", one path with a "/" or
    "-"), so a cause that says ", card lookups use old data" stays in the cause, and an empty field ends it.
    When the first clause (the command or step) holds [likely], it stays first, untagged, so the body starts with the
    line's command and a filed line finds it (unnote), and the cause part starts with it too; the clauses after it are
    read as on any line, so an observation stays outside the cause and its evidence path is read from the base."""
    if "[likely]" not in text.lower() and "cause not checked:" not in text.lower():
        return text, text
    clauses = split_clauses(text)
    first = clauses[0].lower()
    tagfirst = "[likely]" in first and not first.startswith("cause not checked:") \
        and not TAILRE.fullmatch(plug_join(clauses[0][:len(first.split("[likely]", 1)[0])]))
    st, cmd = _Cause(), ""
    if tagfirst:
        cmd, st.moved, st.fixed = plug_untag(clauses.pop(0)), True, 1
        st.head.append(cmd)
    for c in clauses:
        st.read(c)
    base = plug_join(*st.head, *st.tail)
    if not st.moved:
        return text, base
    # A tag after the fields puts the whole text before them in the cause, the command already at its start.
    head, cause = ([], plug_join(*st.head, st.cause)) if st.tailtag else (st.head, plug_join(cmd, st.cause))
    return plug_join(*head, f"cause not checked: {cause or 'not stated'}", *st.tail), base


def card_of(base):
    """The card of the "card <card>" field, a part of its own between commas (the last such part: the fields end the
    line), "" when that field is "card -"; with no such field, the first card id that is no file's name (after a / or
    ending in an extension): the text before the fields may name another card ("compare card <card>") or a card's
    evidence file, ~/cards/<card>.err."""
    fields = [m.group(1).removeprefix("-") for m in map(CARDFIELD.fullmatch, base.split(",")) if m]
    if fields:
        return fields[-1]
    for m in CARDID.finditer(base):
        if not re.search(r"\.[A-Za-z]+$", m.group(1)):
            return m.group(1)
    return ""


def command_of(text):
    """The command or step a note or line names: its text before the first comma, trimmed, without the "cause not
    checked:" label plug_cause puts there when the claim was tagged [likely]. Case counts ("git -C" and "git -c" are
    two Git options), but for the first letter (C locale), which a sentence may start in upper case."""
    s = re.sub(r"^cause not checked:\s*", "", text.split(",", 1)[0].strip(" \t\n\r\f\v"), flags=re.IGNORECASE)
    return s[:1].translate(ASCIILOWER) + s[1:]


def same_problem(text, what):
    """True when the note TEXT is the problem of the filed line WHAT: it names the filed command, and says nothing the
    filed line does not say in the same words.

    The command is the note's first clause, or, in a note the hook before #2693 saved with a [likely] first clause, the
    start of its "cause not checked:" part: that clause moved behind the clauses after it ("it should pass, cause not
    checked: setup fails" for "setup fails [likely], it should pass"). Each of the note's clauses before its cause part
    (but its first when that is the command) must be one of the filed line's clauses outside its own cause part. No
    clause is taken as the expected result in other words: neither its place (a tagged expected result moves into the
    cause part, plug_cause, so the last clause before it may be what the command did) nor its words say so. So a note
    that saw another status ("setup fails, prints an error, exits with status 2, cause not checked: make all runs
    twice, it should pass") stays for a filed line that says "exits with status 1", however many times that line is
    read. The command of both is the text before the first comma (clauses_of). A note of another problem whose
    unchecked cause only names that command ("git push fails, cause not checked: setup fails") stays, and so does one whose first clause the
    filed line names only in its unchecked cause. A note or a filed line with no cause part behind its first clause,
    whose first clause is the command, is the same problem whatever its other words: a note starts with its line's
    command (plug_cause)."""
    note, line = clauses_of(text), clauses_of(what)
    k, m, w = cause_at(note), cause_at(line), command_of(line[0])
    if command_of(note[0]) == w:
        start = 1
        if not (0 < k < len(note) and 0 < m < len(line)):
            return True
    elif 0 < k < len(note) and command_of(note[k]) == w:
        start = 0
    else:
        return False
    own = {command_of(c) for c in line[1:m]}
    return all(command_of(c) in own for c in note[start:k])


def clauses_of(text):
    """The clauses of a note or a filed line: its command (the text before the first comma, as command_of reads it),
    then the rest split as plug_cause splits it (split_clauses)."""
    head, _, rest = text.partition(",")
    rest = rest.strip()
    return [head] + (split_clauses(rest) if rest else [])


def split_clauses(text):
    """The clauses of TEXT: it split at ", " and "; "."""
    return text.replace("; ", ", ").split(", ")


def cause_at(cs):
    """The index of the "cause not checked:" clause in the clauses CS, len(CS) with none."""
    return next((i for i, c in enumerate(cs) if c.lower().startswith("cause not checked:")), len(cs))


def note_on_card(line, card):
    """The problem text of a saved note on this card, or None."""
    if line.startswith("- "):
        rest = line.partition(" · card ")[2]
        saved, _, text = rest.partition(" · ")
        what, evidence, _ = text.rpartition(" · evidence: ")
        if evidence and saved == card:
            return what
    return None


def unnote(notes, card, what):
    """The notes' text without each note that has the card (- for none) and the command or step (command_of) of a
    filed line, WHAT (its text without [likely] and the "filed as" end): that line says the problem is filed. A note
    that already names its issue ("filed as #<n>", saved by the hook before filed lines were left out) goes too, so
    /units does not count it. A note for another card, or another command on the same card, may be a different problem
    and stays; so does one that saw something the filed line does not say, and the header (same_problem). None when no
    note is removed."""
    lines, kept = notes.split("\n"), []
    for x in lines:
        saved = note_on_card(x, card)
        if saved is None or not same_problem(saved, what):
            kept.append(x)
    return None if len(kept) == len(lines) else "\n".join(kept)


class Notes:
    """$FD/plugin-bugs.md and its lock. The notes file is read and rewritten by the Board's Dismiss and appended to by
    serve's price notes, all under noprice.lock beside it (noprice(), lib/control.sh): the hook holds that lock from
    its first plugin-problem line, so a note it writes is not lost under the Board's older copy. A lock that cannot be
    taken in 30 s is dropped and the hook goes on without it: it never blocks. A reply with no plugin-problem line
    takes no lock."""

    def __init__(self):
        self.path, self.fd, self.tried, self.home = common.FD + "/plugin-bugs.md", None, False, None
        self.tracking = common.FD + "/plugin-bugs-turn.json"

    def clear_turn(self):
        try:
            os.unlink(self.tracking)
        except FileNotFoundError:
            pass

    def track(self, uuid, written, filed):
        """Keep the exact lines until the stop passes. A rewrite can change every word."""
        try:
            with open(self.tracking, encoding="utf-8") as f:
                previous = json.load(f)
        except FileNotFoundError:
            pass
        else:
            if not (isinstance(previous, dict) and isinstance(previous.get("uuid"), str)
                    and isinstance(previous.get("notes"), list)
                    and all(isinstance(line, str) and line.startswith("- ") for line in previous["notes"])):
                raise ValueError(f"Invalid notes in {self.tracking}")
            if previous["uuid"] != uuid:
                self.clear_turn()
            elif filed and (written or filed != 1 or len(previous["notes"]) != 1):
                # Only a lone filing for a lone note can replace it without a match by drop or put.
                self.clear_turn()
            elif written or filed:
                # Keep a repeated line even if both stops have the same timestamp.
                stale = set(previous["notes"]).difference(written)
                old = common._read(self.path, whole=True)
                new = "\n".join(line for line in old.split("\n") if line not in stale)
                if new != old:
                    self._replace(new)
                if not written:
                    self.clear_turn()
        if written and not writeatomic(self.tracking, json.dumps({"uuid": uuid, "notes": written})):
            raise OSError(f"Cannot write {self.tracking}")

    def lock(self):
        if self.tried:
            return
        self.tried = True
        try:
            os.makedirs(common.FD, exist_ok=True)
            fd = os.open(common.FD + "/noprice.lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_CLOEXEC, 0o666)
        except OSError:
            return
        if common._flock_wait(fd, 30):
            self.fd = fd
        else:
            os.close(fd)

    def unlock(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None

    def plugin_home(self):
        """common.plugin_home, read once."""
        self.home = common.plugin_home() if self.home is None else self.home
        return self.home

    def drop(self, line, base):
        """A filed line (its text without the "filed as" end): it is not noted, and it removes the notes unnote finds for
        its command, read before plug_cause moves a tagged first clause. The new file takes the old one's mode before it
        replaces it, so a 0600 file stays 0600 whatever the umask."""
        old = common._read(self.path, whole=True)
        new = unnote(old, card_of(base) or "-", plug_untag(line)) if old else None
        if new is None:
            return
        try:
            self._replace(new)
        except OSError:
            pass

    def _replace(self, new):
        with open(self.path + ".new", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(new)
        shutil.copymode(self.path, self.path + ".new")
        os.replace(self.path + ".new", self.path)

    def put(self, seen, base):
        """Notes the line once: a reply that says it again (after a refusal) adds no second note. Its evidence is the
        path its own evidence field names; with none ("evidence -"), the first path after the line's first clause (its
        command: a path there is the program it ran, not what the Foreman read), else the command's own."""
        old = common._read(self.path, whole=True)
        card = card_of(base) or "-"
        m = EVIDFIELD.search(base)
        m = m and EVIDENCE.fullmatch(m.group(1)) or EVIDENCE.search((re.split(r"[,;] ", base, maxsplit=1) + [""])[1]) \
            or EVIDENCE.search(base)
        ev = (m.group(0) if m else "").removesuffix(".")
        stamp = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())
        note = f"- {stamp} · card {card} · {seen} · evidence: {ev or '-'}"
        lines = old.split("\n")
        for i, line in enumerate(lines):
            saved = note_on_card(line, card)
            if saved and not FILED.search(saved) and (same_problem(saved, seen) or same_problem(seen, saved)):
                lines[i] = note
                self._replace("\n".join(lines))
                return note
        os.makedirs(common.FD, exist_ok=True)
        with open(self.path, "a", encoding="utf-8", errors="surrogateescape") as f:
            if old and not old.endswith("\n"):
                f.write("\n")
            f.write(("" if old else NOTE_HEAD) + note + "\n")
        return note


def note_lines(reply, notes, uuid=None):
    """Notes each plugin-problem line of the reply that names no issue it was filed as, and returns those lines. A line
    that holds "filed as #<n>", with any words after the number, names the issue it was filed as: it is not noted, and
    it removes its unfiled note (Notes.drop). An issue number is 1 or more: "filed as #0" names no issue, so that line
    is noted without it, as unfiled."""
    unfiled, written = [], []
    filed = 0
    for line in reply.split("\n"):
        m = re.match(PLUG, line, re.IGNORECASE)
        seen = line[m.end():].rstrip() if m and re.search(PLUG + r"\S", line, re.IGNORECASE) else ""
        if not seen:
            continue
        notes.lock()
        # The "filed as #<n>" end is set aside, so a cause part never swallows it. A number that names no issue is left
        # out of the note, so the line with a valid number later removes it.
        s = NOISSUE.search(seen)
        sfx = s.group(0) if s else ""
        body, base = plug_cause(seen[:len(seen) - len(sfx)])
        if FILED.search(sfx):
            # A filed line needs no filing, so it is not noted (#2693): /units counts only the notes left.
            notes.drop(seen[:len(seen) - len(sfx)], base)
            filed += 1
            continue
        if not body:
            # A line whose only text is an end that names no issue ("filed as #0 (x)") has no problem to note, but it
            # is still not filed: it is refused as unfiled, not skipped.
            unfiled.append(sfx)
            continue
        unfiled.append(body)
        written.append(notes.put(body, base))
    if uuid is not None:
        notes.track(uuid, written, filed)
    return unfiled
