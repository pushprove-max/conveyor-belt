# SPDX-License-Identifier: Apache-2.0
"""Unit tests for conveyor/tools/securityaudit.py and securityaudit_scan.py.

Run with: python3 -m unittest conveyor/tools/tests/test_securityaudit.py
"""
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(HERE)
if TOOLS not in sys.path:
    sys.path.insert(0, TOOLS)

import auditcommon
import securityaudit as sa
import securityaudit_scan as scan

# Build synthetic secrets at runtime so this test file passes privacy/check.sh.
FAKE_GH_TOKEN = 'ghp_' + ('A1b2C3' * 6)
FAKE_AWS_KEY = 'AKIA' + '1234567890ABCDEF'
FAKE_SK_KEY = 'sk-' + ('x9y8z7' * 4)
FAKE_PEM_HEAD = '-----BEGIN ' + 'RSA PRIVATE KEY-----'
FAKE_PEM_END = '-----END ' + 'RSA PRIVATE KEY-----'
FAKE_PEM = f'{FAKE_PEM_HEAD}\nMIIEowIBAAKCAQEAtestbodydata\n{FAKE_PEM_END}\n'
FAKE_DB_URI = 'postgres://admin:' + 'Sup3rS3cretPw' + '@db.example.com/app'
SAFE_DB_URI = 'postgres://admin:' + '${DB_PASSWORD}' + '@db.example.com/app'


def _git(repo, *args):
    env = {
        **os.environ,
        'GIT_AUTHOR_NAME': 'Test',
        'GIT_AUTHOR_EMAIL': 'test@example.com',
        'GIT_COMMITTER_NAME': 'Test',
        'GIT_COMMITTER_EMAIL': 'test@example.com',
    }
    return subprocess.run(['git', '-C', repo, *args], check=True, capture_output=True, text=True, env=env).stdout.strip()


def _init_repo(root, files):
    _git(root, 'init', '-b', 'main')
    for rel, content in files.items():
        full = os.path.join(root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        mode = 'wb' if isinstance(content, bytes) else 'w'
        kw = {} if isinstance(content, bytes) else {'encoding': 'utf-8'}
        with open(full, mode, **kw) as fh:
            fh.write(content)
    _git(root, 'add', '-A')
    _git(root, 'commit', '-qm', 'seed')
    return _git(root, 'rev-parse', 'HEAD')


def _commit_files(root, updates=None, deletes=None, msg='update'):
    for rel in (deletes or ()):
        _git(root, 'rm', '-q', rel)
    for rel, content in (updates or {}).items():
        full = os.path.join(root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        mode = 'wb' if isinstance(content, bytes) else 'w'
        kw = {} if isinstance(content, bytes) else {'encoding': 'utf-8'}
        with open(full, mode, **kw) as fh:
            fh.write(content)
    _git(root, 'add', '-A')
    _git(root, 'commit', '-qm', msg)
    return _git(root, 'rev-parse', 'HEAD')


def _scan_files(file_map, project='demo'):
    corpus = []
    for path, text in file_map.items():
        # Match auditcommon.load_corpus() so production=False mirrors real repo scans.
        detected = auditcommon.detect_lang(path, text, scan.EXTRA_EXTS, scan.EXTRA_NAMES)
        lang = detected or os.path.splitext(path.lower())[1].lstrip('.') or 'text'
        is_prod = (
            detected is not None
            and not auditcommon.is_non_prod_path(path)
            and auditcommon.skip_reason_path(path, '100644', scan.EXTRA_EXTS, scan.EXTRA_NAMES) is None
        )
        corpus.append(auditcommon.ScannedFile(path, lang, text, tuple(text.splitlines()), is_prod))
    return scan.scan(corpus, project)


class SecurityDetectorsTest(unittest.TestCase):
    """Vulnerable vs safe fixtures across all 10 detectors and supported languages."""

    def test_untrusted_commands_survive_crowded_and_later_paths(self):
        code = 'import subprocess\nfrom flask import request\n' + ''.join(
            f'def run{j}():\n    subprocess.run(request.args["c{j}"], shell=True)\n' for j in range(6))
        files = {f'app/cmd{i}.py': code for i in range(5)}
        report = _scan_files(files)
        items = [c for c in report['candidates'] if c['detector'] == 'untrusted-command']
        self.assertEqual(len({c['id'] for c in items}), 30)
        self.assertCountEqual([c['locations'][0]['path'] for c in items], list(files) * 6)
        self.assertEqual(report['coverage']['candidateGroupsTotal'], 30)

    def test_untrusted_command_vuln_and_safe(self):
        # Bug caught: missed shell injection or flagged constant/shlex.quote commands.
        vuln = _scan_files({
            'app/cmd.py': 'import subprocess\nfrom flask import request\ndef run():\n    subprocess.run(request.args["c"], shell=True)\n',
            'app/cmd.js': 'const cp = require("child_process");\nfunction f(req) { cp.execSync(req.query.c); }\n',
            'app/cmd.go': 'package main\nfunc f(r *http.Request) { exec.Command("sh", "-c", r.FormValue("c")) }\n',
            'app/cmd.rs': 'fn f() { let c = env::var("CMD").unwrap(); Command::new("sh").arg("-c").arg(c); }\n',
            'app/cmd.sh': '#!/usr/bin/env bash\neval "$1"\n',
        })
        vuln_paths = {c['locations'][0]['path'] for c in vuln['candidates'] if c['detector'] == 'untrusted-command'}
        self.assertEqual(vuln_paths, {'app/cmd.py', 'app/cmd.js', 'app/cmd.go', 'app/cmd.rs', 'app/cmd.sh'})

        safe = _scan_files({
            'app/cmd.py': 'import shlex, subprocess\nfrom flask import request\ndef run():\n    cmd = shlex.quote(request.args["c"])\n    subprocess.run(cmd, shell=True)\n',
            'app/const.py': 'import subprocess\ndef run():\n    subprocess.run("echo ok", shell=True)\n',
            'app/cmd.js': 'const cp = require("child_process");\nfunction f(req) { cp.execFile("ls", [req.query.d]); }\n',
        })
        self.assertEqual([c for c in safe['candidates'] if c['detector'] == 'untrusted-command'], [])

    def test_untrusted_query_vuln_and_safe(self):
        # Bug caught: missed SQL string interpolation or flagged parameterized queries.
        vuln = _scan_files({
            'app/db.py': 'from flask import request\ndef q(cur):\n    uid = request.args["id"]\n    cur.execute(f"SELECT * FROM u WHERE id={uid}")\n',
            'app/db.js': 'function q(db, req) { return db.query(`SELECT * FROM u WHERE id=${req.query.id}`); }\n',
            'app/db.go': 'func q(db *sql.DB, r *http.Request) { db.Query(fmt.Sprintf("SELECT %s", r.FormValue("id"))) }\n',
            'app/db.rs': 'fn q(pool: &Pool) { let id = env::var("ID").unwrap(); sqlx::query(&format!("SELECT {}", id)); }\n',
        })
        vuln_paths = {c['locations'][0]['path'] for c in vuln['candidates'] if c['detector'] == 'untrusted-query'}
        self.assertEqual(vuln_paths, {'app/db.py', 'app/db.js', 'app/db.go', 'app/db.rs'})

        safe = _scan_files({
            'app/db.py': 'from flask import request\ndef q(cur):\n    cur.execute("SELECT * FROM u WHERE id=?", (request.args["id"],))\n',
            'app/db.js': 'function q(db, req) { return db.query("SELECT * FROM u WHERE id=$1", [req.query.id]); }\n',
        })
        self.assertEqual([c for c in safe['candidates'] if c['detector'] == 'untrusted-query'], [])

    def test_untrusted_markup_vuln_and_safe(self):
        # Bug caught: missed XSS/SSTI sinks or flagged escaped/textContent rendering.
        vuln = _scan_files({
            'app/view.py': 'from flask import request, render_template_string\ndef v():\n    return render_template_string(request.args["t"])\n',
            'app/view.js': 'function v(el, req) { el.innerHTML = req.query.msg; }\n',
            'app/page.html': '<div>{{ user_bio | safe }}</div>\n',
            'app/page.hbs': '<div>{{{ body }}}</div>\n',
            'app/page.ejs': '<div><%- html %></div>\n',
        })
        vuln_paths = {c['locations'][0]['path'] for c in vuln['candidates'] if c['detector'] == 'untrusted-markup'}
        self.assertEqual(vuln_paths, {'app/view.py', 'app/view.js', 'app/page.html', 'app/page.hbs', 'app/page.ejs'})

        safe = _scan_files({
            'app/view.py': 'from markupsafe import escape, Markup\nfrom flask import request\ndef v():\n    return Markup(escape(request.args["x"]))\n',
            'app/view.js': 'function v(el, req) { el.textContent = req.query.msg; }\n',
            'app/page.html': '<div>{{ user_bio }}</div>\n',
        })
        self.assertEqual([c for c in safe['candidates'] if c['detector'] == 'untrusted-markup'], [])

    def test_untrusted_path_vuln_and_safe(self):
        # Bug caught: missed path traversal or flagged basename/containment-guarded reads.
        vuln = _scan_files({
            'app/fs.py': 'from flask import request\ndef read():\n    return open(request.args["f"]).read()\n',
            'app/fs.js': 'const fs = require("fs");\nfunction r(req) { return fs.readFileSync(req.query.f); }\n',
            'app/fs.go': 'func r(r *http.Request) { os.ReadFile(r.FormValue("f")) }\n',
            'app/fs.rs': 'fn r() { let p = env::var("F").unwrap(); fs::read_to_string(p); }\n',
        })
        vuln_paths = {c['locations'][0]['path'] for c in vuln['candidates'] if c['detector'] == 'untrusted-path'}
        self.assertEqual(vuln_paths, {'app/fs.py', 'app/fs.js', 'app/fs.go', 'app/fs.rs'})

        safe = _scan_files({
            'app/fs.py': 'import os\nfrom flask import request\ndef read():\n    name = os.path.basename(request.args["f"])\n    return open(name).read()\n',
            'app/fs.js': 'const fs = require("fs"), path = require("path");\nfunction r(req) { return fs.readFileSync(path.basename(req.query.f)); }\n',
        })
        self.assertEqual([c for c in safe['candidates'] if c['detector'] == 'untrusted-path'], [])

    def test_untrusted_url_and_unsafe_decode_vuln_and_safe(self):
        # Bug caught: missed SSRF or unsafe deserialization, or flagged allowlisted/SafeLoader calls.
        vuln = _scan_files({
            'app/net.py': 'import requests\nfrom flask import request\ndef fetch():\n    return requests.get(request.args["u"])\n',
            'app/net.js': 'function f(req) { return fetch(req.query.u); }\n',
            'app/dec.py': 'import pickle, yaml\nfrom flask import request\ndef d():\n    pickle.loads(request.data)\n    yaml.load(request.data)\n',
            'app/dec.js': 'const s = require("node-serialize");\nfunction d(req) { return s.unserialize(req.body.p); }\n',
        })
        dets = {(c['detector'], c['locations'][0]['path']) for c in vuln['candidates']}
        self.assertIn(('untrusted-url', 'app/net.py'), dets)
        self.assertIn(('untrusted-url', 'app/net.js'), dets)
        self.assertIn(('unsafe-decode', 'app/dec.py'), dets)
        self.assertIn(('unsafe-decode', 'app/dec.js'), dets)

        safe = _scan_files({
            'app/net.py': (
                'import requests\nfrom urllib.parse import urlparse\nfrom flask import request\n'
                'ALLOWED_HOSTS = {"api.example.com"}\n'
                'def fetch():\n'
                '    u = request.args["u"]\n'
                '    if urlparse(u).hostname not in ALLOWED_HOSTS:\n        return None\n'
                '    return requests.get(u)\n'
            ),
            'app/dec.py': 'import yaml\nfrom flask import request\ndef d():\n    return yaml.load(request.data, Loader=yaml.SafeLoader)\n',
        })
        self.assertEqual(safe['candidates'], [])

    def test_authz_parity_and_router_middleware_silence(self):
        # Bug caught: missed unprotected sibling route (with CONTEXT) or fired under router-level auth middleware.
        vuln_py = (
            '@app.route("/a")\n@login_required\ndef a(): return "a"\n'
            '@app.route("/b")\n@login_required\ndef b(): return "b"\n'
            '@app.route("/c")\n@login_required\ndef c(): return "c"\n'
            '@app.route("/admin")\ndef admin(): return "oops"\n'
        )
        res = _scan_files({'app/routes.py': vuln_py})
        authz = [c for c in res['candidates'] if c['detector'] == 'authz-parity']
        self.assertEqual(len(authz), 1)
        self.assertEqual(len(authz[0]['locations']), 2)
        self.assertEqual(authz[0]['locations'][0]['symbol'], 'admin')

        safe_mw = '@app.before_request\ndef guard(): pass\n' + vuln_py
        self.assertEqual([c for c in _scan_files({'app/routes.py': safe_mw})['candidates'] if c['detector'] == 'authz-parity'], [])

        safe_js_mw = (
            'router.use(authMiddleware);\n'
            'router.get("/a", requireAuth, h);\n'
            'router.get("/b", requireAuth, h);\n'
            'router.get("/c", requireAuth, h);\n'
            'router.get("/d", h);\n'
        )
        self.assertEqual([c for c in _scan_files({'app/routes.js': safe_js_mw})['candidates'] if c['detector'] == 'authz-parity'], [])

    def test_weak_verification_subtypes(self):
        # Bug caught: missed JWT/TLS/timing-compare/password-hash/reflected-CORS weak checks.
        res = _scan_files({
            'app/auth.py': (
                'import hashlib, jwt, requests\n'
                'from flask import request\n'
                'def f():\n'
                '    jwt.decode(request.headers["X"], options={"verify_signature": False})\n'
                '    requests.get("https://example.com", verify=False)\n'
                '    h = hashlib.md5(password.encode())\n'
                '    return request.headers["X-Sig"] == expected_sig\n'
            ),
            'app/cors.js': 'app.use(cors({ origin: req.headers.origin, credentials: true }));\n',
            'app/tls.go': 'tr := &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}\n',
        })
        cwes = {c['cwe'] for c in res['candidates'] if c['detector'] == 'weak-verification'}
        self.assertTrue({'CWE-347', 'CWE-295', 'CWE-916', 'CWE-208', 'CWE-942'}.issubset(cwes), cwes)

    def test_direct_exposed_secret_and_ci_privilege(self):
        # Bug caught: direct secrets leaked raw tokens, DB URI redaction left "]@" matching @handle,
        # .pem/.env files were skipped by scan_repo()/load_corpus(), or CI/Docker privilege risks were missed.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'repo')
            os.makedirs(repo)
            sha = _init_repo(repo, {
                'app/secrets.py': f'GH = "{FAKE_GH_TOKEN}"\nAWS = "{FAKE_AWS_KEY}"\nDB = "{FAKE_DB_URI}"\n',
                'app/key.pem': FAKE_PEM,
                '.env': f'API_TOKEN={FAKE_SK_KEY}\n',
                '.github/workflows/pr.yml': (
                    'on: pull_request_target\n'
                    'jobs:\n'
                    '  t:\n'
                    '    steps:\n'
                    '      - uses: actions/checkout@v4\n'
                    '        with:\n'
                    '          ref: ${{ github.event.pull_request.head.sha }}\n'
                    '      - run: |\n'
                    '          echo "title: ${{ github.event.pull_request.title }}"\n'
                ),
                'Dockerfile': 'FROM alpine\nRUN docker run --privileged -v /var/run/docker.sock:/var/run/docker.sock x\n',
                '.env.example': f'DATABASE_URL={SAFE_DB_URI}\n',
            })
            res = json.loads(sa.scan_repo(repo, sha, 'demo'))
        direct = res['direct']
        dets = {d['detector'] for d in direct}
        self.assertEqual(dets, {'exposed-secret', 'ci-privilege'})
        secret_paths = {d['site']['path'] for d in direct if d['detector'] == 'exposed-secret'}
        self.assertEqual(secret_paths, {'app/secrets.py', 'app/key.pem', '.env'})
        serialized = json.dumps(res)
        for secret in (FAKE_GH_TOKEN, FAKE_AWS_KEY, FAKE_SK_KEY, 'Sup3rS3cretPw', 'MIIEowIBAAKCAQEAtestbodydata'):
            self.assertNotIn(secret, serialized)
        self.assertIn('[REDACTED:github-token:', serialized)
        self.assertIn('[REDACTED:aws-key:', serialized)
        self.assertIn('[REDACTED:api-key:', serialized)
        self.assertIn('[REDACTED:db-password:', serialized)
        self.assertIn('[REDACTED:private-key:', serialized)
        self.assertNotIn(']@db.example.com', serialized)

        # Unbound sink with no untrusted source is counted in suppressed.unknownSource.
        unbound = _scan_files({'app/unbound.py': 'import os\ndef f(x):\n    os.system(x)\n'})
        self.assertEqual(unbound['candidates'], [])
        self.assertEqual(unbound['coverage']['suppressed']['unknownSource'], 1)

    def test_anti_theater_zero_hits(self):
        # Bug caught: anti-theater patterns (headers, md5 checksum, Math.random, entropy, GHA pin, missing USER, chmod 777, tests) produced noise.
        res = _scan_files({
            'app/util.py': (
                'import hashlib, os\n'
                'def cache_key(name):\n'
                '    return hashlib.md5(name.encode()).hexdigest()\n'
                'OPAQUE = "9f8e7d6c5b4a39281726354453627180"\n'
                'def fix_perm(p):\n'
                '    os.chmod(p, 0o777)\n'
            ),
            'app/util.js': 'function nonce() { return Math.random().toString(36); }\n',
            'app/headers.py': 'def resp(r):\n    return r\n',
            '.github/workflows/ci.yml': (
                'on: pull_request\n'
                'permissions: read-all\n'
                'jobs:\n'
                '  t:\n'
                '    steps:\n'
                '      - uses: actions/checkout@v4\n'
                '      - run: echo "${{ github.event.pull_request.number }}"\n'
            ),
            'Dockerfile': 'FROM alpine:3.20\nRUN echo ok\n',
            'tests/test_secret.py': f'TOKEN = "{FAKE_GH_TOKEN}"\n',
        })
        self.assertEqual(res['candidates'], [])
        self.assertEqual(res['direct'], [])

    def test_deterministic_with_and_without_external_sast_on_path(self):
        # Bug caught: scanner invoked ast-grep/semgrep/gitleaks causing environment-dependent output.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'repo')
            bins = os.path.join(tmp, 'bins')
            os.makedirs(repo)
            os.makedirs(bins)
            sha = _init_repo(repo, {
                'app/main.py': (
                    'import os\nfrom flask import request\n'
                    f'TOK = "{FAKE_GH_TOKEN}"\n'
                    'def run():\n    os.system(request.args["c"])\n'
                ),
            })
            for tool in ('ast-grep', 'semgrep', 'gitleaks'):
                stub = os.path.join(bins, tool)
                with open(stub, 'w', encoding='utf-8') as fh:
                    fh.write('#!/bin/sh\necho "SHOULD NOT RUN" >&2\nexit 99\n')
                os.chmod(stub, 0o755)
            with mock.patch.dict(os.environ, {'PATH': bins + os.pathsep + os.environ['PATH']}):
                out_with = sa.scan_repo(repo, sha, 'demo')
            with mock.patch.dict(os.environ, {'PATH': '/usr/bin:/bin'}):
                out_without = sa.scan_repo(repo, sha, 'demo')
            self.assertEqual(out_with, out_without)
            doc = json.loads(out_with)
            self.assertNotIn(FAKE_GH_TOKEN, out_with)
            self.assertEqual(len(doc['direct']), 1)


class SecurityGateAndVerifyTest(unittest.TestCase):
    """Judge contract, DECLINED, SKIP allowlist, CONTEXT requirement, redaction, and verify_finding()."""

    def test_parse_security_skip_allowlist_and_refusal_rejection(self):
        # Bug caught: parse_security_skip() accepted unknown codes, malformed syntax, or refusal prose.
        pid = 'untrusted-command:0123456789abcdef'
        for code in sorted(sa.SKIP_CODES):
            parsed = sa.parse_security_skip(f'{pid} | {code} | concrete reason')
            self.assertEqual(parsed['pairId'], pid)
            self.assertEqual(parsed['skipCode'], code)
        bad_inputs = [
            'I cannot analyze this vulnerability for safety reasons.',
            f'{pid} | guarded | I cannot help analyze security vulnerabilities.',
            f'{pid} | unknown-code | looks safe',
            f'{pid} | guarded |',
            f'{pid} | missing separator',
            'bad-id:1234 | guarded | ok',
            f'{pid} | guarded | line1\nline2',
        ]
        for bad in bad_inputs:
            with self.assertRaises(ValueError, msg=bad):
                sa.parse_security_skip(bad)

    def test_check_judge_declined_and_required_context(self):
        # Bug caught: batch-*.json included direct findings, DECLINED merged into skipped/unjudged,
        # missing CONTEXT allowed on multi-location authz-parity, or judged finding dropped scanner cwe.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'repo')
            batches_dir = os.path.join(tmp, 'batches')
            os.makedirs(repo)
            code = (
                '@app.route("/a")\n@login_required\ndef a(): return "a"\n'
                '@app.route("/b")\n@login_required\ndef b(): return "b"\n'
                '@app.route("/c")\n@login_required\ndef c(): return "c"\n'
                '@app.route("/admin")\ndef admin(): return "oops"\n'
                'def run_cmd():\n    os.system(request.args["x"])\n'
            )
            sha = _init_repo(repo, {
                'app/routes.py': code,
                'app/secrets.py': f'TOK = "{FAKE_GH_TOKEN}"\n',
            })
            text_path = os.path.join(tmp, 'judge.txt')
            scanned = json.loads(sa.scan_repo(repo, sha, 'demo', batches_dir=batches_dir))
            self.assertEqual(len(scanned['direct']), 1)
            self.assertEqual(len(scanned['batchFiles']), 1)
            batch_path = os.path.join(batches_dir, scanned['batchFiles'][0])
            with open(batch_path, encoding='utf-8') as fh:
                batch_doc = json.load(fh)
            self.assertNotIn('direct', batch_doc)
            self.assertNotIn('directCards', batch_doc)
            self.assertFalse(any(c.get('detector') in scan.DIRECT_DETECTORS for c in batch_doc['candidates']))
            authz = next(c for c in batch_doc['candidates'] if c['detector'] == 'authz-parity')
            cmd = next(c for c in batch_doc['candidates'] if c['detector'] == 'untrusted-command')
            # Missing CONTEXT on authz-parity must be rejected; DECLINED on cmd must be separated.
            judge_text = (
                f'DECLINED: {cmd["id"]} | safety filter triggered\n'
                f'FINDING: {authz["id"]}\n'
                'KIND: Access control\n'
                'CONDITION: Signed-in user\n'
                'FIX: ADD-CHECK\n'
                'TRUST BOUNDARY: Authenticated user route\n'
                'DATAFLOW: Route /admin executes without login_required\n'
                'CHECKED: Verified three sibling routes use login_required\n'
                'IMPACT: Unauthenticated users may access admin route\n'
                'SITE: app/routes.py:11-11 | admin\n'
                'SITE QUOTE:\n'
                'def admin(): return "oops"\n'
                'END QUOTE\n'
                'END FINDING\n'
                'CARD: Add auth check to admin route\n'
                f'FOR: {authz["id"]}\n'
                '## Cause\nMissing login_required.\n## Design\nAdd decorator.\n## Done when\n- Admin route requires login.\n'
                'END CARD\n'
            )
            with open(text_path, 'w', encoding='utf-8') as fh:
                fh.write(judge_text)
            rep = json.loads(sa.check_judge_output(repo, sha, batch_path, text_path))
            self.assertEqual([d['about'] for d in rep['declined']], [cmd['id']])
            self.assertEqual(rep['findings'], [])
            self.assertTrue(any('CONTEXT is required' in s['why'] for s in rep['skipped']), rep['skipped'])

            # Valid judged finding keeps the scanner-assigned cwe field.
            cmd_text = (
                f'FINDING: {cmd["id"]}\n'
                'KIND: Injection\n'
                'CONDITION: Anyone\n'
                'FIX: SAFE-API\n'
                'TRUST BOUNDARY: HTTP query argument reaches shell\n'
                'DATAFLOW: request.args["x"] passed directly to os.system\n'
                'CHECKED: No shlex.quote guard in run_cmd\n'
                'IMPACT: Remote callers can execute shell commands\n'
                'SITE: app/routes.py:13-13 | run_cmd\n'
                'SITE QUOTE:\n'
                '    os.system(request.args["x"])\n'
                'END QUOTE\n'
                'END FINDING\n'
                'CARD: Replace os.system with argument list\n'
                f'FOR: {cmd["id"]}\n'
                '## Cause\nUnescaped query arg reaches shell.\n## Design\nUse subprocess.run.\n## Done when\n- No os.system call.\n'
                'END CARD\n'
            )
            with open(text_path, 'w', encoding='utf-8') as fh:
                fh.write(cmd_text)
            rep_ok = json.loads(sa.check_judge_output(repo, sha, batch_path, text_path))
            self.assertEqual(len(rep_ok['findings']), 1)
            self.assertEqual(rep_ok['findings'][0]['cwe'], 'CWE-78')

    def test_verify_finding_all_outcomes(self):
        # Bug caught: verify_finding() lacked rotation note on remediated secret, cleared live finding,
        # or reported Verified on deleted, moved, symlink, binary, or parse-error files.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'repo')
            os.makedirs(repo)
            sha0 = _init_repo(repo, {
                'app/sec.py': f'TOKEN = "{FAKE_GH_TOKEN}"\n',
                'app/del.py': f'TOKEN = "{FAKE_AWS_KEY}"\n',
                'app/move.py': f'TOKEN = "{FAKE_SK_KEY}"\n',
                'app/bin.py': f'TOKEN = "{FAKE_GH_TOKEN}"\n',
                'app/bad.py': 'from flask import request\ndef f():\n    return open(request.args["p"])\n',
            })
            manifest = json.loads(sa.scan_repo(repo, sha0, 'demo'))
            sec_f = next(d for d in manifest['direct'] if d['site']['path'] == 'app/sec.py')
            del_f = next(d for d in manifest['direct'] if d['site']['path'] == 'app/del.py')
            move_f = next(d for d in manifest['direct'] if d['site']['path'] == 'app/move.py')
            bin_f = next(d for d in manifest['direct'] if d['site']['path'] == 'app/bin.py')
            bad_c = next(c for c in manifest['candidates'] if c['locations'][0]['path'] == 'app/bad.py')
            bad_f = {'pairId': bad_c['id'], 'scanSha': sha0, 'site': {'path': 'app/bad.py', 'symbol': 'f'}}
            for d in (sec_f, del_f, move_f, bin_f):
                d['scanSha'] = sha0

            def run_verify(target_sha, finding):
                buf = io.StringIO(json.dumps(finding))
                with mock.patch.object(sys, 'stdin', buf):
                    return json.loads(sa.verify_finding(repo, target_sha, 'demo', finding['pairId']))

            # 1. Unresolved -> Still present
            self.assertEqual(run_verify(sha0, sec_f)['status'], 'Still present')

            # 2. Remediated secret -> Verified with rotation note
            sha1 = _commit_files(repo, updates={'app/sec.py': 'TOKEN = os.environ["TOKEN"]\n'})
            res_ok = run_verify(sha1, sec_f)
            self.assertEqual(res_ok['status'], 'Verified')
            self.assertIn('rotate', res_ok['reason'].lower())

            # 3. Deleted -> Could not verify
            sha2 = _commit_files(repo, deletes=['app/del.py'])
            self.assertEqual(run_verify(sha2, del_f)['status'], 'Could not verify')

            # 4. Moved -> Could not verify
            sha3 = _commit_files(repo, updates={'app/moved_dest.py': f'TOKEN = "{FAKE_SK_KEY}"\n'}, deletes=['app/move.py'])
            self.assertEqual(run_verify(sha3, move_f)['status'], 'Could not verify')

            # 5. Unreadable (binary), parse-error, and corpus-skipped (@generated) -> Could not verify
            sha4 = _commit_files(repo, updates={
                'app/bin.py': b'\x00\x01\x02binary',
                'app/bad.py': 'def broken(:\n',
            })
            self.assertEqual(run_verify(sha4, bin_f)['status'], 'Could not verify')
            self.assertEqual(run_verify(sha4, bad_f)['status'], 'Could not verify')

            # Bug caught: adding @generated header left secret on line 2 but verify_finding() returned Verified.
            gen_f = dict(sec_f)
            sha5 = _commit_files(repo, updates={'app/sec.py': f'# @generated\nTOKEN = "{FAKE_GH_TOKEN}"\n'})
            self.assertEqual(run_verify(sha5, gen_f)['status'], 'Could not verify')

    def test_redact_worktree_masks_secrets_in_place(self):
        # Bug caught: redact_worktree() missed TOKEN_RX, PEM bodies, DB URI passwords, or crashed on non-UTF-8 bytes.
        with tempfile.TemporaryDirectory() as tmp:
            sec_file = os.path.join(tmp, 'app.py')
            pem_file = os.path.join(tmp, 'key.pem')
            latin_file = os.path.join(tmp, 'latin.py')
            clean_file = os.path.join(tmp, 'clean.py')
            with open(sec_file, 'w', encoding='utf-8') as fh:
                fh.write(f'T = "{FAKE_GH_TOKEN}"\nU = "{FAKE_DB_URI}"\n')
            with open(pem_file, 'w', encoding='utf-8') as fh:
                fh.write(FAKE_PEM)
            with open(latin_file, 'wb') as fh:
                fh.write(b'# caf\xe9\nTOK = "' + FAKE_GH_TOKEN.encode('ascii') + b'"\n')
            with open(clean_file, 'w', encoding='utf-8') as fh:
                fh.write('X = 1\n')
            changed = sa.redact_worktree(tmp)
            self.assertEqual(changed, 3)
            with open(sec_file, encoding='utf-8') as fh:
                txt = fh.read()
            self.assertNotIn(FAKE_GH_TOKEN, txt)
            self.assertNotIn('Sup3rS3cretPw', txt)
            self.assertIn('[REDACTED]', txt)
            with open(pem_file, encoding='utf-8') as fh:
                ptxt = fh.read()
            self.assertNotIn('MIIEowIBAAKCAQEAtestbodydata', ptxt)
            with open(latin_file, 'rb') as fh:
                lraw = fh.read()
            self.assertIn(b'caf\xe9', lraw)
            self.assertNotIn(FAKE_GH_TOKEN.encode('ascii'), lraw)
            self.assertIn(b'[REDACTED]', lraw)
            with open(clean_file, encoding='utf-8') as fh:
                self.assertEqual(fh.read(), 'X = 1\n')


if __name__ == '__main__':
    unittest.main()
