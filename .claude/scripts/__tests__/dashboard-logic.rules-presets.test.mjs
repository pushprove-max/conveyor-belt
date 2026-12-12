// SPDX-License-Identifier: Apache-2.0
// The Rules presets, data alone. The presets list as shown across the projects of one machine (presetsShown(),
// parts/rules-prices.js): the part is run in a bare context with its state S and list as its shared helpers. The Presets
// editor's rules that use no page (parts/rules-presets.js): countOf(), the "<n> of <all> <what>" count of an editor
// group's head and of a Setup step on its rail (parts/rules-setup.js), and seatOffer(), the preset seat's model list.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let factory = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-prices.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (n, f) => { if (n === 'rules-prices') factory = f; } } } });
const S = { d: null, read: null, presetsSaved: new Map() };
const list = (v) => (Array.isArray(v) ? v : []);
const api = factory({ S, list });

let presets = null;
const shared = { list, ROWKEYS: { cap: ['cap'] }, ROWCOPY: {}, BATCH_SIZES: [], MUT_WHEN: [], MUT_MIN: [], USD_STEPS: [] };
const window = { DASH_BENCH_PAGES: [], DASH_APP: { part: (name, fn) => { presets = fn(shared); }, control: { hear: () => {} } } };
const load = (name, w) => vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${name}.js`, import.meta.url), 'utf8'), { window: w });
load('rules-presets', window);

test('Debug and preset seats use the shared roster so pack-only models cannot disappear or move ahead of CLI models', (t) => {
  load('ct-shell-rules', window);
  const role = { clis: { codex: { models: ['second', 'first'] } }, allowed: { codex: ['first', 'pack'], claude: ['elsewhere'] } };
  const expected = window.CT_SHELL.roleModels(role, 'codex', role.clis.codex);
  assert.deepEqual([...expected], ['second', 'first', 'pack']);
  const roster = t.mock.method(window.CT_SHELL, 'roleModels');
  let debug;
  load('tests-debug', { CT_SHELL: window.CT_SHELL, DASH_APP: { part: (name, fn) => {
    debug = fn({ S: { d: role }, ta: () => role, obj: (v) => v });
  } } });
  assert.deepEqual(debug.modelsOf('codex'), expected);
  assert.equal(roster.mock.callCount(), 1);
  assert.deepEqual(presets.seatOffer({ reviewer: role }, 'tests', { cli: 'codex' }, false).listed, expected);
  assert.equal(roster.mock.callCount(), 2);
  const missing = presets.seatOffer({ reviewer: role }, 'reviewer', { cli: 'claude', model: '' }, false);
  assert.deepEqual([...missing.listed], ['elsewhere'], 'an uninstalled saved CLI lost its pack models');
  assert.deepEqual([...presets.seatOffer({ builder: role }, 'fix', null, false).listed], ['first', 'pack', 'elsewhere']);
});

// Bug it catches: a preset save was kept for the project it was made in only, so another project on the same machine
// (all read one presets file), read before the host's answer, showed the deleted preset again in its list and badge.
test('presetsShown: a preset deleted in one project stays gone in another project of the machine', () => {
  const book = { presets: [{ id: 'lean', version: 1 }, { id: 'mine', version: 1 }], here: null };
  S.presetsSaved.set('o/r', { repo: 'o/r', for: book, at: 200, over: api.presetsAfter(book, ['delete', 'mine'], '') });
  const other = { repo: 'o/other', presets: book };
  assert.deepEqual([150, 300].map((read) => api.presetsShown(other, read).presets.map((x) => x.id).join(' ')), ['lean', 'lean mine'],
    'read before the answer: the delete shows; read after it: the snapshot shows');
});

// Bug it catches: a count that reads the rules shown rather than those has() holds, or that counts a group with no
// rules as anything but 0 of 0, so a group head or a Setup step says a wrong count.
test('countOf: how many of the rules the test holds, of all of them', () => {
  const on = new Set(['cap', 'guard']);
  assert.equal(presets.countOf(['cap', 'guard', 'lanes'], (k) => on.has(k), 'in preset'), '2 of 3 in preset');
  assert.equal(presets.countOf(['lanes'], (k) => on.has(k), 'set'), '0 of 1 set');
  assert.equal(presets.countOf([], (k) => on.has(k), 'in preset'), '0 of 0 in preset');
});

// Bug it catches: a project whose record names a built-in preset that a release deleted (solo) showed only "no longer
// in the list" on the line Preset in use, not the list's "no longer a built-in preset"; or a preset of yours that you
// deleted, or the note of another preset than the one in force, was said to be a built-in one. It takes the view, not
// the list as shown: a save in a project with no preset in use showed that project's list, with here null, in a project
// that uses solo until the save's answer came, and the line said "no longer in the list".
test('goneSaid: the words for a preset in force that the list no longer has', () => {
  const view = (here) => ({ repo: 'o/r', presets: { presets: [], here } });
  const d = view({ id: 'solo', note: 'no longer a built-in preset' });
  assert.equal(presets.goneSaid(d, 'solo'), 'no longer a built-in preset', 'here names solo with its note, in force solo');
  assert.equal(presets.goneSaid(d, 'mine'), 'no longer in the list', 'here names solo, in force mine');
  assert.equal(presets.goneSaid(view({ id: 'mine', note: null }), 'mine'), 'no longer in the list', 'here names mine with no note');
  assert.equal(presets.goneSaid(view(null), 'solo'), 'no longer in the list', 'here null');
  assert.equal(presets.goneSaid({ repo: 'o/r' }, 'solo'), 'no longer in the list', 'a snapshot without presets');
});
