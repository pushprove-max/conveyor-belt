// SPDX-License-Identifier: Apache-2.0
// The Presets panel's Overwrite (#2606; parts/rules-presets.js): a menu of your presets and a two-click button on the
// line Preset in use that saves this project's rules now over the preset chosen, as its next version. Shared setup:
// dashboard-view.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { boot, deliver, settle, full, act, panel, cssAt, CONTROL } from './dashboard-view.helpers.mjs';

const BUILT = { id: 'built-0', name: 'Solo', from: null, version: 1, what: 'Comes with Conveyor.', builtin: true, set: { cap: 1 } };
const NIGHT = { id: 'saved-0', name: 'Night shift', from: null, version: 2, what: '', builtin: false, set: { cap: 3 } };
const BUG = { id: 'saved-1', name: 'Bug bash', from: null, version: 1, what: '', builtin: false, set: { cap: 2 } };
// The Rules part of project sample with the presets given.
function data(presets) {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets, skipped: [], here: null };
  return d;
}
const pp = (w) => panel(w, 'rules-presets');
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const open = (presets) => { const w = boot({ query: '?tab=rules&project=sample' }); deliver(w, data(presets)); return w; };
const choose = (w, id) => { const s = act(pp(w), 'preset-over-pick'); s.value = id; s.dispatchEvent(new w.Event('change')); };
const over = (w) => act(pp(w), 'preset-overwrite');

// Bug this guards: there was no way to save this project's rules over an existing preset; Overwrite must list only
// yours (the host refuses a built-in), stay off with none chosen, ask once, then send the save at the version shown
// with no --set, so the host saves the rules now as the next version.
test('Overwrite: lists only your presets, is off with none chosen, and two clicks send preset save --id --version', async () => {
  const w = open([BUILT, NIGHT, BUG]);
  const given = 'presets Solo (built-in), Night shift (yours, version 2), Bug bash (yours)';
  const opts = Array.from(act(pp(w), 'preset-over-pick').options, (o) => [o.value, o.textContent]);
  assert.deepEqual(opts, [['', 'Choose a preset of yours'], ['saved-1', 'Bug bash'], ['saved-0', 'Night shift']], `the menu: none chosen, then yours by name, no built-in (${given})`);
  assert.equal(over(w).disabled, true, `Overwrite is off with no preset chosen (${given})`);
  assert.deepEqual(await sent(w, () => over(w).click()), [], `a click on Overwrite with none chosen sends nothing (${given})`);
  choose(w, 'saved-0');
  assert.equal(act(pp(w), 'preset-over-pick').value, 'saved-0', 'Night shift stays chosen after the draw');
  assert.equal(over(w).disabled, false, 'Overwrite is on with Night shift chosen');
  assert.deepEqual(await sent(w, () => over(w).click()), [], 'the first click only asks');
  assert.equal(over(w).textContent, "Click again to replace the rules of Night shift with sample's rules");
  assert.deepEqual(await sent(w, () => over(w).click()),
    [{ action: 'preset', args: ['save', 'Night shift', '--id', 'saved-0', '--version', '2'], repo: 'sample' }], 'the second click saves over Night shift at version 2');
  assert.match(pp(w).querySelector('.pre-listbox .rules-last-what').textContent, /^Last change here: saved sample's rules over Night shift as version 3/);
});

// Bug this guards: a save of another Board or a shell since the view was drawn made a newer version; the host's
// refusal must be shown as it is, with nothing else sent and nothing said as done.
test('Overwrite: a version conflict shows the host\'s refusal and sends nothing more', async () => {
  const w = open([NIGHT]);
  const NO = 'conveyor: preset saved-0 is at version 3 now, not the version 2 that was edited: open it again; nothing saved';
  w.reply = { ok: false, status: 400, text: () => Promise.resolve(NO) };
  choose(w, 'saved-0');
  over(w).click();
  assert.equal((await sent(w, () => over(w).click())).length, 1, 'one save is sent, and no other step after the refusal');
  assert.equal(pp(w).querySelector('.rules-note').textContent, `Not done: ${NO}`, 'the host\'s refusal is shown');
  assert.equal(pp(w).querySelector('.rules-last-what'), null, 'no Last change here says the save was done');
});

// Bug this guards: with no preset of yours there is nothing to overwrite, so the control must not show.
test('Overwrite: with only built-in presets the control is not shown', () => {
  const w = open([BUILT]);
  assert.equal(act(pp(w), 'preset-over-pick'), null, 'no Overwrite menu with only built-ins');
  assert.equal(over(w), null, 'no Overwrite button with only built-ins');
  assert.ok(act(pp(w), 'preset-save-rules'), 'Save its rules as a preset is still there');
});

// jsdom lays nothing out, so the styles a window of each width uses (cssAt) are read off the control.
// Bug this guards: on a phone (under 600px) the menu and Overwrite squeezed into the row of the other buttons, or sat
// between them; they take a line of their own (flex-basis 100% in the wrapping line) after the other buttons, and on a
// tablet (650px) and a desktop they stay in that row. Bug too: CSS order put the box after the buttons on screen but
// not in the page, so Tab went from Save its rules as a preset down to the menu, then back up to Export these rules;
// the box is last in the page, and no order moves a control of the line.
test('Overwrite: at 375px the menu and button sit on their own line after the buttons, at 650px and 1200px in the row', () => {
  const w = open([NIGHT]);
  const style = w.document.createElement('style'); w.document.head.append(style);
  const box = over(w).parentElement;
  assert.ok(box.contains(act(pp(w), 'preset-over-pick')), 'the menu and the button are in one box');
  style.textContent = cssAt(375);
  assert.equal(w.getComputedStyle(box.parentElement).flexWrap, 'wrap', 'the line Preset in use wraps at 375px');
  assert.equal(w.getComputedStyle(box).flexBasis, '100%', 'at 375px the Overwrite box takes a whole line');
  const line = Array.from(box.parentElement.children).filter((c) => c.matches('.btn, .pre-over'));
  assert.equal(line[line.length - 1], box, `the Overwrite box is after every button of the line in the page, the order Tab takes (${line.map((c) => c.dataset.act || c.className)})`);
  assert.deepEqual(line.map((c) => w.getComputedStyle(c).order || '0').filter((o) => o !== '0'), [], 'at 375px no control of the line is moved on screen away from its place in the page');
  for (const px of [650, 1200]) {
    style.textContent = cssAt(px);
    assert.notEqual(w.getComputedStyle(box).flexBasis, '100%', `at ${px}px the Overwrite box stays in the row`);
  }
});

// Bug this guards (review): the change was kept as sent before the host answered, so a refused Overwrite took the place
// of the last change done here, and the line above the list lost that change and its Undo.
test('Overwrite: a refused overwrite leaves the last change\'s line and its Undo', async () => {
  const w = open([NIGHT, BUG]);
  act(pp(w), 'preset-pick-saved-1').click();
  const AT = '2026-11-28T19:19:01Z';
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, preset: { id: 'saved-1', version: 1, at: AT, set: BUG.set, was: {} } })) };
  await sent(w, () => act(pp(w), 'preset-apply').click());
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: preset saved-0 is at version 3 now, not the version 2 that was edited: open it again; nothing saved') };
  choose(w, 'saved-0');
  over(w).click();
  assert.equal((await sent(w, () => over(w).click())).length, 1, 'the overwrite is sent and refused');
  const line = pp(w).querySelector('.pre-listbox .rules-last');
  assert.ok(line, 'after Apply of Bug bash then a refused Overwrite of Night shift, the last change\'s line is still shown');
  assert.match(line.querySelector('.rules-last-what').textContent, /^Last change here: applied Bug bash/);
  assert.ok(act(line, 'preset-undo'), 'the line keeps the Undo of the apply');
});
