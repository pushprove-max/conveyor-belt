// SPDX-License-Identifier: Apache-2.0
// The Diff Scan's rule that uses no page (parts/release-scan.js split()): which warnings its table shows and which
// Dismissed Warnings lists, from a scan's patternWarnings and what the page last sent. The part is run in a bare context
// that gives it only DASH_APP.part, so no page is built.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/release-scan.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({ list: (x) => (Array.isArray(x) ? x : []) }); } } } });  // list: as panels/release.js gives it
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

test('Scan filters leave hidden checks eligible but exclude cascades and filed hits from bulk actions', () => {
  const items = [A, B, { ...A, line: 5, filed: 12 }, { kind: 'cascade', file: 'a.test.sh' }];
  const { shown } = api.split({ items }, new Map(), key);
  const { visible, eligible, selectable } = api.scanChoices(shown, 'Pattern', 'A.TEST');
  assert.deepEqual(Array.from(visible, (p) => p.x.line), [2, 5]);
  assert.deepEqual(Array.from(eligible, (p) => p.x), [A, B]);
  assert.deepEqual(Array.from(selectable, (p) => p.x), [A]);
});

// Bug it catches (review E2): Keep on a warning that a scan of the same commit moved to dismissedItems after the page
// dismissed it: the page dropped its own dismissal but did not mark it kept, so it stayed in the dismissed list.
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

// Bug it catches (review E1): A dismissed, B dismissed, then B kept, before a refresh. The record of A's write (rev 2)
// still lists B in items; the old guess took it as B's first write and dropped B's mark at the next rev, so the record
// of B's Dismiss (rev 3) hid the kept B again. The Keep's answer names its write's rev (4): the mark holds below it.
test('split: a mark holds through records of other writes until the rev its own write gave', () => {
  const marks = new Map([[key(B), { gone: false, rev: 1, after: 4 }]]);
  assert.deepEqual(where({ items: [B], rev: 2 }, marks), { shown: ['raw-realpath'], gone: [] });
  assert.deepEqual(where({ items: [], dismissedItems: [{ ...B, why: 'x' }], rev: 3 }, marks), { shown: ['raw-realpath'], gone: [] }, 'the record of the Dismiss hid the kept warning');
  assert.deepEqual(where({ items: [B], rev: 4 }, marks), { shown: ['raw-realpath'], gone: [] });
  assert.equal(marks.size, 0, 'the mark outlived the record of its own write');
});

// Bug it catches (review E2): Dismiss (rev 2), Keep (rev 3), then another tab's Dismiss (rev 4) before a refresh.
// Below after (rev 2, this page's own Dismiss), the Keep mark must hold (old split() dropped it because rev !== 1);
// from after on (rev 4, another tab's newer dismissal), the mark drops and the store's dismissal wins.
test('split: a Keep mark holds at the Dismiss rev before after, then yields to another tab\'s newer dismissal past after', () => {
  const marks = new Map([[key(A), { gone: false, rev: 1, after: 3 }]]);
  assert.deepEqual(where({ items: [], dismissedItems: [{ ...A, why: 'first' }], rev: 2 }, marks), { shown: ['test-sleep'], gone: [] });
  assert.equal(marks.size, 1);
  assert.deepEqual(where({ items: [], dismissedItems: [{ ...A, why: 'again' }], rev: 4 }, marks), { shown: [], gone: [['test-sleep', 'again']] });
  assert.equal(marks.size, 0);
});

// Bug it catches: a mark dropped by a record that came before the command's answer, which may have been read before
// the write: the warning went back to where it was until the next record.
test('split: a mark whose answer has not come holds at any record', () => {
  const marks = new Map([[key(A), { gone: true, why: 'waits', rev: 1, wait: true }]]);
  assert.deepEqual(where({ items: [A], rev: 9 }, marks), { shown: [], gone: [['test-sleep', 'waits']] });
  assert.equal(marks.size, 1);
});

// Bug it catches (self-heals entry h351b0aaf5965): Dismiss at rev 1 (rev 2 returned), then Keep before rev 2 arrives
// whose HTTP 200 body is lost (after is null). split() dropped the Keep mark on the stale rev 1 record (was.gone ===
// e.gone), and on rev 2 (was.rev !== pw.rev), so rev 2 hid the warning until rev 3 came.
test('split: a Keep mark with a lost reply body holds past rev 1 and Dismiss rev 2 until rev 3', () => {
  const dismissMark = { gone: true, why: 'x', rev: 1, wait: false, after: 2 };
  const keepMark = { gone: false, rev: 1, wait: false, after: null, prev: dismissMark };
  const marks = new Map([[key(A), keepMark]]);
  assert.deepEqual(where({ items: [A], rev: 1 }, marks), { shown: ['test-sleep'], gone: [] });
  assert.equal(marks.size, 1, 'stale rev 1 dropped the Keep mark');
  assert.deepEqual(where({ items: [], dismissedItems: [{ ...A, why: 'x' }], rev: 2 }, marks), { shown: ['test-sleep'], gone: [] }, 'Dismiss rev 2 hid the kept warning');
  assert.equal(marks.size, 1, 'Dismiss rev 2 dropped the Keep mark');
  assert.deepEqual(where({ items: [A], rev: 3 }, marks), { shown: ['test-sleep'], gone: [] });
  assert.equal(marks.size, 0, 'Keep rev 3 did not drop the mark');
});

// Bug it catches (review E1, E2): a rev misread from the command's answer (commands/release-scan.sh's last line), or a
// rev taken from an answer that names none.
test('sentRev: the rev the answer of release-scan dismiss or keep names, null for none', () => {
  assert.equal(api.sentRev("conveyor: release-scan: test-sleep at a.test.sh:2 is no longer dismissed: the next diff scan gives it again (the run's record: rev 1765270000123)"), 1765270000123);
  assert.equal(api.sentRev('conveyor: release-scan: dismissed test-sleep at a.test.sh:2: the diff scan leaves it out while that line stays as it is'), null);
});

// Bug it catches (review E4): release-prep replaces the run record before it scans, so while it read the commits the
// row said "No diff scan yet" though a scan had run before.
test('noScanText: a release-prep run with no scan yet is named, not "No diff scan yet"', () => {
  const t = api.noScanText({ suites: [{ kind: 'release', step: 'release-prep', version: '1.3.0', patternWarnings: null }] });
  assert.ok(!t.includes('No diff scan yet'), t);
  assert.match(t, /`release-prep 1\.3\.0`, has written no diff scan yet/);
  assert.match(api.noScanText({ suites: [] }), /^No diff scan yet:/);
});

// Bug it catches (review E3): a bookmark with ?project= of a project the host no longer has, which the Board takes as
// no pick (ctx.only() null), still filtered the head notices by that name, so the project left lost its nightly chip.
test('inView: a ?project= the Board takes as no pick keeps every notice; a pick keeps its own', () => {
  const chips = [{ dataset: { repo: 'sample' } }, { dataset: { repo: 'widgetshop' } }];
  const repos = (cs) => Array.from(cs, (c) => c.dataset.repo);
  assert.deepEqual(repos(api.inView({ only: () => null, param: () => 'gone-project' }, chips)), ['sample', 'widgetshop']);
  assert.deepEqual(repos(api.inView({ only: () => 'sample', param: () => 'sample' }, chips)), ['sample']);
});
