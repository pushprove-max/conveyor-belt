// SPDX-License-Identifier: Apache-2.0
// The Diff Scan's total as data: scanTotal (parts/release-scan.js), the warnings over every project that releases,
// which the view's chip shows, and the rows its body draws for a project with no scan or a failed one. The part runs alone in a sandbox that only keeps what it registers. What the page does
// with it: dashboard-view.ct2-patterns.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const parts = {};
vm.runInNewContext(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'parts', 'release-scan.js'), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { scanTotal, diffPanel } = parts['release-scan']();
const { count } = diffPanel('release');
const rec = (repo, pw, releases = true) => ({ repo, release: { releases, ...(pw === undefined ? {} : { patternWarnings: pw }) } });
const pw = (count, o = {}) => ({ sha: 'b'.repeat(40), baseTag: 'v1.0.0', count, items: [], error: null, ...o });

// Bug it catches: the Diff Scan showed each project's count but no total, so two projects of one warning each never
// said "2 warnings" together.
test('scanTotal: the warnings of two projects that release add up', () => {
  assert.equal(scanTotal({ records: [rec('plugin', pw(1)), rec('shop', pw(1))] }), 2);
});

// Bug it catches: a total that counted what no row says it found: a project that does not release, a scan that failed
// or had no tag to scan from (each with a count), a count that is not a whole number, or a project with no scan.
test('scanTotal: no records, no scan, no tag, a failed scan, an odd count and a project not releasing add nothing', () => {
  assert.equal(scanTotal(null), 0, 'no data');
  assert.equal(scanTotal({ records: [] }), 0, 'no records');
  assert.equal(scanTotal({ records: [rec('a', undefined), rec('b', null), rec('c', pw(3, { baseTag: null })),
    rec('d', pw(3, { error: 'the diff scan ran over 15 seconds' })), rec('e', pw(1.5)), rec('f', pw(-2)), rec('g', pw(4), false),
    null, { repo: 'h' }, rec('i', pw(2, { error: '  ' }))] }), 2, 'only the scan of i, whose error is blank, counts');
});

// Bug it catches: a scan that timed out, or no scan at all, gave the Diff Scan a green "No scan warnings" total, the
// same as a scan that ran and found none. The heading shows no count then; with warnings, it counts them.
test('diffPanel count: no count for a failed, missing or clean scan; the warnings of the projects together', () => {
  assert.equal(count({ records: [rec('a', pw(1, { error: 'the diff scan ran over 15 seconds' }))] }), null, 'a failed scan');
  assert.equal(count({ records: [rec('a', undefined)] }), null, 'no scan');
  assert.equal(count({ records: [rec('a', pw(0))] }), null, 'a clean scan');
  assert.equal(count({ records: [rec('a', pw(1))] }), '1 warning');
  assert.equal(count({ records: [rec('a', pw(1)), rec('b', pw(1))] }), '2 warnings');
});

// Bug it catches: the body of the Diff Scan said a green "No scan warnings" (a chip, or the row's words) for a project
// with no scan or a scan that failed, though the heading's count stays empty. Drawn with a ctx of plain nodes: every
// chip asked for is kept, and the text of each node read.
test('diffPanel render: no scan or a failed scan draws no chip and no "no scan warnings", only why', () => {
  const node = (tag, cls = null, text = null) => ({ tag, cls, kids: text === null ? [] : [String(text)], dataset: {},
    append(...xs) { this.kids.push(...xs); }, prepend(...xs) { this.kids.unshift(...xs); }, appendChild(x) { this.kids.push(x); return x; },
    get textContent() { return this.kids.map((k) => (typeof k === 'string' ? k : k.textContent)).join(''); } });
  const chips = [];
  const ctx = { h: node, when: () => '08:00', text: { fill: (el, s) => { el.append(s); return el; } },
    chip: (t, tone) => { chips.push([t, tone]); return node('span', 'chip', t); }, patch: (el, xs) => el.append(...xs) };
  const el = node('div');
  // The failed scan has count 0, as lib/relscan.sh writes on every failure: a body that reads count 0 as a clean scan fails.
  diffPanel('release').render(el, { records: [rec('a', undefined), rec('b', pw(0, { error: 'the diff scan ran over 15 seconds' }))] }, ctx);
  assert.deepEqual(chips, [], 'no chip in the body');
  const rows = el.kids[0].kids.map((li) => li.textContent);
  assert.equal(rows.length, 2, `a row for each project: ${rows}`);
  assert.ok(rows.every((t) => !/no scan warnings/i.test(t)), `no row says no scan warnings: ${rows}`);
  assert.match(rows[0], /No diff scan yet/, 'the project with no scan says so');
  assert.match(rows[1], /failed, so it gave no warnings: the diff scan ran over 15 seconds/, 'the failed scan says why');
});
