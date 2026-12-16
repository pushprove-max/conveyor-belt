// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): Presets on this machine's row of another project, once the host
// answered a Change preset for it and later snapshots come (parts/rules-presets.js heardOver()).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, settle, act, panel, cases, TA, T0, record, clone } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { pick } = TA;
const iso = (t) => new Date(t).toISOString();

// Bug it catches: the answer stood while each snapshot held the record it was answered over, so after
// `conveyor.sh preset undo` put widgetshop's old record back, the row named the undone preset for good.
test('Presets on this machine: a snapshot read after the answer shows the record an undo put back', async () => {
  const d = full(), r = d.panels.rules.data;
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } },
    { id: 'bash', name: 'Bug bash', from: null, version: 1, what: 'Many cards.', builtin: false, set: { cap: 8 } }] };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', repos: undefined, others: undefined } };
  r.others.widgetshop.control.preset = { id: 'solo', version: 1, set: { cap: 1 }, at: '2026-11-09T16:00:00Z' };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const row = () => panel(w, 'rules-presets').querySelector('.pre-projects tr[data-repo="widgetshop"]');
  const cur = () => row().children[1].textContent;  // the Preset cell
  pick(act(row(), 'preset-to-widgetshop'), 'bash');
  w.reply = record({ cap: 8, preset: { id: 'bash', version: 1, set: { cap: 8 }, at: '2026-11-09T17:00:00Z' } }, T0);
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  assert.equal(cur(), 'Bug bash', 'widgetshop\'s row does not name the preset the host answered with');
  // Snapshots of the same part, begun at another time (updatedAt: the project's part names no readAt of its own).
  // One begun before the answer (after the first, T0 - 20s) still holds the old record: the answer stands.
  d.updatedAt = iso(T0 - 10000);
  next(w, clone(d)); await settle();
  assert.equal(cur(), 'Bug bash', 'a snapshot read before the answer replaced the answer');
  // The undo put the same old record back; a snapshot begun after the answer shows it.
  d.updatedAt = iso(T0 + 60000);
  next(w, clone(d)); await settle();
  assert.equal(cur(), 'Solo', 'a snapshot read after the answer, with the record the undo put back, still shows the undone preset');
});

// Bug it catches: each key typed in Find a preset worked out the length of every Rules panel again (relength() of all),
// and each one's clip() cleared its cached cut, though only the Presets panel's rows changed. A panel's clip() toggles
// its body's `scrolls` class each time it runs, so each body that toggles it is a panel clipped again.
test('Find a preset: a key typed clips the Presets panel alone', () => {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } }] };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const clipped = new Set();
  w.document.querySelectorAll('.panel-body').forEach((body) => {
    const list = body.classList, toggle = list.toggle.bind(list);
    list.toggle = (name, on) => { if (name === 'scrolls') clipped.add(body.id); return toggle(name, on); };
  });
  const find = act(panel(w, 'rules-presets'), 'preset-find');
  find.value = 'so';
  find.dispatchEvent(new w.Event('input'));
  assert.deepEqual([...clipped], ['panel-rules-presets-body']);
});

// Self-heals entry h71d21e472ce6. Bug it catches: apSpend() (panels/machine.js) passed d.todayUsd instead of
// d.todayExact to meterOver(), so with $450 exact and $1 estimated ($451 total), saving a new limit of $501 (pause
// mark $450.90) kept the warning colour on .allp-meter though the engine counts the exact $450 alone.
test('All projects daily limit: after Save, the bar colour uses todayExact rather than todayUsd', async () => {
  const d = full();
  d.panels.machine.data = { ...d.panels.machine.data, state: 'paused by all-projects daily limit',
    dayUsd: 500, todayUsd: 451, todayEstimate: 1, todayExact: 450 };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const meter = () => panel(w, 'machine-all').querySelector('.allp-meter');
  assert.equal(meter().classList.contains('over'), true, 'paused snapshot before Save must show warning colour');
  const field = act(panel(w, 'machine-all'), 'allp-usd');
  field.value = '501';
  field.dispatchEvent(new w.Event('input'));
  act(panel(w, 'machine-all'), 'allp-save').click();
  await settle(); await settle(); await settle();
  assert.equal(meter().classList.contains('over'), false, 'after Save to $501 (pause at $450.90), $450 exact must drop .over even with $1 estimated');
});

// Self-heals entries h0b7f07ff7ebe/haee81b155d0a, hc668b268dcf1.
// Bug it catches: Presets kept a separate row-to-key map for Lanes and review rows (drift marks break if they drift
// from rules-setup.js), and kept separate descriptions for cap, push and split instead of reading ROWCOPY.
test('Presets shares ROWKEYS_EXTRA for drift marks and ROWCOPY for cap, push and split descriptions', async () => {
  const d = full(), r = d.panels.rules.data;
  r.control.lanes = [['issue'], ['test']];
  r.control.laneLend = false;
  r.control.rules = { ...r.control.rules, reviewsmax: 5, reviewsmin: 2, minorstop: false };
  r.control.preset = { id: 'solo', version: 1, set: { lanes: [['issue']], laneLend: true, rules: { reviewsmax: 3, reviewsmin: 1, minorstop: true } }, at: '2026-11-09T16:00:00Z' };
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [] };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  // Shared ROWKEYS_EXTRA: drift marks appear on Lanes and the three review rows in the Rules panel.
  for (const rowKey of ['lanes', 'reviewsmax', 'reviewsmin', 'minorstop']) {
    const rr = panel(w, 'rules').querySelector(`.rules-row[data-rule="${rowKey}"]`);
    assert.equal(rr && rr.dataset.drift, 'true', `${rowKey} row lost its preset drift mark`);
  }
  // Shared ROWCOPY: editor descriptions for cap, push and split match the Rules rows.
  act(panel(w, 'rules-presets'), 'preset-new').click();
  await settle();
  for (const k of ['cap', 'push', 'split']) {
    const rWhat = panel(w, 'rules').querySelector(`.rules-row[data-rule="${k}"] .rules-what`).textContent;
    const eWhat = panel(w, 'rules-presets').querySelector(`.pre-detail .rules-row[data-rule="${k}"] .rules-what`).textContent;
    assert.equal(eWhat, rWhat, `${k} description in Presets editor diverged from Rules ROWCOPY`);
  }
});
