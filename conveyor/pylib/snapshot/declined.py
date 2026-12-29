# SPDX-License-Identifier: Apache-2.0
"""The snapshot's Declined part and reviewerRates (after its record; reviewerrates()),
from the declined list of the snapshot's copy and the review and picked lines of the card records, the retried ones
and the archive's, as JUDGEDLINE keeps them (rowsio.judgedline()). The comments there say what each field means.

declined() gives {shown, rest}: {"shown": [], "rest": []} when the shell's jq stops on a value it cannot read;
reviewerrates() gives None then."""
import hashlib

from .acts import Bad, interp, values
from .jqv import (
    JqError,
    alt,
    each,
    enc,
    fromdate,
    fromdate_or,
    g,
    group_by,
    gsub,
    jlen,
    jround,
    sort_by,
    sub,
)

NONE = {"shown": [], "rest": []}


def one(t):
    """HEALSONE's one: the text's runs of white space as one space, none at its ends."""
    return sub(sub(gsub(t, "[[:space:]]+", " "), "^ ", ""), " $", "")


def _key(k):
    """from_entries' key: a string as it is, another value as JSON."""
    return k if isinstance(k, str) else enc(k)


def numbered(r):
    """numbered: every finding of the review with its number, by number; None when one has no number."""
    a, d = g(r, "judge", "accepted"), g(r, "judge", "declined")
    xs = [*(a if isinstance(a, list) else []), *(d if isinstance(d, list) else [])]
    out = [{"n": g(x, "n") if isinstance(g(x, "n"), (int, float)) and not isinstance(g(x, "n"), bool) else None,
            "finding": g(x, "finding")} for x in xs]
    return None if any(x["n"] is None for x in out) else sort_by(out, lambda x: x["n"])


def reviews(judged):
    """$rv: by card, each card's reviews (index, review, seen: the declined findings, a line each) when one declined."""
    rs = [x for x in judged if isinstance(x, dict) and x.get("step") == "review"]
    out = {}
    for grp in group_by(rs, lambda x: x.get("card")):
        if any(jlen(alt(g(x, "judge", "declined"), [])) > 0 for x in grp):
            out[_key(grp[0].get("card"))] = [(i, x, seen(x)) for i, x in enumerate(grp)]
    return out


def seen(x):
    """A review's declined findings, a line each (.judge.declined[]?: none when they are no list or object; a judge
    that is no object stops jq all the same)."""
    return [one(y) for d in each(g(x, "judge", "declined"), True) for y in [g(d, "finding")] if isinstance(y, str)]


def partition(out, now):
    shown, rest = [], []
    for x in sort_by(out, lambda x: x.get("time"))[::-1]:
        if x.get("dismissed") is None and x.get("built") is None and fromdate_or(x.get("time"), 0) >= now - 7 * 86400:
            shown.append(x)
        else:
            rest.append(x)
    return {"shown": shown, "rest": rest}


def declined(f, dl, rec, old, arch, *, parsed=None):
    """{shown, rest}: the declined list's lines (dl, the text of each) newest first, a judge's with the review it was
    declined in (round, findings, review: that review's time). With parsed, keep the valid prefix for reviewer
    rates even on a bad line, and version the input with the annotations that can arrive after the finding."""
    try:
        text = "\n".join(dl)
        xs = values(text, out=parsed)
        version = hashlib.sha256(text.encode())
        numbered_reviews = {}
        judged = [*arch, *old, *rec]
        rv = reviews(judged)
        mr = {_key(x.get("card")): f"Main is red ({x['mainRed'][:12]})" for x in judged
              if isinstance(x, dict) and x.get("step") == "picked" and isinstance(x.get("mainRed"), str)}
        out = []
        for x in xs:
            if not isinstance(x, dict):
                continue
            if isinstance(x.get("card"), str) and alt(mr.get(x["card"]), None) is not None:
                x = {**x, "name": mr[x["card"]]}
            if x.get("by") == "judge":
                fd = one(x.get("finding"))
                if not isinstance(x.get("card"), str):
                    raise JqError("cannot index object with " + interp(x.get("card")))
                r = next((r for r in rv.get(x["card"], []) if fd in r[2]), None)
                if r is not None and id(r[1]) not in numbered_reviews:
                    n = numbered(r[1])
                    numbered_reviews[id(r[1])] = n
                    version.update(enc(n).encode())
                n = None if r is None else numbered_reviews[id(r[1])]
                # review: the time of that review's record, which each of its kept excerpts carries (GET /excerpts):
                # the Board's "Reviewed lines" fold shows that review's lines of the finding's place.
                rt = None if r is None else g(r[1], "time")
                x = {**x, "round": None if n is None or r is None else r[0] + 1, "findings": n,
                     "review": rt if isinstance(rt, str) and rt else None}
            version.update(enc([x.get("name"), x.get("round"), x.get("review")]).encode())
            out.append(x)
        result = partition(out, f.clock())
        if parsed is not None:
            # With identical rows, only the seven-day cutoff can change membership.
            version.update(str(len(result["rest"])).encode())
            return {**result, "version": version.hexdigest()}
        return result
    except (Bad, JqError):
        return NONE


def kinds(dl):
    """$kinds: by card and finding, the judge rulings of its declined line, oldest first: {t, kind}."""
    out = {}
    for x in dl:
        if not isinstance(x.get("finding"), str):
            continue
        ys = [y for y in (x.get("was") if isinstance(x.get("was"), list) else []) if isinstance(y, dict)]
        ys.append({"time": alt(x.get("ruled"), x.get("time")), "by": x.get("by"), "kind": x.get("kind")})
        k = f"{interp(x.get('card'))}\t{one(x['finding'])}"
        out[k] = out.get(k, []) + [{"t": fromdate_or(y.get("time"), None) if isinstance(y.get("time"), str) else None, "kind": y.get("kind")}
                                   for y in ys if y.get("by") == "judge"]
    return out


def reviewerrates(f, dl, lines, *, parsed=None):
    """reviewerrates(): by reviewer model and effort, the judge's rulings of its reviews of the last 30 days, most
    reviews first; dl the declined list's text lines, lines the archived, retried and live review lines. None where the
    shell's jq stops."""
    try:
        if parsed is None:
            parsed = values("\n".join(dl), whole=False)
        kd = kinds([x for x in parsed if isinstance(x, dict)])
        now = f.clock()
        rows = []
        for x in lines:
            j = x.get("judge") if isinstance(x, dict) else None
            if not (isinstance(x, dict) and x.get("step") == "review" and isinstance(x.get("model"), str) and x["model"] != ""
                    and (fromdate_or(x.get("time"), 0) if isinstance(x.get("time"), str) else 0) >= now - 30 * 86400
                    and isinstance(j, dict) and isinstance(j.get("accepted"), list) and isinstance(j.get("declined"), list)):
                continue
            rt = fromdate(x["time"])
            sh = [y for y in (j.get("selfheals") if isinstance(j.get("selfheals"), list) else []) if isinstance(y, dict)]
            ef = x.get("effort") if isinstance(x.get("effort"), str) else None
            ks = []
            for d in j["declined"]:
                own = g(d, "kind")
                fd = g(d, "finding")
                got = [y for y in kd.get(f"{interp(x.get('card'))}\t{one(fd if isinstance(fd, str) else '')}", []) if y["t"] is not None and y["t"] <= rt]
                k = alt(got[-1]["kind"] if got else None, own)
                ks.append(k if isinstance(k, str) else "none")
            rows.append({"key": f"{x['model']}/{ef or ''}", "model": x["model"], "effort": ef,
                         "accepted": len(j["accepted"]) + sum(1 for y in sh if y.get("outside") is not True),
                         "outside": len(j.get("outside") if isinstance(j.get("outside"), list) else []) + sum(1 for y in sh if y.get("outside") is True),
                         "kinds": ks})
        out = []
        for grp in group_by(rows, lambda r: r["key"]):
            by = {}
            for k in (k for r in grp for k in r["kinds"]):
                by[k] = by.get(k, 0) + 1
            r = {"key": grp[0]["key"], "model": grp[0]["model"], "effort": grp[0]["effort"], "reviews": len(grp),
                 "accepted": sum(r["accepted"] for r in grp), "declined": sum(len(r["kinds"]) for r in grp),
                 "outside": sum(r["outside"] for r in grp), "byKind": by}
            r["findings"] = r["accepted"] + r["declined"] + r["outside"]
            r["declinedPct"] = None if r["findings"] == 0 else jround(r["declined"] * 100 / r["findings"])
            out.append(r)
        return sort_by(out, lambda r: [-r["reviews"], r["key"]])
    except JqError:
        return None
