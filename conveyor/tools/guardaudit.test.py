# SPDX-License-Identifier: Apache-2.0
"""Labelled Guard Conflicts corpus. Run with python3 conveyor/tools/guardaudit.test.py."""
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

import auditcommon
import guardaudit_scan as audit

# Each row is an independent contract. True means the caller must work under this guard.
# False includes intentional differences between independent policies with similar names.
ENUMS = [
    (True, 'action', 'open', 'archive'),
    (True, 'flag', '--check', '--fix'),
    (True, 'sandbox', 'read', 'append'),
    (True, 'export_format', 'csv', 'json'),
    (True, 'deploy_target', 'local', 'remote'),
    (True, 'queue_op', 'add', 'retry'),
    (True, 'sort_order', 'asc', 'desc'),
    (True, 'log_level', 'info', 'trace'),
    (True, 'cache_mode', 'reuse', 'refresh'),
    (True, 'view_kind', 'list', 'grid'),
    (False, 'editor_theme', 'light', 'dark'),  # separate editor installs
]
PATHS = [
    (True, 'area', 'app/[slug]'),
    (True, 'source_dir', 'src/(group)'),
    (True, 'package_dir', 'lib/@scope'),
    (True, 'asset', 'icons/dark mode'),
    (True, 'locale', 'en_US'),
    (True, 'page_dir', 'pages/[...rest]'),
    (True, 'branch', 'release/2.0'),
    (True, 'tag', 'v1+build'),
    (True, 'workspace', 'team-1'),
    (True, 'mount', 'app/:id'),
    (False, 'folder', '../private'),
    (False, 'repo', 'src/main'),
]
# Consumer and producer limits, in the unit named by the constant.
CAPS = [
    (True, 'UPLOAD_MIB', 20, 25),
    (True, 'WAVE_CARDS', 15, 40),
    (True, 'POLL_MS', 200, 500),
    (True, 'BODY_BYTES', 4096, 8192),
    (True, 'PREVIEW_KIB', 64, 128),
    (True, 'BUILD_SECONDS', 30, 90),
    (True, 'ATTACHMENT_MIB', 5, 10),
    (True, 'QUEUE_CARDS', 8, 16),
    (True, 'RETRY_MS', 50, 100),
    (True, 'LOG_BYTES', 1024, 2048),
    (False, 'BANNER_BYTES', 100, 100),
    (False, 'SESSION_SECONDS', 60, 15),  # independent expiry policies
]
HEADERS = [
    (True, '/export', 'content-type', 'text/csv', 'application/json'),
    (True, '/upload', 'content-type', 'image/png', 'image/webp'),
    (True, '/events', 'content-type', 'text/event-stream', 'text/plain'),
    (True, '/report', 'content-type', 'application/pdf', 'text/html'),
    (True, '/feed', 'content-type', 'application/xml', 'text/xml'),
    (True, '/plan', 'csp', "img-src 'none'", 'img-src data:'),
    (True, '/help', 'csp', "style-src 'none'", "style-src 'self'"),
    (True, '/home', 'csp', "script-src 'none'", "script-src 'self'"),
    (True, '/post', 'origin', 'https://app.example.com', 'https://example.com'),
    (True, '/get', 'origin', 'https://example.com', 'https://app.example.com'),
    (False, '/login', 'origin', 'https://example.com', 'https://example.com'),
    (False, '/docs', 'content-type', 'text/html', 'application/json'),  # content negotiation
]


def corpus():
    # Rank 24 intentional rejections first on ties so reporting them drops precision below half.
    for route in ('/admin', '/billing', '/logs', '/keys', '/users', '/jobs', '/files', '/settings'):
        for key, allowed, actual in [('lane', 'read-only', 'write'), ('auth_method', 'token', 'anonymous')]:
            yield (False, 'json', f'{{"route":"{route}", "allowed_{key}":["{allowed}"]}}',
                   'js', f'send({{url:"{route}", {key}:"{actual}"}})')
        yield (False, 'json', f'{{"route":"{route}", "path_pattern":"^[a-z/]+$"}}',
               'js', f'send({{url:"{route}", path:"../private"}})')
    for label, key, allowed, actual in ENUMS:
        if key in ('action', 'flag'):
            yield (label, 'py', f'def submit({key}):\n    if {key} not in ("{allowed}",): reject()',
                   'py', f'from GUARD_MODULE import submit\nsubmit("{actual}")')
        else:
            yield (label, 'toml', f'rule = {{route="/edit", allowed_{key} = ["{allowed}"]}}',
                   'ts', f'send({{url:"/edit", {key}: "{actual}"}})')
    for label, key, actual in PATHS:
        yield (label, 'py', f'if path == "/build":\n    if not re.fullmatch(r"^[a-z/]+$", {key}): reject()',
               'yaml', f'{{route: "/build", {key}: "{actual}"}}')
    for label, key, limit, actual in CAPS:
        yield label, 'sh', f'MAX_{key}={limit}', 'js', f'const MAX_{key} = {actual};'
    for label, route, name, expected, actual in HEADERS:
        yield (label, 'py', f'@app.post("{route}")\ndef handle():\n    required_{name.replace("-", "_")} = "{expected}"',
               'html', f'<script>fetch("{route}", {{headers: {{"{name}":"{actual}"}}}})</script>')
    yield (True, 'py', 'mode = os.getenv("BUILD_MODE")\nif mode not in ("fast", "full"): reject()',
           'sh', 'export OTHER_MODE="debug"\nexport BUILD_MODE="slow"')
    yield True, 'py', 'if tool_name not in {"Read", "Edit"}: reject()', 'json', '{"matcher":"Read|Write"}'
    yield True, 'js', 'if (!["start"].includes(event)) reject({route:"/run"})', 'yml', '{route: "/run", event: "stop"}'


def source(path, text):
    return auditcommon.ScannedFile(path, auditcommon.detect_lang(path, text, audit.CONFIG),
                                   text, tuple(text.splitlines()), True)


class GuardAudit(unittest.TestCase):
    def test_top_40_counts_wrong_pairings_and_unlabelled_hits_as_misses(self):
        positives = set()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for n, (label, ext, guard, other, caller) in enumerate(corpus()):
                left, right = f'guard{n:03}.{ext}', f'caller{n:03}.{other}'
                (root / left).write_text(guard)
                (root / right).write_text(caller.replace('GUARD_MODULE', Path(left).stem))
                if label:
                    positives.add((left, right))
            env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
            for args in [('init', '-q'), ('add', '.'), ('write-tree',)]:
                tree = subprocess.check_output(['git', *args], cwd=root, env=env, text=True).strip()
            (root / left).write_text('')
            hits, _ = audit.scan_repo(tmp, tree, 'demo')
        self.assertGreaterEqual(len(hits), 40)
        pairs = []
        for hit in hits:
            self.assertTrue(hit['verifiable'])
            self.assertRegex(hit['id'], r'^(guard-blocks-feature|guard-contradiction):[0-9a-f]{16}$')
            proof = hit['witness']
            expected = proof['expected']
            conflict, = proof['conflicts']
            actual = conflict['actual']
            if proof['kind'] == 'enum':
                self.assertNotIn(actual, expected)
            elif proof['kind'] == 'regex':
                self.assertIsNone(re.fullmatch(expected, actual))
            elif proof['kind'] == 'cap':
                self.assertGreater(actual, expected)
            else:
                self.assertEqual(proof['kind'], 'header')
                self.assertNotEqual(actual, expected)
            pairs.append((hit['path'], conflict['caller']['path']))
        precision = len(set(pairs[:40]) & positives) / 40
        print(f'Guard Conflicts precision@40 = {precision:.1%}')
        self.assertGreaterEqual(precision, 0.5)
        self.assertFalse(positives.difference(pairs))

    def test_upload_body_and_viewer_compare_byte_products_only_within_one_flow(self):
        viewer = source('viewer.py', 'TERM_FILE_MAX_BYTES = 20 * 1024 * 1024  # 20 MiB')
        upload = source('upload.py', 'TERM_UPLOAD_BODY = 25 * 1024 * 1024\nOTHER_UPLOAD_BODY = 50 * 1024 * 1024')
        hit, = audit.scan([viewer, upload], 'demo')
        proof = hit['witness']
        self.assertEqual(proof['expected'], 20 << 20)
        conflict, = proof['conflicts']
        self.assertEqual(conflict['actual'], 25 << 20)

    def test_action_guard_only_pairs_with_calls_to_its_own_function(self):
        guard = source('server/base.py', '''
def setup_rules(action, args):
    if action not in ('split-limits', 'rules'):
        return None
''')
        caller = source('server/handler.py', '''
import base as _base
_base.setup_rules(action="save", args=[])
_base.setup_rules("rules", [])
other.setup_rules("delete", [])
''')
        hit, = audit.scan([guard, caller], 'demo')
        conflict, = hit['witness']['conflicts']
        self.assertEqual(conflict['actual'], 'save')
        self.assertEqual(hit['symbol'], 'server.base.setup_rules:action')

    def test_relative_import_binds_presets_call_to_routes_folder(self):
        root = Path(__file__).resolve().parents[2]
        caller = 'conveyor/pylib/control/presets.py'
        files = [source(path, (root / path).read_text())
                 for path in (caller, 'conveyor/pylib/control/routes.py')]
        literals = [(key, value) for kind, key, value, site in audit._sites(files)
                    if kind == 'literal' and site['path'] == caller]
        self.assertIn(('conveyor.pylib.control.routes.folder:home', ''), literals)

    def test_bare_field_names_do_not_join_independent_flows(self):
        guards = source('rules.py', '''
if kind not in ('add', 'create'): reject()
allowed_actions = ["open"]
if not re.fullmatch(r"[a-z]+", source): reject()
area_pattern = "[a-z]+"
''')
        js = source('validate.js', 'if (!["start"].includes(event)) reject()')
        caller = source('plan.sh', """emit '{kind:"start", action:"save", source:"A", area:"B", event:"end"}'""")
        self.assertEqual([], audit.scan([guards, js, caller], 'demo'))

    def test_security_boundaries_dynamic_lists_and_unrelated_flows_are_quiet(self):
        guards = source('rules.py', '''
if auth_method not in ["token"]: reject(route="/read")
if action not in ["open", dynamic]: reject(route="/write")
if not re.fullmatch(r"(a+)+$", token): reject(route="/read")
if not re.fullmatch(r"[a-z/]+", path): reject(route="/read")
MAX_UPLOAD_MIB = 20
''')
        policy = source('policy.json', '{"route":"/read", "allowed_actions":["get"], "allowed_lane":["read-only"]}')
        self.assertEqual([], audit.scan([guards, policy, source('post.js', '''
send({route: "/write", action: "save"})
send({route: "/read", path: "../secret", lane: "write", auth_method: "anonymous", token: "abc"})
const MAX_UPLOAD_KIB = 25;
const MAX_AVATAR_MIB = 50;
''')], 'demo'))

    def test_line_shifts_keep_ids_and_caller_edits_change_proof_without_splitting_guard(self):
        def run(prefix, value):
            return audit.scan([source('rules.json', prefix + '{"route":"/edit","allowed_actions":["open"]}'),
                               source('submit.js', f'send({{url:"/edit",action:"{value}"}})\nsend({{url:"/edit",action:"save"}})')], 'demo')
        first, = run('', 'edit')
        moved, = run('\n', 'close')
        self.assertEqual(first['id'], moved['id'])
        self.assertNotEqual(first['evidenceFingerprint'], moved['evidenceFingerprint'])
        self.assertEqual([c['actual'] for c in first['witness']['conflicts']], ['edit', 'save'])

    def test_judge_summaries_cannot_claim_a_replayable_conflict(self):
        site = {'path': 'rule.py', 'line': 1, 'code': 'if locked: reject()'}
        for kind in ('guard-false-positive', 'guard-breaks-recovery'):
            item = audit.dossier('demo', kind, site, 'locked', 1)
            self.assertFalse(item['verifiable'])
            self.assertRegex(item['id'], rf'^{kind}:[0-9a-f]{{16}}$')
        with self.assertRaises(ValueError):
            audit.dossier('demo', audit.BLOCKS, site, 'locked', 1)


if __name__ == '__main__':
    unittest.main()
