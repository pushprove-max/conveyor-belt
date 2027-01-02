# SPDX-License-Identifier: Apache-2.0
"""Push controls and the local handoff to a project's Foreman."""
import os
import re

import dashboard_server_auth as _auth
import dashboard_server_base as _base


def push_ok(a, v):
    if a == 'full-test':  # Run the suite, or push landed cards when it passes.
        return v in ([], ['push'])
    # push-now: push what landed with no full test run; --local runs that one push's tests on this machine.
    if a == 'push-now':
        return v in ([], ['--local'])
    # push-stop: cancel the running push (and its GitHub Actions run when one runs).
    if a == 'push-stop':
        return not v
    # push-anyway: with no test run at all; the two quick checks of lib/pushanyway.sh still run. Its argument is the
    # newest landed commit the page showed at the press, which is what it pushes.
    if a == 'push-anyway':
        return len(v) == 1 and re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', v[0]) is not None
    if a == 'ask-push':
        return len(v) == 1 and _base.REDCARD.fullmatch(v[0]) is not None


def ask_push(handler, body, user):
    import dashboard_server_term_foreman as foreman
    repo, args = body['repo'], body['args']
    try:
        project = foreman._term_resolve_foreman_checkout(repo)
    except _auth.Refused as exc:
        return handler.reply(exc.code, str(exc))
    from dashboard_server_term_grants import _term_write_json_atomic
    from pylib.control.core import clock
    from pylib.foreman import common
    since = clock(None)
    message = (f"Board request for {repo}: inspect the Push row for blocked fix {args[0]}. "
               "Check the current snapshot. Use note while working and note --ask to return the decision to the owner.\n")
    if not common.pending_put(message, directory=os.path.join(project['foremanDir'], 'pending')):
        return handler.reply(503, 'Could not write the push request to the Foreman wake queue')
    # The wake is consumed before the Foreman can write its first note.
    try:
        _term_write_json_atomic(os.path.join(project['foremanDir'], f'push-request-{repo}.json'),
                                {'repo': repo, 'card': args[0], 'since': since})
    except OSError as exc:
        return handler.reply(500, f'Push request sent but could not record it for the Board: {exc}')
    return handler._control_reply(body['action'], args, user, 'Sent to the Foreman', None, None, repo)
