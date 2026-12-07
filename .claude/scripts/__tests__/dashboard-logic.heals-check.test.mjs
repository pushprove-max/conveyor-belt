// SPDX-License-Identifier: Apache-2.0
// The Self-heals check's record as the Board reads and draws it (parts/heals-check.js recOf, fixedOf, stepOf, splitOf,
// readBy), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/heals-check.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const { recOf, fixedOf, stepOf, splitOf, readBy } = parts['heals-check']({ num });

// Bug it catches: a Board that serves its last good data.js from before the steps were named first and second reads
// models.first and finds none, so it shows "2 fixed of 0", progress at zero, no open split, and credits the first
// reader alone for a second reader's verdict.
test('recOf: a project check with haiku and sonnet names draws the same counts, progress, split and readers', () => {
  const old = {
    state: 'done', usd: 0.18, counts: { fixedDropped: 2, open: 7 },
    steps: [{ name: 'haiku', done: 9, of: 9 }, { name: 'sonnet', done: 2, of: 2 }, { name: 'files', done: 2, of: 2 }],
    models: { haiku: { entries: 9, open: 7, usd: 0.03 }, sonnet: { entries: 2, open: 0, usd: 0.15 } },
  };
  const rec = recOf({ repo: 'r', check: old });
  assert.equal(fixedOf(rec), '2 fixed of 9');
  assert.deepEqual({ ...stepOf(rec, 'first') }, { done: 9, of: 9 });
  assert.deepEqual({ ...stepOf(rec, 'second') }, { done: 2, of: 2 });
  assert.equal(splitOf(rec), '7 Haiku · 0 Sonnet');
  assert.equal(readBy({ by: 'sonnet' }), 'Haiku, then Sonnet');
  assert.equal(readBy({ by: 'haiku' }), 'Haiku');
  assert.equal(readBy({ by: 'second' }), 'Haiku, then Sonnet');
  // A record with both names keeps the new one's counts.
  assert.equal(fixedOf(recOf({ check: { state: 'done', models: { haiku: { entries: 1 }, first: { entries: 3 } } } })), '0 fixed of 3');
});
