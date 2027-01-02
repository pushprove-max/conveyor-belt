# SPDX-License-Identifier: Apache-2.0
"""Unit tests for SSOT accepted-skip exact pair locations (#4973), split out of ssotaudit.test.py for the size limit."""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
HELPERS = os.path.join(ENGINE, 'tests', 'helpers')
for p in (HERE, HELPERS):
    if p not in sys.path:
        sys.path.insert(0, p)
import ssotaudit as sa
import ssotaudit_gate as gate
from ssotaudit_repo import commit_all, init_repo, write_files

HELPER_A = """def normalize_slug(raw_text):
    cleaned = raw_text.strip().lower()
    cleaned = cleaned.replace('_', '-')
    parts = [p for p in cleaned.split(' ') if p]
    result = '-'.join(parts)
    if len(result) > 40:
        result = result[:40]
    if not result:
        return 'item'
    return result
"""

HELPER_B_DIVERGED = """def make_slug(input_val):
    cleaned = input_val.strip().lower()
    cleaned = cleaned.replace('_', '-')
    parts = [p for p in cleaned.split(' ') if p]
    result = '-'.join(parts)
    if len(result) > 64:
        result = result[:64]
    if not result:
        return 'default'
    return result
"""

HELPER_C_IDENTICAL = HELPER_A.replace('normalize_slug', 'slugify_other').replace('raw_text', 'text_in')


class SsotSkipLocationsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ca_pair_meta = subprocess.run(
            ['bash', '-c', '. "$1" && printf "%s" "$CA_PAIR_META"', '_', os.path.join(ENGINE, 'lib', 'codeaudit.sh')],
            check=True, capture_output=True, text=True,
        ).stdout

    def _skip_location(self, dossier_path, pid):
        # Reuse ca_pair_meta from conveyor/lib/codeaudit.sh, the single skip location formatter.
        return subprocess.run(
            ['jq', '-r', '--arg', 'p', pid, f'{self.ca_pair_meta} ca_pair_meta(.)[$p].location // empty', dossier_path],
            check=True, capture_output=True, text=True,
        ).stdout.strip()

    # Bug caught (#4973): rejecting a pair made from the 2nd and 3rd files must point at those two files, not the 1st.
    def test_three_file_groups_and_filtered_pairs_report_exact_skip_locations(self):
        with tempfile.TemporaryDirectory() as tmp:
            tri_repo = os.path.join(tmp, 'tri-app')
            init_repo(tri_repo)
            write_files(tri_repo, {
                'src/a.py': HELPER_A,
                'src/b.py': HELPER_B_DIVERGED,
                'src/c.py': HELPER_C_IDENTICAL,
            })
            tri_sha = commit_all(tri_repo, 'three-helpers')
            tri_doc = json.loads(sa.scan_repo(tri_repo, tri_sha, project='tri-app'))
            tri_cand = tri_doc['candidates'][0]
            all_pids = tri_cand['pairIds']
            loc_a, loc_b, loc_c = tri_cand['locations'][:3]
            kb, kc = sa.scan.norm_key(loc_b['symbol']), sa.scan.norm_key(loc_c['symbol'])
            bc_pid = sa.scan.pair_id('tri-app', tri_cand['kind'], min(kb, kc), (loc_b['path'], kb), (loc_c['path'], kc))
            self.assertIn(bc_pid, all_pids)
            self.assertNotIn('pairLocations', tri_cand)
            tri_dossier = os.path.join(tmp, 'tri-dossier.json')
            tri_reply = os.path.join(tmp, 'tri-reply.txt')
            with open(tri_dossier, 'w', encoding='utf-8') as fh:
                json.dump(tri_doc, fh)
            with open(tri_reply, 'w', encoding='utf-8') as fh:
                fh.write(f'SKIP: {bc_pid} | UNRELATED: distinct responsibilities\n')
            tri_skip = json.loads(gate.check_judge_output(tri_repo, tri_sha, tri_dossier, tri_reply))['skipped'][0]
            self.assertEqual(tri_skip['pairId'], bc_pid)
            self.assertNotIn('location', tri_skip)
            tri_loc = self._skip_location(tri_dossier, bc_pid)
            self.assertIn(loc_b['path'], tri_loc)
            self.assertIn(loc_c['path'], tri_loc)
            self.assertNotIn(loc_a['path'], tri_loc)

            # Filtered down to B-C alone (A-B and A-C skipped in prior run) keeps all 3 locations and still points at B-C.
            other_fps = {pid: tri_cand['evidenceFingerprint'] for pid in all_pids if pid != bc_pid}
            bc_only_doc = json.loads(sa.scan_repo(tri_repo, tri_sha, project='tri-app', fingerprints=other_fps))
            bc_cand = bc_only_doc['candidates'][0]
            self.assertEqual(bc_cand['pairIds'], [bc_pid])
            self.assertEqual(len(bc_cand['locations']), 3)
            self.assertNotIn('pairLocations', bc_cand)
            bc_dossier = os.path.join(tmp, 'bc-dossier.json')
            with open(bc_dossier, 'w', encoding='utf-8') as fh:
                json.dump(bc_only_doc, fh)
            bc_skip = json.loads(gate.check_judge_output(tri_repo, tri_sha, bc_dossier, tri_reply))['skipped'][0]
            self.assertEqual(bc_skip['pairId'], bc_pid)
            self.assertNotIn('location', bc_skip)
            bc_loc = self._skip_location(bc_dossier, bc_pid)
            self.assertIn(loc_b['path'], bc_loc)
            self.assertIn(loc_c['path'], bc_loc)
            self.assertNotIn(loc_a['path'], bc_loc)

            # 3-file diverged-contract group resolves exact pair locations from pairs map.
            fact_repo = os.path.join(tmp, 'tri-fact-app')
            init_repo(fact_repo)
            write_files(fact_repo, {
                'src/a.py': 'LIMIT_VAL = 1\n',
                'src/b.py': 'LIMIT_VAL = 2\n',
                'src/c.py': 'LIMIT_VAL = 3\n',
            })
            fact_sha = commit_all(fact_repo, 'three-facts')
            fact_doc = json.loads(sa.scan_repo(fact_repo, fact_sha, project='tri-fact-app'))
            fc = fact_doc['candidates'][0]
            self.assertNotIn('pairLocations', fc)
            f_bc = sa.scan.pair_id('tri-fact-app', 'diverged-contract', fc['key'],
                                   ('src/b.py', 'limit_val'), ('src/c.py', 'limit_val'))
            self.assertIn(f_bc, fc['pairIds'])
            fact_dos = os.path.join(tmp, 'fact-dos.json')
            fact_reply = os.path.join(tmp, 'fact-reply.txt')
            with open(fact_dos, 'w', encoding='utf-8') as fh:
                json.dump(fact_doc, fh)
            with open(fact_reply, 'w', encoding='utf-8') as fh:
                fh.write(f'SKIP: {f_bc} | UNRELATED: distinct limits\n')
            fact_skip = json.loads(gate.check_judge_output(fact_repo, fact_sha, fact_dos, fact_reply))['skipped'][0]
            self.assertEqual(fact_skip['pairId'], f_bc)
            self.assertNotIn('location', fact_skip)
            fact_loc = self._skip_location(fact_dos, f_bc)
            self.assertIn('src/b.py', fact_loc)
            self.assertIn('src/c.py', fact_loc)
            self.assertNotIn('src/a.py', fact_loc)

    # Bug caught (#4973, E11): adding pairLocations to an 8-file group made all 28 pairs oversized at max_bytes=2048.
    def test_wide_eight_file_group_batches_and_reports_exact_skip_location(self):
        with tempfile.TemporaryDirectory() as tmp:
            wide_repo = os.path.join(tmp, 'wide-app')
            init_repo(wide_repo)
            write_files(wide_repo, {f'src/worker_{i}.py': f'CONTRACT_LIMIT_00 = {i + 1}\n' for i in range(8)})
            wide_sha = commit_all(wide_repo, 'eight-workers')
            bdir_wide = os.path.join(tmp, 'batches-wide')
            mw = json.loads(sa.scan_repo(wide_repo, wide_sha, project='wide-app', max_bytes=2048,
                                         batches_dir=bdir_wide, max_batches=10))
            self.assertEqual(mw['oversizedPairs'], [])
            self.assertFalse(mw['truncated'])
            self.assertEqual(mw['expectedPairs'], 28)
            first_batch = os.path.join(bdir_wide, mw['batchFiles'][0])
            with open(first_batch, encoding='utf-8') as fh:
                bdoc = json.load(fh)
            self.assertNotIn('pairLocations', bdoc['candidates'][0])
            target_pid = sa.scan.pair_id('wide-app', 'diverged-contract', 'contract_limit_00',
                                         ('src/worker_6.py', 'contract_limit_00'),
                                         ('src/worker_7.py', 'contract_limit_00'))
            target_batch = None
            for name in mw['batchFiles']:
                bpath = os.path.join(bdir_wide, name)
                with open(bpath, encoding='utf-8') as fh:
                    if target_pid in json.load(fh)['candidates'][0]['pairIds']:
                        target_batch = bpath
                        break
            self.assertIsNotNone(target_batch)
            wide_reply = os.path.join(tmp, 'wide-reply.txt')
            with open(wide_reply, 'w', encoding='utf-8') as fh:
                fh.write(f'SKIP: {target_pid} | UNRELATED: distinct worker limits\n')
            wide_skip = json.loads(gate.check_judge_output(wide_repo, wide_sha, target_batch, wide_reply))['skipped'][0]
            self.assertEqual(wide_skip['pairId'], target_pid)
            self.assertNotIn('location', wide_skip)
            wide_loc = self._skip_location(target_batch, target_pid)
            self.assertIn('src/worker_6.py', wide_loc)
            self.assertIn('src/worker_7.py', wide_loc)
            self.assertNotIn('src/worker_0.py', wide_loc)


if __name__ == '__main__':
    unittest.main()
