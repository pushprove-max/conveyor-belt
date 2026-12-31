# SPDX-License-Identifier: Apache-2.0
"""Tests for conveyor/tools/concurrencyaudit.py and concurrencyaudit_scan.py."""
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
import concurrencyaudit as ca_mod
import concurrencyaudit_scan as scan


def _sf(path, lang, code, production=True):
    return auditcommon.ScannedFile(path, lang, code, tuple(code.splitlines()), production)


def _by_det(res, det):
    return [c for c in res['candidates'] if c['detector'] == det]


def _git_repo(td, files):
    subprocess.run(['git', 'init', '-q', td], check=True)
    subprocess.run(['git', '-C', td, 'config', 'user.email', 'test@example.com'], check=True)
    subprocess.run(['git', '-C', td, 'config', 'user.name', 'Test User'], check=True)
    _commit_files(td, files, 'initial')
    return subprocess.check_output(['git', '-C', td, 'rev-parse', 'HEAD'], text=True).strip()


def _commit_files(td, files, msg):
    for rel, content in files.items():
        full = os.path.join(td, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'w', encoding='utf-8') as fh:
            fh.write(content)
    subprocess.run(['git', '-C', td, 'add', '.'], check=True)
    subprocess.run(['git', '-C', td, 'commit', '-qm', msg], check=True)
    return subprocess.check_output(['git', '-C', td, 'rev-parse', 'HEAD'], text=True).strip()


def _judge_block(pid, kind, cond, fix, site, cont=None, trigger='A does X, B does Y, Z happens', impact='Races'):
    sp, sl, ssym, sq = site
    out = [
        f'FINDING: {pid}',
        f'KIND: {kind}',
        f'CONDITION: {cond}',
        f'FIX: {fix}',
        f'TRIGGER: {trigger}',
        f'IMPACT: {impact}',
        f'SITE: {sp}:{sl}-{sl} | {ssym}',
        'SITE QUOTE:',
        sq,
        'END QUOTE',
    ]
    if cont:
        cp, cl, csym, cq = cont
        out += [f'CONTENDER: {cp}:{cl}-{cl} | {csym}', 'CONTENDER QUOTE:', cq, 'END QUOTE']
    out += [
        'END FINDING',
        f'CARD: Fix {pid}',
        f'FOR: {pid}',
        '## Cause',
        impact,
        '## Design',
        'Apply fix.',
        '## Done when',
        '- Fixed.',
        'END CARD',
    ]
    return '\n'.join(out) + '\n'


class ConcurrencyDetectorsTest(unittest.TestCase):
    def test_missing_timeout_all_languages_and_exclusions(self):
        # Catches unbounded HTTP/remote-CLI waits missed in server/worker contexts,
        # or false positives on interactive CLIs, local git/jq, httpx, and blocking reqwest.
        files = [
            _sf('svc/api.py', 'python',
                'import requests, subprocess, httpx\n'
                'def handle_req(url):\n'
                '    requests.get(url)\n'
                '    requests.get(url, timeout=5)\n'
                '    httpx.get(url)\n'
                '    subprocess.run(["gh", "pr", "list"])\n'
                '    subprocess.run(["git", "status"])\n'
                '    subprocess.run(["jq", ".", "a.json"])\n'),
            _sf('cli/tool.py', 'python',
                'import argparse, requests\n'
                'def main():\n'
                '    argparse.ArgumentParser()\n'
                '    requests.get("https://example.com")\n'),
            _sf('web/srv.js', 'javascript',
                'const { execSync } = require("child_process");\n'
                'function handleReq(url) {\n'
                '  axios.get(url);\n'
                '  axios.get(url, { timeout: 1000 });\n'
                '  execSync("gh pr list");\n'
                '}\n'
                'server.listen(8080);\n'),
            _sf('scripts/worker.sh', 'shell',
                'run_worker() {\n'
                '  curl https://example.com/data\n'
                '  curl --max-time 5 https://example.com/ok\n'
                '  ssh host uptime\n'
                '  git status\n'
                '}\n'),
            _sf('go/srv.go', 'go',
                'package srv\n'
                'import ("net/http"; "os/exec"; "time"; "context")\n'
                'func handleReq(ctx context.Context) {\n'
                '  http.Get("https://example.com")\n'
                '  c := &http.Client{}\n'
                '  c.Get("https://example.com")\n'
                '  ok := &http.Client{Timeout: 5 * time.Second}\n'
                '  ok.Get("https://example.com")\n'
                '  exec.Command("ssh", "host")\n'
                '  exec.CommandContext(ctx, "ssh", "host")\n'
                '}\n'),
            _sf('rs/worker.rs', 'rust',
                'async fn run_worker() {\n'
                '  let _ = reqwest::get("https://example.com").await;\n'
                '}\n'
                'fn run_worker_blocking() {\n'
                '  let _ = reqwest::blocking::get("https://example.com");\n'
                '}\n'
                'async fn run_worker_bounded() {\n'
                '  let _ = reqwest::Client::new().get("https://example.com").timeout(dur).send().await;\n'
                '}\n'),
        ]
        res = scan.scan(files, 'p', unbounded=True)
        mt = _by_det(res, 'missing-timeout')
        got = {(c['path'], c['witness']['target']) for c in mt}
        self.assertIn(('svc/api.py', 'requests.get'), got)
        self.assertIn(('svc/api.py', 'gh'), got)
        self.assertIn(('web/srv.js', 'axios.get'), got)
        self.assertIn(('web/srv.js', 'gh'), got)
        self.assertIn(('scripts/worker.sh', 'curl'), got)
        self.assertIn(('scripts/worker.sh', 'ssh'), got)
        self.assertIn(('go/srv.go', 'http.Get'), got)
        self.assertIn(('go/srv.go', 'http.Client{}'), got)
        self.assertIn(('go/srv.go', 'ssh'), got)
        self.assertIn(('rs/worker.rs', 'reqwest'), got)
        # Negative exclusions
        self.assertNotIn(('cli/tool.py', 'requests.get'), got)
        self.assertNotIn(('svc/api.py', 'git'), got)
        self.assertNotIn(('svc/api.py', 'jq'), got)
        self.assertNotIn(('rs/worker.rs', 'reqwest::blocking'), got)
        self.assertEqual(len([c for c in mt if c['path'] == 'rs/worker.rs']), 1)

    def test_two_hop_outer_timeout_suppression(self):
        # Catches missing-timeout firing when a caller 2 hops up already enforces an outer timeout.
        py = _sf('app/h.py', 'python',
                 'import requests, signal\n'
                 'def leaf(u):\n    return requests.get(u)\n'
                 'def mid(u):\n    return leaf(u)\n'
                 'def handle_bounded(u):\n    signal.alarm(10)\n    x = 1\n    return mid(u)\n')
        py_unbounded = _sf('app/u.py', 'python',
                           'import requests\n'
                           'def leaf(u):\n    return requests.get(u)\n'
                           'def mid(u):\n    return leaf(u)\n'
                           'def handle_unbounded(u):\n    return mid(u)\n')
        sh = _sf('s/h.sh', 'shell',
                 'leaf() {\n  curl https://example.com\n}\n'
                 'mid() {\n  leaf\n}\n'
                 'run_worker() {\n  timeout 10 mid\n}\n')
        go = _sf('g/h.go', 'go',
                 'package g\nimport ("context"; "net/http"; "time")\n'
                 'func leaf() { http.Get("https://example.com") }\n'
                 'func mid() { leaf() }\n'
                 'func handleReq() {\n  ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)\n'
                 '  defer cancel()\n  _ = ctx\n  mid()\n}\n')
        self.assertEqual(_by_det(scan.scan([py], 'p', unbounded=True), 'missing-timeout'), [])
        self.assertEqual(len(_by_det(scan.scan([py_unbounded], 'p', unbounded=True), 'missing-timeout')), 1)
        self.assertEqual(_by_det(scan.scan([sh], 'p', unbounded=True), 'missing-timeout'), [])
        self.assertEqual(_by_det(scan.scan([go], 'p', unbounded=True), 'missing-timeout'), [])

    def test_unsafe_write_torn_vs_lost_update_and_exclusions(self):
        # Catches confusing torn-write (ATOMIC-WRITE) with lost-update RMW (ADD-LOCK),
        # or dropping unlocked RMW when writes use atomic rename, or flagging temp/log/O_EXCL files.
        files = [
            # Torn write in Python: in-place overwrite + second reader
            _sf('py/torn.py', 'python',
                'def write_state(data):\n    open("state.json", "w").write(data)\n'
                'def read_state():\n    return open("state.json", "r").read()\n'),
            # Atomic replace WITHOUT read: clean!
            _sf('py/atomic_ok.py', 'python',
                'import os\n'
                'def write_cfg(data):\n    open("cfg.tmp", "w").write(data)\n'
                '    os.replace("cfg.tmp", "cfg.json")\n'
                'def read_cfg():\n    return open("cfg.json", "r").read()\n'),
            # Atomic replace WITH unlocked same-function RMW: lost-update ONLY (no torn-write)!
            _sf('py/rmw.py', 'python',
                'import os\n'
                'def handle_update():\n    cur = open("counter.json", "r").read()\n'
                '    open("counter.tmp", "w").write(cur + "1")\n'
                '    os.replace("counter.tmp", "counter.json")\n'),
            # Temp, log, and exclusive create exclusions
            _sf('py/safe.py', 'python',
                'def a():\n    open("app.log", "a").write("x")\n    open("lock.pid", "x").write("1")\n'
                'def b():\n    return open("app.log", "r").read()\n'),
            # JS, Shell, Go, Rust torn writes joined to a second reader
            _sf('js/state.js', 'javascript',
                'function save(d) { fs.writeFileSync("js_state.json", d); }\n'
                'function load() { return fs.readFileSync("js_state.json"); }\n'),
            _sf('sh/state.sh', 'shell',
                'save() {\n  echo ok > "$sh_state"\n}\n'
                'load() {\n  cat "$sh_state"\n}\n'),
            _sf('go/state.go', 'go',
                'package s\nimport "os"\n'
                'func save(b []byte) { os.WriteFile("go_state.json", b, 0644) }\n'
                'func load() { os.ReadFile("go_state.json") }\n'),
            _sf('rs/state.rs', 'rust',
                'fn save(b: &str) { std::fs::write("rs_state.json", b); }\n'
                'fn load() { let _ = std::fs::read_to_string("rs_state.json"); }\n'),
        ]
        uw = _by_det(scan.scan(files, 'p', unbounded=True), 'unsafe-write')
        subkinds = {(c['path'], c['witness']['subkind']) for c in uw}
        self.assertIn(('py/torn.py', 'torn-write'), subkinds)
        self.assertNotIn(('py/atomic_ok.py', 'torn-write'), subkinds)
        self.assertNotIn(('py/atomic_ok.py', 'lost-update'), subkinds)
        self.assertIn(('py/rmw.py', 'lost-update'), subkinds)
        self.assertNotIn(('py/rmw.py', 'torn-write'), subkinds)
        self.assertFalse(any(p == 'py/safe.py' for p, _ in subkinds))
        for path in ('js/state.js', 'sh/state.sh', 'go/state.go', 'rs/state.rs'):
            self.assertIn((path, 'torn-write'), subkinds)

    def test_blocking_lock_all_languages_helper_hop_and_offload(self):
        # Catches blocking calls inside async loops or shared locks (including 1-hop helper),
        # Rust MutexGuard held across .await, and false positives on single-acquirer locks or offloads.
        files = [
            _sf('py/blk.py', 'python',
                'import asyncio, time, requests\n'
                'def slow_helper():\n    time.sleep(1)\n'
                'def writer(lock):\n    with lock:\n        slow_helper()\n'
                'def other(lock):\n    with lock:\n        pass\n'
                'def solo(solo_lock):\n    with solo_lock:\n        time.sleep(1)\n'
                'async def bad_async():\n    requests.get("https://example.com", timeout=5)\n'
                'async def good_async():\n    await asyncio.to_thread(requests.get, "https://example.com", timeout=5)\n'),
            _sf('js/blk.js', 'javascript',
                'async function badAsync() {\n  execSync("ls");\n}\n'
                'function w1() { mutex.acquire(); Atomics.wait(buf, 0, 0); }\n'
                'function w2() { mutex.acquire(); return 1; }\n'),
            _sf('sh/blk.sh', 'shell',
                'w1() {\n  flock /tmp/l\n  curl --max-time 5 https://example.com\n}\n'
                'w2() {\n  flock /tmp/l\n  echo hi\n}\n'),
            _sf('go/blk.go', 'go',
                'package b\nimport ("net/http"; "sync")\n'
                'func w1(mu *sync.Mutex) {\n  mu.Lock()\n  http.Get("https://example.com")\n}\n'
                'func w2(mu *sync.Mutex) {\n  mu.Lock()\n}\n'),
            _sf('rs/blk.rs', 'rust',
                'async fn bad_guard(mu: &Mutex<i32>) {\n'
                '  let g = mu.lock().unwrap();\n'
                '  do_io().await;\n'
                '}\n'
                'async fn good_guard(mu: &Mutex<i32>) {\n'
                '  let g = mu.lock().unwrap();\n'
                '  drop(g);\n'
                '  do_io().await;\n'
                '}\n'
                'async fn bad_sleep() {\n'
                '  std::thread::sleep(dur);\n'
                '}\n'
                'async fn good_sleep() {\n'
                '  tokio::task::spawn_blocking(|| std::thread::sleep(dur)).await;\n'
                '}\n'),
        ]
        bl = _by_det(scan.scan(files, 'p', unbounded=True), 'blocking-lock')
        got = {(c['path'], c['symbol'], c['witness']['subkind']) for c in bl}
        self.assertIn(('py/blk.py', 'writer', 'held-lock-helper-blocking'), got)
        self.assertNotIn(('py/blk.py', 'solo', 'held-lock-blocking'), got)
        self.assertIn(('py/blk.py', 'bad_async', 'async-blocking'), got)
        self.assertNotIn(('py/blk.py', 'good_async', 'async-blocking'), got)
        self.assertIn(('js/blk.js', 'badAsync', 'async-blocking'), got)
        self.assertIn(('js/blk.js', 'w1', 'held-lock-blocking'), got)
        self.assertIn(('sh/blk.sh', 'w1', 'held-lock-blocking'), got)
        self.assertIn(('go/blk.go', 'w1', 'held-lock-blocking'), got)
        self.assertIn(('rs/blk.rs', 'bad_guard', 'mutex-across-await'), got)
        self.assertNotIn(('rs/blk.rs', 'good_guard', 'mutex-across-await'), got)
        self.assertIn(('rs/blk.rs', 'bad_sleep', 'async-blocking'), got)
        self.assertNotIn(('rs/blk.rs', 'good_sleep', 'async-blocking'), got)

    def test_stale_async_corpus_precision_gate(self):
        # Catches stale-async shipping enabled in production when precision falls below 50%,
        # or STALE_GUARD_RE failing on space-separated ===/!== and ctx.Err()/ctx.Done() guards.
        default_metrics = scan.measure_stale_async_precision()
        self.assertEqual(default_metrics['fp'], 0)
        self.assertEqual(default_metrics['precision'], 1.0)
        self.assertGreaterEqual(default_metrics['precision'], scan.STALE_ASYNC_MIN_PRECISION)
        self.assertTrue(default_metrics['enabled'])
        for guarded in ('if (state.selected === id)', 'if (a !== b)', 'if (ctx.Err() != nil)', 'case <-ctx.Done():'):
            self.assertIsNotNone(scan.STALE_GUARD_RE.search(guarded), guarded)
        self.assertIsNotNone(scan.OUTER_TIMEOUT_RE.search('curl --max-time 5 https://example.com'))
        self.assertIsNotNone(scan.OUTER_TIMEOUT_RE.search('client.timeout(dur)'))
        self.assertIsNotNone(scan.OUTER_TIMEOUT_RE.search('timeout = 5'))
        self.assertIsNotNone(scan.UNATTENDED_BODY_RE.search('@app.route("/x")'))
        self.assertIsNotNone(scan.UNATTENDED_BODY_RE.search('go func() { work() }()'))

        pos = _sf('ui/a.js', 'javascript',
                  'async function loadSearch(q) {\n  const r = await fetch(`/q=${q}`);\n'
                  '  el.innerHTML = await r.text();\n}\n')
        res_on = scan.scan([pos], 'p')
        self.assertTrue(res_on['coverage']['staleAsyncEnabled'])
        self.assertEqual(len(_by_det(res_on, 'stale-async')), 1)

        low_corpus = (
            ('tp1', 'javascript', 'ui/p.js', pos.text, True),
            ('fp1', 'javascript', 'ui/f1.js', pos.text, False),
            ('fp2', 'javascript', 'ui/f2.js', pos.text, False),
        )
        low_metrics = scan.measure_stale_async_precision(low_corpus)
        self.assertLess(low_metrics['precision'], 0.50)
        self.assertFalse(low_metrics['enabled'])
        res_off = scan.scan([pos], 'p', stale_async_corpus=low_corpus)
        self.assertFalse(res_off['coverage']['staleAsyncEnabled'])
        self.assertEqual(_by_det(res_off, 'stale-async'), [])

    def test_nested_python_scope_no_duplicate_attribution(self):
        # Catches ast.walk descending into nested Python defs and attributing one line to both outer
        # and inner owners, fabricating self-contending unsafe-write/blocking-lock and duplicate missing-timeout.
        files = [
            _sf('py/nested_rw.py', 'python',
                'def outer():\n'
                '    def inner():\n'
                '        open("state.json", "w").write("x")\n'
                '    inner()\n'),
            _sf('py/nested_lock.py', 'python',
                'import time\n'
                'def outer(solo_lock):\n'
                '    def inner():\n'
                '        with solo_lock:\n'
                '            time.sleep(1)\n'
                '    inner()\n'),
            _sf('py/nested_mt.py', 'python',
                'import requests\n'
                'def handle_outer(u):\n'
                '    def inner():\n'
                '        return requests.get(u)\n'
                '    return inner()\n'),
        ]
        res = scan.scan(files, 'p', unbounded=True)
        self.assertEqual(_by_det(res, 'unsafe-write'), [])
        self.assertEqual(_by_det(res, 'blocking-lock'), [])
        mt = _by_det(res, 'missing-timeout')
        self.assertEqual([(c['path'], c['symbol']) for c in mt], [('py/nested_mt.py', 'inner')])

    def test_js_stream_write_does_not_hide_lock(self):
        # Catches LOCK_ACQUIRE_RE.search stopping at res.write() and hiding a later mutex.acquire().
        sf = _sf('js/stream_lock.js', 'javascript',
                 'function w1(res) { res.write("a"); mutex.acquire(); Atomics.wait(buf, 0, 0); }\n'
                 'function w2() { mutex.acquire(); }\n')
        bl = _by_det(scan.scan([sf], 'p', unbounded=True), 'blocking-lock')
        self.assertEqual([(c['symbol'], c['contender']['symbol']) for c in bl], [('w1', 'w2')])

    def test_caps_stable_ids_and_evidence_fingerprints(self):
        # Catches missing PER_FILE=4 / PER_DETECTOR=16 caps, unstable sibling IDs, or fingerprints omitting contenders.
        many_files = []
        for i in range(6):
            body = 'import requests\ndef handle_req(u):\n' + ''.join(
                f'    requests.get(u + "{j}")\n' for j in range(6)
            )
            many_files.append(_sf(f'svc/f{i}.py', 'python', body))
        capped = scan.scan(many_files, 'p', unbounded=False)
        per_file = {}
        for c in capped['candidates']:
            per_file[c['path']] = per_file.get(c['path'], 0) + 1
        self.assertTrue(all(v <= scan.PER_FILE for v in per_file.values()))
        self.assertLessEqual(len(_by_det(capped, 'missing-timeout')), scan.PER_DETECTOR)
        self.assertGreater(capped['coverage']['quotaDropped'], 0)

        # Target-based ID stability when one sibling is fixed
        a = _sf('svc/s.py', 'python',
                'import requests, subprocess\n'
                'def handle_req(u):\n    requests.get(u)\n    subprocess.run(["gh", "pr", "list"])\n')
        b = _sf('svc/s.py', 'python',
                'import requests, subprocess\n'
                'def handle_req(u):\n    requests.get(u, timeout=5)\n    subprocess.run(["gh", "pr", "list"])\n')
        gh_id_a = next(c['id'] for c in scan.scan([a], 'p')['candidates'] if c['witness']['target'] == 'gh')
        gh_id_b = next(c['id'] for c in scan.scan([b], 'p')['candidates'] if c['witness']['target'] == 'gh')
        self.assertEqual(gh_id_a, gh_id_b)

        # Evidence fingerprint changes when contender changes
        w1 = _sf('w.py', 'python',
                 'def save(d):\n    open("state.json", "w").write(d)\n'
                 'def reader_a():\n    return open("state.json", "r").read()\n')
        w2 = _sf('w.py', 'python',
                 'def save(d):\n    open("state.json", "w").write(d)\n'
                 'def reader_b():\n    return open("state.json", "r").read()\n')
        fp1 = _by_det(scan.scan([w1], 'p'), 'unsafe-write')[0]['evidenceFingerprint']
        fp2 = _by_det(scan.scan([w2], 'p'), 'unsafe-write')[0]['evidenceFingerprint']
        self.assertNotEqual(fp1, fp2)


class ConcurrencyGateAndVerifyTest(unittest.TestCase):
    def test_legal_fix_matrix_and_contender_requirement(self):
        # Catches illegal (detector, fix) pairs or non-ADD-TIMEOUT fixes accepted without CONTENDER.
        with tempfile.TemporaryDirectory() as td:
            src_mt = (
                'import requests\n'
                'def handle_req(u):\n'
                '    requests.get(u)\n'
            )
            src_uw = (
                'def save(d):\n'
                '    open("state.json", "w").write(d)\n'
                'def load():\n'
                '    return open("state.json", "r").read()\n'
            )
            sha = _git_repo(td, {'app/mt.py': src_mt, 'app/uw.py': src_uw})
            dossier_text = ca_mod.ssotaudit.scan_repo(td, sha, 'proj', scanner=ca_mod.scan_candidates)
            dpath = os.path.join(td, 'dossier.json')
            with open(dpath, 'w', encoding='utf-8') as fh:
                fh.write(dossier_text)
            cands = json.loads(dossier_text)['candidates']
            mt_id = next(c['id'] for c in cands if c['detector'] == 'missing-timeout')
            uw_id = next(c['id'] for c in cands if c['detector'] == 'unsafe-write')

            # 1. Illegal fix for missing-timeout (ATOMIC-WRITE) must be rejected.
            t1 = os.path.join(td, 'j1.txt')
            with open(t1, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(mt_id, 'Network/DB', 'Hangs forever', 'ATOMIC-WRITE',
                                      ('app/mt.py', 3, 'handle_req', '    requests.get(u)')))
            out1 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t1))
            self.assertEqual(out1['findings'], [])
            self.assertTrue(any('ATOMIC-WRITE is not allowed for detector missing-timeout' in s['why']
                                for s in out1['skipped']))

            # 2. ADD-TIMEOUT without CONTENDER is allowed.
            t2 = os.path.join(td, 'j2.txt')
            with open(t2, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(mt_id, 'Network/DB', 'Hangs forever', 'ADD-TIMEOUT',
                                      ('app/mt.py', 3, 'handle_req', '    requests.get(u)')))
            out2 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t2))
            self.assertEqual(len(out2['findings']), 1)

            # 3. ATOMIC-WRITE without CONTENDER must be rejected.
            t3 = os.path.join(td, 'j3.txt')
            with open(t3, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(uw_id, 'File state', 'Corrupts state', 'ATOMIC-WRITE',
                                      ('app/uw.py', 2, 'save', '    open("state.json", "w").write(d)')))
            out3 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t3))
            self.assertEqual(out3['findings'], [])
            self.assertTrue(any('CONTENDER is required for fix ATOMIC-WRITE' in s['why']
                                for s in out3['skipped']))

            # 4. ATOMIC-WRITE WITH CONTENDER is accepted.
            t4 = os.path.join(td, 'j4.txt')
            with open(t4, 'w', encoding='utf-8') as fh:
                fh.write(_judge_block(uw_id, 'File state', 'Corrupts state', 'ATOMIC-WRITE',
                                      ('app/uw.py', 2, 'save', '    open("state.json", "w").write(d)'),
                                      ('app/uw.py', 4, 'load', '    return open("state.json", "r").read()')))
            out4 = json.loads(ca_mod.check_judge_output(td, sha, dpath, t4))
            self.assertEqual(len(out4['findings']), 1)

    def test_verify_finding_uncapped_missing_and_moved(self):
        # Catches verify_finding capping results, falsely verifying deleted files/symbols,
        # or falsely verifying code moved to a new ID under the same detector, path, and owner.
        with tempfile.TemporaryDirectory() as td:
            many = 'import requests\ndef handle_req(u):\n' + ''.join(
                f'    requests.get(u + "{i}")\n' for i in range(6)
            )
            scan_sha = _git_repo(td, {'app/s.py': many})
            files_orig, _ = auditcommon.load_files(td, scan_sha, None)
            all_orig = scan.scan(files_orig, 'proj', unbounded=True)['candidates']
            # Pick the 6th candidate (beyond PER_FILE=4 cap) to verify uncapped rescan!
            last = all_orig[-1]
            stored = json.dumps({
                'pairId': last['id'],
                'scanSha': scan_sha,
                'site': last['site'],
                'contender': last['contender'],
            })

            def _run_verify(head_sha, payload=stored, pid=last['id'], sp='app/s.py', sym='handle_req'):
                with patch.object(sys, 'stdin', io.StringIO(payload)):
                    return json.loads(ca_mod.verify_finding(td, head_sha, 'proj', pid, sp, '', None, sym, None))

            # Unchanged -> Still present (even past PER_FILE=4 cap)
            self.assertEqual(_run_verify(scan_sha)['status'], 'Still present')

            # Fixed properly -> Verified
            fixed = 'import requests\ndef handle_req(u):\n    requests.get(u, timeout=5)\n'
            fix_sha = _commit_files(td, {'app/s.py': fixed}, 'add timeouts')
            self.assertEqual(_run_verify(fix_sha)['status'], 'Verified')

            # Same detector, path, and owner gains a NEW ID -> Could not verify (moved code)
            moved = 'import subprocess\ndef handle_req(u):\n    subprocess.run(["gh", "pr", "list"])\n'
            moved_sha = _commit_files(td, {'app/s.py': moved}, 'replace with new unbounded call')
            res_moved = _run_verify(moved_sha)
            self.assertEqual(res_moved['status'], 'Could not verify')
            self.assertIn('gained new ID', res_moved['reason'])

            # Symbol disappears -> Could not verify
            renamed = 'import requests\ndef handle_other(u):\n    requests.get(u, timeout=5)\n'
            ren_sha = _commit_files(td, {'app/s.py': renamed}, 'rename symbol')
            self.assertEqual(_run_verify(ren_sha)['status'], 'Could not verify')

            # File deleted -> Could not verify
            subprocess.run(['git', '-C', td, 'rm', '-q', 'app/s.py'], check=True)
            subprocess.run(['git', '-C', td, 'commit', '-qm', 'delete file'], check=True)
            del_sha = subprocess.check_output(['git', '-C', td, 'rev-parse', 'HEAD'], text=True).strip()
            self.assertEqual(_run_verify(del_sha)['status'], 'Could not verify')

    def test_verify_finding_unparseable_or_generated_contender(self):
        # Catches verify_finding failing open to Verified when a cross-file contender has a syntax error
        # or is skipped as @generated at HEAD.
        with tempfile.TemporaryDirectory() as td:
            writer = 'def save(d):\n    open("state.json", "w").write(d)\n'
            reader = 'def load():\n    return open("state.json", "r").read()\n'
            scan_sha = _git_repo(td, {'app/writer.py': writer, 'app/reader.py': reader})
            files_orig, _ = auditcommon.load_files(td, scan_sha, None)
            uw = _by_det(scan.scan(files_orig, 'proj', unbounded=True), 'unsafe-write')[0]
            self.assertEqual(uw['contender']['path'], 'app/reader.py')
            stored = json.dumps({
                'pairId': uw['id'],
                'scanSha': scan_sha,
                'site': uw['site'],
                'contender': uw['contender'],
            })

            def _run_verify(head_sha):
                with patch.object(sys, 'stdin', io.StringIO(stored)):
                    return json.loads(ca_mod.verify_finding(
                        td, head_sha, 'proj', uw['id'], 'app/writer.py', 'app/reader.py', None, 'save', 'load',
                    ))

            self.assertEqual(_run_verify(scan_sha)['status'], 'Still present')

            bad_sha = _commit_files(td, {'app/reader.py': 'def load(:\n'}, 'syntax error in contender')
            res_bad = _run_verify(bad_sha)
            self.assertEqual(res_bad['status'], 'Could not verify')
            self.assertIn('parse error', res_bad['reason'])

            gen_sha = _commit_files(td, {'app/reader.py': '# @generated\n' + reader}, 'generated contender')
            res_gen = _run_verify(gen_sha)
            self.assertEqual(res_gen['status'], 'Could not verify')
            self.assertIn('skipped', res_gen['reason'])


if __name__ == '__main__':
    unittest.main()
