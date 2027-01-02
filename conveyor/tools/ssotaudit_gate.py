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


def _parse_location(cand_id, label, loc):
    if isinstance(loc, dict):
        path, symbol = loc.get('path'), loc.get('symbol')
        start = loc.get('line')
        # Facts and wrapper calls occupy a single line.
        end = loc.get('endLine', start)
        if (isinstance(path, str) and _valid_repo_path(path)
                and isinstance(symbol, str) and symbol.strip()
                and type(start) is int and type(end) is int and 1 <= start <= end):
            return {'path': path, 'startLine': start, 'endLine': end, 'symbol': symbol}
    raise ValueError(f'dossier candidate {cand_id} has invalid {label}: {loc!r}')


def _candidate_locations(cand):
    locations = cand.get('locations')
    if not isinstance(locations, list) or not locations:
        raise ValueError(f'dossier candidate {cand.get("id")} needs locations')
    for i, loc in enumerate(locations, 1):
        yield _parse_location(cand.get('id'), f'location {i}', loc)


def _candidate_pairs(cand, require_pairs):
    raw = cand.get('pairs')
    if raw is None:
        if require_pairs:
            raise ValueError(f'dossier candidate {cand.get("id")} needs pairs map')
        return None
    if not isinstance(raw, dict):
        raise TypeError(f'dossier candidate {cand.get("id")} pairs must be an object')
    out = {}
    for pid, eps in raw.items():
        if not isinstance(eps, list) or len(eps) != 2:
            raise ValueError(f'dossier candidate {cand.get("id")} pair {pid!r} needs exactly 2 endpoints')
        out[pid] = [_parse_location(cand.get('id'), f'pair {pid} endpoint {i}', ep) for i, ep in enumerate(eps, 1)]
    return out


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
        locations = list(_candidate_locations(cand))
        pair_eps = _candidate_pairs(cand, spec is SPEC)
        base_meta = {'groupId': cand.get('id'), 'detectorKind': cand.get('kind'), 'key': cand.get('key'),
                     'locations': locations, 'evidenceFingerprint': cand.get('evidenceFingerprint')}
        if 'witness' in cand:
            base_meta['witness'] = cand['witness']
        if 'cwe' in cand:
            base_meta['cwe'] = cand['cwe']
        if 'measured' in cand:  # from perfprofile.measure(), never from the judge
            base_meta['measured'] = cand['measured']
        for pid in cand['pairIds']:
            if not isinstance(pid, str) or not spec.pair_id_re.fullmatch(pid):
                raise ValueError(f'invalid dossier pairId: {pid!r}')
            if pair_eps is not None:
                if pid not in pair_eps:
                    raise ValueError(f'dossier candidate {cand.get("id")} is missing pair mapping for {pid}')
                meta = {**base_meta, 'pairLocations': pair_eps[pid]}
            else:
                meta = base_meta
            pair_meta.setdefault(pid, meta)
    return pair_meta


def _overlaps(a, b):
    return a['path'] == b['path'] and a['startLine'] <= b['endLine'] and b['startLine'] <= a['endLine']


def _fmt_ep(loc):
    rng = f'{loc["startLine"]}-{loc["endLine"]}' if loc['endLine'] != loc['startLine'] else str(loc['startLine'])
    return f'{loc["path"]}:{rng} | {loc["symbol"]}'


def pair_id_for_finding(project, finding):
    """Recompute the expected SSOT pairId from a stored finding's canonical and copy endpoints."""
    if not isinstance(finding, dict) or not isinstance(project, str) or not project:
        return None
    pid, key = finding.get('pairId'), finding.get('key')
    cn, cp = finding.get('canonical'), finding.get('copy')
    if not (isinstance(pid, str) and ':' in pid and isinstance(key, str) and key
            and isinstance(cn, dict) and isinstance(cp, dict)):
        return None
    kind = pid.partition(':')[0]
    vals = (cn.get('path'), cn.get('symbol'), cp.get('path'), cp.get('symbol'))
    if not all(isinstance(v, str) and v for v in vals):
        return None
    cn_path, cn_sym, cp_path, cp_sym = vals
    if kind == 'diverged-contract':
        return scan.pair_id(project, kind, key, (cn_path, key), (cp_path, key))
    if kind == 'duplicate-helper':
        na, nb = scan.norm_key(cn_sym), scan.norm_key(cp_sym)
        return scan.pair_id(project, kind, min(na, nb), (cn_path, na), (cp_path, nb))
    if kind == 'wrapper-bypass':
        return scan.pair_id(project, kind, key, (cn_path, scan.norm_key(cn_sym)), (cp_path, scan.norm_key(cp_sym)))
    return None


def held_pair_map(store, project, statuses, want=None):
    """Return {pairId: status} for held findings, skipping miscredited SSOT findings that need re-review."""
    findings = store.get('findings') if isinstance(store, dict) and isinstance(store.get('findings'), list) else None
    if findings is None or not all(isinstance(f, dict) and isinstance(f.get('pairId'), str) for f in findings):
        raise ValueError('store has invalid findings array')
    wanted = set(want) if want is not None else None
    status_set = set(statuses)
    out = {}
    for f in findings:
        st = f.get('status')
        if st not in status_set:
            continue
        pid = f['pairId']
        exp = pair_id_for_finding(project, f)
        if exp is not None and exp != pid:
            continue
        if wanted is None or pid in wanted:
            out.setdefault(pid, st)
    return out


def miscredited_match_keys(store, project, incoming):
    """Return value keys for store.findings rows citing another pair when incoming has a corrected finding."""
    if isinstance(store, str):
        with open(store, encoding='utf-8') as fh:
            store = json.load(fh)
    findings = store.get('findings') if isinstance(store, dict) and isinstance(store.get('findings'), list) else None
    if findings is None:
        raise ValueError('store has no findings array')
    corrected = {
        rec['pairId'] for rec in (incoming or ())
        if isinstance(rec, dict) and isinstance(rec.get('pairId'), str)
        and pair_id_for_finding(project, rec) == rec['pairId']
    }
    if not corrected:
        return []
    out, seen = [], set()
    for f in findings:
        if not isinstance(f, dict):
            continue
        pid = f.get('pairId')
        if pid not in corrected:
            continue
        exp = pair_id_for_finding(project, f)
        if exp is not None and exp != pid:
            cn, cp = f['canonical'], f['copy']
            sig = (pid, f.get('key'), cn['path'], cn['symbol'], cp['path'], cp['symbol'])
            if sig not in seen:
                seen.add(sig)
                out.append({
                    'pairId': pid, 'key': f.get('key'),
                    'cnPath': cn['path'], 'cnSym': cn['symbol'],
                    'cpPath': cp['path'], 'cpSym': cp['symbol'],
                })
    return out


def ssot_held_map(entries, project_for):
    """Return (expected_by_index, held_by_owner) for SSOT rows under the shared filing rule."""
    from pylib.snapshot.heals import AUDIT_HELD_STATES
    held_states = frozenset(AUDIT_HELD_STATES)
    expected, held = {}, {}
    for idx, row in enumerate(entries):
        if not isinstance(row, dict) or not isinstance(row.get('pairId'), str):
            continue
        pid = row['pairId']
        exp = pair_id_for_finding(project_for(row), row)
        expected[idx] = exp
        status = row.get('status')
        if status in held_states:
            owner_key = exp if (exp is not None and exp != pid) else pid
            held.setdefault(owner_key, (status, pid))
    return expected, held


def check_card_holds(store_path, project, cards, gone, scan_path=None):
    """Return refusal reasons for SSOT cards whose finding is miscredited or duplicates a held cited pair."""
    if store_path:
        with open(store_path, encoding='utf-8') as fh:
            store = json.load(fh)
        findings = store.get('findings') if isinstance(store, dict) and isinstance(store.get('findings'), list) else None
        if findings is None:
            raise ValueError(f'{store_path} has no findings array')
        legacy = store.get('legacyFindings') if 'legacyFindings' in store else []
        if not isinstance(legacy, list):
            raise ValueError(f'{store_path} has invalid legacyFindings array')
    else:
        findings, legacy = [], []
    scan_by_pid = {}
    if scan_path:
        with open(scan_path, encoding='utf-8') as fh:
            scan_doc = json.load(fh)
        scan_fs = scan_doc.get('findings') if isinstance(scan_doc, dict) and isinstance(scan_doc.get('findings'), list) else None
        if scan_fs is None:
            raise ValueError(f'{scan_path} has no findings array')
        for f in scan_fs:
            if isinstance(f, dict) and isinstance(f.get('pairId'), str):
                scan_by_pid.setdefault(f['pairId'], pair_id_for_finding(project, f))
    rows = [(is_legacy, f) for is_legacy, grp in ((False, findings), (True, legacy))
            for f in grp if isinstance(f, dict) and isinstance(f.get('pairId'), str)]
    exp_map, held_by_exp = ssot_held_map([f for _, f in rows], lambda _: project)
    by_pid = {f['pairId']: exp_map[idx] for idx, (is_legacy, f) in enumerate(rows) if not is_legacy}
    msgs = []
    for c in cards:
        pid = str(c.get('pairId', ''))
        if pid in gone:
            continue
        exp = scan_by_pid[pid] if pid in scan_by_pid else by_pid.get(pid)
        if exp is not None and exp != pid:
            msgs.append(f'card {c.get("n")} is for finding {pid}, whose cited pair matches {exp}; re-review required')
            continue
        key = exp if exp is not None else pid
        if key in held_by_exp:
            st, other = held_by_exp[key]
            if other != pid:
                msgs.append(f'card {c.get("n")} is for finding {pid}, whose cited pair is already {st} under {other}')
            elif st == 'Dismissed':
                msgs.append(f'card {c.get("n")} is for finding {pid}, which the owner dismissed')
            else:
                msgs.append(f'card {c.get("n")} is for finding {pid}, which is already {st}')
    return '; '.join(msgs)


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
    targets = pair_meta[pid]['locations'] if bind else pair_meta[pid].get('pairLocations', pair_meta[pid]['locations'])
    return (bind or _bind_ssot)(pid, cn, cp, targets)


def bind_sides(pid, first, second, locations, *, spec):
    for label, span, targets in [(spec.primary, first, locations[:1]), (spec.secondary, second, locations[1:])]:
        if span and not any(span['symbol'] == loc['symbol'] and _overlaps(span, loc) for loc in targets):
            return f'FINDING {pid}: {label} does not match the candidate location and symbol'
    return None


def _bind_ssot(pid, cn, cp, locations):
    if len(locations) != 2:
        return f'FINDING {pid}: candidate pair needs exactly 2 mapped endpoints'
    a, b = locations
    if not cp:
        return f'FINDING {pid}: COPY quote is required for {_fmt_ep(a)} and {_fmt_ep(b)}'
    if (bind_sides(pid, cn, cp, [a, b], spec=SPEC) is None
            or bind_sides(pid, cn, cp, [b, a], spec=SPEC) is None):
        return None
    return (f'FINDING {pid}: CANONICAL and COPY must match both mapped endpoints '
            f'({_fmt_ep(a)} and {_fmt_ep(b)})')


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
            pair_sk = [s for s in skipped if s.get('about') == f['pairId']]
            eof = bool(pair_sk) and all(s.get('eofOpen') is True for s in pair_sk)
            entry = {'line': f['line'], 'about': f['pairId'], 'why': f'FINDING {f["pairId"]} has no valid CARD block'}
            if eof:
                entry['eofOpen'] = True
            skipped.append(entry)
            continue
        final_findings.append(f)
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
    decision_counts = {}
    for f in raw_findings:
        decision_counts.setdefault(f['pairId'], []).append('FINDING')
    for item in skipped:
        if 'pairId' in item:
            decision_counts.setdefault(item['pairId'], []).append('SKIP')
        elif item.get('about') in pair_meta:
            why_s = str(item.get('why', ''))
            if why_s.startswith('FINDING'):
                decision_counts.setdefault(item['about'], []).append('FINDING')
            elif why_s.startswith('SKIP'):
                decision_counts.setdefault(item['about'], []).append('SKIP')
    for item in raw_declined:
        decision_counts.setdefault(item['about'], []).append('DECLINED')

    def conflict_why(pid):
        kinds = decision_counts.get(pid, ())
        if len(kinds) <= 1:
            return None
        uniq = sorted(set(kinds))
        desc = ', '.join(uniq) if len(uniq) > 1 else f'{len(kinds)} {uniq[0]} blocks'
        return f'conflicting decisions for {pid} ({desc})'

    valid_skips = 0
    for item in skipped:
        if 'pairId' not in item:
            continue
        pid = item.pop('pairId')
        fp = pair_meta.get(pid, {}).get('evidenceFingerprint')
        cwhy = conflict_why(pid)
        if pid not in pair_meta:
            item.update(about=pid, why='SKIP is not a candidate pairId of the dossier')
        elif pid in dismissed:
            item.update(about=pid, why=f'SKIP {pid} was dismissed by the owner')
        elif cwhy:
            item.update(about=pid, why=cwhy)
        elif not isinstance(fp, str) or not sa.FINGERPRINT_RE.fullmatch(fp):
            item.update(about=pid, why='SKIP needs a valid dossier evidenceFingerprint')
        else:
            item.update(pairId=pid, fingerprint=fp)
            valid_skips += 1

    kept_declined = []
    for item in raw_declined:
        pid = item['about']
        cwhy = conflict_why(pid)
        if pid not in pair_meta:
            skipped.append({'line': item['line'], 'about': pid, 'why': 'DECLINED is not a candidate pairId of the dossier'})
        elif pid in dismissed:
            skipped.append({'line': item['line'], 'about': pid, 'why': f'DECLINED {pid} was dismissed by the owner'})
        elif cwhy:
            skipped.append({'line': item['line'], 'about': pid, 'why': cwhy})
        else:
            kept_declined.append(item)

    paths = {f[label.lower()]['path'] for f in raw_findings for label in spec.labels if label.lower() in f}
    entries, blobs = _load_pinned_blobs(root, sha, paths)
    kept_by_pair, kept_findings = {}, []
    for f in raw_findings:
        why = _gate_finding(f, pair_meta, dismissed, kept_by_pair, entries, blobs, spec, bind, check)
        if why:
            skipped.append({'line': f['line'], 'about': f['pairId'], 'why': why})
            continue
        cwhy = conflict_why(f['pairId'])
        if cwhy:
            skipped.append({'line': f['line'], 'about': f['pairId'], 'why': cwhy})
            continue
        enriched = {**f, **pair_meta[f['pairId']]}
        enriched.pop('locations', None)
        enriched.pop('pairLocations', None)
        enriched.pop('evidenceFingerprint', None)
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
