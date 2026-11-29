// SPDX-License-Identifier: Apache-2.0
// antigravity (agy) on the Rules tab: the Builder, Reviewer and Judge model rows, the Pick settings seats and Model
// prices, with agy installed on the loop's host and its models in the pack's models.allowed. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { boot, deliver, settle, full, act, record, ruled, pricesP, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
// agy's slugs name the effort at their end, as `agy models` lists them; its --effort takes these (EFFORTS, lib/paths.sh).
const AGY = ['gemini-4-neon-high', 'gemini-3.1-pro-low'];
const AGY_EFFORTS = ['low', 'medium', 'high', 'xhigh', 'max'];
const ROLES = [['builder', 'model'], ['reviewer', 'reviewer'], ['judge', 'judge']];  // each row and the action its Save sends

// The snapshot with agy on the host for every seat (clis.antigravity) and its models allowed (allowed.antigravity),
// as modelsettings() (lib/control.sh) gives them, and the rule Pick settings on with no list.
function snap() {
  const d = full(), r = d.panels.rules.data;
  ROLES.forEach(([k]) => {
    const s = r.modelSettings[k];
    s.clis = { ...s.clis, antigravity: { models: AGY.slice(), efforts: AGY_EFFORTS.slice() } };
    s.allowed = { ...s.allowed, antigravity: AGY.slice() };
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
  const w = boot({ tab: 'rules' });
  deliver(w, snap());
  for (const [k, action] of ROLES) {
    assert.ok(values(act(row(w, k), `${k}-cli`)).includes('antigravity'), `the ${k}'s CLI menu offers antigravity`);
    set(w, act(row(w, k), `${k}-cli`), 'antigravity');
    assert.deepEqual(values(act(row(w, k), `${k}-model`)), ['', ...AGY, '*other'], `the ${k}'s model menu holds agy's models, then Other…`);
    assert.deepEqual(values(act(row(w, k), `${k}-effort`)), ['', ...AGY_EFFORTS], `the ${k}'s effort menu holds the efforts agy takes`);
    set(w, act(row(w, k), `${k}-model`), AGY[0]);
    w.reply = record({});
    act(row(w, k), `${k}-save`).click();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action, args: ['antigravity', AGY[0]], repo: 'sample' }], `the ${k}'s Save`);
  }
});

// Bug this guards: a Pick settings seat did not offer agy's models, or offered them with another program's efforts,
// so the pick could never give a seat an antigravity model.
test('Rules: each Pick settings seat offers agy\'s models with agy\'s efforts, and Save sends the list', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap());
  const seat = (k) => ruled(w).querySelector(`[data-rule="pick"] [data-seat="${k}"]`);
  for (const [k] of ROLES) {
    const add = act(seat(k), `pick-add-${k}`);
    assert.ok(AGY.every((m) => values(add).includes(m)), `the ${k}'s Add a model menu holds agy's models: ${values(add).join(', ')}`);
    set(w, add, AGY[1]);
    assert.deepEqual(values(act(seat(k), `pick-min-${k}-${AGY[1]}`)), ['', ...AGY_EFFORTS], `the ${k}'s menus hold the efforts agy takes`);
    set(w, act(seat(k), `pick-min-${k}-${AGY[1]}`), 'low');
    set(w, act(seat(k), `pick-max-${k}-${AGY[1]}`), 'high');
  }
  act(ruled(w), 'pick-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args || p.body), ROLES.map(([k]) => [k, `${AGY[1]}=low-high`]),
    'Save sends each seat\'s list as `conveyor.sh pick models` takes it');
});

// Bug this guards: agy's models had no built-in price, and the Board listed each one it offers as a model with no
// price, effort and all (gemini-4-neon-high). With the real built-in table (dashboard_limit.py card_costs, as
// snapshot.sh maps it) agy's priced models show in an Antigravity group, and only one with no published price is named.
// Also: an unpriced agy slug a seat runs and the pack allows is one Offered row, not its slug and its base twice; agy's
// Claude slug (claude-opus-5-5-high) a seat runs is in use as Opus 5.5, never offered with no price.
test('Rules: Model prices shows agy\'s models under Antigravity and names only an unpriced one', () => {
  const lim = fileURLToPath(new URL('../dashboard_limit.py', import.meta.url));
  const part = JSON.parse(execFileSync('python3', ['-c', `import sys, json; sys.path.insert(0, ${JSON.stringify(dirname(lim))}); import dashboard_limit as d
print(json.dumps(d.card_costs({"cards": []})))`], { encoding: 'utf8' }));
  const w = boot({ tab: 'rules' });
  const d = snap();
  d.panels.rules.data.prices = { builtIn: Object.entries(part.table).map(([model, r]) => ({ model, input: r[0], output: r[1], cacheRead: r[2], cacheWrite: r[3] ?? r[0] * 1.25 })),
    aliases: part.aliases, overrides: {}, names: part.names, seen: [] };
  d.panels.rules.data.modelSettings.reviewer.allowed.antigravity.push('gemini-3.7-flash-high');
  d.panels.rules.data.modelSettings.reviewer.model = 'gemini-3.7-flash-high';
  d.panels.rules.data.modelSettings.builder.model = 'claude-opus-5-5-high';
  deliver(w, d);
  const used = Array.from(pricesP(w).querySelectorAll('[data-price-group="use"] .rules-price'), (r) => r.dataset.model);
  assert.ok(used.includes('claude-opus-5-5'), `the builder's agy Claude slug is in use as its model: ${used.join(', ')}`);
  const group = pricesP(w).querySelector('[data-price-group="antigravity"]');
  assert.ok(group, 'an Antigravity group');
  const rows = Array.from(group.querySelectorAll('.rules-price'), (r) => r.dataset.model);
  assert.ok(['gemini-4-neon', 'gemini-3.1-pro', 'gemini-4-argon', 'gemini-3.8-flash'].every((m) => rows.includes(m)), `the Antigravity group: ${rows.join(', ')}`);
  assert.deepEqual(Array.from(pricesP(w).querySelectorAll('.rules-noprice'), (x) => x.dataset.model), ['gemini-3.7-flash-high'],
    'an agy slug of a priced model is priced as its model');
});
