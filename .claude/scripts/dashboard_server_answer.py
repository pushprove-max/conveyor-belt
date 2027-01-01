# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: POST /answer and resend of a kept answer. Handler (dashboard_server_handler.py)
# inherits Answers.
import json
import os
import subprocess

import dashboard_server_auth as _auth
import dashboard_server_control as _control
from dashboard_server_base import HERE, MAX_ANSWER_BODY
from dashboard_server_control import (
    answer_ok,
    drop_unsent,
    log_ruling,
    read_unsent,
    record_ledger,
)


def record_answer(user, body, *, via=None, resend_fn=None, recorded_fn=None):
    """Record a validated decision answer via decision.sh --asked-at and log its ruling (with optional `via`).
    Returns (http_status, message) so both HTTP POST /answer and outbound connectors share one path. recorded_fn, given
    the question once the answer is recorded, returns what to add to the message."""
    try:  # the ledger of the decision's record, as the Board read it, never the Board's own checkout's
        env = dict(os.environ, CONVEYOR_LEDGER=record_ledger(body['repo']))
    except ValueError as e:
        return 409, f'{e}; nothing recorded'
    kept = read_unsent(body['id'])
    if resend_fn is not None and kept and kept.get('askedAt') == body['askedAt'] and kept.get('answer') == body['answer']:
        res = resend_fn(kept, env)
        if res is not None:
            return res
    # An argument list, no shell. --asked-at: decision.sh refuses a decision re-asked or reopened since the page
    # read it, and one already answered; this write can do nothing else to the ledger. --by owner: decision.sh marks the
    # row as the owner's (not `auto decide`'s, which names no one), so needsmain() dates the release it asks for.
    try:
        run = _control.run_script(['bash', os.path.join(HERE, 'decision.sh'), 'answer', body['id'], body['answer'],
                          '--asked-at', body['askedAt'], '--by', 'owner'], 15, env)
    except subprocess.TimeoutExpired:
        return 500, 'decision.sh did not finish in 15 s; the answer may not be recorded'
    if run.returncode != 0:
        return 409, (run.stderr.strip().splitlines() or ['decision.sh refused the answer'])[0]
    try:
        question = json.loads(run.stdout.strip().splitlines()[-1])['question']
        rid = log_ruling(question, body['answer'], user, via=via) if via is not None else log_ruling(question, body['answer'], user)
    except (OSError, ValueError, KeyError, IndexError):
        # Loud like ruling-log.sh: the answer is in the ledger, and nothing can cite it until it is logged.
        return 500, 'answer recorded, ruling NOT logged'
    suffix = f' (Answered by {user} via {via})' if via else ''
    if recorded_fn is not None:
        suffix += recorded_fn(question)
    return 200, f'recorded, ruling {rid} logged{suffix}'


class Answers:
    """Handler's methods that record POST /answer and reconcile a kept answer."""

    def _answer(self):
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to answer')
        length = self.headers.get('Content-Length', '')
        if not length.isdigit() or int(length) > MAX_ANSWER_BODY:
            return self.send_error(413)
        try:
            body = json.loads(self.rfile.read(int(length)))
        except ValueError:
            return self.send_error(400)
        if not answer_ok(body):
            return self.reply(400, 'Check the decision and project. Enter an answer of 1 to 500 characters on one line.')
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, 'log in to answer')
        return self._record_answer(user, body)

    def _record_answer(self, user, body, *, via=None):
        def _resend(kept, env):
            return True if self.resend(kept, env) else None

        res = record_answer(user, body, via=via, resend_fn=_resend,
                            recorded_fn=lambda question: self._answer_picker(user, body, question))
        if res is True:
            return None
        code, msg = res
        return self.reply(code, msg)

    def _answer_picker(self, user, body, question):
        """The Foreman's question on a blocked card can be open in its session's picker too: that picker gets the same
        answer, as chat/reply gives one, under the owner's terminal grant. With no grant the picker stays open, and the
        card's record tells an answer there who answered first and when."""
        if not body['id'].startswith('blocked-'):
            return ''
        import dashboard_server_term_chat_io as _term_chat_io
        try:
            _, grant = self._term_post_grant(_auth.read_store())
        except _auth.Refused:
            return ''
        try:
            done, errors = _term_chat_io.term_chat_answer_question(grant['user'], body['repo'], body['id'], question, body['answer'])
        except _auth.Refused as e:
            done, errors = [], [str(e)]
        for res in done:
            self._term_audit('term-chat-reply', user, grant['user'], result='ok', mode=grant['mode'],
                             sessionId=res['sessionId'], paneId=res['paneId'], promptId=res['promptId'],
                             rev=res['rev'], replyAction=res['action'], keys=len(res['keys']))
        return f"; a session's picker could not be answered: {'; '.join(errors)}" if errors else ''

    def resend(self, rec, env):
        """The page sent an answer again for a record an earlier version kept when its message to main never went. The
        decision's current row decides: an answer corrected or a decision reopened since is retired; one that still
        stands is cleared. Either way no ledger row, no ruling and no message is written. False, with nothing replied,
        when this ledger's decision is still open at the same askedAt: the kept answer was never recorded here (the
        record names no project, so it may be another project's), and the answer is recorded as any other."""
        try:
            run = _control.run_script(['bash', os.path.join(HERE, 'decision.sh'), 'list'], 15, env)
            row = next(d for d in json.loads(run.stdout) if d['id'] == rec['id'])
        except (subprocess.TimeoutExpired, ValueError, StopIteration, KeyError, TypeError):
            self.reply(500, 'could not read the decision to check the answer still stands; try again')
            return True
        if row.get('answeredAt') is None and row.get('askedAt') == rec['askedAt']:
            return False
        if row.get('answeredAt') is None or row.get('askedAt') != rec['askedAt']:
            drop_unsent(rec['id'])
            self.reply(409, 'superseded: the decision was reopened')
        elif row.get('answer') != rec['answer']:
            drop_unsent(rec['id'])
            self.reply(409, f"superseded: the decision now says {row.get('answer')}")
        else:
            drop_unsent(rec['id'])
            self.reply(200, f"recorded, ruling {rec.get('ruling')} logged")
        return True
