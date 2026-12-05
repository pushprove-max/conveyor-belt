// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the rows "Card dollar limit", "Issue dollar limit" and
// "Project daily dollar limit" at Rules › Rules: the control record's rules.cardusd, rules.issueusd and rules.dayusd
// (0 for off), sent as `control rules <key>=<dollars|off>`. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, rulesP, ruled, record, clone, T0 } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Rules › Rules, the view of the rules' groups; list names the panels to draw (v2's default when left out).
const page = (list) => v2({ query: '?tab=rules&view=rules', ...(list ? { list } : {}) });
// The Rules part with the record's two limits as given; a key left out is left out of the record (an older engine).
// now: when the snapshot was taken (its collector began 20 s before).
function data(limits, now = T0) {
  const d = full(now), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules } };
  delete r.control.rules.cardusd;
  delete r.control.rules.issueusd;
  Object.assign(r.control.rules, limits);
  return d;
}
const row = (w, key) => ruled(w).querySelector(`[data-rule="${key}"]`);
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// A row's choices, each by its words and whether it is pressed.
const shown = (w, key) => [...row(w, key).querySelectorAll(`[data-act^="${key}-"]`)].map((b) => `${b.textContent}:${b.getAttribute('aria-pressed')}`);
const rules = (arg) => ({ action: 'rules', args: [arg], repo: 'sample' });

// Bugs this guards: the Rules tab had no row for a dollar limit; the limit in force was not marked, or one set with
// the command ($35) was not shown at all; a choice sent another rule or number, or Off sent 0, which the host refuses.
test('Rules: the dollar limit rows mark the limit in force and send the choice clicked', async () => {
  const w = page();
  deliver(w, data({ cardusd: 10, issueusd: 35 }));
  assert.deepEqual(shown(w, 'cardusd'), ['Off:false', '$5:false', '$10:true', '$20:false', '$50:false', '$100:false']);
  assert.deepEqual(shown(w, 'issueusd'), ['Off:false', '$5:false', '$10:false', '$20:false', '$35:true', '$50:false', '$100:false']);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'cardusd-10').click()), [], 'the limit in force sends nothing');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'issueusd-20').click()), [rules('issueusd=20')]);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'issueusd-0').click()), [rules('issueusd=off')]);
  next(w, data({ cardusd: 0, issueusd: 25 }));
  assert.equal(shown(w, 'cardusd')[0], 'Off:true', 'the record\'s 0 is Off');
});

// Bug this guards: Undo of a dollar limit sent `cardusd=on` (the on or off rules' Undo), which the host refuses,
// both back to a number and back to Off.
test('Rules: Undo of a dollar limit choice sends the earlier limit, Off too', async () => {
  const w = page();
  const undo = () => act(rulesP(w).querySelector('.rules-last'), 'undo');
  deliver(w, data({ cardusd: 0, issueusd: 25 }));
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'cardusd-50').click()), [rules('cardusd=50')]);
  assert.deepEqual(await sent(w, () => undo().click()), [rules('cardusd=off')], 'Undo puts Off back');
  assert.deepEqual(await sent(w, () => undo().click()), [rules('cardusd=50')], 'the Undo of the Undo puts $50 back');
});

// Bug this guards: a snapshot from an engine without the two rules drew rows with no value, or broke the tab.
test('Rules: with no dollar limits in the record, neither row shows and the tab has no error', () => {
  const w = page();
  deliver(w, data({}));
  assert.ok(row(w, 'healsdays'), 'the group is drawn');
  assert.equal(row(w, 'cardusd'), null);
  assert.equal(row(w, 'issueusd'), null);
  assert.doesNotMatch(rulesP(w).textContent, /dollar limit/i);
});

// Bug this guards: a snapshot begun after the Board's save that held the limit the save replaced was taken as stale,
// so a command that set that limit back while the save was out ($20 saved, then `control rules cardusd=10`) left $20
// pressed on every later snapshot.
// Bug this guards too: the live feed gives the record the time it read it (readAt), and republishes a record read
// before the save in a snapshot dated after it; a save check that read only the snapshot's time took that $10 as set again.
test('Rules: a dollar limit the command sets back after a Board save shows once a snapshot begun after the save holds it', async () => {
  const w = page();
  deliver(w, data({ cardusd: 10, issueusd: 35 }));
  const was = data({ cardusd: 10, issueusd: 35 }).panels.rules.data.control;
  w.reply = record({ ...was, rules: { ...was.rules, cardusd: 20 } }, T0);
  act(rulesP(w), 'cardusd-20').click();
  await settle();
  assert.equal(shown(w, 'cardusd')[3], '$20:true', 'the saved limit shows at once');
  const read = (at) => { const d = data({ cardusd: 10, issueusd: 35 }, T0 + 30000); d.panels.rules.data.readAt = new Date(at).toISOString(); return d; };
  next(w, read(T0 - 1000));
  assert.deepEqual(shown(w, 'cardusd').filter((x) => x.endsWith(':true')), ['$20:true'], 'a $10 record read 1 s before the save, in a snapshot begun 10 s after it, leaves the saved $20 pressed');
  next(w, read(T0 + 5000));
  assert.deepEqual(shown(w, 'cardusd').filter((x) => x.endsWith(':true')), ['$10:true'], 'the command\'s $10, read 5 s after the save, is pressed');
});

// Bugs this guards: the Rules tab had no row for the daily limit (rules.dayusd), so it was set only with the command;
// its help text was not the approved sentence.
test('Rules: the daily dollar limit row has Off, $50 to $1000 and the limit in force', () => {
  const w = page();
  deliver(w, data({ cardusd: 10, issueusd: 25, dayusd: 75 }));
  assert.match(row(w, 'dayusd').textContent, /Project daily dollar limit/);
  assert.equal(row(w, 'dayusd').querySelector('.rules-key .rules-what').textContent, 'dollars this project can spend in a day; at 90% no new card starts', 'the help text of the daily dollar row');
  assert.deepEqual(shown(w, 'dayusd'), ['Off:false', '$50:false', '$75:true', '$100:false', '$200:false', '$500:false', '$1000:false']);
  next(w, data({ cardusd: 10, issueusd: 25, dayusd: 0 }));
  assert.equal(shown(w, 'dayusd')[0], 'Off:true', 'the record\'s 0 is Off');
});

// Bugs this guards: a limit other than the choices could be set only with the command; a value the host refuses
// (0, past 100000, not whole) was sent, or refused with no word on the row. One case a row: the three share the field.
const RANGE = 'a whole number of dollars from 1 to 100000';
for (const key of ['dayusd', 'cardusd', 'issueusd']) {
  test(`Rules: Other on the ${key} row sends a whole number of dollars from 1 to 100000, and Off sends off`, async () => {
    const w = page();
    const limits = { cardusd: 10, issueusd: 25, dayusd: 200 };
    deliver(w, data(limits));
    const field = () => act(row(w, key), `usd-field-${key}`);
    const why = () => row(w, key).querySelector('.rules-would').textContent;
    assert.equal(field(), null, 'the field is closed until Other is clicked');
    assert.deepEqual(await sent(w, () => act(row(w, key), `usd-other-${key}`).click()), [], 'Other sends nothing');
    assert.equal(act(row(w, key), `usd-other-${key}`).getAttribute('aria-pressed'), 'true');
    const type = (v) => { field().value = v; field().dispatchEvent(new w.Event('input')); };
    for (const bad of ['0', '100001', '2.5', '', '037', '5e1']) {
      type(bad);
      assert.deepEqual(await sent(w, () => act(row(w, key), `usd-set-${key}`).click()), [], `Set with "${bad}" sends nothing`);
      assert.equal(why(), RANGE, `Set with "${bad}" shows the range`);
    }
    type('37');
    next(w, data(limits, T0 + 10000));
    assert.equal(field().value, '37', 'a snapshot that comes while the field is open keeps the typed value');
    assert.deepEqual(await sent(w, () => act(row(w, key), `usd-set-${key}`).click()), [rules(`${key}=37`)]);
    assert.equal(field(), null, 'a sent value closes the field');
    // Bug: Set refused an end of the range (1 or 100000), which the host takes.
    for (const end of ['1', '100000']) {
      act(row(w, key), `usd-other-${key}`).click();
      type(end);
      assert.deepEqual(await sent(w, () => act(row(w, key), `usd-set-${key}`).click()), [rules(`${key}=${end}`)], `Set with "${end}" sends it`);
    }
    // Bug: Off saved, but the row still showed the field with its refused value and the range text.
    act(row(w, key), `usd-other-${key}`).click();
    type('0');
    act(row(w, key), `usd-set-${key}`).click();
    assert.deepEqual(await sent(w, () => act(row(w, key), `${key}-0`).click()), [rules(`${key}=off`)]);
    assert.equal(field(), null, 'Off closes the field');
    assert.equal(row(w, key).querySelector('.rules-would'), null, 'Off takes the range text away');
  });
}

// Bug this guards: the field of Other was kept by row only, so a value typed in one project showed on the row of the
// next project picked, and Set saved it there. On v2 the project is picked by Show, the strip's Scope.
test('Rules: a value typed in Other stays with its project', async () => {
  const w = page(['machine', 'rules']);
  const d = data({ cardusd: 10, issueusd: 25, dayusd: 200 }), r = d.panels.rules.data;
  Object.assign(r, { repos: ['sample', 'other-app'], others: { 'other-app': { ...clone(r), repo: 'other-app' } } });
  d.panels.machine.data.repos = ['sample', 'other-app'];
  deliver(w, d);
  showAt(w, 'sample');
  const field = () => act(row(w, 'dayusd'), 'usd-field-dayusd');
  act(row(w, 'dayusd'), 'usd-other-dayusd').click();
  field().value = '37'; field().dispatchEvent(new w.Event('input'));
  showAt(w, 'other-app');
  assert.equal(field(), null, 'other-app\'s daily row opens with no field');
  assert.equal(act(row(w, 'dayusd'), 'usd-other-dayusd').getAttribute('aria-pressed'), 'false');
  showAt(w, 'sample');
  assert.equal(field().value, '37', 'sample keeps its own typed value');
  assert.deepEqual(await sent(w, () => act(row(w, 'dayusd'), 'usd-set-dayusd').click()), [rules('dayusd=37')]);
});
