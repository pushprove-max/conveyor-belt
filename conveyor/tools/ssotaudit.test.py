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
import ssotaudit_gate as gate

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
    def test_skip_expires_when_enum_edit_is_beyond_preview(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            enum = 'from enum import Enum\nclass OrderState(Enum):\n' + ''.join(
                f'    STATE_{i} = {i}\n' for i in range(10))
            write_files(repo, {'a.py': enum, 'b.py': enum + '    Z_LAST = 10\n'})
            old, = json.loads(sa.scan_repo(repo, commit_all(repo)))['candidates']
            saved = {old['pairIds'][0]: old['evidenceFingerprint']}
            write_files(repo, {'b.py': enum + '    Z_LAST = 11\n'})
            new, = json.loads(sa.scan_repo(repo, commit_all(repo), fingerprints=saved))['candidates']
            self.assertEqual(new['pairIds'], old['pairIds'])
            self.assertEqual(new['values'], old['values'])
            self.assertNotEqual(new['evidenceFingerprint'], old['evidenceFingerprint'])

    def test_wrapper_skip_expires_on_later_call_argument_or_wrapper_body_edit(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            wrapper = 'import subprocess\ndef run_checked(cmd):\n    result = subprocess.run(cmd)\n    return result.stdout\n'
            bypass = 'import subprocess\ndef legacy(cmd):\n    subprocess.run(\n        cmd, timeout=10)\n'
            write_files(repo, {'runner.py': wrapper, 'legacy.py': bypass,
                               'a.py': 'run_checked(args)\n', 'b.py': 'run_checked(args)\n'})
            old, = json.loads(sa.scan_repo(repo, commit_all(repo)))['candidates']
            self.assertEqual(old['kind'], 'wrapper-bypass')
            pid, = old['pairIds']
            for path, source in [('legacy.py', bypass.replace('timeout=10', 'timeout=20')),
                                 ('runner.py', wrapper.replace('stdout', 'stderr'))]:
                write_files(repo, {path: source})
                saved = {pid: old['evidenceFingerprint']}
                old, = json.loads(sa.scan_repo(repo, commit_all(repo), fingerprints=saved))['candidates']
                self.assertEqual(old['pairIds'], [pid])
                self.assertNotEqual(old['evidenceFingerprint'], saved[pid])

    def test_skip_requires_dossier_pair_and_expires_on_evidence_edit(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            write_files(repo, {'a.py': 'RETRY_WINDOW = 30\n', 'b.py': 'RETRY_WINDOW = 60\n'})
            sha = commit_all(repo)
            text = sa.scan_repo(repo, sha)
            candidate, = json.loads(text)['candidates']
            pid, = candidate['pairIds']
            write_files(repo, {'facts.json': text, 'bad_judge.txt': (
                f'SKIP: {pid} |\nSKIP: duplicate-helper:1111111111111111 | unknown\n'),
                'judge.txt': f'SKIP: `{pid}` | Independent limits\n'})
            bad_res = json.loads(gate.check_judge_output(
                repo, sha, os.path.join(repo, 'facts.json'), os.path.join(repo, 'bad_judge.txt')))
            bad, unknown = bad_res['skipped']
            self.assertEqual([bad['line'], unknown['line']], [1, 2])
            self.assertNotIn('pairId', bad)
            self.assertNotIn('pairId', unknown)
            result = json.loads(gate.check_judge_output(
                repo, sha, os.path.join(repo, 'facts.json'), os.path.join(repo, 'judge.txt')))
            good, = result['skipped']
            self.assertEqual(good, {'pairId': pid, 'why': 'Independent limits', 'line': 1,
                                    'fingerprint': candidate['evidenceFingerprint']})
            saved = {pid: good['fingerprint']}
            self.assertEqual(json.loads(sa.scan_repo(repo, sha, fingerprints=saved))['includedGroups'], 0)
            write_files(repo, {'b.py': 'RETRY_WINDOW = 90\n'})
            edited = commit_all(repo, 'change limit')
            current, = json.loads(sa.scan_repo(repo, edited, fingerprints=saved))['candidates']
            self.assertEqual(current['pairIds'], [pid])
            self.assertNotEqual(current['evidenceFingerprint'], saved[pid])

    def test_pinned_quotes_cannot_borrow_an_unrelated_candidate_pair(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            files = {'src/a.py': HELPER_A, 'src/b.py': HELPER_B_DIVERGED,
                     'src/use.py': 'normalize_slug(value)\nnormalize_slug_extra(value)\n'}
            write_files(repo, files)
            sha = commit_all(repo)
            dossier = os.path.join(repo, 'dossier.json')
            write_files(repo, {'dossier.json': sa.scan_repo(repo, sha, project='sample-app')})
            pairs = gate._load_dossier_pairs(dossier, sha)
            pid = next(p for p in pairs if p.startswith('duplicate-helper:'))
            entries, blobs = gate._load_pinned_blobs(repo, sha, files)

            def quote(path, start, end, symbol):
                return {'path': path, 'startLine': start, 'endLine': end, 'symbol': symbol,
                        'quote': '\n'.join(files[path].splitlines()[start - 1:end])}

            def check(primary, secondary):
                finding = {'pairId': pid, 'canonical': primary, 'copy': secondary}
                return gate._gate_finding(finding, pairs, set(), {}, entries, blobs)

            canonical = quote('src/a.py', 1, 4, 'normalize_slug')
            copy = quote('src/b.py', 1, 4, 'make_slug')
            caller = quote('src/use.py', 1, 1, 'normalize_slug')
            self.assertIsNone(check(canonical, copy))
            self.assertIsNone(check(copy, canonical))
            self.assertIn('mapped endpoints', check(canonical, caller))
            self.assertIn('mapped endpoints', check(caller, copy))
            self.assertIn('mapped endpoints', check(canonical, quote('src/b.py', 1, 4, 'normalize_slug')))
            self.assertIn('mapped endpoints', check(quote('src/a.py', 1, 1, 'normalize_slug'), quote('src/b.py', 10, 10, 'make_slug')))

    # Bug it catches (#4959): multi-location SSOT groups accepting quotes from a different pair, keeping first wins
    # on conflicting decisions, leaking stale pairs after filter/split, or hiding miscredited stored findings.
    def test_pairs_bind_exact_endpoints_reversal_and_conflicts(self):
        from pylib.snapshot import heals as snapshot_heals
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'pairs-app')
            init_repo(repo)
            files = {
                'src/a.py': HELPER_A + '\nRETRY_WINDOW = 10\n',
                'src/b.py': HELPER_B_DIVERGED + '\nRETRY_WINDOW = 20\n',
                'src/c.py': HELPER_C_IDENTICAL + '\nRETRY_WINDOW = 30\n',
                'src/storage.py': 'import os\ndef flush_durable(fd):\n    os.fsync(fd)\n',
                'src/writer.py': 'from storage import flush_durable\nflush_durable(1)\n',
                'src/raw1.py': 'import os\ndef dump_one(fd):\n    os.fsync(fd)\n',
                'src/raw2.py': 'import os\ndef dump_two(fd):\n    os.fsync(fd)\n',
            }
            write_files(repo, files)
            sha = commit_all(repo)
            raw = sa.scan_repo(repo, sha, project='pairs-app')
            doc = json.loads(raw)
            dossier = os.path.join(tmp, 'dossier.json')
            with open(dossier, 'w', encoding='utf-8') as fh:
                fh.write(raw)
            by_kind = {c['kind']: c for c in doc['candidates']}
            self.assertEqual(set(by_kind), {'duplicate-helper', 'diverged-contract', 'wrapper-bypass'})
            for kind, cand in by_kind.items():
                self.assertEqual(set(cand['pairs']), set(cand['pairIds']), kind)
                for pid, eps in cand['pairs'].items():
                    self.assertEqual(len(eps), 2, (kind, pid))
                    for ep in eps:
                        self.assertEqual({'path', 'symbol', 'line', 'endLine'} <= set(ep), True)

            contract = by_kind['diverged-contract']
            pid_by_paths = {tuple(ep['path'] for ep in eps): pid for pid, eps in contract['pairs'].items()}
            p_ab = pid_by_paths[('src/a.py', 'src/b.py')]
            p_bc = pid_by_paths[('src/b.py', 'src/c.py')]
            line_for = {ep['path']: ep['line'] for eps in contract['pairs'].values() for ep in eps}

            # filter_handled and partition_batches keep pairs aligned with pairIds.
            kept, _ = sa.filter_handled([contract], {p_bc}, {p_bc: contract['evidenceFingerprint']})
            self.assertNotIn(p_bc, kept[0]['pairs'])
            self.assertIn(p_ab, kept[0]['pairs'])
            self.assertEqual(set(kept[0]['pairs']), set(kept[0]['pairIds']))
            bdir = os.path.join(tmp, 'b')
            sa.partition_batches({'sha': sha}, [contract], 1, 0, 1, 900, 5, bdir)
            for name in sorted(os.listdir(bdir)):
                with open(os.path.join(bdir, name), encoding='utf-8') as fh:
                    for c in json.load(fh)['candidates']:
                        self.assertEqual(set(c['pairs']), set(c['pairIds']))

            def block(pid, left, right):
                ql = files[left].splitlines()[line_for[left] - 1]
                qr = files[right].splitlines()[line_for[right] - 1]
                return (
                    f'FINDING: {pid}\nKIND: Fact\nCONDITION: Diverged\nFIX: CONSOLIDATE\nSUMMARY: Sync RETRY_WINDOW\n'
                    f'CANONICAL: {left}:{line_for[left]} | RETRY_WINDOW\nCANONICAL QUOTE:\n{ql}\nEND QUOTE\n'
                    f'COPY: {right}:{line_for[right]} | RETRY_WINDOW\nCOPY QUOTE:\n{qr}\nEND QUOTE\nEND FINDING\n'
                    f'CARD: Sync RETRY_WINDOW\nFOR: {pid}\n## Cause\nDrift.\n## Done when\n- Share one value.\nEND CARD\n'
                )

            def run_gate(text):
                tp = os.path.join(tmp, 'judge.txt')
                with open(tp, 'w', encoding='utf-8') as fh:
                    fh.write(text)
                return json.loads(gate.check_judge_output(repo, sha, dossier, tp))

            # Quotes from (b, c) must fail for p_ab and name both mapped endpoints.
            wrong = run_gate(block(p_ab, 'src/b.py', 'src/c.py'))
            self.assertEqual(wrong['findings'], [])
            self.assertTrue(any('src/a.py' in s['why'] and 'src/b.py' in s['why'] for s in wrong['skipped']), wrong)

            # Reversed quotes (b, a) must pass for p_ab.
            rev = run_gate(block(p_ab, 'src/b.py', 'src/a.py'))
            self.assertEqual([f['pairId'] for f in rev['findings']], [p_ab])

            # Conflicting decisions leave the pairId unresolved with a conflict reason.
            for txt in (
                block(p_ab, 'src/a.py', 'src/b.py') + f'\nSKIP: {p_ab} | Intentional\n',
                block(p_ab, 'src/a.py', 'src/b.py') + '\n' + block(p_ab, 'src/b.py', 'src/a.py'),
                f'SKIP: {p_ab} | First\nSKIP: {p_ab} | Second\n',
                block(p_ab, 'src/a.py', 'src/b.py') + f'\nDECLINED: {p_ab} | Refused\n',
                f'FINDING: {p_ab}\nKIND: BadKind\nEND FINDING\nSKIP: {p_ab} | Intentional\n',
                f'SKIP: {p_ab} | Intentional\nFINDING: {p_ab}\nKIND: Fact\n',
                f'SKIP: {p_ab} | Intentional\nFINDING: {p_ab}\nCANONICAL QUOTE:\nRETRY_WINDOW = 10\n',
                f'SKIP: {p_ab} | Intentional\nFINDING: {p_ab}\nKIND: Fact\nFINDING: {p_bc}\nEND FINDING\n',
                f'SKIP: {p_ab} | Intentional\nSKIP: {p_ab} |\n',
            ):
                rep = run_gate(txt)
                self.assertEqual((rep['findings'], [s for s in rep['skipped'] if s.get('fingerprint')]), ([], []), txt)
                self.assertTrue(any(s.get('about') == p_ab and 'conflicting decisions' in s['why'] for s in rep['skipped']), rep)

            # Unfinished FINDING must not consume a following SKIP for a different pair (E10).
            sep = run_gate(f'FINDING: {p_bc}\nKIND: Fact\nSKIP: {p_ab} | Intentional\n')
            self.assertTrue(any(s.get('pairId') == p_ab and s.get('fingerprint') for s in sep['skipped']), sep)
            self.assertTrue(any(s.get('about') == p_bc and 'no END FINDING' in s['why'] for s in sep['skipped']), sep)

            # Stored finding mismatch detection, duplicate filing block, and snapshot flagging without deleting history.
            self.assertEqual(gate.pair_id_for_finding('pairs-app', rev['findings'][0]), p_ab)
            bad_stored = {**rev['findings'][0], 'copy': {'path': 'src/c.py', 'symbol': 'RETRY_WINDOW', 'startLine': 1, 'endLine': 1},
                          'status': 'Filed', 'filedIssue': 42, 'scanId': 'abcdef012345'}
            self.assertEqual(gate.pair_id_for_finding('pairs-app', bad_stored), p_bc)
            self.assertEqual(gate.held_pair_map({'findings': [bad_stored]}, 'pairs-app', ('Dismissed', 'Filed', 'Landed')), {})
            open_bc = {**bad_stored, 'pairId': p_bc, 'status': 'Open', 'filedIssue': None}
            bad_open_2 = {**bad_stored, 'pairId': p_ab, 'status': 'Open', 'filedIssue': None}
            p_ac = pid_by_paths[('src/a.py', 'src/c.py')]
            bad_open_1 = {**bad_stored, 'pairId': p_ac, 'status': 'Open', 'filedIssue': None}
            acts = os.path.join(tmp, 'acts')
            os.makedirs(os.path.join(acts, 'ssot'), exist_ok=True)
            store_path = os.path.join(acts, 'ssot', 'findings.json')
            with open(store_path, 'w', encoding='utf-8') as fh:
                json.dump({'findings': [bad_stored, open_bc]}, fh)
            part = snapshot_heals.auditpart(acts, [{'id': 'abcdef012345', 'action': 'ssot-audit', 'project': 'pairs-app',
                                                    'state': 'done', 'start': '2027-01-01T00:00:00Z', 'end': '2027-01-01T00:01:00Z'}], 'ssot')
            self.assertEqual(len(part['filed']), 1)
            self.assertEqual((part['filed'][0]['status'], part['filed'][0]['filedIssue']), ('Filed', 42))
            self.assertTrue(part['filed'][0]['needsRereview'])
            self.assertIn(p_bc, part['filed'][0]['rereviewReason'])
            self.assertTrue(part['open'][0]['needsRereview'])
            self.assertIn(p_ab, part['open'][0]['rereviewReason'])
            why = gate.check_card_holds(store_path, 'pairs-app', [{'n': 1, 'pairId': p_bc}], {})
            self.assertIn(f'already Filed under {p_ab}', why)
            # Still present and Could not verify also block duplicate filing (E8).
            for st in ('Still present', 'Could not verify'):
                with open(store_path, 'w', encoding='utf-8') as fh:
                    json.dump({'findings': [{**bad_stored, 'status': st}, open_bc]}, fh)
                why_st = gate.check_card_holds(store_path, 'pairs-app', [{'n': 1, 'pairId': p_bc}], {})
                self.assertIn(f'already {st} under {p_ab}', why_st)
            # Old miscredited scan record is rejected even after the store holds the corrected finding (E7).
            old_scan = os.path.join(acts, 'old-scan.json')
            with open(old_scan, 'w', encoding='utf-8') as fh:
                json.dump({'findings': [bad_stored]}, fh)
            with open(store_path, 'w', encoding='utf-8') as fh:
                json.dump({'findings': [{**rev['findings'][0], 'status': 'Open'}]}, fh)
            why_old = gate.check_card_holds(store_path, 'pairs-app', [{'n': 1, 'pairId': p_ab}], {}, old_scan)
            self.assertIn(p_bc, why_old)
            self.assertIn('re-review required', why_old)
            with open(store_path, 'w', encoding='utf-8') as fh:
                json.dump({'findings': [bad_open_1, bad_open_2, {**open_bc, 'status': 'Filed', 'filedIssue': 43}]}, fh)
            part2 = snapshot_heals.auditpart(acts, [{'id': 'abcdef012345', 'action': 'ssot-audit', 'project': 'pairs-app',
                                                     'state': 'done', 'start': '2027-01-01T00:00:00Z', 'end': '2027-01-01T00:01:00Z'}], 'ssot')
            self.assertTrue(all(row['needsRereview'] and 'already Filed' in row['rereviewReason'] for row in part2['open']))
            why2 = gate.check_card_holds(store_path, 'pairs-app', [{'n': 1, 'pairId': p_ac}, {'n': 2, 'pairId': p_ab}], {})
            self.assertIn(p_ac, why2)
            self.assertIn(p_ab, why2)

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

    # Bug it catches (#3690): handled pairs occupying slots in the 40-group cap before exclusion, dropping a 3-file
    # candidate group when only one of its pairIds is handled, or accepting malformed --exclude-file inputs.
    def test_exclude_file_filters_handled_groups_before_capping_and_batching(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'excl-app')
            init_repo(repo)
            lines_a = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 10}' for i in range(45)) + '\n'
            lines_b = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 100}' for i in range(45)) + '\n'
            write_files(repo, {'src/a.py': lines_a, 'src/b.py': lines_b})
            sha = commit_all(repo, '45-groups')

            first_doc = json.loads(sa.scan_repo(repo, sha, project='excl-app'))
            self.assertTrue(first_doc['truncated'])
            excl_ids = [c['pairIds'][0] for c in first_doc['candidates'][:10]]
            excl_path = os.path.join(tmp, 'exclude.json')
            with open(excl_path, 'w', encoding='utf-8') as fh:
                json.dump(excl_ids, fh)

            out_path = os.path.join(tmp, 'after-excl.json')
            rc = sa.main(['--repo', repo, '--sha', sha, '--project', 'excl-app',
                          '--exclude-file', excl_path, '--out', out_path])
            self.assertEqual(rc, 0)
            with open(out_path, encoding='utf-8') as fh:
                doc = json.load(fh)
            self.assertEqual(doc['candidateGroupsTotal'], 45)
            self.assertEqual(doc['handledGroups'], 10)
            self.assertEqual(doc['includedGroups'], 35)
            self.assertFalse(doc['truncated'])
            self.assertIsNone(doc['truncationReason'])
            remaining_pids = {pid for c in doc['candidates'] for pid in c['pairIds']}
            self.assertTrue(remaining_pids.isdisjoint(set(excl_ids)))

            # Mixed 3-file group stays actionable until all of its pairIds are in the exclude set.
            tri_repo = os.path.join(tmp, 'tri-app')
            init_repo(tri_repo)
            write_files(tri_repo, {
                'src/a.py': HELPER_A,
                'src/b.py': HELPER_B_DIVERGED,
                'src/c.py': HELPER_C_IDENTICAL,
            })
            tri_sha = commit_all(tri_repo, 'three-helpers')
            tri_doc = json.loads(sa.scan_repo(tri_repo, tri_sha, project='tri-app'))
            self.assertEqual(len(tri_doc['candidates']), 1)
            all_pids = tri_doc['candidates'][0]['pairIds']
            self.assertGreaterEqual(len(all_pids), 3)

            partial = json.loads(sa.scan_repo(tri_repo, tri_sha, project='tri-app', exclude_ids={all_pids[0]}))
            self.assertEqual(partial['handledGroups'], 0)
            self.assertEqual(partial['includedGroups'], 1)
            full = json.loads(sa.scan_repo(tri_repo, tri_sha, project='tri-app', exclude_ids=set(all_pids)))
            self.assertEqual(full['handledGroups'], 1)
            self.assertEqual(full['includedGroups'], 0)
            self.assertFalse(full['truncated'])

            # Malformed --exclude-file (non-array or non-string entries) fails cleanly with exit 1.
            for bad_val in ({'not': 'a list'}, [123]):
                bad_path = os.path.join(tmp, 'bad-excl.json')
                with open(bad_path, 'w', encoding='utf-8') as fh:
                    json.dump(bad_val, fh)
                err = io.StringIO()
                with contextlib.redirect_stderr(err):
                    bad_rc = sa.main(['--repo', repo, '--sha', sha, '--exclude-file', bad_path])
                self.assertEqual(bad_rc, 1)
                self.assertIn('JSON array of pairId strings', err.getvalue())

    # Bug it catches (#3690): --batches-dir truncating past 40 groups or byte limits instead of splitting into bounded
    # waves, or violating per-batch max_groups / max_bytes caps.
    def test_batches_dir_partitions_groups_and_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'batch-app')
            init_repo(repo)
            lines_a = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 10}' for i in range(45)) + '\n'
            lines_b = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 100}' for i in range(45)) + '\n'
            write_files(repo, {'src/a.py': lines_a, 'src/b.py': lines_b})
            sha = commit_all(repo, '45-groups')

            bdir = os.path.join(tmp, 'batches-45')
            manifest_path = os.path.join(tmp, 'manifest-45.json')
            rc = sa.main(['--repo', repo, '--sha', sha, '--project', 'batch-app',
                          '--batches-dir', bdir, '--out', manifest_path])
            self.assertEqual(rc, 0)
            with open(manifest_path, encoding='utf-8') as fh:
                m = json.load(fh)
            self.assertEqual((m['candidateGroupsTotal'], m['handledGroups'], m['includedGroups']), (45, 0, 45))
            self.assertEqual((m['batchCount'], m['batchFiles']), (2, ['batch-01.json', 'batch-02.json']))
            self.assertFalse(m['truncated'])
            self.assertIsNone(m['truncationReason'])
            seen_ids = []
            for idx, bname in enumerate(m['batchFiles'], start=1):
                with open(os.path.join(bdir, bname), encoding='utf-8') as fh:
                    raw_b = fh.read()
                self.assertLessEqual(len(raw_b.encode('utf-8')), sa.MAX_BYTES)
                bdoc = json.loads(raw_b)
                self.assertEqual(bdoc['batch'], idx)
                self.assertLessEqual(len(bdoc['candidates']), sa.MAX_GROUPS)
                seen_ids.extend(c['id'] for c in bdoc['candidates'])
            self.assertEqual((len(seen_ids), len(set(seen_ids))), (45, 45))

            # Tight byte limit splits groups across multiple byte-bounded waves with truncated=False.
            bdir_bytes = os.path.join(tmp, 'batches-bytes')
            mb = json.loads(sa.scan_repo(repo, sha, project='batch-app', max_groups=40, max_bytes=2048,
                                         batches_dir=bdir_bytes, max_batches=50))
            self.assertGreater(mb['batchCount'], 2)
            self.assertEqual(mb['includedGroups'], 45)
            self.assertFalse(mb['truncated'])
            for bname in mb['batchFiles']:
                with open(os.path.join(bdir_bytes, bname), encoding='utf-8') as fh:
                    self.assertLessEqual(len(fh.read().encode('utf-8')), 2048)

    # Bug it catches: ending coverage at the first window or silently dropping oversized groups,
    # misreporting 0-batch manifests when all groups are excluded, or accepting invalid batch CLI flags.
    def test_batches_dir_enforces_max_batches_oversized_and_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'batch-cap-app')
            init_repo(repo)
            lines_a = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 10}' for i in range(45)) + '\n'
            lines_b = '\n'.join(f'CONTRACT_LIMIT_{i:02d} = {i + 100}' for i in range(45)) + '\n'
            write_files(repo, {'src/a.py': lines_a, 'src/b.py': lines_b})
            sha = commit_all(repo, '45-groups')

            bdir_cap = os.path.join(tmp, 'batches-cap')
            # A window limits buffered requests, never coverage.
            default = json.loads(sa.scan_repo(repo, sha, max_groups=10, batches_dir=os.path.join(tmp, 'default')))
            self.assertEqual((default['includedGroups'], default['truncationReason']), (45, None))
            mc = json.loads(sa.scan_repo(repo, sha, project='batch-cap-app', max_groups=20,
                                         batches_dir=bdir_cap, max_batches=2))
            self.assertEqual((mc['batchCount'], mc['includedGroups']), (3, 45))
            self.assertFalse(mc['truncated'])
            self.assertIsNone(mc['truncationReason'])
            many = [{'pairIds': [str(i)]} for i in range(105)]
            windows = json.loads(sa.partition_batches({}, many, 105, 0, 1, 1024, 1, bdir_cap))
            for i, name in enumerate(windows['batchFiles']):
                with open(os.path.join(bdir_cap, name), encoding='utf-8') as fh:
                    self.assertEqual(json.load(fh)['candidates'], [many[i]])
            self.assertEqual(windows['batchCount'], 105)

            # Single oversized group that cannot fit in max_bytes alone marks truncated=True ('max_bytes').
            bdir_over = os.path.join(tmp, 'batches-over')
            mo = json.loads(sa.scan_repo(repo, sha, project='batch-cap-app', max_groups=40, max_bytes=512,
                                         batches_dir=bdir_over, max_batches=10))
            self.assertEqual((mo['batchCount'], mo['batchFiles'], mo['includedGroups']), (0, [], 0))
            self.assertTrue(mo['truncated'])
            self.assertEqual(mo['truncationReason'], 'max_bytes')
            self.assertEqual(set(mo['oversizedPairs']), {pid for ids in mc['requiredGroups'] for pid in ids})

            # Excluding all 45 groups yields batchCount=0 and truncated=False.
            bdir_all = os.path.join(tmp, 'batches-all')
            m_all = json.loads(sa.scan_repo(repo, sha, project='batch-cap-app', batches_dir=bdir_all))
            all_pids = set()
            for bname in m_all['batchFiles']:
                with open(os.path.join(bdir_all, bname), encoding='utf-8') as fh:
                    for c in json.load(fh)['candidates']:
                        all_pids.update(c['pairIds'])
            mz = json.loads(sa.scan_repo(repo, sha, project='batch-cap-app', exclude_ids=all_pids,
                                         batches_dir=os.path.join(tmp, 'batches-zero'), max_batches=10))
            self.assertEqual((mz['batchCount'], mz['batchFiles'], mz['handledGroups'], mz['includedGroups']), (0, [], 45, 0))
            self.assertFalse(mz['truncated'])

            # Invalid --max-batches or combining --batches-dir with --check-judge is rejected (exit 2).
            for bad_argv in (['--repo', repo, '--max-batches', '0'],
                             ['--repo', repo, '--check-judge', '--batches-dir', bdir_cap]):
                with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as cm:
                    sa.main(bad_argv)
                self.assertEqual(cm.exception.code, 2)

    def test_verify_does_not_clear_moved_skipped_or_cutoff_helpers(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            a, b = 'src/a.py', 'src/b.py'
            write_files(repo, {a: HELPER_A, b: HELPER_B_DIVERGED})
            original = commit_all(repo)
            _, candidates = sa.scan_candidates(repo, original, 'app', 'src')
            pid = candidates[0]['pairIds'][0]

            def check(reason):
                commit_all(repo)
                result = json.loads(gate.verify_finding(repo, 'HEAD', 'app', pid, a, b, 'src'))
                self.assertEqual(result['status'], 'Could not verify', result)
                self.assertIn(reason, result['reason'])

            for content, reason in (
                (HELPER_B_DIVERGED.replace('make_slug', 'other_name'), 'symbol'),
                ('# Code generated by tool. DO NOT EDIT.\n' + HELPER_B_DIVERGED, 'generated'),
                ('#' * (sa.MAX_BLOB_BYTES + 1), 'tooLarge'),
                ('def make_slug(x): return x\n', 'cutoff'),
                (('def make_slug(x):\n    value = x.strip().lower()\n    for i in range(5):\n'
                  '        if i > 1:\n            value += str(i)\n    return value\n'), 'SIMILARITY_MIN'),
            ):
                write_files(repo, {b: content})
                check(reason)
            write_files(repo, {b: HELPER_B_DIVERGED,
                               **{f'src/0{i}.py': HELPER_A for i in range(sa.scan.MAX_LOCS)}})
            check('MAX_LOCS')
            write_files(repo, {f'src/0{i}.py': HELPER_A for i in range(sa.scan.MAX_SHINGLE_DF)})
            check('MAX_SHINGLE_DF')
            git(repo, 'mv', b, 'src/moved.py')
            check('missing')
            git(repo, 'mv', 'src', 'lib')
            check('area src is absent')

    def test_verify_requires_live_bypass_symbol_and_eligible_wrapper(self):
        with tempfile.TemporaryDirectory() as repo:
            init_repo(repo)
            a, b = 'storage.py', 'legacy.py'
            write_files(repo, {a: 'import os\ndef flush_durable(fd):\n    os.fsync(fd)\n',
                               b: 'import os\ndef save(fd):\n    os.fsync(fd)\n',
                               'writer.py': 'from storage import flush_durable\nflush_durable(1)\n'})
            _, candidates = sa.scan_candidates(repo, commit_all(repo), 'app')
            pid = candidates[0]['pairIds'][0]
            for name, expected in [('renamed', 'Could not verify'), ('save', 'Verified')]:
                write_files(repo, {b: f'from storage import flush_durable\ndef {name}(fd):\n    flush_durable(fd)\n'})
                result = json.loads(gate.verify_finding(repo, commit_all(repo), 'app', pid, a, b))
                self.assertEqual(result['status'], expected, result)
            write_files(repo, {a: 'def flush_durable(fd):\n    pass\n'})
            result = json.loads(gate.verify_finding(repo, commit_all(repo), 'app', pid, a, b))
            self.assertEqual(result['status'], 'Could not verify', result)

    # Bug it catches (#3789): verify_finding() calling capped scan_repo() returned "Could not verify (truncated)"
    # for both fixed findings and findings ranked past MAX_GROUPS (40) on repos with >40 candidate groups.
    def test_verify_finding_untruncated_over_40_groups(self):
        import ssotaudit_gate as gate
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, 'verify-cap-app')
            init_repo(repo)
            lines_a = [f'CONTRACT_LIMIT_{i:02d} = {i + 10}' for i in range(45)]
            lines_b = [f'CONTRACT_LIMIT_{i:02d} = {i + 100}' for i in range(45)]
            write_files(repo, {'src/a.py': '\n'.join(lines_a) + '\n', 'src/b.py': '\n'.join(lines_b) + '\n'})
            sha1 = commit_all(repo, '45-groups')

            capped = json.loads(sa.scan_repo(repo, sha1, project='verify-cap-app'))
            self.assertTrue(capped['truncated'])
            self.assertEqual(capped['candidateGroupsTotal'], 45)
            _, full = sa.scan_candidates(repo, sha1, project='verify-cap-app')
            tail_cand = full[42]
            tail_pid = tail_cand['pairIds'][0]
            tail_idx = int(tail_cand['key'].rsplit('_', 1)[1])
            top_pids = {pid for c in capped['candidates'] for pid in c['pairIds']}
            self.assertNotIn(tail_pid, top_pids)

            res_present = json.loads(gate.verify_finding(repo, sha1, 'verify-cap-app', tail_pid, 'src/a.py', 'src/b.py'))
            self.assertEqual(res_present['status'], 'Still present')

            # Equal trivial facts are a clean negative. Removing the definition loses the target.
            lines_a[tail_idx] = lines_b[tail_idx] = f'CONTRACT_LIMIT_{tail_idx:02d} = 0'
            write_files(repo, {'src/a.py': '\n'.join(lines_a) + '\n', 'src/b.py': '\n'.join(lines_b) + '\n'})
            sha2 = commit_all(repo, 'fix-tail-group')

            res_fixed = json.loads(gate.verify_finding(repo, sha2, 'verify-cap-app', tail_pid, 'src/a.py', 'src/b.py'))
            self.assertEqual(res_fixed['status'], 'Verified')

            # CLI path still accepts --max-groups (passed by ca_verifyone) and ignores it when verifying.
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = sa.main(['--repo', repo, '--sha', sha2, '--project', 'verify-cap-app',
                              '--verify-finding', tail_pid, '--canonical-path', 'src/a.py',
                              '--copy-path', 'src/b.py', '--max-groups', '1'])
            self.assertEqual((rc, json.loads(buf.getvalue())['status']), (0, 'Verified'))


if __name__ == '__main__':
    unittest.main()
