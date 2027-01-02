# SPDX-License-Identifier: Apache-2.0
"""The engine's views of the card records: what a reader needs of the card lines on stdin, as one JSON array (health:
a JSON line of each card line), written as the bash form of each view (lib/records.sh, lib/views.sh) writes it, byte
for byte (jq -c, numbers as jq 1.7 and later keep them, and as jq 1.8 writes the ones it computes).

Usage: python3 -S -m pylib.views <view> [<arg>...]    (the card lines on stdin; the engine runs it as pyview(),
       lib/records.sh, and the daemon serves it as its module views: pylib/daemon.py)
  steps                 the steps spent() prices (SPENTSTEPS, lib/records.sh): each ask, seats, build, review, fix, rebase or whole
                        line whole, each warm line with usage (a ping without it reached no model and costs nothing),
                        and each split or hollow judge with sec and each grown, fit, relnotes or past call (schema.PAST_CALLS) with usage or unread
                        (unread means the call has no price); of a blocked line, its spent object, with the line's time first ({time} + spent);
                        and after each of those that holds a judge with sec, the judge call {step: "judge", model,
                        usage, tokens, time: the line's time, or of a review line the time of the card's judge line
                        right before it, as the snapshot dates the call}. cardsteps() reads it of a card's lines.
  issue <repo>          steps of the lines of the repository <repo> alone (spent()'s issue total).
  day <repo> <now>      issue <repo>, less each step whose time does not fall on the local day (TZ) of <now>, epoch
                        seconds (the clock now when it is no number): dayspent()'s steps of today.
  rows <max> <nodeps> <yes> <lintyes> <shut> <ownshut> <engshut> [<states file>]
                        every card as one row, as jq/rows.jq makes it (rowsview.py; rows(), lib/views.sh, which cards()
                        and the snapshot read); with a states file, [row, state] of each card the lines name.
  health                a line of what health reads of each card line (HEALTHLINE, lib/views.sh), as jq -cR makes it.

Each line is read as a CardRecord (load(), pylib/schema.py), and every view reads it through that record alone (Line):
a line whose known field is not of its type fails the view
(exit 1, the line and the field named on stderr) where the bash form read it as empty; a field or a step only a newer
engine knows (#2015) is kept as it was, and passes. A line that is not one JSON object fails too; an empty line is
none. A wrong call exits 2.
"""
import decimal
import json
import math
import re
import sys
import time

from . import progress, rowsview, schema
from .cardruns import MISS, Memo, epoch, record_objects
from .jsontype import ABSENT

SPEND = ("split", "seats", "build", "review", "fix", "rebase", "whole", "ask")
SPEND_UNREAD = ("grown", "fit", "relnotes", *schema.PAST_CALLS)
SPEND_USAGE = ("warm", *SPEND_UNREAD)
SPEND_JUDGE = "judge"


def daysteps():
    """The step names steps() (dayspent()) counts toward the daily limits."""
    return frozenset((*SPEND, *SPEND_USAGE, *SPEND_UNREAD, SPEND_JUDGE))
# A JSON number, as jq's tonumber reads the clock it is given.
NUMBER = re.compile(r"-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?")
LITERAL = re.compile(r"(-?)([0-9]+)(?:\.([0-9]+))?(?:[eE]([-+]?[0-9]+))?")


def numtext(s):
    """The JSON number literal s as jq 1.7 and later print it unchanged (decNumber's scientific string): its digits
    kept, trailing zeros too; an exponent above 0, or an adjusted one under -6, written as d.dddE+n."""
    m = LITERAL.fullmatch(s)
    if not m:
        return s
    sign, whole, frac, exp = m[1], m[2], m[3] or "", m[4] or "0"
    digits = (whole + frac).lstrip("0") or "0"
    e = int(exp) - len(frac)
    adj = e + len(digits) - 1
    if e > 0 or adj < -6:
        return f"{sign}{digits[0]}{'.' + digits[1:] if len(digits) > 1 else ''}E{'+' if adj >= 0 else '-'}{abs(adj)}"
    if e == 0:
        return sign + digits
    point = len(digits) + e
    return sign + (digits[:point] + "." + digits[point:] if point > 0 else "0." + "0" * -point + digits)


class Num(float):
    """A JSON number with a fraction or an exponent (or -0), kept as jq prints it (numtext())."""
    text: str

    def __new__(cls, s):
        o = super().__new__(cls, s)
        o.text = numtext(s)
        return o

    def __deepcopy__(self, memo):
        """Itself: it cannot change, and a copy made by float's way calls __new__ with no text."""
        return self


def integer(s):
    return Num(s) if s == "-0" else int(s)


def nonumber(c):
    raise ValueError(f"not a JSON number: {c}")


TEXTS = Memo()


def text(s):
    """The string s as jq -c writes it: DEL escaped, a lone surrogate as U+FFFD. A printable ASCII string with no
    quote and no backslash is itself in quotes; any other is worked out once a build (TEXTS)."""
    if type(s) is not str:
        return jsontext(s)
    if s.isascii() and s.isprintable() and '"' not in s and "\\" not in s:
        return '"' + s + '"'
    t = TEXTS.get(s)
    return TEXTS.put(s, jsontext(s)) if t is None else t


def jsontext(s):
    return json.dumps(re.sub("[\ud800-\udfff]", "�", s), ensure_ascii=False).replace("\x7f", "\\u007f")


class PrintedRow(dict):
    """A snapshot row with its ready-to-print JSON and the fields its readers use."""

    def __init__(self, raw, fields):
        super().__init__(fields)
        self.raw = raw


def enc(v):
    """The value v as jq -c writes it."""
    if isinstance(v, dict):
        if isinstance(v, PrintedRow):
            return v.raw
        return "{" + ",".join(f"{text(k)}:{enc(x)}" for k, x in v.items()) + "}"
    if isinstance(v, list):
        return "[" + ",".join(enc(x) for x in v) + "]"
    if isinstance(v, Num):
        return v.text
    if isinstance(v, str):
        return text(v)
    if isinstance(v, float):
        return jqfloat(v)
    if v is None or v is True or v is False:
        return "null" if v is None else "true" if v else "false"
    return str(v) if type(v) is int else json.dumps(v)


def jqfloat(f):
    """A number jq computed (a double) as jq writes it: its shortest digits, as an integer or a decimal, or as d.ddde+nn
    when its point is 4 or more places left of them or over 15 places right; out of range as the largest double."""
    if math.isnan(f):
        return "null"
    f = max(min(f, 1.7976931348623157e308), -1.7976931348623157e308)
    if f == 0:
        return "-0" if str(f).startswith("-") else "0"
    sign, ds, exp = decimal.Decimal(repr(f)).as_tuple()
    digits = "".join(map(str, ds)).rstrip("0")
    point = len(ds) + int(exp)
    s = "-" if sign else ""
    if point < -3 or point > len(digits) + 15:
        e = point - 1
        return f"{s}{digits[0]}{'.' + digits[1:] if len(digits) > 1 else ''}e{'+' if e >= 0 else '-'}{abs(e):02d}"
    if point <= 0:
        return f"{s}0.{'0' * -point}{digits}"
    if point >= len(digits):
        return s + digits + "0" * (point - len(digits))
    return f"{s}{digits[:point]}.{digits[point:]}"


class Refused(ValueError):
    """A card line a view cannot read: its line number and why (the field it names)."""


def got(v):
    """A field's value, null when the line leaves it out."""
    return None if v is ABSENT else v


# Each known key of a card line and the CardRecord attribute that holds it (key(): from, class, pass).
NAMES = {k: name for k, _, _, name in schema.spec(schema.CardRecord)}


def read(rec, k):
    """The key k of the card line rec (a CardRecord): a known field of its type, an unknown one (#2015) from extra;
    null when the line leaves it out, as jq reads it."""
    return got(getattr(rec, NAMES[k])) if k in NAMES else rec.extra.get(k)


class Line(dict):
    """A card line as its CardRecord rec reads it: the line's keys in the order it wrote them, each value read() of rec.
    The line's own object is not kept, so no view reads a value its record has not checked."""
    rec: schema.CardRecord

    def __init__(self, rec, keys):
        super().__init__((k, read(rec, k)) for k in keys)
        self.rec = rec


def loads(s):
    """Read jq numbers literally, decoding each copied record once across validation, folds and snapshot parts."""
    cache = record_objects.get()
    copied = cache is not None and isinstance(s, str) and s in cache
    if copied and cache[s] is not MISS:
        return cache[s]
    value = json.loads(s, parse_float=Num, parse_int=integer, parse_constant=nonumber)
    if copied:
        cache[s] = value
    return value


def records(data, first=1, required=()):
    """Each card line of data (bytes) as a Line of its CardRecord: the record for what a view decides, the Line for
    what a view writes of the line whole or folds as jq does (rows)."""
    out = []
    for n, s in enumerate(data.decode("utf-8", "replace").split("\n"), first):
        if not s.strip():
            continue
        try:
            o = loads(s)
            rec = schema.load(o)
            for k in required:
                if k not in o:
                    raise schema.SchemaError(k, f"missing {k}")
            out.append(Line(rec, list(o)))
            progress()
        except schema.SchemaError as e:
            raise Refused(f"line {n} of the card lines: {e}") from e
        except ValueError as e:
            raise Refused(f"line {n} of the card lines: not JSON: {e}") from e
    return out


def _judgestep(obj, t, paired=None):
    step = {"step": SPEND_JUDGE, "model": obj.get("model"), "usage": obj.get("usage"), "tokens": obj.get("tokens"), "time": t}
    if isinstance(obj.get("unread"), str):
        step["unread"] = obj["unread"]
    if isinstance(obj.get("alsoUsed"), list) and obj["alsoUsed"]:
        step["alsoUsed"] = obj["alsoUsed"]
    approvals = (obj.get("stats") or {}).get("approvals")
    paired_checks = ((paired or {}).get("stats") or {}).get("approvals")
    if paired_checks and (paired_checks.get("parts") or not approvals):
        approvals = paired_checks
    if approvals:
        step["stats"] = {"approvals": approvals}
    return step


def _spendstep(line, t):
    rec = line.rec
    if rec.step == SPEND_JUDGE and got(rec.of) == "hollow" and "sec" in line:
        return line, None
    if rec.step in SPEND and (rec.step != "split" or "sec" in line):
        return line, got(rec.judge)
    if (rec.step in SPEND_USAGE and isinstance(got(rec.usage), dict)) or (rec.step in SPEND_UNREAD and isinstance(got(rec.unread), str)):
        return line, None
    if rec.step == "blocked" and isinstance(rec.spent, dict):
        x = {"time": t, **rec.spent}
        return x, x.get("judge")
    return None, None


def steps(lines):
    """The view steps (the module's docstring)."""
    out, jt = [], {}
    for line in lines:
        rec = line.rec
        t = got(rec.time)
        # A review's judge line (reviewlines(), lib/card.sh) is the card's line right before its review line: the judge
        # call is dated by it, as the snapshot dates it (jq/rows.jq), not by the review line, which can fall on the next day.
        # An unpaired judge line (attempt 1 of a DONE-WHEN review retry, or a pass stopped between writes) is emitted
        # on its own when it has sec so its cost is not dropped.
        p = jt.pop(rec.card, None)
        x, judge = _spendstep(line, t)
        pair = rec.step == "review" and isinstance(judge, dict) and "sec" in judge
        if pair and p is not None:
            t = p[1]
        if p is not None and not pair and "sec" in p[0]:
            out.append(_judgestep(p[0], p[1]))
        if rec.step == "judge" and got(rec.of) == "review":
            jt[rec.card] = (line, t)
        if x is None:
            continue
        out.append(x)
        if isinstance(judge, dict) and "sec" in judge:
            out.append(_judgestep(judge, t, p[0] if pair and p else None))
    for p in jt.values():
        if "sec" in p[0]:
            out.append(_judgestep(p[0], p[1]))
    return out


def issue(lines, repo):
    return steps([line for line in lines if got(line.rec.repo) == repo])


def day(lines, repo, now):
    clock = float(now) if NUMBER.fullmatch(now) else time.time()
    today = time.strftime("%Y-%m-%d", time.localtime(clock))
    out = []
    for x in issue(lines, repo):
        t = epoch(x.get("time"))
        if t is not None and time.strftime("%Y-%m-%d", time.localtime(t)) == today:
            out.append(x)
    return out


def parse(s, what):
    """The JSON text s as jq reads it (numbers kept as written); what names it in a refusal."""
    try:
        return json.loads(s, parse_float=Num, parse_int=integer, parse_constant=nonumber)
    except ValueError as e:
        raise Refused(f"{what}: not JSON: {e}") from e


def states(path):
    """Each JSON value of the file path, one a line (jq's --slurpfile of the states snaprows() keeps)."""
    try:
        with open(path, "rb") as f:
            lines = f.read().decode("utf-8", "replace").split("\n")
    except OSError as e:
        raise Refused(f"the states file: {e}") from e
    return [parse(t, f"line {n} of the states file {path}") for n, t in enumerate(lines, 1) if t.strip()]


def rows(lines, maxr, nodeps, yes, lintyes, shut, ownshut, engshut, kept=None):
    """The view rows (the module's docstring)."""
    consts = {"max": parse(maxr, "the reviews a card has"), "nodeps": nodeps, "yes": yes, "lintyes": lintyes, "shut": (shut, ownshut, engshut)}
    return rowsview.rows(lines, consts, None if kept is None else states(kept))


HEALTHBY = {"worktree": ("pid", "started"), "blocked": ("reason", "retriedAt", "retriedBy", "filing"), "landed": ("sha", "filing"),
            "push": ("sha", "reason", "kind", "timedOut", "check", "failedChecks", "log", "excerpt", "started"), "pushed": ("pr", "flaky", "head", "testsSkipped"), "picked": ("mainRed", "testFile", "noIssue", "entry", "branch", "title"),
            "test": ("refused", "reused", "ended", "selected"),
            "github": ("runId", "url", "commit", "branch", "reason", "skippedBy", "workflow", "job", "jobStep", "fixRound", "fixRounds")}


def healthmore(rec):
    """What health reads of the card line rec (a CardRecord) past the fields of every line (HEALTHLINE): None for no
    line of it."""
    step, g = got(rec.step), rowsview.g
    if step == "ask":
        return None  # Standalone model calls have no card health.
    if step == "seats" and rowsview.issuepick(rec.card, rec.issue):
        return None
    if isinstance(step, str) and step in HEALTHBY:
        more = {k: read(rec, k) for k in HEALTHBY[step]}
        return {**more, "times": {} if isinstance(got(rec.times), dict) else None} if step == "test" else more
    if step == "review":
        acc = g(got(rec.judge), "accepted")
        return {"accepted": len(acc) if isinstance(acc, list) else None}
    if step == "start" and rowsview.truth(got(rec.replaces)):
        return {"replaces": rec.replaces}
    if step == "start" and got(rec.plan) is not None:
        return {"plan": True}
    if step == "decision":
        d = got(rec.decision)
        return {"decision": {"question": d.get("question")} if isinstance(d, dict) else None}
    if step == "lint":
        cs = rowsview.each(g(got(rec.lint), "commands"), optional=True)
        return {"skipped": any(isinstance(r, str) and r.startswith("skipped") for r in (g(c, "result") for c in cs))}
    if step != "split":
        return {}
    sp = got(rec.split)
    if not isinstance(sp, dict):
        return None
    slices = [{"dependsOn": g(e, "dependsOn")} for e in rowsview.each(sp.get("slices"), optional=True)]
    return {"split": {"resumed": sp.get("resumed"), "filed": sp.get("filed"), "cards": sp.get("cards") is not None, "slices": slices}}


def health(lines):
    """The view health (the module's docstring)."""
    out = []
    for line in lines:
        more = healthmore(line.rec)
        if more is not None:
            out.append({**{k: read(line.rec, k) for k in ("card", "issue", "step", "of", "time", "result", "followups")}, **more})
    return out


# Each view: its least and most args, how it is read, and whether it writes a line of each item (else one array).
VIEWS = {"steps": (0, 0, steps, False), "issue": (1, 1, issue, False), "day": (2, 2, day, False),
         "rows": (7, 8, rows, False), "health": (0, 0, health, True)}


def run(args, data):
    """The view args names, of the card lines data (bytes), written to stdout: its exit code (the module's docstring)."""
    view = VIEWS.get(args[0]) if args else None
    if view is None or not view[0] <= len(args) - 1 <= view[1]:
        print(f"views.py: usage: views.py {' | '.join(VIEWS)} [<arg>...], not: {' '.join(args)}", file=sys.stderr)
        return 2
    try:
        out = view[2](records(data), *args[1:])
    except (Refused, rowsview.JqError) as e:
        print(f"views.py: {args[0]}: {e}", file=sys.stderr)
        return 1
    sys.stdout.write("".join(enc(x) + "\n" for x in out) if view[3] else enc(out) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:], sys.stdin.buffer.read()))
