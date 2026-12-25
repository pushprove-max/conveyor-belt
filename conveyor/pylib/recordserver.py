# SPDX-License-Identifier: Apache-2.0
"""stdb_rpc -m records <state folder> <cards|retried|ended> <card>: that card's lines in file order."""
import os
import sys

from . import pickhist, tables, views

SOURCES = {"cards": tables.TABLES["cards"], **pickhist.SOURCES}


def refresh(path, cache):
    """Called under tables.turn. A rewrite in place can leave both edges used by state.since unchanged."""
    stamp, prefix, first, cards = cache.get(path, (None, b"", 1, {}))
    with open(path, "rb") as f:
        st = os.fstat(f.fileno())
        key = (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)
        if key == stamp:
            return cards
        data = f.read()
    data = data[:data.rfind(b"\n") + 1]
    if not data.startswith(prefix):
        prefix, first, cards = b"", 1, {}
    added = data[len(prefix):]
    for line in views.records(added, first, required=("card",)):
        cards.setdefault(line["card"], []).append(line)
    cache[path] = key, data, first + added.count(b"\n"), cards
    return cards


def run(folder, args):
    if len(args) != 2 or args[0] not in SOURCES or not args[1]:
        print("records: expected cards, retried or ended and a card ID", file=sys.stderr)
        return 2
    source, card = args
    path = os.path.join(folder, SOURCES[source])
    with tables.turn(folder) as cache:
        try:
            cards = refresh(path, cache)
        except FileNotFoundError:
            cache.pop(path, None)
            return 0
        except (OSError, views.Refused) as e:
            print(f"records: {path}: {e}", file=sys.stderr)
            return 1
        for line in cards.get(card, ()):
            print(views.enc(line))
    return 0
