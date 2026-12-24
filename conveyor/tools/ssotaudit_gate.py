# SPDX-License-Identifier: Apache-2.0
"""Allowlist judge-output parser, pinned-SHA proof gates, and post-landing verifier for ssot-audit.

auditcommon reads the pinned blobs and parses the judge's text. ssotaudit supplies the detectors."""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
import commitaudit as ca
import ssotaudit as sa
import ssotaudit_scan as scan
from auditcommon import _load_pinned_blobs, _valid_repo_path, _verify_quote

LOC_RE = auditcommon.LOC_RE
LEAD_RE = auditcommon.LEAD_RE
TRAIL_RE = auditcommon.TRAIL_RE
_tag = auditcommon._tag
_unquote_val = auditcommon._unquote_val
_parse_loc = auditcommon._parse_loc
_trim_body = auditcommon._trim_body

KINDS = frozenset({'Helper', 'Fact', 'State contract', 'Wrapper', 'UI primitive'})
CONDITIONS = frozenset({'Diverged', 'Bypass', 'Exact copy'})
FIX_RE = re.compile(r'^(CONSOLIDATE|EXTRACT)(?:\s*,\s*(LINT-GUARD))?$')
PAIR_ID_RE = re.compile(r'^(?:duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}$')
SPEC = auditcommon.AuditSpec(
    name='SSOT', pair_id_re=PAIR_ID_RE, kinds=KINDS, conditions=CONDITIONS, fix_re=FIX_RE,
    fix_description='CONSOLIDATE or EXTRACT (with optional ", LINT-GUARD")',
    primary='CANONICAL', secondary='COPY',
)
STRAY_TAG_RE = SPEC.stray_tag_re


def _fence_map(lines):
    return auditcommon._fence_map(lines, SPEC)


def _parse_blocks(lines):
    return auditcommon._parse_blocks(lines, SPEC)


def _candidate_locations(cand):
    locations = cand.get('locations')
    if not isinstance(locations, list) or not locations:
        raise ValueError(f'dossier candidate {cand.get("id")} needs locations')
    for i, loc in enumerate(locations, 1):
        if isinstance(loc, dict):
            path, symbol = loc.get('path'), loc.get('symbol')
            start = loc.get('line')
            # Facts and wrapper calls occupy a single line.
            end = loc.get('endLine', start)
            if (isinstance(path, str) and _valid_repo_path(path)
                    and isinstance(symbol, str) and symbol.strip()
                    and type(start) is int and type(end) is int and 1 <= start <= end):
                yield {'path': path, 'startLine': start, 'endLine': end, 'symbol': symbol}
                continue
        raise ValueError(f'dossier candidate {cand.get("id")} has invalid location {i}: {loc!r}')


def _load_dossier_pairs(dossier_path, sha):
    with open(dossier_path, encoding='utf-8') as fh:
        dossier = json.load(fh)
    if not isinstance(dossier, dict) or not isinstance(dossier.get('candidates'), list):
        raise TypeError(f'dossier {dossier_path} is not a valid SSOT dossier')
    dossier_sha = dossier.get('sha')
    if isinstance(dossier_sha, str) and dossier_sha != sha:
        raise ValueError(f'pinned sha {sha} does not match dossier sha {dossier_sha}')
    pair_meta = {}
    for cand in dossier['candidates']:
        if not isinstance(cand, dict) or not isinstance(cand.get('pairIds'), list):
            raise TypeError(f'invalid dossier candidate: {cand!r}')
        meta = {'groupId': cand.get('id'), 'detectorKind': cand.get('kind'), 'key': cand.get('key'),
                'locations': list(_candidate_locations(cand))}
        for pid in cand['pairIds']:
            if not isinstance(pid, str) or not PAIR_ID_RE.fullmatch(pid):
                raise ValueError(f'invalid dossier pairId: {pid!r}')
            pair_meta.setdefault(pid, meta)
    return pair_meta


def _overlaps(a, b):
    return a['path'] == b['path'] and a['startLine'] <= b['endLine'] and b['startLine'] <= a['endLine']


def _gate_finding(f, pair_meta, dismissed, seen, entries, blobs):
    pid = f['pairId']
    if pid not in pair_meta:
        return f'FINDING {pid} is not a candidate pairId of the dossier'
    if pid in dismissed:
        return f'FINDING {pid} was dismissed by the owner'
    if pid in seen:
        return f'a second FINDING for {pid}'
    cn, cp = f['canonical'], f['copy']
    if _overlaps(cn, cp):
        return (f'FINDING {pid} has overlapping spans in {cn["path"]}: '
                f'{cn["startLine"]}-{cn["endLine"]} overlaps {cp["startLine"]}-{cp["endLine"]}')
    err_c, prod_c = _verify_quote('canonical', cn, entries, blobs)
    if err_c:
        return f'FINDING {pid}: {err_c}'
    err_k, prod_k = _verify_quote('copy', cp, entries, blobs)
    if err_k:
        return f'FINDING {pid}: {err_k}'
    if not (prod_c or prod_k):
        return f'FINDING {pid}: neither canonical nor copy is a production file'
    locations = pair_meta[pid]['locations']
    if not any(_overlaps(cn, loc) for loc in locations):
        return f'FINDING {pid}: canonical quote does not overlap a candidate location'
    if not any(_overlaps(cp, loc) or re.search(rf'(?<!\w){re.escape(loc["symbol"])}(?!\w)', cp['quote'])
               for loc in locations):
        return f'FINDING {pid}: copy quote must overlap a candidate location or name a candidate symbol'
    return None


def _link_cards(kept_findings, kept_by_pair, raw_cards, skipped):
    cards_by_pair, kept_cards = {}, []
    for c in raw_cards:
        pid, ln = c['pairId'], c['line']
        if pid not in kept_by_pair:
            skipped.append({'line': ln, 'why': f'CARD {c["n"]} is for {pid}, which has no verified FINDING'})
            continue
        if pid in cards_by_pair:
            skipped.append({'line': ln, 'why': f'CARD {c["n"]}: a second CARD for {pid}'})
            continue
        f_obj = kept_by_pair[pid]
        card_out = {'n': c['n'], 'line': ln, 'title': c['title'], 'pairId': pid, 'kind': f_obj['kind'],
                    'condition': f_obj['condition'], 'fix': f_obj['fix'], 'lintGuard': f_obj['lintGuard'],
                    'body': c['body']}
        cards_by_pair[pid] = card_out
        kept_cards.append(card_out)
    final_findings = []
    for f in kept_findings:
        if f['pairId'] not in cards_by_pair:
            skipped.append({'line': f['line'], 'why': f'FINDING {f["pairId"]} has no valid CARD block'})
            continue
        final_findings.append(f)
    if len(final_findings) > sa.MAX_GROUPS:
        for extra in final_findings[sa.MAX_GROUPS:]:
            skipped.append({'line': extra['line'], 'why': f'FINDING {extra["pairId"]} is over the limit of {sa.MAX_GROUPS} findings'})
        final_findings = final_findings[:sa.MAX_GROUPS]
        keep_ids = {f['pairId'] for f in final_findings}
        kept_cards = [c for c in kept_cards if c['pairId'] in keep_ids]
    return final_findings, kept_cards


def check_judge_output(repo, sha_ref, dossier_path, text_path, dismissed_csv=''):
    """Parse judge text and enforce all hard proof gates against pinned-SHA Git blobs."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')
    pair_meta = _load_dossier_pairs(dossier_path, sha)
    dismissed = {x.strip() for x in dismissed_csv.split(',') if x.strip()}
    with open(text_path, 'rb') as fh:
        raw_text = fh.read().decode('utf-8', 'replace')
    lines = raw_text[:-1].split('\n') if raw_text.endswith('\n') else (raw_text.split('\n') if raw_text else [])
    raw_findings, raw_cards, skipped = _parse_blocks(lines)

    paths = {loc['path'] for f in raw_findings for loc in (f['canonical'], f['copy'])}
    entries, blobs = _load_pinned_blobs(root, sha, paths)
    kept_by_pair, kept_findings = {}, []
    for f in raw_findings:
        why = _gate_finding(f, pair_meta, dismissed, kept_by_pair, entries, blobs)
        if why:
            skipped.append({'line': f['line'], 'why': why})
            continue
        enriched = {**f, **pair_meta[f['pairId']]}
        del enriched['locations']
        kept_by_pair[f['pairId']] = enriched
        kept_findings.append(enriched)
    final_findings, kept_cards = _link_cards(kept_findings, kept_by_pair, raw_cards, skipped)
    skipped.sort(key=lambda x: x['line'])
    return json.dumps({'findings': final_findings, 'cards': kept_cards, 'skipped': skipped}, separators=(',', ':')) + '\n'


def _paths_have_parse_error(root, sha, paths):
    """Return True if any tracked file in paths fails prepare_files() at sha."""
    for p in dict.fromkeys(p for p in paths if p and _valid_repo_path(p)):
        files, skipped = sa.load_files(root, sha, p)
        if skipped.get('parseErrors', 0) > 0:
            return True
        _, perrs = scan.prepare_files(files)
        if perrs > 0:
            return True
    return False


def verify_finding(repo, sha_ref, project, pair_id, canonical_path='', copy_path='', area=None):
    """Verify whether a landed SSOT finding is Verified, Still present, or Could not verify."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')
    short = sha[:12]
    meta, actionable = sa.scan_candidates(root, sha, project, area)
    for cand in actionable:
        if pair_id in (cand.get('pairIds') or ()):
            return json.dumps({'status': 'Still present', 'sha': sha,
                               'reason': f'pair {pair_id} is still detected at {short}'}, separators=(',', ':')) + '\n'
    if (meta.get('skipped') or {}).get('parseErrors', 0) > 0 and _paths_have_parse_error(root, sha, [canonical_path, copy_path]):
        return json.dumps({'status': 'Could not verify', 'sha': sha,
                           'reason': f'a finding file had a parse error at {short}'}, separators=(',', ':')) + '\n'
    return json.dumps({'status': 'Verified', 'sha': sha,
                       'reason': f'pair {pair_id} is no longer detected at {short}'}, separators=(',', ':')) + '\n'
