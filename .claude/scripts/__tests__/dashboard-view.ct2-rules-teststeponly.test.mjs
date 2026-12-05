// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom, at Rules › Rules: the rule "Run tests in the Test step
// only", the control record's rules.teststeponly, sent as `control rules teststeponly=<on|off>`. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { deliver, next, settle, full, act, rulesP, ruled } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Rules › Rules, the view of the rules' groups.
const page = () => v2({ query: '?tab=rules&view=rules' });
// The Rules part with the record's rules.teststeponly as given; undefined leaves the field out.
function data(on) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.teststeponly;
  if (on !== undefined) r.control.rules.teststeponly = on;
  return d;
}
const row = (w) => ruled(w).querySelector('[data-rule="teststeponly"]');
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bug this guards: the Board had no switch for the rule, so the owner could not keep a card's sessions from running
// tests; the row was outside the Testing & checks group beside the other test rules; the rule showed On while the record
// (and the engine's default) had it off; a choice sent the wrong word, or Undo did not put the earlier setting back.
test('Rules: Run tests in the Test step only is in Testing & checks beside the other test rule, Off by default, and a choice sends it', async () => {
  const dflt = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8')).rules.teststeponly;
  assert.equal(dflt, false, 'the rule starts off');
  const w = page();
  deliver(w, data(dflt));
  assert.ok(ruled(w).querySelector('[data-set="testing"] [data-rule="teststep"] + [data-rule="teststeponly"]'), 'the row is in Testing & checks, right after Test step');
  assert.match(row(w).textContent, /Run tests in the Test step only/);
  assert.equal(act(rulesP(w), 'teststeponly-off').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'teststeponly-on').click()), [{ action: 'rules', args: ['teststeponly=on'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), [{ action: 'rules', args: ['teststeponly=off'], repo: 'sample' }], 'Undo puts Off back');
  next(w, data(true));
  assert.equal(act(rulesP(w), 'teststeponly-on').getAttribute('aria-pressed'), 'true');
  assert.match(row(w).textContent, /on: a session reads the last Test step's result/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'teststeponly-on').click()), [], 'the setting in force is not sent again');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'teststeponly-off').click()), [{ action: 'rules', args: ['teststeponly=off'], repo: 'sample' }]);
});

// Bug this guards: a record from an engine before the rule was sent a rule its engine refuses.
test('Rules: Run tests in the Test step only, unknown to the record, is not sent', () => {
  const w = page();
  deliver(w, data(undefined));
  assert.match(row(w).textContent, /needs a newer Conveyor/);
  assert.ok(Array.from(row(w).querySelectorAll('button')).every((b) => b.disabled), 'no choice is offered');
});
