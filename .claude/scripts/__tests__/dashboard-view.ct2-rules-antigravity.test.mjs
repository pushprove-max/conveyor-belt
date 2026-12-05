// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom, with antigravity (agy) installed on the loop's host and
// its models in the pack's models.allowed: the Builder, Reviewer and Judge model rows and the Pick settings seats at
// Rules › Rules, and Model prices at Rules › Model Prices. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deliver, next, settle, full, act, record, ruled, pricesP, panel, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at the Rules view given: rules (the rules' groups) or prices (Model Prices).
const page = (view = 'rules') => v2({ query: `?tab=rules&view=${view}` });
// agy's slugs name the effort at their end, as `agy models` lists them; its --effort takes these (EFFORTS, lib/paths.sh).
const AGY = ['gemini-4-neon-high', 'gemini-3.1-pro-low'];
const AGY_EFFORTS = ['low', 'medium', 'high', 'xhigh', 'max'];
// Neon's own efforts, as modelsettings() gives them in modelEfforts when `agy models` lists gemini-4-neon-low to
// gemini-4-neon-xhigh (modeleffs(), lib/paths.sh): agy refuses max for Neon. `agy models` lists gemini-3.1-pro at low
// only, so its own list is low.
const NEON = ['low', 'medium', 'high', 'xhigh'];
// The host's `agy models` report: Neon at each of its efforts (AGY[0] among them), and AGY[1].
const LISTED = [...NEON.map((f) => `gemini-4-neon-${f}`), AGY[1]];
const ROLES = [['builder', 'model'], ['reviewer', 'reviewer'], ['judge', 'judge']];  // each row and the action its Save sends

// The snapshot with agy on the host for every seat (clis.antigravity) and its models allowed (allowed.antigravity),
// as modelsettings() (lib/control.sh) gives them, and the rule Pick settings on with no list.
function snap() {
  const d = full(), r = d.panels.rules.data;
  ROLES.forEach(([k]) => {
    const s = r.modelSettings[k];
    s.clis = { ...s.clis, antigravity: { models: LISTED.slice(), efforts: AGY_EFFORTS.slice() } };
    s.allowed = { ...s.allowed, antigravity: AGY.slice() };
    // modelsettings() (byagy(), pylib/control/seats.py) keys each allowed model and each slug of the report, also by
    // its name with no effort at its end, which Other… takes.
    s.modelEfforts = Object.fromEntries([...LISTED.map((m) => [m, NEON.slice()]), ['gemini-4-neon', NEON.slice()], [AGY[1], ['low']], ['gemini-3.1-pro', ['low']]]);
  });
  r.control = { ...r.control, rules: { ...r.control.rules, pick: 'on' } };
  r.packPick = { lists: {}, efforts: { ...(r.packPick && r.packPick.efforts), antigravity: AGY_EFFORTS.slice() } };
  return d;
}
const row = (w, k) => ruled(w).querySelector(`[data-rule="${k}"]`);
const values = (sel) => Array.from(sel.options, (o) => o.value);
const set = (w, el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };

// Bug this guards: a role's model row did not offer antigravity, or offered it with no models, so agy could run a
// seat only from the command line; and a Save of it sent words `conveyor.sh control` does not take.
test('Rules: each role\'s model row offers antigravity and its models, and Save sends them', async () => {
  const w = page();
  deliver(w, snap());
  for (const [k, action] of ROLES) {
    assert.ok(values(act(row(w, k), `${k}-cli`)).includes('antigravity'), `the ${k}'s CLI menu offers antigravity`);
    set(w, act(row(w, k), `${k}-cli`), 'antigravity');
    assert.deepEqual(values(act(row(w, k), `${k}-model`)), ['', ...LISTED, '*other'], `the ${k}'s model menu holds agy's models, then Other…`);
    assert.deepEqual(values(act(row(w, k), `${k}-effort`)), ['', ...AGY_EFFORTS], `the ${k}'s effort menu holds the efforts agy takes`);
    // Bug this guards: the effort menu offered max for Neon, and a max picked on another model was kept for Neon and
    // sent with its Save, though agy refuses it. max is picked with no model yet, whose menu (agy's EFFORTS) holds it.
    set(w, act(row(w, k), `${k}-effort`), 'max');
    assert.equal(act(row(w, k), `${k}-effort`).value, 'max', `the ${k}'s max is picked before Neon`);
    set(w, act(row(w, k), `${k}-model`), AGY[0]);
    assert.deepEqual(values(act(row(w, k), `${k}-effort`)), ['', ...NEON], `the ${k}'s effort menu holds Neon's own efforts, with no max`);
    w.reply = record({});
    act(row(w, k), `${k}-save`).click();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action, args: ['antigravity', AGY[0]], repo: 'sample' }], `the ${k}'s Save`);
  }
});

// Bug this guards: with Neon's name typed under Other…, the effort menu still offered max, drawn before the name was
// typed, and Save sent the max picked before, which agy refuses for Neon.
test('Rules: a model typed under Other… gets its own efforts, and an effort it does not take is not sent', async () => {
  const w = page();
  deliver(w, snap());
  set(w, act(row(w, 'builder'), 'builder-cli'), 'antigravity');
  set(w, act(row(w, 'builder'), 'builder-effort'), 'max');  // with no model yet: agy's EFFORTS hold max
  assert.equal(act(row(w, 'builder'), 'builder-effort').value, 'max', 'max is picked before the name is typed');
  set(w, act(row(w, 'builder'), 'builder-model'), '*other');
  const field = act(row(w, 'builder'), 'builder-model-other');
  field.value = 'gemini-4-neon';
  field.dispatchEvent(new w.Event('input'));
  const effort = act(row(w, 'builder'), 'builder-effort');
  assert.deepEqual([values(effort), effort.value], [['', ...NEON], ''], 'typed gemini-4-neon: Neon\'s own efforts, and the max picked before goes back to the default');
  w.reply = record({});
  act(row(w, 'builder'), 'builder-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['antigravity', 'gemini-4-neon']], 'Save of typed gemini-4-neon sends no max');
});

// Bug this guards: a Neon draft left at max while the model list had no own efforts for Neon showed Default effort
// once the new list came, but its Save still sent max, which agy refuses for Neon.
test('Rules: a draft kept from an older model list drops the effort its model no longer takes', async () => {
  const w = page(), old = snap();
  Object.values(old.panels.rules.data.modelSettings).forEach((s) => { delete s.modelEfforts; });
  deliver(w, old);
  set(w, act(row(w, 'builder'), 'builder-cli'), 'antigravity');
  set(w, act(row(w, 'builder'), 'builder-model'), AGY[0]);
  set(w, act(row(w, 'builder'), 'builder-effort'), 'max');
  next(w, snap());
  const effort = act(row(w, 'builder'), 'builder-effort');
  assert.deepEqual([values(effort), effort.value], [['', ...NEON], ''], 'the new list: Neon\'s own efforts, at the default effort');
  w.reply = record({});
  act(row(w, 'builder'), 'builder-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['antigravity', AGY[0]]], `Save of the kept ${AGY[0]} draft sends no max`);
});

// Bug this guards: a Pick settings seat did not offer agy's models, or offered them with another program's efforts,
// so the pick could never give a seat an antigravity model; and it offered max for Neon, which agy refuses.
test('Rules: each Pick settings seat offers agy\'s models with agy\'s efforts, and Save sends the list', async () => {
  const w = page();
  deliver(w, snap());
  const seat = (k) => ruled(w).querySelector(`[data-rule="pick"] [data-seat="${k}"]`);
  for (const [k] of ROLES) {
    const add = act(seat(k), `pick-add-${k}`);
    assert.ok(AGY.every((m) => values(add).includes(m)), `the ${k}'s Add a model menu holds agy's models: ${values(add).join(', ')}`);
    set(w, add, AGY[0]);
    for (const end of ['min', 'max']) {
      assert.deepEqual(values(act(seat(k), `pick-${end}-${k}-${AGY[0]}`)), ['', ...NEON], `the ${k}'s ${end} menu holds Neon's own efforts, with no max`);
    }
    set(w, act(seat(k), `pick-min-${k}-${AGY[0]}`), 'low');
    set(w, act(seat(k), `pick-max-${k}-${AGY[0]}`), 'high');
    // A second model offers its own list, not Neon's or agy's EFFORTS: a menu left empty would fail here.
    set(w, act(seat(k), `pick-add-${k}`), AGY[1]);
    for (const end of ['min', 'max']) {
      assert.deepEqual(values(act(seat(k), `pick-${end}-${k}-${AGY[1]}`)), ['', 'low'], `the ${k}'s ${end} menu of ${AGY[1]} holds its own efforts`);
    }
  }
  act(ruled(w), 'pick-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args || p.body), ROLES.map(([k]) => [k, `${AGY[0]}=low-high`, AGY[1]]),
    'Save sends each seat\'s list as `conveyor.sh pick models` takes it');
});

// Bug this guards: a Neon bound of max saved before Neon's own efforts were read showed as Any, yet Save of the seat
// still sent it, and the refusal named an effort the menu did not show.
test('Rules: a saved Pick settings bound the model does not take shows as itself, not as Any', () => {
  const w = page(), d = snap();
  d.panels.rules.data.packPick.lists = { builder: { [AGY[0]]: { min: 'max', max: 'max' } } };
  deliver(w, d);
  const seat = ruled(w).querySelector('[data-rule="pick"] [data-seat="builder"]');
  for (const end of ['min', 'max']) {
    const sel = act(seat, `pick-${end}-builder-${AGY[0]}`);
    assert.deepEqual([sel.value, sel.selectedOptions[0].textContent], ['max', 'max (not taken)'], `the saved ${end} max of Neon`);
  }
});

// Bug this guards: agy's models had no built-in price, and the Board listed each one it offers as a model with no
// price, effort and all (gemini-4-neon-high). With the real built-in table (dashboard_limit.py card_costs, as
// snapshot.sh maps it) agy's priced models are in the fold of the other models (Antigravity, by family), each at its
// built-in price, and only one with no published price is named. Also: an unpriced agy slug a seat runs and the pack
// allows is named once, in its seat's tile, not its slug and its base twice; agy's Claude slug (claude-opus-5-5-high) a
// seat runs is in use as Opus 5.5, never offered with no price.
test('Rules: Model prices shows agy\'s models under Antigravity and names only an unpriced one', () => {
  const lim = fileURLToPath(new URL('../dashboard_limit.py', import.meta.url));
  const part = JSON.parse(execFileSync('python3', ['-c', `import sys, json; sys.path.insert(0, ${JSON.stringify(dirname(lim))}); import dashboard_limit as d
print(json.dumps(d.card_costs({"cards": []})))`], { encoding: 'utf8' }));
  const w = page('prices');
  assert.equal(panel(w, 'rules-prices').hasAttribute('data-ct-off'), false, 'Rules › Model Prices shows the panel');
  const d = snap();
  d.panels.rules.data.prices = { builtIn: Object.entries(part.table).map(([model, r]) => ({ model, input: r[0], output: r[1], cacheRead: r[2], cacheWrite: r[3] ?? r[0] * 1.25 })),
    aliases: part.aliases, overrides: {}, names: part.names, seen: [] };
  d.panels.rules.data.modelSettings.reviewer.allowed.antigravity.push('gemini-3.7-flash-high');
  d.panels.rules.data.modelSettings.reviewer.model = 'gemini-3.7-flash-high';
  d.panels.rules.data.modelSettings.builder.model = 'claude-opus-5-5-high';
  deliver(w, d);
  const tile = (seat) => pricesP(w).querySelector(`.rules-price-seat[data-seat="${seat}"]`);
  const seen = (seat) => [tile(seat).dataset.model, tile(seat).querySelector('.rules-price-seatname').textContent, tile(seat).querySelector('.rules-price-seathead').textContent];
  assert.deepEqual(seen('builder'), ['claude-opus-5-5', 'Opus 5.5', 'BuilderBuilt-in'], `the builder's agy Claude slug is in use as its model: ${tile('builder').textContent}`);
  assert.deepEqual(seen('reviewer'), ['gemini-3.7-flash-high', 'gemini-3.7-flash-high', 'ReviewerNo price'], `the reviewer's unpriced agy slug is named in its tile: ${tile('reviewer').textContent}`);
  // Find a model shows the fold's models that match, its first 8 lines being the newest Claude models.
  const find = act(pricesP(w), 'price-search');
  find.value = 'gemini';
  find.dispatchEvent(new w.Event('input', { bubbles: true }));
  const lines = Array.from(pricesP(w).querySelectorAll('details.rules-price-rest .rules-price-line'), (l) => [l.dataset.model, l.textContent.includes('Built-in'), l.querySelector('.rules-price-lineprice').textContent]);
  // Each at the input / output price of the built-in table, so a price drawn from the wrong field fails here.
  const want = ['gemini-4-neon', 'gemini-3.1-pro', 'gemini-4-argon', 'gemini-3.8-flash'].map((m) => [m, true, `$${part.table[m][0]} / $${part.table[m][1]}`]);
  assert.deepEqual(want.map(([m]) => lines.find(([x]) => x === m) || [m, 'no line']), want, `agy's models at their built-in price: ${lines.join(' | ')}`);
  assert.deepEqual(lines.filter(([m]) => /-(low|medium|high|xhigh|max)$/.test(m)), [], 'an agy slug of a priced model is priced as its model, not a line of its own');
  assert.deepEqual(Array.from(pricesP(w).querySelectorAll('.rules-noprice, .rules-unpriced'), (x) => x.dataset.model), [], 'the unpriced slug is named once, in its tile');
});
