// SPDX-License-Identifier: Apache-2.0
// Needs you's rules as data: shotsOf (parts/needs-shots.js), which screenshots a waiting card shows, each with its
// Before screenshot of the card's base commit. The part runs alone in a sandbox that only keeps what it registers.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const parts = {};
vm.runInNewContext(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'parts', 'needs-shots.js'), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { shotsOf } = parts['needs-shots']();
const A = 'a'.repeat(40), BASE = 'b'.repeat(40), AFTER = `${'c'.repeat(40)}.png`, BEFORE = `${'d'.repeat(40)}.png`;
const card = (shots) => ({ patch: A, shots: { patch: A, ...shots } });
const plain = (x) => JSON.parse(JSON.stringify(x));

// Bug: the approval read only each screenshot's file and never its beforeFile, so the owner saw no Before image.
test('shotsOf: a screenshot with a Before one of the base commit gives both, and the commit', () => {
  assert.deepEqual(plain(shotsOf(card({ baseCommit: BASE, shots: [{ file: AFTER, caption: 'pay/button.png', beforeFile: BEFORE }] }))),
    { base: BASE, list: [{ file: AFTER, caption: 'pay/button.png', before: BEFORE }] });
});
// Bugs: a beforeFile that is not a kept file's name (a path) was read as a file; a Before image with no commit, or a
// commit that is not a hash, was shown as if it showed the card's base, though it can show any earlier main.
test('shotsOf: a Before name not of a kept file, or no base commit, gives no Before image', () => {
  for (const [why, shots] of [
    ['a path as the Before name', { baseCommit: BASE, shots: [{ file: AFTER, caption: 'x', beforeFile: '../secret.png' }] }],
    ['no base commit', { shots: [{ file: AFTER, caption: 'x', beforeFile: BEFORE }] }],
    ['a base commit that is not a hash', { baseCommit: 'main', shots: [{ file: AFTER, caption: 'x', beforeFile: BEFORE }] }],
    ['an empty Before name', { baseCommit: BASE, shots: [{ file: AFTER, caption: 'x', beforeFile: '' }] }],
  ]) assert.deepEqual(plain(shotsOf(card(shots))), { base: null, list: [{ file: AFTER, caption: 'x', before: null }] }, why);
});
// Bug guarded: with two screenshots, the Before image of one was given to the other, or one with none hid the other's.
test('shotsOf: of two screenshots, each keeps its own Before image or none', () => {
  const second = `${'e'.repeat(40)}.png`;
  assert.deepEqual(plain(shotsOf(card({ baseCommit: BASE, shots: [{ file: AFTER, caption: 'a', beforeFile: BEFORE }, { file: second, caption: '' }] }))),
    { base: BASE, list: [{ file: AFTER, caption: 'a', before: BEFORE }, { file: second, caption: second, before: null }] });
});
// Bug guarded: screenshots kept for an older patch of the card, an empty list or none read showed as the change's.
test('shotsOf: screenshots of another patch, an empty list or none give nothing', () => {
  const none = { base: null, list: [] };
  assert.deepEqual(plain(shotsOf({ patch: A, shots: { patch: BASE, baseCommit: BASE, shots: [{ file: AFTER, beforeFile: BEFORE }] } })), none, 'another patch');
  assert.deepEqual(plain(shotsOf(card({ baseCommit: BASE, shots: [] }))), none, 'an empty list');
  assert.deepEqual(plain(shotsOf({ patch: A })), none, 'no shots');
  assert.deepEqual(plain(shotsOf({ patch: '', shots: { patch: '', shots: [{ file: AFTER }] } })), none, 'no kept patch');
});
