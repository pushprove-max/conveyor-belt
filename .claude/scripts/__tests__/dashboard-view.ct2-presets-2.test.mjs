// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules › Presets on its page (index.html), in jsdom, part 2 (parts/rules-presets.js): Overwrite
// (#2606), a menu of your presets and a two-click button on the line Preset in use that saves this project's rules now
// over the preset chosen, as its next version; the line Last change here, which keeps a change sent from the panel as
// the project's last one only once the host saved it, and for the project it was sent for; and the editor's rule rows,
// which say when their rule does not apply. The rest of the panel: dashboard-view.ct2-presets.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, settle, full, act, panel, clone, cssAt, CONTROL, cases } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const BUILT = { id: 'built-0', name: 'Solo', from: null, version: 1, what: 'Comes with Conveyor.', builtin: true, set: { cap: 1 } };
const NIGHT = { id: 'saved-0', name: 'Night shift', from: null, version: 2, what: '', builtin: false, set: { cap: 3 } };
const BUG = { id: 'saved-1', name: 'Bug bash', from: null, version: 1, what: '', builtin: false, set: { cap: 2 } };
const NO = 'conveyor: preset saved-0 is at version 3 now, not the version 2 that was edited: open it again; nothing saved';
// The Rules part of project sample with the presets given, and a second project, other-app, with the same presets.
function data(presets) {
  const d = full(), r = d.panels.rules.data;
  r.presets = { file: 'presets.json', unread: null, presets, skipped: [], here: null };
  const other = { ...clone(r), repo: 'other-app', control: clone(CONTROL) };
  Object.assign(r, { repos: ['sample', 'other-app'], others: { 'other-app': other } });
  d.panels.machine.data.repos = ['sample', 'other-app'];
  return d;
}
const pp = (w) => panel(w, 'rules-presets');
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// v2's page at Rules › Presets for project sample, given the presets (Night shift and Bug bash when none are named).
const open = (presets = [NIGHT, BUG]) => { const w = v2({ query: '?tab=rules&view=presets&project=sample' }); deliver(w, data(presets)); return w; };
const choose = (w, id) => { const s = act(pp(w), 'preset-over-pick'); s.value = id; s.dispatchEvent(new w.Event('change')); };
const over = (w) => act(pp(w), 'preset-overwrite');
const ok = (w) => { w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...CONTROL, preset: { id: 'saved-1', version: 1, at: '2026-11-28T19:19:01Z', set: BUG.set, was: {} } })) }; };
const refuse = (w) => { w.reply = { ok: false, status: 400, text: () => Promise.resolve(NO) }; };
// Apply of Bug bash, saved by the host: the line Last change here then says so, with its Undo.
const applyBug = async (w) => { ok(w); act(pp(w), 'preset-pick-saved-1').click(); await sent(w, () => act(pp(w), 'preset-apply').click()); };
const lastIs = (w, what, why) => {
  const line = pp(w).querySelector('.pre-listbox .rules-last');
  assert.ok(line, `${why}: the last change's line is shown`);
  assert.match(line.querySelector('.rules-last-what').textContent, new RegExp(`^Last change here: ${what}`), why);
  assert.ok(act(line, 'preset-undo'), `${why}: the line keeps its Undo`);
};

// Bug this guards: there was no way to save this project's rules over an existing preset; Overwrite must list only
// yours (the host refuses a built-in), stay off with none chosen, ask once, then send the save at the version shown
// with no --set, so the host saves the rules now as the next version.
test('v2 Overwrite: lists only your presets, is off with none chosen, and two clicks send preset save --id --version', async () => {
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
test('v2 Overwrite: a version conflict shows the host\'s refusal and sends nothing more', async () => {
  const w = open([NIGHT]);
  refuse(w);
  choose(w, 'saved-0');
  over(w).click();
  assert.equal((await sent(w, () => over(w).click())).length, 1, 'one save is sent, and no other step after the refusal');
  assert.equal(pp(w).querySelector('.rules-note').textContent, `Not done: ${NO}`, 'the host\'s refusal is shown');
  assert.equal(pp(w).querySelector('.rules-last-what'), null, 'no Last change here says the save was done');
});

// Bug this guards: with no preset of yours there is nothing to overwrite, so the control must not show.
test('v2 Overwrite: with only built-in presets the control is not shown', () => {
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
test('v2 Overwrite: at 375px the menu and button sit on their own line after the buttons, at 650px and 1200px in the row', () => {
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
test('v2 Overwrite: a refused overwrite leaves the last change\'s line and its Undo', async () => {
  const w = open();
  await applyBug(w);
  refuse(w);
  choose(w, 'saved-0');
  over(w).click();
  assert.equal((await sent(w, () => over(w).click())).length, 1, 'the overwrite is sent and refused');
  lastIs(w, 'applied Bug bash', 'after Apply of Bug bash then a refused Overwrite of Night shift');
});

// Bug this guards: Apply kept itself as the panel's last change before the host answered, so a refused Apply (a
// preset deleted since) took the place of the last change done here, and the line lost that change and its Undo.
test('v2 Presets: a refused Apply leaves the last change\'s line and its Undo', async () => {
  const w = open();
  await applyBug(w);
  refuse(w);
  act(pp(w), 'preset-pick-saved-0').click();
  assert.equal((await sent(w, () => act(pp(w), 'preset-apply').click())).length, 1, 'the Apply of Night shift is sent and refused');
  lastIs(w, 'applied Bug bash', 'after Apply of Bug bash then a refused Apply of Night shift');
});

// Bug this guards: the editor's Save kept itself as the last change before the host answered, so a stale draft the
// host refused hid the Undo of the last preset applied.
test('v2 Presets: a refused editor save leaves the last change\'s line and its Undo', async () => {
  const w = open();
  await applyBug(w);
  refuse(w);
  act(pp(w), 'preset-pick-saved-0').click();
  act(pp(w), 'preset-edit-saved-0').click();
  const out = await sent(w, () => act(pp(w).querySelector('.pre-detail'), 'preset-save').click());
  assert.deepEqual(out.map((b) => b.args[0]), ['save'], 'the save is sent and refused');
  lastIs(w, 'applied Bug bash', 'after Apply of Bug bash then a refused save of Night shift');
});

// Bug this guards: an Overwrite answered after another project was picked kept its words for the project then on
// screen, so that project lost its Apply line and Undo, and the project it was saved from did not show the save.
// The project is picked through Scope, v2's Show.
test('v2 Presets: an Overwrite answered after a switch shows on its own project, and the other keeps its line', async () => {
  const w = open();
  showAt(w, 'other-app');
  await applyBug(w);
  showAt(w, 'sample');
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }) };
  choose(w, 'saved-0');
  over(w).click();
  over(w).click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.repo, p.body.args[0]]), [['sample', 'save']], 'the overwrite is sent for sample');
  showAt(w, 'other-app');
  answer('saved');
  await settle(); await settle();
  lastIs(w, 'applied Bug bash', 'other-app, on screen when the overwrite of sample was answered');
  showAt(w, 'sample');
  assert.match(pp(w).querySelector('.pre-listbox .rules-last-what').textContent, /^Last change here: saved sample's rules over Night shift as version 3/,
    'sample shows the overwrite saved from it');
});

// Bug this guards: the editor's rows said what a rule does but not when it does not apply: Shadow builds a large issue
// whole, a batch push waits for the combined run, and a card that lands or pushes is not counted in Cards at once.
test('v2 Presets: the editor says when Split large issues, Auto-push landed cards and Cards at once do not apply', () => {
  const w = open();
  act(pp(w), 'preset-new').click();
  const what = (k) => pp(w).querySelector(`.pre-detail .rules-row[data-rule="${k}"] .rules-what`).textContent;
  assert.match(what('split'), /Shadow: .*built whole/, `the split row: ${what('split')}`);
  assert.match(what('push'), /combined test run when Batch pushes after combined tests is On/, `the push row: ${what('push')}`);
  assert.match(what('cap'), /A card that lands or pushes does not count/, `the cap row: ${what('cap')}`);
});
