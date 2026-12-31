# SPDX-License-Identifier: Apache-2.0
"""In-process detector checks for conveyor/tests/perfaudit.test.sh."""
import ast
import os
import sys

sys.path.insert(0, os.environ['PERFAUDIT_TOOLS'])
import auditcommon
import perfaudit_scan as ps
from perfaudit_latelimit import check_late_limit

# Warm Python 3.14's lazy _ast_unparse import before enabling the scan audit hook.
ast.unparse(ast.parse('0'))

# Block host reads, directory walks, network connects, and process spawns during scan().
_AUDIT_BLOCKED = frozenset({
    'open', 'os.listdir', 'os.scandir', 'os.stat', 'os.popen', 'os.system',
    'os.posix_spawn', 'os.fork', 'os.exec', 'subprocess.Popen', 'socket.connect',
})
_audit_active = False


def _audit_hook(ev, args):
    if _audit_active and ev in _AUDIT_BLOCKED:
        raise AssertionError(f'forbidden host/process operation during scan: {ev} {args}')


sys.addaudithook(_audit_hook)


def scan_files(mapping, area=None, unbounded=True):
    global _audit_active
    files = [
        auditcommon.ScannedFile(
            path,
            auditcommon.detect_lang(path, text, extra_exts=ps.EXTRA_EXTS),
            text,
            tuple(text.splitlines()),
            not auditcommon.is_non_prod_path(path),
        )
        for path, text in mapping.items()
    ]
    _audit_active = True
    try:
        return ps.scan(files, 'demo', area=area, unbounded=unbounded)
    finally:
        _audit_active = False


def hits(res, det, path=None):
    return [c for c in res['candidates'] if c['detector'] == det and (path is None or c['path'] == path)]


def check_pinned(repo, sha):
    """Run scan_repo() on the t_perfpinned repo and check which blobs it reads and which files the detectors run on."""
    entries = {path: oid for _, _, oid, _, path in auditcommon.list_tree(repo, sha, None)}
    read, scanned = [], []
    real_read, real_scan = auditcommon.batch_read_blobs, ps._scan_python

    def reading(root, oids):
        read.extend(oids)
        return real_read(root, oids)

    def scanning(sf, *args):
        scanned.append(sf.path)
        return real_scan(sf, *args)

    auditcommon.batch_read_blobs, ps._scan_python = reading, scanning
    try:
        doc = ps.scan_repo(repo, sha, 'demo', area='app')
    finally:
        auditcommon.batch_read_blobs, ps._scan_python = real_read, real_scan
    # Bug: the loader read docs and tests and dropped them later.
    assert {p for p, oid in entries.items() if oid in read} == {
        'app/bad.py', 'app/clean.py', 'app/unlinked.py', 'shared/enums.py', 'shared/bad.py'}, read
    assert doc['skipped']['nonProduction'] == 2, doc
    # Bug: detectors ran outside the area and their findings were dropped later.
    assert sorted(scanned) == ['app/bad.py', 'app/clean.py', 'app/unlinked.py'], scanned
    assert doc['scannedFiles'] == 3, doc


def main(mode, *args):
    if mode == 'pinned':
        check_pinned(*args)

    elif mode == 'quadratic':
        res = scan_files({
            'shared/enums.py': "ROLES = ('admin', 'user', 'guest')\n",
            # Another file's names must not hide the findings on the same names below.
            'shared/state.py': "seen = []\nother = {}\npool = set()\n",
            # Only an import that leads to the file that defines a bound links the bound to the code.
            'shared/__init__.py': "from .enums import ROLES\n",
            'app/links.py': """
from shared import ROLES as NAMES
import shared.enums as enums
def good_reexport(items):
    for x in items:
        if any(r == x for r in NAMES):
            pass
def good_module(items, other: list):
    for r in enums.ROLES:
        if r in other:
            pass
""",
            'app/unlinked.py': """
from elsewhere import ROLES
def bad_other_module(items):
    for x in items:
        if any(r == x for r in ROLES):
            pass
""",
            'web/modes.ts': "export const MODES = ['a', 'b'];\n",
            # Bug: the shared import resolver did not find a folder's index.jsx.
            'web/ui/index.jsx': "export const SIZES = ['s', 'm'];\n",
            # Bug: './modes/' names the folder, but the resolver took the file beside it and lost the fixed enum.
            'dir/modes.js': "export const MODES = loadModes();\n",
            'dir/modes/index.js': "export const MODES = ['fast', 'slow'];\n",
            'dir/modes/own.cjs': "const { MODES } = require('.');\nfunction goodDot(items) { return items.map(x => MODES.includes(x)); }\n",
            'dir/check.cjs': "const { MODES } = require('./modes/');\nfunction goodSlash(items) { return items.map(x => MODES.includes(x)); }\n",
            'dir/file.cjs': "const { MODES } = require('./modes');\nfunction badFile(items) { return items.map(x => MODES.includes(x)); }\n",
            'web/links.ts': """
import { MODES as M } from './modes';
import * as modes from './modes.js';
import { SIZES } from './ui';
export function goodFolder(items: string[]) { return items.map(x => SIZES.includes(x)); }
export function goodAlias(items: string[]) { return items.map(x => M.includes(x)); }
export function goodModule(items: string[]) { return items.map(x => modes.MODES.includes(x)); }
""",
            'web/unlinked.ts': "export function badUnlinked(items: string[], cfg: any) { return items.map(x => cfg.MODES.includes(x)); }\n",
            'src/lib.rs': "pub const KINDS: &[&str] = &[\"a\", \"b\"];\n",
            'src/linked.rs': "use crate::KINDS;\nfn good_linked(items: &[&str]) { for x in items { KINDS.contains(x); } }\n",
            'src/unlinked.rs': "fn bad_unlinked(items: &[&str]) { for x in items { KINDS.contains(x); } }\n",
            'app/q.py': """
from shared.enums import ROLES
def bad_comprehension(items, taken: list):
    return [x for x in items if x in taken]
def good_comprehension(items, taken: set):
    return [x for x in items if x in taken]
def bad_prefix(items):
    seen = []
    for x in items:
        if x in seen:
            continue
        seen.append(x)
    return seen
def bad_comp(items, other):
    for x in items:
        matches = [y for y in other if y == x]
    return matches
def bad_any(items, pool):
    for x in items:
        if any(y == x for y in pool):
            return True
    return False
def good_set(items, allowed: set):
    for x in items:
        if x in allowed:
            pass
def good_enum(items):
    for x in items:
        if any(r == x for r in ROLES):
            pass
def good_page(items, other: list):
    for x in items[:10]:
        if x in other:
            pass
def good_str(lines):
    for line in lines:
        if 'err' in line:
            pass
def good_small(items):
    for x in items:
        if x in ('a', 'b', 'c'):
            pass
def good_item_self(items, rows):
    for x in items:
        if any(c.isdigit() for c in x):
            pass
    for row in rows:
        if row.count(',') > 1:
            pass
        digits = [c for c in row if c.isdigit()]
    return digits
def good_fresh_each_time(items):
    for x in items:
        parts = x.split(',')
        if any(p == 'a' for p in parts):
            pass
""",
            'app/q.tsx': """
export const STATUSES = ['open', 'closed', 'held'];
export function findBad(items: string[], other: string[]) {
  return items.map(x => other.includes(x));
}
export function findGoodSet(items: string[], seen: string[]) {
  const lookup = new Set(seen);
  return items.map(x => lookup.has(x));
}
export function findGoodEnum(items: string[]) {
  return items.map(x => STATUSES.includes(x));
}
export function findGoodSelf(rows: string[]) {
  rows.forEach(l => {
    if (l.includes('x')) {}
  });
}
export function badSameNameAsSet(items: string[], lookup: string[]) {
  return items.map(x => lookup.includes(x));
}
export function goodChain(notes: string[]) {
  return notes.filter(n => n > 'a').map(n => n + '!');
}
export function goodInText(items: string[]) {
  for (const x of items) { log('other.includes(x)'); }
}
export function badSome(item: any, names: string[]) {
  return item.aliases.some((n) => names.includes(n));
}
export function badFind(logins: any[], names: string[]) {
  return logins.find(x => names.includes(x.name));
}
export function goodFindOnce(rows: any[], id: string) {
  return rows.find(x => x.id === id);
}
export function goodFindQuery(table: any, names: string[]) {
  return table.find({ known: names.includes('a') });
}
export function goodLiteralLoop(other: string[]) {
  for (const x of ['a', 'b']) {
    if (other.includes(x)) { log(x); }
  }
}
""",
            'app/q.go': """
package app
func badGo(items []string, other []string) bool {
  for _, x := range items {
    if slices.Contains(other, x) { return true }
  }
  return false
}
func badGoOneLine(items []string, seen []string) {
  for _, x := range items { slices.Contains(seen, x) }
}
func goodGoSelf(items [][]string) bool {
  for _, x := range items {
    if slices.Contains(x, "a") { return true }
  }
  return false
}
func goodGoMap(items []string) bool {
  seen := make(map[string]bool)
  for _, x := range items {
    if seen[x] { return true }
  }
  return false
}
""",
            'app/q.rs': """
fn bad_rs(items: &[i32], other: &[i32]) -> bool {
  for x in items {
    if other.iter().any(|y| y == x) { return true; }
  }
  false
}
fn bad_rs_any(items: &[i32], other: &[i32]) -> bool {
  items.iter().any(|x| other.contains(x))
}
fn good_rs_self(items: &[&str]) -> bool {
  for x in items {
    if x.contains("a") { return true; }
  }
  false
}
fn good_rs(items: &[i32], seen: &HashSet<i32>) -> bool {
  for x in items {
    if seen.contains(x) { return true; }
  }
  false
}
""",
        })
        assert {c['symbol'] for c in hits(res, 'quadratic-lookup', 'app/q.py')} == {'bad_prefix', 'bad_comp', 'bad_any', 'bad_comprehension'}, res
        assert {c['symbol'] for c in hits(res, 'quadratic-lookup', 'app/q.tsx')} == {'findBad', 'badSameNameAsSet', 'badSome', 'badFind'}, res
        linked = [c['symbol'] for c in hits(res, 'quadratic-lookup') if 'linked' in c['path'] or 'links' in c['path']]
        assert sorted(linked) == ['badUnlinked', 'bad_other_module', 'bad_unlinked'], res
        assert [c['symbol'] for c in hits(res, 'quadratic-lookup') if c['path'].startswith('dir/')] == ['badFile'], res
        assert {c['symbol'] for c in hits(res, 'quadratic-lookup', 'app/q.go')} == {'badGo', 'badGoOneLine'}, res
        assert {c['symbol'] for c in hits(res, 'quadratic-lookup', 'app/q.rs')} == {'bad_rs', 'bad_rs_any'}, res
        assert all(c['resource'] == 'CPU' and c['fix'] == 'INDEX' for c in hits(res, 'quadratic-lookup'))

    elif mode == 'growingcopy':
        res = scan_files({
            'app/c.py': """
def bad_add(items):
    acc = []
    for x in items:
        acc = acc + [x]
    return acc
def bad_list_add(items):
    acc = []
    for x in items:
        acc = list(acc) + [x]
    return acc
def bad_rebuild(items, dedup, order):
    for x in items:
        dedup[x.id] = x
        order.append(x.id)
        out = [dedup[k] for k in order]
    return out
def good_fixed_rebuild(items, dedup, order):
    for x in items:
        out = [dedup[k] for k in order]
    return out
def good_fixed_key(items):
    state = {}
    for x in items:
        state = {**state, 'last': x}
    return state
def good_append(items):
    acc = []
    for x in items:
        acc.append(x)
    return acc
def good_row_proj(items, rows):
    for x in items:
        vals = [row[0] for row in rows]
    return vals
def good_small():
    acc = []
    for x in ('a', 'b'):
        acc = acc + [x]
    return acc
def good_fixed_base(files, base):
    for f in files:
        cmd = list(base) + [f]
    return cmd
""",
            'app/c.ts': """
export function badSpread(items: number[]) {
  let acc: number[] = [];
  for (const x of items) {
    acc = [...acc, x];
  }
  return acc;
}
export function badReduce(items: number[]) {
  return items.reduce((acc, x) => [...acc, x], [] as number[]);
}
export function goodPush(items: number[]) {
  const acc: number[] = [];
  for (const x of items) { acc.push(x); }
  return acc;
}
export function goodSingleCopy(items: number[]) {
  return [...items];
}
export function goodCapped(items: number[]) {
  let acc: number[] = [];
  for (const x of items) { acc = [...acc, x].slice(-20); }
  return acc;
}
export function goodFixedKey(items: number[]) {
  let state = {};
  for (const x of items) { state = { ...state, last: x }; }
  return state;
}
""",
            'app/c.go': """
package app
func badCopy(items []int) []int {
  var acc []int
  for _, x := range items {
    cp := make([]int, len(acc)+1)
    copy(cp, acc)
    acc = cp
  }
  return acc
}
func goodAppend(items []int) []int {
  var acc []int
  for _, x := range items {
    acc = append(acc, x)
  }
  return acc
}
func goodFixedBase(items []int, base []int) {
  for _, x := range items {
    cp := make([]int, len(base))
    copy(cp, base)
    use(cp, x)
  }
}
""",
            'app/c.rs': """
fn bad_clone(items: &[i32]) -> Vec<i32> {
  let mut acc = Vec::new();
  for x in items {
    let mut next = acc.clone();
    next.push(*x);
    acc = next;
  }
  acc
}
fn bad_concat(items: &[i32]) -> Vec<i32> {
  let mut acc = Vec::new();
  for x in items {
    acc = [acc.as_slice(), &[*x]].concat();
  }
  acc
}
fn good_fixed_base(items: &[i32], base: &Vec<i32>) {
  for x in items { consume(base.clone(), x); }
}
fn good_push(items: &[i32]) -> Vec<i32> {
  let mut acc = Vec::new();
  for x in items { acc.push(*x); }
  acc
}
""",
        })
        assert {c['symbol'] for c in hits(res, 'growing-copy', 'app/c.py')} == {'bad_add', 'bad_list_add', 'bad_rebuild'}, res
        assert {c['symbol'] for c in hits(res, 'growing-copy', 'app/c.ts')} == {'badSpread', 'badReduce'}, res
        assert {c['symbol'] for c in hits(res, 'growing-copy', 'app/c.go')} == {'badCopy'}, res
        assert {c['symbol'] for c in hits(res, 'growing-copy', 'app/c.rs')} == {'bad_clone', 'bad_concat'}, res
        assert all(c['resource'] == 'RAM' and c['fix'] == 'ACCUMULATE' for c in hits(res, 'growing-copy'))

    elif mode == 'dbnplusone':
        res = scan_files({
            'app/d.py': """
def bad_read(cur, ids):
    for i in ids:
        cur.execute('SELECT name FROM users WHERE id = ?', (i,))
def bad_write(cur, rows):
    for r in rows:
        cur.execute('INSERT INTO logs VALUES (?)', (r,))
def good_txn_write(conn, cur, rows):
    with conn:
        for r in rows:
            cur.execute('INSERT INTO logs VALUES (?)', (r,))
def good_batch(cur, rows):
    for chunk in rows:
        cur.executemany('INSERT INTO logs VALUES (?)', chunk)
def good_in(cur, chunks):
    for c in chunks:
        cur.execute('SELECT id FROM users WHERE id IN (?, ?)', c)
def good_dirty(cur, dirty_keys):
    for k in dirty_keys:
        cur.execute('SELECT v FROM kv WHERE k = ?', (k,))
def good_bare_select(cur):
    return cur.execute('SELECT * FROM users').fetchall()
def bad_nested_once(cur, groups):
    for g in groups:
        for x in g:
            cur.execute('SELECT v FROM t WHERE k = ?', (x,))
def bad_txn_closed(conn, rows):
    conn.execute('BEGIN')
    conn.execute('COMMIT')
    for r in rows:
        conn.execute('INSERT INTO logs VALUES (?)', (r,))
def bad_commit_each(conn, rows):
    for r in rows:
        conn.execute('INSERT INTO logs VALUES (?)', (r,))
        conn.commit()
def good_commit_after(conn, rows):
    for r in rows:
        conn.execute('INSERT INTO logs VALUES (?)', (r,))
    conn.commit()
def good_dict_get(items, session):
    for x in items:
        session.get('id')
""",
            'app/d.ts': """
export async function badD1(db: any, ids: string[]) {
  for (const id of ids) {
    await db.prepare('SELECT * FROM t WHERE id = ?').get(id);
  }
}
export async function badWriteParens(db: any, rows: any[]) {
  for (const r of rows) {
    db.prepare('INSERT INTO t VALUES (?)').run(r);
  }
}
export async function goodBatch(db: any, rows: any[]) {
  for (const chunk of rows) { await db.batch(chunk); }
}
export async function goodAwait(urls: string[]) {
  for (const u of urls) { await fetch(u); }
}
export async function goodTxn(db: any, rows: any[]) {
  db.transaction(() => {
    for (const r of rows) { db.prepare('INSERT INTO t VALUES (?)').run(r); }
  });
}
export async function badNestedOnce(db: any, groups: string[][]) {
  for (const g of groups) {
    for (const id of g) {
      db.prepare('SELECT v FROM t WHERE k = ?').get(id);
    }
  }
}
export function badTxnClosed(db: any, rows: any[]) {
  db.transaction(() => { prune(); });
  for (const r of rows) { db.prepare('INSERT INTO t VALUES (?)').run(r); }
}
export async function badD1Bind(env: any, ids: string[]) {
  for (const id of ids) { await env.DB.prepare('SELECT v FROM t WHERE k = ?').bind(id).first(); }
}
export function goodTxnFarAbove(db: any, rows: any[]) {
  db.transaction(() => {
    one();
    two();
    three();
    four();
    five();
    six();
    seven();
    for (const r of rows) {
      db.prepare('INSERT INTO t VALUES (?)').run(r);
    }
  });
}
export function goodMapGet(items: string[], pool: any) {
  for (const x of items) { pool.get(x); }
}
""",
            'app/d.go': """
package app
func badGo(db *DB, ids []int) {
  for _, id := range ids {
    db.QueryRow("SELECT name FROM users WHERE id = ?", id)
  }
}
func badGoNestedOnce(db *DB, groups [][]int) {
  for _, g := range groups {
    for _, id := range g {
      db.QueryRow("SELECT v FROM t WHERE k = ?", id)
    }
  }
}
func goodGoTxn(tx *Tx, rows []int) {
  for _, r := range rows {
    tx.Exec("INSERT INTO logs VALUES (?)", r)
  }
}
""",
            'app/d.rs': """
fn bad_rs(conn: &Conn, ids: &[i64]) {
  for id in ids {
    conn.query_row("SELECT name FROM users WHERE id = ?", id);
  }
}
fn good_rs_txn(conn: &mut Conn, rows: &[i64]) {
  let tx = conn.transaction()?;
  for r in rows {
    tx.execute("INSERT INTO logs VALUES (?1)", [r])?;
  }
}
""",
        })
        py_hits = hits(res, 'db-n-plus-one', 'app/d.py')
        js_hits = hits(res, 'db-n-plus-one', 'app/d.ts')
        go_hits = hits(res, 'db-n-plus-one', 'app/d.go')
        assert sorted(c['symbol'] for c in py_hits) == [
            'bad_commit_each', 'bad_nested_once', 'bad_read', 'bad_txn_closed', 'bad_write'], res
        assert sorted(c['symbol'] for c in js_hits) == ['badD1', 'badD1Bind', 'badNestedOnce', 'badTxnClosed', 'badWriteParens'], res
        assert sorted(c['symbol'] for c in go_hits) == ['badGo', 'badGoNestedOnce'], res
        assert {c['symbol'] for c in hits(res, 'db-n-plus-one', 'app/d.rs')} == {'bad_rs'}, res
        assert all(c['witness']['ordinal'] == 0 for c in py_hits + js_hits + go_hits if 'nested' in c['symbol'].lower()), res
        assert all(c['resource'] == 'Disk I/O' and c['fix'] == 'BATCH' for c in hits(res, 'db-n-plus-one'))

    elif mode == 'repeatedread':
        res = scan_files({
            'app/r.py': """
import json
from pathlib import Path
def bad_loop(items, cfg_path):
    for x in items:
        cfg = json.loads(Path(cfg_path).read_text())
def bad_refresh(cfg_path):
    return Path(cfg_path).read_text()
def good_per_file(files):
    for f in files:
        data = Path(f).read_text()
def bad_mtime_unused(items, cfg_path):
    for x in items:
        mtime = Path(cfg_path).stat().st_mtime
        data = Path(cfg_path).read_text()
def bad_cache_path(items, cache_path):
    for x in items:
        if cache_path.exists():
            data = cache_path.read_text()
def good_mtime(items, cfg_path):
    seen = None
    for x in items:
        now = Path(cfg_path).stat().st_mtime
        if now == seen:
            continue
        seen = now
        data = Path(cfg_path).read_text()
def bad_mtime_stale(items, cfg_path, seen):
    for x in items:
        now = Path(cfg_path).stat().st_mtime
        if now == seen:
            continue
        data = Path(cfg_path).read_text()
def good_wait(cfg_path, seen):
    while True:
        if Path(cfg_path).stat().st_mtime != seen:
            data = Path(cfg_path).read_text()
            return data
def good_lazy(items, cfg_path):
    data = None
    for x in items:
        if data is None:
            data = Path(cfg_path).read_text()
def good_seek(items, log, pos):
    for x in items:
        log.seek(pos)
        tail = log.read()
def bad_rewind(items, log):
    for x in items:
        log.seek(0)
        whole = log.read()
def good_message(conn):
    while True:
        msg = conn.recv()
        json.loads(msg)
def refresh_all(items, cfg_path):
    for x in items:
        data = Path(cfg_path).read_text()
def ticket(cfg_path):
    return Path(cfg_path).read_text()
""",
            'app/r.sh': """
bad_sh() {
  for x in "${items[@]}"; do
    jq -r .a "$cfg"
  done
}
good_sh() {
  for f in "${files[@]}"; do
    cat "$f"
  done
}
good_git() {
  for x in "${items[@]}"; do
    git log -n 5 --oneline
  done
}
bad_sh_mtime_unused() {
  for x in "${items[@]}"; do
    mtime=$(stat -c %Y "$cfg")
    jq -r .a "$cfg"
  done
}
good_sh_mtime() {
  for x in "${items[@]}"; do
    now=$(stat -c %Y "$cfg")
    [ "$now" != "$seen" ] || continue
    seen=$now
    jq -r .a "$cfg"
  done
}
bad_sh_mtime_stale() {
  for x in "${items[@]}"; do
    now=$(stat -c %Y "$cfg")
    [ "$now" = "$seen" ] && continue
    jq -r .a "$cfg"
  done
}
bad_sh_inline_stale() {
  for x in "${items[@]}"; do
    if [ "$(stat -c %Y "$cfg")" -gt "$seen" ]; then jq -r .a "$cfg"; fi
  done
}
good_sh_wait() {
  while sleep 1; do
    now=$(stat -c %Y "$cfg")
    if [ "$now" != "$seen" ]; then
      jq -r .a "$cfg"
      break
    fi
  done
}
good_sh_lazy() {
  for x in "${items[@]}"; do
    if [ -z "$data" ]; then
      data=$(jq -r .a "$cfg")
    fi
  done
}
good_stdin() {
  while read -r x; do
    id=$(jq -r .id <<<"$x")
    g=$dir/$id; cat "$g"
  done < "$list"
}
good_not_a_read() {
  for x in "${items[@]}"; do
    case "$x" in find) echo "$x" ;; esac
    cat >&2 <<EOF
usage
EOF
  done
}
good_after_one_line_loop() {
  for x in "${items[@]}"; do echo "$x"; done
  cat "$cfg"
}
""",
            'app/r.ts': """
export function badJs(items: string[], cfg: string) {
  for (const x of items) {
    JSON.parse(fs.readFileSync(cfg, 'utf8'));
  }
}
export function badJsOffsetUnused(items: string[], logFile: string) {
  for (const x of items) {
    const pos = offset;
    fs.readFileSync(logFile, 'utf8');
  }
}
export function goodJsMtime(items: string[], cfg: string) {
  let seen = 0;
  for (const x of items) {
    const now = fs.statSync(cfg).mtimeMs;
    if (now === seen) continue;
    seen = now;
    fs.readFileSync(cfg, 'utf8');
  }
}
export function badJsMtimeStale(items: string[], cfg: string, seen: number) {
  for (const x of items) {
    const now = fs.statSync(cfg).mtimeMs;
    if (now === seen) continue;
    fs.readFileSync(cfg, 'utf8');
  }
}
export function goodJsStampMap(items: string[], cfg: string) {
  for (const x of items) {
    const st = fs.statSync(cfg), hit = stamps.get(cfg);
    if (hit && hit.mtimeMs === st.mtimeMs) continue;
    stamps.set(cfg, { mtimeMs: st.mtimeMs, text: fs.readFileSync(cfg, 'utf8') });
  }
}
export function goodJsLazy(items: string[], cfg: string) {
  let data;
  for (const x of items) { data ??= fs.readFileSync(cfg, 'utf8'); }
}
export function refreshBad(cfg: string) {
  const offset = 0;
  return fs.readFileSync(cfg, 'utf8');
}
""",
            'app/r.go': """
package app
func badGo(items []string, cfg string) {
  for _, x := range items {
    os.ReadFile(cfg)
  }
}
func badGoMtimeStale(items []string, cfg string) {
  for _, x := range items {
    info, _ := os.Stat(cfg)
    if info.ModTime() != lastModified {
      os.ReadFile(cfg)
    }
  }
}
func badGoEqualStale(items []string, cfg string) {
  for _, x := range items {
    info, _ := os.Stat(cfg)
    if info.ModTime().Equal(lastModified) { continue }
    os.ReadFile(cfg)
  }
}
func goodGoMtime(items []string, cfg string) {
  for _, x := range items {
    info, _ := os.Stat(cfg)
    if info.ModTime() != lastModified {
      lastModified = info.ModTime()
      os.ReadFile(cfg)
    }
  }
}
func goodGoWait(cfg string) []byte {
  for {
    info, _ := os.Stat(cfg)
    if info.ModTime() != lastModified {
      data, _ := os.ReadFile(cfg)
      return data
    }
  }
}
func badGoWalk(items []string, root string) {
  for _, x := range items {
    filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error { return nil })
  }
}
func goodGoPerItem(files []string) {
  for _, f := range files {
    os.ReadFile(filepath.Join("etc", f))
  }
}
""",
            'app/r.rs': """
fn bad_rs(items: &[&str], cfg: &str) {
  for x in items {
    let _ = fs::read_to_string(cfg);
  }
}
""",
        })
        # refresh_all matches the loop rule and the refresh rule: one site gives one candidate.
        assert sorted(c['symbol'] for c in hits(res, 'repeated-full-read', 'app/r.py')) == [
            'bad_cache_path', 'bad_loop', 'bad_mtime_stale', 'bad_mtime_unused', 'bad_refresh', 'bad_rewind', 'refresh_all'], res
        # Bug the *stale cases catch: a test on a saved time that the loop never updates was taken as a guard.
        assert {c['symbol'] for c in hits(res, 'repeated-full-read', 'app/r.sh')} == {
            'bad_sh', 'bad_sh_mtime_unused', 'bad_sh_mtime_stale', 'bad_sh_inline_stale'}, res
        assert {c['symbol'] for c in hits(res, 'repeated-full-read', 'app/r.ts')} == {
            'badJs', 'badJsOffsetUnused', 'badJsMtimeStale', 'refreshBad'}, res
        assert {c['symbol'] for c in hits(res, 'repeated-full-read', 'app/r.go')} == {'badGo', 'badGoMtimeStale', 'badGoEqualStale', 'badGoWalk'}, res
        assert {c['symbol'] for c in hits(res, 'repeated-full-read', 'app/r.rs')} == {'bad_rs'}, res
        assert all(c['resource'] == 'Disk I/O' and c['fix'] == 'REUSE' for c in hits(res, 'repeated-full-read'))

    elif mode == 'latelimit':
        check_late_limit(scan_files, hits)

    elif mode == 'fanout':
        res = scan_files({
            'app/f.sh': r"""
bad_loop() {
  for f in "${files[@]}"; do
    jq -r .id "$f"
  done
}
bad_find() {
  find . -name '*.json' -exec jq . {} \;
}
good_find_plus() {
  find . -name '*.json' -exec jq . {} +
}
good_builtin() {
  for f in "${files[@]}"; do
    echo "$f"
  done
}
good_small() {
  for f in a b c; do
    stat "$f"
  done
}
good_probe() {
  for f in "${files[@]}"; do
    if grep -q hit "$f"; then return 0; fi
  done
}
good_backoff() {
  while true; do
    curl -fsS "$url" && break
    sleep 2
  done
}
good_user_cmd() {
  for cmd in "${hooks[@]}"; do
    "$cmd"
  done
}
bad_one_line() {
  for f in "${files[@]}"; do jq -r .id "$f"; done
}
good_after_one_line() {
  for f in "${files[@]}"; do echo "$f"; done
  git status
}
bad_in_small_outer() {
  for m in a b; do
    for f in "${files[@]}"; do
      stat "$f"
    done
  done
}
good_in_text() {
  for f in "${files[@]}"; do
    echo "run; jq . x" # jq . x
  done
}
""",
            'app/f.py': """
import subprocess
def bad_py(files):
    for f in files:
        subprocess.run(['git', 'show', f])
def good_py_backoff(url):
    while True:
        subprocess.run(['curl', url])
        time.sleep(1)
def good_py_user(cmds):
    for cmd in cmds:
        subprocess.run([cmd])
def good_py_probe(files):
    for f in files:
        r = subprocess.run(['grep', 'x', f])
        if r.returncode == 0:
            return f
def bad_py_error_exit(files):
    for f in files:
        r = subprocess.run(['jq', '.', f])
        if r.returncode != 0:
            return None
""",
            'app/f.ts': (
                "export function badJs(files: string[]) {\n  for (const f of files) {\n    execSync('jq ' + f);\n  }\n}\n"
                "export function goodRegex(files: string[]) {\n  for (const f of files) {\n    /x/.exec('git ' + f);\n  }\n}\n"
                "export function goodProbe(files: string[]) {\n  for (const f of files) {\n"
                "    if (spawnSync('grep', ['x', f]).status === 0) {\n      return f;\n    }\n  }\n}\n"
                "export function goodFindProbe(files: string[]) {\n  return files.find(f => spawnSync('grep', ['x', f]).status === 0);\n}\n"
            ),
            'app/f.go': (
                'package app\nfunc badGo(files []string) {\n  for _, f := range files {\n    exec.Command("stat", f).Run()\n  }\n}\n'
                'func goodGoNeverStarted(files []string) {\n  for _, f := range files {\n    cmds = append(cmds, exec.Command("stat", f))\n  }\n}\n'
                'func badGoStartedLater(files []string) {\n  for _, f := range files {\n    cmd := exec.Command("stat", f)\n'
                '    cmd.Dir = root\n    if err := cmd.Run(); err != nil {\n      return\n    }\n  }\n}\n'
                'func badGoErrorExit(files []string) error {\n  for _, f := range files {\n'
                '    err := exec.Command("jq", f).Run()\n    if err != nil {\n      return err\n    }\n  }\n  return nil\n}\n'
            ),
            'app/f.rs': (
                'fn bad_rs(files: &[&str]) {\n  for f in files {\n    Command::new("grep").arg(f).status();\n  }\n}\n'
                'fn good_rs_never_started(files: &[&str]) {\n  for f in files {\n    Command::new("grep").arg(f);\n  }\n}\n'
                'fn bad_rs_started_later(files: &[&str]) {\n  for f in files {\n    let mut cmd = Command::new("grep");\n    cmd.arg(f).spawn();\n  }\n}\n'
            ),
        })
        assert {c['symbol'] for c in hits(res, 'process-fanout', 'app/f.sh')} == {
            'bad_loop', 'bad_find', 'bad_one_line', 'bad_in_small_outer'}, res
        assert {c['symbol'] for c in hits(res, 'process-fanout', 'app/f.py')} == {'bad_py', 'bad_py_error_exit'}, res
        assert {c['symbol'] for c in hits(res, 'process-fanout', 'app/f.ts')} == {'badJs'}, res
        assert {c['symbol'] for c in hits(res, 'process-fanout', 'app/f.go')} == {'badGo', 'badGoErrorExit', 'badGoStartedLater'}, res
        assert {c['symbol'] for c in hits(res, 'process-fanout', 'app/f.rs')} == {'bad_rs', 'bad_rs_started_later'}, res
        assert all(c['resource'] == 'Responsiveness' and c['fix'] == 'BATCH' for c in hits(res, 'process-fanout'))

    elif mode == 'eager':
        res = scan_files({
            'app/e_bad.py': "from pathlib import Path\ndef main(cmd):\n    data = Path('big.json').read_text()\n    if cmd == 'show':\n        print(data)\n    else:\n        print('help')\n",
            'app/e_good.py': "from pathlib import Path\ndef main(cmd):\n    data = Path('big.json').read_text()\n    if cmd == 'show':\n        print(data)\n    else:\n        print(len(data))\n",
            # Module code with no startup function: a load inside another function is not on the startup path.
            'app/e_lazy.js': "function load(k) {\n  const data = fs.readFileSync('big.json', 'utf8');\n  if (k) {\n    show(data);\n  } else {\n    help();\n  }\n}\n",
            'app/e_switch.ts': "export function main(cmd: string) {\n  const data = fs.readFileSync('big.json', 'utf8');\n  switch (cmd) {\n    case 'a': show(data); break;\n    case 'b': count(data); break;\n  }\n}\n",
            'app/e_defer.py': "from pathlib import Path\ndef main(cmd):\n    if cmd == 'show':\n        data = Path('big.json').read_text()\n        print(data)\n",
            'app/e_bad.tsx': "export function main(cmd: string) {\n  const data = fs.readFileSync('big.json', 'utf8');\n  if (cmd === 'show') {\n    console.log(data);\n  } else {\n    console.log('help');\n  }\n}\n",
            'app/e_bad.sh': 'main() {\n  data=$(cat big.json)\n  case "$1" in\n    show) echo "$data" ;;\n    help) echo help ;;\n  esac\n}\n',
            'app/e_bad.go': 'package app\nfunc main() {\n  data, _ := os.ReadFile("big.json")\n  if mode == "show" {\n    use(data)\n  } else {\n    help()\n  }\n}\n',
            'app/e_bad.rs': 'fn main() {\n  let data = fs::read_to_string("big.json");\n  if mode == "show" {\n    use_data(data);\n  } else {\n    show_help();\n  }\n}\n',
        })
        assert {c['path'] for c in hits(res, 'eager-startup')} == {'app/e_bad.py', 'app/e_bad.tsx', 'app/e_bad.sh', 'app/e_bad.go', 'app/e_bad.rs'}, res
        assert all(c['resource'] == 'Responsiveness' and c['fix'] == 'DEFER' for c in hits(res, 'eager-startup'))

    elif mode == 'runtime_audit':
        # Exercise all 7 detector paths across supported languages under the runtime audit hook.
        res = scan_files({
            'a.py': (
                "import json, subprocess\nfrom pathlib import Path\n"
                "def main(cmd, items, cur):\n"
                "  d = Path('x').read_text()\n"
                "  if cmd == 'a': print(d)\n"
                "  else: print('b')\n"
                "  s = []\n"
                "  for x in items:\n"
                "    if x in s: s = s + [x]\n"
                "    s.append(x)\n"
                "    cur.execute('SELECT v FROM t WHERE k = ?', (x,))\n"
                "    json.loads(Path('c').read_text())\n"
                "    subprocess.run(['jq', '.', x])\n"
                "  return sorted(items)[:3]\n"
            ),
            'a.ts': "export function f(a: string[], b: string[]) { return a.map(x => b.includes(x)); }\n",
            'a.go': "package p\nfunc f(a, b []string) { for _, x := range a { slices.Contains(b, x) } }\n",
            'a.rs': "fn f(a: &[i32], b: &[i32]) { for x in a { b.contains(x); } }\n",
            'a.sh': "f() {\n  for x in \"${a[@]}\"; do\n    jq . \"$x\"\n  done\n}\n",
            'a.sql': "SELECT * FROM (SELECT id FROM t) s LIMIT 5;\n",
        })
        assert {c['detector'] for c in res['candidates']} == set(ps.DET_META), res
        assert {c['path'] for c in res['candidates']} == {'a.py', 'a.ts', 'a.go', 'a.rs', 'a.sh', 'a.sql'}, res

    else:
        raise ValueError(f'unknown mode: {mode}')


if __name__ == '__main__':
    main(*sys.argv[1:])
