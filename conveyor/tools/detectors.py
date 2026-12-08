# SPDX-License-Identifier: Apache-2.0
"""detectors.py --repo <checkout> --head <sha> [--tests <regex>] < <the matches>: the test of each match that a
pattern scan's model gave (lib/patternscan.sh psparse(), issue 3094), as a JSON list on stdout. It runs git only to
read, and Python's standard library only. Its stdin is a JSON list of {id, match, glob, proofs}: a pattern id, the
match's regular expression and glob, and the full SHAs of the commits its kept cards cite in PROOF; another shape exits
1 with the entry it names, as does a bad argument or a head that is no commit. Each match is tested by prove(), in a
child process of its own (--prove) that is ended after COUNTSEC seconds (pylib/landrate.py limited()), and gives
{id, matched, shows (null when its test did not end), proofs, why (null when matched)}:
  a match that breaks a limit (pylib/detector.py limits()) or whose glob fits no file of the head is not matched;
  the proof commits are the distinct SHAs of proofs. A bug commit (commitaudit.py commit(): a fix) shows the pattern
      when the match fits a line it removed and no line it added; any other commit, when it fits a line it added and
      no line it removed. Only the lines of the files the match counts (pylib/detector.py detector(): its glob, but
      fixtures/ and test files; --tests, the pack's test files' expression) are read; a moved file gives none;
  it is matched when MINSHOWS proof commits or more show it and it fits MAXSHARE % or less of the lines of the files
      it counts at the head; else why says which ("shows in <n> of <m> proof commits", "fits <p>% of the lines").
A test that is ended is not matched: why names the time limit; one that fails, why says so. The scan goes on.
Each answer has alsoFits too (issue 3093): for a matched match, also() of it in a child process of its own (--also),
run after its test and ended after COUNTSEC seconds (alsofits()), so it never changes the test's answer; else null.
An entry {id, signature, proofs} (a fixed signature of the patterns) is not tested, and gives {id, alsoFits}.
alsoFits is {hits, commits, days, partial, head, sample: [{sha, file, line}]}: the newest ALSOMAX commits of the head,
merges and the proof commits left out, that the detector fits (also()); null when the pass read no commit or failed.
`detectors.py --count <job>` is the child of commitaudit.py landed(): sides() of [repo, head, landedSha, area, the
detector (a signature id, or {match, glob}), patterns file, test files' expression], as JSON on stdout. A signature
keeps its own files, excluded files and side, less the files pylib/detector.py skipper() leaves out of its files: a
file under fixtures/, and a test file unless each file of the head that its files fit is one (test-sleep)."""
import argparse
import fnmatch
import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # commitaudit.py beside it, which puts ../pylib on the path
import commitaudit as ca
from pylib.detector import detector, limits, skipper
from pylib.landrate import COUNTSEC, limited

MINSHOWS = 2
MAXSHARE = 5
ALSOMAX, ALSOSAMPLE = 500, 3
SHA = re.compile(r'[0-9a-f]{40,64}')
PID = re.compile(r'[a-z0-9][a-z0-9-]{0,63}')


def files(repo, head):
    """The files (blobs) of <head>, but one whose name holds a newline, which `git cat-file --batch` cannot be asked."""
    out = subprocess.run(['git', '-C', repo, 'ls-tree', '-r', '-z', head], capture_output=True, env=ca.ENV, check=True)
    rows = [x.split('\t', 1) for x in out.stdout.decode('utf-8', 'replace').split('\0') if x]
    return [p for meta, p in rows if meta.split()[1] == 'blob' and '\n' not in p]


def lines(repo, head, paths):
    """Each line of each of <paths> at <head>, in one `git cat-file --batch`."""
    out = subprocess.run(['git', '-C', repo, 'cat-file', '--batch'], input=''.join(f'{head}:{p}\n' for p in paths).encode(),
                         capture_output=True, env=ca.ENV, check=True).stdout
    i = 0
    while i < len(out):
        nl = out.index(b'\n', i)
        meta = out[i:nl].split()
        if meta[-1] == b'missing':
            i = nl + 1
            continue
        body, i = out[nl + 1:nl + 1 + int(meta[2])], nl + 2 + int(meta[2])
        if body:
            yield from body.decode('utf-8', 'replace').removesuffix('\n').split('\n')


def prove(repo, head, tests, match, glob, proofs):
    """{matched, shows, proofs, why} of the match <match> of <glob> on the commits <proofs> (see the module's text)."""
    shas = list(dict.fromkeys(proofs))
    res = {'matched': False, 'shows': None, 'proofs': len(shas), 'why': limits(match, glob)}
    tracked = files(repo, head)
    if res['why'] is None and not any(fnmatch.fnmatchcase(f, glob) for f in tracked):
        res['why'] = 'the glob fits no file'
    if res['why']:
        return res
    det = detector(match, glob, tests, tracked)
    pats = [{**det, 'id': '+'}, {**det, 'id': '-', 'side': 'del'}]
    res['shows'] = sum(c['sigs'] == ({'-'} if c['bug'] else {'+'})
                       for s in shas for c in ca.scan(repo, [s, '--no-walk'], [], True, pats, renames=True))
    if res['shows'] < MINSHOWS:
        return {**res, 'why': f'shows in {res["shows"]} of {len(shas)} proof commits'}
    hit = total = 0
    for line in lines(repo, head, [f for f in tracked if ca.applies(det, f)]):
        total += 1
        hit += bool(det['rx'].search(line))
    if not total:
        return {**res, 'why': 'the files it counts have no line'}
    if hit * 100 > MAXSHARE * total:
        return {**res, 'why': f'fits {hit * 100 / total:.3g}% of the lines'}
    return {**res, 'matched': True}


def build(repo, head, det, patfile, tests):
    """The detector <det> (a signature id of the patterns, or {match, glob}) as a pattern of commitaudit.py, with the
    file rules of pylib/detector.py skipper() for the test files' expression <tests> and the files of <head>."""
    tracked = files(repo, head)
    if isinstance(det, str):
        p = next(p for p in ca.patterns(patfile) if p['id'] == det)
        return {**p, 'skip': skipper(p['files'] or ['*'], tests, tracked)}
    return detector(det['match'], det['glob'], tests, tracked)


def also(repo, head, det, tests, proofs, out):
    """alsoFits of the detector <det> (build()): {hits, commits, days, partial, head, sample}. It reads the newest
    ALSOMAX commits of <head> (commitaudit.py walk(): no merge, and a moved file's lines are no hits) less <proofs>, and
    writes what it read to the file <out> after each commit, so a pass that is ended keeps it. hits: the commits with a
    line the detector fits; days: from the oldest commit read to the head; sample: the first hit of each of the newest
    ALSOSAMPLE hit commits, {sha, file, line}. With no commit read it writes nothing."""
    p, skip = build(repo, head, det, None, tests), set(proofs)
    at = int(ca.git(repo, 'log', '-1', '--format=%ct', head))
    res, oldest = {'hits': 0, 'commits': 0, 'days': 0, 'partial': False, 'head': head, 'sample': []}, at
    for c in ca.walk(repo, [head, f'--max-count={ALSOMAX + len(skip)}'], [], True, [p], renames=True):
        if c['sha'] in skip:
            continue
        if c['found']:
            res['hits'] += 1
            if len(res['sample']) < ALSOSAMPLE:
                _, path, no = c['found'][0]
                res['sample'].append({'sha': c['sha'], 'file': path, 'line': no})
        res['commits'], oldest = res['commits'] + 1, min(oldest, c['time'])
        res['days'] = round((at - oldest) / ca.DAY, 1)
        if not ca.writeatomic(out, json.dumps(res)):
            raise ValueError(f'{out} could not be written')
        if res['commits'] >= ALSOMAX:
            break
    return res


def alsofits(repo, head, tests, det, proofs):
    """also() of <det> in a child process of its own (--also), ended after COUNTSEC seconds: what it wrote, with partial
    true when the time limit ended it; None when it read no commit or failed."""
    with tempfile.TemporaryDirectory() as d:
        out = os.path.join(d, 'also.json')
        r = limited([sys.executable, '-I', '-S', os.path.abspath(__file__), '--also',
                     json.dumps([repo, head, det, tests, proofs, out])], COUNTSEC)
        if r is not None and r[0]:
            return None
        try:
            with open(out, encoding='utf-8') as fh:
                res = json.load(fh)
        except FileNotFoundError:
            return None
    return {**res, 'partial': r is None}


def entries(data):
    """The patterns of stdin, checked: a JSON list of {id, match, glob, proofs} (a match) or {id, signature, proofs} (a
    fixed signature, which has only the alsoFits pass); else a ValueError that names the entry."""
    if not isinstance(data, list):
        raise TypeError('the matches are not a JSON list')
    for i, e in enumerate(data, 1):
        if not isinstance(e, dict) or set(e) not in ({'id', 'match', 'glob', 'proofs'}, {'id', 'signature', 'proofs'}) \
                or not all(isinstance(e[k], str) and PID.fullmatch(e[k]) for k in ('id', 'signature') if k in e) \
                or not all(isinstance(e[k], str) for k in ('match', 'glob') if k in e) \
                or not isinstance(e['proofs'], list) or not all(isinstance(s, str) and SHA.fullmatch(s) for s in e['proofs']):
            raise ValueError(f'entry {i}: not {{id, match, glob, proofs}} or {{id, signature, proofs}} of pattern ids, '
                             'strings and full SHAs')
    return data


def child(kind, job):
    """`detectors.py --prove|--count|--also <job>`: prove(), sides() or also() as JSON on stdout; 1 with why on stderr."""
    try:
        if kind == '--prove':
            print(json.dumps(prove(*json.loads(job))))
            return 0
        if kind == '--also':
            print(json.dumps(also(*json.loads(job))))
            return 0
        repo, head, sha, area, det, patfile, tests = json.loads(job)
        print(json.dumps(ca.sides(repo, head, sha, area, build(repo, head, det, patfile, tests))))
    except (ValueError, TypeError, OSError, StopIteration, subprocess.CalledProcessError) as e:
        print(f'detectors.py {kind}: {e}', file=sys.stderr)
        return 1
    return 0


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) == 2 and argv[0] in ('--prove', '--count', '--also'):
        return child(*argv)
    p = argparse.ArgumentParser(prog='detectors.py', description=__doc__.split('\n', 1)[0])
    p.add_argument('--repo', required=True)
    p.add_argument('--head', required=True)
    p.add_argument('--tests', default='')
    a = p.parse_args(argv)
    try:
        re.compile(a.tests)
    except re.error as e:
        p.error(f'--tests {a.tests!r} is not a regular expression: {e}')
    try:
        ms = entries(json.load(sys.stdin))
        repo = ca.git(a.repo, 'rev-parse', '--show-toplevel')
        head = ca.revision(repo, a.head, '--head')
    except (ValueError, TypeError, OSError) as e:
        print(f'detectors.py: {e}', file=sys.stderr)
        return 1
    out = []
    for m in ms:
        if 'signature' in m:
            out.append({'id': m['id'], 'alsoFits': alsofits(repo, head, a.tests, m['signature'], m['proofs'])})
            continue
        r = limited([sys.executable, '-I', '-S', os.path.abspath(__file__), '--prove',
                     json.dumps([repo, head, a.tests, m['match'], m['glob'], m['proofs']])], COUNTSEC)
        if r is None:
            res = {'matched': False, 'shows': None, 'proofs': len(set(m['proofs'])),
                   'why': f'its test ran over the {COUNTSEC}-second time limit'}
        elif r[0]:
            res = {'matched': False, 'shows': None, 'proofs': len(set(m['proofs'])),
                   'why': f'its test failed: {(r[2].strip().splitlines() or ["no error"])[-1][:200]}'}
        else:
            res = json.loads(r[1])
        # The pass runs after the test is answered, in a child of its own: what it does never changes res.
        fits = alsofits(repo, head, a.tests, {'match': m['match'], 'glob': m['glob']}, m['proofs']) if res['matched'] else None
        out.append({'id': m['id'], **res, 'alsoFits': fits})
    print(json.dumps(out))
    return 0


if __name__ == '__main__':
    sys.exit(main())
