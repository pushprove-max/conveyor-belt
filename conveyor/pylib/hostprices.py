# SPDX-License-Identifier: Apache-2.0
"""The machine's model prices (the host file's `prices`) and each project's own (its pack's `prices`), in one shape:
{model: {input, output, cacheRead, cacheWrite, name, provider, aliases}}. Order: the built-in table, then the
machine's list, then the project's pack (dashboard_limit_pricing.py use_prices() puts what inforce() gives over the table).

A cost already recorded does not change with a price, so each change is kept in the host file's pricesWas, oldest first:
{until, model, was}, the entry the model had before the change (null: none), with main, the checkout, for an entry
`conveyor.sh prices machine` took out of its pack. inforce() gives them under the key HISTORY, which is no model ID:
{HISTORY: {was: [{until, prices: {model: its entry before then, null for none}}]}}.

  python3 -m pylib.hostprices inforce <host file> <main>  the pack's prices on stdin: the prices in force, as JSON
  python3 -m pylib.hostprices shared <host file> <main>   what the packs give the machine's list at the first start
                                                          (pricesmigrate(), lib/machine.sh), each entry kept back on stderr"""
import json
import os
import sys

from .local_checkout import (
    find_record,
    is_remote_host,
    local_checkout,
    records_from_host,
)

RATES = ("input", "output", "cacheRead", "cacheWrite")
HISTORY = ""


def _object(path):
    """The JSON object of a file; ValueError or TypeError that names the file for any other text."""
    with open(path, encoding="utf-8") as fh:
        try:
            doc = json.load(fh)
        except ValueError as exc:
            raise ValueError(f"{path} is not JSON: {exc}") from exc
    if not isinstance(doc, dict):
        raise TypeError(f"{path} is not a JSON object")
    return doc


def _host(path):
    """The host file's object, {} when there is none."""
    return _object(path) if path and os.path.exists(path) else {}


def _prices(doc, path):
    v = doc.get("prices", {})
    if not isinstance(v, dict) or not all(isinstance(e, dict) for e in v.values()):
        raise ValueError(f"{path}: prices is not an object of model entries")
    return v


def _changes(doc, path):
    v = doc.get("pricesWas", [])
    if not isinstance(v, list) or not all(
            isinstance(c, dict) and isinstance(c.get("until"), str) and isinstance(c.get("model"), str)
            and isinstance(c.get("was"), (dict, type(None))) for c in v):
        raise ValueError(f"{path}: pricesWas is not a list of earlier model entries")
    return v


def packs(host, main):
    """({project: its pack's prices} of the other records of the host file, [project whose pack does not read]); one
    with no prices is left out, as is the record of the checkout main: its caller has that pack. Where the host file
    names a build machine that is not this one, a record's folder is there: its checkout here is read, or it is unread.
    A record with no pack at its folder is unread too: its volume can be unmounted, and its prices are then not known."""
    out, unread = {}, []
    cfg = _host(host)
    recs = records_from_host(cfg, checkout=main) if host else []
    remote, here = is_remote_host(cfg), find_record({**cfg, "records": recs}, main=main)
    for r in recs:
        if r is here:
            continue
        root = local_checkout(r["repo"], recs, cfg, fallback_main=main) if remote else r["main"]
        if root is None:
            unread.append((r["repo"], "it is on another machine, and this machine has no checkout of it"))
            continue
        path = os.path.join(root, ".conveyor", "project.json")
        try:
            p = _prices(_object(path), path)
        except FileNotFoundError:
            unread.append((r["repo"], f"there is no {path}: mount its disk, or take the project out of the host file's records"))
            continue
        except (OSError, ValueError, TypeError) as exc:
            unread.append((r["repo"], str(exc)))
            continue
        if p:
            out[r["repo"]] = p
    return out, unread


def _aliases(entry):
    v = entry.get("aliases")
    return v if isinstance(v, list) else []


def merge(mine, pack):
    """The machine's list (mine) with a project's pack over it, by part: its rates (all of them as one),
    its name, its provider, its aliases beside the machine's. An ID the pack names as an alias is that model's here,
    whatever the machine's list says of it."""
    named = {a for e in pack.values() for a in _aliases(e)}
    out = {}
    for m, e in mine.items():
        if m in named and m not in pack:
            continue
        out[m] = {**e, **({"aliases": left} if (left := [a for a in _aliases(e) if a not in named]) else {})}
        if not left:
            out[m].pop("aliases", None)
    for m, e in pack.items():
        was = out.get(m, {})
        if any(k in e for k in RATES):
            was = {k: v for k, v in was.items() if k not in RATES}
        both = _aliases(was) + _aliases(e)
        out[m] = {**was, **e, **({"aliases": both} if both else {})}
    return out


def inforce(host, pack, main):
    """The prices in force in the project of checkout main, its pack's over the machine's list, with those in force
    before each change of them under HISTORY. With no pack ({}) and no main (None): the machine's alone."""
    doc = _host(host)
    mine, pack, at = dict(_prices(doc, host)), dict(pack), main and os.path.realpath(main)
    now = later = merge(mine, pack)
    was = []
    for c in reversed(_changes(doc, host)):
        if "main" in c and (at is None or os.path.realpath(c["main"]) != at):
            continue
        side = pack if "main" in c else mine
        side.pop(c["model"], None)
        if c["was"] is not None:
            side[c["model"]] = c["was"]
        before = merge(mine, pack)
        if changed := {m: before.get(m) for m in sorted({*before, *later}) if before.get(m) != later.get(m)}:
            was.insert(0, {"until": c["until"], "prices": changed})
        later = before
    return {**now, HISTORY: {"was": was}} if was else now


def parted(prices):
    """(the entries, the history's list) of what inforce() gives."""
    return {m: e for m, e in prices.items() if m != HISTORY}, prices.get(HISTORY, {}).get("was", [])


def shared(entries):
    """(the entries the machine's list takes, [model kept in its packs]) of entries, [each pack's prices]: one that is
    the same in each pack that has the model. Kept back: one that differs, and one whose ID or alias another entry gives
    to another model, as one list cannot hold both."""
    def same(a, b):
        return {**a, "aliases": sorted(_aliases(a))} == {**b, "aliases": sorted(_aliases(b))}
    by, means = {}, {}
    for p in entries:
        for m, e in p.items():
            by.setdefault(m, []).append(e)
            for x in (m, *_aliases(e)):
                means.setdefault(x, set()).add(m)
    out, kept = {}, []
    for m, es in sorted(by.items()):
        if all(same(es[0], e) for e in es) and all(means[x] == {m} for x in (m, *_aliases(es[0]))):
            out[m] = es[0]
        else:
            kept.append(m)
    return out, kept


def main(argv):
    try:
        if len(argv) == 4 and argv[1] == "inforce":
            print(json.dumps(inforce(argv[2], json.load(sys.stdin), argv[3]), separators=(",", ":"), ensure_ascii=False))
            return 0
        if len(argv) == 4 and argv[1] == "shared":
            others, unread = packs(argv[2], argv[3])
            if unread:
                raise ValueError("; ".join(f"the pack of {r} could not be read: {why}" for r, why in unread))
            path = os.path.join(argv[3], ".conveyor", "project.json")
            out, kept = shared([_prices(_object(path), path), *others.values()])
            for m in kept:
                print(f"conveyor: the prices of {m} differ between projects: each stays in its pack", file=sys.stderr)
            print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
            return 0
    except (OSError, ValueError, TypeError) as exc:
        print(f"conveyor: the model prices could not be read: {exc}", file=sys.stderr)
        return 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
