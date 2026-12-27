# SPDX-License-Identifier: Apache-2.0
"""Live marks on snapshot rows, the record fold during a state.db build and the incremental writers
for the legacy card, retry and archive summaries."""
import contextlib
import gzip
import os
import sys

from .. import nofollow, rowsview, schema, views
from ..tables import flushed
from . import runskept
from .facts import readtext
from .jqv import alt, enc, g, loads
from .records import archstat
from .release import cksum


def consts(f, yes, lintyes):
    return {"max": f.maxreviews, "nodeps": f.nodeps, "yes": yes, "lintyes": lintyes, "shut": (f.shut, f.ownshut, f.engshut)}


def rows(lines, c):
    """The rows of card lines (text, one a line), as rows.jq makes them."""
    return rowsview.rows(views.records("".join(x + "\n" for x in lines).encode("utf-8")), c)


def rowskey(f, c):
    """The summary's key, as snaprows() works it out (SNAPROWS_K): the cksum of rows.jq's cksum and the constants."""
    with open(os.path.join(f.code, "jq", "rows.jq"), "rb") as fh:
        vs = [cksum(fh.read()), str(c["max"]), c["nodeps"], c["yes"], c["lintyes"], *c["shut"]]
    return cksum("".join(v + "\n" for v in vs).encode("utf-8"))


def crc(b):
    """The CRC field of POSIX cksum."""
    return cksum(b).split()[0]


def summed(text, key, size, cs, data):
    """The bytes of the copy the summary text has read (its offset), when it fits the copy; else -1 (snaprows()). cs
    is the copy's lineage, or None with none: the summary's sum is then the crc of the copy's first <offset> bytes."""
    h = text.split("\n", 1)[0].split(" ")
    if len(h) != 4 or f"{h[0]} {h[1]}" != key or not h[2].isdigit() or int(h[2]) > size:
        return -1
    # Each card's line is `<card> TAB <row> TAB <state>`: a summary with another line is made anew.
    if any(x.count("\t") != 2 for x in text.split("\n")[1:] if x):
        return -1
    o = int(h[2])
    return o if h[3] == (cs if cs is not None else crc(data[:o])) else -1


def byterange(data, link):
    """part(a, b): a summary's reader of a record's bytes a to b, from the bytes data, or with data None from the file
    at link (the copy's, read up to its lineage's bytes)."""
    def part(a, b):
        if data is not None:
            return data[a:b]
        with open(link, "rb") as fh:
            fh.seek(a)
            return fh.read(b - a)
    return part


def keptrows(f, k, c, err, *, retried=False):
    """snaprows() of the copy k: its rows, from the summary kept in <state>/cards.jsonl.rows (`<key> <offset> <sum>`,
    then `<card as JSON> TAB <row> TAB <state>` a card, in card order). Only the copy's bytes past the offset are
    parsed, each card they name made from its kept state; the summary is made anew from the whole copy when it is
    missing, has another key, no longer fits the copy or a value of it does not read. With the copy's lineage
    (k.lineage) the sum is the lineage and the copy is not read to check it; without one (check() dropped a line) it
    is the crc of the copy's bytes."""
    sf = (f.path("RETRIED") if retried else f.state) + ".rows"
    text = readtext(sf, "")
    try:
        return summaryrows(f, k, c, err, text, text, sf, retried)
    except views.Refused:
        return summaryrows(f, k, c, err, "", text, sf, retried)


def summaryrows(f, k, c, err, text, had, sf, retried):
    """keptrows() with the summary text (had: the summary file's text, for what is said of a whole build)."""
    key = rowskey(f, c)
    if not retried and k.lineage is not None:
        cs, size, data = k.lineage[0], k.lineage[1], None
    else:
        data = "".join(x + "\n" for x in (k.retried if retried else k.cards)).encode("utf-8")
        cs, size = None, len(data)
    part = byterange(data, k.link)
    n = summed(text, key, size, cs, data)
    kept = [x for x in text.split("\n")[1:] if x]
    if n != size:
        if not retried and n < 0 and size != 0:
            print("conveyor: the snapshot is being made anew from the whole card records (a retry or a resume rewrote them, or the engine changed); this one takes longer"
                  if had else "conveyor: the snapshot is being made from the whole card records (no summary of them is kept yet); this one takes longer", file=err)
        new = views.records(part(max(n, 0), size))
        states = []
        if n >= 0:
            ids = {enc(o.get("card")) for o in new if o.get("step") != "push"}
            states = [views.parse(x.split("\t")[2], f"line {i} of {sf}") for i, x in enumerate(kept, 2) if x.split("\t")[0] in ids]
            kept = [x for x in kept if x.split("\t")[0] not in ids]
        else:
            kept = []
        kept += [f"{enc(s['k'])}\t{enc(r)}\t{enc(s)}" for r, s in rowsview.rows(new, c, states)]
        kept.sort(key=lambda x: x.split("\t", 1)[0].encode("utf-8", "surrogateescape"))
        tmp = f"{sf}.{os.getpid()}"
        try:
            with open(tmp, "w", encoding="utf-8", errors="surrogateescape") as o:
                o.write(f"{key} {size} {cs if cs is not None else crc(part(0, size))}\n" + "".join(x + "\n" for x in kept))
            os.replace(tmp, sf)
        except OSError:
            with contextlib.suppress(OSError):
                os.unlink(tmp)
    return [views.parse(x.split("\t")[1], f"line {i} of {sf}") for i, x in enumerate(kept, 2)]


def archived(archat, live):
    """The lines of the archive files, each read to the size the copy noted (archrecs()); one with another inode than
    the copy noted was written whole since (a set-aside record put back in it: qarchput(), lib/qsplit.sh), and is read
    whole, less each card's lines from its first line the copy's live records (live: its lines) hold: an archive run
    after the copy moved that card's lines there, and a record of it put back goes among them (timeplace()); read,
    they would give the card a second row. Its lines before that one were archived before the copy, and stay."""
    out, held = [], None
    for p, s, i, _ in archat:
        with open(p, "rb") as fh:
            same = os.fstat(fh.fileno()).st_ino == i
            data = fh.read(s) if same else fh.read()
        ys = gzip.decompress(data).decode("utf-8", "replace").split("\n")
        if not same:
            held = set(live) if held is None else held
            ys = movedout(ys, held)
        out += ys
    return [x for x in out if x != ""]


def joined(raw, live):
    """An archive restart before the trim can publish the same picked run twice."""
    if raw[0] in raw[1:] and loads(raw[0]).get("step") == "picked":
        n = raw.index(raw[0], 1)
        while raw[:n] == raw[n:2 * n]:
            raw = raw[n:]
    return movedout(raw, set(live)) + live


def from_records(paths, live, c):
    """Fold archived cards with their live tails in the same order as summaries.refresh."""
    if not paths:
        return [], rows(live, c), []
    lines = archived(paths, live)
    prior, current = {}, {}
    for source, groups in ((lines, prior), (live, current)):
        for line in source:
            if not line.strip():
                continue
            x, = views.records(line.encode())
            if x.get("step") != "push":
                groups.setdefault(x.get("card"), []).append(line)
    merged = [line for cid, raw in prior.items() for line in joined(raw, current.pop(cid, []))]
    return rows(merged, c), rows([line for group in current.values() for line in group], c), lines


def movedout(ys, held):
    """ys less each card's lines from its first line in held on (archived())."""
    gone, out = set(), []
    for y in ys:
        try:
            o = loads(y)
        except ValueError:
            o = None
        c = o.get("card") if isinstance(o, dict) and isinstance(o.get("card"), str) else None
        if y in held and c is not None:
            gone.add(c)
        if y not in held and (c is None or c not in gone):
            out.append(y)
    return out


def archpush(lines):
    """ARCHPUSH: each push or pushed line as the pushes question gives it: {step, time, sec[, head]}."""
    out = []
    for x in lines:
        try:
            o = loads(x)
        except ValueError:
            continue
        if isinstance(o, dict) and o.get("step") in ("push", "pushed"):
            p = {"step": o.get("step"), "time": o.get("time"), "sec": o.get("sec")}
            if isinstance(o.get("head"), str) and o["head"] != "":
                p["head"] = o["head"]
            out.append(p)
    return out


def judgedline(lines):
    """JUDGEDLINE: each review line, and each picked line of a main-red fix card, as the Declined part reads them; a
    review line also keeps its stop (why the card's reviews ended, when they did), for reviewStops
    (snapcost.reviewstops()); so does each loopend line, the stop of the review line before it, written with no stop
    when a fix round followed it that only a warm session may run, whose session went cold (cardfix(), lib/card.sh)."""
    out = []
    for x in lines:
        if x == "":
            continue
        o = loads(x)
        if not isinstance(o, dict):
            continue
        if o.get("step") == "loopend":
            out.append({"card": o.get("card"), "step": "loopend", "time": o.get("time"), "stop": o.get("stop")})
        elif o.get("step") == "review" or (o.get("step") == "picked" and isinstance(o.get("mainRed"), str)):
            b = {"card": o.get("card"), "step": o.get("step")}
            if o.get("step") == "picked":
                b["mainRed"] = o.get("mainRed")
            else:
                j = o.get("judge")
                b.update(time=o.get("time"), model=o.get("model"), effort=o.get("effort"),
                         judge={k: j.get(k) for k in ("accepted", "declined", "outside", "selfheals")} if isinstance(j, dict) else j)
                if isinstance(o.get("stop"), str):
                    b["stop"] = o["stop"]
            out.append(b)
    return out


def archfold(lines, c):
    """Group the original bytes in fold order so even interleaved cards need just one read each."""
    data = [(x + "\n").encode() for x in lines if x.strip()]
    parsed = views.records(b"".join(data))
    groups = {}
    for record, raw in zip(parsed, data):
        if record.get("step") != "push":
            groups.setdefault(record.get("card"), bytearray()).extend(raw)
    return rowsview.rows(parsed, c), groups


def archversion(f, c):
    from . import linesum

    code = linesum._code(sys.modules[__name__], rowsview, views, schema).hexdigest()
    return [rowskey(f, c), runskept.code(), code]


def archsummary(f, archat, c, live, whole):
    """Reuse each month's fold. Cards spanning months need their original lines in archive order."""
    version = archversion(f, c)
    rows, pushes, judged, selected = {}, [], [], {}
    months, repeated = [], set()
    for entry in archat:
        arch, ps, js, raw = _month(f, entry, c, live, whole, version)
        ids = {r["card"] for r in arch}
        repeated.update(ids.intersection(rows))
        months.append((entry, ids))
        rows.update((r["card"], r) for r in arch)
        pushes.extend(ps)
        judged.extend(js)
        for card, data in raw.items():
            selected.setdefault(card, bytearray()).extend(data)
    repeated -= whole
    if repeated:
        parts = []
        for entry, ids in months:
            if ids & repeated:
                parts.extend(_month(f, entry, c, live, ids & repeated, version)[3].values())
        for row in rowsview.rows(views.records(b"".join(parts)), c):
            rows[row["card"]] = row
    return rowsview.sort_by(list(rows.values()), lambda r: r["card"]), pushes, judged, selected


def _month(f, entry, c, live, whole, version):
    """Read the index and the selected ranges from one open file, even if another build replaces it."""
    from . import linesum  # linesum imports the live row reader.

    archat = [entry]
    path = f.state + ".archive." + os.path.basename(entry[0])
    # A replacement needs movedout() with this copy's live lines. Never share that result.
    key = None
    if archat == [archstat(p) for p, *_ in archat]:
        key = linesum.sha(enc([entry, version]).encode())
        try:
            with open(path, "rb") as src:
                if src.readline().strip() == key.encode():
                    digest = src.readline().strip()
                    meta = src.readline()
                    if linesum.sha(meta).encode() != digest:
                        raise ValueError(f"{path}: archive index checksum mismatch")
                    arch, pushes, judged, index = loads(meta.decode())
                    start = src.tell()
                    selected = {}
                    for card in whole.intersection(index):
                        offset, size, checksum = index[card]
                        src.seek(start + offset)
                        raw = src.read(size)
                        if linesum.sha(raw) != checksum:
                            raise ValueError(f"{path}: archive checksum mismatch for {card}")
                        selected[card] = raw
                    return arch, pushes, judged, selected
        except FileNotFoundError:
            pass

    lines = archived(archat, live)
    arch, groups = archfold(lines, c)
    pushes, judged = archpush(lines), judgedline(lines)
    if key is not None and archat == [archstat(p) for p, *_ in archat]:
        index, offset = {}, 0
        for card, raw in groups.items():
            index[card] = [offset, len(raw), linesum.sha(raw)]
            offset += len(raw)
        meta = (enc([arch, pushes, judged, index]) + "\n").encode()
        header = f"{key}\n{linesum.sha(meta)}\n".encode()
        with nofollow.directory(os.path.dirname(os.path.abspath(path))) as directory:
            nofollow.replace_atomic(directory, os.path.basename(path), b"".join([header, meta, *groups.values()]), sync=flushed)
        for suffix in (".archive", ".archrows", ".archpushes", ".archjudged"):
            with contextlib.suppress(FileNotFoundError):
                os.unlink(f.state + suffix)
    return arch, pushes, judged, {card: groups[card] for card in whole.intersection(groups)}


def archrows(f, archat, c, live, current):
    """Return the joined rows, archived pushes and archived judged lines.

    live holds the copy's record lines. current holds the live rows included in the
    result and is returned unchanged when there is no archive.
    """
    if not archat:
        return current, [], []
    whole = {r["card"] for r in current if r.get("step") == "whole"}
    arch, pushes, judged, selected = archsummary(f, archat, c, live, whole)
    return archjoin(arch, live, current, c, selected), pushes, judged


def archjoin(arch, records, live, c, whole):
    """ARCHJOIN: [the archived cards' rows, the live rows] as one list, the archived ones first; a split part shut as
    done on main after its lines went to the archive is one row."""
    # A whole review may be the first live line of an archived parent. Fold it after the landing so its
    # time, usage and log are the same as if both lines were still live.
    if whole:
        archived_lines = views.records(b"".join(whole.values()))
        archived_lines.extend(x for x in views.records("\n".join(records).encode()) if x.get("card") in whole)
        changed = {r["card"]: r for r in rowsview.rows(archived_lines, c)}
        arch = [changed.get(r["card"], r) for r in arch]
    dm = {r["card"]: r for r in live if r.get("step") == "landed" and r.get("sha") == ""}
    ac = {r["card"] for r in arch}
    out = []
    for r in arch:
        v = dm.get(r["card"])
        if v is not None:
            r = {**r, **{k: v.get(k) for k in ("step", "result", "sha", "reason", "tail", "kept")}}
            x = {**(r.get("x") or {}), **{k: g(v, "x", k) for k in ("endAt", "retriedAt", "retriedWhy", "blockedAt", "followups",
                                                                    "asked", "rollout", "releaseNotes", "diff", "paths", "batch")}}
            x["log"] = (x.get("log") or []) + alt(g(v, "x", "log"), [])
            r["x"] = x
        out.append(r)
    return out + [r for r in live if r["card"] not in whole and not (r["card"] in dm and r["card"] in ac)]


LIVEKEYS = ("step", "at", "turns", "last", "usage", "files", "tests", "list", "action", "waits", "before", "cli", "waitFor")


def livepart(v):
    """A running card's live part, from its live record v."""
    lv = {k: g(v, k) for k in LIVEKEYS}
    if g(v, "zero") is True:
        lv["zero"] = True
    if rowsview.truth(g(v, "model")):
        lv["model"] = v["model"]
    if isinstance(g(v, "effort"), str) and v["effort"] != "":
        lv["effort"] = v["effort"]
    if isinstance(g(v, "stalled"), str):
        lv["stalled"] = v["stalled"]
    # The CLI the step's seat runs it on (watch(), lib/session.sh): the running step's model pill (track.py lmodelnow()).
    if isinstance(g(v, "seatCli"), str) and v["seatCli"] != "":
        lv["seatCli"] = v["seatCli"]
    if isinstance(g(v, "stats", "byModel"), dict):
        lv["stats"] = {"byModel": v["stats"]["byModel"]}
    return lv


def withlive(allrows, old, models, live, proof, away, capoff, red, movedout=""):
    """The jq of $d/all: each row with its live record (live), its proof run (proof), the card it gave way to,
    whether it is off the cap and its main-red title; then the retried rows (x.retried) of cards with no live row; each with models, and
    movedOut: true on a split part closed with the reason movedout (MOVEDOUT, lib/paths.sh: `shut <card id> --moved`),
    which metrics.landed() reads as not landed. Bug: the Board listed it in Landed today and counted it as landed."""
    named = {}
    for r in old + allrows:
        if isinstance(r.get("card"), str):
            v = alt(r.get("name"), r.get("title"))
            if isinstance(v, str) and v != "":
                named[r["card"]] = v
    # Release can move just the closing line from the ended list. Keep the full archived history as retried.
    reopened = {r["card"] for r in old if r.get("step") == "closed"}
    out = []
    for r in allrows:
        c = r.get("card")
        v, p = live.get(c), proof.get(c)
        r = dict(r)
        if c in reopened and r.get("step") == "closed":
            r["x"] = {**r["x"], "retried": True}
        r["title"] = alt(red.get(c), r.get("title"))
        a = away.get(c)
        to = a.get("to") if isinstance(a, dict) else None
        r["gaveWay"] = alt(named.get(alt(a.get("toCard"), "")), None) if to == 0 else alt(to, None)
        r["gaveWayFixing"] = isinstance(a, dict) and a.get("fixing") is True
        r["offCap"] = capoff.get(c) is True
        log = g(r, "x", "log") or []
        last = log[-1] if log else None
        if v is not None and r.get("result") == "" and ((g(last, "step") == "start" and g(last, "of") == g(v, "step"))
                                                        or isinstance(g(v, "cli"), str)):
            r["live"] = livepart(v)
        if isinstance(p, dict) and r.get("result") == "" and g(last, "step") != "start":
            r["proof"] = {k: p.get(k) for k in ("at", "files", "tests", "list", "action")}
        out.append(r)
    # A card with live rows is not listed again by its retried lines: a landed card whose filing step `retry` ran again
    # (refiling(), commands/retry.sh) moves its blocked line alone. Bug: the snapshot listed that card twice.
    livec = {r["card"] for r in allrows if isinstance(r.get("card"), str)}
    for r in old:
        if r.get("card") in livec:
            continue
        x = dict(r.get("x") or {})
        x["retried"] = True
        out.append({**r, "x": x})
    return [{**r, "models": models, **({"movedOut": True} if movedout and r.get("step") == "closed" and r.get("reason") == movedout else {})}
            for r in out]
