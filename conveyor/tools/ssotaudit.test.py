# SPDX-License-Identifier: Apache-2.0
"""Tests for conveyor/tools/ssotaudit.py deterministic SSOT drift pre-scanner."""
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import ssotaudit as sa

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
        mode = 'wb' if isinstance(content, bytes) else 'w'
        kw = {} if isinstance(content, bytes) else {'encoding': 'utf-8'}
        with open(full, mode, **kw) as fh:
            fh.write(content)


def commit_all(root, msg='commit'):
    git(root, 'add', '-A')
    git(root, 'commit', '-q', '--allow-empty', '-m', msg)
    return git(root, 'rev-parse', 'HEAD')


HELPER_A = '''\
import re


def normalize_slug(raw_text):
    cleaned = raw_text.strip().lower()
    collapsed = re.sub(r"[^a-z0-9]+", "-", cleaned)
    trimmed = collapsed.strip("-")
    if not trimmed:
        return "default"
    return trimmed[:64]
'''

HELPER_B_DIVERGED = '''\
import re


def make_slug(input_val):
    value = input_val.strip().lower()
    dashed = re.sub(r"[^a-z0-9]+", "-", value)
    result = dashed.strip("-")
    if not result:
        return "untitled"
    return result[:32]
'''

HELPER_C_IDENTICAL = '''\
import re


def slugify_other(text_in):
    step1 = text_in.strip().lower()
    step2 = re.sub(r"[^a-z0-9]+", "-", step1)
    step3 = step2.strip("-")
    if not step3:
        return "default"
    return step3[:64]
'''


class SsotAuditTests(unittest.TestCase):
    # Bug it catches: nondeterministic JSON output across runs, or reading dirty working-tree/untracked files
    # instead of strictly reading tracked Git blobs at the pinned --sha.
    def test_deterministic_output_and_ignores_working_tree(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'sample-app')
            init_repo(repo)
            write_files(repo, {
                'src/a.py': HELPER_A + '\nMAX_RETRIES = 3\n',
                'src/b.py': HELPER_B_DIVERGED + '\nMAX_RETRIES = 5\n',
            })
            sha1 = commit_all(repo, 'v1')

            out1 = sa.scan_repo(repo, sha1, project='sample-app')
            out2 = sa.scan_repo(repo, sha1, project='sample-app')
            self.assertEqual(out1, out2, 'repeated scans of the same SHA must be byte-for-byte identical')

            # Dirty working tree + untracked files + a newer commit must not alter the pinned sha1 scan.
            write_files(repo, {
                'src/a.py': 'MAX_RETRIES = 999\n',
                'src/untracked.py': HELPER_A + '\nMAX_RETRIES = 777\n',
            })
            out3 = sa.scan_repo(repo, sha1, project='sample-app')
            self.assertEqual(out1, out3, 'working-tree edits and untracked files leaked into pinned SHA scan')

            commit_all(repo, 'v2')
            out4 = sa.scan_repo(repo, sha1, project='sample-app')
            self.assertEqual(out1, out4, 'later commits altered scan of an earlier pinned SHA')

    # Bug it catches: reading tracked 120000 symlinks, binary blobs (with NUL bytes or binary extensions),
    # vendored paths, or generated files instead of skipping them and reporting counts in `skipped`.
    def test_skips_symlinks_binaries_vendored_and_generated(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'skip-app')
            outside = os.path.join(tmp, 'secret.py')
            with open(outside, 'w', encoding='utf-8') as fh:
                fh.write(HELPER_B_DIVERGED + '\nMAX_RETRIES = 99\n')
            init_repo(repo)
            write_files(repo, {
                'src/real.py': HELPER_A + '\nMAX_RETRIES = 3\n',
                'src/null_blob.py': b'MAX_RETRIES = 9\n\x00\x01\x02binary\x00payload',
                'assets/logo.png': b'\x89PNG\r\n\x1a\n\x00\x00\x00',
                'vendor/pkg/dup.py': HELPER_B_DIVERGED + '\nMAX_RETRIES = 7\n',
                'node_modules/lib/dup.js': 'export const MAX_RETRIES = 8;\n',
                'src/schema_pb2.py': HELPER_B_DIVERGED + '\nMAX_RETRIES = 6\n',
                'src/gen_client.py': '# Code generated by tool. DO NOT EDIT.\n' + HELPER_B_DIVERGED + '\nMAX_RETRIES = 4\n',
            })
            os.symlink(outside, os.path.join(repo, 'src', 'escape_link.py'))
            sha = commit_all(repo, 'add-skippables')

            doc = json.loads(sa.scan_repo(repo, sha, project='skip-app'))
            self.assertEqual(doc['scannedFiles'], 1, f'only src/real.py should be scanned: {doc}')
            self.assertEqual(doc['skipped']['symlinks'], 1)
            self.assertEqual(doc['skipped']['binary'], 2)
            self.assertEqual(doc['skipped']['vendored'], 2)
            self.assertEqual(doc['skipped']['generated'], 2)
            self.assertEqual(doc['candidates'], [], 'skipped files must not produce SSOT drift candidates')

    # Bug it catches: missing structurally duplicated helpers with renamed variables/diverged literals,
    # or failing to rank diverged production copies above identical copies.
    def test_detects_duplicate_helpers_and_ranks_diverged_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'dup-app')
            init_repo(repo)
            ident_a = '''\
def format_amount(cents, currency):
    whole = cents // 100
    rem = abs(cents) % 100
    sign = "-" if cents < 0 else ""
    prefix = currency.upper().strip()
    return f"{sign}{prefix} {whole}.{rem:02d}"
'''
            ident_b = '''\
def render_amount(total, code):
    major = total // 100
    minor = abs(total) % 100
    neg = "-" if total < 0 else ""
    sym = code.upper().strip()
    return f"{neg}{sym} {major}.{minor:02d}"
'''
            write_files(repo, {
                'src/slug_a.py': HELPER_A,
                'src/slug_b.py': HELPER_B_DIVERGED,
                'src/money_a.py': ident_a,
                'src/money_b.py': ident_b,
            })
            sha = commit_all(repo, 'dups')

            doc = json.loads(sa.scan_repo(repo, sha, project='dup-app'))
            dups = [c for c in doc['candidates'] if c['kind'] == 'duplicate-helper']
            self.assertEqual(len(dups), 2, f'expected 2 duplicate-helper groups, got {dups}')
            self.assertTrue(dups[0]['diverged'], 'diverged duplicate must rank ahead of identical duplicate')
            self.assertFalse(dups[1]['diverged'])
            self.assertGreater(dups[0]['score'], dups[1]['score'])

    # Bug it catches: failing to detect diverged constants, enums, or state-contract unions across files.
    def test_detects_diverged_contracts_and_enums(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'contract-app')
            init_repo(repo)
            write_files(repo, {
                'src/orders.py': (
                    'from enum import Enum\n\n'
                    'TIMEOUT_SECONDS = 30\n\n'
                    'class OrderState(Enum):\n'
                    '    OPEN = "open"\n'
                    '    CLOSED = "closed"\n'
                ),
                'src/billing.py': (
                    'from enum import Enum\n\n'
                    'TIMEOUT_SECONDS = 60\n\n'
                    'class OrderState(Enum):\n'
                    '    OPEN = "open"\n'
                    '    CLOSED = "closed"\n'
                    '    REFUNDED = "refunded"\n'
                ),
                'web/status.ts': 'export type JobPhase = "queued" | "running" | "done";\n',
                'web/worker.ts': 'export type JobPhase = "queued" | "running" | "failed";\n',
            })
            sha = commit_all(repo, 'contracts')

            doc = json.loads(sa.scan_repo(repo, sha, project='contract-app'))
            by_key = {c['key']: c for c in doc['candidates'] if c['kind'] == 'diverged-contract'}
            for expected in ('timeout_seconds', 'order_state', 'job_phase'):
                self.assertIn(expected, by_key, f'missing diverged contract {expected}: {by_key}')
                self.assertTrue(by_key[expected]['diverged'])
                self.assertEqual(len(by_key[expected]['values']), 2)

    # Bug it catches: failing to detect direct raw-primitive calls bypassing a repo-local canonical wrapper,
    # or producing different results depending on whether ast-grep is installed.
    def test_detects_wrapper_bypass_with_and_without_ast_grep(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'wrap-app')
            init_repo(repo)
            write_files(repo, {
                'src/storage.py': (
                    'import os\n\n'
                    'def flush_durable(fd):\n'
                    '    os.fsync(fd)\n'
                ),
                'src/ledger.py': 'from storage import flush_durable\n\ndef save(fd):\n    flush_durable(fd)\n',
                'src/state.py': 'from storage import flush_durable\n\ndef put(fd):\n    flush_durable(fd)\n',
                'src/legacy_save.py': 'import os\n\ndef dump_raw(fd):\n    os.fsync(fd)\n',
                'web/http_client.js': 'export async function apiFetch(url, opts) {\n  return fetch(url, opts);\n}\n',
                'web/users.js': 'import { apiFetch } from "./http_client.js";\nexport function loadUsers() { return apiFetch("/u"); }\n',
                'web/orders.js': 'import { apiFetch } from "./http_client.js";\nexport function loadOrders() { return apiFetch("/o"); }\n',
                'web/billing.js': 'export function loadBill() {\n  return fetch("/b");\n}\n',
                'scripts/portable.sh': '#!/usr/bin/env bash\nfile_mtime() {\n  stat -c %Y "$1"\n}\n',
                'scripts/sync.sh': '#!/usr/bin/env bash\nsource portable.sh\nfile_mtime "$1"\n',
                'scripts/cache.sh': '#!/usr/bin/env bash\nsource portable.sh\nfile_mtime "$1"\n',
                'scripts/legacy.sh': '#!/usr/bin/env bash\ncheck_old() {\n  stat -c %Y "$1"\n}\n',
            })
            sha = commit_all(repo, 'wrappers')

            prev = os.environ.get('CONVEYOR_NO_AST_GREP')
            try:
                os.environ.pop('CONVEYOR_NO_AST_GREP', None)
                with_ag = sa.scan_repo(repo, sha, project='wrap-app')
                os.environ['CONVEYOR_NO_AST_GREP'] = '1'
                without_ag = sa.scan_repo(repo, sha, project='wrap-app')
            finally:
                if prev is None:
                    os.environ.pop('CONVEYOR_NO_AST_GREP', None)
                else:
                    os.environ['CONVEYOR_NO_AST_GREP'] = prev

            self.assertEqual(with_ag, without_ag, 'optional ast-grep must not change deterministic output')
            doc = json.loads(without_ag)
            bypasses = {c['key']: c for c in doc['candidates'] if c['kind'] == 'wrapper-bypass'}
            self.assertEqual(set(bypasses), {'os.fsync', 'fetch', 'stat -c'})
            self.assertEqual([x['path'] for x in bypasses['os.fsync']['locations'] if x['role'] == 'bypass'],
                             ['src/legacy_save.py'])
            self.assertEqual([x['path'] for x in bypasses['fetch']['locations'] if x['role'] == 'bypass'],
                             ['web/billing.js'])
            self.assertEqual([x['path'] for x in bypasses['stat -c']['locations'] if x['role'] == 'bypass'],
                             ['scripts/legacy.sh'])

    # Bug it catches: exceeding the 40-group ceiling or 128 KiB byte ceiling, or misreporting truncation stats.
    def test_truncation_caps_at_40_groups_and_128kib_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'cap-app')
            init_repo(repo)
            lines_a = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 10}' for i in range(45)) + '\n'
            lines_b = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 100}' for i in range(45)) + '\n'
            write_files(repo, {'src/a.py': lines_a, 'src/b.py': lines_b})
            sha = commit_all(repo, 'many-groups')

            raw = sa.scan_repo(repo, sha, project='cap-app')
            doc = json.loads(raw)
            self.assertLessEqual(len(raw.encode('utf-8')), sa.MAX_BYTES)
            self.assertEqual(doc['candidateGroupsTotal'], 45)
            self.assertEqual(doc['includedGroups'], 40)
            self.assertEqual(len(doc['candidates']), 40)
            self.assertTrue(doc['truncated'])
            self.assertEqual(doc['truncationReason'], 'max_groups')

            # Tight byte budget triggers max-bytes truncation cleanly below the group limit.
            small_raw = sa.scan_repo(repo, sha, project='cap-app', max_bytes=2048)
            small_doc = json.loads(small_raw)
            self.assertLessEqual(len(small_raw.encode('utf-8')), 2048)
            self.assertTrue(small_doc['truncated'])
            self.assertLess(small_doc['includedGroups'], 40)
            self.assertEqual(small_doc['truncationReason'], 'max_groups_and_max_bytes')

            # Exercise the real 128 KiB byte cap with long deeply-nested paths across <= 40 groups.
            deep_repo = os.path.join(tmp, 'big-bytes-app')
            init_repo(deep_repo)
            deep_files = {}
            pad = '/'.join(['deep_module_segment'] * 18)
            for copy_idx in range(8):
                body = '\n'.join(
                    f'WIDE_CONTRACT_{i:02d} = "value_{copy_idx}_{i:02d}_' + ('x' * 60) + '"'
                    for i in range(38)
                )
                deep_files[f'pkg/{pad}/copy_{copy_idx}/contracts.py'] = body + '\n'
            write_files(deep_repo, deep_files)
            sha_big = commit_all(deep_repo, 'huge-bytes')
            big_raw = sa.scan_repo(deep_repo, sha_big, project='big-bytes-app')
            big_doc = json.loads(big_raw)
            self.assertLessEqual(len(big_raw.encode('utf-8')), 131072)
            self.assertEqual(big_doc['candidateGroupsTotal'], 38)
            self.assertTrue(big_doc['truncated'])
            self.assertEqual(big_doc['truncationReason'], 'max_bytes')
            self.assertLess(big_doc['includedGroups'], 38)

    # Bug it catches: including line numbers in pair/group identities (breaking dismissals across line shifts)
    # or keeping the same group/pair identities when a newly added 3rd copy appears.
    def test_pair_identity_survives_line_shifts_and_surfaces_third_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'id-app')
            init_repo(repo)
            base_files = {
                'src/a.py': HELPER_A + '\nRETRY_CAP = 3\n',
                'src/b.py': HELPER_B_DIVERGED + '\nRETRY_CAP = 5\n',
                'src/storage.py': 'import os\n\ndef flush_durable(fd):\n    os.fsync(fd)\n',
                'src/writer.py': 'from storage import flush_durable\n\ndef write_it(fd):\n    flush_durable(fd)\n',
                'src/legacy1.py': 'import os\n\ndef raw_one(fd):\n    os.fsync(fd)\n',
            }
            write_files(repo, base_files)
            sha1 = commit_all(repo, 'two-copies')
            doc1 = json.loads(sa.scan_repo(repo, sha1, project='id-app'))
            by1 = {c['kind']: c for c in doc1['candidates']}
            self.assertEqual(set(by1), {'duplicate-helper', 'diverged-contract', 'wrapper-bypass'})

            # Shift all definitions down by 25 comment lines.
            shift = '# shifted header line\n' * 25
            write_files(repo, {k: shift + v for k, v in base_files.items()})
            sha2 = commit_all(repo, 'shifted-lines')
            doc2 = json.loads(sa.scan_repo(repo, sha2, project='id-app'))
            by2 = {c['kind']: c for c in doc2['candidates']}
            for kind in ('duplicate-helper', 'diverged-contract', 'wrapper-bypass'):
                self.assertEqual(by1[kind]['id'], by2[kind]['id'], f'{kind} group id shifted on line move')
                self.assertEqual(by1[kind]['pairIds'], by2[kind]['pairIds'], f'{kind} pairIds shifted on line move')
                lines1 = [loc['line'] for loc in by1[kind]['locations']]
                lines2 = [loc['line'] for loc in by2[kind]['locations']]
                self.assertNotEqual(lines1, lines2, f'{kind} fixture did not actually shift lines')

            # Add a 3rd copy of the helper, the constant, and a new bypass file.
            write_files(repo, {
                'src/c.py': HELPER_C_IDENTICAL + '\nRETRY_CAP = 9\n',
                'src/legacy2.py': 'import os\n\ndef raw_two(fd):\n    os.fsync(fd)\n',
            })
            sha3 = commit_all(repo, 'third-copy')
            doc3 = json.loads(sa.scan_repo(repo, sha3, project='id-app'))
            by3 = {c['kind']: c for c in doc3['candidates']}
            for kind in ('duplicate-helper', 'diverged-contract', 'wrapper-bypass'):
                self.assertNotEqual(by2[kind]['id'], by3[kind]['id'], f'{kind} group id must change on 3rd copy')
                old_pairs = set(by2[kind]['pairIds'])
                new_pairs = set(by3[kind]['pairIds'])
                self.assertTrue(old_pairs.issubset(new_pairs), f'{kind} lost original pairId on 3rd copy')
                self.assertTrue(new_pairs - old_pairs, f'{kind} failed to emit new pairId for 3rd copy')

    # Bug it catches: false positives on intentional paired dark/light CSS theme blocks, test fixtures,
    # test-only files, and raw primitives when no canonical wrapper exists in the repository.
    def test_negative_fixtures_css_themes_and_test_fixtures(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'neg-app')
            init_repo(repo)
            css_same_file = '''\
:root, [data-theme="light"] {
  --bg-primary: #ffffff;
  --bg-surface: #f8fafc;
  --text-primary: #0f172a;
  --text-muted: #475569;
  --border-color: #e2e8f0;
  --accent-color: #2563eb;
}
[data-theme="dark"] {
  --bg-primary: #0f172a;
  --bg-surface: #1e293b;
  --text-primary: #f8fafc;
  --text-muted: #94a3b8;
  --border-color: #334155;
  --accent-color: #60a5fa;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg-primary: #0f172a;
    --bg-surface: #1e293b;
    --text-primary: #f8fafc;
    --text-muted: #94a3b8;
    --border-color: #334155;
    --accent-color: #60a5fa;
  }
}
'''
            css_light = (
                ':root {\n  --surface-0: #ffffff;\n  --surface-1: #f1f5f9;\n'
                '  --ink-0: #0f172a;\n  --ink-1: #475569;\n  --accent: #2563eb;\n}\n'
                '.card {\n  background: var(--surface-0);\n  color: var(--ink-0);\n}\n'
            )
            css_dark = (
                '[data-theme="dark"] {\n  --surface-0: #020617;\n  --surface-1: #0f172a;\n'
                '  --ink-0: #f8fafc;\n  --ink-1: #94a3b8;\n  --accent: #60a5fa;\n}\n'
                '.card {\n  background: var(--surface-0);\n  color: var(--ink-0);\n}\n'
            )
            write_files(repo, {
                'styles/theme.css': css_same_file,
                'styles/themes/light.css': css_light,
                'styles/themes/dark.css': css_dark,
                'tests/fixtures/a.py': HELPER_A + '\nMAX_RETRIES = 1\n',
                'tests/fixtures/b.py': HELPER_B_DIVERGED + '\nMAX_RETRIES = 2\n',
                'tests/test_a.py': 'import os\nMAX_RETRIES = 1\n' + HELPER_A + '\ndef test_raw(fd):\n    os.fsync(fd)\n',
                'tests/test_b.py': 'import os\nMAX_RETRIES = 9\n' + HELPER_B_DIVERGED + '\ndef test_raw2(fd):\n    os.fsync(fd)\n',
                # Direct raw primitive calls with NO wrapper module in the repo must not false-positive.
                'src/one.py': 'import os\n\ndef save_one(fd):\n    os.fsync(fd)\n',
                'src/two.py': 'import os\n\ndef save_two(fd):\n    os.fsync(fd)\n',
            })
            sha = commit_all(repo, 'negatives')

            doc = json.loads(sa.scan_repo(repo, sha, project='neg-app'))
            self.assertEqual(doc['scannedFiles'], 4, 'only the four Python files should count as scanned')
            self.assertEqual(doc['skipped']['nonSource'], 3, 'CSS theme files are not scanned by detectors')
            self.assertEqual(doc['skipped']['fixtures'], 2)
            self.assertEqual(doc['candidates'], [], f'negative fixtures produced false positives: {doc["candidates"]}')

    # Bug it catches: counting unparsed Python files (SyntaxError) or unsupported languages (CSS, Ruby, Lua)
    # in scannedFiles so the dossier falsely reports clean coverage when detectors never read them.
    def test_honest_coverage_excludes_parse_errors_and_unsupported_languages(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'honest-app')
            init_repo(repo)
            write_files(repo, {
                'src/broken_a.py': HELPER_A + '\ndef broken(:\n',
                'src/broken_b.py': HELPER_A + '\ndef broken(:\n',
                'styles/app.css': '.card { color: #000; }\n',
                'lib/helper.rb': 'def foo\n  1\nend\n',
                'lib/helper.lua': 'local function foo()\n  return 1\nend\n',
                'bin/ruby_tool': '#!/usr/bin/env ruby\nputs "hi"\n',
            })
            os.chmod(os.path.join(repo, 'bin', 'ruby_tool'), 0o755)
            sha = commit_all(repo, 'unscanned')

            doc = json.loads(sa.scan_repo(repo, sha, project='honest-app'))
            self.assertEqual(doc['scannedFiles'], 0, f'unparsed/unsupported files must not count as scanned: {doc}')
            self.assertEqual(doc['skipped']['parseErrors'], 2)
            self.assertEqual(doc['skipped']['nonSource'], 4)
            self.assertEqual(doc['candidates'], [])

            # Adding two valid Python files scans only those two while keeping parse-error/nonSource counts honest.
            write_files(repo, {'src/good_a.py': HELPER_A, 'src/good_b.py': HELPER_B_DIVERGED})
            sha2 = commit_all(repo, 'with-valid')
            doc2 = json.loads(sa.scan_repo(repo, sha2, project='honest-app'))
            self.assertEqual(doc2['scannedFiles'], 2)
            self.assertEqual(doc2['skipped']['parseErrors'], 2)
            self.assertEqual(doc2['skipped']['nonSource'], 4)
            self.assertEqual(doc2['includedGroups'], 1)

    # Bug it catches: CLI --out atomic write failure, crash on empty --area/tree, or silently accepting bad SHA/area.
    def test_cli_out_file_empty_area_and_error_handling(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'cli-app')
            init_repo(repo)
            write_files(repo, {'src/a.py': HELPER_A, 'src/b.py': HELPER_B_DIVERGED})
            sha = commit_all(repo, 'init')
            out_path = os.path.join(tmp, 'dossier.json')

            rc = sa.main(['--repo', repo, '--sha', sha, '--project', 'cli-app', '--out', out_path])
            self.assertEqual(rc, 0)
            with open(out_path, encoding='utf-8') as fh:
                doc = json.load(fh)
            self.assertEqual(doc['sha'], sha)
            self.assertEqual(doc['includedGroups'], 1)

            # Empty area returns 0 scanned files and 0 candidates without crashing.
            empty = json.loads(sa.scan_repo(repo, sha, project='cli-app', area='nonexistent'))
            self.assertEqual(empty['scannedFiles'], 0)
            self.assertEqual(empty['candidates'], [])
            self.assertFalse(empty['truncated'])

            # Invalid SHA fails cleanly with non-zero exit code and stderr message.
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                bad_rc = sa.main(['--repo', repo, '--sha', 'deadbeef' * 5])
            self.assertEqual(bad_rc, 1)
            self.assertIn('not a commit', err.getvalue())

            # Path-traversal --area is rejected by argparse.
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as cm:
                sa.main(['--repo', repo, '--area', '../escape'])
            self.assertEqual(cm.exception.code, 2)


if __name__ == '__main__':
    unittest.main()
