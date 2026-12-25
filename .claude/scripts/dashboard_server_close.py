# SPDX-License-Identifier: Apache-2.0
"""Host commands for Close and Close as done in Needs you."""

import shlex

import dashboard_server_base as _base


def _close_script(args, conv, record):
    q = shlex.quote
    if len(args) == 2:
        return f'cd {q(record)} || exit 1; {conv} shut {q(args[0])} --covered {q(args[1])}'
    # Close on a blocked card of Needs you: its issue, closed in the record's repository, then its blocked card shut
    # (closed in the card records) at once, as the loop's next turn would, so it leaves Needs you though the loop is
    # stopped, and pick never takes it from an open list asked before it closed. Never retry it here: that gives
    # the card back, and the loop can pick the closed issue again. A pipeline change held there has no card: shut
    # leaves the records as they are and exits 4 (it shut nothing), which is no failure of the Close, and the
    # closed issue leaves the snapshot's list of open held follow-ups. Any other failure of shut (exit 1 when the
    # records could not be locked, read or written) fails the Close, so the Board shows it. shut is told the issue
    # was closed (--closed): without it, shut takes the card as the owner's, and no turn gives it back once the issue is opened again.
    if _base.REDCARD.fullmatch(args[0]):  # A main-red fix card has no issue to close: it is shut alone, by its card id.
        return f'{conv} shut {q(args[0])}'
    said, n = q("Closed from the Board's Needs you list."), q(args[0])
    return f'cd {q(record)} || exit 1; {conv} gh-write issue close {n} --comment {said} >/dev/null && {{ {conv} shut {n} --closed || [ $? = 4 ]; }}'
