# SPDX-License-Identifier: Apache-2.0
"""End-to-end chain tests for /terminal and the embedded /pulse dock (#3715):
Runs the real loopback TLS Board server, a real isolated conveyor-term tmux server, published /pulse files,
and the real /terminal HTML + JS scripts inside jsdom (term-chain.mjs) bridged over stdin/stdout JSON lines."""
import base64
import http.client
import json
import os
import shutil
import socket
import ssl
import subprocess
import threading
import unittest

import dashboard_handlers as dh
import term_ws_helpers as twh
from dashboard_handlers import PW, ds

try:
    import h11  # noqa: F401
    import wsproto
    import wsproto.events as ws_events
    import wsproto.utilities as ws_utils
except ImportError:
    raise SystemExit("FAIL: the Board's virtualenv lacks wsproto or h11: run /conveyor-belt:setup") from None

REAL_TMUX = shutil.which('tmux')
REAL_NODE = shutil.which('node')
TERM_CHAIN_JS = os.path.join(dh.HERE, 'term-chain.mjs')


class _WsBridgeClient:
    """Real loopback TLS + wsproto client used by term-chain.mjs to talk to /ws/term/<id>."""

    def __init__(self, port, path, *, origin, host, cookie, subprotocols, emit, conn_id):
        self.conn_id = conn_id
        self.emit = emit
        self.ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
        self.status = 0
        self.protocol = ''
        self.closed = False
        self.eof = False
        self.send_lock = threading.Lock()
        self.pending = []
        self.reader = None
        raw = socket.create_connection(('127.0.0.1', port), timeout=10.0)
        self.sock = ssl._create_unverified_context().wrap_socket(raw, server_hostname='127.0.0.1')
        self.sock.settimeout(10.0)
        try:
            self._handshake(path, origin, host, cookie, subprotocols)
        except BaseException:
            self.sock.close()
            raise
        if self.status == 101:
            self.sock.settimeout(0.5)
            self.reader = threading.Thread(target=self._read_loop, daemon=True)
            self.reader.start()

    def _handshake(self, path, origin, host, cookie, subprotocols):
        self.status, _, _, hdrs, raw_buf, _ = twh.ws_handshake(
            self.sock, self.ws, path, host=host, origin=origin, cookie=cookie,
            subprotocols=subprotocols, timeout=10.0, ws_events=ws_events,
        )
        self.protocol = hdrs.get('sec-websocket-protocol', '')
        if self.status == 101:
            self.ws.receive_data(raw_buf)
            for ev in self.ws.events():
                self.pending.append(ev)

    def _dispatch(self, ev):
        if isinstance(ev, ws_events.BytesMessage):
            self.emit({'event': 'ws', 'connId': self.conn_id, 'type': 'binary',
                       'b64': base64.b64encode(ev.data).decode('ascii')})
        elif isinstance(ev, ws_events.TextMessage):
            self.emit({'event': 'ws', 'connId': self.conn_id, 'type': 'text', 'data': ev.data})
        elif isinstance(ev, ws_events.Ping):
            with self.send_lock:
                if not self.closed:
                    try:
                        self.sock.sendall(self.ws.send(ev.response()))
                    except (OSError, ws_utils.LocalProtocolError):
                        pass
        elif isinstance(ev, ws_events.CloseConnection):
            with self.send_lock:
                self.closed = True
                self.eof = True
            self.emit({'event': 'ws', 'connId': self.conn_id, 'type': 'close',
                       'code': ev.code, 'reason': ev.reason or ''})

    def _finish_read(self):
        emit_close = False
        with self.send_lock:
            if not self.closed:
                self.closed = True
                self.eof = True
                emit_close = True
            try:
                self.sock.close()
            except OSError:
                pass
        if emit_close:
            self.emit({'event': 'ws', 'connId': self.conn_id, 'type': 'close', 'code': 1006, 'reason': ''})

    def _read_loop(self):
        try:
            for ev in self.pending:
                self._dispatch(ev)
            self.pending.clear()
            while not self.eof and not self.closed:
                try:
                    chunk = self.sock.recv(16384)
                except TimeoutError:
                    continue
                except OSError:
                    break
                if not chunk:
                    break
                try:
                    self.ws.receive_data(chunk)
                    for ev in self.ws.events():
                        self._dispatch(ev)
                except ws_utils.RemoteProtocolError:
                    break
        finally:
            self._finish_read()

    def send(self, kind, data):
        event = (ws_events.TextMessage(data=data) if kind == 'text'
                 else ws_events.BytesMessage(data=base64.b64decode(data)))
        with self.send_lock:
            if not self.closed:
                self.sock.sendall(self.ws.send(event))

    def close(self, code=1000, reason=''):
        with self.send_lock:
            if not self.closed:
                self.closed = True
                self.eof = True
                try:
                    self.sock.sendall(self.ws.send(ws_events.CloseConnection(code=code, reason=reason)))
                except (OSError, ws_utils.LocalProtocolError):
                    pass
                if self.reader is None:
                    try:
                        self.sock.close()
                    except OSError:
                        pass
            reader = self.reader
        # Join reader so it finishes closing self.sock before the caller can reuse the fd.
        if reader is not None and threading.current_thread() is not reader:
            reader.join(timeout=5.0)


class TerminalChainTests(unittest.TestCase):
    def _copy_assets(self):
        # Serve real /terminal, /pulse, and JS/CSS assets alongside published data.js.
        for name in ('terminal.html', 'terminal.css', 'terminal-browser.css', 'terminal-mobility.css', 'voice-mic.css', 'terminal.js', 'terminal-state.js', 'terminal-ws.js', 'terminal-upload.js', 'terminal-paste.js', 'terminal-pastebox.js',
                     'terminal-find.js', 'terminal-touchbar.js', 'terminal-history.js', 'terminal-ui.js', 'terminal-rail.js', 'terminal-status.js', 'terminal-chrome.js',
                     'terminal-display.js', 'terminal-context.js',
                     'terminal-research-setup.js', 'terminal-takeover.js', 'terminal-modals.js', 'terminal-pulse.js', 'terminal-page.js', 'terminal-split.js', 'terminal-exited.js', 'terminal-viewport.js', 'terminal-panes.js',
                     'terminal-pickers.js', 'terminal-history-search.js', 'terminal-handoff.js',
                     'terminal-chat-time.js', 'terminal-chat-run.js', 'terminal-chat-plan.js','terminal-chat-draw.js', 'terminal-chat-md.js', 'terminal-chat-prompt.js', 'terminal-chat-pending.js', 'terminal-chat-input.js', 'terminal-chat-composer.js', 'terminal-chat-lightbox.js', 'terminal-chat-status.js', 'terminal-chat-mode.js', 'terminal-chat-sends.js', 'terminal-chat.js',
                     'terminal-browser-input.js', 'terminal-browser-annot.js', 'terminal-browser-touch.js', 'terminal-browser.js', 'terminal-alert.js',
                     'terminal-touchselect.js',
                     'focus.js', 'app-shared.js', 'pulse.html', 'actions.json', 'icon.svg'):
            src = os.path.join(dh.VIEW, name)
            if os.path.exists(src):
                shutil.copy2(src, os.path.join(dh.OUT, name))
        os.makedirs(os.path.join(dh.OUT, 'parts'), exist_ok=True)
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-osc52.js'), os.path.join(dh.OUT, 'parts', 'ct-term-osc52.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-search.js'), os.path.join(dh.OUT, 'parts', 'ct-term-search.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-status.js'), os.path.join(dh.OUT, 'parts', 'ct-term-status.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-notify-rules.js'), os.path.join(dh.OUT, 'parts', 'ct-notify-rules.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-push.js'), os.path.join(dh.OUT, 'parts', 'ct-push.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'needs-actions.js'), os.path.join(dh.OUT, 'parts', 'needs-actions.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-links.js'), os.path.join(dh.OUT, 'parts', 'ct-term-links.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-prefs.js'), os.path.join(dh.OUT, 'parts', 'ct-term-prefs.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-webgl.js'), os.path.join(dh.OUT, 'parts', 'ct-term-webgl.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term-queue.js'), os.path.join(dh.OUT, 'parts', 'ct-term-queue.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'ct-term.js'), os.path.join(dh.OUT, 'parts', 'ct-term.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'voice-mic-rules.js'), os.path.join(dh.OUT, 'parts', 'voice-mic-rules.js'))
        shutil.copy2(os.path.join(dh.VIEW, 'parts', 'voice-mic.js'), os.path.join(dh.OUT, 'parts', 'voice-mic.js'))
        os.makedirs(os.path.join(dh.OUT, 'panels'), exist_ok=True)
        for name in ('panels/index.js', 'parts/belt-rules.js', 'parts/ct-shell-rules.js'):
            shutil.copy2(os.path.join(dh.VIEW, name), os.path.join(dh.OUT, name))
        dh.write(os.path.join(dh.OUT, 'data.js'), 'window.DASHBOARD_DATA = {"projects": []};\n')

    def setUp(self):
        dh.fresh()
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        if not REAL_NODE:
            self.skipTest('node not installed')
        self._copy_assets()
        self.srv, self.srv_thread, self.port, self.origin, self.host = twh.start_tls_server()
        self.repo_dir = os.path.join(dh.M, 'sample')
        os.makedirs(self.repo_dir, exist_ok=True)
        host_data = {'host': socket.gethostname().split('.')[0],
                     'records': [{'repo': 'sample', 'main': self.repo_dir}]}
        self.sock_dir, self.sock, self.tmux_env, saved_env = twh.start_isolated_tmux(
            self, prefix='ctc.', real_tmux=REAL_TMUX, host_data=host_data, set_socket_env=True,
        )
        self._ws_clients = {}

        def _cleanup():
            for ws in list(self._ws_clients.values()):
                ws.close()
            twh.stop_tls_server(self.srv, self.srv_thread)
            twh.stop_isolated_tmux(self.sock_dir, self.sock, self.tmux_env, saved_env, REAL_TMUX)

        self.addCleanup(_cleanup)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))

    def _https(self, method, path, body=None, *, jar, headers=None):
        conn = http.client.HTTPSConnection('127.0.0.1', self.port, timeout=10,
                                           context=ssl._create_unverified_context())
        try:
            hdrs = {'Host': self.host}
            if method == 'POST':
                hdrs['Origin'] = self.origin
            if jar:
                hdrs['Cookie'] = jar.header()
            if headers:
                for k, v in headers.items():
                    hdrs[k] = v
            payload = body.encode('utf-8') if isinstance(body, str) else body
            if payload is not None and 'Content-Type' not in {k.title() for k in hdrs}:
                hdrs['Content-Type'] = 'application/json'
            conn.request(method, path, body=payload, headers=hdrs)
            resp = conn.getresponse()
            raw = resp.read()
            jar.take(resp.msg)
            resp_hdrs = {k.lower(): v for k, v in resp.msg.items()}
            return resp.status, resp_hdrs, raw.decode('utf-8', errors='replace')
        finally:
            conn.close()

    def _login_jar(self, *, unlock=False):
        jar = dh.Jar()
        status, _, body = self._https('POST', '/login',
                                      json.dumps({'user': 'max', 'password': PW, 'trust': False, 'label': 'chain'}),
                                      jar=jar)
        self.assertEqual(status, 200, f'login failed: {status} {body!r}')
        if unlock:
            status, _, body = self._https('POST', '/api/terms/unlock', json.dumps({}), jar=jar)
            self.assertEqual(status, 200, f'unlock failed: {status} {body!r}')
        return jar

    def _create_shell(self, jar):
        status, _, body = self._https('POST', '/api/terms', json.dumps({'kind': 'shell-local', 'repo': 'sample'}), jar=jar)
        self.assertEqual(status, 201, f'create shell failed: {status} {body!r}')
        return json.loads(body)['id']

    def _handle_rpc(self, msg, *, jar, session_id, emit):
        mid, op = msg['id'], msg['op']
        if op == 'init':
            return emit({'id': mid, 'ok': True, 'origin': self.origin, 'password': PW, 'sessionId': session_id})
        if op == 'wait_for_input':
            self._agent_state(session_id, 'waiting')
            return emit({'id': mid, 'ok': True})
        if op == 'http':
            status, hdrs, body = self._https(msg['method'], msg['url'], msg.get('body'),
                                             jar=jar, headers=msg.get('headers'))
            return emit({'id': mid, 'ok': True, 'status': status, 'headers': hdrs, 'body': body})
        if op == 'ws_open':
            path = msg['url'].split(self.host, 1)[1]
            client = _WsBridgeClient(
                self.port, path, origin=self.origin, host=self.host, cookie=jar.header(),
                subprotocols=msg.get('protocols') or [], emit=emit, conn_id=msg['connId'],
            )
            self._ws_clients[msg['connId']] = client
            return emit({'id': mid, 'ok': True, 'status': client.status, 'protocol': client.protocol})
        if op == 'ws_send':
            client = self._ws_clients.get(msg['connId'])
            if client is not None:
                client.send(msg['kind'], msg['data'])
            return emit({'id': mid, 'ok': True})
        if op == 'ws_close':
            client = self._ws_clients.pop(msg['connId'], None)
            if client is not None:
                client.close(msg.get('code', 1000), msg.get('reason', ''))
            return emit({'id': mid, 'ok': True})
        if op == 'second_ticket':
            status, _, resp_body = self._https('POST', '/api/terms/ticket',
                                               json.dumps({'sessionId': msg['sessionId']}), jar=jar)
            return emit({'id': mid, 'ok': True, 'status': status, 'body': resp_body})
        return emit({'id': mid, 'ok': False, 'error': f'unknown op: {op}'})

    def _teardown_chain(self, proc):
        for client in list(self._ws_clients.values()):
            client.close()
        self._ws_clients.clear()
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)
        for pipe in (proc.stdin, proc.stdout, proc.stderr):
            if pipe is not None:
                try:
                    pipe.close()
                except BrokenPipeError:
                    # TextIOWrapper.close() re-flushes bytes left by a BrokenPipeError on emit().
                    if pipe is not proc.stdin:
                        raise

    def _agent_state(self, session_id, state):
        subprocess.run([REAL_TMUX, '-S', self.sock, 'set-option', '-t', f'={session_id}:',
                        '@conveyor_agent_state', state], env=self.tmux_env, check=True, timeout=5)

    def _run_chain(self, scenario, *, unlock=True):
        setup_jar = self._login_jar(unlock=True)
        session_id = self._create_shell(setup_jar)
        if scenario in ('rail_wait', 'board_wait'):
            self._agent_state(session_id, 'waiting' if scenario == 'rail_wait' else 'working')
        jar = setup_jar if unlock else self._login_jar(unlock=False)

        proc = subprocess.Popen(
            [REAL_NODE, TERM_CHAIN_JS, scenario],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        out_lock = threading.Lock()
        stdin_open = True

        def emit(obj):
            nonlocal stdin_open
            with out_lock:
                if stdin_open and proc.poll() is None and proc.stdin is not None:
                    try:
                        proc.stdin.write(json.dumps(obj) + '\n')
                        proc.stdin.flush()
                    except BrokenPipeError:
                        # A broken write leaves bytes in TextIOWrapper's buffer; stop further writes.
                        stdin_open = False

        try:
            assert proc.stdout is not None
            for line in proc.stdout:
                if line.strip():
                    self._handle_rpc(json.loads(line), jar=jar, session_id=session_id, emit=emit)
            stderr = proc.stderr.read() if proc.stderr is not None else ''
            rc = proc.wait(timeout=30)
            self.assertEqual(rc, 0, f'term-chain {scenario} failed (rc={rc}):\n{stderr}')
        finally:
            with out_lock:
                stdin_open = False
            self._teardown_chain(proc)

    def test_chain_rail_wait(self):
        # Only the real GET shows whether the tmux option reaches the rail marker and CLI subtitle.
        self._run_chain('rail_wait')

    def test_chain_board_wait(self):
        # The lightweight GET must carry the same session from tmux to the Board badge and alert.
        self._run_chain('board_wait')

    def test_chain_capability_unlock_and_sessions(self):
        # Bug: POST /api/terms/unlock or GET /api/terms failing to transition /terminal from locked to unlocked rail/tabs.
        # Real TLS/tmux: a direct unit test cannot verify pp_term cookie issuance, live tmux listing, and /terminal DOM together.
        self._run_chain('capability_unlock_and_sessions', unlock=False)

    def test_chain_websocket_stream_into_xterm(self):
        # Bug: subprotocol ticket handoff, wsproto PTY bridge, or ct-term.js write queue dropping tmux bytes before xterm.js.
        # Real TLS/tmux: a direct check cannot show real wsproto upgrade headers, tmux PTY output, and ct-term.js framing together.
        self._run_chain('websocket_stream_into_xterm')

    def test_chain_history_snapshot_and_alternate_on(self):
        # Bug: GET /api/terms/<id>/history dropping plain-text scrollback or failing to surface alternate_on notice in UI.
        # Real TLS/tmux: only a live tmux pane produces real scrollback history and #{alternate_on} transitions for capture-pane.
        self._run_chain('history_snapshot_and_alternate_on')

    def test_chain_multi_window_concurrent_attach(self):
        # Bug: second window refused with 409 already_attached, takeover banner shown, or closing window 2 dropping window 1.
        # Real TLS/tmux: verifies two live WebSocket clients attach to one tmux session and close independently.
        self._run_chain('multi_window_concurrent_attach')

    def test_chain_pulse_dock_alongside_live_terminal(self):
        # Bug: embedded /pulse dock breaking live terminal I/O, sandboxing iframe, or opening a duplicate /events stream.
        # Real TLS/tmux: verifies live PTY I/O keeps streaming while the real /pulse route is served alongside the open socket.
        self._run_chain('pulse_dock_alongside_live_terminal')


if __name__ == '__main__':
    unittest.main()
