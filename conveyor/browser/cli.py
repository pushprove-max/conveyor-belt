# SPDX-License-Identifier: Apache-2.0
"""CLI client for the per-terminal browser daemon (invoked via bin/cb-browser)."""
from __future__ import annotations

import http.client
import json
import os
import shutil
import socket
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

if __package__:
    from . import browserd as _browserd
else:
    import browserd as _browserd

API_HEADER_NAME = 'X-Conveyor-Browser'
API_HEADER_VALUE = '1'


class UnixHTTPConnection(http.client.HTTPConnection):
    """HTTPConnection over a Unix domain socket."""

    def __init__(self, socket_path: str, timeout: float = 10.0) -> None:
        super().__init__('localhost', timeout=timeout)
        self._socket_path = socket_path

    def connect(self) -> None:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(self.timeout)
        sock.connect(self._socket_path)
        self.sock = sock


def _control_get(sock_path: Path, path: str) -> tuple[int, dict[str, Any]]:
    conn = UnixHTTPConnection(str(sock_path), timeout=5.0)
    try:
        conn.request('GET', path, headers={API_HEADER_NAME: API_HEADER_VALUE})
        resp = conn.getresponse()
        raw = resp.read()
        data = json.loads(raw.decode('utf-8')) if raw else {}
        return resp.status, data if isinstance(data, dict) else {'data': data}
    finally:
        conn.close()


def _tmux_session_for_pane(
    pane: str,
    env: Mapping[str, str],
    tmux_runner: Callable[[list[str]], subprocess.CompletedProcess] | None = None,
) -> str | None:
    sock = env.get('CONVEYOR_TERM_SOCKET', '').strip()
    if not sock:
        tmux_env = env.get('TMUX', '').strip()
        if tmux_env:
            sock = tmux_env.split(',', 1)[0].strip()
    args = ['-N', '-S', sock] if sock else []
    args.extend(['display-message', '-p', '-t', pane, '#{session_name}'])
    if tmux_runner is not None:
        res = tmux_runner(args)
    else:
        tmux_bin = shutil.which('tmux')
        if not tmux_bin:
            return None
        res = subprocess.run([tmux_bin, *args], capture_output=True, text=True, timeout=5, check=False)
    if res.returncode != 0:
        return None
    sid = (res.stdout or '').strip().splitlines()
    return sid[0].strip() if sid and sid[0].strip() else None


def resolve_endpoint(
    env: Mapping[str, str] | None = None,
    *,
    control_sock: Path | None = None,
    tmux_runner: Callable[[list[str]], subprocess.CompletedProcess] | None = None,
) -> str:
    """Resolve the terminal browser HTTP endpoint from CB_BROWSER_URL or TMUX_PANE lookup."""
    e = os.environ if env is None else env
    direct = e.get('CB_BROWSER_URL', '').strip()
    if direct:
        return direct.rstrip('/')
    pane = e.get('TMUX_PANE', '').strip()
    if pane:
        sock = control_sock or _browserd.default_control_socket(dict(e))
        sid = _tmux_session_for_pane(pane, e, tmux_runner=tmux_runner)
        if not sock.exists():
            raise RuntimeError(f'browser daemon socket not found at {sock}; start conveyor-term or set CB_BROWSER_URL')
        query = urllib.parse.urlencode({'sessionId': sid} if sid else {'pane': pane})
        status, data = _control_get(sock, f'/resolve?{query}')
        if status == 200 and data.get('cdpUrl'):
            return str(data['cdpUrl']).rstrip('/')
        if sid:
            status2, data2 = _control_get(sock, f'/resolve?{urllib.parse.urlencode({"pane": pane})}')
            if status2 == 200 and data2.get('cdpUrl'):
                return str(data2['cdpUrl']).rstrip('/')
        raise RuntimeError(data.get('error') or f'no browser reservation for pane {pane}')
    raise RuntimeError('CB_BROWSER_URL is not set and TMUX_PANE is absent; run inside a Conveyor terminal or set CB_BROWSER_URL')


def _http_call(
    base_url: str,
    method: str,
    path: str,
    payload: dict[str, Any] | None = None,
    *,
    raw_bytes: bool = False,
    timeout: float = 30.0,
) -> tuple[int, Any]:
    url = f'{base_url}{path}'
    headers = {API_HEADER_NAME: API_HEADER_VALUE}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode('utf-8')
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read()
            if raw_bytes:
                return resp.status, body
            return resp.status, json.loads(body.decode('utf-8')) if body else {}
    except urllib.error.HTTPError as exc:
        with exc:
            body = exc.read()
        try:
            return exc.code, json.loads(body.decode('utf-8')) if body else {}
        except ValueError:
            return exc.code, {'error': body.decode('utf-8', errors='replace')}


def _print_err(msg: str, out: Any) -> int:
    print(f'cb-browser: {msg}', file=out)
    return 1


def _parse_flag(args: list[str], flag: str) -> tuple[bool, list[str]]:
    if flag in args:
        rest = [a for a in args if a != flag]
        return True, rest
    return False, list(args)


def _parse_opt(args: list[str], opt: str) -> tuple[str | None, list[str]]:
    out: list[str] = []
    val: str | None = None
    i = 0
    while i < len(args):
        if args[i] == opt and i + 1 < len(args):
            val = args[i + 1]
            i += 2
            continue
        out.append(args[i])
        i += 1
    return val, out


def _usage() -> str:
    return (
        'usage: cb-browser <command> [args...]\n'
        'commands: open [--fresh] <url>, new [url], tabs [--json], tab <id|idx>, close [id|idx], '
        'watch <path> [--interval-ms n] [--no-preserve-scroll], unwatch [--all|<id>], watches [--json], '
        'back, forward, reload, snapshot [--json], click <target>, fill <target> <value>, '
        'type <text> [--target <t>], press <key>, select <target> <value>, '
        'scroll <up|down|left|right> [amount], wait [--selector s|--text t|--ref r|--ms n] [--timeout ms], '
        'dialog accept|dismiss [text], eval <js>, console [--limit n] [--since s] [--clear] [--json], '
        'network [--limit n] [--since s] [--clear] [--json], screenshot [path] [--full-page], '
        'downloads [--json], clear, close-browser, cdp-url [--ws], status [--json], quit'
    )


def main(
    argv: list[str] | None = None,
    *,
    env: Mapping[str, str] | None = None,
    stdout: Any = None,
    stderr: Any = None,
    control_sock: Path | None = None,
    tmux_runner: Callable[[list[str]], subprocess.CompletedProcess] | None = None,
) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    out = sys.stdout if stdout is None else stdout
    err = sys.stderr if stderr is None else stderr
    if not args or args[0] in ('-h', '--help', 'help'):
        print(_usage(), file=out)
        return 0 if args else 2
    cmd = args[0]
    rest = args[1:]

    try:
        base_url = resolve_endpoint(env, control_sock=control_sock, tmux_runner=tmux_runner)
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as exc:
        return _print_err(str(exc), err)

    try:
        if cmd == 'open':
            fresh, rest = _parse_flag(rest, '--fresh')
            if not rest:
                return _print_err('open requires a URL', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/open', {'url': rest[0], 'fresh': fresh})
        elif cmd == 'watch':
            skip, rest = _parse_flag(rest, '--no-preserve-scroll')
            interval, rest = _parse_opt(rest, '--interval-ms')
            if len(rest) != 1 or not rest[0] or rest[0].startswith('--'):
                return _print_err('watch requires a path and valid options', err)
            payload = {'path': os.path.abspath(os.path.expanduser(rest[0])), 'preserveScroll': not skip}
            if interval is not None:
                payload['intervalMs'] = int(interval)
            status, data = _http_call(base_url, 'POST', '/cb/v1/watch', payload)
        elif cmd == 'unwatch':
            all_tabs, rest = _parse_flag(rest, '--all')
            if len(rest) > 1 or (rest and (all_tabs or rest[0].startswith('--'))):
                return _print_err('usage: unwatch [--all|<id>]', err)
            payload = {'all': True} if all_tabs else {'targetId': rest[0]} if rest else {}
            status, data = _http_call(base_url, 'POST', '/cb/v1/unwatch', payload)
        elif cmd == 'watches':
            as_json, rest = _parse_flag(rest, '--json')
            if rest:
                return _print_err('usage: watches [--json]', err)
            status, data = _http_call(base_url, 'GET', '/cb/v1/watch')
            if status == 200 and not as_json:
                if not data['watches']:
                    print('no active watches', file=out)
                for w in data['watches']:
                    print(f'{w["targetId"]} {w["path"]} (interval={w["intervalMs"]}ms reloads={w["reloads"]})', file=out)
                return 0
        elif cmd == 'new':
            url = rest[0] if rest else 'about:blank'
            status, data = _http_call(base_url, 'POST', '/cb/v1/new', {'url': url})
        elif cmd == 'tabs':
            as_json, _ = _parse_flag(rest, '--json')
            status, data = _http_call(base_url, 'GET', '/cb/v1/tabs')
            if status == 200 and not as_json:
                for t in data.get('tabs', []):
                    mark = '*' if t.get('active') else ' '
                    opener = f' (opener={t["openerId"]})' if t.get('openerId') else ''
                    print(f'{mark} [{t["index"]}] {t["targetId"]} {t.get("url","")}{opener}', file=out)
                return 0
        elif cmd == 'tab':
            if not rest:
                return _print_err('tab requires an index or target id', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/tab', {'target': rest[0]})
        elif cmd == 'close':
            payload = {'target': rest[0]} if rest else {}
            status, data = _http_call(base_url, 'POST', '/cb/v1/close', payload)
        elif cmd == 'back':
            status, data = _http_call(base_url, 'POST', '/cb/v1/back', {})
        elif cmd == 'forward':
            status, data = _http_call(base_url, 'POST', '/cb/v1/forward', {})
        elif cmd == 'reload':
            status, data = _http_call(base_url, 'POST', '/cb/v1/reload', {})
        elif cmd == 'snapshot':
            as_json, _ = _parse_flag(rest, '--json')
            status, data = _http_call(base_url, 'POST', '/cb/v1/snapshot', {})
            if status == 200 and not as_json:
                print(data.get('text', ''), file=out)
                return 0
        elif cmd == 'click':
            if not rest:
                return _print_err('click requires a ref or selector', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/click', {'target': rest[0]})
        elif cmd == 'fill':
            if len(rest) < 2:
                return _print_err('fill requires <target> <value>', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/fill', {'target': rest[0], 'value': rest[1]})
        elif cmd == 'type':
            target, rest = _parse_opt(rest, '--target')
            if not rest:
                return _print_err('type requires text', err)
            payload = {'text': ' '.join(rest)}
            if target:
                payload['target'] = target
            status, data = _http_call(base_url, 'POST', '/cb/v1/type', payload)
        elif cmd == 'press':
            if not rest:
                return _print_err('press requires a key name', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/press', {'key': rest[0]})
        elif cmd == 'select':
            if len(rest) < 2:
                return _print_err('select requires <target> <value>', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/select', {'target': rest[0], 'value': rest[1]})
        elif cmd == 'scroll':
            direction = rest[0] if rest else 'down'
            amount = int(rest[1]) if len(rest) > 1 else 500
            status, data = _http_call(base_url, 'POST', '/cb/v1/scroll', {'direction': direction, 'amount': amount})
        elif cmd == 'wait':
            selector, rest = _parse_opt(rest, '--selector')
            text, rest = _parse_opt(rest, '--text')
            ref, rest = _parse_opt(rest, '--ref')
            ms_s, rest = _parse_opt(rest, '--ms')
            timeout_s, rest = _parse_opt(rest, '--timeout')
            payload = {}
            if selector is not None:
                payload['selector'] = selector
            if text is not None:
                payload['text'] = text
            if ref is not None:
                payload['ref'] = ref
            if ms_s is not None:
                payload['ms'] = int(ms_s)
            if timeout_s is not None:
                payload['timeoutMs'] = int(timeout_s)
            status, data = _http_call(base_url, 'POST', '/cb/v1/wait', payload)
        elif cmd == 'dialog':
            if not rest or rest[0] not in ('accept', 'dismiss'):
                return _print_err('dialog requires accept or dismiss', err)
            payload = {'action': rest[0]}
            if len(rest) > 1:
                payload['text'] = rest[1]
            status, data = _http_call(base_url, 'POST', '/cb/v1/dialog', payload)
        elif cmd == 'eval':
            if not rest:
                return _print_err('eval requires a JavaScript expression', err)
            status, data = _http_call(base_url, 'POST', '/cb/v1/eval', {'expression': ' '.join(rest)})
        elif cmd in ('console', 'network'):
            as_json, rest = _parse_flag(rest, '--json')
            clear, rest = _parse_flag(rest, '--clear')
            limit_s, rest = _parse_opt(rest, '--limit')
            since_s, rest = _parse_opt(rest, '--since')
            params: dict[str, str] = {}
            if limit_s is not None:
                params['limit'] = limit_s
            if since_s is not None:
                params['since'] = since_s
            if clear:
                params['clear'] = '1'
            qs = f'?{urllib.parse.urlencode(params)}' if params else ''
            status, data = _http_call(base_url, 'GET', f'/cb/v1/{cmd}{qs}')
            if status == 200 and not as_json:
                for entry in data.get('entries', []):
                    if cmd == 'console':
                        print(f'[{entry.get("seq")}] {entry.get("level","log")}: {entry.get("text","")}', file=out)
                    else:
                        print(f'[{entry.get("seq")}] {entry.get("method","GET")} {entry.get("status","-")} {entry.get("url","")}', file=out)
                return 0
        elif cmd == 'screenshot':
            full_page, rest = _parse_flag(rest, '--full-page')
            dest = Path(rest[0]) if rest else Path('screenshot.png')
            status, body = _http_call(base_url, 'POST', '/cb/v1/screenshot', {'fullPage': full_page}, raw_bytes=True)
            if status == 200:
                dest.write_bytes(body)
                print(str(dest), file=out)
                return 0
            if isinstance(body, (bytes, bytearray)):
                try:
                    data = json.loads(body.decode('utf-8', errors='replace')) if body else {'error': 'screenshot failed'}
                except ValueError:
                    data = {'error': body.decode('utf-8', errors='replace')}
            elif isinstance(body, dict):
                data = body
            else:
                data = {'error': 'screenshot failed'}
        elif cmd == 'downloads':
            as_json, _ = _parse_flag(rest, '--json')
            status, data = _http_call(base_url, 'GET', '/cb/v1/downloads')
            if status == 200 and not as_json:
                for d in data.get('entries', []):
                    print(f'{d.get("state","?")} {d.get("suggestedFilename","")} {d.get("url","")}', file=out)
                return 0
        elif cmd == 'clear':
            status, data = _http_call(base_url, 'POST', '/cb/v1/clear', {})
        elif cmd == 'close-browser':
            status, data = _http_call(base_url, 'POST', '/cb/v1/browser/close', {})
        elif cmd == 'cdp-url':
            want_ws, _ = _parse_flag(rest, '--ws')
            qs = '?ws=1' if want_ws else ''
            status, data = _http_call(base_url, 'GET', f'/cb/v1/cdp-url{qs}')
            if status == 200:
                print(data.get('url', ''), file=out)
                return 0
        elif cmd == 'status':
            as_json, _ = _parse_flag(rest, '--json')
            status, data = _http_call(base_url, 'GET', '/cb/v1/status')
            if status == 200 and not as_json:
                print(
                    f'{data.get("sessionId","?")} {data.get("cdpUrl","")} '
                    f'running={data.get("running")} profile="{data.get("profileLabel","")}" '
                    f'tabs={data.get("tabCount",0)}',
                    file=out,
                )
                return 0
        elif cmd == 'quit':
            status, data = _http_call(base_url, 'POST', '/cb/v1/quit', {})
        else:
            return _print_err(f'unknown command: {cmd}\n{_usage()}', err)
    except (OSError, RuntimeError, ValueError, TimeoutError, urllib.error.URLError, http.client.HTTPException) as exc:
        return _print_err(str(exc), err)

    if status >= 400:
        msg = data.get('error') if isinstance(data, dict) else str(data)
        hint = data.get('hint') if isinstance(data, dict) else ''
        full = f'{msg} ({hint})' if hint else str(msg)
        return _print_err(full, err)
    print(json.dumps(data, indent=2), file=out)
    return 0


if __name__ == '__main__':
    sys.exit(main())
