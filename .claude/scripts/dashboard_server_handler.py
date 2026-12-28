# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the page server's request handler, Handler (inherits Pages, Terms, Plans):
# POST /control and /machine, GET and POST routes, users, on-demand reads and the live feed.
import base64
import binascii
import concurrent.futures
import datetime
import functools
import http.server
import io
import json
import math
import os
import re
import ssl
import subprocess
import sys
import time
import urllib.parse
from typing import ClassVar

import dashboard_server_auth as _auth
import dashboard_server_base as _base
import dashboard_server_clis as _clis
import dashboard_server_control as _control
import dashboard_server_feed as _feed
import dashboard_server_history as _history
import dashboard_server_pages as _pages
import dashboard_server_patterns as _patterns
import dashboard_server_plans as _plans
import dashboard_server_projects as _projects
import dashboard_server_push as _push
import dashboard_server_spine as _spine
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_testsreset as _testsreset
import dashboard_server_tracker as _tracker
import dashboard_server_update as _update
import segno
from dashboard_server_auth import (
    Refused,
    audit,
    change_store,
    devices_of,
    drop_setups,
    mfa_key,
    mfa_on,
    mfa_setup,
    need,
    password_ok,
    password_problem,
    read_store,
    role_of,
    set_hash,
    sha,
    totp,
    user_action,
    users_of,
)
from dashboard_server_base import (
    BENCH_RUN,
    CARD,
    DONEWHEN_LIMIT,
    ET,
    HERE,
    HISTORY_LIMIT,
    LOCAL,
    MAX_ANSWER_BODY,
    MAX_CONTROL_BODY,
    MAX_LOGIN_BODY,
    MAX_USERS_BODY,
    MFA_ISSUER,
    NO_LOGIN_HERE,
    OLDER_LIMIT,
    REPO,
    SHOT,
    SHOT_LIMIT,
    SHOT_TYPES,
    drop_history_key,
    history_lock,
)
from dashboard_server_control import (
    MAX_TEST_LIST_BODY,
    TEST_FILE,
    answer_ok,
    control_ok,
    conveyor_host,
    dash_env,
    drop_unsent,
    log_ruling,
    machine_ok,
    read_unsent,
    record_ledger,
    test_files,
)


class Handler(_pages.Pages, _term.Terms, _projects.Projects, _plans.Plans, _update.Updates, _clis.Clis, _tracker.Trackers, http.server.SimpleHTTPRequestHandler):  # Terms: /api/terms; Projects: /api/projects; Plans: /api/plans; Updates: /api/update; Clis: /api/clis; Trackers: /api/tracker
    timeout = 30  # a client that stalls (or never finishes the TLS handshake) frees its thread
    # A browser runs a module (Belt 3D's three.js, vendor/three/) only with a JavaScript type, whatever the system's
    # own table of types says; WebAssembly.instantiateStreaming() likewise requires application/wasm.
    extensions_map: ClassVar[dict[str, str]] = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        '.js': 'text/javascript',
        '.mjs': 'text/javascript',
        '.wasm': 'application/wasm',
    }
    # A browser keeps its connection for the page's next file, so the first load is not a TLS handshake a file. Every
    # reply so has a Content-Length; the /events stream, which has none, says Connection: close and closes.
    protocol_version = 'HTTP/1.1'

    def control(self, machine=False):
        """POST /control: one checked action, run on the Conveyor host over ssh; the reply is the host's answer.
        Same checks and order as /answer. POST /machine (machine): the pause or resume of the whole machine, or its
        all-projects daily dollar limit, the same way, as `conveyor.sh machine pause|resume|daylimit <usd>` on the
        host's main; it names no project
        and changes no project's record."""
        if not self.own_page():
            return self.send_error(403)
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to steer the loop')
        length = self.headers.get('Content-Length', '')
        if not length.isdigit() or int(length) > (MAX_CONTROL_BODY if machine else max(MAX_TEST_LIST_BODY, _patterns.AUDIT_FILE_BODY)):
            return self.send_error(413)
        try:
            body = json.loads(self.rfile.read(int(length)))
        except ValueError:
            return self.send_error(400)
        if not (machine_ok(body) if machine else control_ok(body)):
            return self._invalid_control(body, machine)
        if not machine and (reason := Handler._admin_required(body['action'], body['args'], user)):
            return self.reply(403, reason)
        # Now that the action is known, enforce its own limit, including the original file-list ceiling.
        files = None if machine else test_files(body['action'], body['args'])
        action = '' if machine else body['action']
        most = {'suite-plan-file': _base.SUITE_FILE_BODY, 'pattern-scan-file': _patterns.PS_FILE_BODY,
                'spine': _spine.SPINE_BODY, 'tests-reset': _testsreset.RESET_BODY}.get(action, _base.MAX_CONTROL_BODY)
        most = _patterns.AUDIT_FILE_BODY if _patterns.is_audit_file_action(action) else most
        if int(length) > (MAX_TEST_LIST_BODY if files else most):
            return self.send_error(413)
        if self.authed() != user:  # a logout, revoke or removal while the body was on its way
            return self.reply(401, 'log in to steer the loop')
        return self._dispatch_control(body, machine, user, files)

    def _invalid_control(self, body, machine):
        if not machine and isinstance(body, dict) and body.get('action') == 'atonce':
            return self.reply(400, 'Test files at once must be a whole number from 1 to 999; nothing changed')
        # A survey setting's refusal names the setting and, when it is a short word or number, the value, so the
        # page can say which; no other refusal echoes what was sent (the page reads some refusal texts as its own).
        v = body.get('args') if isinstance(body, dict) and body.get('action') == 'test-settings' else None
        if isinstance(v, list) and len(v) == 2 and v[0] in ('survey', 'survey-hour') and isinstance(v[1], str):
            said = json.dumps([v[0], v[1] if re.fullmatch(r'[A-Za-z0-9]{1,12}', v[1]) else 'that value'])
            return self.reply(400, f'the Board takes no test-settings {said}: survey takes off, weekly or monthly, survey-hour an hour from 0 to 23; nothing changed')
        # A pattern scan value refused: its flag and what it takes (pattern_scan_why(), the patterns part's).
        why = None if machine or not (isinstance(body, dict) and isinstance(body.get('args'), list) and all(isinstance(x, str) for x in body['args'])) \
            else _patterns.pattern_scan_why(body.get('action'), body['args'])
        return self.reply(400, why or 'Check the action and its arguments.')

    @staticmethod
    def _admin_required(action, args, user):
        # The test map's build (or update) runs the suite on the build machine: an admin's to start or stop.
        if action == 'testmap' and role_of(read_store(), user) != 'admin':
            return 'only an admin builds the test map'
        # The suite plan, pattern scan and code audit start a Tests seat session, set the pack, host file, control record or findings store, or file cards, and the
        # suite reset's Save plan and apply write the plan or make the branch that removes test files (its report, at the view's open, reads): an admin's.
        if (action.startswith(('suite-plan', 'pattern-scan')) or _patterns.is_audit_action(action) or action == 'tests-reset' and args != ['report']) and not _auth.is_admin(user):
            return ('only an admin saves or applies a suite reset plan' if action == 'tests-reset'
                              else 'only an admin stops a suite plan, a pattern scan or a code audit' if args[:1] == ['stop'] or _patterns.is_audit_stop_action(action)
                              else 'only an admin plans the suite, scans commit patterns or runs code audits, applies or dismisses their results or files their cards')
        # Record CPU time and Record test times change the pack's test command or report, or file a card: an admin's.
        if action == 'test-settings' and args[0] in ('cpu-time', 'record-times') and not _auth.is_admin(user):
            return 'only an admin changes the test command'
        # Where a release's suite runs sends the release commit (its Git bundle) to that machine, an ssh host or a leased
        # devbox: an admin's choice. Check the box only reads what the saved machine has, so a member may press it.
        if action in ('suite-machine', 'cost-allow') and not _auth.is_admin(user):
            return 'only an admin allows a model cost' if action == 'cost-allow' else 'only an admin changes where the release suite runs'
        # A benchmark's run, preflight or Compare starts model sessions on the build machine: an admin's.
        if action == 'bench' and role_of(read_store(), user) != 'admin':
            return 'only an admin runs benchmarks'
        # A judge replay's run calls the judge with the host's model account once a review: an admin's. Its estimate calls no model.
        if action == 'replay' and args[-1] != '--estimate' and role_of(read_store(), user) != 'admin':
            return 'only an admin runs a judge replay'

    def _dispatch_control(self, body, machine, user, files):
        try:
            host, target, main, records = conveyor_host()
        except ValueError as e:
            return self.reply(503, str(e))
        build = None
        if machine:
            margs = body.get('args') if body['action'] == 'pause' else None
            action, args = 'machine', [body['action']] + ([str(body['usd'])] if 'usd' in body else list(margs or ()))
            try:
                script = _control.machine_script(body['action'], main, target, body.get('usd'), margs)
            except ValueError as e:
                return self.reply(503, str(e))
        else:
            action, args = body['action'], body['args']
            record = records.get(body['repo'])  # every action names its record, never main's by default
            if record is None:
                return self.reply(409, 'conveyor/host.json has no record %s; nothing changed' % body['repo'])
            if action == 'ask-push':
                return _push.ask_push(self, body, user)
            today = datetime.datetime.now(ET).strftime('%Y-%m-%d')
            build = functools.partial(_control.control_script, main=main, today=today, record=record, user=user)
            script = None if files else build(action, args)
            # A setup action changes only a rule the setup asks: one already confirmed (onboarded.rules) is refused
            # on the host, from the record read under the lock its write takes, and nothing changes.
            if body.get('setup'):
                try:
                    keys = _base.setup_rules(action, args)
                except ValueError as e:
                    return self.reply(503, f'{e}; nothing changed')
                if keys is None or files:
                    return self.reply(400, f'the setup does not send {action}; nothing changed')
                script = _base.setup_script(keys, script)
            # A Rules Undo's change it undoes, which the engine checks as it writes (undoes_ok() checked it, control_ok()).
            if 'undoes' in body:
                script = _base.undoes_script(body['undoes'], script)
        print('dashboard: control %s by %s from %s' % (' '.join([action] + args), user, self.client_address[0]), file=sys.stderr, flush=True)
        on_host = functools.partial(self._on_host, host, target, action, args, 'undoes' in body)
        return self._execute_control(body, action, args, user, files, script, on_host, build)

    @staticmethod
    def _merged_after(action, run):
        return action == 'merge-pr' and run.returncode == 3

    def _on_host(self, host, target, action, args, undo, script):
        """The host's run of one script, over ssh, or here on one machine (no target): (None, its run), or (the
        HTTP code and text of the answer, None)."""
        def merged_line(out):
            if action != 'merge-pr':
                return None
            prefix = f'conveyor: pull request #{args[0]} is merged into '
            return next((line for line in out.splitlines() if line.startswith(prefix)), None)

        sp = subprocess
        argv = _ssh.host_argv(target, script)
        try:
            # run_script and control_timeout come from other parts.
            # where a linter reads this file alone.)
            # A filing's arguments go on stdin (file_stdin(), the patterns part's); any other action's run has none.
            given = _patterns.file_stdin(action, args)
            run = _control.run_script(argv, _base.control_timeout(action), **({} if given is None else {'stdin': given}))
        except sp.TimeoutExpired as e:
            # merge-pr prints its merged line once GitHub merges, before prmain()'s fetch and issue closes (mergeone(),
            # lib/push.sh): a timeout after that line still made the merge, so treat it as exit 3 instead of 504.
            if (said := merged_line(e.stdout)) is None:
                return (504, f'{host} did not finish in time; the change may or may not have been made'), None
            run = sp.CompletedProcess(argv, 3, said + '\n', f'{host} did not finish bringing main or the issues in line in time\n')
        except OSError as e:
            return (500, f'could not start {argv[0]}: {e}'), None
        if run.returncode == 255 and target is not None:
            return (502, f'{host} did not answer'), None
        # merge-pr's exit 3 is a merge GitHub made, with main or an issue not brought in line after it (prmerge(),
        # lib/push.sh): it is done, so the Board takes Merge off, and its answer says what failed after it.
        if run.returncode != 0 and not self._merged_after(action, run):
            # 412: an Undo refused as another save changed its setting since (exit 3, undokept()), which the Board then drops.
            err_lines = run.stderr.strip().splitlines()
            said = (err_lines or [f'{host} refused it (exit {run.returncode})'])[-1]
            # An audit filing may exit non-zero after filing earlier cards (or filing without queueing): keep its stdout
            # receipt lines alongside the stderr reason and drop cached reads so the Board knows which cards filed.
            if _patterns.is_audit_file_action(action) and run.stdout.strip():
                _base.drop_history_key(self.directory)
                _pages.drop_reads()
                said = '\n'.join([run.stdout.strip(), *(err_lines or [said])])
            return (412 if run.returncode == 3 and undo else 409, said), None
        # A dismiss or a filed issue changes the history where the live feed's ledger key may not show it: the next
        # GET /history builds it again. Each kept GET /perf, /tuning and /bench copy goes too (kept_read()): a tuning, a run
        # or a deleted run is seen at once.
        drop_history_key(self.directory)
        _pages.drop_reads()
        return None, run

    def _execute_control(self, body, action, args, user, files, script, on_host, build):
        run = None
        results = None
        if files:
            # Each file on its own, as the action on that file alone (one ssh call each: a list of issue bodies in one
            # command line could pass the length the host takes for one argument). One result a file, in the list's
            # order: its id (an action's, or an issue's address), or why it was refused. The files run at the same time
            # (#1859): one after another, a list of 18 took 70 s, and the browser gave up on the request before the answer.
            def one(fa):
                f, a = fa
                err, run = on_host(build(action, a))
                return {'file': f, 'refused': err[1]} if err else {'file': f, 'id': (run.stdout.strip().splitlines() or ['done'])[-1]}
            with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                results = list(pool.map(one, files))
            said = '%d of %d taken: %s' % (sum('id' in r for r in results), len(results), ', '.join(r.get('id', 'refused') for r in results))
        else:
            err, run = on_host(script)
            if not err and action == 'undo-auto':
                command = _control.undo_auto(run.stdout, body['repo'])
                if not command:
                    return self.reply(400, 'Choose a ruling that held or released one issue')
                err, run = on_host(build(*command))
            if err:
                return self.reply(*err)
            said = (run.stdout.strip().splitlines() or ['done'])[-1]
        return self._control_reply(action, args, user, said, run, results, body.get('repo'))

    def _control_reply(self, action, args, user, said, run, results, repo):
        # Compare's answer is the whole comparison (totals, the tasks, each flipped task's facts); a Start's and a check's
        # is every line of their receipt, or of their end when it came first; so is a batch or docs card's (what it filed,
        # what waits, then its hold: lib/heals.sh); so is a preset's (an export is JSON of many lines), and a suite plan's
        # apply or filing, a pattern scan's filing (a line a setting or card), or a suite reset's apply (tests-reset.js applyOf()); the ruling row keeps its last line.
        # So is a Diff Scan filing's (release-scan file: the card filed and the warnings it left out, then its hold, lib/heals.sh).
        # So is Order first's release --plain, and its Undo's hold --released: the engine's line, which names the issues
        # it released or held, then the record (post(), parts/rules-moves.js).
        whole = (action == 'bench' and (args[:1] in (['diff'], ['run']) or args[:2] == ['arms', 'check'])) or (action == 'tests-reset' and args[:1] == ['apply']) \
            or (action == 'heals' and args[:1] in (['batch'], ['docs'])) or action in ('preset', 'suite-plan-apply', 'suite-plan-file', 'pattern-scan-file', 'release-scan-file') or _patterns.is_audit_file_action(action) \
            or (action == 'release' and args[:1] == ['--plain']) or (action == 'hold' and args[:1] == ['--released'])
        answer = run.stdout.strip() if results is None and whole and run.stdout.strip() else said
        if results is None and self._merged_after(action, run):
            answer = '\n'.join([said] + run.stderr.strip().splitlines())
        # The batch sheet's card count (heals batch|docs <area> --count <id>...) changes nothing and is asked each time the
        # sheet draws new entries: it is no ruling, so it writes no row. Nor is a preset's preview (preset diff <id>),
        # asked when a preset is picked, before any Apply. Nor is a read of the record (record).
        if (action == 'heals' and args[:1] in (['batch'], ['docs']) and args[2:3] == ['--count']) or (action == 'preset' and args[:1] == ['diff']) or action == 'record':
            return self.reply(200, answer)
        # When the host's answer was in, by this machine's clock in whole seconds rounded up. The collector on
        # this machine stamps a snapshot (updatedAt) before it reads the host, and each record the live feed's
        # snapshot of it (readAt) when that snapshot began, so one stamped at or after this time read the record after
        # the change; the Board keeps the answer until such a snapshot comes.
        answered = {'X-Answered-At': str(math.ceil(time.time()))}
        try:  # the ruling row names the Board user who did it, as /answer's does
            _control.log_ruling('Board control: ' + ' '.join([action] + args), said, user, repo=repo)
        except OSError:
            return self.reply(500, f'{said}; ruling NOT logged', answered)
        if results is not None:
            return self.json_reply(200, {'results': results}, answered)
        self.reply(200, answer, answered)

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/ws/feed':
            return self.events(websocket=True)
        if path in ('/events', '/history', '/work', '/tuning', '/perf', '/older', '/donewhen', '/shot',
                    '/excerpts', '/reviews', '/diff', '/debug', '/bench', '/part'):
            return getattr(self, path[1:])()
        if path == '/release-notes':
            return self.release_notes()
        if path in ('/me', '/users'):
            return self.users_get(path)
        if path == '/me/qr':
            return self.mfa_qr()
        if path in ('/api/update', '/api/update/versions'):
            return self.update_get(path)
        if path == '/api/clis':
            return self.clis_get()
        if path.startswith('/api/tracker/'):
            return self.tracker_get(self.path)
        return super().do_GET()

    def logout(self):
        """POST /logout: ends this browser's login on the server (end_session) and clears its cookies; each device
        dropped is audited. Same origin check as /login; a body is read and not used. A browser with no login gets
        the same 200, so a second logout is no error; but one that still sends a pp_device cookie (a stale one too)
        gets 503 when the login store cannot be read or written, as its device may not be removed."""
        if not self.own_page():
            return self.send_error(403)
        length = self.headers.get('Content-Length', '0')
        if not length.isdigit() or int(length) > _base.MAX_LOGIN_BODY:
            return self.send_error(413)
        self.rfile.read(int(length))
        try:
            with _base.LOGIN:
                dropped = _auth.end_session(_auth.own_cookies(self.headers.get('Cookie', '')))
        except OSError:
            return self.reply(503, 'the login store cannot be read or written: no trusted device was removed')
        for name, device in dropped:
            _auth.audit(name, 'logout', name, device=device)
        self.logged_in([_auth.cookie('pp_session', '', 0), _auth.cookie('pp_device', '', 0), _auth.cookie('pp_term', '', 0)])

    def json_reply(self, code, data, headers=None):
        Handler.send_json(self, code, json.dumps(data, separators=(',', ':')).encode(), headers)

    def send_json(self, code, body, headers=None, kept=None):
        """A reply of the JSON bytes body, its status and headers by reply_head() (the pages part's): kept, a (path,
        version) pair or a compress(body) callable, keeps the compressed copy for the next reply of that version."""
        self.wfile.write(self.reply_head(code, 'application/json', body, headers, kept))

    def json_body(self, limit):
        """The page's JSON body, or None when the reply (413, 400) has been sent."""
        length = self.headers.get('Content-Length', '')
        if not length.isdigit() or int(length) > limit:
            self.send_error(413)
            return None
        try:
            body = json.loads(self.rfile.read(int(length)))
        except ValueError:
            body = None
        if not isinstance(body, dict):
            self.reply(400, 'The request must contain a JSON object.')
            return None
        return body

    def users_get(self, path):
        """GET /me: the logged-in user's own record. GET /users: every user's (admin only, 403 for a member). Never a
        hash, a salt, a device's token hash or a setup token. LOCAL's own record is its name and role alone, with
        local: true (it has no password, MFA or devices); /users carries the "No login on this device" setting. The
        device this request logged in by (authed()'s login_device) has current: true. setupExpires: setup_expires()."""
        store = read_store()
        live = _auth.setup_expires(store)
        user = self.authed(store)
        if not user:
            return self.reply(401, 'log in to see users')
        users = users_of(store)
        if path == '/users' and role_of(store, user) != 'admin':
            return self.reply(403, 'only an admin manages users')
        here = self.login_device

        def shown(name, u):
            return {'user': name, 'role': u.get('role'), 'created': u.get('created'), 'lastLogin': u.get('lastLogin'),
                    'mfa': bool(u.get('mfa')), 'password': bool(u.get('hash')), 'setupExpires': live.get(name),
                    'devices': sorted(({'id': i, 'label': d.get('label'), 'created': d.get('created'), 'used': d.get('used'),
                                        'current': name == user and i == here}
                                       for i, d in devices_of(u).items() if isinstance(d, dict)), key=lambda d: str(d['created']))}
        if path == '/me':
            headers = {'Cache-Control': 'no-store'}
            try:  # the host main /control steers, so a test can see the running server's is its own before a POST
                headers['X-Conveyor-Main'] = _control.conveyor_host()[2]
            except ValueError:
                pass
            me = {'user': LOCAL, 'role': 'admin', 'local': True} if user == LOCAL else shown(user, users[user])
            return self.json_reply(200, me, headers)
        self.json_reply(200, {'me': user, 'users': [shown(n, users[n]) for n in sorted(users)], _base.NO_LOGIN_HERE: _auth.no_login_here(store)},
                        {'Cache-Control': 'no-store'})

    def users_post(self, path):
        """POST /me {action: password, old, new | mfa-setup | mfa-on, code | mfa-off | revoke, device}: a user's own
        password, MFA (mfa-setup replies {secret, uri}; mfa-on, {recovery}: each shown this once) and devices.
        POST /users {action, user, role?, device?}: add (a setup link), role, reset (a setup link; ends their sessions),
        mfa-off, revoke, remove; {action: no-login-here, on}: the "No login on this device" setting; admin only, 403 for
        a member. LOCAL has no account to change at /me (409). Each names its user (as: sent_for()); each is audited."""
        if not self.own_page():
            return self.send_error(403)
        store = read_store()
        user = self.authed(store)
        if not user:
            return self.reply(401, 'log in to manage users')
        if path == '/users' and role_of(store, user) != 'admin':
            return self.reply(403, 'only an admin manages users')
        if path == '/me' and user == LOCAL:
            return self.reply(409, 'this device has no password, authenticator or devices: it needs no login')
        # /me's password change carries the old and the new password, each as long as /setup and /login take one.
        body = self.json_body(2 * MAX_LOGIN_BODY if path == '/me' else MAX_USERS_BODY)
        if body is None:
            return None
        action = body.get('action')
        if not isinstance(action, str):
            return self.send_error(400)
        return Handler._user_action(self, path, user, action, body)

    def _user_action(self, path, user, action, body):
        if path == '/me':
            keys = {'password': {'action', 'old', 'new'}, 'mfa-off': {'action'}, 'revoke': {'action', 'device'},
                    'mfa-setup': {'action'}, 'mfa-on': {'action', 'code'}}.get(action)
            if keys is None or set(body) - {'as'} != keys or not all(isinstance(body[k], str) for k in keys):
                return self.send_error(400)
            name, role, device = user, None, body.get('device')
            if action == 'password' and password_problem(body['new'], user):
                return self.reply(400, password_problem(body['new'], user))
        elif action == 'no-login-here':
            if set(body) - {'as'} != {'action', 'on'} or not isinstance(body['on'], bool):
                return self.send_error(400)
            name, role, device = LOCAL, None, None
        else:
            keys = {'add': {'role'}, 'role': {'role'}, 'revoke': {'device'}}.get(action, set()) | {'action', 'user'}
            if action not in ('add', 'role', 'reset', 'mfa-off', 'revoke', 'remove') or set(body) - {'as'} != keys \
                    or not all(isinstance(body[k], str) for k in keys):
                return self.send_error(400)
            name, role, device = body['user'], body.get('role'), body.get('device')
        return Handler._change_user(self, path, user, action, body, name, role, device)

    def _change_user(self, path, user, action, body, name, role, device):
        def act(store):
            # Checked again under the store's lock: a login ended, a role taken away or a password reset refuses it.
            users = users_of(store)
            if self.authed(store) != user:
                raise Refused('log in to manage users', 401)
            if path == '/users' and role_of(store, user) != 'admin':
                raise Refused('only an admin manages users', 403)
            _auth.sent_for(store, user, body)
            if action == 'no-login-here':
                store[NO_LOGIN_HERE] = body['on']
                return {'done': action, NO_LOGIN_HERE: body['on']}
            if action == 'password':
                if not password_ok(store, user, body['old']):
                    # 403, not 401: the user is logged in, and the page sends a 401 to /login.
                    raise Refused('the current password is wrong', 403)
                return set_hash(store, need(store, name), body['new'])
            if action == 'mfa-setup':
                return mfa_setup(users[user], user)
            if action == 'mfa-on':
                return {'recovery': mfa_on(users[user], body['code'], time.time())}
            token = user_action(store, action, name, role, device)
            return {'link': '/setup#' + token, 'expires': _auth.setup_expires(store)[name]} if token else {'done': action}
        try:
            shown = change_store(act)
        except Refused as e:
            return self.reply(e.code, str(e))
        audit(user, 'set-password' if action == 'password' else action, name, **({'role': role} if role else {}),
              **({'device': device} if device else {}), **({'on': body['on']} if action == 'no-login-here' else {}))
        print('dashboard: user %s %s by %s from %s' % (action, name, user, self.client_address[0]), file=sys.stderr, flush=True)
        self.json_reply(200, shown or {'done': action})

    def mfa_qr(self):
        """GET /me/qr: the QR code (SVG) of the logged-in user's MFA setup under way, when the query names them (qr_pending)."""
        user = self.authed()
        try:
            pending = _auth.qr_pending(user, urllib.parse.urlsplit(self.path).query)
        except _auth.Refused as e:
            return self.reply(e.code, str(e))
        uri = totp(mfa_key().decrypt(pending.encode()).decode()).provisioning_uri(name=user, issuer_name=MFA_ISSUER)
        out = io.BytesIO()
        segno.make(uri, error='m').save(out, kind='svg', scale=6, border=4, dark='#000', light='#fff')
        body = out.getvalue()
        self.send_response(200)
        self.send_header('Content-Type', 'image/svg+xml')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def setup_password(self):
        """POST /setup {token, password}: a setup link sets its user's password, once, within SETUP_TTL."""
        if not self.own_page():
            return self.send_error(403)
        body = self.json_body(MAX_LOGIN_BODY)
        if body is None:
            return None
        if set(body) != {'token', 'password'} or not all(isinstance(body[k], str) for k in body):
            return self.send_error(400)
        rec = read_store().get('setups', {}).get(sha(body['token'])) or {}  # its user's name is in the login body
        if password_problem(body['password'], rec.get('user', '')):
            return self.reply(400, password_problem(body['password'], rec.get('user', '')))

        def use(store):
            drop_setups(store)  # the expired ones
            rec = store['setups'].pop(sha(body['token']), None)
            if rec is None or rec.get('user') not in users_of(store):
                return None
            set_hash(store, store['users'][rec['user']], body['password'])
            return rec['user']
        try:
            name = _auth.change_store(use)
        except OSError:  # the store, or its folder, that cannot be read or written: change_store changed nothing
            return self.reply(503, 'the login store cannot be read or written: no password was set')
        if name is None:
            return self.reply(410, 'this setup link has been used or has expired: ask an admin for a new one')
        audit(name, 'setup', name)
        self.reply(200, 'password set: log in')

    def history(self):
        """GET /history: the Landed, Metrics, Cost and Declined parts built from every entry, where data.js holds the
        newest the snapshot keeps: dashboard.sh --history's JSON, which reads the host again only when the ledger
        changed. Its kept copy, while that script would print it, is served from the file with no process
        (kept_history). One build at a time per served folder: a second ask waits for it and gets the copy it kept.
        The ETag is that of the key and the copy, and an If-None-Match that names it is a 304, with no read of the copy;
        one that names a copy sent lately, with X-History-Patch: 2 (history_since()), gets only the patch from it (history_reply). The page asks for it while one of
        those panels is shown. 502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see the history')
        inm, zipped = self.headers.get('If-None-Match'), _base.accepts_gzip(self.headers.get('Accept-Encoding'))
        kept = _base.kept_history(self.directory, inm, zipped)
        if kept is None:
            lock, drops = history_lock(self.directory)
            with lock:
                kept = _base.kept_history(self.directory, inm, zipped)  # one built while this ask waited
                if kept is None:
                    drops = history_lock(self.directory)[1]
                    try:
                        run = _control.run_script(['bash', os.path.join(_base.HERE, 'dashboard.sh'), '--history'], _base.HISTORY_LIMIT,
                                              env=dash_env(self.directory))
                    except subprocess.TimeoutExpired:
                        return self.reply(502, 'the history did not come in %d s' % HISTORY_LIMIT)
                    except OSError as e:
                        return self.reply(502, 'could not start dashboard.sh: %s' % e)
                    if run.returncode != 0:
                        return self.reply(502, (run.stderr.strip().splitlines() or ['no message'])[-1])
                    if history_lock(self.directory)[1] != drops:  # an action taken while it ran: its copy may be from before
                        drop_history_key(self.directory)
                    # The copy as kept, with its ETag; its own output, with none, when it was dropped or the feed moved.
                    kept = _base.kept_history(self.directory, inm, zipped) or (run.stdout.encode(), None)
        body, self.tag = kept  # end_headers sends the tag, with Cache-Control no-cache
        if body is None:  # the If-None-Match named it
            self.send_response(304)
            self.end_headers()
            return
        # A patch goes only to a page that says it reads this form (X-History-Patch: 2, parts/app-tabs.js): a page of an
        # older Board drops a body it cannot apply and asks again with the same ETag, so it gets the whole copy.
        since = _history.history_since(self.headers)
        reply = _history.history_reply(self.directory, body, self.tag, since)
        # The compressed copy is kept by its tag in GZIPPED; a compressed patch is kept inside HISTORY_PATCHES so it is
        # evicted alongside its uncompressed patch when the copy's tag changes.
        Handler.send_json(self, 200, reply, kept=Handler._history_gzip_kept(self, reply, body, since))

    def _history_gzip_kept(self, reply, body, since):
        """Gzip cache target for GET /history: GZIPPED for a full copy, HISTORY_PATCHES for a patch, None when untagged."""
        if not self.tag:
            return None
        if reply is body:
            return (os.path.join(self.directory, 'cache', 'history.json'), self.tag)
        return functools.partial(_history.history_patch_gzip, self.directory, self.tag, since)

    def work(self):
        """GET /work: the Health panel's Work now, what keeps the Conveyor host busy now: dashboard.sh --work's JSON,
        read afresh on each ask (the page asks when the owner opens Work now or reads it again). 502 with the reason
        when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see what keeps the machine busy')
        Handler.health_read(self, ['--work'], _base.WORK_LIMIT, 'work')

    def tuning(self):
        """GET /tuning[?target=host|local][&fresh=1]: the Health panel's Machine tuning: dashboard.sh --tuning's JSON, of
        the Conveyor host, or with target=local of the Board's own machine (--tuning --local), read only when asked: no
        cycle or live feed runs it. Its copy kept for that target is the reply as kept_read() says (TUNING_KEEP), so
        two pages, or a read just after another, share one scan; a POST /control or /machine action drops it. With
        fresh=1 (Check again, parts/health-tuning.js), sent after the owner changed the machine by hand, only this
        target's kept copy is dropped first (drop_reads(key)), so the reply is a scan that starts after the ask while
        /perf, /bench and the other target keep their copies. 400 for any other target or
        fresh, or more than one; 502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see the machine tuning')
        parse = urllib.parse
        q = parse.parse_qs(parse.urlsplit(self.path).query, keep_blank_values=True)
        targets, fresh = q.get('target', ['host']), q.get('fresh', [])
        if targets not in (['host'], ['local']):
            return self.reply(400, 'target is host or local')
        if fresh not in ([], ['1']):
            return self.reply(400, 'fresh is 1, once')
        key = ('tuning', targets[0])
        if fresh:
            _pages.drop_reads(key)  # a scan already running for this target keeps nothing either, so this ask runs its own after it
        Handler.health_read(self, ['--tuning'] + (['--local'] if targets == ['local'] else []), _base.TUNING_LIMIT, 'tuning',
                            keep=(key, _pages.TUNING_KEEP))

    def perf(self):
        """GET /perf[?range=<range>][&target=host|local]: the Health panel's Performance tab: dashboard.sh --perf's
        JSON of that range (5m when none), of the Conveyor host, or with target=local of the Board's own machine
        (--perf --range <range> --local), read only when asked: no cycle or live feed runs it. Its copy kept for that
        range and target is the reply as kept_read() says (PERF_LIVE_KEEP for 5m, else PERF_KEEP), so a slow Live read
        holds up no ask while a copy is kept, and two pages share one read. 400 for
        any other target, or more than one range or target, and for a range that is not one of PERF_RANGES
        (lib/perf.sh): dashboard.sh refuses it by perf_range, before it reads anything, and the reply is its reason.
        502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see the performance readings')
        parse = urllib.parse
        q = parse.parse_qs(parse.urlsplit(self.path).query, keep_blank_values=True)
        ranges, targets = q.get('range', ['5m']), q.get('target', ['host'])
        if len(ranges) != 1:
            return self.reply(400, 'give one range')
        if targets not in (['host'], ['local']):
            return self.reply(400, 'target is host or local')
        Handler.health_read(self, ['--perf', '--range', ranges[0]] + (['--local'] if targets == ['local'] else []),
                            _base.PERF_LIMIT, 'performance', refused=True,
                            keep=(('perf', ranges[0], targets[0]), _pages.PERF_LIVE_KEEP if ranges[0] == '5m' else _pages.PERF_KEEP))

    def health_read(self, args, limit, what, refused=False, keep=None):
        """The reply of one of the Health panel's reads, dashboard.sh <args> (dash_read()). With keep, (its key, [fresh,
        stale] seconds), its kept copy is the reply as kept_read() says."""
        fetch = functools.partial(Handler.dash_read, self, args, limit, f'the {what} reading did not come in {limit} s', refused)
        Handler.send_read(self, fetch() if keep is None else _pages.kept_read(keep[0], None, keep[1], fetch))

    def dash_read(self, args, limit, late, refused=False):
        """dashboard.sh <args>'s JSON as (200, its bytes), or (502, the reason): the last line it wrote, or late when it
        did not answer in limit seconds. With refused, its exit 2 (it refused the arguments) is a 400 with that reason.
        It writes nothing to the page: kept_read() runs it in the background too."""
        try:
            run = _control.run_script(['bash', os.path.join(_base.HERE, 'dashboard.sh')] + args, limit,
                                  env=dash_env(self.directory))
        except subprocess.TimeoutExpired:
            return 502, late
        except OSError as e:
            return 502, f'could not start dashboard.sh: {e}'
        except ValueError:  # Popen refuses an argument with a NUL byte (a /perf range of %00) before dashboard.sh can
            return 400 if refused else 502, 'an argument holds a NUL byte: nothing was read'
        if run.returncode != 0:
            return 400 if refused and run.returncode == 2 else 502, (run.stderr.strip().splitlines() or ['no message'])[-1]
        return 200, run.stdout.encode()

    def send_read(self, got):
        """The reply of dash_read()'s (code, body): the JSON of a 200, with no copy kept by the browser; else the reason."""
        code, body = got
        if code != 200:
            return self.reply(code, body)
        Handler.send_json(self, 200, body, {'Cache-Control': 'no-store'})

    def older(self):
        """GET /older?repo=<repo>&file=<test file>: the older runs and test edits of one test file, which data.js does
        not carry: dashboard.sh --older's JSON, read afresh on each ask (the Tests page asks when a file's Timeline is
        opened). 400 for a repo or file of another shape, 502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see the older runs')
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, file = (q.get('repo') or [''])[0], (q.get('file') or [''])[0]
        if not REPO.fullmatch(repo) or not TEST_FILE.fullmatch(file):
            return self.reply(400, 'no repo or test file of the shape the Board names')
        try:
            run = _control.run_script(['bash', os.path.join(_base.HERE, 'dashboard.sh'), '--older', repo, file], _base.OLDER_LIMIT,
                                  env=dash_env(self.directory))
        except subprocess.TimeoutExpired:
            return self.reply(502, 'the older runs did not come in %d s' % OLDER_LIMIT)
        except OSError as e:
            return self.reply(502, 'could not start dashboard.sh: %s' % e)
        if run.returncode != 0:
            return self.reply(502, (run.stderr.strip().splitlines() or ['no message'])[-1])
        Handler.send_json(self, 200, run.stdout.encode(), {'Cache-Control': 'no-store'})

    def donewhen(self):
        """GET /donewhen?repo=<repo>&card=<card id>: a card's last Done-when check item by item, which data.js does not
        carry: dashboard.sh --donewhen's JSON, read afresh on each ask (the Board asks when a card's Done-when line is
        opened)."""
        return Handler.card_read(self, '--donewhen', 'the Done-when check')

    def excerpts(self):
        """GET /excerpts?repo=<repo>&card=<card id>: the lines a card's review findings cite, as each review kept them
        from the tree it read, which data.js does not carry: dashboard.sh --excerpts's JSON, read afresh on each ask (the
        Board asks when a finding's place is opened)."""
        return Handler.card_read(self, '--excerpts', 'the reviewed lines')

    def reviews(self):
        """GET /reviews?repo=<repo>&card=<card id>: a card's reviews with their findings and answers, which data.js does
        not carry: dashboard.sh --reviews's JSON, read afresh on each ask."""
        return Handler.card_read(self, '--reviews', 'the reviews')

    def diff(self):
        """GET /diff?repo=<repo>&card=<card id>: a card's unified diff, which data.js does not carry:
        dashboard.sh --diff's JSON, read afresh on each ask."""
        return Handler.card_read(self, '--diff', 'the diff')

    def debug(self):
        """GET /debug?repo=<repo>&round=<round>: one debug run of the Tests page, which data.js does not carry: each
        debugger's whole report and diff, and each Evidence line of its report compared at the run's commit and on main
        now, with main's commits past that commit (dashboard.sh --debug's JSON, read afresh on each ask: the Tests page
        asks when a file's Debug run box shows a round)."""
        return Handler.card_read(self, '--debug', 'the debug run', 'round', _base.RUN_ID)

    def card_read(self, flag, what, key='card', shape=None):
        """One card's detail from dashboard.sh <flag> <repo> <card>, for GET /donewhen, GET /excerpts, GET /reviews and
        GET /diff, or one debug run's by its round (key round, of the shape RUN_ID), for GET /debug. 400 for a repo or id
        of another shape, 502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see %s' % what)
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, card = (q.get('repo') or [''])[0], (q.get(key) or [''])[0]
        if not _base.REPO.fullmatch(repo) or not (shape or _base.CARD).fullmatch(card):
            return self.reply(400, f'no repo or {key} of the shape the Board names')
        try:
            run = _control.run_script(['bash', os.path.join(_base.HERE, 'dashboard.sh'), flag, repo, card], _base.DONEWHEN_LIMIT,
                                  env=dash_env(self.directory))
        except subprocess.TimeoutExpired:
            return self.reply(502, '%s did not come in %d s' % (what, DONEWHEN_LIMIT))
        except OSError as e:
            return self.reply(502, 'could not start dashboard.sh: %s' % e)
        if run.returncode != 0:
            return self.reply(502, (run.stderr.strip().splitlines() or ['no message'])[-1])
        Handler.send_json(self, 200, run.stdout.encode(), {'Cache-Control': 'no-store'})

    def shot(self):
        """GET /shot?repo=<repo>&card=<card>&file=<file>: one screenshot a card waiting for the owner's yes kept (the
        snapshot's needsYou.waiting[].shots), read from the host by dashboard.sh --shot, which gives it as base64: the
        image goes only from Conveyor's host to this page. 400 for a repo, card or file of another shape, 502 with
        the reason when the host gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see the screenshots')
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, card, file = ((q.get(k) or [''])[0] for k in ('repo', 'card', 'file'))
        m = SHOT.fullmatch(file)
        if not REPO.fullmatch(repo) or not CARD.fullmatch(card) or not m:
            return self.reply(400, 'no repo, card or screenshot of the shape the Board names')
        try:
            run = _control.run_script(['bash', os.path.join(_base.HERE, 'dashboard.sh'), '--shot', repo, card, file], _base.SHOT_LIMIT,
                                  env=dash_env(self.directory))
        except subprocess.TimeoutExpired:
            return self.reply(502, 'the screenshot did not come in %d s' % SHOT_LIMIT)
        except OSError as e:
            return self.reply(502, 'could not start dashboard.sh: %s' % e)
        try:
            body = base64.b64decode(run.stdout) if run.returncode == 0 else b''
        except (binascii.Error, ValueError):
            body = b''
        if not body:
            return self.reply(502, (run.stderr.strip().splitlines() or ['the host gave no screenshot'])[-1])
        self.send_response(200)
        self.send_header('Content-Type', SHOT_TYPES[m.group(2)])
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Cache-Control', 'private, max-age=3600')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def bench(self):
        """GET /bench?repo=<repo>[&run=<run id>]: the Benchmarks tab's history (every run with each arm's figures, and
        the arms) or one run's tasks by arm, which data.js does not carry: dashboard.sh --bench's JSON (the tab asks when
        it is shown, and when a run is opened). Its copy kept for the live feed's bench part as it is now (bench_tag())
        is the reply while under BENCH_KEEP seconds old (kept_read()), unless it carries the arms (bench_keeps());
        with no feed read, it is read afresh. 400 for a
        repo or run of another shape, 502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see the benchmarks')
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, run_id = (q.get('repo') or [''])[0], (q.get('run') or [''])[0]
        if not REPO.fullmatch(repo) or not (run_id == '' or BENCH_RUN.fullmatch(run_id)):
            return self.reply(400, 'no repo or run of the shape the Board names')
        args, tag, limit = ['--bench', repo] + ([run_id] if run_id else []), _pages.bench_tag(), _base.BENCH_LIMIT
        fetch = functools.partial(self.dash_read, args, limit, f'the benchmarks did not come in {limit} s')
        self.send_read(fetch() if tag is None else _pages.kept_read(('bench', repo, run_id), tag, _pages.BENCH_KEEP, fetch, _pages.bench_keeps))

    def part(self):
        """GET /part?repo=<repo>&tab=<tab>: what the snapshot event leaves out (shown_only), one project's parts of one
        tab (PART_TABS), from the data.js the live feed read last: {panels: {id: part}, updatedAt: when data.js was
        built}, part_of(). The page asks when it shows a project or a tab whose data it does not hold yet.
        X-Answered-At is this machine's clock when it answered, as POST /control gives it: the batch sheet whose filing
        got no answer judges the list only from a project's snapshot (the list's readAt) begun at or after it, not by
        updatedAt, which a --publish gives a snapshot it keeps. 400 for a repo or tab of another
        shape, 404 for a project the parts do not hold, 503 before the feed has read data.js."""
        if not self.authed():
            return self.reply(401, 'log in to see the dashboard')
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, tab = (q.get('repo') or [''])[0], (q.get('tab') or [''])[0]
        if not _base.REPO.fullmatch(repo) or tab not in _feed.PART_TABS:
            return self.reply(400, 'no repo or tab of the shape the Board names')
        feed = _feed.FEED[0]
        if feed is None:
            return self.reply(503, 'the live feed is not running')
        feed.look()  # data.js as it is now, as a new /events page reads it
        events = feed.wait(None, 0)[3]
        if events is None:
            return self.reply(503, 'the Board has read no data yet')
        panels = events.data['panels']
        if ('output' in q or (tab == 'tests' and 'testsRev' in (_feed.one_project(_feed.part_data(panels.get('tests')) or {}, repo) or {}))
                or (tab == 'heals' and 'healParts' in (_feed.part_data(panels.get('declined')) or {}))):
            return _feed.serve_part(self, feed, events, repo, tab, q)
        body = events.part(repo, tab)
        if body is None:
            return self.reply(404, f'the Board holds no project {repo}')
        headers = {'Cache-Control': 'no-store', 'X-Answered-At': str(math.ceil(time.time()))}
        Handler.send_json(self, 200, body, headers, kept=lambda _b: events.part(repo, tab, True))

    def events(self, websocket=False):
        """GET /ws/feed or /events[?repo=<project>]: data.js's changes, one panel each; the snapshot and each
        panel event hold the parts of the project the page shows (repo), else of the one the Board steers."""
        feed = _feed.FEED[0]
        if not self.authed():
            return self.reply(401, 'log in to follow the dashboard')
        if feed is None:
            return self.reply(503, 'the live feed is not running')
        if not feed.follow():
            return self.reply(503, 'too many pages are following the dashboard')
        try:
            if _feed.open_stream(self, websocket):
                self._stream_events(feed, websocket)
        except (OSError, ssl.SSLError, ValueError):
            return  # the page went away
        finally:
            feed.unfollow()
            self.close_connection = True

    def _stream_events(self, feed, websocket):
        def send(kind, key=None, repo=None):
            self.wfile.write(events.event(kind, key, repo, websocket))  # encoded once a version for every follower
            self.wfile.flush()

        # The project the page shows (?repo=): its snapshot and panel events hold that project's parts; another shape, the steered one's.
        shown = (urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get('repo') or [None])[0]
        shown = shown if shown and _base.REPO.fullmatch(shown) else None
        feed.look()  # data.js as it is now, not as it was at the last look
        version, data, texts, events, read = feed.wait(None, 0)
        parts = None  # what this page has (each panel's text, the feed's): nothing until its snapshot
        checked = time.monotonic()
        while not websocket or _feed.socket_open(self):
            if data is not None and parts is None:
                send('snapshot', shown)
                parts = read  # the snapshot's panels, newer than texts for a panel held
            v, data, texts, events, read = feed.wait(version, _feed.PING)
            # The login is checked each PING whether or not data flows: changes coming faster than PING must not
            # keep a logged-out or revoked page following.
            if v == version or data is None or time.monotonic() - checked >= _feed.PING:
                if not self.authed():
                    return  # logged out, or the device revoked: the stream ends with the login
                checked = time.monotonic()
            if v == version or data is None:
                # An unsolicited Pong keeps the one-way feed alive without requesting a reply.
                self.wfile.write(b'\x8a\x00' if websocket else b': ping\n\n')
                self.wfile.flush()
                continue
            version = v
            if parts is None:
                continue  # its first data: the snapshot, above
            # A panel held (its text sent lags the one read) is not sent: the page has its last send, or a snapshot
            # newer than it. When the hold ends, it is sent only to a page that does not have that text yet.
            changed = [k for k in texts if texts[k] == read.get(k) and parts.get(k) != texts[k]]
            for k in changed:
                send('panel', k, shown)
            if not changed:
                send('updated')
            parts = {k: texts[k] if texts[k] == read.get(k) else parts.get(k) for k in texts}

    def do_PATCH(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith('/api/tracker/'):
            return self.tracker_patch(path)
        return self.send_error(404)

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/control':
            return self.control()
        if path == '/answer':
            return Handler._answer(self)
        routes = {'/login': self.login, '/logout': self.logout, '/setup': self.setup_password,
                  '/restart': self.restart_collector, '/time': self.set_time, '/open-at-start': self.set_open_at_start,
                  '/release-notes': self.save_release_notes, '/api/clis/check': self.clis_check_post,
                  '/api/clis/update': self.clis_update_post}
        if path in routes:
            return routes[path]()
        if path == '/machine':
            return self.control(machine=True)
        if path in ('/me', '/users'):
            return self.users_post(path)
        if path in ('/plugin-dismiss', '/plugin-preview', '/plugin-file'):
            return self.plugin_note(path[len('/plugin-'):])
        if path.startswith('/api/update/'):
            return self.update_post(path)
        if path.startswith('/api/tracker/'):
            return self.tracker_post(path)
        return super().do_POST()  # Terms, then Plans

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

    def _record_answer(self, user, body):
        try:  # the ledger of the decision's record, as the Board read it, never the Board's own checkout's
            env = dict(os.environ, CONVEYOR_LEDGER=record_ledger(body['repo']))
        except ValueError as e:
            return self.reply(409, '%s; nothing recorded' % e)
        kept = read_unsent(body['id'])
        if kept and kept.get('askedAt') == body['askedAt'] and kept.get('answer') == body['answer'] and self.resend(kept, env):
            return
        # An argument list, no shell. --asked-at: decision.sh refuses a decision re-asked or reopened since the page
        # read it, and one already answered; this write can do nothing else to the ledger. --by owner: decision.sh marks the
        # row as the owner's (not `auto decide`'s, which names no one), so needsmain() dates the release it asks for.
        try:
            run = _control.run_script(['bash', os.path.join(HERE, 'decision.sh'), 'answer', body['id'], body['answer'],
                              '--asked-at', body['askedAt'], '--by', 'owner'], 15, env)
        except subprocess.TimeoutExpired:
            return self.reply(500, 'decision.sh did not finish in 15 s; the answer may not be recorded')
        if run.returncode != 0:
            return self.reply(409, (run.stderr.strip().splitlines() or ['decision.sh refused the answer'])[0])
        try:
            rid = log_ruling(json.loads(run.stdout.strip().splitlines()[-1])['question'], body['answer'], user)
        except (OSError, ValueError, KeyError, IndexError):
            # Loud like ruling-log.sh: the answer is in the ledger, and nothing can cite it until it is logged.
            return self.reply(500, 'answer recorded, ruling NOT logged')
        self.reply(200, 'recorded, ruling %s logged' % rid)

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
            self.reply(409, 'superseded: the decision now says %s' % row.get('answer'))
        else:
            drop_unsent(rec['id'])
            self.reply(200, 'recorded, ruling %s logged' % rec.get('ruling'))
        return True
