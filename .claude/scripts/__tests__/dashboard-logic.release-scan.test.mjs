// SPDX-License-Identifier: Apache-2.0
// The Diff Scan's rule that uses no page (parts/release-scan.js split()): which warnings its table shows and which
// "N dismissed ›" lists, from a scan's patternWarnings and what the page last sent. The part is run in a bare context
// that gives it only DASH_APP.part, so no page is built.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/release-scan.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({}); } } } });
const A = { kind: 'pattern', id: 'test-sleep', severity: null, file: 'a.test.sh', line: 2, summary: 's' };
const B = { kind: 'trap', id: 'raw-realpath', severity: null, file: 'b.sh', line: 3, summary: 'r' };
const key = (x) => `${x.id}@${x.file}:${x.line}`;
// split() as plain data in this realm (an array of the vm's realm has another Array.prototype, so deepEqual refuses
// it): each shown warning's id, each dismissed one's id and reason.
const where = (pw, marks = new Map()) => {
  const o = api.split(pw, marks, key);
  return { shown: Array.from(o.shown, (p) => p.id), gone: Array.from(o.gone, (g) => [g.p.id, g.why]) };
};

// Bug it catches: a dismissed warning drawn in the table, or one of the scan's dismissedItems shown without its reason.
test('split: items in the table, dismissedItems in the dismissed list with their reason', () => {
  assert.deepEqual(where({ items: [A], dismissedItems: [{ ...B, why: 'portable' }] }), { shown: ['test-sleep'], gone: [['raw-realpath', 'portable']] });
});

// Bug it catches (review E2): Keep on a warning that a scan of the same commit moved to dismissedItems after the page
// dismissed it: the page dropped its own dismissal but did not mark it kept, so it stayed in "1 dismissed ›".
test('split: a Keep sent wins over a scan that lists the warning as dismissed', () => {
  const pw = { items: [], dismissedItems: [{ ...A, why: 'on purpose' }] };
  assert.deepEqual(where(pw, new Map([[key(A), { gone: false }]])), { shown: ['test-sleep'], gone: [] });
});

// Bug it catches: a Dismiss sent that leaves the row in the table until the next scan, or loses the reason sent.
test('split: a Dismiss sent wins over a scan that lists the warning in items', () => {
  assert.deepEqual(where({ items: [A, B] }, new Map([[key(A), { gone: true, why: 'waits' }]])), { shown: ['raw-realpath'], gone: [['test-sleep', 'waits']] });
});

// Bug it catches (self-heals entry h7bd44ba30890): tab A sent a Dismiss from the record of rev 0 and never drew the
// record of rev 1 with it dismissed; tab B's Keep took it back (rev 2). A's mark never agreed with the record, so A hid
// the warning for good and its Keep found no dismissal. A record of a rev other than the mark's drops the mark; one of
// the same rev (read before the write) keeps it.
test('split: a mark is dropped at a record written since it was sent, even one that disagrees', () => {
  const marks = new Map([[key(A), { gone: true, why: 'waits', rev: 0 }]]);
  assert.deepEqual(where({ items: [A], rev: 0 }, marks), { shown: [], gone: [['test-sleep', 'waits']] });
  assert.deepEqual(where({ items: [A], rev: 2 }, marks), { shown: ['test-sleep'], gone: [] });
  assert.equal(marks.size, 0);
});

// Bug it catches (review E2): a warning kept here that a later scan of the same commit lists in items drawn twice, or
// one the scan lists in both lists drawn in both.
test('split: each warning once, in items first', () => {
  assert.deepEqual(where({ items: [A] }, new Map([[key(A), { gone: false }]])), { shown: ['test-sleep'], gone: [] });
  assert.deepEqual(where({ items: [A], dismissedItems: [{ ...A, why: 'x' }] }), { shown: ['test-sleep'], gone: [] });
});

// Bug it catches: an item of another shape (no kind, no file) drawn as a row, or a scan with no lists that throws.
test('split: items of another shape and missing lists give nothing', () => {
  assert.deepEqual(where({ items: [{ kind: 'nope', file: 'x' }, { kind: 'trap' }], dismissedItems: null }), { shown: [], gone: [] });
  assert.deepEqual(where({}), { shown: [], gone: [] });
});
