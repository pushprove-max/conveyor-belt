# SPDX-License-Identifier: Apache-2.0
"""In-process checks of tools/perfprofile.py for conveyor/tests/perfprofile.test.sh: <mode> <checkout> <commit>."""
import datetime
import json
import marshal
import os
import sys

# Bug: the tool uses datetime.UTC, which Python before 3.11 does not have, so it does not start there.
vars(datetime).pop('UTC', None)
sys.path.insert(0, os.environ['PERFPROFILE_TOOLS'])
import perfprofile as pp

MODE, ROOT, SHA = sys.argv[1:]
PRIVATE = '/home/example/secret/other.py'


def write(name, content):
    file = os.path.join(os.environ['PERFPROFILE_OUT'], name)
    with open(file, 'wb') as f:
        f.write(content if isinstance(content, bytes) else
                (content if isinstance(content, str) else json.dumps(content)).encode())
    return file


def norm(name, content):
    return pp.normalize(write(name, content), ROOT, SHA)


def refused(name, content, want, read=pp.normalize):
    try:
        got = read(write(name, content), ROOT, SHA)
    except pp.ProfileError as exc:
        assert want in str(exc), f'{name}: wanted {want!r}, got {exc}'
        assert 'example' not in str(exc) and 'someone' not in str(exc), f'{name}: the error quotes the profile: {exc}'
        return
    raise AssertionError(f'{name}: accepted, wanted {want!r}: {got}')


def doc(*entries, **fields):
    return {'version': 1, 'commit': SHA, 'capturedAt': '2026-01-31T09:30:00Z', 'source': 'json', 'metric': 'wall_us',
            'total': 1000, 'entries': list(entries), **fields}


def v8(nodes, samples, deltas, start=1000, end=2000):
    return {'nodes': [{'id': n, 'callFrame': {'functionName': name, 'scriptId': '1', 'url': url, 'lineNumber': line,
                                             'columnNumber': 0}} for n, name, url, line in nodes],
            'samples': samples, 'timeDeltas': deltas, 'startTime': start, 'endTime': end}


def check_json():
    other = '1' * 40
    got = norm('perf-profile.json', doc(
        {'path': f'{ROOT}/src/work.py', 'symbol': 'run', 'line': 3, 'self': 300, 'calls': 2},
        {'path': 'src/work.py', 'symbol': 'Box.run', 'line': 3, 'self': 100, 'calls': 1},
        {'path': 'src/work.py', 'symbol': 'gone', 'line': 7, 'self': 50},
        {'path': 'src/new.py', 'self': 40},
        {'path': '../work.py', 'self': 30},
        commit=other))
    # Bugs: an untracked or outside file kept; one function under two names; a symbol kept that the commit does not
    # have; a total cut to the kept entries; a profile of another commit labelled with the commit it is matched with.
    assert got == doc({'path': 'src/work.py', 'symbol': 'Box.run', 'line': 3, 'self': 400, 'calls': 3},
                      {'path': 'src/work.py', 'line': 7, 'self': 50}, commit=other), got
    # Bug: a path through a link is matched by its text without `..`, or by what the link names now. The link can be
    # gone (None) or changed since the capture, so a file outside the checkout counts as the tracked src/work.py.
    outside = os.path.join(os.environ['PERFPROFILE_OUT'], 'outside')
    os.makedirs(outside)
    for target in (outside, None, f'{ROOT}/src'):
        if target:
            os.symlink(target, f'{ROOT}/link')
        got = norm('link.json', doc(
            {'path': 'link/../src/work.py', 'self': 1}, {'path': f'{ROOT}/link/../src/work.py', 'self': 2},
            {'path': f'file://{ROOT}/link/%2E%2E/src/work.py', 'self': 4}, {'path': 'link/work.py', 'self': 8},
            {'path': 'src/work.py\0', 'self': 16}, {'path': './src//work.py', 'self': 32}))
        assert got['entries'] == [{'path': 'src/work.py', 'self': 32}] and got['total'] == 1000, (target, got)
        if target:
            os.unlink(f'{ROOT}/link')


def check_v8():
    url = f'file://{ROOT}/src/app%20one.js?v=1'
    got = norm('a.cpuprofile', v8(
        [(1, '(root)', '', -1), (2, 'heavy', url, 0), (3, 'heavy', url, 0), (4, '(idle)', '', -1),
         (5, 'readFile', 'node:fs', 9), (6, 'other', f'file://{PRIVATE}', 4)],
        [2, 4, 3, 5, 6], [10, 100, 200, 300, 50]))
    # Bugs: a sample given the time before it (heavy 210 of 560); the last sample given no time; idle time in the CPU
    # total; the two nodes of one function kept apart; V8's lines, which count from 0, not moved to 1.
    assert (got['metric'], got['source'], got['total']) == ('cpu_us', 'cpuprofile', 790), got
    assert got['entries'] == [{'path': 'src/app one.js', 'symbol': 'heavy', 'line': 1, 'self': 400}], got


def check_folded():
    got = norm('a.folded', f'main (src/work.py:8);run ({ROOT}/src/work.py:3) 7\n'
                           'src/work.py:main;src/work.py:Box.run 5\n'
                           'run (src/work.py:3);main (src/work.py:8) 2\n'
                           f'main (src/work.py:8);steal ({PRIVATE}:3) 4\n'
                           'main (src/work.py:8);gone (src/work.py:3) 3\n'
                           'main (src/work.py:8);[libc.so] 1\n')
    # Bugs: samples given to a caller and not to the leaf; a leaf kept when its symbol is not in the file.
    assert (got['metric'], got['total']) == ('samples', 22), got
    assert got['entries'] == [
        {'path': 'src/work.py', 'symbol': 'Box.run', 'line': 3, 'self': 7},
        {'path': 'src/work.py', 'symbol': 'Box.run', 'self': 5},
        {'path': 'src/work.py', 'symbol': 'main', 'line': 8, 'self': 2}], got
    # Bug: two functions of one name count as one, so samples that can be of either get the symbol.
    got = norm('twins.folded', 'says (src/twins.py) 100\nsays (src/twins.py:9) 5\n')
    assert got['total'] == 105 and got['entries'] == [{'path': 'src/twins.py', 'symbol': 'says', 'line': 9, 'self': 5}], got


def check_limits():
    pp.MAX_ENTRIES, pp.MAX_STACK = 2, 3
    entry = {'path': 'src/work.py', 'self': 1}
    # Bug: a limit that is not checked, or that refuses a file exactly at it.
    assert len(norm('n.json', doc(entry, {**entry, 'line': 1}))['entries']) == 2
    refused('n.json', doc(entry, entry, entry), 'more than 2 entries')
    refused('n.cpuprofile', v8([(n, 'f', '', 0) for n in (1, 2, 3)], [1], [1]), 'more than 2 nodes')
    refused('n.cpuprofile', v8([(1, 'f', '', 0)], [1, 1, 1], [1, 1, 1]), 'more than 2 samples')
    # Bug: a tracked file over the audits' size limit is loaded before its size is checked.
    limit, read, asked = pp.auditcommon.MAX_BLOB_BYTES, pp.auditcommon.batch_read_blobs, []
    pp.auditcommon.batch_read_blobs = lambda root, oids: asked.extend(oids) or read(root, oids)
    size = os.path.getsize(f'{ROOT}/src/work.py')
    for pp.auditcommon.MAX_BLOB_BYTES, blobs in ((size, 1), (size - 1, 0)):
        asked.clear()
        got = norm('big.json', doc({**entry, 'symbol': 'main'}))['entries']
        assert len(asked) == blobs and got == [{**entry, **({'symbol': 'main'} if blobs else {})}], (asked, got)
    pp.auditcommon.MAX_BLOB_BYTES, pp.auditcommon.batch_read_blobs = limit, read
    # Bug: the newline that ends the last line counts as one more line.
    assert norm('n.folded', 'a 1\nb 1\n')['total'] == 2
    refused('n.folded', 'a 1\nb 1\nc 1\n', 'more than 2 lines')
    refused('n.prof', marshal.dumps({(f, 1, 'f'): (1, 1, 0.1, 0.1, {}) for f in 'abc'}), 'more than 2 functions', pp.export)
    assert norm('s.folded', 'a;b;src/work.py:main 1')['entries']
    refused('s.folded', 'a;b;c;src/work.py:main 1', 'more than 3 frames')
    # Brackets inside text are no nesting; an unknown key's value is.
    assert norm('d.json', doc(entry, note='\\"' + '[' * 99))['entries']
    refused('d.json', doc(entry).__repr__().replace("'", '"')[:-1] + ', "x": ' + '[' * 40 + ']' * 40 + '}', 'nests deeper')
    # Bug: the text of a string that a cut file leaves open is scanned as JSON, once more from each quote in it.
    refused('d.json', '{"a": "' + '[' * 99, 'not valid JSON')
    size = len(json.dumps(doc(entry)))
    pp.MAX_BYTES = size
    assert norm('b.json', doc(entry))['entries']
    pp.MAX_BYTES = size - 1
    refused('b.json', doc(entry), 'larger than')


def check_values():
    # Bug: a cost that is negative, not finite or not a number reaches the output, or stops the reader with a traceback.
    for bad in ('-1', 'NaN', 'Infinity', '1e999', '1' + '0' * 400, 'true', '"5"', 'null'):
        # Each edit names its key, because the commit hash in the text can hold the same digits.
        text = json.dumps(doc({'path': 'src/work.py', 'self': 77}))
        refused('v.json', text.replace('"self": 77', f'"self": {bad}'), 'self of entry 1')
        refused('v.json', text.replace('"total": 1000', f'"total": {bad}'), 'total')
        text = json.dumps(v8([(1, 'f', '', 0)], [1, 1], [5, 77]))
        refused('v.cpuprofile', text.replace('77', bad), 'time delta 2')
    refused('v.cpuprofile', v8([(1, 'f', '', 0)], [1], [2000]), 'after the last sample')
    refused('v.cpuprofile', v8([(1, 'f', '', 0)], [1, 1], [5]), 'differ in length')
    refused('v.cpuprofile', v8([(1, 'f', '', 0)], [9], [5]), 'names no node')
    for bad in ('-1', 'nan', 'inf', '1.5', ''):
        refused('v.folded', f'src/work.py:main {bad}', 'line 1 does not end')
    for bad in (-0.5, float('nan'), float('inf')):
        refused('v.prof', marshal.dumps({('src/work.py', 6, 'main'): (1, 1, bad, 1.0, {})}), 'own time', pp.export)
    refused('v.json', doc({'path': 'src/work.py', 'self': 1001}), 'less than the sum')
    refused('v.json', doc(commit='HEAD'), 'commit')
    refused('v.json', doc(total=0), 'no measured cost')
    # Bug: a time under half a microsecond is rounded to zero, in the entry and in the total.
    got = pp.export(write('ns.prof', marshal.dumps({('src/work.py', 6, 'main'): (1, 1, 4e-7, 1.0, {})})), ROOT, SHA)
    assert abs(got['total'] - 0.4) < 1e-9 and got['entries'][0]['self'] == got['total'], got
    refused('v.prof', b'not marshal', 'not a pstats file', pp.export)
    # Bug: normalize(), which an audit will call, unmarshals a pstats file.
    refused('v.prof', marshal.dumps({}), 'is not a .json')


def check_privacy():
    entry = {'path': f'{ROOT}/src/work.py', 'symbol': '/home/example', 'self': 5, 'argv': '--token example', 'stack': [PRIVATE]}
    node = v8([(1, 'example', PRIVATE, 0), (2, 'heavy', f'{ROOT}/src/app one.js', 0)], [1, 2], [1, 1])
    for got in (norm('p.json', doc(entry, {'path': PRIVATE, 'self': 1}, user='example', cwd=ROOT, command='run example')),
                norm('p.cpuprofile', {**node, 'title': 'example', 'args': [PRIVATE]}),
                norm('p.folded', f'x ({PRIVATE}:1);src/work.py:main 3\nx ({PRIVATE}:1) 2')):
        text = json.dumps(got)
        # Bug: an absolute path, a user name or a raw field of the capture is copied into the profile.
        assert 'example' not in text and ROOT not in text and len(got['entries']) == 1, got
        assert set(got) == set(doc()) and set(got['entries'][0]) <= {'path', 'symbol', 'line', 'self', 'calls'}, got
    # Bug: a path with an email address or a person's handle is kept because Git tracks the file.
    for named, kind in (('src/me@example.com.py', 'email'), ('src/@someone.py', 'it holds an email, a link or a handle')):
        for name, content in (('t.json', doc({'path': named, 'self': 1})), ('t.folded', f'main ({named}:8) 1'),
                              ('t.cpuprofile', v8([(1, 'main', f'file://{ROOT}/{named}', 5)], [1], [1]))):
            refused(name, content, f'fails the privacy check: {kind}')
    # Bug: a free-text source or metric carries a user name.
    refused('p.json', doc(entry, source='example'), 'source is not one of')
    refused('p.json', doc(entry, metric='example'), 'metric is not one of')


globals()[f'check_{MODE}']()
