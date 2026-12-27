# SPDX-License-Identifier: Apache-2.0
"""Audit guard conflicts, check pinned quotes and replay landed findings."""
import json
import os
import re
import sys
from functools import partial

import auditcommon
import commitaudit as ca
import guardaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate

PAIR_ID_RE = re.compile(r'^(guard-blocks-feature|guard-contradiction|guard-false-positive|guard-breaks-recovery):[0-9a-f]{16}$')
SPEC = auditcommon.AuditSpec(
    name='guard', pair_id_re=PAIR_ID_RE, extra_exts=frozenset(scan.CONFIG),
    kinds=frozenset({'Hook/sandbox', 'Validator/allowlist', 'CSP/CORS/auth', 'Limit/timeout', 'State/lock gate'}),
    conditions=frozenset({'Breaks feature', 'Contradicts guard', 'False positive'}),
    fix_re=re.compile(r'(ALIGN-CONTRACT|SCOPE-GUARD|RELAX-GUARD|ADD-ESCAPE)(?:\s*,\s*(LINT-GUARD))?'),
    fix_description='ALIGN-CONTRACT, SCOPE-GUARD, RELAX-GUARD or ADD-ESCAPE (optionally with LINT-GUARD)',
    primary='GUARD', secondary='CONFLICT', text_fields=(('TRIGGER', 'trigger'), ('IMPACT', 'impact')),
    parse_skip=partial(gate._parse_skip, pair_re=PAIR_ID_RE),
)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root)
    files, skipped = auditcommon.load_files(root, sha, area, scan.CONFIG)
    candidates = scan.scan(files, project)
    for item in candidates:
        key = item['symbol']
        locations = [{'path': item['path'], 'line': item['line'], 'symbol': key}]
        locations.extend(dict(c['caller'], symbol=key) for c in item['witness']['conflicts'])
        item.update(kind=item['detector'], key=key, pairIds=[item['id']], locations=locations)
    actionable, handled = auditcommon.filter_handled(candidates, exclude_ids or (), fingerprints)
    rules = {path: oid for mode, _, oid, _, path in auditcommon.list_tree(root, sha, '.conveyor')
             if mode in ('100644', '100755') and (path == '.conveyor/card-rules.md'
             or (path.startswith('.conveyor/rules/') and path.endswith('.md')))}
    # Other area rules are available by path in the pinned judge worktree.
    context = {path: oid for path, oid in rules.items() if path in ('.conveyor/card-rules.md', '.conveyor/rules/guards.md')}
    blobs = auditcommon.batch_read_blobs(root, list(context.values()))
    return {'version': ssotaudit.VERSION, 'project': project, 'sha': sha, 'area': area,
            'scannedFiles': len(files), 'skipped': skipped, 'candidateGroupsTotal': len(candidates),
            'handledGroups': handled, 'ruleFiles': list(rules),
            'rules': {path: blobs[oid].decode() for path, oid in context.items()}}, actionable


def check_judge_output(*args):
    report = json.loads(gate.check_judge_output(*args, spec=SPEC, bind=partial(gate.bind_sides, spec=SPEC)))
    held = set()
    for item in report['findings']:
        field = item['key'].rsplit(':', 1)[-1]
        sensitive = field in ('tool_name', 'tool', 'sandbox', 'csp', 'origin') or item['kind'] in ('Hook/sandbox', 'CSP/CORS/auth')
        if sensitive and item['fix'] in ('RELAX-GUARD', 'ADD-ESCAPE'):
            held.add(item['pairId'])
    for item in report['findings'] + report['cards']:
        item['forceHeld'] = item['pairId'] in held
    return json.dumps(report, separators=(',', ':')) + '\n'


def verify_finding(repo, sha_ref, project, pair_id, guard_path, conflict_path, area, guard_symbol, conflict_symbol):
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha, 'reason': f'{reason} at {sha[:12]}'}) + '\n'

    if not PAIR_ID_RE.fullmatch(pair_id) or pair_id.split(':')[0] in scan.JUDGE:
        return result('Could not verify', 'no replayable guard witness')
    finding = json.load(sys.stdin)
    witness = finding.get('witness')
    if not witness or finding.get('pairId') != pair_id or not finding.get('scanSha'):
        return result('Could not verify', 'missing or mismatched guard witness')
    original = ca.revision(root, finding['scanSha'], '--sha')
    files, _ = auditcommon.load_files(root, original, area, scan.CONFIG)
    hit = next((c for c in scan.scan(files, project or os.path.basename(root)) if c['id'] == pair_id), None)
    if not hit or hit['witness'] != witness:
        return result('Could not verify', 'witness does not match the pinned scan')
    files, _ = auditcommon.load_files(root, sha, area, scan.CONFIG)
    for kind, key, expected, site, detector, ordinal, bucket in scan.contracts(files):
        if (site['path'], key, detector, ordinal, kind) != (
                hit['path'], hit['symbol'], hit['detector'], hit['ordinal'], witness['kind']):
            continue
        replay = [(c['actual'], c['caller']) for c in witness['conflicts']]
        conflicts = scan._conflicts(kind, key, expected, bucket + replay)
        if conflicts is None:
            return result('Could not verify', 'guard cannot be evaluated')
        if conflicts:
            return result('Still present', f'{key} rejects a witnessed or current value')
        return result('Verified', f'{key} accepts the witnessed and current values')
    return result('Could not verify', 'guard missing or changed kind')


if __name__ == '__main__':
    sys.exit(ssotaudit.main(scanner=scan_candidates, gate=sys.modules[__name__]))
