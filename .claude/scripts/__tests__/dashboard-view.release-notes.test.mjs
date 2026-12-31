// SPDX-License-Identifier: Apache-2.0
// The Release panel's notes part (parts/release-notes.js) on the page: the style check's findings of a Save show only
// with the text saved, empty notes say so, and a box opened again after Cancel is not the box the owner typed in.
// Each case opens its own page, as the part keeps its edits and saves for the page's life.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, cases, act, settle, newCopy, next, tick } from './dashboard-view.helpers.mjs';
import { coreOf, telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The line conveyor/tools/notes-check.sh prints for the Save of "### Fixed" (the server names the file release/<v>.md).
const FINDING = 'release/1.3.0.md:1: a ### heading: ### Fixed';

// The Release panel of the sample project at 1.3.0, with a draft of its notes; w.notesText is the draft the server
// gives (another tab's Save changes it). part() is the notes part as drawn now.
async function notesPage(text) {
  const d = full();
  d.panels.release.data.records[0].release.drafts = ['1.3.0'];
  const w = telemetryPage('release');
  w.notesText = text;
  w.notesBody = () => ({ text: w.notesText, source: 'draft' });
  w.replies = { 'release-notes': { ok: true, status: 200, json: () => Promise.resolve({ findings: [FINDING], checked: true }) } };
  deliver(w, d);
  await settle(); await settle();
  const part = () => w.document.querySelector('#panel-release [data-figure="release-notes"]');
  return { w, part, d };
}
const click = async (part, a) => { act(part(), a).click(); await settle(); await settle(); };
const typeIn = (w, box, text) => { box.value = text; box.dispatchEvent(new w.Event('input', { bubbles: true })); };
const findings = (part) => Array.from(part().querySelectorAll('.release-notes-findings li'), (li) => li.textContent);

async function resizedEdit() {
  const { w, part, d } = await notesPage('Fixed.');
  await click(part, 'notes-edit');
  const box = part().querySelector('textarea');
  box.style.height = '240px';
  box.focus();
  typeIn(w, box, 'Fixed.x');
  const snapshot = structuredClone(d);
  snapshot.panels.release.data.revision = 2;
  next(w, snapshot);
  await settle();
  assert.equal(part().querySelector('textarea'), box);
  return { w, part, box };
}

test('release notes: Cancel closes a resized editor kept through a snapshot', async () => {
  const { part } = await resizedEdit();
  await click(part, 'notes-cancel');
  assert.equal(part().querySelector('textarea'), null);
});

test('release notes: Save sends the latest text and closes a resized editor kept through a snapshot', async () => {
  const { w, part, box } = await resizedEdit();
  typeIn(w, box, 'Fixed.xy');
  await click(part, 'notes-save');
  assert.deepEqual(w.posts.filter((p) => p.url === 'release-notes').map((p) => p.body.text), ['Fixed.xy']);
  assert.equal(part().querySelector('textarea'), null);
  assert.deepEqual(findings(part), [FINDING]);
});

// Bug it catches: the findings of the last Save stayed under any text: under the text Edit read from another tab's
// Save, and under the text the owner typed to correct them, until the next Save; and after Preview, then Edit, the
// typing changed a copy of the line that was not on the page (the redraw in place keeps the page's line).
test('release notes: the findings of a Save show only while the box holds the text saved', async () => {
  const { w, part } = await notesPage('### Fixed\n');
  await click(part, 'notes-edit');
  await click(part, 'notes-save');
  assert.deepEqual(findings(part), [FINDING], 'the Save of "### Fixed" shows its finding');
  w.notesText = 'Fixed.\n';  // another tab saved "Fixed."
  await click(part, 'notes-edit');
  assert.equal(part().querySelector('textarea').value, 'Fixed.\n');
  assert.deepEqual(findings(part), [], 'Edit read "Fixed." from another tab: the finding of "### Fixed" does not show');
  assert.match(part().querySelector('.release-notes-check').textContent, /text changed after the last Save/);
  await click(part, 'notes-mode-preview');
  await click(part, 'notes-mode-edit');
  typeIn(w, part().querySelector('textarea'), '### Fixed');
  assert.deepEqual(findings(part), [FINDING], 'the box holds the text saved again: its finding shows');
  typeIn(w, part().querySelector('textarea'), 'Fixed');
  assert.deepEqual(findings(part), [], 'the owner corrected the heading: the old finding goes as they type');
});

// Bug it catches: after a failed draw the old data-edit field blocked Cancel's redraw and every reload.
async function closeAfterFailure(action, recovers) {
  const { w, part } = await notesPage('Fixed.');
  await click(part, 'notes-edit');
  const text = recovers ? '' : 'Fixed.x';
  typeIn(w, part().querySelector('textarea'), text);
  newCopy(w);
  const panel = coreOf(w).panels.get('release');
  const patch = panel.ctx.patch;
  panel.ctx.patch = () => { throw new Error('release draw failed'); };
  try {
    panel.ctx.redraw();
    panel.ctx.redraw();
    assert.equal(panel.body.querySelectorAll('[data-draw-error]').length, 1);
    assert.equal(part().querySelector('textarea').value, text);
    assert.equal(w.navigations, 0);
    if (recovers) panel.ctx.patch = patch;
    await click(part, action);
    assert.equal(panel.body.querySelector('textarea.release-notes-edit'), null);
    assert.equal(panel.body.querySelectorAll('[data-draw-error]').length, recovers ? 0 : 1);
    tick(w, 1000);
    assert.equal(w.navigations, 1);
  } finally {
    panel.ctx.patch = patch;
  }
}

test('release notes: Cancel after failed draws closes the edit and releases the reload', () => closeAfterFailure('notes-cancel', true));
test('release notes: another failed draw cannot restore a cancelled edit and block reload', () => closeAfterFailure('notes-cancel', false));
test('release notes: another failed draw cannot restore a saved edit and block reload', () => closeAfterFailure('notes-save', false));

// Bug it catches: Preview of a cleared box drew an empty area, with no word that the notes are empty.
test('release notes: Preview of a cleared box says the notes are empty', async () => {
  const { w, part } = await notesPage('### Fixed\n');
  await click(part, 'notes-edit');
  typeIn(w, part().querySelector('textarea'), '');
  await click(part, 'notes-mode-preview');
  assert.equal(part().querySelector('.release-notes-text').textContent.trim(), 'The notes are empty.');
});

// Bug it catches: the reload guard knew a typed box by its panel, label and place alone, so a notes box typed in,
// cancelled and opened again with no typing still held a newer copy of the page, with no edit to lose.
test('release notes: a box opened again after Cancel, with no typing, does not hold a new copy of the page', async () => {
  const { w, part } = await notesPage('### Fixed\n');
  await click(part, 'notes-edit');
  typeIn(w, part().querySelector('textarea'), 'Fixed.');
  await click(part, 'notes-mode-preview');  // a redraw of the same open: its box is still the one typed in
  newCopy(w);
  assert.equal(w.navigations, 0, 'the box typed in, drawn again, still holds the new copy');
  await click(part, 'notes-cancel');
  await click(part, 'notes-edit');
  assert.ok(part().querySelector('textarea'), 'Edit opened the box again');
  tick(w, 1000);  // the page looks again at whether it can load the new copy
  assert.equal(w.navigations, 1, 'the box opened again holds no edit: the page loads the new copy');
});

// Bug it catches (#4644 slice 4): Save and check showed "Saving…" in .release-notes-check instead of Saving
// in its button and Saved in the shared feedback toast after closing the editor.
test('release notes: Save and check shows Saving in its button with no Saving… line, then Saved toast', async () => {
  const { w, part } = await notesPage('Fixed.\n');
  let answer;
  w.replies = { 'release-notes': { ok: true, status: 200, json: () => new Promise((res) => { answer = res; }) } };
  await click(part, 'notes-edit');
  act(part(), 'notes-save').click();
  await settle();
  assert.match(act(part(), 'notes-save').textContent, /Saving/, 'button shows Saving');
  assert.equal(part().querySelector('.release-notes-check'), null, 'no legacy Saving… line');
  answer({ findings: [], checked: true });
  await settle(); await settle();
  assert.match(w.document.getElementById('toast-stack').textContent, /Saved/, 'toast reports Saved after edit closes');
});

// Bug it catches (E1): clicking Try again on Save and check after a refusal fired both addEventListener and
// ACT_FEEDBACK's onRetry, sending two POST release-notes requests.
test('release notes: clicking Try again on Save and check sends one request', async () => {
  const { w, part } = await notesPage('Fixed.\n');
  w.replies = { 'release-notes': { ok: false, status: 502, text: () => Promise.resolve('refused') } };
  await click(part, 'notes-edit');
  const save = () => act(part(), 'notes-save');
  save().click();
  await settle(); await settle();
  assert.equal(save().textContent, 'Try again');
  const before = w.posts.filter((p) => p.url === 'release-notes').length;
  save().click();
  await settle(); await settle();
  assert.equal(w.posts.filter((p) => p.url === 'release-notes').length - before, 1, 'Try again sends exactly one release-notes POST');
});

// Bug it catches (E5): release-notes.send omitted multiRepo: true, so saving notes for a project other than
// currentRepo() under All projects dropped button progress on redraw.
test('release notes: Save and check sets multiRepo on ACT_FEEDBACK state', async () => {
  const { w, part } = await notesPage('Fixed.\n');
  w.replies = { 'release-notes': new Promise(() => {}) };
  await click(part, 'notes-edit');
  const save = act(part(), 'notes-save');
  save.click();
  await settle();
  const st = w.ACT_FEEDBACK.stateOf(save.dataset.focus);
  assert.ok(st, 'release-notes.send started ACT_FEEDBACK state');
  assert.equal(st.multiRepo, true, 'release-notes.send sets multiRepo: true');
});
