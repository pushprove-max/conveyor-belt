// SPDX-License-Identifier: Apache-2.0
// The Self-heals selection bar's harm button label (parts/heals-cards.js upLabel) and the project, area and keys the
// Self-heals and Docs bars open their sheet with (sheetOf), the batch sheet's card count ask (countOf) and filing limit
// (overBy), and an area card's age parts (ageParts), called with plain data. The drawn bars are in
// dashboard-view.ct2-heals-queue.test.mjs and dashboard-view.ct2-heals-docs-pick.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const load = (f) => readFileSync(new URL(`../../dashboard/parts/${f}`, import.meta.url), 'utf8');
const parts = {}, win = { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } }, cx = vm.createContext({ window: win, WeakMap });
// heals-audit.js first: it holds the host's id limits (DASH_APP.healsMax) that heals-cards.js reads.
vm.runInContext(load('heals-audit.js'), cx);
vm.runInContext(load('heals-cards.js'), cx);
const { upLabel, sheetOf } = parts['heals-cards']();
test('area search keeps matching groups and real-bug sort ignores larger groups of waits', () => {
  const { filterAreas } = parts['heals-cards']();
  const groups = [{ area: 'Zebra', rs: [{ kind: 'wait' }, { kind: 'again' }] }, { area: 'Alpha', rs: [{ kind: 'harm' }] }];
  assert.deepEqual(filterAreas(groups, ' BR ', 'Most entries', String), [groups[0]]);
  for (const order of ['Area name', 'Most real bugs']) assert.deepEqual(filterAreas(groups, '', order, String), [groups[1], groups[0]]);
});

test('project sort totals cannot distinguish docs from harm or other entries', () => {
  const { logProject } = parts['heals-cards']();
  const project = { sorted: { items: 3, moved: 2 }, entries: [{ effect: 'harm' }], docs: { entries: [{}] } };
  assert.equal(logProject(project, 'heals'), false);
  assert.equal(logProject(project, 'docs'), true);
  assert.equal(logProject(project, 'harm'), true);
  assert.equal(logProject({ entries: [{ effect: 'self-heals' }] }, 'harm'), false);
});

// The page's count formatter (heals-page.js plural), which the page gives upLabel.
const plural = (k, one, many) => `${k} ${k === 1 ? one : many}`;

// Bug it catches: the bar keeps Move up to harm with only Real bug rows checked, says Queue harm cards for mixed rows,
// or miscounts (1 harm cards).
test('upLabel: Queue N harm cards for Real bugs only, Move up to harm for mixed kinds', () => {
  assert.equal(upLabel(['harm', 'harm'], plural), 'Queue 2 harm cards');
  assert.equal(upLabel(['harm'], plural), 'Queue 1 harm card');
  assert.equal(upLabel(['harm', 'cleanup'], plural), 'Move up to harm');
  assert.equal(upLabel(['cleanup'], plural), 'Move up to harm');
});

const row = (key, repo, area) => ({ key, e: { repo, area } });
// Bug it catches: a selection bar's sheet named after the first checked area instead of the one with the most entries,
// or dropping the checked entries of the other areas.
test('sheetOf: the area of the most entries checked, with every checked key', () => {
  const s = sheetOf([row('a', 'r', 'one'), row('b', 'r', 'two'), row('c', 'r', 'two')]);
  assert.deepEqual({ ...s }, { repos: 1, repo: 'r', area: 'two', keys: ['a', 'b', 'c'] });
});
// Bug it catches: rows of two projects not counted as two (the bar files a card across projects), an entry with no
// area named '' instead of null, or a bar with nothing checked opening a sheet.
test('sheetOf: counts the projects, gives null for no area and for no row', () => {
  assert.equal(sheetOf([row('a', 'r1', 'x'), row('b', 'r2', 'x')]).repos, 2);
  assert.equal(sheetOf([row('a', 'r', '')]).area, null);
  assert.equal(sheetOf([]), null);
});
// Bug it catches: sheetOf grouped the rows with concat, which copies an area's list once a row, so a bar with many
// rows checked in one area took seconds on each redraw. The result was right, so the case counts the items concat
// copies in the part's own context (no clock): 2000 rows copied about 2 million that way, none counted in one pass.
test('sheetOf: many rows of one area take one pass, not a copy a row', () => {
  const rs = Array.from({ length: 2000 }, (_, i) => row(`k${i}`, 'r', 'one'));
  const proto = vm.runInContext('Array.prototype', cx), concat = proto.concat;
  let copied = 0;
  proto.concat = function (...a) { copied += this.length; return concat.apply(this, a); };
  let s;
  try { s = sheetOf(rs); } finally { proto.concat = concat; }
  assert.ok(copied <= rs.length, `sheetOf of ${rs.length} rows copied ${copied} items with concat`);
  assert.deepEqual([s.repos, s.area, s.keys.length], [1, 'one', 2000]);
});
// Bug it catches: the first area of a tie lost to a later one (the sheet named after the wrong area).
test('sheetOf: a tie of areas gives the first area checked', () => {
  assert.equal(sheetOf([row('a', 'r', 'one'), row('b', 'r', 'two'), row('c', 'r', 'two'), row('d', 'r', 'one')]).area, 'one');
});

const { overBy, countOf } = parts['heals-cards']();
// Runs fn with DASH_APP.healsMax.batch set to max (a limit no copy of the control's 400 has), then puts it back.
const withMax = (max, fn) => {
  const was = win.DASH_APP.healsMax.batch;
  win.DASH_APP.healsMax.batch = max;
  try { fn(); } finally { win.DASH_APP.healsMax.batch = was; }
};
// Bug it catches: a second copy of the host's limit (it was 400 in heals-cards.js too) that a change of
// DASH_APP.healsMax, the Board's one copy of the control's limits, would leave behind: the sheet would file a set the
// host refuses, or refuse one it takes. With the limit at 7, a copied 400 gives 0 past it for 9.
test('overBy: 0 up to the limit in DASH_APP.healsMax, the count past it above', () => withMax(7, () => {
  assert.equal(overBy(7), 0);
  assert.equal(overBy(1), 0);
  assert.equal(overBy(9), 2);
}));

// Bug it catches (issue 3539): countOf hardcoded 'batch', so a Docs batch sheet could never ask `heals docs --count`.
test('countOf: sends docs for a Docs sheet and batch for a Self-heals sheet', () => {
  const asks = [], post = (...a) => { asks.push(a); return new Promise(() => {}); };
  countOf({ list: 'docs', repo: 'r', area: 'area:docs' }, ['d1', 'd2'], false, post, () => {});
  countOf({ list: 'batch', repo: 'r', area: 'area:board' }, ['h1'], false, post, () => {});
  assert.deepEqual(asks.map((a) => [...a[1].args]), [['docs', 'area:docs', '--count', 'd1', 'd2'], ['batch', 'area:board', '--count', 'h1']]);
});

const { ageParts, activeCount } = parts['heals-cards']();
const HOURS = (n) => n / 24;
// Bug it catches: with entries staying 1 day the parts ended at 1 and 2 days, so every live entry (healsexpiry() takes
// it off at 1 day) fell in the first part, and "leaving soon" stayed empty even for an entry 20 hours old.
test('ageParts: under 3 days the parts end at thirds of the days, in hours', () => {
  const p = ageParts([{ age: HOURS(2) }, { age: HOURS(10) }, { age: HOURS(20) }, { age: null }, { age: 0, stays: true }], 1);
  assert.deepEqual({ ...p, parts: [...p.parts], ends: [...p.ends] }, { parts: [1, 1, 1], unread: 1, stay: 1, unit: 'hour', ends: [8, 16] });
});

// Bug it catches (#3549): activeCount read healsSummary even after heals loaded (ignoring locally removed entries or an
// empty loaded list), or read d.heals twice and broke single-read caching.
test('activeCount: prefers loaded heals (minus gone) over healsSummary, falls back to summary before load', () => {
  const sum = (d) => (d && d.healsSummary ? d.healsSummary.active : null);
  assert.equal(activeCount({ healsSummary: { active: 4 } }, new Set(['sample:a1']), sum), 4, 'uses summary before heals load');
  assert.equal(activeCount({ lines: [] }, new Set(), sum), 0, 'returns 0 with neither heals nor summary');
  let reads = 0;
  const loaded = {
    healsSummary: { active: 99 },
    get heals() { reads += 1; return [{ repo: 'sample', entries: [{ repo: 'sample', id: 'a1' }, { repo: 'sample', id: 'a2' }] }]; },
  };
  assert.equal(activeCount(loaded, new Set(['sample:a1']), sum), 1, 'loaded heals minus gone beats healsSummary');
  assert.equal(reads, 1, 'reads d.heals once');
  assert.equal(activeCount({ heals: [], healsSummary: { active: 4 } }, new Set(), sum), 0, 'empty loaded heals returns 0, not summary');
});

const { DROPPED_PAGE, droppedPage } = parts['heals-cards']();
// Bug it catches (#3551): droppedPage sorted missing dropped.time before ISO timestamps, mutated the caller's dropped
// array, miscounted remaining/next page sizes, ignored DROPPED_PAGE when limit is null, or broke tie ordering across equal timestamps.
test('droppedPage: sorts newest first without mutating input, puts missing times last, and computes bounded pages', () => {
  const mk = (repo, id, time) => ({ repo, id, dropped: time === undefined ? { why: 'expired' } : { why: 'expired', time } });
  const raw = [
    mk('b', 'old', '2026-12-01T00:00:00Z'),
    mk('b', 'tie', '2026-12-10T00:00:00Z'),
    mk('a', 'tie', '2026-12-10T00:00:00Z'),
    mk('a', 'no-time', undefined),
    mk('a', 'newest', '2026-12-15T00:00:00Z'),
    null,
    { repo: 'a', id: 'not-dropped' },
  ];
  const before = raw.slice();
  const p1 = droppedPage(raw, 2, 2);
  assert.deepEqual(raw, before, 'does not mutate input array');
  assert.deepEqual(p1.items.map((e) => `${e.repo}:${e.id}`), ['a:newest', 'a:tie']);
  assert.deepEqual({ total: p1.total, shown: p1.shown, remaining: p1.remaining, next: p1.next }, { total: 5, shown: 2, remaining: 3, next: 2 });

  const p2 = droppedPage(raw, 4, 2);
  assert.deepEqual(p2.items.map((e) => `${e.repo}:${e.id}`), ['a:newest', 'a:tie', 'b:tie', 'b:old']);
  assert.deepEqual({ total: p2.total, shown: p2.shown, remaining: p2.remaining, next: p2.next }, { total: 5, shown: 4, remaining: 1, next: 1 });

  const p3 = droppedPage(raw, 6, 2);
  assert.deepEqual(p3.items.map((e) => `${e.repo}:${e.id}`), ['a:newest', 'a:tie', 'b:tie', 'b:old', 'a:no-time']);
  assert.deepEqual({ total: p3.total, shown: p3.shown, remaining: p3.remaining, next: p3.next }, { total: 5, shown: 5, remaining: 0, next: 0 });

  const many = Array.from({ length: DROPPED_PAGE * 2 + 5 }, (_, i) => mk('a', `d${i}`, new Date(Date.UTC(2026, 11, 1) + i * 1000).toISOString()));
  const def = droppedPage(many, null);
  assert.deepEqual({ total: def.total, shown: def.shown, remaining: def.remaining, next: def.next }, { total: DROPPED_PAGE * 2 + 5, shown: DROPPED_PAGE, remaining: DROPPED_PAGE + 5, next: DROPPED_PAGE });
  const empty = droppedPage(null);
  assert.deepEqual({ ...empty, items: [...empty.items] }, { items: [], total: 0, shown: 0, remaining: 0, next: 0 });
});

const { isStuckHarm, sortHarms, filterDropped, splitAreas } = parts['heals-cards']();
// Bug it catches (#3667): Dropped & Harm failed to promote stuck harm cards (blocked / no record) above in-flight or
// expired-relisted harm cards, or filterDropped / splitAreas misclassified reasons, search queries or thresholds.
test('isStuckHarm, sortHarms, filterDropped and splitAreas: stuck harm first, filtered history, ready vs below split', () => {
  const mkH = (id, state, time, again = true) => ({ repo: 'sample', id, dropped: { why: 'harm', state, time }, again });
  const fly = mkH('fly', 'in flight', '2026-12-17T10:00:00Z');
  const blk = mkH('blk', 'blocked', '2026-12-15T10:00:00Z');
  const nor = mkH('nor', 'no record', '2026-12-16T10:00:00Z');
  const rel = mkH('rel', 'blocked', '2026-12-17T11:00:00Z', false);
  assert.deepEqual([fly, blk, nor, rel].map(isStuckHarm), [false, true, true, false]);
  assert.deepEqual(sortHarms([fly, blk, rel, nor]).map((e) => e.id), ['nor', 'blk', 'rel', 'fly']);

  const gone = [
    { repo: 'sample', id: 'g1', issue: 42, card: 'c-42', finding: 'src/a.js:1 lags', dropped: { why: 'harm', time: '2026-12-16T00:00:00Z' } },
    { repo: 'sample', id: 'g2', issue: 99, card: 'c-99', finding: 'src/b.js:2 fixed', dropped: { why: 'fixed', time: '2026-12-16T00:00:00Z' } },
    { repo: 'sample', id: 'g3', issue: 0, card: 'c-0', finding: 'src/c.js:3 old', dropped: { why: 'expired', time: '2026-12-16T00:00:00Z' } },
  ];
  assert.deepEqual(filterDropped(gone, { why: 'fixed' }).map((e) => e.id), ['g2']);
  assert.deepEqual(filterDropped(gone, { q: '#42' }).map((e) => e.id), ['g1']);
  assert.deepEqual(filterDropped(gone, { q: 'c-0', why: 'expired' }).map((e) => e.id), ['g3']);
  assert.deepEqual(filterDropped(gone, { q: 'c-0', why: 'fixed' }).map((e) => e.id), []);

  const sp = splitAreas([{ area: 'big', rs: Array(10).fill(1) }, { area: 'small', rs: Array(9).fill(1) }], 10);
  assert.deepEqual([...sp.ready.map((a) => a.area)], ['big']);
  assert.deepEqual([...sp.below.map((a) => a.area)], ['small']);
});
