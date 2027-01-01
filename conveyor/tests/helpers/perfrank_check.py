# SPDX-License-Identifier: Apache-2.0
"""In-process checks of a profile's effect on perf-audit for conveyor/tests/perfprofile.test.sh: <mode> <checkout>."""
import contextlib
import cProfile
import io
import json
import os
import sqlite3
import subprocess
import sys

sys.path.insert(0, os.environ['PERFPROFILE_TOOLS'])
import perfaudit as pa
import perfprofile as pp

MODE, ROOT = sys.argv[1:]
STATE = os.path.realpath(os.environ['PERFPROFILE_OUT'])
FOLDER = os.path.join(STATE, 'profiles')
NOW = '2026-02-08T09:30:00Z'  # exactly seven days after CAPTURED
CAPTURED = '2026-02-01T09:30:00Z'
QUERY = "    for i in ids:\n        cur.execute('SELECT v FROM t WHERE k = ?', (i,))\n"
CODE = {
    'app/a.py': f'def cold(cur, ids):\n{QUERY}',
    'app/b.py': f'def load(cur, ids):\n{QUERY}\n\ndef idle():\n    return 1\n',
    # Two functions named `says`: lines 2 to 4 and 9 to 11.
    'app/twins.py': ''.join(f'def {name}():\n    def says(cur, ids):\n{QUERY.replace("    for", "        for").replace("        cur", "            cur")}'
                            f'    return says\n\n\n' for name in ('one', 'two')),
    # A query loop of the module itself on lines 5 and 6.
    'app/top.py': "def idle():\n    return 1\n\n\nfor i in ids:\n    cur.execute('SELECT v FROM t WHERE k = ?', (i,))\n",
    # A function on one line, line 1 or line 2, above a query loop of the module.
    'app/first.py': "def idle(): return 1\n\n\nfor i in ids:\n    cur.execute('SELECT v FROM t WHERE k = ?', (i,))\n",
    'app/single.py': "import os\ndef idle(): return 1\n\n\nfor i in ids:\n    cur.execute('SELECT v FROM t WHERE k = ?', (i,))\n",
    # Two functions in late(), after its query loop: idle() on lines 5 and 6, one() on line 7 alone.
    'app/header.py': f'def late(cur, ids):\n{QUERY}    if ids:\n        def idle(value=sum(range(9))):\n            return value\n'
                     '        def one(value=sum(range(9))): return value\n',
    # The same loop on lines 6 and 7, beside an idle() under an `if` on lines 2 and 3.
    'app/under.py': "if ids:\n    def idle():\n        return 1\n\n\nfor i in ids:\n    cur.execute('SELECT v FROM t WHERE k = ?', (i,))\n",
}


def git(*args):
    return subprocess.run(['git', '-C', ROOT, *args], check=True, capture_output=True, text=True).stdout.strip()


def commit(files):
    for path, text in files.items():
        os.makedirs(os.path.dirname(f'{ROOT}/{path}'), exist_ok=True)
        with open(f'{ROOT}/{path}', 'w', encoding='utf-8') as f:
            f.write(text)
    git('add', '-A')
    git('commit', '-qm', 'change')
    return git('rev-parse', 'HEAD')


def write(name, content):
    with open(os.path.join(FOLDER, name), 'w', encoding='utf-8') as f:
        f.write(content if isinstance(content, str) else json.dumps(content))
    return name


def doc(sha, *entries, **fields):
    return {'version': 1, 'commit': sha, 'capturedAt': CAPTURED, 'source': 'json', 'metric': 'cpu_us', 'total': 2_000_000,
            'entries': list(entries), **fields}


def load(cost, **fields):
    return {'path': 'app/b.py', 'symbol': 'load', 'self': cost, **fields}


def prepare(name, sha, now=NOW):
    """The exit status and the reason of `perfprofile.py prepare`, and the path of its JSON, written as ca_profile() does."""
    out, text = os.path.join(STATE, 'prepared'), io.StringIO()
    with contextlib.suppress(FileNotFoundError):
        os.unlink(out)
    with contextlib.redirect_stdout(text):
        rc = pp.main(['perfprofile.py', 'prepare', name, FOLDER, ROOT, sha, now])
    why, _, profile = text.getvalue().partition('\n')
    if profile:
        with open(out, 'w', encoding='utf-8') as f:
            f.write(profile)
    return rc, why, out


def captured(name):
    """Date a file of the profiles folder, whose format holds no time of its own, at CAPTURED."""
    stamp = pp.datetime.strptime(CAPTURED, pp.TIME_FORMAT).replace(tzinfo=pp.timezone.utc).timestamp()
    os.utime(os.path.join(FOLDER, name), (stamp, stamp))


def candidates(sha, prepared=None, now=NOW):
    """The candidates to judge, ranked at the time `now` with the prepared profile when there is one."""
    text = io.StringIO()
    with contextlib.redirect_stdout(text):
        assert pa.main([*(['--profile', prepared, now] if prepared else []), '--repo', ROOT, '--sha', sha, '--project', 'demo']) == 0
    return json.loads(text.getvalue())['candidates']


def ranked(sha, content, name='p.json', now=NOW):
    rc, why, out = prepare(write(name, content), sha, now)
    assert rc == 0, why
    return candidates(sha, out, now), why


def measured(sha, content, symbol='load', **kw):
    """(state, text) of the first candidate in the function, or None."""
    got = next(c for c in ranked(sha, content, **kw)[0] if c['symbol'] == symbol)
    return (got['measured']['state'], got['measured']['text']) if 'measured' in got else None


def check_limits(sha):
    got, why = ranked(sha, doc(sha, load(480_000)))
    # Bugs: a hot finding is not ranked first; its condition is replaced; a finding with no cost is marked.
    assert not why and got[0]['symbol'] == 'load' and candidates(sha)[0]['symbol'] == 'cold', got
    assert got[0]['condition'] == 'Repeated work' and got[0]['measured'] == {
        'state': 'hot', 'text': '480 ms CPU in this function · 24% of profile', 'freshUntil': NOW}, got[0]
    assert all('measured' not in c for c in got[1:]), got
    # Bug: a limit that is not checked, or that refuses a cost exactly at it. Each low cost is a large share.
    for metric, floor, low, shown in (
            ('cpu_us', 100_000, 99_999, '99.9 ms CPU'), ('wall_us', 100_000, 99_999, '99.9 ms wall time'),
            ('time_us', 100_000, 99_999, '99.9 ms wall or CPU time'),
            ('allocated_bytes', 16 << 20, (16 << 20) - 1, '15.9 MiB allocated'),
            ('read_bytes', 16 << 20, (16 << 20) - 1, '15.9 MiB read'),
            ('queries', 100, 99, '99 queries'), ('samples', 100, 99, '99 samples')):
        assert measured(sha, doc(sha, load(floor), metric=metric, total=floor))[0] == 'hot', metric
        assert measured(sha, doc(sha, load(low), metric=metric, total=low)) == (
            'measured', f'{shown} in this function · 100% of profile'), metric
    # Bug: written bytes, which have no limit, promote.
    got, why = ranked(sha, doc(sha, load(1 << 30), metric='written_bytes', total=1 << 30))
    assert why == 'no limit is set for its metric' and got[0]['symbol'] == 'cold', (why, got[0])
    assert next(c for c in got if c['symbol'] == 'load')['measured']['state'] == 'measured', got
    assert measured(sha, doc(sha, load(200_000), total=4_000_000)) == ('hot', '200 ms CPU in this function · 5% of profile')
    # Bug: 4.99% is shown as the 5% that would have been enough.
    assert measured(sha, doc(sha, load(199_999), total=4_000_000)) == ('measured', '199.9 ms CPU in this function · 4.9% of profile')


def check_places(sha):
    says = {'path': 'app/twins.py', 'symbol': 'says', 'self': 480_000}
    by_line = {c['line']: c.get('measured', {}).get('state') for c in ranked(sha, doc(sha, {**says, 'line': 9}))[0]
               if c['path'] == 'app/twins.py'}
    # Bug: the cost of one function goes to another of the same name in the file.
    assert by_line == {4: None, 11: 'hot'}, by_line
    # Bug: a cost that can be of either function, of another function, or of a file with no line, ranks a finding.
    for entry in (says, load(480_000, symbol='idle'), {'path': 'app/b.py', 'self': 480_000},
                  {'path': 'app/b.py', 'line': 2, 'self': 480_000}):
        got = ranked(sha, doc(sha, entry))[0]
        assert all('measured' not in c for c in got), (entry, got)
    # A frame with no function counts on the lines of the site (line 3).
    assert measured(sha, doc(sha, {'path': 'app/b.py', 'line': 3, 'self': 480_000})) == (
        'hot', '480 ms CPU on these lines · 24% of profile')

    def module(content, path):
        """What the profile gives the loop of the module of this file, or None."""
        return next(c for c in ranked(sha, content)[0] if (c['path'], c['symbol']) == (path, '<module>')).get('measured')
    # Bugs: a cost that is given to the module promotes its loop, although the line is in idle() (top.py line 2,
    # under.py line 3, where idle() is under an `if`, and single.py line 2 and first.py line 1, which are all of idle());
    # the `def` line, which the module runs, counts as idle() (top.py line 1).
    for path, line, state in (('app/top.py', None, 'hot'), ('app/top.py', 1, 'hot'), ('app/top.py', 2, None),
                              ('app/top.py', 5, 'hot'), ('app/under.py', 3, None), ('app/under.py', 6, 'hot'),
                              ('app/single.py', 2, None), ('app/single.py', 5, 'hot'), ('app/first.py', 1, None)):
        got = module(doc(sha, {'path': path, 'symbol': '<module>', 'self': 480_000, **({'line': line} if line else {})}), path)
        assert (got and got['state']) == state, (path, line, got)
    # Bugs: the cost of a nested function's default argument, which late() evaluates, is lost (line 5); a line in the body
    # of a nested function counts for late() (line 6, and line 7, which holds the default and the body of one()).
    for line, state in ((5, 'hot'), (6, None), (7, None)):
        got = measured(sha, doc(sha, {'path': 'app/header.py', 'symbol': 'late', 'line': line, 'self': 480_000}), 'late')
        assert (got and got[0]) == state, (line, got)
    # Bug: the module's cost is lost on the way from a real cProfile capture, which gives it line 1: there idle() starts
    # (top.py), or is whole (first.py).
    for path in ('app/top.py', 'app/first.py'):
        stats = cProfile.Profile()
        stats.runctx(compile(CODE[path], f'{ROOT}/{path}', 'exec'), {'ids': range(99), 'cur': sqlite3.connect(':memory:').execute(
            'CREATE TABLE t (k, v)')}, {})
        stats.dump_stats(os.path.join(FOLDER, 'module.prof'))
        captured('module.prof')
        profile = pp.export(os.path.join(FOLDER, 'module.prof'), ROOT, sha)
        # Bug: the export gives the module's whole cost to line 1, as if it was measured there.
        assert [(e['symbol'], e.get('line')) for e in profile['entries']] == [('<module>', None)], profile
        got = module(profile, path)
        assert got and 'wall or CPU time in this function' in got['text'], (path, got)


def check_rank():
    old = commit(CODE)
    check_limits(old)
    check_places(old)
    # Bug: selection drops late query loops or a profile changes membership instead of order.
    paths = [f'app/many{i}.py' for i in range(5)]
    many = {path: ''.join(f'def f{n}(cur, ids):\n{QUERY}\n\n' for n in range(6)) for path in paths}
    sha = commit({**many, 'app/a.py': CODE['app/a.py'] + '\n\nAFTER = 1\n'})
    coverage, items = pa.scan_candidates(ROOT, sha, 'demo', None, set(), {})
    loops = [c for c in items if c['path'] in paths]
    assert len(loops) == len({c['id'] for c in loops}) == 30 and coverage['quotaDropped'] == 0
    assert {(c['path'], c['symbol']) for c in loops} == {(p, f'f{n}') for p in paths for n in range(6)}
    last = doc(sha, {'path': paths[-1], 'symbol': 'f5', 'self': 480_000})
    promoted = ranked(sha, last)[0]
    assert promoted[0]['id'] == loops[-1]['id']
    assert {c['id'] for c in promoted} == {c['id'] for c in items}
    # Bug: a profile that expires while queued still changes the order.
    out = prepare(write('p.json', last), sha, NOW)[2]
    assert [c['id'] for c in candidates(sha, out, '2026-02-08T09:30:01Z')] == [c['id'] for c in candidates(sha)]

    cold = {'path': 'app/a.py', 'symbol': 'cold', 'self': 480_000}
    # Bugs: the cost of another commit promotes; a changed file, or a commit that Git does not have, counts as the same.
    context = ('context', '480 ms CPU in this function · 24% of profile · context only: from another commit with the same file')
    stale = ('stale', 'Profile is out of date')
    assert measured(sha, doc(old, load(480_000))) == context
    assert measured(sha, doc(old, cold), 'cold') == stale and measured(sha, doc('1' * 40, load(480_000))) == stale
    assert ranked(sha, doc(old, load(480_000)))[1] == 'it is from another commit'
    # Bug: a profile promotes one second after its seventh day, or a file with a later capture time never gets old.
    late = '2026-02-08T09:30:01Z'
    assert measured(sha, doc(sha, load(480_000)), now=NOW)[0] == 'hot'
    assert measured(sha, doc(sha, load(480_000)), now=late) == stale
    assert ranked(sha, doc(sha, load(480_000)), now=late)[1] == 'it is more than 7 days old'
    # Bug: a stack file, which names no commit, passes as a profile of the pinned one.
    write('s.folded', 'load (app/b.py:3) 500\n')
    captured('s.folded')
    rc, why, out = prepare('s.folded', sha)
    got = next(c for c in candidates(sha, out) if c['symbol'] == 'load')['measured']
    assert (rc, why, got['state']) == (0, 'its format names no commit', 'context'), (rc, why, got)


def check_refuse():
    sha = commit(CODE)
    outside = os.path.join(STATE, 'private-example')
    os.makedirs(outside)
    good = doc(sha, load(480_000))
    with open(os.path.join(outside, 'p.json'), 'w', encoding='utf-8') as f:
        json.dump(good, f)
    os.symlink(os.path.join(outside, 'p.json'), os.path.join(FOLDER, 'private-link.json'))
    os.symlink(outside, os.path.join(FOLDER, 'private-dir'))
    write('good.json', good)
    os.symlink('good.json', os.path.join(FOLDER, 'inside.json'))
    write('private-bad.json', '{"private": ')
    write('private-later.json', {**good, 'capturedAt': '2026-02-08T09:30:01Z'})
    write('private.prof', 'x')
    # Bug: a profile that is refused leaves an output that the scan reads, or its reason holds the name or a path.
    for name, want in (
            ('../private-example/p.json', 'not a path inside'), (os.path.join(outside, 'p.json'), 'not a path inside'),
            ('a/../good.json', 'not a path inside'), ('', 'not a path inside'), ('private-link.json', 'link to a file outside'),
            ('private-dir/p.json', 'link to a file outside'), ('private-none.json', 'No such file'),
            ('private-bad.json', 'not valid JSON'), ('private-later.json', 'in the future'), ('private.prof', 'is not a .json')):
        rc, why, out = prepare(name, sha)
        assert rc == 1 and want in why and not os.path.exists(out), (name, rc, why)
        assert 'private' not in why and STATE not in why and ROOT not in why, why
    pp.MAX_BYTES = 10
    rc, why, out = prepare('good.json', sha)
    assert rc == 1 and 'larger than' in why and not os.path.exists(out), why
    pp.MAX_BYTES = 64 * 1024 * 1024
    # A link to another file of the folder is no escape.
    assert prepare('inside.json', sha)[:2] == (0, '')
    # Bug: a file that becomes a link out of the folder after the check of its path is read.
    real = pp.os.path.realpath

    def swap(path, **kw):
        found = real(path, **kw)
        if path.endswith('good.json'):
            os.unlink(path)
            os.symlink(os.path.join(outside, 'p.json'), path)
        return found
    pp.os.path.realpath = swap
    try:
        rc, why, out = prepare('good.json', sha)
    finally:
        pp.os.path.realpath = real
    assert rc == 1 and 'cannot be read' in why and not os.path.exists(out), (rc, why)


def verify(sha, finding):
    old, text = sys.stdin, io.StringIO()
    sys.stdin = io.StringIO(json.dumps(finding))
    try:
        with contextlib.redirect_stdout(text):
            assert pa.main(['--verify-finding', finding['pairId'], '--repo', ROOT, '--sha', sha, '--project', 'demo']) == 0
    finally:
        sys.stdin = old
    return text.getvalue()


def check_verify():
    sha = commit(CODE)
    fixed = commit({'app/b.py': CODE['app/b.py'].replace(QUERY, "    cur.execute('SELECT v FROM t')\n")})
    static = candidates(sha)
    want = None
    hot = doc(sha, load(480_000))
    for name, content, state in (('absent', None, None), ('added', hot, 'hot'), ('changed', doc(sha, load(9)), 'measured'),
                                 ('expired', {**hot, 'capturedAt': '2025-02-01T09:30:00Z'}, 'stale'), ('deleted', None, None)):
        got = ranked(sha, content)[0] if content else candidates(sha)
        if name == 'deleted':
            os.unlink(os.path.join(FOLDER, 'p.json'))
        # Bug: a profile changes the ID of a pair, or anything else of the evidence that the scan gives.
        assert sorted((c['id'], c['evidenceFingerprint']) for c in got) == sorted((c['id'], c['evidenceFingerprint']) for c in static), name
        cand = next(c for c in got if c['symbol'] == 'load')
        assert cand.get('measured', {}).get('state') == state, (name, cand)
        finding = {'pairId': cand['id'], 'scanSha': sha, 'site': cand['site'], 'measured': cand.get('measured')}
        said = verify(sha, finding), verify(fixed, finding)
        want = want or said
        # Bug: the cost kept with a finding, or the profile itself, changes the result of a verification.
        assert said == want and 'Still present' in said[0] and 'Verified' in said[1], (name, said, want)


os.makedirs(FOLDER)
globals()[f'check_{MODE}']()
