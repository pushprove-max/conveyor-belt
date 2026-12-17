# SPDX-License-Identifier: Apache-2.0
"""Allowlist judge-output parser, pinned-SHA proof gates, and post-landing verifier for ssot-audit.

Reuses conveyor/tools/ssotaudit.py (pinned-SHA Git blob reads, production-path filters, deterministic
pre-scanner) and conveyor/pylib/fences.py (Markdown code-fence reader) so no path filter, blob reader,
or fence parser is duplicated."""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import commitaudit as ca
import ssotaudit as sa
import ssotaudit_scan as scan
from pylib import fences

KINDS = frozenset({'Helper', 'Fact', 'State contract', 'Wrapper', 'UI primitive'})
CONDITIONS = frozenset({'Diverged', 'Bypass', 'Exact copy'})
FIX_RE = re.compile(r'^(CONSOLIDATE|EXTRACT)(?:\s*,\s*(LINT-GUARD))?$')
PAIR_ID_RE = re.compile(r'^(?:duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}$')
LOC_RE = re.compile(r'^([^|\r\n]+?):([1-9][0-9]{0,7})(?:-([1-9][0-9]{0,7}))?\s*\|\s*(\S.*)$')
LEAD_RE = re.compile(r'^[\s*`_>#-]+')
TRAIL_RE = re.compile(r'[\s*`_]+$')
STRAY_TAG_RE = re.compile(
    r'^(KIND|CONDITION|FIX|SUMMARY|CANONICAL|CANONICAL QUOTE|COPY|COPY QUOTE|FOR):'
    r'|^(END QUOTE|END FINDING|END CARD)$',
    re.IGNORECASE,
)


def _tag(raw):
    return TRAIL_RE.sub('', LEAD_RE.sub('', raw))


def _unquote_val(s):
    return s.strip().strip('`').strip()


def _valid_repo_path(path):
    if not path or path.startswith('/') or path.endswith('/') or '//' in path:
        return False
    if any(ch in path for ch in ('\n', '\r', '\t', '\0')):
        return False
    return all(part not in ('', '.', '..') for part in path.split('/'))


def _parse_loc(val):
    m = LOC_RE.match(val.replace('`', '').strip())
    if not m:
        return None
    path = m.group(1).strip()
    start = int(m.group(2))
    end = int(m.group(3)) if m.group(3) else start
    symbol = m.group(4).strip()
    if not _valid_repo_path(path) or start > end or not symbol:
        return None
    return {'path': path, 'startLine': start, 'endLine': end, 'symbol': symbol}


def _next_mask_state(state, raw, s):
    if state == 'quote':
        return ('finding', raw) if raw.strip() == 'END QUOTE' else ('quote', '')
    if state == 'finding':
        if s in ('CANONICAL QUOTE:', 'COPY QUOTE:'):
            return 'quote', raw
        if s == 'END FINDING':
            return None, raw
        if s.startswith(('FINDING:', 'CARD:')):
            return ('finding' if s.startswith('FINDING:') else 'card'), raw
        return 'finding', raw
    if state == 'card':
        return (None if s.upper() == 'END CARD' else 'card'), raw
    if s.startswith('FINDING:'):
        return 'finding', raw
    if s.startswith('CARD:'):
        return 'card', raw
    return None, raw


def _fence_map(lines):
    masked, state = [], None
    for raw in lines:
        state, out = _next_mask_state(state, raw, _tag(raw))
        masked.append(out)
    try:
        marked = fences.unfenced('\n'.join(masked), mark=True)
    except fences.Unparsed as e:
        return [False] * len(lines), str(e)
    mlines = marked.split('\n')
    if mlines and mlines[-1] == '' and len(mlines) == len(lines) + 1:
        mlines.pop()
    pad = [False] * max(0, len(lines) - len(mlines))
    return [ln.startswith(('\x01', '\x02')) for ln in mlines] + pad, None


def _trim_body(body_lines):
    lo, hi = 0, len(body_lines)
    while lo < hi and not body_lines[lo].strip():
        lo += 1
    while hi > lo and not body_lines[hi - 1].strip():
        hi -= 1
    return '\n'.join(body_lines[lo:hi])


def _finalize_finding(cur, findings, skipped):
    ln = cur['line']
    if cur['bad'] is not None:
        skipped.append({'line': cur['bad'][0], 'why': f'FINDING: {cur["bad"][1]}'})
        return
    if not PAIR_ID_RE.match(cur['pairId']):
        skipped.append({'line': ln, 'why': f'FINDING id "{cur["pairId"]}" is not a valid SSOT pairId'})
        return
    req = ('kind', 'condition', 'fix', 'summary', 'canonical', 'canonicalQuote', 'copy', 'copyQuote')
    missing = [k for k in req if cur[k] is None]
    if missing:
        skipped.append({'line': ln, 'why': f'FINDING {cur["pairId"]} is missing required field(s): {", ".join(missing)}'})
        return
    findings.append({
        'line': ln, 'pairId': cur['pairId'], 'kind': cur['kind'], 'condition': cur['condition'],
        'fix': cur['fix'], 'lintGuard': cur['lintGuard'], 'summary': cur['summary'],
        'canonical': {**cur['canonical'], 'quote': '\n'.join(cur['canonicalQuote'])},
        'copy': {**cur['copy'], 'quote': '\n'.join(cur['copyQuote'])},
    })


def _finalize_card(cur, cards, skipped, fence_err):
    ln, n = cur['line'], cur['n']
    if fence_err:
        skipped.append({'line': ln, 'why': f'CARD {n}: the fence reader cannot read the text of the scan ({fence_err})'})
        return
    if cur['bad'] is not None:
        skipped.append({'line': cur['bad'][0], 'why': f'CARD {n}: {cur["bad"][1]}'})
        return
    if not cur['title']:
        skipped.append({'line': ln, 'why': f'CARD {n} has no title'})
        return
    if cur['for'] is None:
        skipped.append({'line': ln, 'why': f'CARD {n} has no FOR line'})
        return
    body = _trim_body(cur['body'])
    if not body:
        skipped.append({'line': ln, 'why': f'CARD {n} has no text'})
        return
    cards.append({'n': n, 'line': ln, 'title': cur['title'], 'pairId': cur['for'], 'body': body})


def _set_bad(cur, ln, why):
    if cur['bad'] is None:
        cur['bad'] = (ln, why)


def _set_once(cur, key, val, ln, label):
    if cur[key] is not None:
        _set_bad(cur, ln, f'a second {label} line')
        return False
    cur[key] = val
    return True


def _parse_finding_field(cur, ln, s):
    if s.startswith('KIND:'):
        val = _unquote_val(s[5:])
        if val not in KINDS:
            _set_bad(cur, ln, f'KIND "{val}" is not one of {", ".join(sorted(KINDS))}')
        else:
            _set_once(cur, 'kind', val, ln, 'KIND')
        return True
    if s.startswith('CONDITION:'):
        val = _unquote_val(s[10:])
        if val not in CONDITIONS:
            _set_bad(cur, ln, f'CONDITION "{val}" is not one of {", ".join(sorted(CONDITIONS))}')
        else:
            _set_once(cur, 'condition', val, ln, 'CONDITION')
        return True
    if s.startswith('FIX:'):
        val = _unquote_val(s[4:])
        m = FIX_RE.match(val)
        if not m:
            _set_bad(cur, ln, f'FIX "{val}" is not CONSOLIDATE or EXTRACT (with optional ", LINT-GUARD")')
        elif _set_once(cur, 'fix', m.group(1), ln, 'FIX'):
            cur['lintGuard'] = bool(m.group(2))
        return True
    if s.startswith('SUMMARY:'):
        val = s[8:].strip()
        if not val or len(val) > 300:
            _set_bad(cur, ln, 'SUMMARY must be 1 to 300 characters')
        else:
            _set_once(cur, 'summary', val, ln, 'SUMMARY')
        return True
    return False


def _handle_finding_line(cur, ln, raw, s):
    if not raw.strip():
        return None
    if _parse_finding_field(cur, ln, s):
        return None
    for prefix, key, label in (('CANONICAL:', 'canonical', 'CANONICAL'), ('COPY:', 'copy', 'COPY')):
        if s.startswith(prefix):
            loc = _parse_loc(s[len(prefix):])
            if loc is None:
                _set_bad(cur, ln, f'{label} does not read as <path>:<start>[-<end>] | <symbol>')
            else:
                _set_once(cur, key, loc, ln, label)
            return None
    for tag, key in (('CANONICAL QUOTE:', 'canonicalQuote'), ('COPY QUOTE:', 'copyQuote')):
        if s == tag:
            if cur[key] is not None:
                _set_bad(cur, ln, f'a second {tag[:-1]} block')
                return 'discard_quote'
            cur[key] = []
            return key
    _set_bad(cur, ln, f'unrecognized line in FINDING block: {s[:120]}')
    return None


def _new_finding(ln, pair_id):
    return {
        'line': ln, 'pairId': _unquote_val(pair_id), 'kind': None, 'condition': None,
        'fix': None, 'lintGuard': False, 'summary': None, 'canonical': None,
        'canonicalQuote': None, 'copy': None, 'copyQuote': None, 'bad': None,
    }


def _handle_card_line(cur, ln, raw, s):
    if s.startswith('FOR:'):
        pid = _unquote_val(s[4:])
        if not PAIR_ID_RE.match(pid):
            _set_bad(cur, ln, f'FOR "{pid}" is not a valid SSOT pairId')
        else:
            _set_once(cur, 'for', pid, ln, 'FOR')
    else:
        cur['body'].append(raw)


def _step_finding(ctx, ln, raw, s):
    if s == 'END FINDING':
        _finalize_finding(ctx['cur'], ctx['findings'], ctx['skipped'])
        ctx['state'], ctx['cur'] = None, None
        return True
    if s.startswith(('FINDING:', 'CARD:')):
        ctx['skipped'].append({'line': ctx['cur']['line'], 'why': 'FINDING has no END FINDING line'})
        ctx['state'], ctx['cur'] = None, None
        return False
    qt = _handle_finding_line(ctx['cur'], ln, raw, s)
    if qt:
        ctx['state'], ctx['qtarget'] = 'quote', qt
    return True


def _step_card(ctx, ln, raw, s, fenced):
    if fenced:
        ctx['cur']['body'].append(raw)
        return True
    if s.upper() == 'END CARD':
        _finalize_card(ctx['cur'], ctx['cards'], ctx['skipped'], ctx['fence_err'])
        ctx['state'], ctx['cur'] = None, None
        return True
    if s.startswith(('FINDING:', 'CARD:')):
        ctx['skipped'].append({'line': ctx['cur']['line'], 'why': f'CARD {ctx["cur"]["n"]} has no END CARD line'})
        ctx['state'], ctx['cur'] = None, None
        return False
    _handle_card_line(ctx['cur'], ln, raw, s)
    return True


def _step_open_block(ctx, ln, raw, s, fenced):
    """Process a line while inside quote, finding, or card; return True if consumed."""
    st = ctx['state']
    if st == 'quote':
        if raw.strip() == 'END QUOTE':
            ctx['state'], ctx['qtarget'] = 'finding', None
        elif ctx['qtarget'] != 'discard_quote':
            ctx['cur'][ctx['qtarget']].append(raw)
        return True
    if st == 'finding':
        return _step_finding(ctx, ln, raw, s)
    if st == 'card':
        return _step_card(ctx, ln, raw, s, fenced)
    return False


def _parse_blocks(lines):
    in_fence, fence_err = _fence_map(lines)
    ctx = {'state': None, 'cur': None, 'qtarget': None, 'card_n': 0,
           'findings': [], 'cards': [], 'skipped': [], 'fence_err': fence_err}
    for idx, raw in enumerate(lines):
        ln, fenced, s = idx + 1, in_fence[idx], _tag(raw)
        if ctx['state'] and _step_open_block(ctx, ln, raw, s, fenced):
            continue
        if fenced:
            continue
        if s.startswith('FINDING:'):
            ctx['cur'], ctx['state'] = _new_finding(ln, s[8:]), 'finding'
        elif s.startswith('CARD:'):
            ctx['card_n'] += 1
            ctx['cur'] = {'n': ctx['card_n'], 'line': ln, 'title': s[5:].strip(), 'for': None, 'body': [], 'bad': None}
            ctx['state'] = 'card'
        elif STRAY_TAG_RE.match(s):
            ctx['skipped'].append({'line': ln, 'why': f'{s.split(":", 1)[0]} is outside a FINDING or CARD block'})
    if ctx['state'] == 'quote':
        ctx['skipped'].append({'line': ctx['cur']['line'], 'why': 'FINDING has an unclosed QUOTE block'})
    elif ctx['state'] == 'finding':
        ctx['skipped'].append({'line': ctx['cur']['line'], 'why': 'FINDING has no END FINDING line'})
    elif ctx['state'] == 'card':
        ctx['skipped'].append({'line': ctx['cur']['line'], 'why': f'CARD {ctx["cur"]["n"]} has no END CARD line'})
    return ctx['findings'], ctx['cards'], ctx['skipped']


def _load_pinned_blobs(root, sha, paths):
    """Read tree entries and blob bytes for specific paths at pinned SHA (never working tree)."""
    if not paths:
        return {}, {}
    cmd = ['git', '-C', root, '-c', 'core.quotePath=false', 'ls-tree', '-l', '-z', sha, '--', *sorted(paths)]
    r = subprocess.run(cmd, capture_output=True, env=ca.ENV, check=False)
    if r.returncode:
        raise ValueError(f'git ls-tree failed: {r.stderr.decode("utf-8", "replace").strip()}')
    entries, oids = {}, []
    for rec in r.stdout.decode('utf-8', 'surrogateescape').split('\0'):
        if not rec or '\t' not in rec:
            continue
        meta, path = rec.split('\t', 1)
        fields = meta.split()
        if len(fields) >= 4:
            mode, typ, oid = fields[0], fields[1], fields[2]
            entries[path] = (mode, typ, oid)
            if mode in ('100644', '100755') and typ == 'blob':
                oids.append(oid)
    return entries, sa.batch_read_blobs(root, list(dict.fromkeys(oids)))


def _verify_quote(side_name, loc, entries, blobs):
    path, start, end, quote = loc['path'], loc['startLine'], loc['endLine'], loc['quote']
    entry = entries.get(path)
    if entry is None:
        return f'{side_name} path "{path}" does not exist at pinned commit', False
    mode, typ, oid = entry
    if mode not in ('100644', '100755') or typ != 'blob':
        return f'{side_name} path "{path}" is not a regular blob at pinned commit (mode {mode})', False
    raw = blobs.get(oid)
    if raw is None:
        return f'{side_name} blob "{path}" exceeds max blob size', False
    if sa.is_binary_bytes(raw):
        return f'{side_name} blob "{path}" is binary', False
    raw_lines = raw[:-1].split(b'\n') if raw.endswith(b'\n') else (raw.split(b'\n') if raw else [])
    if end > len(raw_lines):
        return f'{side_name} span {path}:{start}-{end} exceeds file length ({len(raw_lines)} lines)', False
    expected = b'\n'.join(raw_lines[start - 1:end])
    if not expected.strip():
        return f'{side_name} quote at {path}:{start}-{end} is blank', False
    if quote.encode('utf-8') != expected:
        return f'{side_name} quote does not match pinned-SHA blob {path}:{start}-{end} byte-for-byte', False
    is_prod = (not sa.is_non_prod_path(path)) and (sa.skip_reason_path(path, mode) is None)
    return None, is_prod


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
        if not isinstance(cand, dict):
            continue
        for pid in cand.get('pairIds') or []:
            if isinstance(pid, str) and pid not in pair_meta:
                pair_meta[pid] = {'groupId': cand.get('id'), 'detectorKind': cand.get('kind'), 'key': cand.get('key')}
    return pair_meta


def _gate_finding(f, pair_meta, dismissed, seen, entries, blobs):
    pid = f['pairId']
    if pid not in pair_meta:
        return f'FINDING {pid} is not a candidate pairId of the dossier'
    if pid in dismissed:
        return f'FINDING {pid} was dismissed by the owner'
    if pid in seen:
        return f'a second FINDING for {pid}'
    cn, cp = f['canonical'], f['copy']
    if cn['path'] == cp['path'] and cn['startLine'] <= cp['endLine'] and cp['startLine'] <= cn['endLine']:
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


def verify_finding(repo, sha_ref, project, pair_id, canonical_path='', copy_path='',
                   area=None, max_groups=sa.MAX_GROUPS, max_bytes=sa.MAX_BYTES):
    """Verify whether a landed SSOT finding is Verified, Still present, or Could not verify."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')
    short = sha[:12]
    doc = json.loads(sa.scan_repo(root, sha, project, area, max_groups, max_bytes))
    for cand in doc.get('candidates') or []:
        if pair_id in (cand.get('pairIds') or ()):
            return json.dumps({'status': 'Still present', 'sha': sha,
                               'reason': f'pair {pair_id} is still detected at {short}'}, separators=(',', ':')) + '\n'
    if doc.get('truncated'):
        tr = doc.get('truncationReason') or 'truncated'
        return json.dumps({'status': 'Could not verify', 'sha': sha,
                           'reason': f'scan at {short} was truncated ({tr})'}, separators=(',', ':')) + '\n'
    if (doc.get('skipped') or {}).get('parseErrors', 0) > 0 and _paths_have_parse_error(root, sha, [canonical_path, copy_path]):
        return json.dumps({'status': 'Could not verify', 'sha': sha,
                           'reason': f'a finding file had a parse error at {short}'}, separators=(',', ':')) + '\n'
    return json.dumps({'status': 'Verified', 'sha': sha,
                       'reason': f'pair {pair_id} is no longer detected at {short}'}, separators=(',', ':')) + '\n'
