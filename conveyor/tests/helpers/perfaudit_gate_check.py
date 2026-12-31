# SPDX-License-Identifier: Apache-2.0
"""In-process judge-gate and verify checks for conveyor/tests/perfaudit.test.sh: <judge | verify> <an empty folder>."""
import io
import json
import os
import subprocess
import sys

sys.path.insert(0, os.environ['PERFAUDIT_TOOLS'])
import perfaudit as pa

FETCH = '''def fetch(cur, ids, names):
    out = []
    for i in ids:
        out.append(cur.execute('SELECT v FROM t WHERE k = ?', (i,)))
    for n in names:
        out.append(cur.execute('SELECT w FROM u WHERE n = ?', (n,)))
    return out
'''
FIRST = "    for i in ids:\n        out.append(cur.execute('SELECT v FROM t WHERE k = ?', (i,)))\n"
SECOND = "    for n in names:\n        out.append(cur.execute('SELECT w FROM u WHERE n = ?', (n,)))\n"
BATCH = "    out.append(cur.execute('SELECT v FROM t WHERE k IN (SELECT k FROM want)'))\n"
LOOP_A = '    for i in a:\n        cur.execute("SELECT v FROM t WHERE k = ?", (i,))\n'
COUNT = '- Operation count: a test counts the {} by the code that does the work of `{}`: at most {} for {} with the fix, and more than {} without the fix'
OPERATION = {'db-n-plus-one': 'database calls', 'quadratic-lookup': 'linear lookup steps', 'late-limit': 'items loaded'}
SAME = '- Same result: a test compares all results and side effects of `{}`, with their types, order and errors, before and after the fix'


def git(repo, *args):
    return subprocess.run(['git', '-C', repo, *args], check=True, capture_output=True, text=True).stdout.strip()


def commit(repo, files):
    """Commit the files, a None one as deleted, and return the commit."""
    for path, text in files.items():
        full = os.path.join(repo, path)
        if text is None:
            if os.path.exists(full):
                os.unlink(full)
            continue
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'w', encoding='utf-8') as fh:
            fh.write(text)
    git(repo, 'add', '-A')
    git(repo, '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '--allow-empty', '-qm', 'change')
    return git(repo, 'rev-parse', 'HEAD')


def reply(cand, lines, done=None, drop=(), context=True, **fields):
    """A judge's FINDING and CARD for a candidate, with fields of the block replaced and labels dropped."""
    site, ctx = cand['site'], cand['context']
    count = COUNT.format(OPERATION[cand['detector']], f'{site["path"]}:{site["line"]}', 1, '100 items', 1)
    done = done or f'{count}\n{SAME.format(site["symbol"])}'
    block = {
        'RESOURCE': cand['resource'], 'KIND': cand['kind'], 'CONDITION': cand['condition'], 'FIX': cand['fix'],
        'AMPLIFIER': 'one query for each id', 'COMPLEXITY': 'O(n) queries -> O(1) query',
        'INVARIANT': 'rows keep their order', **fields,
    }
    out = [f'FINDING: {cand["id"]}', *(f'{k}: {v}' for k, v in block.items() if k not in drop)]
    for label, loc in (('SITE', site), ('CONTEXT', ctx if context else None)):
        if loc:
            quote = fields.get(f'{label} QUOTE') or '\n'.join(lines[loc['line'] - 1:loc['endLine']])
            out += [f'{label}: {loc["path"]}:{loc["line"]}-{loc["endLine"]} | {loc["symbol"]}', f'{label} QUOTE:', quote, 'END QUOTE']
    out = [ln for ln in out if not ln.startswith(('SITE QUOTE: ', 'CONTEXT QUOTE: '))]
    return '\n'.join([*out, 'END FINDING', 'CARD: Batch the query', f'FOR: {cand["id"]}', '## Cause', 'One query for each id.',
                      '## Design', 'Read all ids in one query.', '## Done when', done, 'END CARD', ''])


def check_judge(repo):
    one_line = 'def f(items, seen: list):\n    return [x for x in items if any(s == x for s in seen)]\n'
    long_call = "def many(cur, ids):\n    out = []\n    for i in ids:\n        out.append(cur.execute(\n            'SELECT v FROM t WHERE k = ?',\n            (i,)))\n    return out\n"
    sha = commit(repo, {'app/db.py': FETCH, 'app/one.py': one_line, 'app/many.py': long_call,
                        'app/q.sql': 'SELECT * FROM (SELECT id FROM t) s LIMIT 5;\n'})
    doc = pa.scan.scan_repo(repo, sha, 'demo')
    dossier, text = os.path.join(repo, '..', 'dossier.json'), os.path.join(repo, '..', 'reply.txt')
    with open(dossier, 'w', encoding='utf-8') as fh:
        json.dump(doc, fh)

    def judge(answer):
        with open(text, 'w', encoding='utf-8') as fh:
            fh.write(answer)
        return json.loads(pa.check_judge_output(repo, sha, dossier, text))

    def refused(answer, why):
        got = judge(answer)
        assert not got['findings'] and not got['cards'], (why, got)
        assert any(why in item['why'] for item in got['skipped']), (why, got['skipped'])
        return got

    cand = next(c for c in doc['candidates'] if c['path'] == 'app/db.py' and c['line'] == 4)
    lines = FETCH.split('\n')
    pid = cand['id']
    got = judge(reply(cand, lines))
    assert len(got['cards']) == 1 and not got['skipped'], got
    kept = got['findings'][0]
    assert (kept['pairId'], kept['resource'], kept['fix']) == (pid, 'Disk I/O', 'BATCH'), kept
    assert kept['invariant'] == 'rows keep their order' and kept['context']['startLine'] == 3, kept

    # Bug: a field outside the AuditSpec, or one that contradicts the scanner, reached the store.
    for change, why in (
        ({'RESOURCE': 'Network'}, 'RESOURCE "Network"'), ({'KIND': 'Lookup'}, 'KIND "Lookup" is not "Query loop"'),
        ({'CONDITION': 'Large input'}, 'CONDITION "Large input" is not'), ({'FIX': 'MEMOIZE'}, 'FIX "MEMOIZE"'),
        ({'COMPLEXITY': 'O(n)'}, 'COMPLEXITY must read'), ({'COMPLEXITY': 'O(n) -> O(n)'}, 'COMPLEXITY must read'),
        ({'SITE QUOTE': 'out.append(cur.execute(sql))'}, 'site quote does not match'),
        ({'CONTEXT QUOTE': 'for i in ids'}, 'context quote does not match'),
    ):
        refused(reply(cand, lines, **change), why)
    for label in ('RESOURCE', 'AMPLIFIER', 'COMPLEXITY', 'INVARIANT'):
        refused(reply(cand, lines, drop=(label,)), 'missing required field')
    refused(reply(cand, lines, context=False), 'CONTEXT is required')

    # Bug: a quote of the first line of a call over 3 lines left out the query and its arguments.
    many = next(c for c in doc['candidates'] if c['path'] == 'app/many.py')
    assert many['endLine'] == many['line'] + 2, many
    assert len(judge(reply(many, long_call.split('\n')))['findings']) == 1
    cut = {**many, 'site': {**many['site'], 'endLine': many['line']}}
    refused(reply(cut, long_call.split('\n')), 'SITE must quote all of app/many.py:4-6')

    # Bug: a card with no operation count, a measured time or no equivalence check was offered for filing.
    def counts(operation='database calls', at='app/db.py:4', limit=1, size='100 items', without=None):
        return COUNT.format(operation, at, limit, size, limit if without is None else without)

    count, same = counts(), SAME.format('fetch')
    for done in (f'{counts(limit=50)}.\n{same}', f'{count.replace("- Operation count:", "- **Operation count**:")}\n{same}',
                 f'{count}\n{same.replace("- Same result:", "- **Same result:**")}.'):
        got = judge(reply(cand, lines, done=done))
        assert len(got['cards']) == 1, (done, got)
    fixed = 'needs the bullet "Operation count: a test counts the database calls by'
    for done, why in (
        # Bug: a card could name work that the loop never does, so its check held with no fix.
        (f'- Operation count: writes <= 0 for 100 ids\n{same}', fixed),
        (f'{counts("database writes", limit=0)}\n{same}', fixed),
        (f'{counts(at="app/db.py:6")}\n{same}', fixed),
        (f'{counts(without=0)}\n{same}', fixed),
        (f'{counts(size="100 database versions")}\n{same}', fixed),
        (f'- Operation count: elapsed ms <= 5 for 100 ids\n{same}', fixed),
        (f'{count}\n- Operation count: elapsed ms <= 5 for 100 ids\n{same}', fixed),
        ('- It is faster', fixed),
        # Bug: a loop of one query for each id passed a limit of 100 queries for 100 ids, so the check held with no fix.
        (f'{counts(limit=100)}\n{same}', 'at most half the size'), (f'{counts(limit=51)}\n{same}', 'at most half the size'),
        (f'{counts(size="9 items")}\n{same}', 'a size of 10 or more'),
        # Bug: a card compared only the result that the fix does not change, or the results of another function.
        (f'{count}\n- Same result: a test compares the rows before and after the fix', 'Same result'),
        (f'{count}\n{SAME.format("other")}', 'Same result'), (count, 'Same result'),
        # Bug: a rate for each hour passed as a count, and equal row counts passed as an equal result.
        (f'- Operation count: queries per hour <= 5 for 100 ids\n{same}', fixed),
        (f'{count}\n- Same result: a test asserts that the old and new row counts are equal', 'Same result'),
    ):
        got = refused(reply(cand, lines, done=done), why)
        assert got['skipped'][0]['about'] == pid, got

    # Bug: a bullet with the placeholders of the dossier, or a number too long to read, stopped the check of the whole reply.
    for blank in (counts(limit='<limit>', size='<size> items'), counts(size=f'{"1" * 5000} items')):
        got = judge(reply(many, long_call.split('\n')) + reply(cand, lines, done=f'{blank}\n{same}').replace('CARD: ', 'CARD: Also '))
        assert [c['pairId'] for c in got['cards']] == [many['id']], got
        assert [item['about'] for item in got['skipped']] == [pid] and fixed in got['skipped'][0]['why'], got

    # Bug: a SITE quote with more lines than the site let a card count the work of another line.
    wide = {**cand, 'site': {**cand['site'], 'endLine': 5}}
    assert len(judge(reply(wide, lines))['cards']) == 1
    refused(reply(wide, lines, done=f'{counts(at="app/db.py:5")}\n{same}'), 'work of `app/db.py:4`')
    single = next(c for c in doc['candidates'] if c['path'] == 'app/one.py')
    early = {**single, 'site': {**single['site'], 'line': 1}}
    refused(reply(early, one_line.split('\n'), context=False), 'SITE must start at app/one.py:2')

    # Bug: a startup card with a limit of one load passed, which the code without the fix meets.
    startup = {'pairId': f'eager-startup:{"0" * 16}', 'site': {'path': 'app/db.py', 'symbol': 'fetch', 'startLine': 4, 'endLine': 4}}
    for limit, why in ((0, None), (1, 'limit of 0')):
        body = f'## Done when\n{counts("scans, loads or process starts for an unused option", limit=limit)}\n{same}\n'
        got = pa._card_miss(body, startup)
        assert got is None if why is None else why in (got or ''), (limit, got)

    # Bug: the gate refused the bullets that the dossier gives to the judge.
    _, listed = pa.scan_candidates(repo, sha, 'demo', None, frozenset(), None)
    assert {c['detector'] for c in listed} >= set(OPERATION), listed
    for c in listed:
        site = {'path': c['path'], 'symbol': c['symbol'], 'startLine': c['line'], 'endLine': c['endLine']}
        body = '\n'.join(['## Done when', *c['doneWhen']]).replace('<limit>', '1').replace('<size>', '100')
        assert pa._card_miss(body, {'pairId': c['id'], 'site': site}) is None, c

    # Bug: every one-line loop was refused, because its context is on the line of the site; and .sql was no source file.
    for path, source in (('app/one.py', one_line), ('app/q.sql', 'SELECT * FROM (SELECT id FROM t) s LIMIT 5;')):
        other = next(c for c in doc['candidates'] if c['path'] == path)
        got = judge(reply(other, source.split('\n'), context=False))
        assert len(got['findings']) == 1, (path, got)

    # Bug: a free-text SKIP hid a candidate from later scans.
    got = judge(f'SKIP: {pid} | BOUNDED | ids holds at most 5 items\n')
    assert got['skipped'][0]['skipCode'] == 'BOUNDED' and got['skipped'][0]['pairId'] == pid, got
    for line in (f'SKIP: {pid} | looks fine', f'SKIP: {pid} | HARMLESS | looks fine', f'SKIP: {pid} | BOUNDED |'):
        got = judge(line + '\n')
        assert len(got['skipped']) == 1 and 'pairId' not in got['skipped'][0], (line, got)


def check_verify(repo):
    twin = 'def twin(cur, a, b):\n' + LOOP_A * 2
    lists = 'def lists(cur, a, b):\n' + LOOP_A + LOOP_A.replace('in a:', 'in b:')
    script = 'work() {\n  for x in "${a[@]}"; do\n    jq . "$x"\n  done\n}\n'
    top = 'import db\ncur = db.cursor()\nfor i in db.ids():\n    cur.execute("SELECT z FROM t WHERE k = ?", (i,))\n'
    base = {'app/db.py': FETCH, 'app/twin.py': twin, 'app/lists.py': lists, 'app/s.sh': script, 'app/top.py': top}
    scan_sha = commit(repo, base)
    found = {}
    for c in pa.scan.scan_repo(repo, scan_sha, 'demo')['candidates']:
        found.setdefault(c['symbol'], []).append(c)
    first, second = sorted(found['fetch'], key=lambda c: c['line'])

    def verify(cand, stored=None, **files):
        """The status of the finding after a commit with the changed files; the next call starts from the base files."""
        changed = {path.replace('__', '.').replace('_', '/', 1): text for path, text in files.items()}
        head = commit(repo, changed) if changed else git(repo, 'rev-parse', 'HEAD')
        finding = {'pairId': cand['id'], 'scanSha': scan_sha, 'site': cand['site']} if stored is None else stored
        old = sys.stdin
        sys.stdin = io.StringIO(json.dumps(finding))
        try:
            got = json.loads(pa.verify_finding(repo, head, 'demo', cand['id'], cand['path']))
        finally:
            sys.stdin = old
        if changed:
            commit(repo, {**dict.fromkeys(changed), **base})
        assert got['sha'] == head, got
        return got['status'], got['reason']

    def expect(status, why, got):
        assert got[0] == status and why in got[1], (status, why, got)

    expect('Still present', 'still detected', verify(first))
    expect('Still present', 'still detected', verify(first, app_db__py='# moved down\n' + FETCH))
    expect('Still present', 'changed site', verify(first, app_db__py=FETCH.replace('SELECT v', 'SELECT v, k')))
    expect('Verified', 'no longer detected', verify(first, app_db__py=FETCH.replace(FIRST, BATCH).replace(SECOND, '')))
    # Bug: a fix of the first site gave its ID to the second, so the fixed one read as present and the other as fixed.
    fixed_first = FETCH.replace(FIRST, BATCH)
    expect('Verified', 'no longer detected', verify(first, app_db__py=fixed_first))
    expect('Still present', 'still detected', verify(second, app_db__py=fixed_first))
    twins = found['twin']
    # Bug: the site that is left took the ID of the fixed one, so the dismissal of the fixed one hid it.
    one_twin = '\n'.join(twin.split('\n')[:3]) + '\n'
    for cand, files in ((first, {'app/db.py': fixed_first}), (twins[0], {'app/twin.py': one_twin})):
        _, open_now = pa.scan_candidates(repo, commit(repo, files), 'demo', None, frozenset({cand['id']}), None)
        assert [c['path'] for c in open_now].count(cand['path']) == 1, (cand['path'], open_now)

    def shown_after(old_text, new_text, pick=slice(None), path='app/twin.py'):
        """The lines the next scan shows in a file after a dismissal of the picked sites in its old text."""
        was = pa.scan.scan_repo(repo, commit(repo, {**base, path: old_text}), 'demo')['candidates']
        handled = frozenset(c['id'] for c in [c for c in was if c['path'] == path][pick])
        assert handled, was
        _, now = pa.scan_candidates(repo, commit(repo, {path: new_text}), 'demo', None, handled, None)
        commit(repo, {path: base.get(path)})
        return [c['line'] for c in now if c['path'] == path]

    # Bug: a new copy above a dismissed loop took over the dismissal and was hidden.
    assert shown_after(one_twin, twin) == [3, 5]
    # Bug: the same with two copies before and after, when one went away and a new one came above.
    head = 'def twin(cur, a, b):\n'
    assert shown_after(head + LOOP_A + '    a = b\n' + LOOP_A, head + LOOP_A + '    a = cut(a)\n' + LOOP_A, slice(1)) == [3, 6]
    assert shown_after(twin, twin + LOOP_A) == [3, 5, 7]
    # Bug: a dismissal of one of two copies did not hold while the file stayed the same.
    assert shown_after(twin, twin, slice(1)) == [5]
    # Bug: after a swap of two blocks that look the same, the loop on the replica took over the dismissal of the primary one.
    blocks = [f'    cur = {name}.cursor()\n{LOOP_A}' for name in ('primary', 'replica')]
    swap_head = 'def twin(primary, replica, a):\n'
    assert shown_after(swap_head + ''.join(blocks), swap_head + ''.join(blocks[::-1]), slice(1)) == [4, 7]
    # Bug: a comment gave a dismissed site a new ID, so it came back. The two loops of twin need the same text of the file too.
    noted = LOOP_A.replace('a:\n', 'a:  # each id\n        # one row\n').replace('(i,))\n', '(i,))  # by key\n')
    assert shown_after(one_twin, head + noted) == []
    assert shown_after(twin, head + noted + LOOP_A, slice(1)) == [6]
    ts = "function f(db, ids) {\n  for (const i of ids) {\n    db.prepare('SELECT v FROM t WHERE k = ?').get(i);\n  }\n}\n"
    ts_noted = ts.replace('ids) {\n  for', 'ids) {\n  // each\n  for').replace('get(i);', 'get(/* the id */ i /* key */); // one row')
    assert shown_after(ts, ts_noted, path='app/f.ts') == []
    assert shown_after(script, script.replace('jq . "$x"', 'jq . "$x" # one'), path='app/s.sh') == []
    sql = "SELECT * FROM (SELECT id FROM t WHERE k = '--a') s LIMIT 5;\n"
    assert shown_after(sql, sql.replace(';', '; -- the first rows'), path='app/q.sql') == []
    # Bug: a string that looks like a comment was cut, so a changed query kept the dismissal of the old one.
    assert shown_after(one_twin.replace('= ?', "= ? AND c = ' #a'"), one_twin.replace('= ?', "= ? AND c = ' #b'")) == [3]
    assert shown_after(script, script.replace('"$x"', '"$x.json"'), path='app/s.sh') == [3]
    assert shown_after(sql, sql.replace('--a', '--b'), path='app/q.sql') == [1]
    # Bug: four dismissed loops used up the limit of a file, so the fifth one never got to the judge.
    five = head + ''.join(LOOP_A.replace('SELECT v', f'SELECT v{n}') for n in range(5))
    assert shown_after(five, five) == [11]
    # Bug: an edit above the sites gave them new IDs, so a dismissed one came back.
    _, open_now = pa.scan_candidates(repo, commit(repo, {**base, 'app/db.py': '# moved down\n' + FETCH}), 'demo', None, frozenset({first['id']}), None)
    assert [c['id'] for c in open_now if c['path'] == 'app/db.py'] == [second['id']], open_now
    commit(repo, base)
    # Bug: a fix of one of two loops with the same query hid that the scan still finds the other by its own ID.
    loop_a, loop_b = sorted(found['lists'], key=lambda c: c['line'])
    batched = lists.replace(LOOP_A, '    cur.executemany("SELECT v FROM t WHERE k = ?", a)\n')
    expect('Still present', 'still detected', verify(loop_b, app_lists__py=batched))
    expect('Verified', 'no longer detected', verify(loop_a, app_lists__py=batched))
    # Bug: a swap of the two inputs gave the loop that is left the ID of the fixed one, so the finding read as fixed.
    renamed = batched.replace('cur, a, b', 'cur, b, a')
    expect('Could not verify', 'the parameters or decorators of lists changed', verify(loop_a, app_lists__py=renamed))
    swapped = batched.replace('    cur.executemany', '    a, b = b, a\n    cur.executemany')
    expect('Could not verify', 'can have its input', verify(loop_a, app_lists__py=swapped))
    # Bug: one fix of two sites with the same text verified both.
    expect('Could not verify', '1 of 2 sites', verify(twins[0], app_twin__py=one_twin))
    expect('Could not verify', 'can be the one', verify(first, app_db__py=FETCH.replace(SECOND, '').replace('SELECT v', 'SELECT v, k')))
    # Bug: code that moved, went away or did not parse read as fixed.
    moved = 'def fetch(cur, ids, names):\n    return helper(cur, ids)\n\n' + FETCH.replace('def fetch', 'def helper').replace('SELECT v', 'SELECT v, k')
    expect('Could not verify', 'can have moved', verify(first, app_db__py=moved))
    empty = 'def fetch(cur, ids, names):\n    return []\n'
    expect('Could not verify', 'can have moved', verify(first, app_db__py=empty, app_new__py=FETCH.replace('fetch', 'load')))
    # Bug: a loop that moved to another file and changed its query on the way read as fixed.
    helper = 'def load(cur, ids, out):\n' + FIRST.replace('SELECT v', 'SELECT v, k')
    calls_helper = 'from app.new import load\n' + FETCH.replace(FIRST, '    load(cur, ids, out)\n')
    expect('Could not verify', 'can have moved to app/new.py', verify(first, app_db__py=calls_helper, app_new__py=helper))
    expect('Could not verify', 'moved to a file with a parse error', verify(first, app_db__py=fixed_first, app_new__py=helper + '(\n'))
    # Bug: a caller that gave its loop to a function with the same loop read as fixed, because no site was new.
    call = 'from app.{2} import {0}\n' + FETCH.replace(FIRST, '    out.append({1})\n')
    direct = call.format('lists', 'lists(cur, ids, [])', 'lists')
    expect('Could not verify', 'to lists in app/lists.py', verify(first, app_db__py=direct))
    renamed = call.format('lists as run', 'run(cur, ids, [])', 'lists')
    expect('Could not verify', 'to lists in app/lists.py', verify(first, app_db__py=renamed))
    wrap = 'from app.lists import lists\ndef wrap(cur, x):\n    return lists(cur, x, [])\n'
    expect('Could not verify', 'to lists in app/lists.py', verify(first, app_db__py=call.format('wrap', 'wrap(cur, ids)', 'wrap'), app_wrap__py=wrap))
    # No import says which function wrap() is.
    expect('Could not verify', 'cannot follow the call wrap()', verify(first, app_db__py=FETCH.replace(FIRST, '    wrap(cur, ids)\n')))
    # Bug: a loop that calls a function with the query for each id read as fixed, because the function has no loop.
    one = "def one(cur, i):\n    return cur.execute('SELECT v FROM t WHERE k = ?', (i,))\n"
    each = call.format('one', 'one(cur, i) for i in ids', 'one')
    expect('Could not verify', 'to one in app/one.py', verify(first, app_db__py=each, app_one__py=one))
    batch = "def many(cur, ids):\n    return cur.executemany('SELECT v FROM t WHERE k = ?', ids)\n"
    expect('Verified', 'no longer detected', verify(first, app_db__py=call.format('many', 'many(cur, ids)', 'one'), app_one__py=batch))
    # Bug: a call matched a function by its name alone, in a file that its import does not name.
    for name, args, path, text in (('wrap', '(cur, ids)', 'app_wrap__py', wrap), ('one', '(cur, i) for i in ids', 'app_one__py', one),
                                   ('many', '(cur, ids)', 'app_one__py', batch)):
        expect('Could not verify', f'cannot follow the call {name}()',
               verify(first, app_db__py=call.format(name, name + args, 'lists'), **{path: text}))
    # Bug: a loop that makes the same call through another name read as fixed.
    query = "('SELECT v FROM t WHERE k = ?', (i,))"
    by_name = FIRST.replace('cur.execute', 'query')
    wrapped = f'    query = lambda i: cur.execute{query}\n'
    for new in ('    query = cur.execute\n' + by_name, "    query = getattr(cur, 'execute')\n" + by_name,
                wrapped + by_name.replace(query, '(i)'), '    out += map(cur.execute, queries(ids))\n',
                # The loop word is on the line after the call, in round and in curly brackets.
                wrapped + '    out.extend(\n        query(i)\n        for i in ids)\n',
                '    found = {\n        one(cur, i)\n        for i in ids}\n',
                # Another object with the same method, and a batch that the check cannot tell from a loop.
                '    c = cur\n' + FIRST.replace('cur.execute', 'c.runner'),
                "    run = cur.executemany\n    run('SELECT v FROM t WHERE k = ?', ids)\n",
                '    out.append(sorted(ids, key=cur.execute))\n'):
        expect('Could not verify', 'the same work can still run', verify(first, app_db__py=FETCH.replace(FIRST, new)))
    expect('Could not verify', 'cannot follow the call query()',
           verify(first, app_db__py='from app.q import query\n' + FETCH.replace(FIRST, by_name), app_q__py='query = conn.execute\n'))
    # Bug: a caller that now runs the loop, with one ID for each call, read as a fix.
    expect('Could not verify', 'a caller can do the same work',
           verify(first, app_db__py=FETCH.replace('ids, names', 'i, names').replace(FIRST, f'    out.append(cur.execute{query})\n')
                  .replace(SECOND, '')))
    # The usual fix: one query, then a loop over its rows that only fills a new list.
    rows = "    rows = cur.execute('SELECT v FROM t WHERE k IN (SELECT k FROM want)').fetchall()\n    for row in rows:\n        out.append(row)\n"
    expect('Verified', 'no longer detected', verify(first, app_db__py=FETCH.replace(FIRST, rows)))
    inner = 'def many(cur, ids, out):\n    query = cur.execute\n' + by_name
    expect('Could not verify', 'to many in app/many.py',
           verify(first, app_db__py='from app.many import many\n' + FETCH.replace(FIRST, '    many(cur, ids, out)\n'), app_many__py=inner))
    # Bug: a call that was there before the fix took over the loop, and read as fixed because no name was new.
    def held(files, after, status='Could not verify', why='to lists in app/lists.py'):
        """Scan the files, then change some of them, and judge the first query loop of fetch()."""
        nonlocal scan_sha
        base_sha, scan_sha = scan_sha, commit(repo, files)
        cand = min((c for c in pa.scan.scan_repo(repo, scan_sha, 'demo')['candidates'] if c['symbol'] == 'fetch'), key=lambda c: c['line'])
        got = verify(cand, **after)
        commit(repo, {**dict.fromkeys(files), **base})
        scan_sha = base_sha
        expect(status, why, got)

    # Bug: a loop that moved to a file with a parse error read as fixed, because the commit repaired another broken file.
    broken, unseen = {'app/broken.py': 'def x(:\n'}, 'parse error: app/new.py'
    held(broken, {'app_db__py': fixed_first, 'app_broken__py': 'x = 1\n', 'app_new__py': helper + '(\n'}, why=unseen)
    # Bug: the same when the loop moved into a file that was broken in both scans.
    held({'app/new.py': 'def x(:\n'}, {'app_db__py': fixed_first, 'app_new__py': helper + '(\n'}, why=unseen)
    # Bug: a broken file that the commit did not touch blocked the proof of each fix.
    held(broken, {'app_db__py': fixed_first}, 'Verified', 'no longer detected')

    use ='from app.lists import lists\n' + FETCH.replace(SECOND, '').replace(FIRST, '    x = []\n{}' + FIRST)
    fixed_use = use.replace(FIRST, '')
    for old_call, new_call in (
        ('    lists(cur, [], [])\n', '    lists(cur, ids, [])\n'),
        ('    lists(\n        cur,\n        [],\n        [])\n', '    lists(\n        cur,\n        ids,\n        [])\n'),
    ):
        held({'app/db.py': use.format(old_call)}, {'app_db__py': fixed_use.format(new_call)})
    # The call itself does not change here: the value it uses does, through a second name in the last case.
    for call in ('    lists(cur, x, [])\n', '    y = x\n    lists(\n        cur,\n        y,\n        [])\n'):
        held({'app/db.py': use.format(call)}, {'app_db__py': fixed_use.format(call).replace('x = []', 'x = ids')})
        held({'app/db.py': use.format(call)}, {'app_db__py': fixed_use.format('    x.extend(ids)\n' + call)})
    # Here only the function that it calls changes.
    prep = 'from app.lists import lists\ndef prep(cur, todo):\n    return {}\n'
    use, fixed_use = ('from app.prep import prep\n' + text for text in (use, fixed_use))
    held({'app/db.py': use.format('    prep(cur, x)\n'), 'app/prep.py': prep.format('todo')},
         {'app_db__py': fixed_use.format('    prep(cur, x)\n'), 'app_prep__py': prep.format('lists(cur, todo, [])')})
    # Bug: a call that the fix does not reach kept a fixed finding from Verified.
    other = '    lists(cur, names, [])\n'
    held({'app/db.py': use.format(other)}, {'app_db__py': fixed_use.format(other).replace('    return', BATCH + '    return')},
         'Verified', 'no longer detected')
    # A shell call has its input in quotes.
    runs = 'each() {\n  for x in "$@"; do\n    jq . "$x"\n  done\n}\nfetch() {\n  each "${b[@]}"\n  for x in "${a[@]}"; do\n    jq . "$x"\n  done\n}\n'
    gone = runs.replace('  for x in "${a[@]}"; do\n    jq . "$x"\n  done\n', '')
    for new_call in ('each "${a[@]}"', 'out="$(each "${a[@]}")"'):
        held({'app/run.sh': runs, 'app/db.py': None}, {'app_run__sh': gone.replace('each "${b[@]}"', new_call)}, why='to each in app/run.sh')
    # Bug: outside Python, where there is no syntax tree, a loop over another name for the same call read as fixed.
    api = "function fetch(db, ids) {\n  const out = [];\n  for (const i of ids) {\n    out.push(db.prepare('SELECT v FROM t WHERE k = ?').get(i));\n  }\n  return out;\n}\n"
    top_line, end = api.split('  for')[0], '  return out;\n}\n'
    each = '  const query = db.one;\n  for (const i of ids) {\n    out.push(query(i));\n  }\n'
    held({'app/api.ts': api, 'app/db.py': None}, {'app_api__ts': top_line + each + end}, why='cannot follow the call query()')
    at_once = "  const rows = db.prepare('SELECT v FROM t WHERE k IN (SELECT k FROM want)').get();\n  for (const r of rows) {\n    out.push(r);\n  }\n"
    held({'app/api.ts': api, 'app/db.py': None}, {'app_api__ts': top_line + at_once + end}, 'Verified', 'no longer detected')
    # Bug: TypeScript with a syntax error read as fixed, because only Python files were parsed.
    d1 = "export async function fetch(db: any, ids: string[]) {\n  for (const id of ids) {\n    await db.prepare('SELECT v FROM t WHERE k = ?').get(id);\n  }\n}\n"
    d1_head = d1.split('  for')[0]
    for body, line in (('  const result = ;\n}\n', 2), ('  const result = [1, 2;\n}\n', 2), ('  return 1;\n}\nconst a = 1 +\n', 4), ('  return 1;\n}\nif (a) {\n', 4)):
        held({'app/d.ts': d1, 'app/db.py': None}, {'app_d__ts': d1_head + body}, why=f'app/d.ts has a parse error at line {line}')
    # Bug: valid code read as a syntax error, for a bracket or an operator in a regex, a template, a lifetime or a glob.
    for lang, text in (
        ('typescript', "import * as p from 'p';\nconst r = /[(=]/g, s = t.replace(/\\/=;/, `${a}(=`);\nlet n = 1; n++; type M = Map<string, A[]>;\nconst u = v!, w = a / b, x = (c) / (d);\n"),
        ('go', 'func f(ch <-chan int, xs ...int) { g(xs...); n--; s := xs[1:]; c := \'(\' }\n'),
        ('rust', "use a::*;\nfn f<'a>(x: &'a str) -> Vec<&'a str> { let c = '('; let y = g()?; h(&y[1..]); v.iter().map(|q| q * 2) }\n"),
    ):
        sf = pa.auditcommon.ScannedFile('app/x', lang, text, tuple(text.splitlines()), True)
        assert pa.syntax_miss(sf) is None, (lang, pa.syntax_miss(sf))
    # Bug: a lone operator in a Rust macro (a repetition, a token to match, an argument) read as a syntax error, so no
    # finding in the file could get a verdict. An operator with no value outside the macros is still an error.
    macros = ('macro_rules! ids { ($($x:expr),*) => { vec![$($x),*] }; ($($x:tt)+) => { 1 }; }\n'
              'macro_rules! op { (+) => { 2 }; }\nfn two() -> i32 { op!(+) }\n')
    rs_head, rs_end = macros + 'fn fetch(conn: &Conn, ids: &[i64]) {\n', '}\n'
    rs_loop = '    for id in ids {\n        conn.execute("SELECT v FROM t WHERE k = ?", id);\n    }\n'
    rs = {'app/m.rs': rs_head + rs_loop + rs_end, 'app/db.py': None}
    held(rs, {'app_m__rs': rs_head + '    conn.execute("SELECT v FROM t", ids);\n' + rs_end}, 'Verified', 'no longer detected')
    held(rs, {'app_m__rs': rs['app/m.rs'] + 'fn one() {}\n'}, 'Still present', '')
    held(rs, {'app_m__rs': rs_head + '    let a = 1 +;\n' + rs_end}, why='app/m.rs has a parse error at line 5')
    # Bug: a lookup in the same list through a second name read as fixed.
    look = 'def fetch(ids):\n    seen = []\n    for i in ids:\n        if i in seen:\n            continue\n        seen.append(i)\n    return seen\n'
    held({'app/db.py': look}, {'app_db__py': look.replace('    for', '    s = seen\n    for').replace('in seen:', 'in s:')}, why='has a lookup in a loop')
    # Bug: a module-level loop read as fixed when its file no longer parsed.
    module = found['<module>'][0]
    expect('Could not verify', 'parse error', verify(module, app_top__py=top + '(\n'))
    expect('Verified', 'no longer detected', verify(module, app_top__py='import db\n'))
    expect('Could not verify', 'missing or renamed', verify(first, app_db__py='X = 1\n'))
    expect('Could not verify', 'parse error', verify(first, app_db__py='def fetch(:\n'))
    expect('Could not verify', 'deleted or moved', verify(first, app_db__py=None))
    expect('Could not verify', 'skipped', verify(first, app_db__py='# @generated\n' + empty))
    shell = found['work'][0]
    expect('Verified', 'no longer detected', verify(shell, app_s__sh='work() {\n  jq . "${a[@]}"\n}\n'))
    expect('Could not verify', 'missing or renamed', verify(shell, app_s__sh='other() {\n  jq . "${a[@]}"\n}\n'))
    # Bug: a finding that the scan commit does not prove was cleared.
    whole = {'pairId': first['id'], 'scanSha': scan_sha, 'site': first['site']}
    expect('Could not verify', 'missing scanSha', verify(first, stored={**whole, 'scanSha': None}))
    expect('Could not verify', 'does not match the scan', verify(first, stored={**whole, 'site': {**first['site'], 'symbol': 'x'}}))
    expect('Could not verify', 'mismatched', verify(first, stored={**whole, 'pairId': second['id']}))
    ghost = {**first, 'id': 'db-n-plus-one:' + '0' * 16}
    expect('Could not verify', 'not reproducible', verify(ghost))


if __name__ == '__main__':
    folder = os.path.join(sys.argv[2], 'repo')
    os.makedirs(folder)
    git(folder, 'init', '-q')
    {'judge': check_judge, 'verify': check_verify}[sys.argv[1]](folder)
