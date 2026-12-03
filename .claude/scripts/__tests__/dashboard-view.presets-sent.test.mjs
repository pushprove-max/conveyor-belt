// SPDX-License-Identifier: Apache-2.0
// The Presets panel's line Last change here (parts/rules-presets.js): a change sent from the panel is kept as the
// project's last one only once the host saved it, and for the project it was sent for; and the editor's rule rows say
// when their rule does not apply. Shared setup: dashboard-view.helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { boot, deliver, settle, full, act, panel, clone, CONTROL, pickProject } from './dashboard-view.helpers.mjs';

const NIGHT = { id: 'saved-0', name: 'Night shift', from: null, version: 2, what: '', builtin: false, set: { cap: 3 } };
const BUG = { id: 'saved-1', name: 'Bug bash', from: null, version: 1, what: '', builtin: false, set: { cap: 2 } };
const NO = 'conveyor: preset saved-0 is at version 3 now, not the version 2 that was edited: open it again; nothing saved';
// Project sample and a second project, other-app, with the same presets.
function data() {
  const d = full(), r = d.panels.rules.data;
  r.presets = { file: 'presets.json', unread: null, presets: [NIGHT, BUG], skipped: [], here: null };
  const other = { ...clone(r), repo: 'other-app', control: clone(CONTROL) };
  Object.assign(r, { repos: ['sample', 'other-app'], others: { 'other-app': other } });
  d.panels.machine.data.repos = ['sample', 'other-app'];
  return d;
}
const pp = (w) => panel(w, 'rules-presets');
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const open = () => { const w = boot({ query: '?tab=rules&project=sample' }); deliver(w, data()); return w; };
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

// Bug this guards: Apply kept itself as the panel's last change before the host answered, so a refused Apply (a
// preset deleted since) took the place of the last change done here, and the line lost that change and its Undo.
test('Presets: a refused Apply leaves the last change\'s line and its Undo', async () => {
  const w = open();
  await applyBug(w);
  refuse(w);
  act(pp(w), 'preset-pick-saved-0').click();
  assert.equal((await sent(w, () => act(pp(w), 'preset-apply').click())).length, 1, 'the Apply of Night shift is sent and refused');
  lastIs(w, 'applied Bug bash', 'after Apply of Bug bash then a refused Apply of Night shift');
});

// Bug this guards: the editor's Save kept itself as the last change before the host answered, so a stale draft the
// host refused hid the Undo of the last preset applied.
test('Presets: a refused editor save leaves the last change\'s line and its Undo', async () => {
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
test('Presets: an Overwrite answered after a switch shows on its own project, and the other keeps its line', async () => {
  const w = open();
  pickProject(w, 'other-app');
  await applyBug(w);
  pickProject(w, 'sample');
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }) };
  const s = act(pp(w), 'preset-over-pick'); s.value = 'saved-0'; s.dispatchEvent(new w.Event('change'));
  act(pp(w), 'preset-overwrite').click();
  act(pp(w), 'preset-overwrite').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.repo, p.body.args[0]]), [['sample', 'save']], 'the overwrite is sent for sample');
  pickProject(w, 'other-app');
  answer('saved');
  await settle(); await settle();
  lastIs(w, 'applied Bug bash', 'other-app, on screen when the overwrite of sample was answered');
  pickProject(w, 'sample');
  assert.match(pp(w).querySelector('.pre-listbox .rules-last-what').textContent, /^Last change here: saved sample's rules over Night shift as version 3/,
    'sample shows the overwrite saved from it');
});

// Bug this guards: the editor's rows said what a rule does but not when it does not apply: Shadow builds a large issue
// whole, a batch push waits for the combined run, and a card that lands or pushes is not counted in Cards at once.
test('Presets: the editor says when Split large issues, Auto-push landed cards and Cards at once do not apply', () => {
  const w = open();
  act(pp(w), 'preset-new').click();
  const what = (k) => pp(w).querySelector(`.pre-detail .rules-row[data-rule="${k}"] .rules-what`).textContent;
  assert.match(what('split'), /Shadow: .*built whole/, `the split row: ${what('split')}`);
  assert.match(what('push'), /combined test run when Batch pushes after combined tests is On/, `the push row: ${what('push')}`);
  assert.match(what('cap'), /A card that lands or pushes does not count/, `the cap row: ${what('cap')}`);
});
