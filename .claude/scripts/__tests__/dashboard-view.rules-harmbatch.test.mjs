// SPDX-License-Identifier: Apache-2.0
// The Rules tab's row "Auto-file harm batches" in the group Automation & Foreman: the control record's rules.harmbatch (whether the loop
// files harm batch cards, healsharmbatch() in lib/healsharmbatch.sh), sent as `control rules harmbatch=on|off`.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, full, act, rulesP, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// The Rules part with the rule as given; 'none' leaves it out (an engine before the rule).
function data(v) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.harmbatch;
  if (v !== 'none') r.control.rules.harmbatch = v;
  return d;
}

// Bugs this guards: rules.harmbatch had no row on the Board, so only `control rules harmbatch=on|off` could turn it
// on; or the row had no help text or was not in Automation & Foreman; or the default (false) showed On; or On sent nothing or
// another rule; or an engine before the rule was sent a choice it refuses.
test('Rules: Auto-file harm batches is a row of Automation & Foreman with its help text, Off for harmbatch false, and On sends harmbatch=on', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, data(false));
  const r = () => rulesP(w).querySelector('[data-rule="harmbatch"]');
  const press = () => ['on', 'off'].map((o) => act(rulesP(w), `harmbatch-${o}`).getAttribute('aria-pressed'));
  assert.ok(r(), 'harmbatch is a row of the Rules tab');
  assert.equal(r().closest('.rules-set').dataset.set, 'automation', 'the row is in Automation & Foreman');
  assert.match(r().textContent, /Auto-file harm batches/);
  assert.match(r().querySelector('.rules-what').textContent, /harm batch card of up to 10 parked harm entries/);
  assert.equal(r().dataset.keys, 'rules.harmbatch');
  assert.deepEqual(press(), ['false', 'true'], 'harmbatch false (the default) shows Off');
  assert.match(r().textContent, /off: the loop files none/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'harmbatch-on').click()), [{ action: 'rules', args: ['harmbatch=on'], repo: 'sample' }]);
  next(w, data(true));
  assert.deepEqual(press(), ['true', 'false'], 'harmbatch true shows On');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'harmbatch-off').click()), [{ action: 'rules', args: ['harmbatch=off'], repo: 'sample' }]);
  next(w, data('none'));
  assert.ok(act(rulesP(w), 'harmbatch-on').disabled && act(rulesP(w), 'harmbatch-off').disabled, 'an older engine is sent neither');
  assert.match(r().textContent, /needs a newer Conveyor/);
});
