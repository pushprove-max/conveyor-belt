# SPDX-License-Identifier: Apache-2.0
"""Tests for conveyor/tools/leakaudit.py, leakaudit_scan.py, and leakaudit_graph.py.

Run with: python3 conveyor/tools/leakaudit.test.py
"""
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import auditcommon
import leakaudit as la
import leakaudit_scan as scan

GIT_ENV = {
    **os.environ,
    'GIT_AUTHOR_NAME': 'Test',
    'GIT_AUTHOR_EMAIL': 'test@example.com',
    'GIT_COMMITTER_NAME': 'Test',
    'GIT_COMMITTER_EMAIL': 'test@example.com',
    'GIT_OPTIONAL_LOCKS': '0',
    'LC_ALL': 'C',
}


def git(repo, *args):
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True, env=GIT_ENV, check=False)
    if r.returncode != 0:
        raise AssertionError(f'git {" ".join(args)} failed: {r.stderr.decode("utf-8", "replace")}')
    return r.stdout.decode('utf-8', 'replace').strip()


def init_repo(root):
    os.makedirs(root, exist_ok=True)
    git(root, 'init', '-q')
    git(root, 'config', 'core.autocrlf', 'false')


def write_files(root, mapping):
    for rel, content in mapping.items():
        full = os.path.join(root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'w', encoding='utf-8') as fh:
            fh.write(content)


def commit_all(root, msg='commit'):
    git(root, 'add', '-A')
    git(root, 'commit', '-q', '--allow-empty', '-m', msg)
    return git(root, 'rev-parse', 'HEAD')


def load_and_scan(mapping, project='demo', area=None, unbounded=False, ignore_residency=False):
    with tempfile.TemporaryDirectory() as tmp:
        init_repo(tmp)
        write_files(tmp, mapping)
        sha = commit_all(tmp)
        files, _ = auditcommon.load_files(tmp, sha, None)
        return scan.scan(files, project, area=area, unbounded=unbounded, ignore_residency=ignore_residency)


class LeakAuditTest(unittest.TestCase):
    # Bug caught: JS/TS listeners, timers, observers, and sockets not detected or false-positiving on cleanup/once/signal/local DOM/init-latch.
    def test_undisposed_listener_js_and_suppressions(self):
        report = load_and_scan({
            'app/widget.ts': (
                'export function Widget() {\n'
                '  useEffect(() => {\n'
                '    window.addEventListener("resize", onResize);\n'
                '    const timer = setInterval(tick, 1000);\n'
                '    const obs = new MutationObserver(onMut);\n'
                '    window.addEventListener("scroll", onScroll, { once: true });\n'
                '    document.addEventListener("click", onClick, { signal: ac.signal });\n'
                '    const el = document.createElement("div");\n'
                '    el.addEventListener("pointerup", onLocal);\n'
                '  }, []);\n'
                '}\n'
                'export function mountClean() {\n'
                '  window.addEventListener("keydown", onKey);\n'
                '  const t2 = setInterval(ping, 500);\n'
                '  const ro = new ResizeObserver(onR);\n'
                '  return () => { window.removeEventListener("keydown", onKey); clearInterval(t2); ro.disconnect(); };\n'
                '}\n'
                'export function initOnce() {\n'
                '  if (initialized) return;\n'
                '  window.addEventListener("load", onLoad);\n'
                '}\n'
                'export function openCapture() {\n'
                '  document.addEventListener("mousedown", onDown, true);\n'
                '  document.removeEventListener("mousedown", onDown);\n'
                '}\n'
                'window.addEventListener("storage", onStorage);\n'
            ),
        }, unbounded=True)
        hits = [c for c in report['candidates'] if c['detector'] == 'undisposed-listener']
        targets = {c['witness']['target'] for c in hits}
        # Bug caught: <module> rescanning function lines duplicates Widget leaks and initOnce suppresses top-level leaks.
        resize_hits = [c for c in hits if c['witness']['target'] == 'window.addEventListener("resize")']
        self.assertEqual([(c['symbol'], c['witness']['target']) for c in resize_hits], [('Widget', 'window.addEventListener("resize")')])
        storage_hits = [c for c in hits if c['witness']['target'] == 'window.addEventListener("storage")']
        self.assertEqual([c['symbol'] for c in storage_hits], ['<module>'])
        self.assertIn('timer', targets)
        self.assertIn('obs', targets)
        self.assertIn('document.addEventListener("mousedown")', targets)
        joined = ' '.join(targets)
        for clean in ('scroll', 'click', 'pointerup', 'el', 'keydown', 't2', 'ro', 'load'):
            self.assertNotIn(clean, joined)

    # Bug caught: unreleased handles missed across Python/JS/Go/Rust/Shell or false-positiving on with/defer/return/open().read()/Rust Drop.
    def test_unreleased_handle_multi_lang_and_error_paths(self):
        report = load_and_scan({
            'srv.py': (
                'import os, socket, threading\n'
                'def serve(s):\n'
                '    s.serve_forever()\n'
                'def bad_fd(p):\n'
                '    fd = os.open(p, os.O_RDONLY)\n'
                '    if not p: return None\n'
                '    os.close(fd)\n'
                'def bad_fd_before_finally(p):\n'
                '    fd = os.open(p, os.O_RDONLY)\n'
                '    if not p:\n'
                '        return None\n'
                '    try:\n'
                '        use(fd)\n'
                '    finally:\n'
                '        os.close(fd)\n'
                'def bad_fd_after_finally(p, q):\n'
                '    try:\n'
                '        fd = os.open(p, os.O_RDONLY)\n'
                '    finally:\n'
                '        os.close(fd)\n'
                '    fd = os.open(q, os.O_RDONLY)\n'
                'def bad_lock(lock):\n'
                '    lock.acquire()\n'
                '    work()\n'
                'def clean_and_suppressed(p):\n'
                '    data = open(p).read()\n'
                '    with open(p) as f:\n'
                '        return data, f.read()\n'
                'def returned_sock():\n'
                '    sock = socket.socket()\n'
                '    return sock\n'
                'class Conn:\n'
                '    def __init__(self):\n'
                '        self.s = socket.socket()\n'
                '    def close(self):\n'
                '        self.s.close()\n'
            ),
            'api.js': (
                'const http = require("http");\n'
                'http.createServer((req, res) => {\n'
                '  const fd = fs.openSync("/tmp/x", "r");\n'
                '  const clean = fs.openSync("/tmp/y", "r");\n'
                '  try { read(clean); } finally { fs.closeSync(clean); }\n'
                '}).listen(8080);\n'
            ),
            'srv.go': (
                'package main\n'
                'import ("net/http"; "time"; "os")\n'
                'func start() { http.ListenAndServe(":80", nil) }\n'
                'func badResp() {\n'
                '    resp, err := http.Get("https://example.com")\n'
                '    if err != nil { return }\n'
                '    tk := time.NewTicker(time.Second)\n'
                '    _ = resp; _ = tk\n'
                '}\n'
                'func errPathDefer(p string) error {\n'
                '    f, err := os.Open(p)\n'
                '    if err != nil { return err }\n'
                '    if bad() { return err }\n'
                '    defer f.Close()\n'
                '    return nil\n'
                '}\n'
                'func cleanResp() {\n'
                '    resp, err := http.Get("https://example.com")\n'
                '    if err != nil { return }\n'
                '    defer resp.Body.Close()\n'
                '}\n'
                'func cleanRespMultiLine() error {\n'
                '    resp, err := http.Get("https://example.com")\n'
                '    if err != nil {\n'
                '        return err\n'
                '    }\n'
                '    defer resp.Body.Close()\n'
                '    return nil\n'
                '}\n'
                'func errPathDeferMultiLine(p string) error {\n'
                '    f, err := os.Open(p)\n'
                '    if err != nil {\n'
                '        return err\n'
                '    }\n'
                '    if bad() {\n'
                '        return err\n'
                '    }\n'
                '    defer f.Close()\n'
                '    return nil\n'
                '}\n'
            ),
            'src/main.rs': (
                'fn serve() { let _ = TcpListener::bind("0.0.0.0:80"); }\n'
                'fn drop_safe() { let f = File::open("a").unwrap(); drop(f); }\n'
                'fn raw_leak() { let raw = Box::new(1); let ptr = Box::into_raw(raw); }\n'
            ),
            'daemon.sh': (
                '#!/usr/bin/env bash\n'
                'exec 7>/tmp/daemon.log\n'
                'nc -l 9000\n'
            ),
        }, unbounded=True)
        hits = [c for c in report['candidates'] if c['detector'] == 'unreleased-handle']
        by_owner = {(c['path'], c['symbol'], c['witness']['target']): c['condition'] for c in hits}
        self.assertEqual(by_owner.get(('srv.py', 'bad_fd', 'fd')), 'Error path leaks')
        # Bug caught: _covered_by_finally suppressed leaks before try/finally and after an earlier try/finally.
        self.assertEqual(by_owner.get(('srv.py', 'bad_fd_before_finally', 'fd')), 'Error path leaks')
        self.assertEqual(by_owner.get(('srv.py', 'bad_fd_after_finally', 'fd')), 'Never released')
        self.assertEqual(by_owner.get(('srv.py', 'bad_lock', 'lock')), 'Never released')
        self.assertEqual([c for c in hits if c['symbol'] == 'clean_and_suppressed'], [])
        self.assertNotIn(('srv.py', 'returned_sock', 'sock'), by_owner)
        self.assertNotIn(('srv.py', 'Conn.__init__', 'self.s'), by_owner)
        self.assertIn(('api.js', '<module>', 'fd'), by_owner)
        self.assertNotIn(('api.js', '<module>', 'clean'), by_owner)
        self.assertEqual(by_owner.get(('srv.go', 'badResp', 'resp.Body')), 'Never released')
        self.assertEqual(by_owner.get(('srv.go', 'badResp', 'tk')), 'Never released')
        self.assertEqual(by_owner.get(('srv.go', 'errPathDefer', 'f')), 'Error path leaks')
        self.assertNotIn(('srv.go', 'cleanResp', 'resp.Body'), by_owner)
        # Bug caught: multi-line Go `if err != nil {\n return err \n}` falsely flagged as Error path leaks.
        self.assertNotIn(('srv.go', 'cleanRespMultiLine', 'resp.Body'), by_owner)
        self.assertEqual(by_owner.get(('srv.go', 'errPathDeferMultiLine', 'f')), 'Error path leaks')
        self.assertIn(('src/main.rs', 'raw_leak', 'raw'), by_owner)
        self.assertNotIn(('src/main.rs', 'drop_safe', 'f'), by_owner)
        self.assertIn(('daemon.sh', '<module>', 'fd:7'), by_owner)

    # Bug caught: unreaped subprocesses or orphaned mktemp/mkstemp/delete=False files missed, or Thread(target=p.wait)/trap not suppressed.
    def test_unreaped_child_and_temp_files(self):
        report = load_and_scan({
            'worker.py': (
                'import subprocess, threading, tempfile, os\n'
                'def run_srv(s): s.serve_forever()\n'
                'def bad_proc():\n'
                '    p = subprocess.Popen(["sleep", "10"])\n'
                '    return 1\n'
                'def thread_reaped():\n'
                '    p = subprocess.Popen(["sleep", "1"])\n'
                '    threading.Thread(target=p.wait).start()\n'
                'def bad_temp():\n'
                '    f = tempfile.NamedTemporaryFile(delete=False)\n'
                '    return 0\n'
                'def bad_with_temp():\n'
                '    with tempfile.NamedTemporaryFile(delete=False) as wt:\n'
                '        wt.write(b"x")\n'
                'def with_raise_before_finally(bad):\n'
                '    with tempfile.NamedTemporaryFile(delete=False) as wt_raise:\n'
                '        if bad:\n'
                '            raise ValueError("bad")\n'
                '        wt_raise.write(b"x")\n'
                '    try:\n'
                '        use(wt_raise.name)\n'
                '    finally:\n'
                '        os.unlink(wt_raise.name)\n'
                'def with_clean_before_finally():\n'
                '    with tempfile.NamedTemporaryFile(delete=False) as wt_clean:\n'
                '        wt_clean.write(b"x")\n'
                '    try:\n'
                '        use(wt_clean.name)\n'
                '    finally:\n'
                '        os.unlink(wt_clean.name)\n'
                'def with_return_inside_try(bad):\n'
                '    try:\n'
                '        with tempfile.NamedTemporaryFile(delete=False) as wt_in_try:\n'
                '            if bad:\n'
                '                return None\n'
                '            wt_in_try.write(b"x")\n'
                '    finally:\n'
                '        os.unlink(wt_in_try.name)\n'
                'def good_temp_attr():\n'
                '    ft = tempfile.NamedTemporaryFile(delete=False)\n'
                '    try:\n'
                '        ft.write(b"x")\n'
                '    finally:\n'
                '        os.unlink(ft.name)\n'
                'def good_temp():\n'
                '    fd, path = tempfile.mkstemp()\n'
                '    try:\n'
                '        os.close(fd)\n'
                '    finally:\n'
                '        os.unlink(path)\n'
            ),
            'proof.py': (
                'import os, tempfile\n'
                'def f(bad):\n'
                '    with tempfile.NamedTemporaryFile(delete=False) as wt:\n'
                '        if bad:\n'
                '            return None\n'
                '        wt.write(b"x")\n'
                '    try:\n'
                '        use(wt.name)\n'
                '    finally:\n'
                '        os.unlink(wt.name)\n'
            ),
            'cli.sh': (
                '#!/usr/bin/env bash\n'
                'getopts "h" opt\n'
                'tmp=$(mktemp)\n'
                'echo hi > "$tmp"\n'
            ),
            'cli_err.sh': (
                '#!/usr/bin/env bash\n'
                'getopts "h" opt\n'
                'tmp=$(mktemp)\n'
                'return 1\n'
                'rm -f "$tmp"\n'
            ),
            'cli_trap.sh': (
                '#!/usr/bin/env bash\n'
                'tmp=$(mktemp)\n'
                'trap \'rm -f "$tmp"\' EXIT\n'
                'echo ok > "$tmp"\n'
            ),
            'cli_bad_trap.sh': (
                '#!/usr/bin/env bash\n'
                'tmp=$(mktemp)\n'
                'trap \'echo bye\' EXIT\n'
                'return 1\n'
                'rm -f "$tmp"\n'
            ),
            'proc.go': (
                'package main\n'
                'import ("os/exec"; "net/http")\n'
                'func serve() { http.ListenAndServe(":80", nil) }\n'
                'func spawn() { cmd := exec.Command("ls"); cmd.Start() }\n'
            ),
            'src/proc.rs': (
                'fn serve() { let _ = TcpListener::bind("0.0.0.0:80"); }\n'
                'fn spawn_bad() { let child = Command::new("ls").spawn().unwrap(); }\n'
                'fn temp_drop() { let t = NamedTempFile::new().unwrap(); let p = env::temp_dir(); }\n'
            ),
        }, unbounded=True)
        hits = [c for c in report['candidates'] if c['detector'] == 'unreaped-child-temp']
        by_key = {(c['path'], c['witness']['target']): c['condition'] for c in hits}
        self.assertEqual(by_key.get(('worker.py', 'p')), 'Never released')
        self.assertNotIn(('worker.py', 'p'), {(c['path'], c['witness']['target']) for c in hits if c['symbol'] == 'thread_reaped'})
        self.assertEqual(by_key.get(('worker.py', 'f')), 'Never released')
        # Bug caught: `with NamedTemporaryFile(delete=False)` missed and `os.unlink(ft.name)` not recognized.
        self.assertEqual(by_key.get(('worker.py', 'wt')), 'Never released')
        # Bug caught: _covered_by_finally ignored early return/raise inside a with body before a later try/finally.
        self.assertEqual(by_key.get(('proof.py', 'wt')), 'Error path leaks')
        self.assertEqual(by_key.get(('worker.py', 'wt_raise')), 'Error path leaks')
        self.assertNotIn(('worker.py', 'wt_clean'), by_key)
        self.assertNotIn(('worker.py', 'wt_in_try'), by_key)
        self.assertNotIn(('worker.py', 'ft'), by_key)
        self.assertNotIn(('worker.py', 'path'), by_key)
        self.assertEqual(by_key.get(('cli.sh', 'tmp')), 'Never released')
        self.assertEqual(by_key.get(('cli_err.sh', 'tmp')), 'Error path leaks')
        self.assertEqual(by_key.get(('cli_bad_trap.sh', 'tmp')), 'Error path leaks')
        self.assertNotIn(('cli_trap.sh', 'tmp'), by_key)
        self.assertIn(('proc.go', 'cmd'), by_key)
        self.assertIn(('src/proc.rs', 'child'), by_key)
        self.assertNotIn(('src/proc.rs', 'p'), by_key)

    # Bug caught: growth reported in one-shot CLIs or while True loops without roots, or missed via function-level import.
    def test_residency_cli_suppression_and_fn_import(self):
        report = load_and_scan({
            'cli.py': (
                'import argparse, tempfile\n'
                'CACHE = {}\n'
                'def main():\n'
                '    argparse.ArgumentParser()\n'
                '    while True:\n'
                '        k = input()\n'
                '        CACHE[k] = 1\n'
                '    t = tempfile.NamedTemporaryFile(delete=False)\n'
            ),
            'store.py': (
                'EVENTS = {}\n'
                'def record(k, v):\n'
                '    EVENTS[k] = v\n'
            ),
            'server.py': (
                'def run(srv):\n'
                '    from store import record\n'
                '    record(req_id, 1)\n'
                '    srv.serve_forever()\n'
            ),
        }, unbounded=True)
        growth = [c for c in report['candidates'] if c['detector'] == 'unbounded-growth']
        self.assertEqual([(c['path'], c['witness']['target']) for c in growth], [('store.py', 'EVENTS')])
        temps = [c for c in report['candidates'] if c['detector'] == 'unreaped-child-temp' and c['path'] == 'cli.py']
        self.assertEqual(len(temps), 1)

    # Bug caught: --area filtering hides cross-file eviction or bounded/enum-key collections trigger false positives.
    def test_cross_file_eviction_and_growth_suppressions(self):
        report = load_and_scan({
            'core/cache.py': (
                'from collections import deque\n'
                'from weakref import WeakValueDictionary\n'
                'BOUNDED = deque(maxlen=10)\n'
                'WEAK = WeakValueDictionary()\n'
                'ENUM_MAP = {}\n'
                'EVICTED = {}\n'
                'EVICTED_MOD = {}\n'
                'EVICTED_DOTTED = {}\n'
                'LEAKY = {}\n'
                'def put(k, v):\n'
                '    BOUNDED.append(v)\n'
                '    WEAK[k] = v\n'
                '    ENUM_MAP["fixed"] = v\n'
                '    ENUM_MAP[MY_CONST] = v\n'
                '    EVICTED[k] = v\n'
                '    EVICTED_MOD[k] = v\n'
                '    EVICTED_DOTTED[k] = v\n'
                '    LEAKY[k] = v\n'
            ),
            'ops/evict.py': (
                'from core.cache import EVICTED as E\n'
                'from core import cache\n'
                'import core.cache\n'
                'def sweep():\n'
                '    E.clear()\n'
                '    cache.EVICTED_MOD.clear()\n'
                '    core.cache.EVICTED_DOTTED.clear()\n'
            ),
            'core/server.py': (
                'from core.cache import put\n'
                'def start(srv):\n'
                '    put(rid, 1)\n'
                '    srv.serve_forever()\n'
            ),
        }, area='core', unbounded=True)
        growth = [c for c in report['candidates'] if c['detector'] == 'unbounded-growth']
        self.assertEqual([c['witness']['target'] for c in growth], ['LEAKY'])
        # Bug caught: multi-file Go mod_aliases overwrote earlier package files, hiding cross-file delete(cache.Store, k).
        go_report = load_and_scan({
            'cache/a.go': 'package cache\nvar Store = make(map[string]int)\n',
            'cache/b.go': 'package cache\nfunc helper() {}\n',
            'ops/evict.go': 'package ops\nimport "example.com/app/cache"\nfunc Sweep(k string) { delete(cache.Store, k) }\n',
            'cache/srv.go': 'package cache\nimport "net/http"\nfunc Serve(k string) { Store[k] = 1; http.ListenAndServe(":80", nil) }\n',
        }, area='cache', unbounded=True)
        self.assertEqual([c for c in go_report['candidates'] if c['detector'] == 'unbounded-growth'], [])

    # Bug caught: fixing leak #1 shifts ordinal IDs of sibling leak #2.
    def test_sibling_target_id_stability(self):
        base = {
            'srv.py': (
                'import os\n'
                'def serve(s): s.serve_forever()\n'
                'def handle(p1, p2):\n'
                '    first = os.open(p1, os.O_RDONLY)\n'
                '    second = os.open(p2, os.O_RDONLY)\n'
            ),
        }
        fixed = {
            'srv.py': (
                'import os\n'
                'def serve(s): s.serve_forever()\n'
                'def handle(p1, p2):\n'
                '    with os.open(p1, os.O_RDONLY) as first: pass\n'
                '    second = os.open(p2, os.O_RDONLY)\n'
            ),
        }
        r1 = load_and_scan(base, unbounded=True)
        r2 = load_and_scan(fixed, unbounded=True)
        id1 = next(c['id'] for c in r1['candidates'] if c['witness']['target'] == 'second')
        id2 = next(c['id'] for c in r2['candidates'] if c['witness']['target'] == 'second')
        self.assertEqual(id1, id2)

    # Bug caught: quotas PER_FILE=3 and PER_DETECTOR=10 not enforced during scan().
    def test_per_file_and_per_detector_quotas(self):
        imports = '\n'.join(f'import f{i}' for i in range(12))
        files = {'srv.py': f'import os\nimport crowded\n{imports}\ndef serve(s): s.serve_forever()\n'}
        for i in range(12):
            files[f'f{i}.py'] = f'import os\ndef fn{i}(p):\n    h{i} = os.open(p, os.O_RDONLY)\n'
        files['crowded.py'] = (
            'import os\n'
            'def many(p):\n'
            '    a = os.open(p, os.O_RDONLY)\n'
            '    b = os.open(p, os.O_RDONLY)\n'
            '    c = os.open(p, os.O_RDONLY)\n'
            '    d = os.open(p, os.O_RDONLY)\n'
        )
        r = load_and_scan(files)
        handles = [c for c in r['candidates'] if c['detector'] == 'unreleased-handle']
        self.assertLessEqual(len(handles), scan.PER_DETECTOR)
        crowded = [c for c in handles if c['path'] == 'crowded.py']
        self.assertLessEqual(len(crowded), scan.PER_FILE)
        self.assertGreater(r['coverage']['quotaDropped'], 0)

    # Bug caught: verify_finding() applies quotas or residency cutoffs, or misreports missing/fixed/live leaks.
    def test_verify_finding_witness_without_quotas_or_residency(self):
        with tempfile.TemporaryDirectory() as tmp:
            init_repo(tmp)
            # File has > PER_FILE leaks AND no server root at verify time.
            write_files(tmp, {
                'srv.py': (
                    'import os\n'
                    'def serve(s): s.serve_forever()\n'
                    'def many(p):\n'
                    '    h0 = os.open(p, os.O_RDONLY)\n'
                    '    h1 = os.open(p, os.O_RDONLY)\n'
                    '    h2 = os.open(p, os.O_RDONLY)\n'
                    '    h3 = os.open(p, os.O_RDONLY)\n'
                ),
            })
            sha1 = commit_all(tmp)
            files, _ = auditcommon.load_files(tmp, sha1, None)
            full = scan.scan(files, 'demo', unbounded=True)
            cand = next(c for c in full['candidates'] if c['witness']['target'] == 'h3')
            finding = {'pairId': cand['id'], 'acquire': cand['acquire'], 'witness': cand['witness']}

            # Remove the server root so residency is now false; h3 is still past PER_FILE=3 too.
            write_files(tmp, {
                'srv.py': (
                    'import os\n'
                    'def many(p):\n'
                    '    h0 = os.open(p, os.O_RDONLY)\n'
                    '    h1 = os.open(p, os.O_RDONLY)\n'
                    '    h2 = os.open(p, os.O_RDONLY)\n'
                    '    h3 = os.open(p, os.O_RDONLY)\n'
                ),
            })
            sha2 = commit_all(tmp, 'drop server root')
            with patch('sys.stdin', io.StringIO(json.dumps(finding))):
                out = json.loads(la.verify_finding(tmp, sha2, 'demo', cand['id']))
            self.assertEqual(out['status'], 'Still present')

            # Now close h3 properly -> Verified.
            write_files(tmp, {
                'srv.py': (
                    'import os\n'
                    'def many(p):\n'
                    '    h0 = os.open(p, os.O_RDONLY)\n'
                    '    h1 = os.open(p, os.O_RDONLY)\n'
                    '    h2 = os.open(p, os.O_RDONLY)\n'
                    '    try:\n'
                    '        h3 = os.open(p, os.O_RDONLY)\n'
                    '    finally:\n'
                    '        os.close(h3)\n'
                ),
            })
            sha3 = commit_all(tmp, 'close h3')
            with patch('sys.stdin', io.StringIO(json.dumps(finding))):
                out = json.loads(la.verify_finding(tmp, sha3, 'demo', cand['id']))
            self.assertEqual(out['status'], 'Verified')

            # Delete file -> Could not verify.
            git(tmp, 'rm', '-q', 'srv.py')
            sha4 = commit_all(tmp, 'rm srv.py')
            with patch('sys.stdin', io.StringIO(json.dumps(finding))):
                out = json.loads(la.verify_finding(tmp, sha4, 'demo', cand['id']))
            self.assertEqual(out['status'], 'Could not verify')

    # Bug caught: unmasked brace literals in strings crashed _shell_scopes/_brace_scopes with TypeError.
    def test_unmatched_brace_in_strings_no_crash(self):
        report = load_and_scan({
            'helper.sh': (
                '#!/usr/bin/env bash\n'
                'shotsetting() {\n'
                '  if [[ $v == \'{\'* ]]; then\n'
                '    echo "$v"\n'
                '  fi\n'
                '}\n'
                'bad() {\n'
                '  tmp=$(mktemp)\n'
                '}\n'
            ),
            'brace.js': (
                'export function openBrace() {\n'
                '  const s = "{";\n'
                '  window.addEventListener("resize", onResize);\n'
                '}\n'
                'export function badStr() {\n'
                '  return "{";\n'
                '}\n'
            ),
        }, unbounded=True, ignore_residency=True)
        self.assertIn(('helper.sh', 'tmp'), {(c['path'], c['witness']['target']) for c in report['candidates']})
        self.assertIn(('brace.js', 'openBrace'), {(c['path'], c['symbol']) for c in report['candidates']})

    # Bug caught: verify_finding ignored lifecycle_path and returned Verified when a cross-file growth definition had a syntax error.
    def test_verify_finding_checks_lifecycle_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            init_repo(tmp)
            write_files(tmp, {
                'cache.py': 'ITEMS = {}\n',
                'worker.py': (
                    'from cache import ITEMS\n'
                    'def serve(s): s.serve_forever()\n'
                    'def add(k, v): ITEMS[k] = v\n'
                ),
            })
            sha1 = commit_all(tmp)
            files, _ = auditcommon.load_files(tmp, sha1, None)
            full = scan.scan(files, 'demo', unbounded=True)
            cand = next(c for c in full['candidates'] if c['detector'] == 'unbounded-growth')
            finding = {
                'pairId': cand['id'],
                'acquire': cand['acquire'],
                'lifecycle': cand['lifecycle'],
                'witness': cand['witness'],
            }
            write_files(tmp, {'cache.py': 'def broken(:\n'})
            sha2 = commit_all(tmp, 'syntax error in cache.py')
            with patch('sys.stdin', io.StringIO(json.dumps(finding))):
                out = json.loads(la.verify_finding(tmp, sha2, 'demo', cand['id'], lifecycle_path='cache.py'))
            self.assertEqual(out['status'], 'Could not verify')
            with patch('sys.stdin', io.StringIO(json.dumps(finding))):
                out = json.loads(la.verify_finding(tmp, sha2, 'demo', cand['id']))
            self.assertEqual(out['status'], 'Could not verify')


if __name__ == '__main__':
    unittest.main()
