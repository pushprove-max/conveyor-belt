// SPDX-License-Identifier: Apache-2.0
// The demo's capture script (docs/demo/capture-board.js) films Control Tower v2 through docs/demo/board-views.js: each
// view's address, the page's ready state there and the elements its beats act on. Here v2's page in jsdom, fed the
// demo timeline's own snapshot at the beat's story second, opens each address. Bug each case catches: the script
// opens an address v2 sends to another view, waits on a ready state v2 never reaches at that view (it hangs), or acts
// on an element v2 has not (the old Board's #tab-overview) or keeps hidden there (a Rules row of another group).
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { v2 } from './dashboard-view.ct2-helpers.mjs';
import { deliver, next, settle } from './dashboard-view.helpers.mjs';
import { address, ready, SEL, testOpened, testRow } from '../../../docs/demo/board-views.js';
import { createTimeline, TEST_ANSWERS } from '../../../docs/demo/timeline.js';

// v2 at view key, the timeline's snapshot at story second t delivered; the case closes it.
async function at(key, t) {
  const w = v2({ query: new URL(address('https://dash.test', key)).search });
  deliver(w, createTimeline().snapshot(t));
  await settle();
  assert.ok(w.document.querySelector(ready(key)), `${key}: ready (${ready(key)}) at ${w.location.href}`);
  return w;
}
// sel matches an element the view shows: not in a panel the view leaves out (data-ct-off) nor under a hidden part.
function shown(w, sel) {
  const el = w.document.querySelector(sel);
  assert.ok(el, `${sel}: on the page at ${w.location.href}`);
  assert.equal(el.closest('[data-ct-off]'), null, `${sel}: in a panel the view shows`);
  assert.equal(el.closest('[hidden]'), null, `${sel}: not hidden`);
  return el;
}
const click = async (w, sel) => { shown(w, sel).dispatchEvent(new w.MouseEvent('click', { bubbles: true })); await settle(); };

// Beats 4 to 6 (t0 2: #44 blocked), then beat 5's end: the clip waits, after story second 16.5, for #41's row to go
// from the belt (landed and pushed). On v2 the Landed panel the old Board's beat waited on is on another view and not
// drawn here, so that wait timed out.
test('Live Floor: the belt and its rows, Retry in the Action Dock, then #41 off the belt once landed', async () => {
  const on41 = (w) => Array.from(w.document.querySelectorAll(SEL.beltRows)).some((li) => li.textContent.includes('#41'));
  const w = await at('live', 2);
  try {
    for (const sel of [SEL.belt, SEL.beltTitle, SEL.beltRows, SEL.retry]) shown(w, sel);
    assert.ok(on41(w), '#41 is on the belt at story second 2');
    next(w, createTimeline().snapshot(17));
    await settle();
    assert.ok(!on41(w), '#41 has left the belt by story second 17');
  } finally { w.close(); }
});

// Beat 7: cards at once raised (Rules › Belt), the builder model picked and saved (Rules › Models), then Queue's
// Held & Queued, where #45's card takes the arrow keys.
test('Rules › Belt, then Models, then Queue: each control of beat 7 is shown where the beat acts on it', async () => {
  const w = await at('rulesBelt', 3);
  try {
    shown(w, SEL.capUp);
    await click(w, SEL.modelsGroup);
    const model = shown(w, SEL.builderModel);
    assert.ok(Array.from(model.options).some((o) => o.value === 'claude-opus-5-5'), 'the beat picks claude-opus-5-5');
    model.value = 'claude-opus-5-5';
    model.dispatchEvent(new w.Event('change', { bubbles: true }));
    await settle();
    shown(w, SEL.builderSave);
    await click(w, SEL.queueNav);
    assert.ok(w.document.querySelector(ready('queue')), `Queue's ready state after its nav (${w.location.href})`);
    shown(w, SEL.heldCard);
  } finally { w.close(); }
});

// Beat 8.
test('Rules › Queue: P2 and follow-ups are shown', async () => {
  const w = await at('rulesQueue', 3);
  try {
    shown(w, SEL.ruleP2);
    shown(w, SEL.ruleFollowups);
  } finally { w.close(); }
});

// The tests beat: each file of TEST_ANSWERS opens, and its action (Explain under More, Judge on the row) is there.
test('Tests › File Explorer: each file of the beat opens to its action', async () => {
  const w = await at('tests', 3);
  try {
    for (const [how, { file }] of Object.entries(TEST_ANSWERS)) {
      await click(w, testRow(file));
      if (how === 'explain') await click(w, testOpened(file, '[data-act="more"]'));
      assert.ok(w.document.querySelector(testOpened(file, `[data-act="${how}"]`)), `${file}: its ${how} action`);
    }
  } finally { w.close(); }
});

// The README's Belt 3D clip waits for the panel's canvas under the ready state (jsdom draws no canvas).
test('3D View: ready, with the Belt 3D panel', async () => {
  const w = await at('belt3d', 3);
  try { shown(w, SEL.belt3d); } finally { w.close(); }
});

// A view the script names that board-views.js has not fails at once, not as a page that never gets ready.
test('board-views: an unknown view is refused by name', () => {
  assert.throws(() => address('https://dash.test', 'overview'), /no view overview/);
  assert.throws(() => ready('overview'), /no view overview/);
});
