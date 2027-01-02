# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: the page server's request handler, Handler (inherits Pages, Answers, Users, Terms, Plans):
# POST /control and /machine, GET and POST routes, on-demand reads and the live feed.
import base64
import binascii
import concurrent.futures
import datetime
import functools
import http.server
import json
import math
import os
import re
import shlex
import ssl
import subprocess
import sys
import time
import urllib.parse
from typing import ClassVar

import dashboard_connectors as _connectors
import dashboard_server_accounts as _accounts
import dashboard_server_actions as _actions
import dashboard_server_answer as _answer
import dashboard_server_auth as _auth
import dashboard_server_automations as _automations
import dashboard_server_base as _base
import dashboard_server_clis as _clis
import dashboard_server_control as _control
import dashboard_server_feed as _feed
import dashboard_server_feedback as _feedback
import dashboard_server_ghchecks as _ghchecks
import dashboard_server_history as _history
import dashboard_server_pages as _pages
import dashboard_server_patterns as _patterns
import dashboard_server_plans as _plans
import dashboard_server_projects as _projects
import dashboard_server_push as _push
import dashboard_server_remote as _remote
import dashboard_server_spine as _spine
import dashboard_server_ssh as _ssh
import dashboard_server_term as _term
import dashboard_server_term_handoff as _term_handoff
import dashboard_server_term_history as _term_history
import dashboard_server_term_state as _term_state
import dashboard_server_term_suggest as _term_suggest
import dashboard_server_testsreset as _testsreset
import dashboard_server_teststrim as _teststrim
import dashboard_server_tracker as _tracker
import dashboard_server_update as _update
import dashboard_server_users as _users
import dashboard_server_voice as _voice
import dashboard_server_webpush as _webpush
from dashboard_server_auth import (
    read_store,
    role_of,
)
from dashboard_server_base import (
    BENCH_RUN,
    CARD,
    DONEWHEN_LIMIT,
    ET,
    HERE,
    HISTORY_LIMIT,
    MAX_CONTROL_BODY,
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
    control_ok,
    conveyor_host,
    dash_env,
    machine_ok,
    test_files,
)


class Handler(_pages.Pages, _answer.Answers, _users.Users, _term.Terms, _accounts.Accounts, _projects.Projects, _plans.Plans, _update.Updates, _clis.Clis, _tracker.Trackers, http.server.SimpleHTTPRequestHandler):  # Terms: /api/terms; Accounts: /api/accounts; Projects: /api/projects; Plans: /api/plans; Updates: /api/update; Clis: /api/clis; Trackers: /api/tracker
    timeout = 30  # a client that stalls (or never finishes the TLS handshake) frees its thread
    # A browser runs a module (Belt 3D's three.js, vendor/three/) only with a JavaScript type, whatever the system's
    # own table of types says; WebAssembly.instantiateStreaming() likewise requires application/wasm.
    extensions_map: ClassVar[dict[str, str]] = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        '.js': 'text/javascript',
        '.mjs': 'text/javascript',
        '.png': 'image/png',
        '.wasm': 'application/wasm',
        '.webmanifest': 'application/manifest+json',
        '.woff2': 'font/woff2',
    }
    # A browser keeps its connection for the page's next file, so the first load is not a TLS handshake a file. Every
    # reply so has a Content-Length; the /events stream, which has none, says Connection: close and closes.
    protocol_version = 'HTTP/1.1'

    def parse_request(self):
        # Save the raw socket peer once per connection so HTTP/1.1 keep-alive resets client_address on every request.
        if not hasattr(self, '_raw_peer'):
            self._raw_peer = self.client_address
        self.client_address = self._raw_peer
        if not super().parse_request():
            return False
        if _auth.is_funnel_request(self.headers):
            self.close_connection = True
            self.reply(403, 'Tailscale Funnel requests are refused.', {'Connection': 'close'})
            return False
        if self.client_address:
            ip = _auth.request_peer_ip(self)
            if ip != self.client_address[0]:
                self.client_address = (ip, *self.client_address[1:])
        return True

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
                'spine': _spine.SPINE_BODY, 'tests-reset': _testsreset.RESET_BODY, 'tests-trim': _teststrim.TRIM_BODY}.get(action, _base.MAX_CONTROL_BODY)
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
        button = 'full-test-push' if action == 'full-test' and args == ['push'] else action
        if button in _actions.ADMIN_ACTIONS and not _auth.is_admin(user):
            return 'only an admin can push landed cards or merge a landing pull request'
        if (acct_msg := _accounts.admin_required(action, args, user)):
            return acct_msg
        # The test map's build (or update) runs the suite on the build machine: an admin's to start or stop.
        if action == 'testmap' and role_of(read_store(), user) != 'admin':
            return 'only an admin builds the test map'
        # The suite plan, pattern scan and code audit start a Tests seat session, set the pack, host file, control record or findings store, or file cards, and the
        # suite reset's Save plan and apply write the plan or make the branch that removes test files (its report, at the view's open, reads): an admin's.
        if (action.startswith(('suite-plan', 'pattern-scan')) or _patterns.is_audit_action(action) or _patterns.is_control_audits(action) or action == 'tests-reset' and args != ['report']) and not _auth.is_admin(user):
            return ('only an admin saves or applies a suite reset plan' if action == 'tests-reset'
                              else 'only an admin stops a suite plan, a pattern scan or a code audit' if args[:1] == ['stop'] or _patterns.is_audit_stop_action(action)
                              else 'only an admin plans the suite, scans commit patterns or runs code audits, applies or dismisses their results or files their cards')
        # Trim Tests starts a session for each file, or makes the cards that remove test cases: an admin's.
        if action == 'tests-trim' and not _auth.is_admin(user):
            return 'only an admin uses Trim Tests'
        # Record CPU time and Record test times change the pack's test command or report, or file a card: an admin's.
        if action == 'test-settings' and args[0] in ('cpu-time', 'record-times') and not _auth.is_admin(user):
            return 'only an admin changes the test command'
        # Where a release's suite runs sends the release commit (its Git bundle) to that machine, an ssh host or a leased
        # devbox: an admin's choice. Check the box only reads what the saved machine has, so a member may press it.
        if action == 'suite-machine' and not _auth.is_admin(user):
            return 'only an admin changes where the release suite runs'
        # Adding or merging the GitHub Actions release suite workflow writes to GitHub: an admin's.
        if action in ('suite-workflow-add', 'suite-workflow-merge') and not _auth.is_admin(user):
            return 'only an admin adds or merges the release suite workflow pull request'
        # Turning remote checks on, off, or back to default changes merge and release gates: an admin's.
        if action == 'push-ci' and not _auth.is_admin(user):
            return 'only an admin changes remote checks'
        # These settings gate what lands and releases, and a job writes to GitHub or starts an agent session: an admin's.
        if action in _ghchecks.ACTIONS and not _auth.is_admin(user):
            return _ghchecks.ADMIN_WHY
        # It lands a card that no run on GitHub passed: an admin's.
        if action == 'skip-github' and not _auth.is_admin(user):
            return 'only an admin lands a card without its GitHub check'
        # A benchmark's run, preflight or Compare starts model sessions on the build machine: an admin's.
        if action == 'bench' and role_of(read_store(), user) != 'admin':
            return 'only an admin runs benchmarks'
        # A judge replay's run calls the judge with the host's model account once a review: an admin's. Its estimate calls no model.
        if action == 'replay' and args[-1] != '--estimate' and role_of(read_store(), user) != 'admin':
            return 'only an admin runs a judge replay'

    def _dispatch_control(self, body, machine, user, files, *, via=None):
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
        return self._execute_control(body, action, args, user, files, script, on_host, build, via=via)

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
            return (412 if run.returncode == 3 and (undo or action == 'account-policy') else 409, said), None
        # A dismiss or a filed issue changes the history where the live feed's ledger key may not show it: the next
        # GET /history builds it again. Each kept GET /perf, /tuning and /bench copy goes too (kept_read()): a tuning, a run
        # or a deleted run is seen at once.
        drop_history_key(self.directory)
        _pages.drop_reads()
        return None, run

    def _execute_control(self, body, action, args, user, files, script, on_host, build, *, via=None):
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
            if action == 'answer-foreman':  # the question as the Foreman's picker shows it, what that picker gets, and what was done
                lines = run.stdout.split('\n')
                said += (self._answer_picker(user, {'id': f'blocked-{args[0]}', 'repo': body['repo'], 'answer': lines[1]}, lines[0]) if len(lines) > 2
                         else "; a session's picker could not be answered: the host did not name its question")
        return self._control_reply(action, args, user, said, run, results, body.get('repo'), via=via)

    def _control_reply(self, action, args, user, said, run, results, repo, *, via=None):
        # Compare's answer is the whole comparison (totals, the tasks, each flipped task's facts); a Start's and a check's
        # is every line of their receipt, or of their end when it came first; so is a batch or docs card's (what it filed,
        # what waits, then its hold: lib/heals.sh); so is a preset's (an export is JSON of many lines), and a suite plan's
        # apply or filing, a pattern scan's filing (a line a setting or card), or a suite reset's apply (tests-reset.js applyOf()); the ruling row keeps its last line.
        # So is a Diff Scan filing's (release-scan file: the card filed and the warnings it left out, then its hold, lib/heals.sh).
        # So is Order first's release --plain, release --benefit, its Undo's hold --released, and now (whose saved line carries --at
        # for benefit-only Undo): the engine's line, then the record (post(), parts/rules-moves.js; board-replies.js).
        # So is suite-workflow-show (the full workflow YAML preview).
        whole = (action == 'bench' and (args[:1] in (['diff'], ['run']) or args[:2] == ['arms', 'check'])) or (action == 'tests-reset' and args[:1] == ['apply']) \
            or (action == 'heals' and args[:1] in (['batch'], ['docs'])) or action in ('preset', 'suite-plan-apply', 'suite-plan-file', 'pattern-scan-file', 'release-scan-file', 'suite-workflow-show') or _patterns.is_audit_file_action(action) \
            or (action == 'release' and args[:1] in (['--plain'], ['--benefit'])) or (action == 'now' and args[:1] not in (['--undo'], ['--batch'])) or (action == 'hold' and args[:1] == ['--released'])
        answer = run.stdout.strip() if results is None and whole and run.stdout.strip() else said
        if results is None and self._merged_after(action, run):
            answer = '\n'.join([said] + run.stderr.strip().splitlines())
        # The batch sheet's card count (heals batch|docs <area> --count <id>...) changes nothing and is asked each time the
        # sheet draws new entries: it is no ruling, so it writes no row. Nor is a preset's preview (preset diff <id>),
        # asked when a preset is picked, before any Apply. Nor is a read of the record (record). Nor is suite-workflow-show.
        if (action == 'heals' and args[:1] in (['batch'], ['docs']) and args[2:3] == ['--count']) or (action == 'preset' and args[:1] == ['diff']) or action in ('record', 'suite-workflow-show'):
            return self.reply(200, answer)
        # When the host's answer was in, by this machine's clock in whole seconds rounded up. The collector on
        # this machine stamps a snapshot (updatedAt) before it reads the host, and each record the live feed's
        # snapshot of it (readAt) when that snapshot began, so one stamped at or after this time read the record after
        # the change; the Board keeps the answer until such a snapshot comes.
        answered = {'X-Answered-At': str(math.ceil(time.time()))}
        try:  # the ruling row names the Board user who did it, as /answer's does
            if via is not None:
                _control.log_ruling('Board control: ' + ' '.join([action] + args), said, user, repo=repo, via=via)
            else:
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
                    '/excerpts', '/reviews', '/diff', '/landed', '/debug', '/bench', '/part'):
            return getattr(self, path[1:])()
        if path == '/release-notes':
            return self.release_notes()
        if path in ('/me', '/users'):
            return self.users_get(path)
        if path == '/me/qr':
            return self.mfa_qr()
        if path == '/conveyor.cer':
            return self.board_cert()
        if path in ('/api/update', '/api/update/versions'):
            return self.update_get(path)
        if path == '/api/clis':
            return self.clis_get()
        if path == '/api/automations' or path.startswith('/api/automations/'):
            return _automations.handle_get(self, path)
        if path == '/api/audit-findings':
            return self.audit_findings()
        if path == '/api/audit-preview':
            return self.audit_preview()
        if path.startswith(_ghchecks.PATH):
            return self.github_checks(path.removeprefix(_ghchecks.PATH))
        if path == '/api/remote' or path.startswith('/api/remote/'):
            return _remote.handle_get(self, path)
        if path.startswith('/api/tracker/'):
            return self.tracker_get(self.path)
        if path.startswith('/api/push/'):
            return _webpush.handle_get(self, path)
        if path == '/api/connectors' or path.startswith('/api/connectors/'):
            return _connectors.handle_get(self, path)
        if path == '/api/voice/config':
            return _voice.handle_get_config(self)
        if path == '/api/terms/commands':
            return _term_state.get_quick_commands(self)
        if path == '/api/terms/history/search':
            return _term_history.handle_history_search(self)
        if path.startswith('/api/terms/') and path.endswith('/suggest'):
            return _term_suggest.handle_get_suggest(self, path)
        return super().do_GET()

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
                        run = _control.run_script(['bash', os.path.join(HERE, 'dashboard.sh'), '--history'], _base.HISTORY_LIMIT,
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
            run = _control.run_script(['bash', os.path.join(HERE, 'dashboard.sh')] + args, limit,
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
            run = _control.run_script(['bash', os.path.join(HERE, 'dashboard.sh'), '--older', repo, file], _base.OLDER_LIMIT,
                                  env=dash_env(self.directory))
        except subprocess.TimeoutExpired:
            return self.reply(502, 'the older runs did not come in %d s' % OLDER_LIMIT)
        except OSError as e:
            return self.reply(502, 'could not start dashboard.sh: %s' % e)
        if run.returncode != 0:
            return self.reply(502, (run.stderr.strip().splitlines() or ['no message'])[-1])
        Handler.send_json(self, 200, run.stdout.encode(), {'Cache-Control': 'no-store'})

    def audit_findings(self):
        if not self.authed():
            return self.reply(401, 'Log in to see audit findings.')
        required = ('repo', 'audit', 'status')
        keys = (*required, 'page', 'revision', 'q', 'condition', 'resource', 'hot', 'disputed', 'id', 'version', 'sha')
        qs, why = _tracker._parse_query(self.path, keys, required)
        if why or not _patterns.findings_query(qs):
            return self.reply(400, why or 'Invalid audit, finding or page filters.')
        route = self._tracker_host(qs['repo'])
        if not route:
            return
        host, target, engine, records = route
        script = (_base.portable_path(engine) + 'cd ' + shlex.quote(engine + '/conveyor')
                  + ' && python3 -S -m pylib.snapshot.auditpage ' + shlex.quote(records[qs['repo']]))
        err, run = _tracker.exec_host_script(host, target, script, json.dumps(qs), 30)
        if err:
            return self.reply(*err)
        if run.returncode:
            return self.reply(502, (run.stderr.strip().splitlines() or ['Cannot read audit findings.'])[-1])
        try:
            result = json.loads(run.stdout)
        except ValueError:
            return self.reply(502, 'The host returned invalid audit results.')
        if 'invalid' in result:
            return self.reply(400, result['invalid'])
        if 'error' in result:
            return self.reply(409, result['error'])
        return Handler.json_reply(self, 200, result, {'Cache-Control': 'no-store'})

    def audit_preview(self):
        user = self.authed()
        if not user:
            return self.reply(401, 'Log in to preview an audit.')
        if not _auth.is_admin(user):
            return self.reply(403, 'Only an admin can preview a code audit or commit pattern scan.')
        qs = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query, keep_blank_values=True)
        cli_action, args, why = _patterns.preview_args(qs)
        if why:
            return self.reply(400, why)
        route = self._tracker_host(qs['repo'][0])
        if not route:
            return
        host, target, engine, records = route
        err, run = _tracker.exec_host_script(host, target, _patterns.preview_script(engine, records[qs['repo'][0]], cli_action, args), None, 180)
        if err:
            return self.reply(*err)
        if run.returncode:
            msg = (run.stderr.strip().splitlines() or ['Cannot prepare audit preview.'])[-1]
            return self.reply(400 if run.returncode == 2 else 502, msg)
        try:
            result = json.loads(run.stdout)
        except ValueError:
            return self.reply(502, 'The host returned an invalid audit preview.')
        return Handler.json_reply(self, 200, result, {'Cache-Control': 'no-store'})

    def github_checks(self, what):
        """GET /api/github-checks/<what>?repo=<repo>: a read of the Rules tab's group GitHub checks, run on the project's
        host (dashboard_server_ghchecks.py). state, how far the setups are, is for every user; the others are the
        dialogs' reads of GitHub, an admin's. The answer is {"data": <the command's JSON, or its text for show>}."""
        user = self.authed()
        if not user:
            return self.reply(401, 'log in to see the GitHub checks')
        if what not in _ghchecks.READS:
            return self.send_error(404)
        if what != 'state' and not _auth.is_admin(user):
            return self.reply(403, _ghchecks.ADMIN_WHY)
        keys, limit, is_json = _ghchecks.READS[what]
        qs, why = _tracker._parse_query(self.path, ('repo', *keys), required=('repo',))
        args = None if why else _ghchecks.read_args(what, qs)
        if args is None:
            return self.reply(400, why or 'Check the workflow of the GitHub checks.')
        try:
            host, target, main, records = _control.conveyor_host()
        except ValueError as e:
            return self.reply(503, str(e))
        if qs['repo'] not in records:
            return self.reply(404, f'conveyor/host.json has no record {qs["repo"]}')
        err, run = _tracker.exec_host_script(host, target, _ghchecks.script(args, main, records[qs['repo']]), None, limit)
        if err:
            return self.reply(*err)
        if run.returncode != 0:
            return self.reply(502, (run.stderr.strip().splitlines() or [f'{host} refused it (exit {run.returncode})'])[-1])
        try:
            data = json.loads(run.stdout) if is_json else run.stdout
        except ValueError:
            return self.reply(502, f'{host} gave no JSON for the GitHub checks')
        return Handler.json_reply(self, 200, {'data': data}, {'Cache-Control': 'no-store'})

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

    def landed(self):
        """GET /landed?repo=<repo>&cards=<card id>[,<card id>...]: the details of up to 20 cards that landed today, which
        data.js does not carry past the newest: dashboard.sh --landed's JSON, read afresh on each ask (Landed Today asks
        for the rows in view)."""
        return Handler.card_read(self, '--landed', 'the card details', 'cards', _base.LANDED_CARDS)

    def debug(self):
        """GET /debug?repo=<repo>&round=<round>: one debug run of the Tests page, which data.js does not carry: each
        debugger's whole report and diff, and each Evidence line of its report compared at the run's commit and on main
        now, with main's commits past that commit (dashboard.sh --debug's JSON, read afresh on each ask: the Tests page
        asks when a file's Debug run box shows a round)."""
        return Handler.card_read(self, '--debug', 'the debug run', 'round', _base.RUN_ID)

    def card_read(self, flag, what, key='card', shape=None):
        """One card's detail from dashboard.sh <flag> <repo> <card>, for GET /donewhen, GET /excerpts, GET /reviews and
        GET /diff, one debug run's by its round (key round, of the shape RUN_ID), for GET /debug, or those of up to 20
        cards (key cards, of the shape LANDED_CARDS), for GET /landed. 400 for a repo or id
        of another shape, 502 with the reason when it gives none."""
        if not self.authed():
            return self.reply(401, 'log in to see %s' % what)
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, card = (q.get('repo') or [''])[0], (q.get(key) or [''])[0]
        if not _base.REPO.fullmatch(repo) or not (shape or _base.CARD).fullmatch(card):
            return self.reply(400, f'no repo or {key} of the shape the Board names')
        try:
            run = _control.run_script(['bash', os.path.join(HERE, 'dashboard.sh'), flag, repo, card], _base.DONEWHEN_LIMIT,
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
            run = _control.run_script(['bash', os.path.join(HERE, 'dashboard.sh'), '--shot', repo, card, file], _base.SHOT_LIMIT,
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
        updatedAt, which a --publish gives a snapshot it keeps. A tab of HOST_TABS takes no repo and gives its parts
        whole. 400 for a repo or tab of another shape, 404 for a project the parts do not hold, 503 before the feed has
        read data.js."""
        if not self.authed():
            return self.reply(401, 'log in to see the dashboard')
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        repo, tab = (q.get('repo') or [''])[0], (q.get('tab') or [''])[0]
        host = tab in _feed.HOST_TABS and not repo and 'output' not in q
        if not host and (not _base.REPO.fullmatch(repo) or tab not in _feed.PART_TABS):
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

    def do_PUT(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/terms/commands':
            return _term_state.put_quick_commands(self)
        return super().do_PUT()

    def do_PATCH(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith('/api/tracker/'):
            return self.tracker_patch(path)
        return self.send_error(404)

    def do_DELETE(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/api/automations' or path.startswith('/api/automations/'):
            return _automations.handle_delete(self, path)
        if path == '/api/remote' or path.startswith('/api/remote/'):
            return _remote.handle_delete(self, path)
        return super().do_DELETE()

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == '/control':
            return self.control()
        if path == '/answer':
            return Handler._answer(self)
        routes = {'/login': self.login, '/logout': self.logout, '/setup': self.setup_password,
                  '/restart': self.restart_collector, '/time': self.set_time, '/open-at-start': self.set_open_at_start,
                  '/release-notes': self.save_release_notes, '/api/clis/check': self.clis_check_post,
                  '/api/clis/compact': self.clis_compact_post,
                  '/api/clis/update': self.clis_update_post}
        if path in routes:
            return routes[path]()
        if path == '/machine':
            return self.control(machine=True)
        if path == '/api/automations' or path.startswith('/api/automations/'):
            return _automations.handle_post(self, path)
        if path == '/api/remote' or path.startswith('/api/remote/'):
            return _remote.handle_post(self, path)
        if path in ('/me', '/users'):
            return self.users_post(path)
        if path in ('/plugin-dismiss', '/plugin-preview', '/plugin-file'):
            return self.plugin_note(path[len('/plugin-'):])
        if path.startswith('/api/update/'):
            return self.update_post(path)
        if path.startswith('/api/tracker/'):
            return self.tracker_post(path)
        if path.startswith('/api/cards/'):
            return _feedback.handle_post(self, path)
        if path.startswith('/api/push/'):
            return _webpush.handle_post(self, path)
        if path == '/api/connectors' or path.startswith('/api/connectors/'):
            return _connectors.handle_post(self, path)
        if path == '/api/voice/config':
            return _voice.handle_post_config(self)
        if path == '/api/voice/transcribe':
            return _voice.handle_post_transcribe(self)
        if path.startswith('/api/terms/history/') and path.endswith('/resume'):
            return _term_history.handle_history_resume(self, path)
        if path.startswith('/api/terms/') and path.endswith('/handoff'):
            return _term_handoff.handle_handoff(self, path)
        return super().do_POST()  # Terms, then Plans


class _ConnectorControlSink:
    """Minimal Handler adapter so outbound connectors reuse Handler._dispatch_control without an HTTP socket."""

    def __init__(self, directory, via):
        self.directory = directory
        self.client_address = (f'connector:{via}', 0)
        self.result = (500, 'no response')

    def reply(self, code, text, _headers=None):
        self.result = (code, str(text))

    def json_reply(self, code, data, _headers=None):
        self.result = (code, json.dumps(data, separators=(',', ':')))

    def _on_host(self, host, target, action, args, undo, script):
        return Handler._on_host(self, host, target, action, args, undo, script)

    def _merged_after(self, action, run):
        return Handler._merged_after(action, run)

    def _execute_control(self, body, action, args, user, files, script, on_host, build, *, via=None):
        return Handler._execute_control(self, body, action, args, user, files, script, on_host, build, via=via)

    def _answer_picker(self, _user, _body, _question):
        return ''  # a connector's user has no terminal grant, without which a picker stays open

    def _control_reply(self, action, args, user, said, run, results, repo, *, via=None):
        return Handler._control_reply(self, action, args, user, said, run, results, repo, via=via)


def run_control(directory, body, user, *, machine=False, via=None):
    """Run one validated control body through Handler._dispatch_control and return (status, message)."""
    if not (machine_ok(body) if machine else control_ok(body)):
        return 400, 'Check the action and its arguments.'
    if not machine and (reason := Handler._admin_required(body['action'], body['args'], user)):
        return 403, reason
    sink = _ConnectorControlSink(directory, via or 'connector')
    Handler._dispatch_control(sink, body, machine, user, None, via=via)
    return sink.result
