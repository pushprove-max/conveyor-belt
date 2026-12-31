# SPDX-License-Identifier: Apache-2.0
"""Audit code performance at a pinned commit, check judge evidence, or verify fixes with static rescans."""
import json
import os
import re
import sys
from collections import Counter
from functools import partial

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.dirname(HERE)
if HERE not in sys.path:
    sys.path.insert(0, HERE)
if ENGINE not in sys.path:
    sys.path.insert(0, ENGINE)
import auditcommon
import commitaudit as ca
import perfaudit_scan as scan
import perfprofile
import ssotaudit
import ssotaudit_gate as gate
from concurrencyaudit_scan import _nonpy_scopes, _py_scopes
from perfaudit_proof import syntax_miss, unproven
from pylib.foreman.filing_donewhen import _dwbullets
from securityaudit import _check_path_state
from ssotaudit_scan import prepare_files

PAIR_ID_RE = re.compile(rf'^({"|".join(scan.DET_META)}):[0-9a-f]{{16}}$')
SKIP_CODES = frozenset({
    'BOUNDED', 'BATCHED', 'INDEXED', 'PREFILTERED', 'INCREMENTAL', 'REQUIRED_ORDER', 'REQUIRED_FRESHNESS',
    'REQUIRED_ISOLATION', 'COLD_PATH', 'SMALL_INPUT', 'NO_SAFE_FIX', 'WRONG_OWNER', 'INSUFFICIENT_PROOF', 'DUPLICATE',
})
SPEC = auditcommon.AuditSpec(
    name='performance',
    pair_id_re=PAIR_ID_RE,
    kinds=frozenset(meta[1] for meta in scan.DET_META.values()),
    conditions=frozenset(meta[2] for meta in scan.DET_META.values()),
    fix_re=re.compile(r'^(INDEX|BATCH|STREAM|LIMIT-EARLY|REUSE|DEFER|ACCUMULATE)$'),
    fix_description='INDEX, BATCH, STREAM, LIMIT-EARLY, REUSE, DEFER or ACCUMULATE',
    primary='SITE',
    secondary='CONTEXT',
    secondary_optional=True,
    text_fields=(
        ('RESOURCE', 'resource'),
        ('AMPLIFIER', 'amplifier'),
        ('COMPLEXITY', 'complexity'),
        ('INVARIANT', 'invariant'),
    ),
    extra_exts=scan.EXTRA_EXTS,
    parse_skip=partial(gate.parse_coded_skip, name='performance', pair_re=PAIR_ID_RE, codes=SKIP_CODES),
)

# The two Done-when bullets of a proposed card are fixed sentences. The judge fills in only a limit and an input size.
# A card that chooses what to count can name work that the code without the fix never does, such as writes in a loop of reads.
# So the detector sets the operation: work that its site does at least once for each unit of the input.
OPERATIONS = {
    'quadratic-lookup': ('linear lookup steps', 'items'),
    'growing-copy': ('full copies', 'items'),
    'db-n-plus-one': ('database calls', 'items'),
    'repeated-full-read': ('full reads', 'passes'),
    'late-limit': ('items loaded', 'items'),
    'process-fanout': ('process starts', 'items'),
    'eager-startup': ('scans, loads or process starts for an unused option', 'items'),
}
COUNT_TEXT = ('a test counts the {} by the code that does the work of `{}:{}`: at most {} for {} {} with the fix, '
              'and more than {} without the fix')
# A small input can have no repeated work: the first of two items has no earlier item to compare with.
MIN_SIZE = 10
# A card that chooses which results to compare can leave out the one that the fix changes. The types are in the sentence
# because a set in place of a list can hold the same items.
SAME_TEXT = 'a test compares all results and side effects of `{}`, with their types, order and errors, before and after the fix'
LABEL_RE = re.compile(r'[*_`]*(Operation count|Same result)[*_`]*:[*_`]*\s*', re.IGNORECASE)


def scan_candidates(root, sha, project, area, exclude_ids, fingerprints, scanned=None, profile=None, now=None):
    """The candidates to judge: those of the pinned code (`scanned`, or a scan made here), without the handled ones.

    A profile that perfprofile.prepare() made changes only their order and `measured`, by its age at the time `now`."""
    doc = scanned or scan.scan_repo(root, sha, project, area=area, unbounded=True)
    candidates = doc.pop('candidates')
    if profile:
        perfprofile.measure(candidates, profile, root, sha, now)
    candidates, doc['handledGroups'], doc['quotaDropped'] = scan.select(candidates, exclude_ids, fingerprints)
    for c in candidates:
        c['doneWhen'] = [f'- Operation count: {_count_text(c["detector"], c["path"], c["line"], "<limit>", "<size>")}',
                         f'- Same result: {SAME_TEXT.format(c["symbol"])}']
    return doc, candidates


def _count_text(detector, path, line, limit, size):
    operation, unit = OPERATIONS[detector]
    return COUNT_TEXT.format(operation, path, line, limit, size, unit, limit)


def _check_fields(f):
    """The scanner sets the resource, kind and condition of a detector. COMPLEXITY must name two different costs."""
    pid = f['pairId']
    resource, kind, condition = scan.DET_META[pid.partition(':')[0]][:3]
    for label, got, want in (('RESOURCE', f['resource'], resource), ('KIND', f['kind'], kind),
                             ('CONDITION', f['condition'], condition)):
        if got != want:
            return f'FINDING {pid}: {label} "{got}" is not "{want}", which the dossier gives'
    costs = [part.strip() for part in f['complexity'].split('->')]
    if len(costs) != 2 or not all(costs) or costs[0] == costs[1]:
        return f'FINDING {pid}: COMPLEXITY must read <before> -> <after> with two different costs'
    return None


def _bind_perf(pid, site, context, locations):
    # A one-line loop has its context on the site's own line, where a second quote would overlap the first.
    if context is None and any(not gate._overlaps(loc, locations[0]) for loc in locations[1:]):
        return f'FINDING {pid}: CONTEXT is required when the dossier lists a context location'
    why = gate.bind_sides(pid, site, context, locations, spec=SPEC)
    if why:
        return why
    for label, span, targets in ((SPEC.primary, site, locations[:1]), (SPEC.secondary, context, locations[1:])):
        if span and not any(_covers(span, loc) for loc in targets):
            loc = targets[0]
            return f'FINDING {pid}: {label} must quote all of {loc["path"]}:{loc["startLine"]}-{loc["endLine"]}'
    # The Operation count bullet names the first line of the stored site, so no other code can come before it.
    if site['startLine'] != locations[0]['startLine']:
        return f'FINDING {pid}: SITE must start at {locations[0]["path"]}:{locations[0]["startLine"]}'
    return None


def _covers(span, loc):
    return (span['path'] == loc['path'] and span['symbol'] == loc['symbol']
            and span['startLine'] <= loc['startLine'] and loc['endLine'] <= span['endLine'])


def _count_miss(text, detector, site):
    """Why the code without the fix can meet an Operation count bullet, or None."""
    numbers = re.search(r'at most (\d{1,9}) for (\d{1,9}) ', text)
    limit, size = map(int, numbers.groups()) if numbers else (None, None)
    if not numbers or text != _count_text(detector, site['path'], site['startLine'], limit, size):
        want = _count_text(detector, site['path'], site['startLine'], '<limit>', '<size>')
        return f'Done when needs the bullet "Operation count: {want}"'
    if detector == 'eager-startup' and limit > 0:
        return 'the Operation count bullet needs a limit of 0, because the fix takes the work out of the startup'
    if size < MIN_SIZE or limit * 2 > size:
        return f'the Operation count bullet needs a size of {MIN_SIZE} or more and a limit of at most half the size'
    return None


def _card_miss(body, finding):
    """Why a card's Done-when section does not prove the fix of its finding, or None."""
    texts = {'operation count': [], 'same result': []}
    for item in _dwbullets(body):
        label = LABEL_RE.match(item)
        if label:
            texts[label[1].lower()].append(' '.join(item[label.end():].split()).rstrip('.'))
    site = finding['site']
    # With no bullet, the empty text gives the refusal that names the sentence.
    for text in texts['operation count'] or ['']:
        miss = _count_miss(text, finding['pairId'].partition(':')[0], site)
        if miss:
            return miss
    same = SAME_TEXT.format(site['symbol'])
    if same not in texts['same result']:
        return f'Done when needs the bullet "Same result: {same}"'
    return None


def check_judge_output(repo, sha_ref, dossier_path, text_path, dismissed_csv=''):
    """Run the shared evidence gates, then drop each card, with its finding, that does not prove its fix."""
    out = json.loads(gate.check_judge_output(repo, sha_ref, dossier_path, text_path, dismissed_csv,
                                             spec=SPEC, bind=_bind_perf, check=_check_fields))
    dropped = set()
    findings = {f['pairId']: f for f in out['findings']}
    for card in out['cards']:
        why = _card_miss(card['body'], findings[card['pairId']])
        if why:
            dropped.add(card['pairId'])
            out['skipped'].append({'line': card['line'], 'about': card['pairId'], 'why': f'CARD {card["n"]}: {why}'})
    for key in ('cards', 'findings'):
        out[key] = [item for item in out[key] if item['pairId'] not in dropped]
    out['skipped'].sort(key=lambda item: item['line'])
    return json.dumps(out, separators=(',', ':')) + '\n'


def _rescan(root, sha, project):
    """Every candidate of the commit, with no caps, each with the code of its site; and the files the scan read."""
    files, _ = auditcommon.load_files(root, sha, None, extra_exts=scan.EXTRA_EXTS, skip_path=scan._skip_path)
    by_path = {sf.path: sf for sf in files}
    doc = scan.scan(files, project, unbounded=True)
    lines = {path: scan.code_lines(by_path[path]) for path in {c['path'] for c in doc['candidates']}}
    return [(c, scan.site_text(lines[c['path']], c['site'])) for c in doc['candidates']], by_path


def _unparsed_change(old_files, new_files):
    """The path of a file that is new or changed since the first scan and does not parse, or None. A count of such files
    is not enough: a commit can repair one file and break another."""
    for path, sf in new_files.items():
        old = old_files.get(path)
        if sf.production and (old is None or old.text != sf.text) and prepare_files([sf])[1]:
            return path
    return None


def _symbol_spans(sf, symbol):
    """The (first line, last line) of each place that defines the symbol; or ValueError when the file does not parse."""
    prepared, errors = prepare_files([sf])
    if errors:
        raise ValueError(f'{sf.path} has a parse error')
    if symbol in ('<module>', '<sql>'):
        return [(1, len(sf.lines))]
    if not prepared:
        return []
    pf = prepared[0]
    scopes = (_py_scopes(sf, pf.py_tree) if pf.py_tree is not None
              else _nonpy_scopes(sf, pf.cleaned_text.split('\n'), pf.masked_text.split('\n')))
    return [scope[1:3] for scope in scopes if scope[0] == symbol]


def _symbol_miss(sf, symbol):
    """Why the detectors could not look at the symbol of a file, or None."""
    try:
        spans = _symbol_spans(sf, symbol)
    except ValueError as exc:
        return str(exc)
    return syntax_miss(sf) or (None if spans else f'symbol {symbol} in {sf.path} is missing or renamed')


def _judge_change(pair_id, before, after, old_files, new_files):
    """Compare the sites of the finding's symbol in both scans.

    A pair ID in both scans is the same site if the code around it did not change, so it says nothing about another
    finding. Any other ID changes with the text of its site or loop, so compare the texts of the rest. A site can move to
    any file and change on the way: each new site of the detector in another symbol can be the one of the finding.
    """
    target, text = next((c, t) for c, t in before if c['id'] == pair_id)
    kept = {c['id'] for c, _ in before} & {c['id'] for c, _ in after}
    if pair_id in kept:
        return 'Still present', f'the site of pair {pair_id} is still detected'

    def owner(c):
        return c['detector'], c['path'], c['symbol']

    sites = {(c['path'], c['symbol']) for c, _ in after if c['detector'] == target['detector']}
    beside = [c for c, _ in after if owner(c) == owner(target)]
    before, after = ([(c, t) for c, t in side if c['id'] not in kept] for side in (before, after))
    was = Counter(t for c, t in before if owner(c) == owner(target))
    now = Counter(t for c, t in after if owner(c) == owner(target))
    if now[text]:
        if now[text] < was[text]:
            return 'Could not verify', f'{now[text]} of {was[text]} sites with the same text are left in {target["symbol"]}'
        return 'Still present', f'the site of pair {pair_id} is still detected'
    if now - was:
        if sum(now.values()) >= sum(was.values()):
            return 'Still present', f'a changed site of pair {pair_id} is still detected'
        return 'Could not verify', f'a changed site in {target["symbol"]} can be the one of pair {pair_id}'
    old = Counter((owner(c), t) for c, t in before)
    for c, t in after:
        if c['detector'] == target['detector'] and owner(c) != owner(target):
            old[owner(c), t] -= 1
            if old[owner(c), t] < 0:
                return 'Could not verify', f'the site can have moved to {c["path"]}:{c["line"]} in {c["symbol"]}'
    why = unproven(target, text, beside, sites, old_files, new_files)
    if why:
        return 'Could not verify', f'{why}; pair {pair_id} is not proved fixed'
    return 'Verified', f'the site of pair {pair_id} is no longer detected'


def verify_finding(repo, sha_ref, project, pair_id, site_path='', context_path='', area=None,
                   site_symbol=None, context_symbol=None):
    """Rescan scanSha and HEAD without caps or --area. Each state that the scans do not prove is Could not verify."""
    root = ca.git(repo, 'rev-parse', '--show-toplevel')
    sha = ca.revision(root, sha_ref, '--sha')

    def result(status, reason):
        return json.dumps({'status': status, 'sha': sha, 'reason': f'{reason} at {sha[:12]}'}) + '\n'

    try:
        finding, scan_sha = gate.read_stored_finding(root, pair_id, PAIR_ID_RE, 'performance')
    except ValueError as exc:
        return result('Could not verify', str(exc))
    project = project or os.path.basename(root) or 'repo'
    before, old_files = _rescan(root, scan_sha, project)
    target = next((c for c, _ in before if c['id'] == pair_id), None)
    if target is None:
        return result('Could not verify', f'finding {pair_id} not reproducible at scan commit {scan_sha[:12]}')
    path, symbol = target['path'], target['symbol']
    site = finding.get('site')
    if not isinstance(site, dict) or (site.get('path'), site.get('symbol')) != (path, symbol):
        return result('Could not verify', 'the stored site does not match the scan')
    miss = _check_path_state(root, sha, path)
    if miss:
        return result('Could not verify', miss)
    after, by_path = _rescan(root, sha, project)
    if path not in by_path:
        return result('Could not verify', f'{path} was skipped by the scanner corpus')
    miss = _symbol_miss(by_path[path], symbol)
    if miss:
        return result('Could not verify', miss)
    status, reason = _judge_change(pair_id, before, after, old_files, by_path)
    unparsed = _unparsed_change(old_files, by_path) if status == 'Verified' else None
    if unparsed:
        return result('Could not verify', f'the site can have moved to a file with a parse error: {unparsed}')
    return result(status, reason)


def main(argv):
    # The filing of an edited card (spfilecheck(), lib/suiteplan.sh) asks for the same proof as the judge gate.
    if argv == ['--check-card']:
        given = json.load(sys.stdin)
        miss = _card_miss(given['body'], given['finding'])
        if miss:
            print(miss)
        return 2 if miss else 0
    # ca_run() (lib/codeaudit.sh) gives these first, in this order: the finished `perfaudit_scan.py --unbounded` scan,
    # then the prepared profile of `perf-audit --profile <name>` and the time now.
    given = {}
    if argv[:1] == ['--scanned']:
        with open(argv[1], encoding='utf-8') as fh:
            given['scanned'] = json.load(fh)
        argv = argv[2:]
    if argv[:1] == ['--profile']:
        with open(argv[1], encoding='utf-8') as fh:
            given.update(profile=json.load(fh), now=argv[2])
        argv = argv[3:]
    return ssotaudit.main(argv, scanner=partial(scan_candidates, **given), gate=sys.modules[__name__])


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
