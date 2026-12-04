// SPDX-License-Identifier: Apache-2.0
// Needs you's screenshot pairs as data: pairShots (parts/needs-shots.js) turns shotsOf()'s list into Before/After
// pairs and single screenshots. The part runs alone in a sandbox that only keeps what it registers.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const parts = {};
vm.runInNewContext(fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'parts', 'needs-shots.js'), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const { pairShots } = parts['needs-shots']();
const plain = (x) => JSON.parse(JSON.stringify(x));
const F = (c) => `${c.repeat(40)}.png`;
const shot = (c, caption, before = null) => ({ file: F(c), caption, before });
const one = (c, caption) => ({ file: F(c), caption });
// How a pair was made, as the Compare dialog's Auto-paired chip names it.
const SUF = 'suffix (.before / .after)', DIR = 'folder (before/ + after/)';

// Bug: suffix names were shown as unrelated screenshots, and keepshots()'s C sort (after before before) put the After
// image first. 8 files (keepshots()'s cap) give 4 pairs, each Before first, in the order of their first file.
test('pairShots: <name>.before/.after pairs, Before first, in the order of the first file', () => {
  const list = [shot('1', 'a.after.png'), shot('2', 'a.before.png'), shot('3', 'b.after.png'), shot('4', 'b.before.png'),
    shot('5', 'c.after.png'), shot('6', 'c.before.png'), shot('7', 'm/d.after.jpg'), shot('8', 'm/d.before.jpg')];
  assert.deepEqual(plain(pairShots(list)), [
    { pair: true, name: 'a.png', via: SUF, before: one('2', 'a.before.png'), after: one('1', 'a.after.png'), same: false },
    { pair: true, name: 'b.png', via: SUF, before: one('4', 'b.before.png'), after: one('3', 'b.after.png'), same: false },
    { pair: true, name: 'c.png', via: SUF, before: one('6', 'c.before.png'), after: one('5', 'c.after.png'), same: false },
    { pair: true, name: 'm/d.jpg', via: SUF, before: one('8', 'm/d.before.jpg'), after: one('7', 'm/d.after.jpg'), same: false },
  ]);
});
// Bug: files under before/ and after/ folders were not paired, at the top or under another folder.
test('pairShots: before/<x> and after/<x> pair, also under a folder', () => {
  assert.deepEqual(plain(pairShots([shot('1', 'after/x.png'), shot('2', 'm/after/y.png'), shot('3', 'before/x.png'), shot('4', 'm/before/y.png')])), [
    { pair: true, name: 'x.png', via: DIR, before: one('3', 'before/x.png'), after: one('1', 'after/x.png'), same: false },
    { pair: true, name: 'm/y.png', via: DIR, before: one('4', 'm/before/y.png'), after: one('2', 'm/after/y.png'), same: false },
  ]);
});
// Bug: an Option B Before image of the base commit (beforeFile) was lost, or was paired again by its name.
test('pairShots: a screenshot with its own Before image is a pair of its own', () => {
  assert.deepEqual(plain(pairShots([shot('1', 'x.after.png', F('9')), shot('2', 'x.before.png')])), [
    { pair: true, name: 'x.after.png', via: 'Option B (beforeFile)', before: one('9', 'x.after.png'), after: one('1', 'x.after.png'), same: false },
    { pair: false, shot: one('2', 'x.before.png') },
  ]);
});
// Bug: two screenshots for one side of a pair (before/x.png and x.before.png) replaced each other, so one was not
// shown; a side with no other was dropped.
test('pairShots: a second screenshot for a taken side and a side alone stay single, none dropped', () => {
  assert.deepEqual(plain(pairShots([shot('1', 'before/x.png'), shot('2', 'x.before.png'), shot('3', 'after/x.png'), shot('4', 'y.before.png'), shot('5', 'z.png')])), [
    { pair: true, name: 'x.png', via: DIR, before: one('1', 'before/x.png'), after: one('3', 'after/x.png'), same: false },
    { pair: false, shot: one('2', 'x.before.png') },
    { pair: false, shot: one('4', 'y.before.png') },
    { pair: false, shot: one('5', 'z.png') },
  ]);
});
// Bug: a name that is not a kept file's (a path, or no content hash) was read as a file, as an After or as a Before.
test('pairShots: names that SHOT refuses are not shown, and a refused Before name pairs by path', () => {
  assert.deepEqual(plain(pairShots([{ file: '../secret.png', caption: 'a.after.png' }, { file: 'x.png', caption: 'a.before.png' },
    shot('1', 'b.after.png', '../b.png'), shot('2', 'b.before.png'), null, { caption: 'c.png' }])), [
    { pair: true, name: 'b.png', via: SUF, before: one('2', 'b.before.png'), after: one('1', 'b.after.png'), same: false },
  ]);
});
// Bug: a Before image that is the same file as its After one (each file is named by its content) was shown as a
// change, not as "No visible change".
test('pairShots: a pair of one image is the same, for beforeFile === file and for a name pair', () => {
  assert.deepEqual(plain(pairShots([shot('1', 'p.png', F('1')), shot('2', 'q.after.png'), shot('2', 'q.before.png')])).map((g) => g.same), [true, true]);
});
// Bug: no list, an empty one or one that is not a list broke the row.
test('pairShots: no screenshots gives no groups', () => {
  for (const x of [undefined, null, [], {}, 'a.before.png']) assert.deepEqual(plain(pairShots(x)), [], String(x));
});
