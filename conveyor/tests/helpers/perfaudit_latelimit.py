# SPDX-License-Identifier: Apache-2.0
"""The late-limit checks of perfaudit_check.py, which gives them its scan_files and hits."""
from pathlib import Path

BOARD_STATUS = '.claude/dashboard/terminal-status.js'


def check_late_limit(scan_files, hits):
    board_status = (Path(__file__).resolve().parents[3] / BOARD_STATUS).read_text(encoding='utf-8')
    res = scan_files({
        'app/caps.py': "SCAN_CANDIDATES = 60\n",
        'app/l.py': """
import itertools
from caps import SCAN_CANDIDATES
KEEP, WEEKLY_TOP = 5, 500
def bad_named_cap(items):
    return sorted(items)[:WEEKLY_TOP]
def bad_imported_cap(items):
    return sorted(items)[:SCAN_CANDIDATES]
def good_unknown_end(items, WEEKLY_TOP):
    return sorted(items)[:WEEKLY_TOP]
def bad_slice(items):
    return sorted(items)[:5]
def bad_len(items):
    return len([x for x in items if x > 0])
def bad_var(stream):
    rows = list(stream)
    return rows[0]
def good_gen(items):
    return sum(1 for x in items if x > 0)
def good_islice(stream):
    return list(itertools.islice(stream, 5))
def good_whole(stream):
    rows = list(stream)
    use(rows)
    return rows[0]
""",
        'app/l.ts': """
export function badJs(items: number[]) {
  return items.filter(x => x > 0).slice(0, 10);
}
export function badNamedTail(items: number[]) {
  return items.filter(x => x > 0).slice(-UNREAD_KEPT);
}
export function goodJs(items: number[]) {
  return items.find(x => x > 0);
}
export function goodInnerIndex(items: string[]) {
  return items.map(x => { const k = x.split('=')[0]; return k; });
}
export async function goodAll(jobs: any[]) {
  return (await Promise.all(jobs))[0];
}
""",
        'app/l.go': """
package app
func badGo() string {
  rows := loadAll()
  return rows[0]
}
func goodGoWhole() string {
  rows := loadAll()
  use(rows)
  return rows[0]
}
""",
        'app/l.rs': """
fn bad_rs(iter: impl Iterator<Item = i32>) -> Option<i32> {
  let items: Vec<_> = iter.collect();
  items.first().copied()
}
fn good_rs(iter: impl Iterator<Item = i32>) -> Option<i32> {
  iter.take(1).next()
}
""",
        'app/l.sql': """
SELECT * FROM (SELECT id, ts FROM events ORDER BY ts DESC) s LIMIT 10;
SELECT * FROM events;
SELECT * FROM (SELECT id, ts FROM events ORDER BY ts DESC LIMIT 10) s LIMIT 10;
""",
        # Bug: a cut of a stored array was reported although the only write already cuts the array to the same limit.
        'app/stored.js': STORED,
        # Bug it catches: the late-limit report on readAckedDone in the Board's own file, whose only write cuts the array.
        BOARD_STATUS: board_status,
        # Bug it catches: a write that does not cut, or cuts to another limit, taken as proof that the array is small.
        'app/uncut.js': STORED.replace('[...acked].slice(-DONE_MAX)', '[...acked]'),
        'app/othercut.js': STORED.replace('[...acked].slice(-DONE_MAX)', '[...acked].slice(-9000)'),
    })
    assert {c['symbol'] for c in hits(res, 'late-limit', 'app/l.py')} == {
        'bad_slice', 'bad_len', 'bad_var', 'bad_named_cap', 'bad_imported_cap'}, res
    assert {c['symbol'] for c in hits(res, 'late-limit', 'app/l.ts')} == {'badJs', 'badNamedTail'}, res
    assert {c['symbol'] for c in hits(res, 'late-limit', 'app/l.go')} == {'badGo'}, res
    assert {c['symbol'] for c in hits(res, 'late-limit', 'app/l.rs')} == {'bad_rs'}, res
    assert len(hits(res, 'late-limit', 'app/l.sql')) == 1, res
    assert not hits(res, 'late-limit', 'app/stored.js'), res
    assert 'function readAckedDone()' in board_status, f'{BOARD_STATUS} no longer has readAckedDone: point this case at its new place'
    assert not hits(res, 'late-limit', BOARD_STATUS), res
    for path in ('app/uncut.js', 'app/othercut.js'):
        assert {c['symbol'] for c in hits(res, 'late-limit', path)} == {'readAcked', 'readInTwoSteps'}, (path, res)
    assert all(c['resource'] == 'RAM' and c['fix'] == 'LIMIT-EARLY' for c in hits(res, 'late-limit'))


# The shape of .claude/dashboard/terminal-status.js: the read and the only write of one browser store.
STORED = """
(() => {
  const DONE_KEY = 'unread-done';
  const DONE_MAX = 200;
  let acked = readAcked();

  function readAcked() {
    try {
      const raw = window.localStorage.getItem(DONE_KEY);
      if (!raw) return new Set();
      const arr = JSON.parse(raw);
      return Array.isArray(arr) ? new Set(arr.filter(v => typeof v === 'string' && v).slice(-DONE_MAX)) : new Set();
    } catch {
      return new Set();
    }
  }

  function readInTwoSteps() {
    const arr = JSON.parse(localStorage.getItem(DONE_KEY) || '[]');
    const kept = arr.filter(v => v);
    return kept.slice(-DONE_MAX);
  }

  function writeAcked() {
    try {
      const list = [...acked].slice(-DONE_MAX);
      acked = new Set(list);
      window.localStorage.setItem(DONE_KEY, JSON.stringify(list));
    } catch { /* Private storage can be unavailable. */ }
  }
})();
"""
