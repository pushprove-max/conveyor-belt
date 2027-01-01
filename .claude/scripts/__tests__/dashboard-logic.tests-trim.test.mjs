// SPDX-License-Identifier: Apache-2.0
// The rules of the Tests page's Trim Tests view, data alone (parts/tests-trim.js): what is chosen first and its model
// calls, the choice in force of each case, the times after the trim, the cards, and the result. The part file is run in
// a bare context that gives it only DASH_APP.part, so no page is built.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-trim.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({}); } } } });
const plain = (v) => JSON.parse(JSON.stringify(v));
const row = (file, sec, o = {}) => ({ file, lastRun: sec === null ? null : { sec, time: '2026-12-01T00:00:00Z' }, cases: ['one', 'two'], ...o });
const many = (dir, n, sec) => Array.from({ length: n }, (_, i) => row(`${dir}/f${i}.test.sh`, sec));
const ID = (n) => String(n).padStart(12, '0');
const c = (name, verdict, sec, o = {}) => ({ case: name, verdict, reason: 'why', sec, after: null, ...o });
const scan = (n, cases, o = {}) => ({ id: ID(n), state: 'done', fresh: true, whole: false, cases, ...o });
const reviewed = (rows, trim, picks = new Map()) => { const t = api.trimOf({ trim: { scanned: Object.keys(trim.files), ...trim } }); return api.reviewOf(api.filesOf(rows, t), rows, t, picks); };

// Bug it catches: a fast file or a part of a group chosen first, or more files than one look can take, each a paid call.
test('The slowest groups are chosen first, whole, up to 40 files', () => {
  const t = api.trimOf({}), rows = [...many('slow', 30, 200), ...many('mid', 9, 100), ...many('low', 5, 90), row('slow/fast.test.sh', 2), row('x.test.sh', null)];
  const first = api.firstOf(api.filesOf(rows, t));
  assert.equal(first.size, 39);
  assert.ok(!first.has('low/f0.test.sh') && !first.has('slow/fast.test.sh'));
  assert.equal(api.firstOf(api.filesOf(many('one', 60, 100), t)).size, 40, 'one group larger than the limit gives its slowest files');
});

// Bug it catches: the number before the press counted a file whose result is still valid, or missed one that changed.
test('The model calls are the chosen files with no valid result', () => {
  const trim = api.trimOf({ trim: { files: { 'a.test.sh': scan(1, []), 'b.test.sh': scan(2, [], { fresh: false }), 'c.test.sh': { id: ID(3), state: 'failed' } } } });
  const files = api.filesOf([row('a.test.sh', 5), row('b.test.sh', 6), row('c.test.sh', null), row('d.test.sh', 7)], trim);
  const got = api.chosenOf(files, new Set(['a.test.sh', 'b.test.sh', 'c.test.sh']), trim);
  assert.deepEqual([got.files.length, got.sec, got.untimed, got.calls], [3, 11, 1, 2]);
});

// Bug it catches: a choice saved for an old scan put on a new one, or a result already in a card shown for a second card.
test('A choice holds for its own scan, this page before the saved one; a result in a card is not shown again', () => {
  const rows = [row('a.test.sh', 5), row('b.test.sh', 6, { optimize: [{ issue: 9, state: 'building' }] })];
  const files = { 'a.test.sh': scan(1, [c('one', 'remove', 1), c('two', 'remove', 1), c('three', 'remove', 1)]), 'b.test.sh': scan(2, [c('one', 'keep', 1)]) };
  const draft = { groups: [{ files: [{ file: 'a.test.sh', id: ID(1), picks: { one: 'keep', two: 'keep' } }] }] };
  const card = { event: 'card', id: ID(7), issue: 9, files: [{ file: 'b.test.sh', id: ID(2) }] };
  const r = reviewed(rows, { files, draft, cards: [card] }, new Map([[`${ID(1)}|two`, 'direct']]));
  assert.deepEqual(plain(r.files.map((f) => [f.file, f.cases.map((x) => x.pick)])), [['a.test.sh', ['keep', 'direct', 'remove']]]);
  const other = { groups: [{ files: [{ file: 'a.test.sh', id: ID(8), picks: { one: 'keep' } }] }] };
  assert.equal(reviewed(rows, { files, draft: other }).files.find((f) => f.file === 'a.test.sh').cases[0].pick, 'remove');
  rows[1].optimize[0].state = 'closed';
  assert.equal(reviewed(rows, { files, cards: [card] }).files.length, 2, 'the card was closed, so its result can go in another card');
});

// Bug it catches: a file that could not be read shown with no word, or a changed file's old verdicts shown as valid.
test('A failed scan is an error with no verdict; a changed file shows nothing', () => {
  const r = reviewed([row('a.test.sh', 5), row('b.test.sh', 5)], { files: { 'a.test.sh': { id: ID(1), state: 'failed', reason: 'no' }, 'b.test.sh': scan(2, [], { fresh: false }) } });
  assert.deepEqual(plain([r.errors, r.files]), [[{ file: 'a.test.sh', reason: 'no' }], []]);
});

// Bug it catches: a file that the owner left out of the next scan stayed in the review, and its cases went in a card.
test('The review and the cards hold the files of the newest scan alone', () => {
  const files = { 'a.test.sh': scan(1, [c('one', 'remove', 1)]), 'b.test.sh': scan(2, [c('one', 'remove', 1)]), 'c.test.sh': { id: ID(3), state: 'failed', reason: 'no' } };
  const r = reviewed([row('a.test.sh', 5), row('b.test.sh', 5), row('c.test.sh', 5)], { files, scanned: ['b.test.sh'] });
  assert.deepEqual(plain([r.errors, api.cardsOf(r.files).groups.flatMap((g) => g.files.map((f) => f.file))]), [[], ['b.test.sh']]);
});

// Bug it catches: a time after the trim made from cases whose time nobody knows.
test('The time after the trim is given only when each time is known', () => {
  const f = (cases) => ({ sec: 200, cases: cases.map((x) => ({ ...x, pick: x.verdict })) });
  assert.equal(api.thenOf(f([c('a', 'keep', 20), c('b', 'direct', 30, { after: 5 }), c('d', 'remove', 50)])), 50);
  assert.equal(api.thenOf(f([c('a', 'keep', null), c('b', 'remove', 30)])), null);
  assert.equal(api.thenOf(f([c('a', 'keep', 20), c('b', 'direct', 30)])), null);
  assert.equal(api.thenOf(f([c('a', 'remove', null)])), 0);
  assert.equal(api.thenOf(f([c('a', 'keep', null)])), 200);
});

// Bug it catches: a card with files of two areas, more than three files, or a file with nothing to trim; or a card that
// sends the scan's verdict where the owner made another choice.
test('The cards hold the files of one area, three at most, with the owner\'s changes', () => {
  const rows = ['d', 'a', 'c', 'b', 'e'].map((n) => row(`t/${n}.test.sh`, 5)).concat(row('u/z.test.sh', 1));
  const files = Object.fromEntries(rows.map((r, i) => [r.file, scan(i, [c('one', r.file === 't/e.test.sh' ? 'keep' : 'remove', 1)])]));
  const r = reviewed(rows, { files, areas: { 'u/z.test.sh': 'Landing' } }, new Map([[`${ID(0)}|one`, 'direct']]));
  const got = plain(api.cardsOf(r.files)).groups.map((g) => [g.name, g.files.map((f) => f.file)]).sort();
  assert.deepEqual(got, [['Landing', ['u/z.test.sh']], ['t, part 1', ['t/a.test.sh', 't/b.test.sh', 't/c.test.sh']], ['t, part 2', ['t/d.test.sh']]]);
  const d = api.cardsOf(r.files).groups.flatMap((g) => g.files).find((f) => f.file === 't/d.test.sh');
  assert.deepEqual(plain(d), { file: 't/d.test.sh', id: ID(0), sec: 5, picks: { one: 'direct' } });
  assert.equal(api.savedOf(r.files).groups.flatMap((g) => g.files).length, 6, 'Save for later keeps each file, also one with only Keep');
});

// Bug it catches: Now gave a saving before the trimmed file ran again, or the removed tests of a card that has not
// landed showed with Put back.
test('The result counts a file with its new time only after a run that follows the landing', () => {
  const rows = [row('a.test.sh', 30, { lastRun: { sec: 30, time: '2026-12-03T00:00:00Z' }, optimize: [{ issue: 1, state: 'landed', landed: '2026-12-02T00:00:00Z' }] }),
    row('b.test.sh', 50), row('c.test.sh', 70, { optimize: [{ issue: null, id: 'x', state: 'building' }] })];
  const line = (o) => ({ event: 'card', time: '2026-12-01T00:00:00Z', ...o });
  const r = api.resultOf(rows, api.trimOf({ trim: { cards: [
    line({ id: ID(1), issue: 1, files: [{ file: 'a.test.sh', sec: 100, removed: [{ case: 'one', reason: 'r' }, { case: 'two', reason: 'r' }] }, { file: 'b.test.sh', sec: 60, removed: [] }] }),
    line({ id: ID(2), card: 'x', time: '2026-12-02T12:00:00Z', files: [{ file: 'c.test.sh', sec: 70, removed: [{ case: 'no', reason: 'r' }] }] }),
    { event: 'back', id: ID(3), of: ID(1), file: 'a.test.sh', case: 'two', issue: 5 }] } }));
  assert.deepEqual([r.before, r.now, r.waiting, plain(r.cards.map((x) => x.state))], [230, 160, 1, ['building', 'landed']]);
  assert.deepEqual(plain(r.removed.map((x) => [x.case, x.back?.state ?? null])), [['one', null], ['two', 'open']]);
});
