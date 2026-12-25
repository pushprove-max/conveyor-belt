# SPDX-License-Identifier: Apache-2.0
"""Audit silent fallbacks at a pinned commit, check judge evidence or verify a landed fix."""
import json
import os
import re
import sys
from functools import partial

import auditcommon
import commitaudit as ca
import fallbackaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate

PAIR_ID_RE = re.compile(r'^(swallowed-error|default-fallback|error-coerced|silent-degrade):[0-9a-f]{16}$')
SPEC = auditcommon.AuditSpec(
    name='fallback', pair_id_re=PAIR_ID_RE,
    kinds=frozenset({'Error handler', 'Config/parse', 'Check/gate', 'Shell/CLI', 'State/cache'}),
    conditions=frozenset({'Hides failure', 'Masks missing', 'Silent degrade'}),
    fix_re=re.compile(r'(PROPAGATE|FAIL-CLOSED|SURFACE-ERROR)(?:\s*,\s*(LINT-GUARD))?'),
    fix_description='PROPAGATE, FAIL-CLOSED or SURFACE-ERROR (optionally with LINT-GUARD)',
    primary='SITE', secondary='CALLER', secondary_optional=True,
    text_fields=(('TRIGGER', 'trigger'), ('HIDDEN EFFECT', 'hiddenEffect')),
    parse_skip=partial(gate._parse_skip, pair_re=PAIR_ID_RE),
)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root)
    files, skipped = auditcommon.load_files(root, sha, area)
    result = scan.scan(files, project, exclude_ids=exclude_ids, fingerprints=fingerprints)
    coverage = result['coverage']
    skipped['parseErrors'] += coverage.pop('parseErrors')
    candidates = result['candidates']
    for item in candidates:
        site = {k: item[k] for k in ('path', 'symbol', 'line')}
        site['endLine'] = site['line'] + item['evidence'].count('\n')
        item.update(kind=item['detector'], key=item['symbol'],
                    locations=[site, *item['callers']])
    return {'version': ssotaudit.VERSION, 'project': project, 'sha': sha, 'area': area,
            'skipped': skipped, **coverage}, candidates


def _bind(pid, site, caller, locations):
    for label, span, targets in [('SITE', site, locations[:1]), ('CALLER', caller, locations[1:])]:
        if span and not any(span['symbol'] == loc['symbol'] and gate._overlaps(span, loc) for loc in targets):
            return f'FINDING {pid}: {label} does not match the candidate location and symbol'
    return None


check_judge_output = partial(gate.check_judge_output, spec=SPEC, bind=_bind)


def verify_finding(repo, sha_ref, project, pair_id, site_path, caller_path, area, site_symbol, caller_symbol):
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha, 'reason': f'{reason} at {sha[:12]}'}) + '\n'

    if not PAIR_ID_RE.fullmatch(pair_id):
        return result('Could not verify', f'invalid pair ID {pair_id}')
    files, _ = auditcommon.load_files(root, sha, area)
    symbols = set()
    report = scan.scan(files, project or os.path.basename(root), verify_symbols=symbols)
    targets = [(site_path, site_symbol)]
    if caller_path or caller_symbol:
        targets.append((caller_path, caller_symbol))
    for path, symbol in targets:
        if (path, symbol) not in symbols:
            return result('Could not verify', f'{path} or symbol {symbol} missing or unreadable')
    for item in report['candidates']:
        if item['id'] == pair_id or (item['path'], item['symbol']) == targets[0]:
            return result('Still present', f'fallback in {site_path} at {site_symbol}')
    if report['coverage']['parseErrors']:
        return result('Could not verify', 'scan had parse errors')
    return result('Verified', f'no fallback in {site_path} at {site_symbol}')


if __name__ == '__main__':
    sys.exit(ssotaudit.main(scanner=scan_candidates, gate=sys.modules[__name__]))
