# SPDX-License-Identifier: Apache-2.0
"""The snapshot's builders (`conveyor.sh snapshot`: snapbuild(), commands/snapshot.sh), in-process: each part of the
snapshot record as the jq of lib/snapshot.sh and lib/views.sh made it, field for field and key for key (views.enc() writes it as jq -c does).

  cards.py   the card parts: queue (order, holding, skipped, waiting, the waitsOn of each waiting issue, and cards:
             the cards with no GitHub issue that wait to be picked), next, built, a split part's place (part:
             {n, of[, grown]}), a card's seats, inFlight (the accounts each open card started on) and accounts (the
             host file's names)
  health.py  the parts of health made of the card lines (names, blocked, waiting, unpushed, the push failure, refused,
             pushFlaky, untimed, split, unchecked, landingPr, landingMerged), its stopped processes and cores, and
             testSlots

This module reads their inputs with the engine's own readers, in this process: the card lines and the
retried lines from the state database (pylib.state), as health reads them (the view health of pylib.views), and the
control record as ctlread() reads it (pylib.control.core). With a blocked card that has no GitHub issue, health.py
starts jq to count the earlier review retries of its part (partretried(), jq/reviewretried.jq). assemble.py reads the rest (GitHub's issues, the slot pool,
the processes) in this process, on the facts snapfacts() (lib/snapshot.sh) gives it, and makes the snapshot: the
record (snapmain.py) and what the shell added to it (snaptail.py), which python3 -S -m
pylib.snapshot (__main__.py) and stdb_rpc -m snapshot print.
A value jq stops on stops the builder too (rowsview.JqError)."""
from .. import state, views
from ..control import core
from ..rowsview import JqError, truth

__all__ = ["JqError", "control", "healthlines", "lines", "truth"]


def lines(folder, table):
    """Every line of the table (cards, retried) of the state database in folder, in its file's order, as the
    question `lines <table>` gives them (state.py), read in this process."""
    db = state.opened(folder, [table])
    try:
        return state.answer(db, "lines", [table])
    finally:
        db.commit()
        db.close()


def healthlines(folder):
    """(the card records, the retried lines) as health reads each line (HEALTHLINE: the view health of
    pylib.views); views.Refused names a line whose known field is not of its type."""
    return tuple(views.health(views.records("".join(x + "\n" for x in lines(folder, t)).encode())) for t in ("cards", "retried"))


def control(path, defaults, facts, raw=None):
    """The control record at path as ctlread() reads it, with the defaults file at defaults; None when it does not
    read (the snapshot's control null). raw: the record's bytes when they were read already (the copy's); None reads
    the file now."""
    try:
        if raw is not None:
            return core.parse(raw, path, core.defaults(defaults), facts)[0]
        return core.read(path, core.defaults(defaults), facts)[0]
    except core.Refused:
        return None
