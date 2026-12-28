# SPDX-License-Identifier: Apache-2.0
"""Push controls and the local handoff to a project's Foreman."""
import os

import dashboard_server_auth as _auth
import dashboard_server_base as _base


def push_ok(a, v):
    if a == 'full-test':  # Run the suite, push landed cards or push over the red run shown.
        return v in ([], ['push']) or (len(v) == 2 and v[0] == 'anyway' and _base.RUN_ID.fullmatch(v[1]) is not None)
    if a == 'push-now':  # Push what landed with no full test run. The push check and pre-push hook still run.
        return not v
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
