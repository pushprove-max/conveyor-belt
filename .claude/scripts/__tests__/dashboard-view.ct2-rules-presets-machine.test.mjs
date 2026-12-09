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
