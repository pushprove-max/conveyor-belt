# SPDX-License-Identifier: Apache-2.0
"""Tests for conveyor/tools/contractaudit.py and contractaudit_scan.py.

Run with: python3 conveyor/tools/contractaudit.test.py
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
import contractaudit as ca
import contractaudit_scan as scan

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


def load_and_scan(mapping, project='demo', area=None, unbounded=False):
    with tempfile.TemporaryDirectory() as repo:
        init_repo(repo)
        write_files(repo, mapping)
        sha = commit_all(repo)
        files, _ = auditcommon.load_files(repo, sha, None, extra_exts=scan.EXTRA_EXTS, extra_names=scan.EXTRA_NAMES)
        return scan.scan(files, project, area=area, unbounded=unbounded)


def by_det(result, det):
    return [c for c in result['candidates'] if c['detector'] == det]


def quote_lines(text, start, end):
    return '\n'.join(text.splitlines()[start - 1:end])


class ContractAuditRouteTests(unittest.TestCase):
    # Bug it catches: route-drift missing owned-namespace dead paths or method mismatches,
    # or flooding on unowned external namespaces, literal tails in server code, or equivalent param syntax.
    def test_route_drift_positive_and_negative(self):
        res = load_and_scan({
            'server/api.py': (
                'from fastapi import FastAPI\n'
                'app = FastAPI()\n'
                '@app.get("/api/users/{user_id}")\n'
                'def get_user(user_id: str):\n'
                '    return {"id": user_id}\n'
                '@app.get("/api/orders")\n'
                'def list_orders():\n'
                '    return {"items": []}\n'
                '@app.get("/api/events")\n'
                'def events():\n'
                '    return {"ok": True}\n'
                '@app.websocket("/ws/chat")\n'
                'def chat():\n'
                '    pass\n'
                'DYNAMIC_REF = "tail-present"\n'
            ),
            'web/client.ts': (
                'export async function run(id: string) {\n'
                '  await fetch(`/api/users/${id}`);\n'
                '  await fetch("/api/orders", { method: "DELETE" });\n'
                '  await fetch("/api/missing-endpoint");\n'
                '  await fetch("/api/tail-present");\n'
                '  await fetch("/other/webhook");\n'
                '  await fetch("https://api.example.com/v1/external");\n'
                '  new EventSource("/api/events");\n'
                '  new WebSocket("/ws/chat");\n'
                '}\n'
            ),
            # Bug it catches: unmatched client calls in a namespace with zero matched calls must not prove ownership.
            'server/internal.py': (
                'from fastapi import FastAPI\n'
                'app = FastAPI()\n'
                '@app.get("/ext/internal-health")\n'
                'def health(): return {"ok": True}\n'
            ),
            'web/ext.ts': (
                'export async function callExt() {\n'
                '  await fetch("/ext/one");\n'
                '  await fetch("/ext/two");\n'
                '}\n'
            ),
        })
        routes = by_det(res, 'route-drift')
        channels = {(c['channel'], c['slot']) for c in routes}
        self.assertEqual(channels, {
            ('GET /api/missing-endpoint', 'missing-path'),
            ('DELETE /api/orders', 'method-mismatch'),
        })
        for c in routes:
            self.assertEqual(c['kind'], 'HTTP/WS route')
            self.assertEqual(c['condition'], 'Breaks call')
            self.assertEqual(c['priority'], 'P1')

    # Bug it catches: missing mount/proxy prefix resolution or broken finite regex alternation expansion (>32 bailout).
    def test_route_mount_proxy_prefix_and_regex_alternations(self):
        # Finite regex alternation (<= 32) expands cleanly; > 32 bails out.
        self.assertEqual(
            scan.normalize_route(r'^/api/(users|teams)/(?P<id>[^/]+)/?$', is_regex=True),
            ['/api/users/{}', '/api/teams/{}'],
        )
        big_alt = '|'.join(f'k{i}' for i in range(33))
        self.assertEqual(scan.normalize_route(rf'^/api/({big_alt})$', is_regex=True), [])

        res = load_and_scan({
            'server/router.py': (
                'from fastapi import APIRouter, FastAPI\n'
                'app = FastAPI()\n'
                'v1 = APIRouter(prefix="/v1")\n'
                '@v1.get("/items/{item_id}")\n'
                'def get_item(item_id: str):\n'
                '    return {"id": item_id}\n'
                'app.include_router(v1, prefix="/api")\n'
            ),
            'server/express.js': (
                'const express = require("express");\n'
                'const app = express();\n'
                'const admin = express.Router();\n'
                'admin.get("/stats", (req, res) => { res.json({ count: 1 }); });\n'
                'app.use("/admin", admin);\n'
            ),
            'vite.config.ts': (
                'export default {\n'
                '  server: {\n'
                '    proxy: {\n'
                '      "/proxy": { target: "http://localhost:8000", rewrite: (p) => p.replace(/^\\/proxy/, "/api") },\n'
                '      "/api/legacy": { target: "http://localhost:8000", rewrite: (p) => p.replace(/^\\/api\\/legacy/, "/api/v1/items/1") }\n'
                '    }\n'
                '  }\n'
                '};\n'
            ),
            'web/app.ts': (
                'const ADMIN_BASE = "/admin";\n'
                'export async function load(id: string) {\n'
                '  await fetch(`/proxy/v1/items/${id}`);\n'
                '  await fetch("/api/legacy");\n'
                '  await fetch(`${ADMIN_BASE}/stats`);\n'
                '  await fetch("/api/v1/nonexistent");\n'
                '}\n'
            ),
        })
        routes = by_det(res, 'route-drift')
        self.assertEqual([c['channel'] for c in routes], ['GET /api/v1/nonexistent'])

    # Bug it catches: Python BaseHTTPRequestHandler regex/suffix-tuple dispatch failing to normalize route matches.
    def test_route_py_http_handler_regex_and_suffix_tuple(self):
        res = load_and_scan({
            'server/handler.py': (
                'import re\n'
                'class Handler:\n'
                '    def do_GET(self):\n'
                '        if self.path.endswith(("/api/health", "/api/ready")):\n'
                '            return 200\n'
                '        if re.fullmatch(r"/api/(alpha|beta)/([^/]+)", self.path):\n'
                '            return 200\n'
            ),
            'web/probe.ts': (
                'export async function probe() {\n'
                '  await fetch("/api/health");\n'
                '  await fetch("/api/alpha/123");\n'
                '  await fetch("/api/gamma/123");\n'
                '}\n'
            ),
        })
        routes = by_det(res, 'route-drift')
        self.assertEqual([c['channel'] for c in routes], ['GET /api/gamma/123'])


class ContractAuditPayloadTests(unittest.TestCase):
    # Bug it catches: payload-key-drift missing asymmetric request/response mismatches or flagging optional/extra fields.
    def test_payload_key_drift_positive_and_negative(self):
        res = load_and_scan({
            'server/items.py': (
                'from pydantic import BaseModel, ConfigDict\n'
                'from fastapi import FastAPI\n'
                'app = FastAPI()\n'
                'class CreateItem(BaseModel):\n'
                '    model_config = ConfigDict(extra="forbid")\n'
                '    name: str\n'
                '    note: str | None = None\n'
                '@app.post("/api/items")\n'
                'def create_item(body: CreateItem):\n'
                '    return {"id": 1, "unusedExtra": True}\n'
                '@app.post("/api/incheck")\n'
                'def incheck(body):\n'
                '    if "note" in body:\n'
                '        _ = body["note"]\n'
                '    if "title" not in body:\n'
                '        return {"error": "missing"}\n'
                '    return {"id": 1}\n'
            ),
            'web/items.ts': (
                'export async function create() {\n'
                '  const res = await fetch("/api/items", {\n'
                '    method: "POST",\n'
                '    body: JSON.stringify({ rogueKey: "x" }),\n'
                '  });\n'
                '  const data = await res.json();\n'
                '  return data.id + data.missingField + (data?.maybeField || 0);\n'
                '}\n'
                'export async function checkIn() {\n'
                '  await fetch("/api/incheck", {\n'
                '    method: "POST",\n'
                '    body: JSON.stringify({ other: "a" }),\n'
                '  });\n'
                '}\n'
            ),
            # Bug it catches: unmasked ${BASE} braces truncating JS handler blocks and dropping req.body / res.json.
            'server/tpl.js': (
                'const BASE = "/api";\n'
                'app.post(`${BASE}/tpl`, (req, res) => {\n'
                '  const { label } = req.body;\n'
                '  res.json({ id: 1 });\n'
                '});\n'
            ),
            'web/tpl.ts': (
                'export async function callTpl() {\n'
                '  const r = await fetch("/api/tpl", { method: "POST", body: JSON.stringify({ x: 1 }) });\n'
                '  const d = await r.json();\n'
                '  return d.id;\n'
                '}\n'
            ),
        })
        payloads = {(c['channel'], c['slot'], c['condition'], c['priority']) for c in by_det(res, 'payload-key-drift')}
        self.assertEqual(payloads, {
            ('POST /api/items', 'req:name', 'Missing requirement', 'P1'),
            ('POST /api/items', 'rej:rogueKey', 'Breaks call', 'P1'),
            ('POST /api/items', 'resp:missingField', 'Incompatible response', 'P2'),
            ('POST /api/incheck', 'req:title', 'Missing requirement', 'P1'),
            ('POST /api/tpl', 'req:label', 'Missing requirement', 'P1'),
        })

    # Bug it catches: false positives on open shapes (JS spread, Object.assign, Python **kwargs, getattr, non-strict model).
    def test_payload_open_shapes_bail_out(self):
        res = load_and_scan({
            'server/open.py': (
                'from fastapi import FastAPI\n'
                'app = FastAPI()\n'
                '@app.post("/api/kwargs")\n'
                'def kw_handler(body, **kwargs):\n'
                '    return {"id": body["req"]}\n'
                '@app.post("/api/getattr")\n'
                'def ga_handler(body):\n'
                '    return {"id": getattr(body, "req")}\n'
                '@app.post("/api/spread")\n'
                'def sp_handler(body):\n'
                '    base = {"id": 1}\n'
                '    return {**base, "x": body["req"]}\n'
            ),
            'server/express.js': (
                'app.post("/api/jssp", (req, res) => {\n'
                '  const extra = {};\n'
                '  const { reqKey } = req.body;\n'
                '  res.json({ id: 1, ...extra });\n'
                '});\n'
                'app.post("/api/assign", (req, res) => {\n'
                '  const { reqKey } = req.body;\n'
                '  res.json(Object.assign({}, req.body));\n'
                '});\n'
            ),
            'web/open.ts': (
                'export async function callAll(extra: any) {\n'
                '  const r1 = await fetch("/api/kwargs", { method: "POST", body: JSON.stringify({ a: 1 }) });\n'
                '  const d1 = await r1.json(); d1.ghost;\n'
                '  const r2 = await fetch("/api/getattr", { method: "POST", body: JSON.stringify({ a: 1 }) });\n'
                '  const d2 = await r2.json(); d2.ghost;\n'
                '  const r3 = await fetch("/api/spread", { method: "POST", body: JSON.stringify({ a: 1 }) });\n'
                '  const d3 = await r3.json(); d3.ghost;\n'
                '  const r4 = await fetch("/api/jssp", { method: "POST", body: JSON.stringify({ ...extra }) });\n'
                '  const d4 = await r4.json(); d4.ghost;\n'
                '  const r5 = await fetch("/api/assign", { method: "POST", body: JSON.stringify({ a: 1 }) });\n'
                '  const d5 = await r5.json(); d5.ghost;\n'
                '}\n'
            ),
        })
        self.assertEqual(by_det(res, 'payload-key-drift'), [])


class ContractAuditCliTests(unittest.TestCase):
    # Bug it catches: cli-flag-drift missing unknown flags on argparse, Node parseArgs, closed shell case,
    # subparser scoping, or suffix-tuple dispatch/resolution; or failing to bail out on open parsers / $@ / ambiguous basename.
    def test_cli_flag_drift_all_parsers_and_bailouts(self):
        res = load_and_scan({
            'tools/svc_a/worker.py': (
                'import argparse\n'
                'p = argparse.ArgumentParser()\n'
                'p.add_argument("--verbose", action="store_true")\n'
                'sub = p.add_subparsers()\n'
                'st = sub.add_parser("start")\n'
                'st.add_argument("--color", action=argparse.BooleanOptionalAction)\n'
                'sp = sub.add_parser("stop")\n'
                'sp.add_argument("--force", action="store_true")\n'
                'p.parse_args()\n'
            ),
            'tools/svc_b/worker.py': (
                'import argparse\n'
                'p = argparse.ArgumentParser()\n'
                'p.add_argument("--only-b")\n'
                'p.parse_args()\n'
            ),
            'tools/suffix_cli.py': (
                'import sys\n'
                'for arg in sys.argv[1:]:\n'
                '    if arg.endswith(("--dry-run", "--verbose")):\n'
                '        pass\n'
            ),
            'tools/known_args.py': (
                'import argparse\n'
                'p = argparse.ArgumentParser()\n'
                'p.add_argument("--a")\n'
                'p.parse_known_args()\n'
            ),
            'tools/node_strict.mjs': (
                'import { parseArgs } from "node:util";\n'
                'parseArgs({ options: { port: { type: "string" } } });\n'
            ),
            'tools/node_loose.mjs': (
                'import { parseArgs } from "node:util";\n'
                'parseArgs({ strict: false, options: { port: { type: "string" } } });\n'
            ),
            'tools/closed.sh': (
                '#!/usr/bin/env bash\n'
                'case "$1" in\n'
                '  --quiet)\n'
                '    echo q ;;\n'
                '  -*)\n'
                '    echo "unknown"\n'
                '    exit 1 ;;\n'
                'esac\n'
            ),
            'tools/forward.sh': (
                '#!/usr/bin/env bash\n'
                'exec other "$@"\n'
            ),
            'app/caller.py': (
                'import subprocess, sys\n'
                'from pathlib import Path\n'
                'HERE = Path(__file__).parent\n'
                'subprocess.run([sys.executable, str(HERE / "svc_a" / "worker.py"), "--verbose", "start", "--no-color"])\n'
                'subprocess.run([sys.executable, str(HERE / "svc_a" / "worker.py"), "stop", "--no-color"])\n'
                'subprocess.run([sys.executable, "worker.py", "--bogus"])\n'
                'subprocess.run([sys.executable, "tools/suffix_cli.py", "--dry-run", "--typo-flag"])\n'
                'subprocess.run([sys.executable, "tools/known_args.py", "--extra"])\n'
                'subprocess.run(["node", "tools/node_strict.mjs", "--bad-node"])\n'
                'subprocess.run(["node", "tools/node_loose.mjs", "--any"])\n'
                'subprocess.run(["bash", "tools/closed.sh", "--nope"])\n'
                'subprocess.run(["bash", "tools/forward.sh", "--any"])\n'
            ),
        })
        cli = {(c['producer']['path'], c['witness']['flag']) for c in by_det(res, 'cli-flag-drift')}
        self.assertEqual(cli, {
            ('tools/svc_a/worker.py', '--no-color'),
            ('tools/suffix_cli.py', '--typo-flag'),
            ('tools/node_strict.mjs', '--bad-node'),
            ('tools/closed.sh', '--nope'),
        })


class ContractAuditEnvTests(unittest.TestCase):
    # Bug it catches: env-name-drift missing two-orphan siblings across config files or launcher->child mismatches,
    # or flooding on ambient OS/CI vars, single undeclared envs, ambiguous ties, or cross-namespace names.
    def test_env_name_drift_two_orphan_launcher_and_negatives(self):
        res = load_and_scan({
            '.env.example': 'MYAPP_API_TOKEN=secret\nAMB_ONE_FLAG=1\nAMB_TWO_FLAG=1\nALPHA_SHARED_KEY=x\n',
            'Dockerfile': 'FROM python:3.12\nENV DOCKER_CACHE_MODE=fast\n',
            'docker-compose.yml': 'services:\n  web:\n    environment:\n      - COMPOSE_RETRY_LIMIT=3\n',
            'ops/app.service': '[Service]\nEnvironment="SVC_QUEUE_NAME=main"\n',
            'ops/com.example.plist': (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<plist version="1.0"><dict>'
                '<key>EnvironmentVariables</key>'
                '<dict><key>PLIST_SYNC_INTERVAL</key><string>30</string></dict>'
                '</dict></plist>\n'
            ),
            'app/config.py': (
                'import os\n'
                'a = os.getenv("MYAPP_API_TOKN")\n'
                'b = os.getenv("DOCKER_CACHE_MOD")\n'
                'c = os.getenv("COMPOSE_RETRY_LIMT")\n'
                'd = os.getenv("SVC_QUEUE_NAM")\n'
                'opt = os.getenv("OPTIONAL_UNDECLARED_VAR")\n'
                'amb = os.getenv("AMB_ONX_FLAG")\n'
                'ns = os.getenv("BETA_SHARED_KEY")\n'
                'ci = os.getenv("GITHUB_TOKEN")\n'
                'p = os.getenv("PATH")\n'
            ),
            # Separate consumer file so all 5 config formats are verified without hitting PER_FILE=4 on app/config.py.
            'app/sync.py': 'import os\ne = os.getenv("PLIST_SYNC_INTRVAL")\n',
            'app/child.py': 'import os\ntok = os.getenv("LAUNCH_AUTH_KEY")\n',
            'app/launcher.py': (
                'import subprocess, sys\n'
                'subprocess.run([sys.executable, "app/child.py"], env={"LAUNCH_AUTH_KYE": "1"})\n'
            ),
        })
        pairs = {(c['witness']['subtype'], c['witness']['writtenName'], c['witness']['readName'])
                 for c in by_det(res, 'env-name-drift')}
        self.assertEqual(pairs, {
            ('two-orphan', 'MYAPP_API_TOKEN', 'MYAPP_API_TOKN'),
            ('two-orphan', 'DOCKER_CACHE_MODE', 'DOCKER_CACHE_MOD'),
            ('two-orphan', 'COMPOSE_RETRY_LIMIT', 'COMPOSE_RETRY_LIMT'),
            ('two-orphan', 'SVC_QUEUE_NAME', 'SVC_QUEUE_NAM'),
            ('two-orphan', 'PLIST_SYNC_INTERVAL', 'PLIST_SYNC_INTRVAL'),
            ('launcher-child', 'LAUNCH_AUTH_KYE', 'LAUNCH_AUTH_KEY'),
        })


class ContractAuditCoreTests(unittest.TestCase):
    # Bug it catches: --area hiding cross-area pairs or mutating pairId/evidence, symmetric instead of directed pair IDs,
    # or missing PER_FILE=4 / PER_DETECTOR=24 quotas.
    def test_area_invariance_directed_pair_id_and_quotas(self):
        # Directed pairId must differ when producer and consumer are swapped.
        id1 = scan.directed_pair_id('proj', 'route-drift', 'GET /api/x', 'a.py', 'fn_a', 'b.ts', 'fn_b', 'slot')
        id2 = scan.directed_pair_id('proj', 'route-drift', 'GET /api/x', 'b.ts', 'fn_b', 'a.py', 'fn_a', 'slot')
        self.assertNotEqual(id1, id2)

        # Area invariance across cross-area producer/consumer pair.
        mapping = {
            'backend/api.py': (
                'from fastapi import FastAPI\n'
                'app = FastAPI()\n'
                '@app.get("/api/ok")\n'
                'def ok(): return {"a": 1}\n'
            ),
            'frontend/app.ts': (
                'export async function run() {\n'
                '  await fetch("/api/ok");\n'
                '  await fetch("/api/gone");\n'
                '}\n'
            ),
        }
        full = load_and_scan(mapping, project='inv')
        by_be = load_and_scan(mapping, project='inv', area='backend')
        by_fe = load_and_scan(mapping, project='inv', area='frontend')
        self.assertEqual(len(full['candidates']), 1)
        self.assertEqual(by_be['candidates'], full['candidates'])
        self.assertEqual(by_fe['candidates'], full['candidates'])

        # Quotas: PER_FILE=4 and PER_DETECTOR=24.
        quota_files = {
            'server/api.py': (
                'from fastapi import FastAPI\n'
                'app = FastAPI()\n'
                '@app.get("/api/alive")\n'
                'def alive(): return {"ok": True}\n'
            ),
        }
        for i in range(10):
            calls = '\n'.join(f'  await fetch("/api/miss_{i}_{j}");' for j in range(6))
            quota_files[f'web/c{i}.ts'] = f'export async function f{i}() {{\n{calls}\n}}\n'
        quota_files['web/alive.ts'] = 'export async function alive() { await fetch("/api/alive"); }\n'
        qres = load_and_scan(quota_files, project='quota')
        self.assertEqual(len(qres['candidates']), scan.PER_DETECTOR)
        counts = {}
        for c in qres['candidates']:
            counts[c['path']] = counts.get(c['path'], 0) + 1
        self.assertTrue(all(v <= scan.PER_FILE for v in counts.values()))
        self.assertGreater(qres['coverage']['suppressed'].get('fileQuota', 0), 0)
        self.assertGreater(qres['coverage']['suppressed'].get('detectorQuota', 0), 0)

    # Bug it catches: AuditSpec accepting invalid detector IDs, kinds, conditions, fixes, or omitting mandatory spans/fields.
    def test_audit_spec_and_judge_output_validation(self):
        srv_src = (
            'from fastapi import FastAPI\n'
            'app = FastAPI()\n'
            '@app.get("/api/ok")\n'
            'def ok():\n'
            '    return {"ok": True}\n'
        )
        cli_src = (
            'export async function go() {\n'
            '  await fetch("/api/ok");\n'
            '  await fetch("/api/gone");\n'
            '}\n'
        )
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {'server/api.py': srv_src, 'web/go.ts': cli_src})
            sha = commit_all(repo)
            meta, cands = ca.scan_candidates(repo, sha, 'demo', None, None, None)
            self.assertEqual(len(cands), 1)
            cand = cands[0]
            pid = cand['id']
            dossier_path = os.path.join(repo, 'dossier.json')
            with open(dossier_path, 'w', encoding='utf-8') as fh:
                json.dump({**meta, 'candidates': cands}, fh)

            def run_judge(block):
                tpath = os.path.join(repo, 'judge.txt')
                with open(tpath, 'w', encoding='utf-8') as fh:
                    fh.write(block)
                return json.loads(ca.check_judge_output(repo, sha, dossier_path, tpath))

            p_loc = f"{cand['producer']['path']}:{cand['producer']['line']}-{cand['producer']['endLine']} | {cand['producer']['symbol']}"
            c_loc = f"{cand['consumer']['path']}:{cand['consumer']['line']}-{cand['consumer']['endLine']} | {cand['consumer']['symbol']}"
            p_q = quote_lines(srv_src, cand['producer']['line'], cand['producer']['endLine'])
            c_q = quote_lines(cli_src, cand['consumer']['line'], cand['consumer']['endLine'])

            good = (
                f'FINDING: {pid}\n'
                'KIND: HTTP/WS route\n'
                'CONDITION: Breaks call\n'
                'FIX: ALIGN-CONSUMER\n'
                'SUMMARY: Client calls missing route /api/gone\n'
                'MISMATCH: Server exposes /api/ok only, not /api/gone\n'
                'IMPACT: Request returns 404 at runtime\n'
                f'PRODUCER: {p_loc}\n'
                'PRODUCER QUOTE:\n'
                f'{p_q}\n'
                'END QUOTE\n'
                f'CONSUMER: {c_loc}\n'
                'CONSUMER QUOTE:\n'
                f'{c_q}\n'
                'END QUOTE\n'
                'END FINDING\n'
                'CARD: Align client route to /api/ok\n'
                f'FOR: {pid}\n'
                'Update the fetch path and add a cross-boundary test.\n'
                'END CARD\n'
            )
            ok_out = run_judge(good)
            self.assertEqual(len(ok_out['findings']), 1)
            self.assertEqual(len(ok_out['cards']), 1)
            self.assertEqual(ok_out['textKeys'], ['summary', 'mismatch', 'impact'])

            # Invalid mutations must all be rejected into skipped.
            mutations = [
                good.replace('KIND: HTTP/WS route', 'KIND: BadKind'),
                good.replace('CONDITION: Breaks call', 'CONDITION: BadCond'),
                good.replace('FIX: ALIGN-CONSUMER', 'FIX: DELETE'),
                good.replace('MISMATCH: Server exposes /api/ok only, not /api/gone\n', ''),
                good.replace('IMPACT: Request returns 404 at runtime\n', ''),
                good.replace(f'CONSUMER: {c_loc}\nCONSUMER QUOTE:\n{c_q}\nEND QUOTE\n', ''),
                good.replace(pid, 'unknown-det:0123456789abcdef'),
            ]
            for bad in mutations:
                bad_out = run_judge(bad)
                self.assertEqual(bad_out['findings'], [])
                self.assertTrue(bad_out['skipped'])

    # Bug it catches: verify_finding failing to replay stdin findings accurately across Verified, Still present,
    # and Could not verify (empty/malformed JSON, mismatched pairId, missing file, parse error, open shape, ambiguous).
    def test_verify_finding_stdin_replay_and_cli_smoke(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {
                'server/api.py': (
                    'from pydantic import BaseModel\n'
                    'from fastapi import FastAPI\n'
                    'app = FastAPI()\n'
                    'class ItemIn(BaseModel):\n'
                    '    name: str\n'
                    '@app.get("/api/ok")\n'
                    'def ok(): return {"ok": True}\n'
                    '@app.get("/api/orders")\n'
                    'def orders(): return {"items": []}\n'
                    '@app.post("/api/items")\n'
                    'def create_item(body: ItemIn):\n'
                    '    return {"id": 1}\n'
                ),
                'web/app.ts': (
                    'export async function go() {\n'
                    '  await fetch("/api/ok");\n'
                    '  await fetch("/api/orders", { method: "DELETE" });\n'
                    '  await fetch("/api/items", { method: "POST", body: JSON.stringify({ x: 1 }) });\n'
                    '}\n'
                ),
                'tools/tool.py': (
                    'import argparse\n'
                    'p = argparse.ArgumentParser()\n'
                    'p.add_argument("--ok")\n'
                    'p.parse_args()\n'
                ),
                'tools/worker.py': (
                    'import argparse\n'
                    'p = argparse.ArgumentParser()\n'
                    'sub = p.add_subparsers()\n'
                    'st = sub.add_parser("start")\n'
                    'st.add_argument("--color", action=argparse.BooleanOptionalAction)\n'
                    'sp = sub.add_parser("stop")\n'
                    'sp.add_argument("--force", action="store_true")\n'
                    'p.parse_args()\n'
                ),
                'app/run.py': (
                    'import subprocess, sys\n'
                    'subprocess.run([sys.executable, "tools/tool.py", "--bad"])\n'
                    'subprocess.run([sys.executable, "tools/worker.py", "start", "--no-color"])\n'
                    'subprocess.run([sys.executable, "tools/worker.py", "stop", "--no-color"])\n'
                ),
                '.env.example': 'SVC_API_TOKEN=1\n',
                'app/cfg.py': 'import os\nv = os.getenv("SVC_API_TOKN")\n',
            })
            sha1 = commit_all(repo, 'initial')
            cli = subprocess.run(
                [sys.executable, os.path.join(HERE, 'contractaudit.py'), '--repo', repo, '--sha', sha1, '--project', 'demo'],
                capture_output=True, text=True, check=True,
            )
            doc = json.loads(cli.stdout)
            by_d = {c['detector']: c for c in doc['candidates']}
            route_f = {'pairId': by_d['route-drift']['id'], **{k: by_d['route-drift'][k] for k in ('producer', 'consumer', 'witness')}}
            payload_f = {'pairId': by_d['payload-key-drift']['id'], **{k: by_d['payload-key-drift'][k] for k in ('producer', 'consumer', 'witness')}}
            cli_by_script = {c['witness']['script']: c for c in doc['candidates'] if c['detector'] == 'cli-flag-drift'}
            cli_f = {'pairId': cli_by_script['tools/tool.py']['id'], **{k: cli_by_script['tools/tool.py'][k] for k in ('producer', 'consumer', 'witness')}}
            sub_cli_f = {'pairId': cli_by_script['tools/worker.py']['id'], **{k: cli_by_script['tools/worker.py'][k] for k in ('producer', 'consumer', 'witness')}}
            env_f = {'pairId': by_d['env-name-drift']['id'], **{k: by_d['env-name-drift'][k] for k in ('producer', 'consumer', 'witness')}}

            def verify(sha, finding_obj, raw_stdin=None):
                payload = raw_stdin if raw_stdin is not None else json.dumps(finding_obj)
                with patch('sys.stdin', io.StringIO(payload)):
                    return json.loads(ca.verify_finding(
                        repo, sha, 'demo', finding_obj['pairId'],
                        finding_obj['producer']['path'], finding_obj['consumer']['path'],
                    ))

            # Still present at sha1.
            self.assertEqual(verify(sha1, route_f)['status'], 'Still present')
            self.assertEqual(verify(sha1, payload_f)['status'], 'Still present')
            self.assertEqual(verify(sha1, cli_f)['status'], 'Still present')
            self.assertEqual(verify(sha1, sub_cli_f)['status'], 'Still present')
            self.assertEqual(verify(sha1, env_f)['status'], 'Still present')

            # CLI smoke for --verify-finding reading from stdin.
            vcli = subprocess.run(
                [sys.executable, os.path.join(HERE, 'contractaudit.py'), '--repo', repo, '--sha', sha1,
                 '--project', 'demo', '--verify-finding', route_f['pairId']],
                input=json.dumps(route_f), capture_output=True, text=True, check=True,
            )
            self.assertEqual(json.loads(vcli.stdout)['status'], 'Still present')

            # Unreadable / malformed / mismatched witnesses -> Could not verify.
            self.assertEqual(verify(sha1, route_f, raw_stdin='')['status'], 'Could not verify')
            self.assertEqual(verify(sha1, route_f, raw_stdin='{not-json')['status'], 'Could not verify')
            bad_id = dict(route_f, pairId='route-drift:0000000000000000')
            self.assertEqual(verify(sha1, bad_id, raw_stdin=json.dumps(route_f))['status'], 'Could not verify')

            # A comment naming --no-color or its presence in another subparser must not verify stop --no-color.
            write_files(repo, {
                'tools/worker.py': (
                    'import argparse\n'
                    '# --no-color is only for start, not stop\n'
                    'p = argparse.ArgumentParser()\n'
                    'sub = p.add_subparsers()\n'
                    'st = sub.add_parser("start")\n'
                    'st.add_argument("--color", action=argparse.BooleanOptionalAction)\n'
                    'sp = sub.add_parser("stop")\n'
                    'sp.add_argument("--force", action="store_true")\n'
                    'p.parse_args()\n'
                ),
            })
            sha_comment = commit_all(repo, 'comment only')
            self.assertEqual(verify(sha_comment, sub_cli_f)['status'], 'Still present')

            # Fix all five findings -> Verified (worker keeps valid start --no-color while removing stop --no-color).
            write_files(repo, {
                'server/api.py': (
                    'from pydantic import BaseModel\n'
                    'from fastapi import FastAPI\n'
                    'app = FastAPI()\n'
                    'class ItemIn(BaseModel):\n'
                    '    name: str\n'
                    '@app.get("/api/ok")\n'
                    'def ok(): return {"ok": True}\n'
                    '@app.delete("/api/orders")\n'
                    'def orders(): return {"items": []}\n'
                    '@app.post("/api/items")\n'
                    'def create_item(body: ItemIn):\n'
                    '    return {"id": 1}\n'
                ),
                'web/app.ts': (
                    'export async function go() {\n'
                    '  await fetch("/api/ok");\n'
                    '  await fetch("/api/orders", { method: "DELETE" });\n'
                    '  await fetch("/api/items", { method: "POST", body: JSON.stringify({ name: "ok" }) });\n'
                    '}\n'
                ),
                'tools/tool.py': (
                    'import argparse\n'
                    'p = argparse.ArgumentParser()\n'
                    'p.add_argument("--ok")\n'
                    'p.add_argument("--bad")\n'
                    'p.parse_args()\n'
                ),
                'app/run.py': (
                    'import subprocess, sys\n'
                    'subprocess.run([sys.executable, "tools/tool.py", "--bad"])\n'
                    'subprocess.run([sys.executable, "tools/worker.py", "start", "--no-color"])\n'
                ),
                'app/cfg.py': 'import os\nv = os.getenv("SVC_API_TOKEN")\n',
            })
            sha2 = commit_all(repo, 'fixed')
            self.assertEqual(verify(sha2, route_f)['status'], 'Verified')
            self.assertEqual(verify(sha2, payload_f)['status'], 'Verified')
            self.assertEqual(verify(sha2, cli_f)['status'], 'Verified')
            self.assertEqual(verify(sha2, sub_cli_f)['status'], 'Verified')
            self.assertEqual(verify(sha2, env_f)['status'], 'Verified')

            # Open shape, ambiguous route witness, parse error, and deleted file -> Could not verify.
            write_files(repo, {
                'server/api.py': (
                    'from pydantic import BaseModel\n'
                    'from fastapi import FastAPI\n'
                    'app = FastAPI()\n'
                    'class ItemIn(BaseModel):\n'
                    '    name: str\n'
                    '@app.post("/api/items")\n'
                    'def create_item(body: ItemIn, **kwargs):\n'
                    '    return {"id": 1}\n'
                ),
                'tools/tool.py': 'def broken(:\n',
            })
            os.remove(os.path.join(repo, '.env.example'))
            sha3 = commit_all(repo, 'open and broken')
            self.assertEqual(verify(sha3, payload_f)['status'], 'Could not verify')
            self.assertEqual(verify(sha3, cli_f)['status'], 'Could not verify')
            self.assertEqual(verify(sha3, env_f)['status'], 'Could not verify')

            write_files(repo, {
                'server/api.py': (
                    'from pydantic import BaseModel\n'
                    'from fastapi import FastAPI\n'
                    'app = FastAPI()\n'
                    'class ItemIn(BaseModel):\n'
                    '    name: str\n'
                    '@app.post("/api/items")\n'
                    'def create_item_a(body: ItemIn):\n'
                    '    return {"id": 1}\n'
                    '@app.post("/api/items")\n'
                    'def create_item_b(body: ItemIn):\n'
                    '    return {"id": 2}\n'
                ),
            })
            sha4 = commit_all(repo, 'ambiguous')
            self.assertEqual(verify(sha4, payload_f)['status'], 'Could not verify')


if __name__ == '__main__':
    unittest.main()
