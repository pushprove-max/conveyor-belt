# SPDX-License-Identifier: Apache-2.0
"""Audit dead code and test-only zombies at a pinned commit, check judge evidence, or verify a deletion."""
import json
import os
import re
import sys
from functools import partial

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
import commitaudit as ca
import deadcodeaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate

PAIR_ID_RE = re.compile(r'^(test-only-symbol|unreferenced-symbol|orphan-module):[0-9a-f]{16}$')
SPEC = auditcommon.AuditSpec(
    name='deadcode',
    pair_id_re=PAIR_ID_RE,
    kinds=frozenset({'Function', 'Class', 'Constant', 'File'}),
    conditions=frozenset({'Test-only', 'Unreferenced'}),
    fix_re=re.compile(r'^(DELETE|DELETE-WITH-TESTS|MOVE-TO-TESTS)$'),
    fix_description='DELETE, DELETE-WITH-TESTS or MOVE-TO-TESTS',
    primary='SITE',
    secondary='CALLER',
    secondary_optional=True,
    text_fields=(('SUMMARY', 'summary'), ('CHECKED', 'checked')),
    parse_skip=partial(gate._parse_skip, pair_re=PAIR_ID_RE),
)


def _bind_deadcode(pid, site, caller, locations):
    if pid.startswith('test-only-symbol:') and caller is None:
        return f'FINDING {pid}: CALLER is required for test-only-symbol findings'
    return gate.bind_sides(pid, site, caller, locations, spec=SPEC)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root)
    # Always load the full pinned commit so cross-area callers are never hidden.
    corpus, skipped = auditcommon.load_corpus(root, sha)
    result = scan.scan(corpus, project, area=area, exclude_ids=exclude_ids, fingerprints=fingerprints)
    coverage = result['coverage']
    skipped['parseErrors'] += coverage.pop('parseErrors')
    return {
        'version': ssotaudit.VERSION,
        'project': project,
        'sha': sha,
        'area': area,
        'skipped': skipped,
        **coverage,
    }, result['candidates']


check_judge_output = partial(gate.check_judge_output, spec=SPEC, bind=_bind_deadcode)


def _test_names_module(site_path, test_texts):
    base = os.path.basename(site_path)
    stem = os.path.splitext(base)[0]
    needles = [site_path, base]
    stem_re = re.compile(rf'(?<![A-Za-z0-9_]){re.escape(stem)}(?![A-Za-z0-9_])') if len(stem) >= 3 else None
    for tpath, text in test_texts:
        if any(n in text for n in needles):
            return tpath
        if stem_re and stem_re.search(text):
            return tpath
    return None


def verify_finding(repo, sha_ref, project, pair_id, site_path, caller_path, area, site_symbol, caller_symbol):
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha, 'reason': f'{reason} at {sha[:12]}'}) + '\n'

    if not PAIR_ID_RE.fullmatch(pair_id):
        return result('Could not verify', f'invalid pair ID {pair_id}')
    if not site_path:
        return result('Could not verify', 'missing site path')

    det = pair_id.split(':', 1)[0]
    symbol = site_symbol or ('<module>' if det == 'orphan-module' else '')
    if not symbol:
        return result('Could not verify', 'missing site symbol')

    corpus, _ = auditcommon.load_corpus(root, sha)
    info = {}
    report = scan.scan(corpus, project or os.path.basename(root), area=area, unbounded=True, verify_info=info)

    parse_errors = info['parse_errors']
    if det == 'orphan-module' or symbol == '<module>':
        if site_path in info['present_files']:
            if site_path in parse_errors:
                return result('Could not verify', f'{site_path} had a parse error')
            for item in report['candidates']:
                if item['id'] == pair_id or (item['path'] == site_path and item['symbol'] == '<module>'):
                    return result('Still present', f'{det} in {site_path} still has no live references ({item["detector"]})')
            if site_path in info['no_live_files']:
                return result('Still present', f'{site_path} still has no live references')
            return result('Verified', f'{det} {pair_id} is no longer dead in {site_path}')
        # File is gone: check if a test still names it or if it moved.
        test_hit = _test_names_module(site_path, info['test_texts'])
        if test_hit:
            return result('Could not verify', f'test {test_hit} still names deleted module {site_path}')
        base = os.path.basename(site_path)
        moved = next((p for p in sorted(info['present_files']) if os.path.basename(p) == base and p != site_path), None)
        if moved:
            return result('Could not verify', f'{site_path} appears to have moved to {moved}')
        return result('Verified', f'deleted module {site_path} has no remaining test references')

    # Single symbol finding: only report Still present when the symbol itself still exists.
    if (site_path, symbol) in info['present_symbols']:
        if site_path in parse_errors:
            return result('Could not verify', f'{site_path} had a parse error')
        for item in report['candidates']:
            if item['id'] == pair_id or (item['path'] == site_path and item['symbol'] in (symbol, '<module>')):
                return result('Still present', f'{symbol} in {site_path} still has no live references ({item["detector"]})')
        return result('Verified', f'{symbol} in {site_path} is no longer dead')
    if site_path in parse_errors:
        return result('Could not verify', f'{site_path} had a parse error')
    other_files = sorted(p for p in info['symbol_files'].get(symbol, ()) if p != site_path)
    if other_files:
        return result('Could not verify', f'{symbol} appears to have moved to {other_files[0]}')
    if symbol in info['test_idents']:
        return result('Could not verify', f'a test still names deleted symbol {symbol}')
    return result('Verified', f'deleted symbol {symbol} from {site_path} has no remaining test references')


if __name__ == '__main__':
    sys.exit(ssotaudit.main(scanner=scan_candidates, gate=sys.modules[__name__]))
