// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the row "Auto-file docs sweeps" at Rules › Rules, in the
// group Automation & Foreman: the control record's rules.docsweeps (whether the loop files docs sweep cards,
// healssweep() in lib/heals.sh), sent as `control rules docsweeps=on|off`. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, rulesP, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Rules › Rules, the view of the rules' groups.
const page = () => v2({ query: '?tab=rules&view=rules' });
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// The Rules part with the rule as given; 'none' leaves it out (an engine before the rule).
function data(v) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.docsweeps;
  if (v !== 'none') r.control.rules.docsweeps = v;
  return d;
}

// Bugs this guards: rules.docsweeps had no row on the Board, so only `control rules docsweeps=on|off` could turn the
// loop's docs sweeps on; or the row was not in Automation & Foreman; or the default (false) showed On; or On sent nothing or
// another rule; or an engine before the rule was sent a choice it refuses.
test('Rules: Auto-file docs sweeps is a row of Automation & Foreman, Off for docsweeps false, and On sends docsweeps=on', async () => {
  const w = page();
  deliver(w, data(false));
  const r = () => rulesP(w).querySelector('[data-rule="docsweeps"]');
  const press = () => ['on', 'off'].map((o) => act(rulesP(w), `docsweeps-${o}`).getAttribute('aria-pressed'));
  assert.ok(r(), 'docsweeps is a row of the Rules tab');
  assert.equal(r().closest('.rules-set').dataset.set, 'automation', 'the row is in Automation & Foreman');
  assert.match(r().textContent, /Auto-file docs sweeps/);
  assert.equal(r().dataset.keys, 'rules.docsweeps');
  assert.deepEqual(press(), ['false', 'true'], 'docsweeps false (the default) shows Off');
  assert.match(r().textContent, /off: the loop files none/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'docsweeps-on').click()), [{ action: 'rules', args: ['docsweeps=on'], repo: 'sample' }]);
  next(w, data(true));
  assert.deepEqual(press(), ['true', 'false'], 'docsweeps true shows On');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'docsweeps-off').click()), [{ action: 'rules', args: ['docsweeps=off'], repo: 'sample' }]);
  next(w, data('none'));
  assert.ok(act(rulesP(w), 'docsweeps-on').disabled && act(rulesP(w), 'docsweeps-off').disabled, 'an older engine is sent neither');
  assert.match(r().textContent, /needs a newer Conveyor/);
});
