# SPDX-License-Identifier: Apache-2.0
"""Keep the two reporting weeks' inputs when the archive worker moves a card."""
import json
import os
import sys
import time

from .. import nofollow
from ..tables import flushed
from . import linesum, parts, records, rowsio, snapcost, tabs
from .jqv import enc, g


def read(folder):
    with open(os.path.join(folder, "recent.jsonl"), "rb") as src:
        return src.read()


def update(folder, moved=None):
    """Under the records lock. The first move also covers cards archived before this index existed."""
    cutoff = records.todate(parts.days(time.time())[5])
    lines = []
    if moved and os.path.exists(os.path.join(folder, "recent.jsonl")):
        lines = read(folder).decode().splitlines()
        for name in sorted(os.listdir(moved)):
            if name != "-":
                with open(os.path.join(moved, name), encoding="utf-8") as src:
                    lines.extend(src)
    else:
        for name in reversed(records.archnames(folder)):
            if name[6:13] < cutoff[:7] and len(snapcost.laststops(rowsio.judgedline(lines))) == snapcost.STOP_COUNT:
                break
            lines[:0] = rowsio.archived([records.archstat(os.path.join(folder, name))], [])
    # Keep whole runs. An earlier build step contributes to the cost per landing.
    data = [json.loads(line) for line in lines]
    keep = {x["card"] for x in data if x.get("time", "") >= cutoff}
    keep.update(card for (_, card), _ in snapcost.laststops(data))
    raw = "".join(line.rstrip("\n") + "\n" for x, line in zip(data, lines) if x["card"] in keep)
    with nofollow.directory(folder) as directory:
        nofollow.replace_atomic(directory, "recent.jsonl", raw.encode(), sync=flushed)


def join(f, k, c, rows, ended, opened):
    """Reuse the fold while its inputs and the archive row code stay the same."""
    whole = {r["card"] for r in rows if r.get("step") == "whole"}
    keep = whole | {x["card"] for x in ended if x.get("issue") in opened}
    for x in ended:
        if x["card"] in keep:
            keep.update(g(x, "split", "cards") or [])

    def fold():
        lines = k.recent.decode().splitlines()
        missing = keep - records.qcards(lines)
        lines.extend(enc(x) for x in ended if x["card"] in missing)
        # Older ended lists omitted issue checks. Cache them across changes to the reporting weeks.
        unchecked = {x["card"] for x in ended if x.get("step") == "pushed" and x.get("issue") and x.get("pr") is None}
        unchecked.difference_update(x["card"] for x in ended if x.get("step") == "issue")
        if missing & unchecked:
            def checks():
                return [x for month in k.archat for x in records.loads(rowsio.archived([month], k.cards))
                        if x.get("step") == "issue" and x.get("card") in unchecked]

            saved = parts.keyed(f, "archivechecks", tabs.digest(sorted(unchecked)), checks)
            lines.extend(enc(x) for x in saved if x["card"] in missing)
        arch, groups = rowsio.archfold(lines, c)
        selected = {card: groups[card].decode() for card in whole.intersection(groups)}
        return arch, rowsio.archpush(lines), rowsio.judgedline(lines), selected

    key = tabs.digest("archivechecks", linesum.sha(k.recent), k.ended, sorted(keep), sorted(whole), rowsio.archversion(f, c))
    arch, pushes, judged, selected = parts.keyed(f, "recent", key, fold)
    raw = {card: text.encode() for card, text in selected.items()}
    return rowsio.archjoin(arch, k.cards, rows, c, raw), pushes, judged, keep


if __name__ == "__main__":
    update(*sys.argv[1:])
