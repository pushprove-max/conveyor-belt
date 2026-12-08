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

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # commitaudit.py beside it, which puts ../pylib on the path
import commitaudit as ca
from pylib.detector import detector, limits, skipper
from pylib.landrate import COUNTSEC, limited

MINSHOWS = 2
MAXSHARE = 5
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


def entries(data):
    """The matches of stdin, checked: a JSON list of {id, match, glob, proofs}; else a ValueError that names the entry."""
    if not isinstance(data, list):
        raise TypeError('the matches are not a JSON list')
    for i, e in enumerate(data, 1):
        if not isinstance(e, dict) or set(e) != {'id', 'match', 'glob', 'proofs'} or not isinstance(e['id'], str) \
                or not PID.fullmatch(e['id']) or not isinstance(e['match'], str) or not isinstance(e['glob'], str) \
                or not isinstance(e['proofs'], list) or not all(isinstance(s, str) and SHA.fullmatch(s) for s in e['proofs']):
            raise ValueError(f'match {i}: not {{id, match, glob, proofs}} of a pattern id, two strings and full SHAs')
    return data


def child(kind, job):
    """`detectors.py --prove|--count <job>`: prove() or sides() as JSON on stdout; 1 with why on stderr."""
    try:
        if kind == '--prove':
            print(json.dumps(prove(*json.loads(job))))
            return 0
        repo, head, sha, area, det, patfile, tests = json.loads(job)
        tracked = files(repo, head)
        if isinstance(det, str):
            p = next(p for p in ca.patterns(patfile) if p['id'] == det)
            p = {**p, 'skip': skipper(p['files'] or ['*'], tests, tracked)}
        else:
            p = detector(det['match'], det['glob'], tests, tracked)
        print(json.dumps(ca.sides(repo, head, sha, area, p)))
    except (ValueError, TypeError, OSError, StopIteration, subprocess.CalledProcessError) as e:
        print(f'detectors.py {kind}: {e}', file=sys.stderr)
        return 1
    return 0


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) == 2 and argv[0] in ('--prove', '--count'):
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
        out.append({'id': m['id'], **res})
    print(json.dumps(out))
    return 0


if __name__ == '__main__':
    sys.exit(main())
