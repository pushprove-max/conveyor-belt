// SPDX-License-Identifier: Apache-2.0
// Needs you on Control Tower v2's page (index.html): the project's own screenshots of a visible change, beside its
// Approve (#308), where Compare opens a modal. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { panel, deliver, next, full, cases, read, cssAt } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const A = 'a'.repeat(40), B = 'b'.repeat(40), PNG = `${'c'.repeat(40)}.png`;
// The waiting card c1-12 with its kept patch's hash and the screenshots kept for the patch <kept>.
function data(kept) {
  const d = full();
  Object.assign(d.panels.needs.data.cards.waiting[0], { patch: A, shots: { patch: kept, shots: [{ file: PNG, caption: 'pay/button.png' }] } });
  return d;
}
const row = (w) => panel(w, 'needs').querySelector('li[data-key="waiting:c1-12"]');

// Bugs this guards: the owner approved a visible change from text alone, though the project's run had made
// screenshots of it; an image kept for an older patch of the card was shown as the change being approved, or stayed
// on the row once the card's patch was no longer the one it was made from.
test('Needs you: a waiting card shows its screenshots above Approve, and none kept for another patch', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, data(B));
  assert.ok(row(w).querySelector('.yes button[data-act="approve"]'), 'the approval is there');
  assert.equal(row(w).querySelector('img'), null, 'no screenshot of an older patch is shown');
  next(w, data(A));
  const img = row(w).querySelector('.yes-shots img');
  assert.ok(img, 'the screenshot is shown');
  assert.equal(img.getAttribute('src'), `shot?repo=sample&card=c1-12&file=${PNG}`, 'read from the page\'s own server, by card and content name');
  assert.equal(img.alt, 'pay/button.png');
  assert.equal(row(w).querySelector('.yes-shots figcaption').textContent, 'pay/button.png');
  assert.equal(row(w).querySelector('.yes-shots').nextElementSibling, row(w).querySelector('.yes'), 'beside the approval, just above it');
  next(w, data(B));
  assert.equal(row(w).querySelector('.yes-shots'), null, 'a screenshot of another patch goes from the kept row');
});

// Bug: the approval loaded only each screenshot's file, never its beforeFile, so the owner saw the change with no
// Before image, and nothing said which main a Before image shows (baseCommit: an earlier main than now).
test('Needs you: a screenshot with a Before one shows both, the Before first, and names the base commit', () => {
  const w = v2({ tab: 'overview' }), BEFORE = `${'d'.repeat(40)}.png`, d = data(A);
  Object.assign(d.panels.needs.data.cards.waiting[0].shots, { baseCommit: B, shots: [{ file: PNG, caption: 'pay/button.png', beforeFile: BEFORE }] });
  deliver(w, d);
  const imgs = [...row(w).querySelectorAll('.yes-shots li.shot img')];
  assert.deepEqual(imgs.map((i) => [i.getAttribute('src'), i.alt]), [
    [`shot?repo=sample&card=c1-12&file=${BEFORE}`, 'Before: pay/button.png'],
    [`shot?repo=sample&card=c1-12&file=${PNG}`, 'After: pay/button.png'],
  ], 'the Before image of the base commit, then the After one, in one item');
  const code = row(w).querySelector('.yes-shots p.row-meta code');
  assert.equal(code && code.textContent, B.slice(0, 12), 'the base commit the Before images show, as a code span');
});

// The waiting card's data with two name pairs from the project's run: pay (two images, C-sorted, After first) and
// nav (one image as both sides).
function pairs() {
  const d = data(A), SAME = `${'e'.repeat(40)}.png`;
  d.panels.needs.data.cards.waiting[0].shots.shots = [{ file: PNG, caption: 'pay.after.png' }, { file: SAME, caption: 'pay.before.png' },
    { file: SAME, caption: 'nav.after.png' }, { file: SAME, caption: 'nav.before.png' }];
  return d;
}
const button = (el, text) => [...el.querySelectorAll('button')].find((b) => b.textContent === text);

// Bugs: a <name>.before/.after pair from the project's run showed as two unrelated screenshots, the After first (C
// sort), with no name; a pair of one image did not say "No visible change"; the comparison opened in the row, not in
// the mockup's wide Compare dialog; the curtain had no name a screen reader reads, no Before and After labels, or its
// slider moved the line but left the After image cut where it was.
test('Needs you v2: a name pair shows its name, Before then After, and Compare opens the Curtain slider dialog', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, pairs());
  const items = [...w.document.querySelectorAll('li[data-key="waiting:c1-12"] .yes-shots li.shot-pair')];
  assert.equal(items.length, 2, 'two pairs, not four screenshots');
  assert.deepEqual([...items[0].querySelectorAll('.shot-head > :not(button)')].map((x) => x.textContent), ['pay.png', 'Before / After']);
  assert.deepEqual([...items[0].querySelectorAll('img')].map((i) => i.alt), ['Before: pay.before.png', 'After: pay.after.png']);
  assert.deepEqual(items.map((li) => li.querySelector('.chip-warn')?.textContent ?? null), [null, 'No visible change']);
  assert.equal(items[0].querySelector('input'), null, 'no slider in the row');
  const open = button(items[0], 'Compare');
  open.focus(); open.click();
  const dlg = $(w, '#overlay-bg #shot-compare');
  assert.ok(dlg && !dlg.hidden && !$(w, '#overlay-bg').hidden, 'the Compare dialog is open in the overlay slot');
  assert.deepEqual([dlg.getAttribute('role'), dlg.getAttribute('aria-modal'), dlg.getAttribute('aria-label'), dlg.classList.contains('wide')], ['dialog', 'true', 'Before / After: pay.png', true]);
  assert.equal(dlg.querySelector('.chip-info').textContent, 'Auto-paired (suffix (.before / .after))');
  button(dlg, 'Curtain slider').click();
  assert.ok(dlg.querySelector('.shot-split').hidden && !dlg.querySelector('.shot-curtain').hidden, 'the curtain view in place of the side by side one');
  assert.deepEqual([...dlg.querySelectorAll('.shot-stage .chip')].map((x) => x.textContent), ['After', 'Before'], 'the curtain names its sides');
  const range = dlg.querySelector('input[type="range"]');
  assert.equal(range.getAttribute('aria-label'), 'Curtain slider', 'the slider has its name');
  // The cuts of [Before, After]: each image shows on its own side of the slider only, so a Before image taller than
  // the After one does not show below it at 100%.
  const cuts = () => [...dlg.querySelectorAll('.shot-clip')].map((x) => x.style.clipPath);
  const move = (v) => { range.value = v; range.dispatchEvent(new w.Event('input')); };
  move('30');
  assert.deepEqual(cuts(), ['inset(0px 0px 0px 30%)', 'inset(0px 70% 0px 0px)'], 'the After image on the left 30%, the Before one on the rest');
  assert.deepEqual([dlg.querySelector('.shot-line').style.left, dlg.querySelector('.shot-pct').textContent], ['30%', 'After (30%)']);
  move('100');
  assert.deepEqual(cuts(), ['inset(0px 0px 0px 100%)', 'inset(0px 0% 0px 0px)'], 'at After 100%, no part of the Before image shows');
  button(dlg, 'Done').click();
  assert.ok(dlg.hidden && w.document.activeElement === open, 'Done closes it and gives the focus back to Compare');
});
// Bugs: a click on a pair's image opened the raw image in a new tab, not Compare (the mockup sends it to Compare); an
// open Compare kept showing screenshots that a refresh had found stale and taken off the row.
test('Needs you v2: a pair image opens Compare, and a refresh that drops the screenshots closes it', async () => {
  const w = v2({ tab: 'overview' });
  deliver(w, pairs());
  const thumb = w.document.querySelectorAll('li[data-key="waiting:c1-12"] li.shot-pair .shot-thumb')[1];
  assert.equal(thumb.closest('a'), null, 'not a link to the image');
  thumb.click();
  assert.ok(!$(w, '#shot-compare').hidden, 'the After image opens Compare');
  next(w, data(B));
  await Promise.resolve();
  assert.equal($(w, '#shot-compare'), null, 'the dialog of stale screenshots is gone');
  assert.ok($(w, '#overlay-bg').hidden, 'and the overlay slot is free');
});
// Bug (review F2): on index.html a click on a single screenshot (one with no pair) opened the raw image in a new tab, not
// the mockup's in-page dialog (M6652-6666) with the card's issue and project, the caption and Done.
test('Needs you v2: a single screenshot opens its dialog with the issue, project and caption; Done closes it', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, data(A));
  const item = w.document.querySelector('li[data-key="waiting:c1-12"] .yes-shots li.shot');
  assert.equal(item.querySelector('a'), null, 'not a link that opens the image in a new tab');
  const open = item.querySelector('button.shot-thumb');
  open.click();
  const dlg = $(w, '#shot-compare');
  assert.ok(dlg && !dlg.hidden, 'the dialog is open in the page');
  assert.equal(dlg.getAttribute('aria-label'), 'Screenshot: pay/button.png');
  assert.deepEqual([dlg.querySelector('.issue').textContent, dlg.querySelector('.shot-head').textContent.includes('sample')], ['#12', true], 'the issue and the project');
  assert.equal(dlg.querySelector('img').getAttribute('src'), `shot?repo=sample&card=c1-12&file=${PNG}`);
  assert.equal(dlg.querySelector('code.shot-name').textContent, 'pay/button.png', 'the caption');
  button(dlg, 'Done').click();
  assert.ok(dlg.hidden && w.document.activeElement === open, 'Done closes it and gives the focus back to the screenshot');
});
// A stylesheet test: jsdom lays nothing out, so the CSS a 1280 px window gets (cssAt) is put on the page and the open
// dialog's image's computed style is read. Bug it catches: the image was a stretched item of the dialog's flex column,
// so its width filled the column while max-height capped its height, and a 400 × 800 portrait screenshot lost its
// proportions. Centred, it keeps its own width, which max-height scales with its height.
test('Needs you v2: the single screenshot dialog keeps the image\'s proportions', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, data(A));
  w.document.querySelector('li[data-key="waiting:c1-12"] .yes-shots li.shot button.shot-thumb').click();
  const st = w.document.createElement('style');
  st.textContent = cssAt(1280);
  w.document.head.append(st);
  const img = $(w, '#shot-compare .sheet-body > img');
  assert.ok(img, 'the dialog has the image');
  assert.equal(w.getComputedStyle(img).alignSelf, 'center', 'not stretched across the column');
});
// A stylesheet test: jsdom lays nothing out, so the CSS a 350 px phone gets (cssAt) is put on the page and the
// thumbnail's computed style is read. Bug it catches: the thumbnail was 240px wide at most whatever its row, so in a
// row of a deck of the Action Dock on a 350 px phone (about 220px of room) it spilled out of the row.
test('Needs you v2: a screenshot thumbnail is never wider than its row on a narrow phone', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, data(A));
  const st = w.document.createElement('style');
  st.textContent = cssAt(350);
  w.document.head.append(st);
  const img = w.document.querySelector('li[data-key="waiting:c1-12"] .yes-shots li.shot img');
  assert.ok(img, 'the thumbnail is drawn');
  assert.equal(w.getComputedStyle(img).maxWidth, 'min(240px, 100%)', 'at most 240px, and at most its row');
  // The image's 100% is of its shot, a flex item: with no min-width 0 and max-width 100% the shot grows to the
  // image's own width, so the image's cap holds nothing.
  const shot = img.closest('li.shot');
  assert.equal(w.getComputedStyle(shot).minWidth, '0px', 'the shot can shrink below its image');
  assert.equal(w.getComputedStyle(shot).maxWidth, '100%', 'the shot is never wider than its row');
});
// Bug: the curtain's stage took its height from the Before image, so a taller After image was cut off at the bottom.
// A stylesheet rule: jsdom has no layout, so the test reads the rule that puts both images in one grid cell.
test('Needs you: the curtain stage stacks both images in one grid cell', () => {
  const css = read('app.css');
  assert.match(css, /^\.shot-stage \{[^}]*display: grid;/m);
  assert.match(css, /^\.shot-stage > \.shot-clip \{ grid-area: 1 \/ 1; \}/m);
});
