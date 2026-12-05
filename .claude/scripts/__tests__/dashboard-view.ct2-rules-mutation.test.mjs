// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the Mutation checks row at Rules › Rules (Testing &
// checks): the control record's rules.mutwhen, sent as `control rules mutwhen=<off|test|build|both>`, and its minimum
// score rules.mutmin, sent as `control rules mutmin=<1-100>`. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, rulesP, ruled } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Rules › Rules, the view of the rules' groups.
const page = () => v2({ query: '?tab=rules&view=rules' });

// The Rules part with the record's rules.mutwhen and rules.mutmin as given; undefined leaves the field out.
function data(when, min) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.mutwhen; delete r.control.rules.mutmin;
  if (when !== undefined) r.control.rules.mutwhen = when;
  if (min !== undefined) r.control.rules.mutmin = min;
  return d;
}
const row = (w) => ruled(w).querySelector('[data-rule="mutation"]');
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const pressed = (w) => Array.from(row(w).querySelectorAll('button[aria-pressed="true"]'), (b) => b.dataset.act);
const MINS = ['mutmin-50', 'mutmin-60', 'mutmin-70', 'mutmin-80', 'mutmin-90'];
const mins = (w) => Array.from(row(w).querySelectorAll('[data-act^="mutmin-"]'), (b) => b.dataset.act);

// Bug this guards: the Board had no row for the rule Mutation checks, so only a shell command could turn it on; or the
// row was outside Testing & checks, offered the minimum while the rule was off, or did not say what a choice adds.
test('Rules: Mutation checks is in Testing & checks with Off / Test step / Builder and fixer / Both, the minimum only when not Off', () => {
  const w = page();
  deliver(w, data('off', 70));
  assert.ok(ruled(w).querySelector('[data-set="testing"] [data-rule="mutation"]'), 'the rule has a row in the Testing & checks group');
  assert.deepEqual(Array.from(row(w).querySelectorAll('[data-act^="mutwhen-"]'), (b) => b.textContent),
    ['Off', 'Test step', 'Builder and fixer', 'Both']);
  assert.match(row(w).textContent, /each choice adds mutation runs .* to those steps/);
  assert.deepEqual(pressed(w), ['mutwhen-off']);
  assert.deepEqual(mins(w), [], 'Off shows no minimum');
  next(w, data('test', 70));
  assert.deepEqual(mins(w), MINS, 'the five presets');
  assert.deepEqual(pressed(w), ['mutwhen-test', 'mutmin-70']);
  next(w, data('both', 75));
  assert.deepEqual(mins(w), ['mutmin-50', 'mutmin-60', 'mutmin-70', 'mutmin-75', 'mutmin-80', 'mutmin-90'], "the record's own minimum is added in order");
  assert.deepEqual(pressed(w), ['mutwhen-both', 'mutmin-75']);
});

// Bug this guards: a click sent the wrong word, sent the setting in force again, or Undo did not put the last one back;
// or the page's guess of the sent setting kept mutwhen as true or false, so the row went away after a click. Each
// click starts from the setting the click before it sent, as the page shows it until the host's record comes.
test('Rules: each Mutation checks click sends its mutwhen or mutmin', async () => {
  const w = page();
  deliver(w, data('off', 70));
  const words = [['mutwhen-build', 'mutwhen=build'], ['mutwhen-test', 'mutwhen=test'], ['mutwhen-both', 'mutwhen=both'],
    ['mutmin-50', 'mutmin=50'], ['mutmin-60', 'mutmin=60'], ['mutmin-70', 'mutmin=70'], ['mutmin-80', 'mutmin=80'], ['mutmin-90', 'mutmin=90']];
  for (const [a, arg] of words) {
    assert.deepEqual(await sent(w, () => act(rulesP(w), a).click()), [{ action: 'rules', args: [arg], repo: 'sample' }], `${a} sends ${arg}`);
    assert.equal(act(rulesP(w), a).getAttribute('aria-pressed'), 'true', `after ${a}, the row shows the choice sent`);
  }
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'mutwhen-both').click()), [], 'the choice in force is not sent again');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'mutmin-90').click()), [], 'the minimum in force is not sent again');
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), [{ action: 'rules', args: ['mutmin=80'], repo: 'sample' }], 'Undo puts the last minimum back');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'mutwhen-off').click()), [{ action: 'rules', args: ['mutwhen=off'], repo: 'sample' }]);
  assert.equal(act(rulesP(w), 'mutmin-80'), null, 'Off hides the minimum');
});

// Bug this guards: a record from an engine before the rule (or with a value the row does not know) got a row whose
// clicks its engine refuses.
for (const [why, when, min] of [['no fields', undefined, undefined], ['no mutmin', 'test', undefined], ['no mutwhen', undefined, 70],
  ['an unknown mutwhen', 'always', 70], ['a mutmin out of range', 'test', 0], ['a mutmin that is text', 'test', '70']]) {
  test(`Rules: a control record with ${why} gets no Mutation checks row`, () => {
    const w = page();
    deliver(w, data(when, min));
    assert.equal(row(w), null);
    assert.ok(ruled(w).querySelector('[data-rule="teststep"]'), 'the other Testing & checks rows still draw');
  });
}
