// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the row "Nightly whole-suite test" at Rules › Rules, in
// the group Testing & checks, part Release test suite: the control record's rules.nightly (whether the loop runs the
// pack's whole test on main, maintest() in lib/followups.sh), sent as `control rules nightly=on|off`. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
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
  delete r.control.rules.nightly;
  if (v !== 'none') r.control.rules.nightly = v;
  return d;
}

// Bugs this guards (#2993): rules.nightly had no row on the Board, so only `control rules nightly=on|off` could turn
// the loop's whole test on main on; or the row was not with the release test suite rows; or the default (false)
// showed On, or did not say the release check and Run full test suite still run the suite; or On sent nothing or
// another rule; or an engine before the rule was sent a choice it refuses.
test('Rules: Nightly whole-suite test is a row of Release test suite, Off for nightly false, and On sends nightly=on', async () => {
  const w = page();
  deliver(w, data(false));
  const r = () => rulesP(w).querySelector('[data-rule="nightly"]');
  const press = () => ['on', 'off'].map((o) => act(rulesP(w), `nightly-${o}`).getAttribute('aria-pressed'));
  assert.ok(r(), 'nightly is a row of the Rules tab');
  assert.equal(r().closest('.rules-set').dataset.set, 'testing', 'the row is in Testing & checks');
  assert.match(r().textContent, /Nightly whole-suite test/);
  assert.match(r().textContent, /off by default/);
  assert.equal(r().dataset.keys, 'rules.nightly');
  assert.deepEqual(press(), ['false', 'true'], 'nightly false (the default) shows Off');
  assert.match(r().textContent, /off: the loop runs no whole test on main\. The release check and Run full test suite still run the suite/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'nightly-on').click()), [{ action: 'rules', args: ['nightly=on'], repo: 'sample' }]);
  next(w, data(true));
  assert.deepEqual(press(), ['true', 'false'], 'nightly true shows On');
  assert.doesNotMatch(r().textContent, /off: the loop runs no whole test/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'nightly-off').click()), [{ action: 'rules', args: ['nightly=off'], repo: 'sample' }]);
  next(w, data('none'));
  assert.ok(act(rulesP(w), 'nightly-on').disabled && act(rulesP(w), 'nightly-off').disabled, 'an older engine is sent neither');
  assert.match(r().textContent, /needs a newer Conveyor/);
});
