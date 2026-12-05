// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom, at Rules › Rules: the Run the Test step row, the rule Skip
// the Test step, the control record's rules.testskip, shown the other way round (On = testskip off) and sent as
// `control rules testskip=<on|off>`. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs
// (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { deliver, next, settle, full, act, rulesP, ruled } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Rules › Rules, the view of the rules' groups.
const page = () => v2({ query: '?tab=rules&view=rules' });
// The Rules part with the record's rules.testskip (and rules.teststeponly) as given; undefined leaves the field out.
function data(skip, only) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.testskip; delete r.control.rules.teststeponly;
  if (skip !== undefined) r.control.rules.testskip = skip;
  if (only !== undefined) r.control.rules.teststeponly = only;
  return d;
}
const row = (w) => ruled(w).querySelector('[data-rule="testskip"]');
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const REFUSED = 'testskip=on with teststeponly=on is refused: with no Test step, the sessions must run the tests. Turn one of the two off first';

// Bug this guards: the row was not in Testing & checks beside the other Test step rules; it showed Off while the
// record (and the engine's default) had testskip off, so cards looked untested when they were tested; a choice sent
// the wrong word (On must turn testskip off, Off turn it on), or Undo did not put the earlier setting back; or the row
// did not say that with Off a card's sessions keep their own test runs.
test('Rules: the Run the Test step row is in Testing & checks before Test step, On by default, and a choice sends testskip', async () => {
  const dflt = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8')).rules.testskip;
  assert.equal(dflt, false, 'the rule starts off');
  const w = page();
  deliver(w, data(dflt, false));
  assert.ok(ruled(w).querySelector('[data-set="testing"] [data-rule="testskip"] + [data-rule="teststep"]'), 'the row is in Testing & checks, right before Test step');
  assert.equal(row(w).querySelector('.board-label').textContent, 'Run the Test step');
  // Bug this guards: the row was named "Test step", like the rules.teststep row in the same group, so the two rows' On
  // buttons had one accessible name while only one of them sets the Solo rule.
  const stepRow = ruled(w).querySelector('[data-rule="teststep"]');
  const names = (el) => Array.from(el.querySelectorAll('button')).map((b) => b.getAttribute('aria-label'));
  assert.ok(stepRow, 'the rules.teststep row is drawn too');
  assert.deepEqual(names(row(w)).filter((n) => names(stepRow).includes(n)), [], `no button shares a name with the teststep row: ${JSON.stringify([names(row(w)), names(stepRow)])}`);
  assert.notEqual(row(w).querySelector('.board-label').textContent, stepRow.querySelector('.board-label').textContent, 'the two rows have different names');
  assert.match(row(w).textContent, /Off: a card lands after its review; only its sessions' own tests run/);
  assert.equal(act(rulesP(w), 'testskip-step-on').getAttribute('aria-pressed'), 'true', 'testskip off shows On');
  assert.equal(act(rulesP(w), 'testskip-step-off').getAttribute('aria-pressed'), 'false');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'testskip-step-on').click()), [], 'the setting in force is not sent again');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'testskip-step-off').click()), [{ action: 'rules', args: ['testskip=on'], repo: 'sample' }], 'Off sends testskip=on');
  // Bug this guards: Last change here said the rule's stored word, "Run the Test step on", after a click on Off.
  const said = rulesP(w).querySelector('.rules-last-what').textContent;
  assert.ok(said.includes('Run the Test step off') && !said.includes('Run the Test step on'), `the line names the switch as the row shows it: ${said}`);
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), [{ action: 'rules', args: ['testskip=off'], repo: 'sample' }], 'Undo puts On back');
  next(w, data(true, false));
  assert.equal(act(rulesP(w), 'testskip-step-off').getAttribute('aria-pressed'), 'true', 'testskip on shows Off');
  assert.equal(act(rulesP(w), 'testskip-step-on').getAttribute('aria-pressed'), 'false');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'testskip-step-off').click()), [], 'the setting in force is not sent again');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'testskip-step-on').click()), [{ action: 'rules', args: ['testskip=off'], repo: 'sample' }], 'On sends testskip=off');
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), [{ action: 'rules', args: ['testskip=on'], repo: 'sample' }], 'Undo puts Off back');
});

// Bug this guards: the host refuses testskip=on with teststeponly=on, but the Board offered the choice that makes the
// pair, so a click was only refused after it was sent, with no reason on the button.
test('Rules: Run the Test step Off and Only the Test step runs tests On are disabled while the other rule is on, with the reason', () => {
  const w = page();
  deliver(w, data(false, true));
  const off = act(rulesP(w), 'testskip-step-off');
  assert.ok(off.disabled, 'with teststeponly on, Run the Test step Off is disabled');
  assert.equal(off.title, REFUSED);
  assert.ok(!act(rulesP(w), 'testskip-step-on').disabled, 'On stays a choice');
  assert.ok(!act(rulesP(w), 'teststeponly-on').disabled && !act(rulesP(w), 'teststeponly-off').disabled, 'testskip off leaves teststeponly free');
  next(w, data(true, false));
  const only = act(rulesP(w), 'teststeponly-on');
  assert.ok(only.disabled, 'with testskip on, Only the Test step runs tests On is disabled');
  assert.equal(only.title, REFUSED);
  assert.ok(!act(rulesP(w), 'teststeponly-off').disabled, 'teststeponly Off stays a choice');
  assert.ok(!act(rulesP(w), 'testskip-step-off').disabled && act(rulesP(w), 'testskip-step-off').title === '', 'teststeponly off leaves Run the Test step Off free');
});

// Bug this guards (#2537): a choice that the other test rule makes the host refuse said why only in its hover title,
// and Skip Test step at 1 card at once On (teststep=solo) with Run tests in the Test step only On was offered, then
// refused after it was sent. Each such choice is off, with a line in its row that names the rule that stops it.
test('Rules: a test-rule choice the other rule stops is off, and its row says which rule stops it', () => {
  const w = page();
  const conflict = (k) => Array.from(ruled(w).querySelectorAll(`[data-rule="${k}"] .rules-conflict`), (p) => p.textContent);
  const SOLOBAD = 'teststep=solo with teststeponly=on is refused: with no Test step, the sessions must run the tests. Turn one of the two back';
  const d = data(false, true);
  d.panels.rules.data.control.rules.teststep = 'on';
  deliver(w, d);
  assert.deepEqual(conflict('testskip'), ['Off is not available while Run tests in the Test step only is On: with no Test step, the sessions must run the tests.']);
  assert.deepEqual(conflict('teststep'), ['On is not available while Run tests in the Test step only is On: with no Test step, the sessions must run the tests.']);
  const solo = act(rulesP(w), 'teststep-solo');
  assert.deepEqual([solo.disabled, solo.title], [true, SOLOBAD], 'teststep=solo is off with the reason');
  assert.deepEqual(conflict('teststeponly'), [], 'nothing stops teststeponly');
  const e = data(true, false);
  e.panels.rules.data.control.rules.teststep = 'solo';
  next(w, e);
  assert.deepEqual(conflict('teststeponly'), ['On is not available while Run the Test step is Off: with no Test step, the sessions must run the tests.',
    'On is not available while Skip Test step at 1 card at once is On: with no Test step, the sessions must run the tests.']);
  const only = act(rulesP(w), 'teststeponly-on');
  assert.deepEqual([only.disabled, only.title], [true, `${REFUSED}. ${SOLOBAD}`], 'both reasons in the title');
  assert.deepEqual([conflict('testskip'), conflict('teststep'), act(rulesP(w), 'teststep-solo').disabled], [[], [], false], 'teststeponly off stops nothing');
});

// Bug this guards: a record from an engine before the rule was sent a rule its engine refuses.
test('Rules: the Run the Test step row, with testskip unknown to the record, is not sent', () => {
  const w = page();
  deliver(w, data(undefined, false));
  assert.match(row(w).textContent, /needs a newer Conveyor/);
  assert.ok(Array.from(row(w).querySelectorAll('button')).every((b) => b.disabled), 'no choice is offered');
});
