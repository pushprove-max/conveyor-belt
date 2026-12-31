# SPDX-License-Identifier: Apache-2.0
"""Audit resource leaks and unbounded growth at a pinned commit, check judge evidence, or replay a witness."""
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
import leakaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate

PAIR_ID_RE = re.compile(
    r'^(undisposed-listener|unreleased-handle|unreaped-child-temp|unbounded-growth):[0-9a-f]{16}$'
)
SPEC = auditcommon.AuditSpec(
    name='leak',
    pair_id_re=PAIR_ID_RE,
    kinds=frozenset({'Listener/timer', 'Observer/socket', 'Handle/lock', 'Subprocess/temp', 'Collection'}),
    conditions=frozenset({'Never released', 'Grows forever', 'Error path leaks'}),
    fix_re=re.compile(r'^(ADD-CLEANUP|USE-CONTEXT-MANAGER|CAP-OR-EVICT|REAP-CHILD)$'),
    fix_description='ADD-CLEANUP, USE-CONTEXT-MANAGER, CAP-OR-EVICT or REAP-CHILD',
    primary='ACQUIRE',
    secondary='LIFECYCLE',
    secondary_optional=True,
    text_fields=(('TRIGGER', 'trigger'), ('IMPACT', 'impact')),
    parse_skip=partial(gate._parse_skip, pair_re=PAIR_ID_RE),
)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root) or 'repo'
    # Always load the full pinned commit so cross-file eviction and residency are never hidden.
    files, skipped = auditcommon.load_files(root, sha, None)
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


def verify_finding(repo, sha_ref, project, pair_id, acquire_path='', lifecycle_path='', area=None,
                   acquire_symbol=None, lifecycle_symbol=None):
    """Replay a stored finding JSON from stdin against the pinned commit SHA without quotas or residency cutoffs."""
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
        return result('Could not verify', 'missing or mismatched leak witness')

    f_acq = finding.get('acquire') if isinstance(finding.get('acquire'), dict) else {}
    f_life = finding.get('lifecycle') if isinstance(finding.get('lifecycle'), dict) else {}
    a_path = acquire_path or f_acq.get('path', '')
    if acquire_path and f_acq.get('path') and acquire_path != f_acq['path']:
        return result('Could not verify', 'acquire path does not match stored witness')
    a_sym = acquire_symbol if acquire_symbol is not None else f_acq.get('symbol')
    l_path = lifecycle_path or f_life.get('path', '')
    if lifecycle_path and f_life.get('path') and lifecycle_path != f_life['path']:
        return result('Could not verify', 'lifecycle path does not match stored witness')

    files, _ = auditcommon.load_files(root, sha, None)
    status, reason = scan.verify_witness(
        files, project or os.path.basename(root) or 'repo', pair_id, witness, a_path, a_sym, l_path,
    )
    return result(status, reason)


if __name__ == '__main__':
    sys.exit(ssotaudit.main(scanner=scan_candidates, gate=sys.modules[__name__]))
