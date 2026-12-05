// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the row "Follow-up depth" at Rules › Rules, in the group
// Which issues to build: the control record's rules.followupdepth (the follow-up depth cap, fudepthcap() in
// conveyor/lib/paths.sh), sent as `control rules followupdepth=<n>`. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, act, rulesP, full, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Rules › Rules, the view of the rules' groups.
const page = () => v2({ query: '?tab=rules&view=rules' });
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// The Rules part with the rule as given; 'none' leaves it out (an engine before the rule).
function data(v) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.followupdepth;
  if (v !== 'none') r.control.rules.followupdepth = v;
  return d;
}

// Bugs this guards: the cap had no row on the Board, so only `control rules followupdepth=<n>` could change it; the
// row was not in Which issues to build or had no help text; it drew other buttons than 1 to 5, or did not press the
// cap in force; a press sent nothing, another rule or another number, or sent the cap in force again; an engine
// before the rule was drawn at another value than its default 3, with no note, or was sent a value it refuses.
test('Rules: Follow-up depth shows 1 to 5 with the cap in force pressed, and a press sends followupdepth=<n>', async () => {
  const w = page();
  deliver(w, data(4));
  const r = () => rulesP(w).querySelector('[data-rule="followupdepth"]');
  const btn = (n) => act(rulesP(w), `followupdepth-${n}`);
  const press = () => [1, 2, 3, 4, 5].map((n) => btn(n).getAttribute('aria-pressed'));
  assert.ok(r(), 'followupdepth is a row of the Rules tab');
  assert.equal(r().closest('.rules-set').dataset.set, 'queue', 'the row is in Queue & intake');
  assert.equal(r().querySelector('.board-label').textContent, 'Follow-up depth');
  assert.match(r().querySelector('.rules-what').textContent, /files no new follow-up/, 'the row has its help text');
  assert.equal(r().dataset.keys, 'rules.followupdepth');
  assert.deepEqual(Array.from(r().querySelectorAll('button'), (b) => b.textContent), ['1', '2', '3', '4', '5']);
  assert.deepEqual(press(), ['false', 'false', 'false', 'true', 'false'], 'followupdepth 4 shows 4 pressed');
  assert.deepEqual(await sent(w, () => btn(4).click()), [], 'the cap in force is not sent again');
  assert.deepEqual(await sent(w, () => btn(2).click()), [{ action: 'rules', args: ['followupdepth=2'], repo: 'sample' }]);
  next(w, data(5));
  assert.deepEqual(press(), ['false', 'false', 'false', 'false', 'true'], 'followupdepth 5 shows 5 pressed');
  assert.deepEqual(await sent(w, () => btn(1).click()), [{ action: 'rules', args: ['followupdepth=1'], repo: 'sample' }]);
  next(w, data('none'));
  assert.deepEqual(press(), ['false', 'false', 'true', 'false', 'false'], 'an older engine shows the default 3');
  assert.ok([1, 2, 3, 4, 5].every((n) => btn(n).disabled), 'an older engine has every button disabled');
  assert.match(r().textContent, /needs a newer Conveyor/);
  assert.deepEqual(await sent(w, () => btn(2).click()), [], 'an older engine is sent none');
});
