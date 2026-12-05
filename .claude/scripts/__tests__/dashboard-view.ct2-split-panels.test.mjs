// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page (index.html): the Board part and the Rules part are each drawn as more than one panel (issue 9),
// each panel with its own section, its own line for what an action in it did, and a redraw from the live feed. Each
// panel is read as a user sees it, in its view (shown()). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { clone, iso, T0, deliver, full, act, cases, settle, panel, order, CONTROL } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The full snapshot with one built-in model price.
const priced = () => {
  const d = full();
  d.panels.rules.data.prices = { builtIn: [{ model: 'claude-opus-5-5', input: 4, output: 20, cacheRead: 0.2 }], overrides: {} };
  return d;
};
// Bug: a panel drawn without the frame every panel has, so it cannot be folded away (v2 keeps each panel's collapse,
// ct-shell.js fixLayout()) or has no body of its own. p: each panel's element by its id.
const framed = (p) => Object.entries(p).forEach(([id, el]) => {
  assert.ok(el.querySelector('.tool.collapse'), `${id} has the frame's collapse control`);
  assert.ok(el.querySelector('.panel-body'), `${id} has the frame's body`);
});

// Bug: the Rules tab was one long column, Model prices under the rules with nothing to set it apart or fold it away.
// Redesign B: All projects, Presets, Rules, Projects and Foremen and Model prices are each a panel with its own section.
// Bug (#1885): the presets were four panels below the rules; they are one, Presets.
const RULES_PART = ['rules-presets', 'rules', 'rules-prices'];
test('v2 Rules: each Rules panel holds its own section and no other, Model prices keeps Add model, each part panel has its own line', () => {
  const w = v2({ tab: 'rules' });
  deliver(w, priced());
  const ids = ['machine-all', 'rules-presets', 'rules', 'machine', 'rules-prices'];
  const p = Object.fromEntries(ids.map((id) => [id, shown(w, id)]));
  for (const id of ids) assert.equal(p[id].dataset.state, 'ready', `${id} is drawn`);
  framed(p);
  // Each section is in its panel and in no other. All projects draws its own rows as rules rows too (.allp).
  const home = { '.rules-row:not(.allp > .rules-row)': 'rules', '.allp': 'machine-all', '.rules-prices': 'rules-prices', '.projects': 'machine' };
  for (const [sel, id] of Object.entries(home)) {
    assert.deepEqual(ids.filter((x) => p[x].querySelector(sel)), [id], `${sel} is in ${id} alone`);
  }
  assert.ok(act(p['rules-prices'], 'price-add'), 'Model prices keeps its Add model');
  // Each panel of the Rules part has its own line, for what an action in it did.
  assert.deepEqual(ids.filter((x) => p[x].querySelector('.rules-note')), RULES_PART);
});

// Bug: the tab's one line was in the Rules panel alone: with Rules folded away, Save in Model prices said nothing the
// owner could see.
test('v2 Rules: what an action did shows in the panel it was done in, and no other', () => {
  const w = v2({ tab: 'rules' });
  deliver(w, priced());
  // Each Rules panel whose line says something: [its id, the line].
  const said = () => RULES_PART.map((x) => [x, shown(w, x).querySelector('.rules-note').textContent]).filter(([, t]) => t);
  act(shown(w, 'rules-prices'), 'price-add').click();
  act(shown(w, 'rules-prices'), 'price-add-save').click();
  assert.deepEqual(said(), [['rules-prices', 'Give the model ID, as sessions report it.']]);
  const area = act(shown(w, 'rules'), 'area-name');
  area.value = 'two words'; area.dispatchEvent(new w.Event('input'));
  act(shown(w, 'rules'), 'area-off').click();
  assert.deepEqual(said().map(([x]) => x), ['rules'], 'the Model prices line is emptied');
});

// Bug: the tab's one line, and its Undo, was in Board alone: with Board folded away, Pause in Loop said nothing the
// owner could see, and its Undo was out of reach.
const BOARD_PART = ['board-loop', 'board', 'board-push'];
test('v2 Board part: Pause\'s answer and Undo show in Pause and stop, even when Held and queued issues is used while it is out', async () => {
  const c = v2();
  deliver(c, full());
  let answer;
  c.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = r; }) };
  act(shown(c, 'board-loop'), 'pause').click();
  await settle();
  // Typing in Held and queued issues' filter while Pause is out does not move its answer there.
  const f = shown(c, 'board').querySelector('[data-filter="text"]');
  f.value = '2'; f.dispatchEvent(new c.Event('input'));
  answer(JSON.stringify(CONTROL));
  await settle();
  const lines = BOARD_PART.filter((x) => shown(c, x).querySelector('.board-note').textContent);
  assert.deepEqual(lines, ['board-loop']);
  assert.match(shown(c, 'board-loop').querySelector('.board-note').textContent, /^Done\..*Undo$/);
  assert.ok(act(shown(c, 'board-loop').querySelector('.board-note'), 'undo'), 'its Undo is in Pause and stop');
});

// Bug: the Control tab's Board held the loop's controls, the push and the full suite, and the card columns in one panel.
// Redesign B: they are three panels, each with its own controls.
test('v2 Board part: Pause and Stop in Pause and stop, Push landed and Run full test suite in Push and tests, the cards in Held and queued issues', () => {
  const w = v2();
  deliver(w, full());
  // Every Overview panel in the page, in a view or not (belt, On the Belt, shows beside board-loop): a control or the
  // card columns drawn twice, in a panel other than its own, is found. Bug: Needs you is an Overview panel moved out of
  // #grid into the Action Dock (parts/ct-shell.js), so order() alone missed a Pause or card column drawn there.
  assert.ok(w.document.getElementById('action-dock').contains(panel(w, 'needs')), 'Needs you is in the Action Dock');
  const all = order(w).concat('needs');
  assert.ok(BOARD_PART.concat('belt').every((x) => all.includes(x)), `the Overview panels are in the page: ${all}`);
  framed(Object.fromEntries(all.map((x) => [x, panel(w, x)])));
  const where = (a) => all.filter((x) => act(panel(w, x), a));
  assert.deepEqual(['pause', 'stop', 'push-landed', 'full-test'].map(where), [['board-loop'], ['board-loop'], ['board-push'], ['board-push']],
    'Pause and Stop in Pause and stop; Push landed and Run full test suite in Push and tests');
  assert.deepEqual(all.filter((x) => panel(w, x).querySelector('.board-col')), ['board'], 'the cards in their columns in Held and queued issues');
});

// Bug: a part the live feed sends is drawn in every panel drawn from it, not in the part's own panel alone.
test('v2 live feed: a new Rules part redraws each Rules panel, Model prices too', () => {
  const w = v2({ tab: 'rules', feed: true });
  const es = w.sources[0];
  es.readyState = 0; es.emit('error');
  deliver(w, full());
  es.readyState = 1; es.emit('open');
  // Model prices is put in view before the part comes, and read after it with no view change: a view change redraws
  // from the saved snapshot, so it would show the new price even when the part's event drew nothing.
  shown(w, 'rules-prices');
  // The models it prices, not in use (the fold's lines, those with no price left out); the OpenCode ones are the build
  // machine's, the same in every part.
  const models = () => Array.from(panel(w, 'rules-prices').querySelectorAll('.rules-price-rest .rules-price:not(.rules-noprice)'), (r) => r.dataset.model).filter((m) => !m.startsWith('opencode:'));
  assert.notDeepEqual(models(), ['claude-new-9'], 'the first snapshot does not price the new model');
  const part = clone(full().panels.rules);
  part.data.prices = { builtIn: [{ model: 'claude-new-9', input: 3, output: 15, cacheRead: 0.3 }], overrides: {} };
  es.emit('panel', { id: 'rules', part, updatedAt: iso(T0 + 60000) });
  assert.equal(panel(w, 'rules-prices').hasAttribute('data-ct-off'), false, 'Model prices is still in view');
  assert.deepEqual(models(), ['claude-new-9']);
});
