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
PAIR_ID_RE = sa.PAIR_ID_RE


def _parse_skip(text, pair_re=PAIR_ID_RE):
    pid, _, reason = text.partition('|')
    pid, reason = _unquote_val(pid), reason.strip()
    if not pair_re.fullmatch(pid) or not reason or any(c in reason for c in '\r\x00'):
        raise ValueError('expected <pairId> | <one-line reason>')
    return {'pairId': pid, 'why': reason}


def parse_coded_skip(text, *, name, pair_re, codes):
    """Allow only `<pairId> | <allowlisted code> | <one-line reason>` and reject refusal prose."""
    if not isinstance(text, str):
        raise TypeError('SKIP must be a string')
    parts = text.split('|', 2)
    if len(parts) != 3:
        raise ValueError(f'expected <pairId> | <{"|".join(sorted(codes))}> | <one-line reason>')
    pid, code, reason = _unquote_val(parts[0]), _unquote_val(parts[1]), parts[2].strip()
    if not pair_re.fullmatch(pid):
        raise ValueError(f'invalid {name} pairId "{pid}"')
    known = {c.lower(): c for c in codes}
    if code.lower() not in known:
        raise ValueError(f'SKIP code "{code}" is not one of {", ".join(sorted(codes))}')
    code = known[code.lower()]
    if not reason or any(c in reason for c in '\r\x00\n'):
        raise ValueError('SKIP reason must be a single non-empty line')
    if auditcommon.is_refusal_prose(reason) or auditcommon.is_refusal_prose(text):
        raise ValueError('SKIP reason contains refusal prose')
    return {'pairId': pid, 'why': f'{code}: {reason}', 'skipCode': code}


SPEC = auditcommon.AuditSpec(
    name='SSOT', pair_id_re=PAIR_ID_RE, kinds=KINDS, conditions=CONDITIONS, fix_re=FIX_RE,
    fix_description='CONSOLIDATE or EXTRACT (with optional ", LINT-GUARD")',
    primary='CANONICAL', secondary='COPY', parse_skip=_parse_skip,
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


def _load_dossier_pairs(dossier_path, sha, spec=SPEC):
    with open(dossier_path, encoding='utf-8') as fh:
        dossier = json.load(fh)
    if not isinstance(dossier, dict) or not isinstance(dossier.get('candidates'), list):
        raise TypeError(f'dossier {dossier_path} is not a valid {spec.name} dossier')
    dossier_sha = dossier.get('sha')
    if dossier_sha != sha:
        raise ValueError(f'pinned sha {sha} does not match dossier sha {dossier_sha}')
    pair_meta = {}
    for cand in dossier['candidates']:
        if not isinstance(cand, dict) or not isinstance(cand.get('pairIds'), list):
            raise TypeError(f'invalid dossier candidate: {cand!r}')
        meta = {'groupId': cand.get('id'), 'detectorKind': cand.get('kind'), 'key': cand.get('key'),
                'locations': list(_candidate_locations(cand)), 'evidenceFingerprint': cand.get('evidenceFingerprint')}
        if 'witness' in cand:
            meta['witness'] = cand['witness']
        if 'cwe' in cand:
            meta['cwe'] = cand['cwe']
        if 'measured' in cand:  # from perfprofile.measure(), never from the judge
            meta['measured'] = cand['measured']
        for pid in cand['pairIds']:
            if not isinstance(pid, str) or not spec.pair_id_re.fullmatch(pid):
                raise ValueError(f'invalid dossier pairId: {pid!r}')
            pair_meta.setdefault(pid, meta)
    return pair_meta


def _overlaps(a, b):
    return a['path'] == b['path'] and a['startLine'] <= b['endLine'] and b['startLine'] <= a['endLine']


def _gate_finding(f, pair_meta, dismissed, seen, entries, blobs, spec=SPEC, bind=None, check=None):
    pid = f['pairId']
    if pid not in pair_meta:
        return f'FINDING {pid} is not a candidate pairId of the dossier'
    if pid in dismissed:
        return f'FINDING {pid} was dismissed by the owner'
    if pid in seen:
        return f'a second FINDING for {pid}'
    if check:
        why = check(f)
        if why:
            return why
    cn, cp = f[spec.primary.lower()], f.get(spec.secondary.lower())
    if cp and _overlaps(cn, cp):
        return (f'FINDING {pid} has overlapping spans in {cn["path"]}: '
                f'{cn["startLine"]}-{cn["endLine"]} overlaps {cp["startLine"]}-{cp["endLine"]}')
    production = False
    for label in spec.labels:
        key = label.lower()
        if key in f:
            err, prod = _verify_quote(key, f[key], entries, blobs, spec.extra_exts, spec.extra_names)
            if err:
                return f'FINDING {pid}: {err}'
            production |= prod
    if not production:
        return f'FINDING {pid}: no production file in quoted spans'
    return (bind or _bind_ssot)(pid, cn, cp, pair_meta[pid]['locations'])


def bind_sides(pid, first, second, locations, *, spec):
    for label, span, targets in [(spec.primary, first, locations[:1]), (spec.secondary, second, locations[1:])]:
        if span and not any(span['symbol'] == loc['symbol'] and _overlaps(span, loc) for loc in targets):
            return f'FINDING {pid}: {label} does not match the candidate location and symbol'
    return None


def _bind_ssot(pid, cn, cp, locations):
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
            skipped.append({'line': ln, 'about': pid, 'why': f'CARD {c["n"]} is for {pid}, which has no verified FINDING'})
            continue
        if pid in cards_by_pair:
            skipped.append({'line': ln, 'about': pid, 'why': f'CARD {c["n"]}: a second CARD for {pid}'})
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
            skipped.append({'line': f['line'], 'about': f['pairId'], 'why': f'FINDING {f["pairId"]} has no valid CARD block'})
            continue
        final_findings.append(f)
    if len(final_findings) > sa.MAX_GROUPS:
        for extra in final_findings[sa.MAX_GROUPS:]:
            skipped.append({'line': extra['line'], 'about': extra['pairId'], 'why': f'FINDING {extra["pairId"]} is over the limit of {sa.MAX_GROUPS} findings'})
        final_findings = final_findings[:sa.MAX_GROUPS]
        keep_ids = {f['pairId'] for f in final_findings}
        kept_cards = [c for c in kept_cards if c['pairId'] in keep_ids]
    return final_findings, kept_cards


def check_judge_output(repo, sha_ref, dossier_path, text_path, dismissed_csv='', *, spec=SPEC, bind=None, check=None):
    """Parse judge text and enforce all hard proof gates against pinned-SHA Git blobs."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')
    pair_meta = _load_dossier_pairs(dossier_path, sha, spec)
    dismissed = {x.strip() for x in dismissed_csv.split(',') if x.strip()}
    with open(text_path, 'rb') as fh:
        raw_text = fh.read().decode('utf-8', 'replace')
    lines = raw_text[:-1].split('\n') if raw_text.endswith('\n') else (raw_text.split('\n') if raw_text else [])
    raw_declined = []
    raw_findings, raw_cards, skipped = auditcommon._parse_blocks(lines, spec, declined=raw_declined)
    seen = dismissed | {f['pairId'] for f in raw_findings}
    valid_skips = 0
    for item in skipped:
        if 'pairId' not in item:
            continue
        pid = item.pop('pairId')
        fp = pair_meta.get(pid, {}).get('evidenceFingerprint')
        if pid not in pair_meta:
            item.update(about=pid, why='SKIP is not a candidate pairId of the dossier')
        elif pid in seen:
            item.update(about=pid, why='SKIP duplicates a decision for this pairId')
        elif not isinstance(fp, str) or not sa.FINGERPRINT_RE.fullmatch(fp):
            item.update(about=pid, why='SKIP needs a valid dossier evidenceFingerprint')
        else:
            item.update(pairId=pid, fingerprint=fp)
            seen.add(pid)
            valid_skips += 1

    kept_declined = []
    for item in raw_declined:
        pid = item['about']
        if pid not in pair_meta:
            skipped.append({'line': item['line'], 'about': pid, 'why': 'DECLINED is not a candidate pairId of the dossier'})
        elif pid in seen:
            skipped.append({'line': item['line'], 'about': pid, 'why': 'DECLINED duplicates a decision for this pairId'})
        else:
            kept_declined.append(item)
            seen.add(pid)

    paths = {f[label.lower()]['path'] for f in raw_findings for label in spec.labels if label.lower() in f}
    entries, blobs = _load_pinned_blobs(root, sha, paths)
    kept_by_pair, kept_findings = {}, []
    for f in raw_findings:
        why = _gate_finding(f, pair_meta, dismissed, kept_by_pair, entries, blobs, spec, bind, check)
        if why:
            skipped.append({'line': f['line'], 'about': f['pairId'], 'why': why})
            continue
        enriched = {**f, **pair_meta[f['pairId']]}
        del enriched['locations']
        del enriched['evidenceFingerprint']
        kept_by_pair[f['pairId']] = enriched
        kept_findings.append(enriched)
    final_findings, kept_cards = _link_cards(kept_findings, kept_by_pair, raw_cards, skipped)
    skipped.sort(key=lambda x: x['line'])
    refusal_prose = (not final_findings and not valid_skips and not kept_declined
                     and auditcommon.is_refusal_prose(raw_text))
    text_keys = [key for _, key in spec.text_fields]
    return json.dumps({
        'findings': final_findings, 'cards': kept_cards, 'skipped': skipped,
        'declined': kept_declined, 'textKeys': text_keys, 'refusalProse': refusal_prose,
    }, separators=(',', ':')) + '\n'


def _contract_miss(paths, matches, candidates, groups):
    for (subtype, key), facts in groups.items():
        a, b = (next((f for f in facts if f.path == p), None) for p in paths)
        if a and b and matches(a.raw_name, b.raw_name, key):
            if any(c['key'] == key and c['subtype'] == subtype for c in candidates):
                return 'contract pair dropped by MAX_LOCS cutoff'
            return None
    return 'contract symbol missing, renamed or moved'


def _helper_miss(paths, matches, names, funcs, clusters, dropped):
    pair = next(((a, b) for a in names[0] for b in names[1] if matches(a, b)), None)
    if not pair:
        return 'helper symbol missing, renamed or moved'
    left, right = ([i for i, f in enumerate(funcs) if f.path == p and f.name == n]
                   for p, n in zip(paths, pair))
    if not left or not right:
        return 'helper dropped by function size or token cutoff'
    if len(left) != 1 or len(right) != 1:
        return 'helper symbols ambiguous'
    i, j = left[0], right[0]
    if funcs[i].family != funcs[j].family:
        return 'helpers in different language families'
    if clusters.find(i) == clusters.find(j):
        return 'helper pair dropped by MAX_LOCS cutoff'
    shared = funcs[i].shingles & funcs[j].shingles
    if shared & dropped:
        return 'shared shingles dropped by MAX_SHINGLE_DF cutoff'
    if shared:
        return 'helper overlap below SIMILARITY_MIN cutoff'
    return None


def _wrapper_miss(paths, matches, names, prepared, checked):
    families = {pf.sf.path: scan.FAMILY.get(pf.sf.lang, pf.sf.lang) for pf in prepared if pf.sf.production}
    for family, prim, wrappers, hits in checked:
        for path, name, _, _ in wrappers:
            if path not in paths:
                continue
            i = paths.index(path)
            other = paths[1 - i]
            if families.get(other) != family:
                continue
            for symbol in [*names[1 - i], '<module>']:
                pair = (name, symbol) if i == 0 else (symbol, name)
                if matches(*pair, prim):
                    if any(p == other and n == symbol for p, n, _, _ in hits):
                        return 'wrapper bypass dropped by detector cutoff'
                    return None
    return 'wrapper or bypass symbol moved or wrapper failed detector cutoffs'


def _check_pair(prepared, project, pid, paths, symbols):
    """Run only the requested detector and explain misses from its own inputs."""
    kind = pid.partition(':')[0]

    def matches(a, b, key=None):
        if any(s is not None and s != n for s, n in zip(symbols, (a, b))):
            return False
        left, right = scan.norm_key(a), scan.norm_key(b)
        return scan.pair_id(project, kind, key or min(left, right),
                            (paths[0], left), (paths[1], right)) == pid

    hit = 'Still present', f'pair {pid} is still detected'
    clean = 'Verified', f'pair {pid} is no longer detected'

    def present(candidates):
        return any(pid in c['pairIds'] for c in candidates)

    if kind == 'diverged-contract':
        candidates, groups = scan.detect_diverged_contracts(prepared, project)
        if present(candidates):
            return hit
        reason = _contract_miss(paths, matches, candidates, groups)
    else:
        funcs, spans = scan.extract_all_funcs(prepared)
        names = [[s.name for s in spans.get(p, ())] for p in paths]
        if kind == 'duplicate-helper':
            candidates, clusters, dropped = scan.detect_duplicate_helpers(funcs, project)
            if present(candidates):
                return hit
            reason = _helper_miss(paths, matches, names, funcs, clusters, dropped)
        else:
            candidates, checked = scan.detect_wrapper_bypasses(prepared, spans, project)
            if present(candidates):
                return hit
            reason = _wrapper_miss(paths, matches, names, prepared, checked)
    return ('Could not verify', reason) if reason else clean


def read_stored_finding(root, pair_id, pair_re, name):
    """Read the stored finding JSON on stdin; return (finding, scan commit) or raise ValueError with the reason."""
    if not pair_re.fullmatch(pair_id):
        raise ValueError(f'invalid pair ID {pair_id}')
    raw_in = sys.stdin.read()
    if not raw_in.strip():
        raise ValueError('missing stored finding JSON on stdin')
    try:
        finding = json.loads(raw_in)
    except json.JSONDecodeError as exc:
        raise ValueError(f'invalid finding JSON on stdin: {exc.msg}') from exc
    if not isinstance(finding, dict) or finding.get('pairId') != pair_id:
        raise ValueError(f'missing or mismatched stored {name} finding')
    scan_sha_ref = finding.get('scanSha')
    if not isinstance(scan_sha_ref, str) or not scan_sha_ref.strip():
        raise ValueError('missing scanSha on stored finding')
    try:
        return finding, ca.revision(root, scan_sha_ref, '--sha')
    except ValueError as exc:
        raise ValueError(f'invalid scanSha: {exc}') from exc


def verify_finding(repo, sha_ref, project, pair_id, canonical_path='', copy_path='', area=None,
                   canonical_symbol=None, copy_symbol=None):
    """Verify the original pair against the pinned tree, independent of dossier caps."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha,
                           'reason': f'{reason} at {sha[:12]}'}, separators=(',', ':')) + '\n'

    if not PAIR_ID_RE.fullmatch(pair_id):
        return result('Could not verify', f'invalid pair ID {pair_id}')
    files, skipped = sa.load_files(root, sha, area)
    if area and not files and not any(skipped.values()):
        return result('Could not verify', f'area {area} is absent')
    prepared, _ = scan.prepare_files(files)
    paths = (canonical_path, copy_path)
    status, reason = _check_pair(prepared, project or os.path.basename(root) or 'repo',
                                 pair_id, paths, (canonical_symbol, copy_symbol))
    if status == 'Still present':
        return result(status, reason)
    for path in paths:
        if not path or not _valid_repo_path(path):
            return result('Could not verify', 'missing or invalid target path')
        if not any(pf.sf.path == path for pf in prepared):
            if any(f.path == path for f in files):
                return result('Could not verify', f'{path} skipped due to a parse error or unsupported language')
            tracked, skipped = sa.load_files(root, sha, path)
            why = next((k for k, count in skipped.items() if count), 'outside area' if tracked else 'missing or moved')
            return result('Could not verify', f'{path} skipped ({why})')
    return result(status, reason)
