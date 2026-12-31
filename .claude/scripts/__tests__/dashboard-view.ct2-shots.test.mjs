// SPDX-License-Identifier: Apache-2.0
// Tests for Screenshot Compare (Side by side, Curtain, Opacity + dimension-mismatch guard), Pan/Pin/Box annotations,
// drawn-image 0..10000 normalization, two-tap touch box + Cancel, 44px corners, keyboard nudge/Delete/Escape,
// draft persistence across redraws, and combined diff + screenshot notes submission.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { cases, deliver, next, full, settle, iso, T0, P } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SHA_A = '8f3a1c2d'.repeat(5);
const BEFORE_FILE = '1'.repeat(40) + '.png';
const AFTER_FILE = '2'.repeat(40) + '.png';
const BASE_COMMIT = 'a'.repeat(40);

const PATCH = [
  'diff --git a/src/checkout/ConfirmPanel.tsx b/src/checkout/ConfirmPanel.tsx',
  '--- a/src/checkout/ConfirmPanel.tsx',
  '+++ b/src/checkout/ConfirmPanel.tsx',
  '@@ -38,2 +38,3 @@ export function ConfirmPanel()',
  '   const confirmRef = useRef(null);',
  '-  const oldLabel = "Buy";',
  '+  const newLabel = "Confirm order";',
  '+  const aligned = true;',
].join('\n');

function waitingCard(overrides = {}) {
  return {
    repo: 'sample',
    card: 'c20261231T000000-sample-4659',
    issue: 4659,
    title: 'Checkout confirmation layout',
    url: `${P}/4659`,
    since: iso(T0 - 60000),
    sentence: 'Aligns Confirm button with Cancel',
    files: { count: 1, paths: ['src/checkout/ConfirmPanel.tsx'] },
    patch: SHA_A,
    reviews: [],
    track: null,
    shots: {
      patch: SHA_A,
      baseCommit: BASE_COMMIT,
      shots: [{ file: AFTER_FILE, beforeFile: BEFORE_FILE, caption: 'checkout.png' }],
    },
    ...overrides,
  };
}

function pointerEvent(w, type, { clientX = 0, clientY = 0, pointerType = 'mouse', button = 0 } = {}) {
  const Ctor = typeof w.PointerEvent === 'function' ? w.PointerEvent : w.MouseEvent;
  const ev = new Ctor(type, { bubbles: true, cancelable: true, clientX, clientY, pointerType, button });
  if (!('pointerType' in ev)) Object.defineProperty(ev, 'pointerType', { value: pointerType });
  return ev;
}

function mockBox(el, rect, natW, natH) {
  el.getBoundingClientRect = () => ({ ...rect, right: rect.left + rect.width, bottom: rect.top + rect.height });
  if (typeof natW === 'number') Object.defineProperty(el, 'naturalWidth', { configurable: true, value: natW });
  if (typeof natH === 'number') Object.defineProperty(el, 'naturalHeight', { configurable: true, value: natH });
}

function openCompare(cardOverrides = {}) {
  const w = v2({ query: '?tab=overview', open: ['needs'] });
  const card = waitingCard(cardOverrides);
  const d = full();
  d.panels.needs.data.cards.waiting = [card];
  w.diffReply = () => ({
    ok: true,
    status: 200,
    json: () => Promise.resolve({
      card: card.card,
      source: 'kept',
      files: [{ path: 'src/checkout/ConfirmPanel.tsx', added: 2, removed: 1 }],
      diff: PATCH,
      truncated: false,
      totalBytes: PATCH.length,
      patchSha: SHA_A,
    }),
  });
  deliver(w, d);
  const btn = shown(w, 'needs').querySelector('.shot-pair button');
  assert.ok(btn, 'waiting screenshot pair has a Compare button');
  btn.click();
  const dlg = $(w, '#shot-compare');
  assert.ok(dlg, '#shot-compare dialog opens');
  return { w, card, dlg };
}

// Bug it catches: drawn-image coordinate normalization included letterbox gutters, dropped clamping, flipped boxes
// wrongly, duplicated fmtPct without non-finite guard, or failed to detect differing Before/After image dimensions.
test('pure rules normalize 0..10000 inside drawn image, exclude gutters, nudge clamped, delegate fmtPct, and detect dimension mismatch', () => {
  const dnSrc = fs.readFileSync(new URL('../../dashboard/parts/diff-notes.js', import.meta.url), 'utf8');
  const src = fs.readFileSync(new URL('../../dashboard/parts/needs-shots.js', import.meta.url), 'utf8');
  const parts = {};
  const win = { DASH_APP: { part: (name, fn) => { parts[name] = fn(); }, use: (name, dflt) => parts[name] ?? dflt } };
  new Function('window', dnSrc)(win);
  new Function('window', src)(win);
  const R = win.NEEDS_SHOTS_RULES;

  // Delegates fmtPct to diff-notes.js so non-finite input does not return "NaN%".
  assert.equal(R.fmtPct(7400), '74%');
  assert.equal(R.fmtPct(NaN), 'NaN');

  // Horizontal letterboxing: 400x200 (2:1) image inside 400x400 box -> drawn height 200 centered at top=100.
  const hRect = R.drawnImageRect({ left: 10, top: 20, width: 400, height: 400 }, 400, 200, 'contain');
  assert.deepEqual(hRect, { left: 10, top: 120, width: 400, height: 200 });
  assert.equal(R.toNormPoint(210, 50, hRect, false), null, 'click in top letterbox gutter is rejected');
  assert.deepEqual(R.toNormPoint(210, 220, hRect, false), { x: 5000, y: 5000 });
  assert.deepEqual(R.toNormPoint(500, 500, hRect, true), { x: 10000, y: 10000 });

  // Vertical letterboxing: 200x400 (1:2) image inside 400x400 box -> drawn width 200 centered at left=100.
  const vRect = R.drawnImageRect({ left: 0, top: 0, width: 400, height: 400 }, 200, 400, 'contain');
  assert.deepEqual(vRect, { left: 100, top: 0, width: 200, height: 400 });
  assert.equal(R.toNormPoint(50, 200, vRect, false), null, 'click in left letterbox gutter is rejected');
  assert.deepEqual(R.toNormPoint(150, 100, vRect, false), { x: 2500, y: 2500 });

  // Reverse drag produces normalized positive width/height.
  assert.deepEqual(R.boxFromCorners({ x: 8000, y: 7000 }, { x: 2000, y: 1000 }), { x: 2000, y: 1000, w: 6000, h: 6000 });
  assert.deepEqual(R.resizeBox({ x: 2000, y: 2000, w: 3000, h: 3000 }, 'se', { x: 6000, y: 7000 }), { x: 2000, y: 2000, w: 4000, h: 5000 });
  assert.deepEqual(R.nudgeMark({ kind: 'pin', x: 9950, y: 50 }, 100, -100), { x: 10000, y: 0 });
  assert.deepEqual(R.nudgeMark({ kind: 'box', x: 7800, y: 100, w: 2000, h: 1000 }, 500, -500), { x: 8000, y: 0 });

  assert.equal(R.dimensionMismatch(0, 0, 1280, 720).pending, true);
  assert.equal(R.dimensionMismatch(1280, 720, 1280, 720).mismatch, false);
  const mm = R.dimensionMismatch(1280, 720, 390, 844);
  assert.equal(mm.mismatch, true);
  assert.match(mm.reason, /1280×720/);
  assert.match(mm.reason, /390×844/);
});

// Bug it catches: Compare modes failed to toggle, Curtain/Opacity sliders did not update CSSOM styles, or Opacity
// stayed enabled when Before and After image dimensions differed.
test('Compare supports Side by side, Curtain, Opacity 0-100% slider, and dimension-mismatch guard', () => {
  const { w, dlg } = openCompare();
  const splitBtn = dlg.querySelector('[data-mode="split"]');
  const curtainBtn = dlg.querySelector('[data-mode="curtain"]');
  const opacityBtn = dlg.querySelector('[data-mode="opacity"]');
  const split = dlg.querySelector('.shot-split');
  const curtain = dlg.querySelector('.shot-curtain');
  const opacity = dlg.querySelector('.shot-opacity');

  // Default is Side by side.
  assert.equal(splitBtn.getAttribute('aria-pressed'), 'true');
  assert.equal(split.hidden, false);
  assert.equal(curtain.hidden, true);
  assert.equal(opacity.hidden, true);

  // Switch to Curtain and move slider; .shot-marks must recompute bounds after unhiding letterboxed stage.
  const curtainStage = curtain.querySelector('.shot-stage');
  const curtainAfterImg = curtainStage.querySelectorAll('img')[1];
  mockBox(curtainStage, { left: 0, top: 0, width: 400, height: 400 });
  mockBox(curtainAfterImg, { left: 0, top: 0, width: 400, height: 400 }, 400, 200);
  curtainBtn.click();
  assert.equal(curtain.hidden, false);
  assert.equal(split.hidden, true);
  assert.equal(curtainStage.querySelector('.shot-marks').style.top, '25%');
  assert.equal(curtainStage.querySelector('.shot-marks').style.height, '50%');
  const cRange = curtain.querySelector('input[type="range"]');
  cRange.value = '25';
  cRange.dispatchEvent(new w.Event('input'));
  assert.equal(curtain.querySelector('.shot-line').style.left, '25%');
  assert.equal(cRange.getAttribute('aria-valuetext'), 'After 25%');

  // Matching dimensions keep Opacity enabled, recompute .shot-marks on unhide, and update CSSOM opacity 0..100%.
  const opacityStage = opacity.querySelector('.shot-stage');
  const [beforeImg, afterImg] = opacity.querySelectorAll('img');
  mockBox(opacityStage, { left: 0, top: 0, width: 400, height: 400 });
  mockBox(beforeImg, { left: 0, top: 0, width: 400, height: 400 }, 800, 400);
  mockBox(afterImg, { left: 0, top: 0, width: 400, height: 400 }, 800, 400);
  beforeImg.dispatchEvent(new w.Event('load'));
  afterImg.dispatchEvent(new w.Event('load'));
  assert.equal(opacityBtn.disabled, false);
  opacityBtn.click();
  assert.equal(opacity.hidden, false);
  assert.equal(opacityStage.querySelector('.shot-marks').style.top, '25%');
  assert.equal(opacityStage.querySelector('.shot-marks').style.height, '50%');
  const oRange = opacity.querySelector('input[type="range"]');
  oRange.value = '0';
  oRange.dispatchEvent(new w.Event('input'));
  assert.equal(afterImg.style.opacity, '0');
  oRange.value = '75';
  oRange.dispatchEvent(new w.Event('input'));
  assert.equal(afterImg.style.opacity, '0.75');
  assert.equal(oRange.getAttribute('aria-valuetext'), 'After 75%');
  assert.match(opacity.querySelector('.shot-tag-after').textContent, /75%/);

  // Differing dimensions disable Opacity button + slider, show explanation, and return to Side by side.
  mockBox(afterImg, { left: 0, top: 0, width: 300, height: 400 }, 390, 844);
  afterImg.dispatchEvent(new w.Event('load'));
  assert.equal(opacityBtn.disabled, true);
  assert.equal(oRange.disabled, true);
  assert.equal(split.hidden, false);
  const msg = dlg.querySelector('.shot-mismatch');
  assert.equal(msg.hidden, false);
  assert.match(msg.textContent, /800×400/);
  assert.match(msg.textContent, /390×844/);
});

// Bug it catches: Pan blocked native scroll/pinch with touch-action:none, Pin accepted gutter clicks, or Box failed
// drag / two-corner touch input with ghost preview, Cancel, 44px corners, Arrow nudge, Delete, or Escape handling.
test('Pan/Pin/Box tools, two-tap touch box + Cancel, 44px corners, nudge, Delete, and Escape work end to end', () => {
  const { w, dlg } = openCompare();
  const afterCard = dlg.querySelectorAll('.shot-split .shot-card')[1];
  const stage = afterCard.querySelector('.shot-stage');
  const img = stage.querySelector('img');
  // 400x200 image inside 400x400 box -> drawn rect is left=0, top=100, width=400, height=200.
  mockBox(stage, { left: 0, top: 0, width: 400, height: 400 });
  mockBox(img, { left: 0, top: 0, width: 400, height: 400 }, 400, 200);

  const panBtn = dlg.querySelector('[data-tool="pan"]');
  const pinBtn = dlg.querySelector('[data-tool="pin"]');
  const boxBtn = dlg.querySelector('[data-tool="box"]');

  // Pan is default and preserves native scroll/pinch.
  assert.equal(panBtn.getAttribute('aria-pressed'), 'true');
  assert.equal(stage.style.touchAction, '');
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 200, clientY: 200 }));
  assert.equal(dlg.querySelector('.shot-composer'), null, 'Pan does not place pins');

  // Pin sets touch-action: none, ignores gutter click, and places normalized numbered pin inside drawn image.
  pinBtn.click();
  assert.equal(stage.style.touchAction, 'none');
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 200, clientY: 40 }));
  assert.equal(dlg.querySelector('.shot-composer'), null, 'gutter click places no pin');
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 300, clientY: 200 }));
  const pinTa = dlg.querySelector('.shot-note-text');
  assert.ok(pinTa, 'pin composer opens on valid tap');
  pinTa.value = 'Align Confirm button.';
  pinTa.dispatchEvent(new w.Event('input'));
  dlg.querySelector('.shot-save').click();
  const pinEl = stage.querySelector('.shot-pin');
  assert.ok(pinEl, 'saved pin renders on stage');
  assert.equal(pinEl.textContent, '1');
  assert.equal(pinEl.style.left, '75%');
  assert.equal(pinEl.style.top, '50%');

  // Box mouse drag shows ghost preview and creates box.
  boxBtn.click();
  assert.equal(stage.style.touchAction, 'none');
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 40, clientY: 140, pointerType: 'mouse' }));
  stage.dispatchEvent(pointerEvent(w, 'pointermove', { clientX: 200, clientY: 220, pointerType: 'mouse' }));
  assert.ok(stage.querySelector('.shot-ghost'), 'ghost preview appears while dragging box');
  stage.dispatchEvent(pointerEvent(w, 'pointerup', { clientX: 200, clientY: 220, pointerType: 'mouse' }));
  const boxTa = dlg.querySelector('.shot-note-text');
  assert.ok(boxTa, 'box composer opens after drag');
  boxTa.value = 'Add vertical spacing.';
  boxTa.dispatchEvent(new w.Event('input'));
  dlg.querySelector('.shot-save').click();

  // Touch two-corner box with ghost preview, corner dot, and Cancel.
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 40, clientY: 120, pointerType: 'touch' }));
  assert.ok(dlg.querySelector('.shot-cancel'), 'Cancel button shows after first touch corner');
  assert.ok(stage.querySelector('.shot-ghost'), 'ghost preview shows after first touch corner');
  assert.ok(stage.querySelector('.shot-corner-dot'), 'corner-1 dot renders alongside ghost preview');
  dlg.querySelector('.shot-cancel').click();
  assert.equal(dlg.querySelector('.shot-cancel'), null, 'Cancel clears two-tap box');
  assert.equal(stage.querySelector('.shot-ghost'), null);

  // Releasing a mouse box drag outside .shot-stage completes the drag instead of stranding state.dragging,
  // and dragging after clicking corner 1 clears the stale corner 1 state.
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 60, clientY: 120, pointerType: 'mouse' }));
  w.document.dispatchEvent(pointerEvent(w, 'pointerup', { clientX: 60, clientY: 120, pointerType: 'mouse' }));
  assert.ok(stage.querySelector('.shot-corner-dot'), 'click fallback sets corner 1');
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 80, clientY: 140, pointerType: 'mouse' }));
  w.document.dispatchEvent(pointerEvent(w, 'pointermove', { clientX: 450, clientY: 260, pointerType: 'mouse' }));
  w.document.dispatchEvent(pointerEvent(w, 'pointerup', { clientX: 450, clientY: 260, pointerType: 'mouse' }));
  assert.ok(dlg.querySelector('.shot-composer'), 'pointerup outside stage finishes box drag');
  dlg.querySelector('.shot-cancel').click();
  assert.equal(stage.querySelector('.shot-corner-dot'), null, 'mouse drag cleared stale corner 1');
  stage.dispatchEvent(pointerEvent(w, 'pointermove', { clientX: 200, clientY: 200, pointerType: 'mouse' }));
  assert.equal(stage.querySelector('.shot-ghost'), null, 'no stranded dragging ghost after release outside stage');

  // Touch two-corner box completed + Escape cancels composer without closing #shot-compare.
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 80, clientY: 140, pointerType: 'touch' }));
  stage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 240, clientY: 260, pointerType: 'touch' }));
  assert.ok(dlg.querySelector('.shot-composer'), 'second touch tap opens box composer');
  dlg.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert.equal(dlg.querySelector('.shot-composer'), null, 'Escape cancels pending box composer');
  assert.equal($(w, '#shot-compare').hidden, false, 'Escape did not close dialog while cancelling pending box');

  // Box renders 4 corner handles; verify CSS gives them 44px hit areas and dragging a corner resizes the box.
  const boxEl = stage.querySelector('.shot-box[data-mark-id="2"]');
  assert.ok(boxEl, 'saved box renders on stage');
  assert.equal(boxEl.querySelectorAll('.shot-handle').length, 4);
  const css = fs.readFileSync(new URL('../../dashboard/ct-panels.css', import.meta.url), 'utf8');
  assert.match(css, /\.shot-handle\s*\{[^}]*width:\s*44px;\s*height:\s*44px;/);
  const seHandle = boxEl.querySelector('.shot-handle.h-se');
  seHandle.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 200, clientY: 220 }));
  w.document.dispatchEvent(pointerEvent(w, 'pointermove', { clientX: 240, clientY: 240 }));
  w.document.dispatchEvent(pointerEvent(w, 'pointerup', { clientX: 240, clientY: 240 }));
  assert.equal(stage.querySelector('.shot-box[data-mark-id="2"]').style.width, '50%');
  assert.equal(stage.querySelector('.shot-box[data-mark-id="2"]').style.height, '50%');

  // Arrow key nudging moves selected box by 1% (100 units), Shift+Arrow by 5% (500 units).
  boxEl.click();
  let curBox = stage.querySelector('.shot-box[data-mark-id="2"]');
  curBox.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
  curBox = stage.querySelector('.shot-box[data-mark-id="2"]');
  assert.equal(curBox.style.left, '11%');
  curBox.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowDown', shiftKey: true, bubbles: true, cancelable: true }));
  curBox = stage.querySelector('.shot-box[data-mark-id="2"]');
  assert.equal(curBox.style.top, '25%');

  // Escape first clears selection without closing #shot-compare, then closes dialog on next Escape.
  dlg.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert.equal($(w, '#shot-compare').hidden, false, 'Escape clears mark selection before closing dialog');
  assert.equal(stage.querySelector('.shot-box.is-selected'), null);

  // Delete removes focused mark.
  const selPin = stage.querySelector('.shot-pin[data-mark-id="1"]');
  selPin.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Delete', bubbles: true, cancelable: true }));
  assert.equal(stage.querySelector('.shot-pin[data-mark-id="1"]'), null, 'Delete removes pin');
  assert.equal(dlg.querySelectorAll('.dn-note').length, 1, 'tray reflects deletion');

  // Next Escape with no pending/selected mark closes #shot-compare via CT_OVERLAYS.
  dlg.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert.equal($(w, '#shot-compare').hidden, true, 'Escape closes dialog when nothing is pending or selected');
});

// Bug it catches: closing #shot-compare with Done while a mark was selected leaked onWinKey on window so Escape failed
// to close a later modal (such as Keyboard Shortcuts).
test('closing #shot-compare with Done detaches Escape listener so later modals still close on Escape', () => {
  const { w, dlg } = openCompare();
  const afterStage = dlg.querySelectorAll('.shot-split .shot-card')[1].querySelector('.shot-stage');
  mockBox(afterStage, { left: 0, top: 0, width: 200, height: 100 });
  mockBox(afterStage.querySelector('img'), { left: 0, top: 0, width: 200, height: 100 }, 200, 100);
  dlg.querySelector('[data-tool="pin"]').click();
  afterStage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 100, clientY: 50 }));
  dlg.querySelector('.shot-note-text').value = 'Keep selected.';
  dlg.querySelector('.shot-note-text').dispatchEvent(new w.Event('input'));
  dlg.querySelector('.shot-save').click();
  assert.ok(afterStage.querySelector('.shot-pin.is-selected'), 'pin is selected before Done');

  dlg.querySelector('.sheet-foot button').click();
  assert.equal(dlg.hidden, true, 'Done closes #shot-compare');

  // Open Keyboard Shortcuts modal and immediately press Escape (before any microtask flush).
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: '?', bubbles: true, cancelable: true }));
  const keys = $(w, '#keys');
  assert.equal(keys.hidden, false, '#keys opens after Compare closes');
  keys.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
  assert.equal(keys.hidden, true, 'Escape closes #keys without leaked Compare listener swallowing it');
});

// Bug it catches: screenshot drafts were lost on polling redraws, could not be removed from Review Notes, or failed
// to combine with diff notes in one POST /api/cards/<card>/feedback retry payload matching retrynotes.py.
test('shared Review Notes retains screenshot drafts across redraws and submits combined diff + shot notes', async () => {
  const { w, card, dlg } = openCompare();
  w.feedbackReply = () => ({
    ok: true,
    status: 200,
    text: () => Promise.resolve(JSON.stringify({ ok: true, commentPosted: false, idempotent: false })),
  });
  const afterStage = dlg.querySelectorAll('.shot-split .shot-card')[1].querySelector('.shot-stage');
  mockBox(afterStage, { left: 0, top: 0, width: 200, height: 100 });
  mockBox(afterStage.querySelector('img'), { left: 0, top: 0, width: 200, height: 100 }, 200, 100);

  // Place one pin and one box.
  dlg.querySelector('[data-tool="pin"]').click();
  afterStage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 148, clientY: 76 }));
  dlg.querySelector('.shot-note-text').value = 'Move button up.';
  dlg.querySelector('.shot-note-text').dispatchEvent(new w.Event('input'));
  dlg.querySelector('.shot-save').click();

  dlg.querySelector('[data-tool="box"]').click();
  afterStage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 20, clientY: 38, pointerType: 'touch' }));
  afterStage.dispatchEvent(pointerEvent(w, 'pointerdown', { clientX: 176, clientY: 62, pointerType: 'touch' }));
  dlg.querySelector('.shot-note-text').value = 'Add gap.';
  dlg.querySelector('.shot-note-text').dispatchEvent(new w.Event('input'));
  dlg.querySelector('.shot-save').click();
  assert.equal(dlg.querySelectorAll('.dn-note').length, 2);

  // Close Compare, poll redraw with updated title, open Inspect diff fold: both shot marks survive in Review Notes.
  dlg.querySelector('.sheet-foot button').click();
  const d2 = full();
  d2.panels.needs.data.cards.waiting = [waitingCard({ title: 'Updated after poll' })];
  next(w, d2);
  await settle();

  const fold = shown(w, 'needs').querySelector(`details.diff-fold[data-card="${card.card}"]`);
  fold.open = true;
  fold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();
  assert.equal(fold.querySelectorAll('.dn-note').length, 2, 'screenshot notes survive polling redraw in shared tray');

  // Remove the box note? No: add a diff note, verify brief preview lists all 3, then remove none and submit combined!
  fold.querySelector('.dn-line[data-new="39"] .dn-gutter').click();
  const diffTa = fold.querySelector('.dn-editor-text');
  diffTa.value = 'Keep label concise.';
  diffTa.dispatchEvent(new w.Event('input'));
  fold.querySelector('.dn-save').click();
  assert.equal(fold.querySelectorAll('.dn-note').length, 3);

  // Editing a pin note while on the Diff tab renders only the inline tray editor (no duplicate Diff editor).
  fold.querySelector('.dn-note[data-note-id="1"] .dn-note-edit').click();
  assert.equal(fold.querySelectorAll('.dn-editor-text').length, 1, 'pin edit opens a single editor');
  fold.querySelector('.dn-note[data-note-id="1"] .dn-btn').click();

  fold.querySelector('.dn-tab[data-review-tab="brief"]').click();
  const brief = fold.querySelector('.dn-brief').textContent;
  assert.match(brief, /\[pin checkout\.png \(after, 74%, 76%\)\] Move button up\./);
  assert.match(brief, /\[box checkout\.png \(after, 10%, 38%, 78%x24%\)\] Add gap\./);
  assert.match(brief, /\[diff src\/checkout\/ConfirmPanel\.tsx:39 \(new\)\] Keep label concise\./);

  // Remove the box note, add a new text note? Let's verify Remove works by adding a temp text note and removing it.
  fold.querySelector('.dn-custom-text').value = 'Temp note';
  fold.querySelector('.dn-custom-text').dispatchEvent(new w.Event('input'));
  fold.querySelector('.dn-add-custom').click();
  assert.equal(fold.querySelectorAll('.dn-note').length, 4);
  fold.querySelectorAll('.dn-note-rm')[3].click();
  assert.equal(fold.querySelectorAll('.dn-note').length, 3);

  // Submit combined diff + pin + box notes in one retry request.
  assert.equal(fold.querySelector('.dn-public').checked, false);
  fold.querySelector('.dn-submit').click();
  await settle();
  await settle();
  const post = w.posts.find((p) => p.url === `api/cards/${card.card}/feedback`);
  assert.ok(post, 'submits combined batch to /api/cards/<card>/feedback');
  assert.equal(post.body.patch, SHA_A);
  assert.equal(post.body.publicComment, false);
  assert.deepEqual(post.body.notes, [
    { kind: 'pin', file: AFTER_FILE, side: 'after', x: 7400, y: 7600, text: 'Move button up.' },
    { kind: 'box', file: AFTER_FILE, side: 'after', x: 1000, y: 3800, w: 7800, h: 2400, text: 'Add gap.' },
    { kind: 'diff', path: 'src/checkout/ConfirmPanel.tsx', line: 39, side: 'new', text: 'Keep label concise.' },
  ]);
  assert.equal(fold.querySelectorAll('.dn-note').length, 0, '200 clears all sent notes');
});
