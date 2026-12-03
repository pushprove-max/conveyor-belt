# SPDX-License-Identifier: Apache-2.0
"""The selfHeals part of a pattern scan's dossier (tools/commitaudit.py --state <dir>): the self-heals list
(selfheals.jsonl), its dropped entries (healsdropped.jsonl) and the docs list (docsdrift.jsonl) of the state folder
<dir>, read as the snapshot reads them (stream(), pylib/snapshot/heals.py): each object of a file up to the first value
that does not read, a missing file as empty. It only reads: no entry is changed or dropped. An open entry is one no
batch card holds (batched null). Of each entry it reads: its id, time, area, effect, finding (its severity, the first
`[P<n>]` tag, TAG of commitaudit.py; its file, fileof() as a batch reads it, and the line of that file it names; its
quoted line, QUOTE) and its way of healing (healof()); of a dropped entry, also dropped.why.
selfheals() gives {openCount, droppedCount, docsCount, byEffect, bySeverity, byHealKind, byArea, droppedByWhy,
openHarmCount, stillRate, hotspots, promoteHarm, dropStale, escalationRadar, clusters} (a value an entry does not have
is counted as "none"):
  stillRate: the share of open findings that say the bug is still there (STILL of commitaudit.py);
  hotspots [{file, openHeals, p01Heals, bugCommits}]: each file that open entries name, with the bug commits of the
      scanned range that changed it, most open entries and bug commits together first, at most MAXHOTSPOTS;
  escalationRadar {count, areas, files, families}: the dropped entries whose dropped.why is "harm" (moved up to a harm
      card), and of them [{area|file|family, count}], most first, at most MAXRADAR each; a family is family();
  promoteHarm [{id, severity, effect, area, file, reason}]: open entries of effect harm and P0 or P1, then open entries
      on a file or of a family that ESCALATED or more harm drops name, at most MAXPROMOTE;
  dropStale [{id, kind, file, line, keptId}]: open entries whose file is not on HEAD (gone(), missing-file), else whose
      quoted line no line of that file on HEAD holds (line-gone), else that name the same file:line as a newer open
      entry (duplicate; keptId names that entry, null for the other kinds), at most MAXSTALE;
  clusters [{id, count, areaCount, sampleIds}]: open entries by family, most first, at most MAXCLUSTERS.
Sample lists are newest first, at most MAXSAMPLES."""
import os
import re
from datetime import UTC, datetime

from .snapshot.heals import LINE, fileof, healof, stream

MAXHOTSPOTS = 20
MAXPROMOTE = 30
MAXSTALE = 50
MAXCLUSTERS = 15
MAXRADAR = 20
MAXSAMPLES = 8
ESCALATED = 2
# The code line a finding's proof quotes, as healsfixed() reads it (HEALSFIXEDJQ fixquotes, lib/healsrejudge.sh): the
# last `At <file>:<line>: `<text>``, its text up to the last backtick, white space made one space.
QUOTE = re.compile(r'^.*At ([A-Za-z0-9_./-]+):[0-9]{1,9}: `(.+)`')
# The defect families a cluster groups by, the first whose words the finding holds; an entry of none is of its way of
# healing (heal-<way>), else other.
FAMILIES = (
    ('test-leak', r'\b(leak(?:s|ed|ing)?|restor(?:e|es|ed|ing)|pool-safe|hermetic|left behind|temp(?:orary)? (?:files?|folders?|dirs?))\b'),
    ('race', r'\b(races?|racy|concurren\w*|locks?|flock|wait(?:s|ing)?|ordering)\b'),
    ('slow-test', r'\b(slow(?:er)?|sleeps?|proxy|full loop|loop run|polls?|polling)\b'),
    ('wording', r'\b(comments?|wording|docstrings?|typos?|docs?|readme|messages?|labels?)\b'),
)


def one(t):
    """HEALSONE's one: white-space runs made one space, its ends trimmed."""
    return ' '.join(t.split())


def text(e, k):
    return e[k] if isinstance(e.get(k), str) else ''


def name(v):
    return v if isinstance(v, str) and v else 'none'


def family(e):
    t = text(e, 'finding')
    k = next((f for f, p in FAMILIES if re.search(p, t, re.IGNORECASE)), None)
    return k or (f'heal-{healof(e)}' if healof(e) else 'other')


def counted(vals):
    out = {}
    for v in vals:
        out[v] = out.get(v, 0) + 1
    return dict(sorted(out.items()))


def ranked(vals, key, cap):
    return [{key: k, 'count': n} for k, n in sorted(counted(vals).items(), key=lambda x: (-x[1], x[0]))][:cap]


def newest(es):
    """es newest first; of the same time, the later in its file first."""
    return [e for _, e in sorted(enumerate(es), key=lambda x: (text(x[1], 'time'), x[0]), reverse=True)]


def where(e, tag):
    """{sev, file, line} of the entry e: line is the first <file>:<line> of its finding that names its file."""
    t = text(e, 'finding')
    m = tag.search(t)
    f = fileof(t, None, '')
    line = next((int(x[2]) for x in LINE.finditer(t) if x[1].removeprefix('./') == f), None) if f else None
    return {'sev': f'P{m[1]}' if m else 'none', 'file': f, 'line': line}


def ontree(f, tree):
    """The path on HEAD of the file f a finding names: f, else the one tracked file whose path ends in /f; None."""
    if f in tree:
        return f
    ends = [p for p in tree if p.endswith('/' + f)]
    return ends[0] if len(ends) == 1 else None


def gone(f, tree):
    """Whether HEAD has no file f, no file whose path ends in /f and no file under the folder f."""
    d = f.rstrip('/') + '/'
    return not any(p == f or p.endswith('/' + f) or p.startswith(d) for p in tree)


def stale(opn, tree, blob):
    """dropStale of the open entries opn (newest first, each with its where()), the HEAD file list tree and blob(path),
    the text of a file of tree on HEAD."""
    out, texts, seen = [], {}, {}
    for e in opn:
        f, item = e['_w']['file'], None
        if f is not None and gone(f, tree):
            item = {'kind': 'missing-file'}
        q = QUOTE.match(one(text(e, 'finding')))
        p, quoted = (ontree(q[1].removeprefix('./'), tree), one(q[2])) if q else (None, '')
        if item is None and p is not None and quoted:
            if p not in texts:
                texts[p] = [one(x) for x in (blob(p) or '').split('\n')]
            if not any(quoted in x for x in texts[p]):
                item = {'kind': 'line-gone'}
        key = (f, e['_w']['line'])
        if item is None and f is not None and key[1] is not None:
            if key in seen:
                item = {'kind': 'duplicate', 'keptId': seen[key]}
            else:
                seen[key] = e['id']
        if item is not None:
            out.append({'id': e['id'], 'kind': item['kind'], 'file': f, 'line': e['_w']['line'],
                        'keptId': item.get('keptId')})
    order = ('missing-file', 'line-gone', 'duplicate')
    return sorted(out, key=lambda x: order.index(x['kind']))[:MAXSTALE]


def radar(harms, tag):
    ws = [where(x, tag) for x in harms]
    return {'count': len(harms), 'areas': ranked([name(x.get('area')) for x in harms], 'area', MAXRADAR),
            'files': ranked([w['file'] for w in ws if w['file']], 'file', MAXRADAR),
            'families': ranked([family(x) for x in harms], 'family', MAXRADAR)}


def promote(opn, harms, tag):
    """promoteHarm of the open entries opn (newest first) and the dropped harm entries harms."""
    files = counted([w['file'] for w in (where(x, tag) for x in harms) if w['file']])
    fams = counted([family(x) for x in harms])
    out = []
    for e in opn:
        w, fam = e['_w'], family(e)
        if e.get('effect') == 'harm' and w['sev'] in ('P0', 'P1'):
            rank, why = 0, f'open {w["sev"]} harm'
        elif w['file'] and files.get(w['file'], 0) >= ESCALATED:
            rank, why = 1, f'{w["file"]} moved up to harm {files[w["file"]]} times'
        elif fams.get(fam, 0) >= ESCALATED:
            rank, why = 2, f'family {fam} moved up to harm {fams[fam]} times'
        else:
            continue
        out.append((rank, w['sev'], {'id': e['id'], 'severity': w['sev'], 'effect': name(e.get('effect')),
                                     'area': name(e.get('area')), 'file': w['file'], 'reason': why}))
    # sorted() keeps the newest-first order of opn within each rank and severity.
    return [x for _, _, x in sorted(out, key=lambda x: (x[0], x[1]))][:MAXPROMOTE]


def clusters(opn):
    by = {}
    for e in opn:
        by.setdefault(family(e), []).append(e)
    keys = sorted(by, key=lambda k: (-len(by[k]), k))[:MAXCLUSTERS]
    return [{'id': k, 'count': len(by[k]), 'areaCount': len({name(x.get('area')) for x in by[k]}),
             'sampleIds': [x['id'] for x in by[k]][:MAXSAMPLES]} for k in keys]


def hotspots(opn, churn):
    by = {}
    for e in opn:
        f = e['_w']['file']
        if f:
            h = by.setdefault(f, {'file': f, 'openHeals': 0, 'p01Heals': 0, 'bugCommits': churn.get(f, 0)})
            h['openHeals'] += 1
            h['p01Heals'] += e['_w']['sev'] in ('P0', 'P1')
    return sorted(by.values(), key=lambda h: (-(h['openHeals'] + h['bugCommits']), -h['openHeals'], h['file']))[:MAXHOTSPOTS]


def healtimes(state, tag):
    """[(id, file, time)] of each entry of the self-heals list and of its dropped entries of the state folder state:
    its id (None when it has none), the file its finding names (where(); None for none) and its time as epoch seconds
    (None for a time that is not YYYY-MM-DDTHH:MM:SSZ)."""
    out = []
    for name in ('selfheals.jsonl', 'healsdropped.jsonl'):
        for e in stream(os.path.join(state, name)):
            try:
                t = int(datetime.strptime(text(e, 'time'), '%Y-%m-%dT%H:%M:%SZ').replace(tzinfo=UTC).timestamp())
            except ValueError:
                t = None
            out.append((e['id'] if isinstance(e.get('id'), str) else None, where(e, tag)['file'], t))
    return out


def healrates(heals, ids, landed, weeks, week):
    """(baselineHealsPerWeek, afterHealsPerWeek) of a landed pattern whose cards cited the self-heals ids: of heals
    (healtimes()), those that name a file one of ids names, a week (of week seconds), in the weeks before the time
    landed and in as many weeks from it; (None, None) when ids name no file."""
    files = {f for i, f, _ in heals if f and i in ids}
    if not files:
        return None, None
    span = weeks * week
    ts = [t for _, f, t in heals if f in files and t is not None]
    before = sum(landed - span <= t < landed for t in ts)
    after = sum(landed <= t < landed + span for t in ts)
    return round(before / weeks, 2), round(after / weeks, 2)


def selfheals(state, tree, blob, churn, tag, still):
    """The selfHeals part of the state folder state: tree, the set of paths on HEAD; blob(path), a file's text on HEAD;
    churn {<path>: bug commits}; tag and still, the severity and still regexes of commitaudit.py."""
    es = stream(os.path.join(state, 'selfheals.jsonl'))
    dropped = stream(os.path.join(state, 'healsdropped.jsonl'))
    docs = [x for x in stream(os.path.join(state, 'docsdrift.jsonl')) if x.get('batched') is None]
    opn = newest([{**x, '_w': where(x, tag)} for x in es if x.get('batched') is None])
    ids = [x for x in opn if isinstance(x.get('id'), str) and x['id']]
    whys = [x['dropped'].get('why') if isinstance(x.get('dropped'), dict) else None for x in dropped]
    harms = [x for x, w in zip(dropped, whys) if w == 'harm']
    return {'openCount': len(opn), 'droppedCount': len(dropped), 'docsCount': len(docs),
            'byEffect': counted(name(x.get('effect')) for x in opn),
            'bySeverity': counted(x['_w']['sev'] for x in opn),
            'byHealKind': counted(name(healof(x)) for x in opn),
            'byArea': counted(name(x.get('area')) for x in opn),
            'droppedByWhy': counted(name(w) for w in whys),
            'openHarmCount': sum(x.get('effect') == 'harm' for x in opn),
            'stillRate': round(sum(bool(still.search(text(x, 'finding'))) for x in opn) / len(opn), 2) if opn else 0.0,
            'hotspots': hotspots(opn, churn), 'promoteHarm': promote(ids, harms, tag),
            'dropStale': stale(ids, tree, blob), 'escalationRadar': radar(harms, tag), 'clusters': clusters(ids)}
