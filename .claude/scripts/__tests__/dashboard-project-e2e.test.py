# SPDX-License-Identifier: Apache-2.0
"""End-to-end tests for all five project-wizard flows and five data chains (#3965 slice 4).

Starts the real Board server (dashboard_server.py) and real engine (conveyor/conveyor.sh) in an
isolated temporary home directory. Stubs cover GitHub, the tracker host, systemctl, agy,
and the tools that samplemake puts on PATH, including claude. Verifies:
- All five flows (existing folder, existing address, new on GitHub, new in empty repository, new on
  this machine only), asserting each new project appears in the Board's project list (GET /data.js).
- All five Chain items end to end from writer to what the page is given:
  1. POST /api/projects/inspect project questions with detected answers.
  2. POST /api/projects/test connection result or failed check and reason.
  3. conveyor.sh project add read by GET /api/projects/job showing each step done.
  4. GET /api/projects/options for the empty starter.
  5. GET /api/projects/options GitHub sign-in state (account name when signed in, signedIn false when
     signed out so the page shows the `conveyor login gh` sign-in command).
- The machine-only flow makes zero calls to the stand-in GitHub host.
"""
import contextlib
import fcntl
import http.client
import json
import os
import shlex
import shutil
import socket
import ssl
import subprocess
import sys
import threading
import time
import unittest
import urllib.parse

from fixture_dir import fixture_dir

try:
    import cryptography  # noqa: F401
    import pyotp  # noqa: F401
    import segno  # noqa: F401
except ImportError:
    _venv = os.path.join(
        os.environ.get('XDG_DATA_HOME') or os.path.expanduser('~/.local/share'),
        'conveyor', 'board-venv', 'bin', 'python3',
    )
    if os.environ.get('CONVEYOR_E2E_VENV') or not os.access(_venv, os.X_OK):
        sys.exit(f'FAIL: Board virtualenv {_venv} lacks pyotp, segno or cryptography')
    os.environ['CONVEYOR_E2E_VENV'] = _venv
    os.execv(_venv, [_venv] + sys.argv)

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(SCRIPTS))
ENGINE_SH = os.path.join(ROOT, 'conveyor', 'conveyor.sh')
DASHBOARD_SH = os.path.join(SCRIPTS, 'dashboard.sh')
SERVER_PY = os.path.join(SCRIPTS, 'dashboard_server.py')

ADMIN_USER = 'admin'
ADMIN_PW = 'correct horse battery'
GH_OWNER = 'octo-e2e'
AZDO_TOKEN = 'azdo_e2e_secret_tok_987654'
BAD_TOKEN = 'azdo_e2e_bad_tok_112233'
COMMON_SETUP_ARGS = [
    '--owner', 'Dana', '--product', 'src/', '--test', 'node --test',
    '--file-command', 'yes', '--fast-lane', 'no', '--research-lane', 'no',
    '--spine', 'no', '--survey', 'no', '--pin',
]

def _write_exec(path, text):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
    os.chmod(path, 0o755)


def _git(*args, cwd=None, env=None):
    res = subprocess.run(
        ['git', *args], cwd=cwd, env=env, capture_output=True, text=True, check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f'git {args} failed ({res.returncode}): {res.stderr.strip()}')
    return res.stdout.strip()


def _run_engine_helper(body, *args, env=None):
    preamble = (
        'set -euo pipefail; '
        'SRC=$1; shift; '
        'fail() { printf "e2e helper: %s\\n" "$*" >&2; exit 1; }; '
        '. "$SRC/tests/helpers/projectadd.sh" && . "$SRC/tests/helpers/projectcreate.sh"; '
    )
    res = subprocess.run(
        ['bash', '-c', preamble + body, 'bash', os.path.join(ROOT, 'conveyor'), *args],
        env=env, capture_output=True, text=True, check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f'engine helper failed ({res.returncode}): {res.stderr.strip()}\n{res.stdout.strip()}')
    return res.stdout


def _setup_shared_stubs(bin_dir, gh_bin, g_dir, gh_state, url_map_file, real_git, env):
    os.makedirs(gh_bin, exist_ok=True)
    os.makedirs(os.path.join(gh_state, 'repos'), exist_ok=True)
    helper_env = dict(env, G=g_dir, AT='@')
    tpl_dir = os.path.dirname(g_dir)
    _run_engine_helper(
        'AT=@ samplemake "$1" && '
        'printf \'[{"tagName":"v1.0.0","isDraft":false,"isPrerelease":false}]\\n\' > "$2/releases" && '
        'printf \'[{"number":3,"state":"open"}]\\n\' > "$2/issues" && '
        'pc_write_github_stub "$3" "$4"',
        tpl_dir, g_dir, gh_bin, gh_state, env=helper_env,
    )
    # stub: toggle STUB_GH_SIGNED_IN from a file and delegate to pc_write_github_stub's gh script.
    _write_exec(os.path.join(bin_dir, 'gh'), f'''#!/usr/bin/env bash
ST_DIR={shlex.quote(gh_state)}
if [ -f "$ST_DIR/signed-out" ]; then export STUB_GH_SIGNED_IN=0; else export STUB_GH_SIGNED_IN=1; fi
export STUB_GH_OWNER={shlex.quote(GH_OWNER)}
exec {shlex.quote(os.path.join(gh_bin, 'gh'))} "$@"
''')
    # stub: fail systemctl --user show-environment so tests use p_execsid instead of the host user bus (matches projectadd.sh).
    _write_exec(os.path.join(bin_dir, 'systemctl'), f'''#!/usr/bin/env bash
case "$*" in "--user show-environment"*) exit 1 ;; esac
exec {shlex.quote(os.path.join(g_dir, 'systemctl'))} "$@"
''')
    # stub: shadow any host agy CLI so doctor's agysignin() never invokes a live model or hangs waiting on the host keyring.
    _write_exec(os.path.join(bin_dir, 'agy'), '''#!/usr/bin/env bash
printf '%s\\n' '{"event":"result","result":{"status":"SUCCESS","response":"OK","num_turns":1}}'
''')
    # stub: go, the test command of the Go sample, which doctor looks for on the PATH; the host can lack it.
    _write_exec(os.path.join(bin_dir, 'go'), '#!/bin/sh\n')
    # stub: log github.com git calls to git-gh.log, serve url-map.json tracker repos, and delegate the rest to pc_write_github_git_stub.
    _write_exec(os.path.join(bin_dir, 'git'), f'''#!/usr/bin/env bash
ST_DIR={shlex.quote(gh_state)}
MAP_FILE={shlex.quote(url_map_file)}
REAL_GIT={shlex.quote(real_git)}
GH_GIT={shlex.quote(os.path.join(gh_bin, 'git'))}
args=("$@")
dir=''
subcmd=''
for ((i = 0; i < ${{#args[@]}}; i++)); do
  case "${{args[i]}}" in
    -c) ((i++)) ;;
    -C) dir=${{args[i+1]}}; ((i++)) ;;
    -*) ;;
    *) subcmd=${{args[i]}}; break ;;
  esac
done
if [[ " $* " == *github.com* ]]; then
  printf 'args=%s\\n' "$*" >> "$ST_DIR/git-gh.log"
elif [[ $subcmd == push || $subcmd == fetch || $subcmd == pull || $subcmd == ls-remote ]]; then
  chk_dir=${{dir:-.}}
  origin_url=$("$REAL_GIT" -C "$chk_dir" remote get-url origin 2>/dev/null || :)
  if [[ $origin_url == *github.com* ]]; then
    printf 'origin=%s args=%s\\n' "$origin_url" "$*" >> "$ST_DIR/git-gh.log"
  fi
fi
lookup_mapped() {{
  [ -f "$MAP_FILE" ] || return 1
  local mapped
  mapped=$(jq -r --arg u "$1" '.[$u] // empty' "$MAP_FILE" 2>/dev/null || :)
  [ -n "$mapped" ] || return 1
  printf '%s\\n' "$mapped"
}}
# origin_url is set only for a git call to the remote. _map_remote() wrote the pa_write_git_stub git of each mapped one.
if bare=$(lookup_mapped "${{origin_url:-}}"); then
  exec "$bare.bin/git" "$@"
elif [ "$subcmd" = ls-remote ]; then
  url=${{args[${{#args[@]}}-1]}}
  if [[ $url == refs/tags/* ]]; then
    exec "$ST_DIR/release-bin/git" "$@"
  fi
  if bare=$(lookup_mapped "$url"); then
    [ -d "$bare" ] || {{ echo "fatal: repository '$url' not found" >&2; exit 128; }}
    exec "$REAL_GIT" ls-remote -- "$bare"
  fi
elif [ "$subcmd" = clone ]; then
  url=${{args[${{#args[@]}}-2]}}
  dst=${{args[${{#args[@]}}-1]}}
  if bare=$(lookup_mapped "$url"); then
    [ -d "$bare" ] || {{ echo "fatal: repository '$url' not found" >&2; exit 128; }}
    "$REAL_GIT" clone -q --no-hardlinks -- "$bare" "$dst" || exit $?
    "$REAL_GIT" -C "$dst" remote set-url origin "$url" || exit $?
    exit 0
  fi
fi
if [[ -x "$ST_DIR/git" && ( $subcmd == ls-remote || $subcmd == push ) ]]; then
  exec "$ST_DIR/git" "$@"
fi
exec "$GH_GIT" "$@"
''')


def _stop_proc(proc):
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=5)
    if proc.stderr and not proc.stderr.closed:
        proc.stderr.close()


def _stop_server_tree(proc):
    # The server builds each project's Self-heals in a session of its own (dashboard.sh --part). Stopping only the
    # server leaves those builds writing into the fixture while it is deleted.
    try:
        if proc.poll() is None:
            # run.sh reads settings that only conveyor.sh sets, so it cannot load under set -u.
            _run_engine_helper('set +u; HERE=$SRC; . "$HERE/lib/run.sh"; kill -KILL $(freeze "$1")', str(proc.pid))
            proc.wait(timeout=5)
    finally:
        _stop_proc(proc)


def _start_azdo_server(top_dir, token):
    azdo_script = os.path.join(top_dir, 'azdo.py')
    port_fifo = os.path.join(top_dir, 'az.fifo')
    tok_file = os.path.join(top_dir, 'az.tok')
    _run_engine_helper('pa_write_azdo_server "$1"', azdo_script)
    with contextlib.suppress(FileNotFoundError):
        os.remove(port_fifo)
    os.mkfifo(port_fifo)
    fd = os.open(tok_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        f.write(token + '\n')
    proc = subprocess.Popen(
        [sys.executable, azdo_script, port_fifo, tok_file],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )
    port_box = []

    def _read_port():
        with open(port_fifo, encoding='utf-8') as pf:
            port_box.append(pf.readline().strip())

    try:
        reader = threading.Thread(target=_read_port, daemon=True)
        reader.start()
        reader.join(timeout=10.0)
        with contextlib.suppress(FileNotFoundError):
            os.remove(port_fifo)
        if not port_box or not port_box[0]:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5)
            err = proc.stderr.read().decode('utf-8', 'replace') if proc.stderr else ''
            raise RuntimeError(f'azdo stand-in did not report port (rc={proc.poll()}): {err}')
        return proc, int(port_box[0])
    except BaseException:
        _stop_proc(proc)
        raise


def _pick_free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def _parse_data_js(raw):
    text = raw.decode('utf-8')
    prefix = 'window.DASH = '
    if not text.startswith(prefix):
        raise AssertionError(f'data.js missing window.DASH prefix: {text[:120]!r}')
    body = text[len(prefix):].rstrip().removesuffix(';')
    return json.loads(body)


def _create_admin_and_cert(env):
    r = subprocess.run(
        [sys.executable, SERVER_PY, 'make-cert'],
        env=env, capture_output=True, text=True, check=False,
    )
    if r.returncode != 0:
        raise RuntimeError(f'make-cert failed: {r.stderr}')
    code = (
        f'import sys; sys.path.insert(0, {SCRIPTS!r}); '
        'import dashboard_server_auth as auth; '
        f'auth.ask = lambda _p: {ADMIN_PW!r}; '
        f'auth.cli_add_user({ADMIN_USER!r}, True)'
    )
    r = subprocess.run(
        [sys.executable, '-c', code],
        env=env, capture_output=True, text=True, check=False,
    )
    if r.returncode != 0:
        raise RuntimeError(f'add-user failed: {r.stderr}')


class ProjectWizardE2ETests(unittest.TestCase):
    @classmethod
    def _init_paths(cls):
        cls.top = fixture_dir(cls.addClassCleanup, 'conveyor-proj-e2e.')
        cls.home = os.path.join(cls.top, 'home')
        cls.cfg = os.path.join(cls.top, 'config')
        cls.data = os.path.join(cls.top, 'data')
        cls.run_dir = os.path.join(cls.top, 'run')
        cls.out = os.path.join(cls.top, 'out')
        cls.bin = os.path.join(cls.top, 'bin')
        cls.gh_bin = os.path.join(cls.top, 'gh-bin')
        cls.sample_tpl = os.path.join(cls.top, 'sample-tpl')
        cls.g_dir = os.path.join(cls.sample_tpl, 'gh')
        cls.claude_dir = os.path.join(cls.top, 'claude')
        # Dedicated credential-only dir: on Linux, doctor refuses any other Codex login home (cxreviewready()).
        cls.codex_auth = os.path.join(cls.top, 'codex-auth')
        cls.gh_state = os.path.join(cls.top, 'gh-state')
        cls.url_map_file = os.path.join(cls.top, 'url-map.json')
        cls.repos_dir = os.path.join(cls.top, 'repos')
        cls.auth = os.path.join(cls.top, 'rulings', 'dashboard-auth.json')
        cls.rulings = os.path.join(cls.top, 'rulings', 'conveyor.jsonl')
        cls.term_sock = os.path.join(cls.run_dir, 't.sock')
        if len(os.fsencode(cls.term_sock)) >= 104:
            cls.term_sock = os.path.join(fixture_dir(cls.addClassCleanup, 'ct-', 96), 't.sock')
        for d in (
            cls.home, os.path.join(cls.cfg, 'conveyor'), os.path.join(cls.data, 'conveyor'),
            cls.run_dir, cls.out, cls.bin, os.path.join(cls.claude_dir, 'plugins'),
            os.path.join(cls.gh_state, 'repos'), cls.repos_dir, os.path.dirname(cls.auth),
            cls.codex_auth,
        ):
            os.makedirs(d, mode=0o700, exist_ok=True)

    @classmethod
    def _preinstall_engine(cls):
        head_sha = _git('-C', ROOT, 'rev-parse', 'HEAD', env=cls.env)
        ver_dir = os.path.join(cls.data, 'conveyor', 'versions', head_sha)
        os.makedirs(os.path.dirname(ver_dir), exist_ok=True)
        # The wizard follows releases. Serve the same preinstalled commit for pinned and unpinned setup.
        release_bin = os.path.join(cls.gh_state, 'release-bin')
        os.makedirs(release_bin)
        _run_engine_helper('pa_write_git_stub "$1" "" "" ""', release_bin)
        shutil.copy2(os.path.join(release_bin, 'ssh'), cls.bin)
        cls.env['PA_RELEASE_SHA'] = head_sha
        _git('clone', '-q', '--shared', '--no-checkout', ROOT, ver_dir, env=cls.env)
        _git('-C', ver_dir, 'remote', 'set-url', 'origin', 'https://github.com/example/conveyor-belt.git', env=cls.env)
        _git('--no-replace-objects', '-C', ver_dir, '-c', 'advice.detachedHead=false', 'checkout', '-q', '--detach', head_sha, env=cls.env)
        # Make the seeded version read-only to match install() (conveyor/lib/install.sh).
        for root, dirs, files in os.walk(ver_dir):
            for name in files:
                p = os.path.join(root, name)
                if not os.path.islink(p):
                    os.chmod(p, os.stat(p).st_mode & ~0o222)
            for name in dirs:
                p = os.path.join(root, name)
                if not os.path.islink(p):
                    os.chmod(p, os.stat(p).st_mode & ~0o222)
        os.chmod(ver_dir, os.stat(ver_dir).st_mode & ~0o222)

    @classmethod
    def _init_env_and_seed(cls):
        real_git = shutil.which('git')
        _setup_shared_stubs(cls.bin, cls.gh_bin, cls.g_dir, cls.gh_state, cls.url_map_file, real_git, os.environ)
        shutil.copytree(os.path.join(cls.sample_tpl, 'board-venv'), os.path.join(cls.data, 'conveyor', 'board-venv'))
        cls.env = dict(os.environ)
        for k in ('CONVEYOR_MAIN', 'CONVEYOR_RERAN', 'CONVEYOR_CARDRUN', 'GH_HOST', 'CONVEYOR_HOST_FILE', 'CONVEYOR_LEDGER'):
            cls.env.pop(k, None)
        cls.env.update({
            'HOME': cls.home,
            'G': cls.g_dir,
            'XDG_CONFIG_HOME': cls.cfg,
            'XDG_DATA_HOME': cls.data,
            'XDG_RUNTIME_DIR': cls.run_dir,
            'CLAUDE_CONFIG_DIR': cls.claude_dir,
            'CONVEYOR_CODEX_LOGIN_HOME': cls.codex_auth,
            'CONVEYOR_DASHBOARD_AUTH': cls.auth,
            'CONVEYOR_DASHBOARD_DIR': cls.out,
            'CONVEYOR_RULING_LOG': cls.rulings,
            'CONVEYOR_TERM_SOCKET': cls.term_sock,
            'PATH': os.pathsep.join((cls.bin, cls.gh_bin, cls.g_dir, cls.env.get('PATH', ''))),
        })
        _git('config', '--global', 'user.name', 'Test Owner', env=cls.env)
        _git('config', '--global', 'user.email', 'owner@example.com', env=cls.env)
        cls.seed_repo = os.path.join(cls.repos_dir, 'seed')
        cls._init_sample_repo(cls.seed_repo)
        seed_bare = os.path.join(cls.top, 'seed-origin.git')
        _git('init', '-q', '--bare', '-b', 'main', seed_bare, env=cls.env)
        _git('-C', cls.seed_repo, 'remote', 'add', 'origin', seed_bare, env=cls.env)
        _git('-C', cls.seed_repo, 'push', '-q', '-u', 'origin', 'main', env=cls.env)
        _git('-C', cls.seed_repo, 'remote', 'set-head', 'origin', 'main', env=cls.env)
        cls.env['CONVEYOR_MAIN'] = cls.seed_repo
        terms_path = os.path.join(cls.top, 'terms')
        with open(terms_path, 'w', encoding='utf-8') as f:
            f.write('case:Zed\n')
        cls.host_path = os.path.join(cls.cfg, 'conveyor', 'host.json')
        with open(cls.host_path, 'w', encoding='utf-8') as f:
            json.dump({
                'terms': terms_path,
                'claudeProxy': {'kind': 'subscription'},
                'codexProxy': {'kind': 'subscription'},
            }, f)
        seed_tracker = os.path.join(cls.top, 'seed-tracker.json')
        with open(seed_tracker, 'w', encoding='utf-8') as f:
            json.dump({'type': 'local', 'storage': 'state', 'forge': 'none'}, f)
        cls._preinstall_engine()
        seed_env = dict(cls.env, CONVEYOR_MAIN=cls.seed_repo, CONVEYOR_HOST_NAME='seed')
        setup_res = subprocess.run(
            ['bash', ENGINE_SH, 'setup', *COMMON_SETUP_ARGS, '--tracker-file', seed_tracker],
            # Full seed setup can take over a minute alongside other test files.
            cwd=cls.seed_repo, env=seed_env, capture_output=True, text=True, timeout=180, check=False,
        )
        if setup_res.returncode != 0:
            raise RuntimeError(f'seed setup failed ({setup_res.returncode}): {setup_res.stderr}\n{setup_res.stdout}')
        with open(cls.host_path, encoding='utf-8') as f:
            cls.seed_host_doc = json.load(f)

    @classmethod
    def setUpClass(cls):
        cls._init_paths()
        cls.sock_srv = socket.socket(socket.AF_UNIX)
        cls.addClassCleanup(cls.sock_srv.close)
        cls.sock_srv.bind(cls.term_sock)
        cls.url_map = {}
        cls._write_url_map()
        cls.azdo_proc, cls.azdo_port = _start_azdo_server(cls.top, AZDO_TOKEN)
        cls.addClassCleanup(_stop_proc, cls.azdo_proc)
        cls.azdo_url = f'http://127.0.0.1:{cls.azdo_port}'
        cls._init_env_and_seed()
        _create_admin_and_cert(cls.env)
        cls.port = _pick_free_port()
        cls.origin = f'https://127.0.0.1:{cls.port}'
        cls.ssl_ctx = ssl.create_default_context(
            cafile=os.path.join(os.path.dirname(cls.auth), 'dashboard-tls', 'cert.pem'),
        )
        cls.srv_proc = subprocess.Popen(
            [sys.executable, SERVER_PY, str(cls.port), cls.out],
            env=cls.env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )
        cls.addClassCleanup(_stop_server_tree, cls.srv_proc)
        cls._wait_server_ready()
        cls.cookie = cls._login()

    @classmethod
    def _write_url_map(cls):
        with open(cls.url_map_file, 'w', encoding='utf-8') as f:
            json.dump(cls.url_map, f)

    @classmethod
    def _map_remote(cls, remote_url, bare):
        # Runs with the test's own PATH, so the stub's real git is the host's and not the fixture's git stub.
        stub_bin = f'{bare}.bin'
        os.makedirs(stub_bin)
        _run_engine_helper('pa_write_git_stub "$@"', stub_bin, bare, remote_url, os.path.join(stub_bin, 'clone.count'))
        cls.url_map[remote_url] = bare
        cls._write_url_map()

    @classmethod
    def _seed_gh_bare(cls, full_name, src_dir=None):
        args = [cls.gh_state, full_name, 'true']
        if src_dir is not None:
            args.append(src_dir)
        _run_engine_helper('pc_seed_github_repo "$@"', *args, env=cls.env)
        return os.path.join(cls.gh_state, 'repos', full_name.replace('/', '__'), 'bare.git')

    @classmethod
    def _init_sample_repo(cls, path, remote_url=None, push_to_gh=False, with_pkg=False, go_test=False):
        # Returns the stand-in GitHub's bare repository when push_to_gh seeds one, else None.
        bare = None
        os.makedirs(path, exist_ok=True)
        _git('init', '-q', '-b', 'main', path, env=cls.env)
        _git('-C', path, 'config', '--local', 'core.untrackedCache', 'keep', env=cls.env)
        with open(os.path.join(path, 'CLAUDE.md'), 'w', encoding='utf-8') as f:
            f.write('# Sample\n')
        with open(os.path.join(path, 'AGENTS.md'), 'w', encoding='utf-8') as f:
            f.write('Read CLAUDE.md.\n')
        os.makedirs(os.path.join(path, 'src'), exist_ok=True)
        with open(os.path.join(path, 'src', 'app.js'), 'w', encoding='utf-8') as f:
            f.write('export const ok = true;\n')
        with open(os.path.join(path, 'a_test.go' if go_test else 'a.test.sh'), 'w', encoding='utf-8') as f:
            f.write('package sample\n' if go_test else 'true\n')
        if with_pkg:
            with open(os.path.join(path, 'package.json'), 'w', encoding='utf-8') as f:
                json.dump({'name': os.path.basename(path), 'scripts': {'test': 'node --test'}}, f)
        _git('-C', path, 'add', '-A', env=cls.env)
        _git('-C', path, 'commit', '-q', '-m', 'Initial commit', env=cls.env)
        if remote_url:
            _git('-C', path, 'remote', 'add', 'origin', remote_url, env=cls.env)
            if push_to_gh:
                full = remote_url.removeprefix('https://github.com/').removesuffix('.git')
                bare = cls._seed_gh_bare(full, src_dir=path)
                _git('-C', path, 'update-ref', 'refs/remotes/origin/main', 'HEAD', env=cls.env)
                _git('-C', path, 'symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main', env=cls.env)
        return bare

    @classmethod
    def _wait_server_ready(cls):
        # Wait for the real dashboard_server.py subprocess to bind its HTTPS listener.
        deadline = time.monotonic() + 10.0
        while time.monotonic() < deadline and cls.srv_proc.poll() is None:
            try:
                with socket.create_connection(('127.0.0.1', cls.port), timeout=0.2):
                    return
            except OSError:
                time.sleep(0.05)
        err = cls.srv_proc.stderr.read().decode('utf-8', 'replace') if cls.srv_proc.poll() is not None else ''
        raise RuntimeError(f'dashboard_server.py failed to listen on {cls.port} (rc={cls.srv_proc.poll()}): {err}')

    @classmethod
    def _request(cls, method, path, body=None, cookie=None):
        conn = http.client.HTTPSConnection('127.0.0.1', cls.port, context=cls.ssl_ctx, timeout=60)
        headers = {'Host': f'127.0.0.1:{cls.port}', 'Accept': 'application/json'}
        if cookie:
            headers['Cookie'] = cookie
        data = None
        if body is not None:
            data = json.dumps(body, separators=(',', ':')).encode('utf-8')
            headers['Content-Type'] = 'application/json'
            headers['Origin'] = cls.origin
            headers['Content-Length'] = str(len(data))
        try:
            conn.request(method, path, body=data, headers=headers)
            resp = conn.getresponse()
            raw = resp.read()
            return resp.status, dict(resp.getheaders()), raw
        finally:
            conn.close()

    @classmethod
    def _login(cls):
        status, headers, raw = cls._request(
            'POST', '/login', {'user': ADMIN_USER, 'password': ADMIN_PW, 'trust': False, 'label': 'e2e'},
        )
        if status != 200:
            raise RuntimeError(f'login failed ({status}): {raw!r}')
        parts = []
        for k, v in headers.items():
            if k.lower() == 'set-cookie':
                parts.append(v.split(';', 1)[0])
        return '; '.join(parts)

    def _get_json(self, path):
        status, _, raw = self._request('GET', path, cookie=self.cookie)
        return status, json.loads(raw.decode('utf-8')) if raw else None

    def _post_json(self, path, body):
        status, _, raw = self._request('POST', path, body=body, cookie=self.cookie)
        return status, json.loads(raw.decode('utf-8')) if raw else None

    def _wait_job_done(self, job_id, secret=None):
        def read_job():
            status, body = self._get_json(f'/api/projects/job?id={urllib.parse.quote(job_id)}')
            self.assertEqual(status, 200, f'job status HTTP {status}: {body}')
            if secret:
                self.assertNotIn(secret, json.dumps(body))
            return body

        if secret:
            read_job()  # Check for leaks while the job runs, too.
        # As in pa_wait_terminal, the worker holds this lock from acknowledgement through the final write.
        with open(os.path.join(self.cfg, 'conveyor', 'machine', 'project-add.lock'), 'rb') as lock:
            fcntl.flock(lock, fcntl.LOCK_SH)
        return read_job()

    def _reset_host_records(self):
        # Keep each flow isolated so doctor and dashboard.sh only snapshot seed + this flow's project.
        with open(self.host_path, 'w', encoding='utf-8') as f:
            json.dump(self.seed_host_doc, f)
        with contextlib.suppress(FileNotFoundError):
            os.remove(os.path.join(self.out, 'data.js'))

    def _assert_in_board_project_list(self, repo_name, target_dir):
        with open(self.host_path, encoding='utf-8') as f:
            host_doc = json.load(f)
        self.assertTrue(
            any(r.get('repo') == repo_name and r.get('main') == target_dir for r in host_doc.get('records', [])),
            f'{repo_name} missing from host.json: {host_doc}',
        )
        run = subprocess.run(
            ['bash', DASHBOARD_SH],
            env=self.env, capture_output=True, text=True, timeout=90, check=False,
        )
        self.assertEqual(run.returncode, 0, f'dashboard.sh failed: {run.stderr}\n{run.stdout}')
        status, _, raw = self._request('GET', '/data.js', cookie=self.cookie)
        self.assertEqual(status, 200, f'GET /data.js returned {status}')
        dash = _parse_data_js(raw)
        board_repos = dash.get('panels', {}).get('board', {}).get('data', {}).get('repos', [])
        self.assertIn(repo_name, board_repos, f'{repo_name} missing from board.data.repos: {board_repos}')
        rules_repos = dash.get('panels', {}).get('rules', {}).get('data', {}).get('repos', [])
        self.assertIn(repo_name, rules_repos, f'{repo_name} missing from rules.data.repos: {rules_repos}')

    def _assert_all_steps_done(self, job):
        self.assertEqual(job.get('state'), 'done', f'job did not succeed: {json.dumps(job)}')
        steps = job.get('steps') or []
        self.assertTrue(steps, f'job returned no steps: {json.dumps(job)}')
        for step in steps:
            self.assertEqual(step.get('state'), 'done', f'step not done: {step}')
            self.assertIsNone(step.get('reason'), f'step had unexpected reason: {step}')

    def _gh_log_paths(self):
        return (
            os.path.join(self.gh_state, 'gh.log'),
            os.path.join(self.gh_state, 'push.log'),
            os.path.join(self.gh_state, 'git-gh.log'),
        )

    def _clear_gh_logs(self):
        for path in self._gh_log_paths():
            with contextlib.suppress(FileNotFoundError):
                os.remove(path)

    def test_chain_options_starters_and_github_signin_state(self):
        # Bug caught: GET /api/projects/options losing the empty starter or misreporting GitHub signed-in/out state.
        signed_out = os.path.join(self.gh_state, 'signed-out')
        with contextlib.suppress(FileNotFoundError):
            os.remove(signed_out)
        status, body = self._get_json('/api/projects/options')
        self.assertEqual(status, 200, body)
        self.assertEqual(body['starters'], ['empty'])
        self.assertEqual(body.get('github'), {'installed': True, 'signedIn': True, 'account': GH_OWNER})

        try:
            with open(signed_out, 'w', encoding='utf-8') as f:
                f.write('1\n')
            status_out, body_out = self._get_json('/api/projects/options')
            self.assertEqual(status_out, 200, body_out)
            # The wizard page renders `conveyor login gh` whenever github.signedIn is false.
            self.assertEqual(body_out.get('github'), {'installed': True, 'signedIn': False, 'account': None})
        finally:
            with contextlib.suppress(FileNotFoundError):
                os.remove(signed_out)

    def test_chain_inspect_returns_questions_with_detected_answers(self):
        # Bug caught: POST /api/projects/inspect dropping setup questions (including --owner, --product, --test, or dynamic --link) or their detected answers needed by the Project step.
        inspect_repo = os.path.join(self.repos_dir, 'inspect-demo')
        self._init_sample_repo(inspect_repo, remote_url='https://github.com/example/inspect-demo.git', push_to_gh=True, with_pkg=True)
        with open(os.path.join(inspect_repo, '.gitignore'), 'w', encoding='utf-8') as f:
            f.write('node_modules/\n')
        _git('-C', inspect_repo, 'add', '.gitignore', env=self.env)
        _git('-C', inspect_repo, 'commit', '-q', '-m', 'ignore node_modules', env=self.env)
        os.makedirs(os.path.join(inspect_repo, 'node_modules', 'pkg'), exist_ok=True)
        with open(os.path.join(inspect_repo, 'node_modules', 'pkg', 'index.js'), 'w', encoding='utf-8') as f:
            f.write('module.exports = {};\n')
        status, body = self._post_json('/api/projects/inspect', {'target': inspect_repo})
        self.assertEqual(status, 200, body)
        self.assertEqual(body.get('kind'), 'folder')
        self.assertEqual(body.get('name'), 'inspect-demo')
        questions = body.get('questions')
        self.assertIsInstance(questions, list)
        self.assertTrue(questions, f'expected inspect questions: {body}')
        for q in questions:
            for key in ('flag', 'text', 'kind', 'detected', 'required'):
                self.assertIn(key, q, f'question missing {key}: {q}')
        by_flag = {q['flag']: q for q in questions}
        self.assertEqual(len(by_flag), len(questions), f'duplicate question flags: {questions}')
        expected = {
            '--owner': ('text', True, None),
            '--product': ('list', True, ['src/']),
            '--test': ('text', True, 'npm test'),
            '--fast-lane': ('choice', True, 'no'),
            '--research-lane': ('choice', True, 'no'),
            '--spine': ('choice', True, 'later'),
            '--link': ('choice', True, 'no'),
        }
        for flag, (kind, required, detected) in expected.items():
            self.assertIn(flag, by_flag, f'missing expected question {flag}: {list(by_flag)}')
            q = by_flag[flag]
            self.assertEqual(
                (q['kind'], q['required'], q['detected']),
                (kind, required, detected),
                f'unexpected spec for {flag}: {q}',
            )
        self.assertIn('node_modules', by_flag['--link']['text'], f'expected --link to mention node_modules: {by_flag["--link"]}')

    def test_chain_tracker_test_pass_and_failed_check_reason(self):
        # Bug caught: POST /api/projects/test failing to report passing checks or failed auth check and reason, or leaking token.
        ok_status, ok_body = self._post_json('/api/projects/test', {
            'tracker': {'type': 'azure-devops', 'host': self.azdo_url, 'org': 'acme', 'project': 'myproj'},
            'auth': {'ref': 'ado-ok', 'type': 'azure-devops', 'method': 'token', 'host': self.azdo_url, 'org': 'acme', 'token': AZDO_TOKEN},
        })
        self.assertEqual(ok_status, 200, ok_body)
        self.assertTrue(ok_body.get('ok'), f'expected connection ok: {ok_body}')
        self.assertTrue(all(c.get('ok') for c in ok_body.get('checks', [])), ok_body)
        self.assertNotIn(AZDO_TOKEN, json.dumps(ok_body))

        bad_status, bad_body = self._post_json('/api/projects/test', {
            'tracker': {'type': 'azure-devops', 'host': self.azdo_url, 'org': 'acme', 'project': 'myproj'},
            'auth': {'ref': 'ado-bad', 'type': 'azure-devops', 'method': 'token', 'host': self.azdo_url, 'org': 'acme', 'token': BAD_TOKEN},
        })
        self.assertEqual(bad_status, 200, bad_body)
        self.assertFalse(bad_body.get('ok'), f'expected failed connection: {bad_body}')
        failed_checks = [c for c in bad_body.get('checks', []) if not c.get('ok')]
        self.assertTrue(failed_checks, f'expected failed check entry: {bad_body}')
        self.assertEqual(failed_checks[0].get('name'), 'auth')
        self.assertTrue(str(failed_checks[0].get('detail') or '').strip(), f'expected failure reason: {failed_checks[0]}')
        self.assertNotIn(BAD_TOKEN, json.dumps(bad_body))

    def test_flow_1_existing_project_from_folder(self):
        # Bug caught: adding an existing folder project via server+engine fails steps or omits project from Board list.
        self._reset_host_records()
        folder = os.path.join(self.repos_dir, 'folder-app')
        remote_url = 'https://github.com/example/folder-app.git'
        bare = self._init_sample_repo(folder, remote_url=remote_url, push_to_gh=True)
        # The job reaches an existing project's remote with the user's own Git sign-in, not with gh credentials.
        self._map_remote(remote_url, bare)
        status, start = self._post_json('/api/projects/start', {
            'kind': 'add',
            'target': folder,
            'answers': {
                'name': 'folder-app',
                'setupArgs': COMMON_SETUP_ARGS,
                'tracker': {'type': 'github'},
            },
        })
        self.assertEqual(status, 202, start)
        self.assertEqual(start.get('state'), 'running')
        job = self._wait_job_done(start['id'])
        self._assert_all_steps_done(job)
        # A folder job used to report the checkout path as its repository on the finish page.
        self.assertEqual(job['repository'], 'https://github.com/example/folder-app.git')
        self._assert_in_board_project_list('folder-app', folder)

    def _wizard(self, flow, target, remote='', issues=''):
        cert = os.path.join(os.path.dirname(self.auth), 'dashboard-tls', 'cert.pem')
        proc = subprocess.Popen(
            ['node', os.path.join(HERE, 'project-chain.mjs'), self.origin, flow, target, remote, issues],
            env=dict(os.environ, NODE_EXTRA_CA_CERTS=cert, COOKIE=self.cookie, TEST_TOKEN=AZDO_TOKEN),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )
        try:
            # The worker lock lets the page read each terminal state without waiting for poll timers.
            ids = []
            for line in proc.stdout:
                job_id = line.strip()
                ids.append(job_id)
                job = self._wait_job_done(job_id, secret=AZDO_TOKEN if flow in ('add', 'retry') else None)
                if flow == 'retry' and len(ids) == 1:
                    self.assertEqual(job['state'], 'failed', job)
                    self.assertIn('push', [s['name'] for s in job['steps'] if s['state'] == 'failed'])
                else:
                    self._assert_all_steps_done(job)
                print('ready', file=proc.stdin, flush=True)
            self.assertEqual(proc.wait(timeout=10), 0, flow)
            self.assertEqual(len(ids), 2 if flow == 'retry' else 1)
            self.assertEqual(ids[-1], ids[0])
        finally:
            _stop_proc(proc)
            proc.stdin.close()
            proc.stdout.close()

    def test_flow_2_existing_project_from_address(self):
        # Bug caught: adding an existing repo URL with tracker token fails, leaks token, or omits project from Board list.
        self._reset_host_records()
        src_dir = os.path.join(self.top, 'addr-src')
        bare = os.path.join(self.top, 'addr-origin.git')
        remote_url = 'https://dev.azure.com/acme/myproj/_git/addr-app'
        # Setup stops if inspection omitted the pattern choice or the files for --spine yes.
        self._init_sample_repo(src_dir, go_test=True)
        _git('clone', '-q', '--bare', src_dir, bare, env=self.env)
        self._map_remote(remote_url, bare)
        target_dir = os.path.join(self.repos_dir, 'addr-app')
        issues = 'example/addr-issues'
        self._seed_gh_bare(issues, src_dir)
        self._wizard('add', target_dir, remote_url, issues)
        with open(os.path.join(target_dir, '.conveyor', 'project.json'), encoding='utf-8') as f:
            pack = json.load(f)
        self.assertIn('*_test.go', pack['tests']['patterns'])
        self.assertEqual(pack['test']['cardSpine'], ['a_test.go'])
        tracker = pack['tracker']
        self.assertEqual((tracker['type'], tracker['repo']), ('github', issues))
        jobs_dir = os.path.join(self.cfg, 'conveyor', 'machine', 'project-jobs')
        for fname in os.listdir(jobs_dir):
            fpath = os.path.join(jobs_dir, fname)
            if os.path.isfile(fpath):
                with open(fpath, encoding='utf-8', errors='replace') as f:
                    self.assertNotIn(AZDO_TOKEN, f.read(), f'token leaked in {fpath}')
        self._assert_in_board_project_list('addr-app', target_dir)

    def test_flow_3_new_project_on_github(self):
        # Bug caught: creating a new project on GitHub fails to create repo, push starter, or list project on Board.
        self._reset_host_records()
        target_dir = os.path.join(self.repos_dir, 'gh-new-app')
        with open(os.path.join(self.gh_state, 'fail-push-once'), 'w'):
            pass
        # GitHub creation used to reject tracker tokens or skip saving the login after push.
        self._wizard('retry', target_dir)
        status, logins = self._get_json('/api/projects/logins')
        self.assertEqual(status, 200, logins)
        self.assertIn('gh-new-login', [item['ref'] for item in logins['logins']])
        meta = os.path.join(self.gh_state, 'repos', f'{GH_OWNER}__gh-new-app', 'meta.json')
        self.assertTrue(os.path.isfile(meta), f'expected stand-in GitHub repo created at {meta}')
        self._assert_in_board_project_list('gh-new-app', target_dir)

    def test_flow_4_new_project_in_empty_repository(self):
        # Bug caught: creating a new project in an empty repository URL fails or omits project from Board list.
        self._reset_host_records()
        remote_url = 'https://github.com/example/empty-new-app.git'
        bare = self._seed_gh_bare('example/empty-new-app', src_dir=None)
        # An existing address goes through the URL map. Only --home github sets up gh credentials.
        self._map_remote(remote_url, bare)
        target_dir = os.path.join(self.repos_dir, 'empty-new-app')
        self._wizard('starter', target_dir, remote_url)
        refs = _git('-C', bare, 'for-each-ref', env=self.env)
        self.assertIn('refs/heads/main', refs, f'expected main pushed to empty bare repo: {refs}')
        self._assert_in_board_project_list('empty-new-app', target_dir)

    def test_chain_start_refuses_a_brief_that_no_argument_can_hold(self):
        # Bug caught: such a brief crashed the host driver, so the page showed a Python error (502) with no field name.
        for bad in (7, None, 'a\0b', 'a\ud800b'):
            with self.subTest(about=bad):
                status, body = self._post_json('/api/projects/start', {
                    'kind': 'create', 'name': 'bad-brief', 'folder': os.path.join(self.repos_dir, 'bad-brief'),
                    'starter': 'empty', 'home': 'local', 'about': bad, 'answers': {},
                })
                self.assertEqual(status, 400, body)
                self.assertIn('about must be', body['error'])

    def test_flow_5_new_project_machine_only_makes_no_github_calls(self):
        # Bug caught: machine-only project creation calling stand-in GitHub (gh or git) or omitting project from Board list.
        self._reset_host_records()
        target_dir = os.path.join(self.repos_dir, 'local-new-app')
        # Handwritten setupArgs hid a missing handoff from the wizard to setup.
        status, options = self._get_json('/api/projects/options')
        self.assertEqual(status, 200, options)
        # Options checks GitHub sign-in before the user chooses machine-only creation.
        self._clear_gh_logs()
        answers = {'--owner': 'example', '--fast-lane': 'no', '--research-lane': 'no',
                   '--claude-key': 'none', '--codex-key': 'none'}
        about = '--A "booking" site for $HOME & rooms,\n\n  in Python 3.12 — `pytest` \n'
        state = {
            'flow': 'create', 'createName': 'local-new-app', 'createFolder': target_dir, 'about': about,
            'starterChoice': options['starters'][0], 'homeChoice': 'local',
            'inspectResult': options,
            'qAnswers': {q['flag']: answers[q['flag']] for q in options['questions']},
        }
        payload = subprocess.check_output(['node', '-e', """
            global.window = { DASH_APP: { part: (_, factory) => {
                const state = JSON.parse(require('fs').readFileSync(0, 'utf8'));
                const draft = { type: 'local', storage: 'state', forge: 'none' };
                const request = factory().buildStartPayload(state, { draft }, { toPackTracker: d => d });
                process.stdout.write(JSON.stringify(request));
            } } };
            require('./.claude/dashboard/parts/project-wizard-state.js');
        """], cwd=ROOT, input=json.dumps(state), text=True)
        status, start = self._post_json('/api/projects/start', json.loads(payload))
        self.assertEqual(status, 202, start)
        job = self._wait_job_done(start['id'])
        self._assert_all_steps_done(job)
        self._assert_in_board_project_list('local-new-app', target_dir)
        # Bug caught: the text of the create page was refused or changed on its way to the first issue, or the finish
        # page got no local tracker type and so could not open that issue.
        self.assertEqual(job['tracker']['type'], 'local', job)
        status, filed = self._get_json(f"/api/tracker/local/issues/{job['skeletonIssue']['number']}?repo=local-new-app")
        self.assertEqual(status, 200, filed)
        quoted = '\n'.join('> ' + line for line in about.split('\n'))
        self.assertIn(f'text\n{quoted}\n', filed['issue']['body'])
        recorded = {}
        for path in self._gh_log_paths():
            if os.path.exists(path):
                with open(path, encoding='utf-8') as f:
                    content = f.read()
                if content:
                    recorded[os.path.basename(path)] = content
        self.assertEqual(recorded, {}, f'machine-only flow unexpectedly called stand-in GitHub: {recorded}')
        bare = os.path.join(self.data, 'conveyor', 'repos', 'local-new-app.git')
        self.assertIn('refs/heads/main', _git('-C', bare, 'for-each-ref', env=self.env))


class ProjectFixtureTests(unittest.TestCase):
    def test_kill_removes_read_only_project_and_short_socket(self):
        # Killing just the wizard misses owners that die in Conveyor's recursive shutdown.
        base = fixture_dir(self.addCleanup, 'long-' + 'x' * 90)
        # The owners inherit stderr, so EOF waits for cleanup without polling.
        child = subprocess.run(['bash', '-ec', """
HERE=$1/conveyor
. "$HERE/lib/run.sh"
. ./socket_fixture.sh
shift
coproc {
    socket_test_dirs /tmux.sock
    echo "$SOCKET_FIXTURE"
    echo "$T"
    "$@"
    socket_finish
}
pid=$COPROC_PID
read -r folder <&"${COPROC[0]}"
read -r work <&"${COPROC[0]}"
read -r paths <&"${COPROC[0]}"
echo "$folder"
echo "$work"
echo "$paths"
kill -KILL $(freeze "$pid")
wait "$pid"
""", 'shutdown', ROOT, sys.executable, '-c', """
import json, os, runpy, signal, socket, sys
wizard = runpy.run_path(sys.argv[1])['ProjectWizardE2ETests']
wizard._init_paths()
sock = socket.socket(socket.AF_UNIX)
sock.bind(wizard.term_sock)
os.mkdir(os.path.join(wizard.data, 'versions'))
os.chmod(wizard.data, 0o500)
print(json.dumps([wizard.top, wizard.term_sock]), flush=True)
signal.pause()
""", os.path.abspath(__file__)], cwd=HERE, env=dict(os.environ, TMPDIR=base),
                               capture_output=True, timeout=15, check=False)
        self.assertEqual(child.returncode, 137, child.stderr)
        folder, work, paths = child.stdout.splitlines()
        self.assertFalse(os.path.lexists(folder), folder)
        self.assertFalse(os.path.lexists(work), work)
        top, sock = json.loads(paths)
        self.assertEqual(os.path.dirname(top), base)
        self.assertFalse(os.path.lexists(top), top)
        self.assertFalse(os.path.lexists(os.path.dirname(sock)), sock)


if __name__ == '__main__':
    unittest.main()
