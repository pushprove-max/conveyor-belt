# SPDX-License-Identifier: Apache-2.0
"""The plugin-problem lines of the Foreman's reply (stop.py reply): a line in the form PLUG, "Plugin problem (for the
conveyor-belt repo): <the command or step>, <what it did>, <what was expected>", reports a suspected defect in Conveyor
itself. Each such line is noted once in $FD/plugin-bugs.md (time, card, what was seen, evidence path) before any check,
so the finding outlives a refused or short reply; hooks/units-fetch.sh and the Board read that file.
A line may carry a part "cause not checked: <text>" before its card and evidence: a guess at the cause. No line is
refused for [likely]: a clause that holds it outside that part is noted moved into the part (plug_cause), with the
clauses before it that it goes on (one with no subject, "is stale", or a hedge word, "maybe", takes the clause before
it), so the marker is never lost and the report shows the text as a cause that was not checked."""
import os
import re
import time

from . import common

PLUG = r"^[\s*_>-]*plugin problem \(for the conveyor-belt repo\):[\s*_]*"
TAILRE = re.compile(r"card\s+(?:c[0-9]{8}T[0-9]{6}-\S+|-)|evidence\s+(?:\S*/\S*|-)|filed as #.*", re.IGNORECASE)
HEDGE = re.compile(r"(?:is|are|was|were|has|have|had|seems?|may|might|can|could|will|would|does|do|did)(?:\s|$)"
                   r"|(?:maybe|perhaps|probably|possibly|likely|apparently)$")
NOISSUE = re.compile(r"[,;]?\s*filed as #[0-9]+(?:[^0-9].*)?$", re.IGNORECASE)
FILED = re.compile(r"[,;]?\s*filed as #([1-9][0-9]*)(?:[^0-9]|$)", re.IGNORECASE)
CARDFIELD = re.compile(r"\s*card\s+(-|c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*[A-Za-z0-9])\s*", re.IGNORECASE)
CARDID = re.compile(r"(?:^|[^/])\b(c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]*[A-Za-z0-9])")
EVIDENCE = re.compile(r"""(?:~|\.{1,2})?/[^\s,;()'"`]+|[A-Za-z0-9._-]+/[^\s,;()'"`]+""")
NOTE_HEAD = "# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n"
FILEDNOTE = re.compile(r"[ ,;]filed as #[1-9][0-9]*\s*\.? · evidence: ")  # a note that names its issue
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
        while self.head and not self.intail and HEDGE.match(first.lower()):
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
    "-"), so a cause that says ", card lookups use old data" stays in the cause, and an empty field ends it."""
    if "[likely]" not in text.lower() and "cause not checked:" not in text.lower():
        return text, text
    st = _Cause()
    for c in text.replace("; ", ", ").split(", "):
        st.read(c)
    base = plug_join(*st.head, *st.tail)
    if not st.moved:
        return text, base
    head, cause = ([], plug_join(*st.head, st.cause)) if st.tailtag else (st.head, st.cause)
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


def renote(notes, what, seen):
    """In the plugin's own repository a filed line takes the place of the first note that names no issue and says the
    same thing: its own text (the line the start-up list gives for it), or that text with its own card and evidence
    fields after it. Never a note that only shares a card or path: that may be a different problem. The notes' new
    text, or None when no note is that one."""
    lines = notes.split("\n")
    if lines[-1] == "":
        lines.pop()
    for k, x in enumerate(lines):
        i = x.find(" · card ")
        if not x.startswith("- ") or i < 0 or FILEDNOTE.search(x.translate(ASCIILOWER)):
            continue
        r = x[i + len(" · card "):]
        j = r.find(" · ")
        t = r[j + len(" · "):]
        e = t.rfind(" · evidence: ")
        if j < 0 or e < 0:
            continue
        card, ev, t = r[:j], t[e + len(" · evidence: "):], t[:e]
        if t == what or f"{t}, card {card}, evidence {ev}" == what:
            lines[k] = f"{x[:i]} · card {card} · {seen} · evidence: {ev}"
            return "\n".join(lines) + "\n"
    return None


class Notes:
    """$FD/plugin-bugs.md and its lock. The notes file is read and rewritten by the Board's Dismiss and appended to by
    serve's price notes, all under noprice.lock beside it (noprice(), lib/control.sh): the hook holds that lock from
    its first plugin-problem line, so a note it writes is not lost under the Board's older copy. A lock that cannot be
    taken in 30 s is dropped and the hook goes on without it: it never blocks. A reply with no plugin-problem line
    takes no lock."""

    def __init__(self):
        self.path, self.fd, self.tried, self.home = common.FD + "/plugin-bugs.md", None, False, None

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

    def put(self, what, seen, base):
        """Notes the line once: a reply that says it again (after a refusal) adds no second note."""
        old = common._read(self.path, whole=True)
        if f" · {seen} · evidence: " in old:
            return
        if what != seen and old and self.plugin_home():
            new = renote(old, what, seen)
            if new is not None:
                try:
                    with open(self.path + ".new", "w", encoding="utf-8", errors="surrogateescape") as f:
                        f.write(new)
                    os.replace(self.path + ".new", self.path)
                except OSError:
                    pass
                return
        m = EVIDENCE.search(base)
        ev = (m.group(0) if m else "").removesuffix(".")
        try:
            os.makedirs(common.FD, exist_ok=True)
            with open(self.path, "a", encoding="utf-8", errors="surrogateescape") as f:
                f.write(("" if old else NOTE_HEAD) + f"- {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} · card "
                        f"{card_of(base) or '-'} · {seen} · evidence: {ev or '-'}\n")
        except OSError:
            pass


def note_lines(reply, notes):
    """Notes each plugin-problem line of the reply; the lines that name no issue they were filed as. A line that holds
    "filed as #<n>", with any words after the number, names the issue it was filed as; an issue number is 1 or more:
    "filed as #0" names no issue, so that line is noted without it, as unfiled."""
    unfiled = []
    for line in reply.split("\n"):
        m = re.match(PLUG, line, re.IGNORECASE)
        seen = line[m.end():].rstrip() if m and re.search(PLUG + r"\S", line, re.IGNORECASE) else ""
        if not seen:
            continue
        notes.lock()
        # The "filed as #<n>" end is set aside, so a cause part never swallows it. A number that names no issue is left
        # out of the note, so the line with a valid number later takes its place.
        s = NOISSUE.search(seen)
        sfx = s.group(0) if s else ""
        body, base = plug_cause(seen[:len(seen) - len(sfx)])
        f = FILED.search(sfx)
        if f:
            # A filed end keeps only its part up to the number in the note: words after it ("(first in the queue).")
            # would hide the issue from the notes' readers (context_notes, the Board's NOTE_FILED).
            n = "#" + f.group(1)
            seen, what = body + sfx[:sfx.find(n) + len(n)], body
        elif not body:
            # A line whose only text is an end that names no issue ("filed as #0 (x)") has no problem to note, but it
            # is still not filed: it is refused as unfiled, not skipped.
            unfiled.append(sfx or line)
            continue
        else:
            seen = what = body
            unfiled.append(what)
        notes.put(what, seen, base)
    return unfiled
