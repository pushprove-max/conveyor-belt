# SPDX-License-Identifier: Apache-2.0
"""Audit concurrency, atomicity, and missing timeouts at a pinned commit, check judge evidence, or verify fixes."""
import ast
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
import concurrencyaudit_scan as scan
import ssotaudit
import ssotaudit_gate as gate
from securityaudit import _check_path_state

PAIR_ID_RE = re.compile(r'^(missing-timeout|unsafe-write|blocking-lock|stale-async):[0-9a-f]{16}$')
SPEC = auditcommon.AuditSpec(
    name='concurrency',
    pair_id_re=PAIR_ID_RE,
    kinds=frozenset({'File state', 'Lock scope', 'Subprocess/CLI', 'Network/DB', 'Async UI'}),
    conditions=frozenset({'Corrupts state', 'Hangs forever', 'Stale response', 'Stalls work'}),
    fix_re=re.compile(r'^(ATOMIC-WRITE|ADD-LOCK|ADD-TIMEOUT|GUARD-STALE-ASYNC|MOVE-OUT-OF-LOCK|OFFLOAD-BLOCKING)$'),
    fix_description='ATOMIC-WRITE, ADD-LOCK, ADD-TIMEOUT, GUARD-STALE-ASYNC, MOVE-OUT-OF-LOCK or OFFLOAD-BLOCKING',
    primary='SITE',
    secondary='CONTENDER',
    secondary_optional=True,
    text_fields=(('TRIGGER', 'trigger'), ('IMPACT', 'impact')),
    parse_skip=partial(gate._parse_skip, pair_re=PAIR_ID_RE),
)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints):
    project = project or os.path.basename(root) or 'repo'
    # Always load the full pinned commit so cross-file contenders and callers are never hidden.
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


def _check_fix_and_contender(f):
    pid, fix = f['pairId'], f['fix']
    det = pid.split(':', 1)[0]
    allowed = scan.LEGAL_FIXES.get(det, frozenset())
    if fix not in allowed:
        return f'FINDING {pid}: FIX {fix} is not allowed for detector {det}'
    if fix != 'ADD-TIMEOUT' and not f.get('contender'):
        return f'FINDING {pid}: CONTENDER is required for fix {fix}'
    return None


check_judge_output = partial(
    gate.check_judge_output,
    spec=SPEC,
    bind=partial(gate.bind_sides, spec=SPEC),
    check=_check_fix_and_contender,
)


def verify_finding(repo, sha_ref, project, pair_id, site_path='', contender_path='', area=None,
                   site_symbol=None, contender_symbol=None):
    """Rescan scanSha and HEAD without caps; return Could not verify on missing/moved code."""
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
    if not isinstance(finding, dict) or finding.get('pairId') != pair_id:
        return result('Could not verify', 'missing or mismatched stored concurrency finding')
    scan_sha_ref = finding.get('scanSha')
    if not isinstance(scan_sha_ref, str) or not scan_sha_ref.strip():
        return result('Could not verify', 'missing scanSha on stored finding')
    try:
        scan_sha = ca.revision(root, scan_sha_ref, '--sha')
    except ValueError as exc:
        return result('Could not verify', f'invalid scanSha: {exc}')

    f_site = finding.get('site') if isinstance(finding.get('site'), dict) else {}
    f_cont = finding.get('contender') if isinstance(finding.get('contender'), dict) else {}
    target_path = site_path or f_site.get('path', '')
    cont_path = contender_path or f_cont.get('path', '')
    target_sym = site_symbol if site_symbol is not None else (f_site.get('symbol') or '')
    det = pair_id.split(':', 1)[0]
    proj = project or os.path.basename(root) or 'repo'

    orig_err = _check_path_state(root, scan_sha, target_path)
    if orig_err:
        return result('Could not verify', f'original {orig_err}')
    orig_files, _ = auditcommon.load_files(root, scan_sha, None)
    orig_res = scan.scan(orig_files, proj, area=area, unbounded=True)
    orig_ids = {c['id'] for c in orig_res['candidates']}
    if pair_id not in orig_ids:
        return result('Could not verify', f'finding {pair_id} not reproducible at scan commit {scan_sha[:12]}')

    for path in (target_path, cont_path):
        if not path:
            continue
        err = _check_path_state(root, sha, path)
        if err:
            return result('Could not verify', err)

    head_files, _ = auditcommon.load_files(root, sha, None)
    head_by_path = {sf.path: sf for sf in head_files}
    for path in dict.fromkeys(p for p in (target_path, cont_path) if p):
        sf = head_by_path.get(path)
        if sf is None:
            return result('Could not verify', f'{path} was skipped by the scanner corpus')
        if sf.lang == 'python':
            try:
                ast.parse(sf.text, filename=path)
            except (SyntaxError, ValueError):
                return result('Could not verify', f'{path} has a parse error')

    head_info = {}
    head_res = scan.scan(head_files, proj, area=area, unbounded=True, verify_info=head_info)
    if target_sym and (target_path, target_sym) not in head_info['present_symbols']:
        return result('Could not verify', f'symbol {target_sym} in {target_path} is missing or renamed')

    head_ids = {c['id'] for c in head_res['candidates']}
    if pair_id in head_ids:
        return result('Still present', f'pair {pair_id} is still detected')

    orig_same_owner = {
        c['id'] for c in orig_res['candidates']
        if (c['detector'], c['path'], c['symbol']) == (det, target_path, target_sym)
    }
    moved_ids = [
        c['id'] for c in head_res['candidates']
        if (c['detector'], c['path'], c['symbol']) == (det, target_path, target_sym)
        and c['id'] not in orig_same_owner
    ]
    if moved_ids:
        return result(
            'Could not verify',
            f'{det} under {target_path}:{target_sym} gained new ID {moved_ids[0]} (possible move)',
        )
    return result('Verified', f'pair {pair_id} is no longer detected')


if __name__ == '__main__':
    sys.exit(ssotaudit.main(scanner=scan_candidates, gate=sys.modules[__name__]))
