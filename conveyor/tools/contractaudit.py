# SPDX-License-Identifier: Apache-2.0
"""Audit cross-boundary contract & API drift at a pinned commit, check judge evidence, or replay a witness."""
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
import contractaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate

PAIR_ID_RE = re.compile(r'^(route-drift|payload-key-drift|cli-flag-drift|env-name-drift):[0-9a-f]{16}$')
SPEC = auditcommon.AuditSpec(
    name='contract',
    pair_id_re=PAIR_ID_RE,
    kinds=frozenset({'HTTP/WS route', 'JSON payload', 'CLI flag', 'Env/config'}),
    conditions=frozenset({'Breaks call', 'Missing requirement', 'Incompatible response'}),
    fix_re=re.compile(r'^(ALIGN-CONSUMER|ALIGN-PRODUCER|REMOVE-STALE)$'),
    fix_description='ALIGN-CONSUMER, ALIGN-PRODUCER or REMOVE-STALE',
    primary='PRODUCER',
    secondary='CONSUMER',
    secondary_optional=False,
    text_fields=(('SUMMARY', 'summary'), ('MISMATCH', 'mismatch'), ('IMPACT', 'impact')),
    extra_exts=scan.EXTRA_EXTS,
    extra_names=scan.EXTRA_NAMES,
    parse_skip=partial(gate._parse_skip, pair_re=PAIR_ID_RE),
)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root) or 'repo'
    # Always load the full pinned commit so cross-area producer/consumer pairs are never hidden.
    files, skipped = auditcommon.load_files(
        root, sha, None, extra_exts=scan.EXTRA_EXTS, extra_names=scan.EXTRA_NAMES,
    )
    result = scan.scan(files, project, area=area, exclude_ids=exclude_ids, fingerprints=fingerprints)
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


check_judge_output = partial(gate.check_judge_output, spec=SPEC, bind=partial(gate.bind_sides, spec=SPEC))


def verify_finding(repo, sha_ref, project, pair_id, producer_path='', consumer_path='', area=None,
                   producer_symbol=None, consumer_symbol=None):
    """Replay a stored finding JSON from stdin against the pinned commit SHA."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha, 'reason': f'{reason} at {sha[:12]}'}) + '\n'

    if not PAIR_ID_RE.fullmatch(pair_id):
        return result('Could not verify', f'invalid pair ID {pair_id}')
    raw_in = sys.stdin.read()
    if not raw_in.strip():
        return result('Could not verify', 'missing stored finding JSON on stdin')
    try:
        finding = json.loads(raw_in)
    except json.JSONDecodeError as exc:
        return result('Could not verify', f'invalid finding JSON on stdin: {exc.msg}')
    if not isinstance(finding, dict):
        return result('Could not verify', 'stored finding on stdin must be a JSON object')
    witness = finding.get('witness')
    if not isinstance(witness, dict) or not witness or finding.get('pairId') != pair_id:
        return result('Could not verify', 'missing or mismatched contract witness')

    f_prod = finding.get('producer') if isinstance(finding.get('producer'), dict) else {}
    f_cons = finding.get('consumer') if isinstance(finding.get('consumer'), dict) else {}
    p_path = producer_path or f_prod.get('path', '')
    c_path = consumer_path or f_cons.get('path', '')
    if producer_path and f_prod.get('path') and producer_path != f_prod['path']:
        return result('Could not verify', 'producer path does not match stored witness')
    if consumer_path and f_cons.get('path') and consumer_path != f_cons['path']:
        return result('Could not verify', 'consumer path does not match stored witness')
    p_sym = producer_symbol if producer_symbol is not None else f_prod.get('symbol')
    c_sym = consumer_symbol if consumer_symbol is not None else f_cons.get('symbol')

    files, _ = auditcommon.load_files(
        root, sha, None, extra_exts=scan.EXTRA_EXTS, extra_names=scan.EXTRA_NAMES,
    )
    status, reason = scan.verify_witness(
        files, project or os.path.basename(root) or 'repo', pair_id, witness, p_path, c_path, p_sym, c_sym,
    )
    return result(status, reason)


if __name__ == '__main__':
    sys.exit(ssotaudit.main(scanner=scan_candidates, gate=sys.modules[__name__]))
