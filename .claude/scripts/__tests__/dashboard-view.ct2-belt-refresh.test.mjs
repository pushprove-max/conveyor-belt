// SPDX-License-Identifier: Apache-2.0
// What a refresh of the belt keeps and draws again on the page: the Card Inspector's review blocks (parts/belt-inspect.js
// drawReviews) and Belt 3D's open details (panels/belt3d.js details). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { cases, deliver, next, full, iso, settle, expand, P, T0 } from './dashboard-view.helpers.mjs';
import { v2, shown, inspectSteps, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: the review block was keyed on the whole review, and the snapshot turns a NO-GO review's fixed from
// false to true once its fix starts (track.jq reviews), so the open Inspector put a new block in its place: the block
// flashed and a control in it lost the keyboard. No part of the block draws fixed.
test('Card Inspector: a review keeps its block when its fix starts', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  c.reviews[0].fixed = false;
  deliver(w, d);
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="reviews"]').click();
  const was = $(w, '#card-inspect .insp-body > section.insp-review');
  assert.ok(was, 'the Reviews tab draws the NO-GO review');
  const d2 = full();
  d2.panels.belt.data.cards[0].reviews[0].fixed = true;
  next(w, d2);
  assert.equal($(w, '#card-inspect .insp-body > section.insp-review'), was, 'the review block is the same node after its fix started');
});

// Belt 3D with its floor stubbed: no WebGL in jsdom, so the scene is a stub that hands the page its pick().
const SCENE = `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
  window.DASH_BELT3D_SCENE = { createScene(o) { window.b3pick = o.pick; return { frame() { return true; }, resize() {} }; } };`;

// Bug it catches: the open details' signature left out the state of each card the open card waits on, so when only
// #20 changed (picked: from Queued onto the belt) the details of #24, which waits on it, kept the Queued chip.
test('Belt 3D: open details show the new state of the card it waits on', async () => {
  const w = v2({ tab: 'belt3d', extra: SCENE }), d = full();
  expand(w, 'belt3d');
  deliver(w, d);
  await settle();  // the scene's module promise (load()) hands the page its pick()
  w.b3pick('sample#24');
  const chip = () => $(w, '.b3-detail .b3-dep .chip, .b3-detail .b3-dep [class*="chip"]');
  assert.equal(chip().textContent.trim(), 'Queued', 'before: #20 is queued');
  const d2 = full(), b = d2.panels.belt3d.data;
  b.queue.next.shift();
  b.belt.push({ repo: 'sample', card: 'c8-20', issue: 20, title: 'Next up', url: `${P}/20`, step: 'build', stepAt: iso(T0 - 60000), landed: false, waitsOn: null, usd: null, turns: null, reviews: [] });
  next(w, d2);
  assert.notEqual(chip().textContent.trim(), 'Queued', 'after #20 was picked, the details of #24 still say Queued');
  assert.match(chip().textContent, /Build/, 'the chip says the step #20 is in now');
});
