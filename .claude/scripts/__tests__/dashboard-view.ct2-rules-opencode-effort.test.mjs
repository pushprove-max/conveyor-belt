// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the effort menu of an OpenCode builder (#3066), on the Builder row
// of Rules, Card seats, and on the Fix and Test fix seats of the Presets editor. The snapshot gives the builder seat
// OpenCode's six efforts (modelSettings.builder.clis.opencode.efforts), and a fix seat takes the builder's.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, panel, cases, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SIX = ['minimal', 'low', 'medium', 'high', 'xhigh', 'max'];
// The page at q, with a snapshot whose Presets file holds one preset, so the Presets panel draws its New preset button.
function shown(q = '?tab=rules&group=models') {
  const w = v2({ query: q }), d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, presets: [{ id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } }], skipped: [], here: null };
  deliver(w, d);
  return w;
}
const { pick } = TA;
const texts = (sel) => [...sel.options].map((o) => o.textContent);

// Bug it catches: the Builder row's effort menu stays disabled, or lists no effort, with opencode picked (the Board of
// OpenCode 1.x, whose builder took none), so the owner cannot run an OpenCode builder at an effort; or Save drops the
// effort and sends `control model opencode <model>` alone.
test('Builder row: with opencode picked the effort menu is enabled, lists the six efforts and Default effort, and Save sends the effort', async () => {
  const w = shown(), row = () => rulesP(w).querySelector('.rules-row[data-rule="builder"]');
  pick(act(row(), 'builder-cli'), 'opencode');
  await settle();
  const eff = act(row(), 'builder-effort');
  assert.equal(eff.disabled, false, 'the effort menu of an OpenCode builder is disabled');
  assert.deepEqual(texts(eff), ['Default effort', ...SIX]);
  pick(act(row(), 'builder-model'), 'openrouter/vendor/m-1');
  await settle();
  pick(act(row(), 'builder-effort'), 'high');
  await settle();
  w.posts.splice(0);
  act(row(), 'builder-save').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.url, p.body]),
    [['control', { action: 'model', args: ['opencode', 'openrouter/vendor/m-1', 'high'], repo: 'sample' }]]);
});

// Bug it catches: the Fix seat or the Test fix seat of a preset keeps the effort menu disabled for opencode, though
// they run on the builder's CLI list and `control fix` and `control test-fix` take an OpenCode effort; or Save drops
// the effort picked from the preset it sends to control.
test('Presets editor: the Fix and Test fix seats with opencode picked list the six efforts and Default effort, enabled, and Save sends each effort', async () => {
  const w = shown('?tab=rules');
  const P = () => panel(w, 'rules-presets');
  act(P(), 'preset-new').click();
  await settle();
  for (const k of ['fix', 'testFix']) {
    const inP = act(P(), `preset-in-${k}`);
    assert.ok(inP, `no ${k} seat in the Presets editor`);
    if (!inP.checked) { inP.click(); await settle(); }
    pick(act(P(), `preset-seat-${k}-cli`), 'opencode');
    await settle();
    const eff = act(P(), `preset-seat-${k}-effort`);
    assert.equal(eff.disabled, false, `the ${k} seat's effort menu is disabled for opencode`);
    assert.deepEqual(texts(eff), ['Default effort', ...SIX], `the ${k} seat's efforts`);
    pick(act(P(), `preset-seat-${k}-model`), 'openrouter/vendor/m-1');
    await settle();
    pick(act(P(), `preset-seat-${k}-effort`), k === 'fix' ? 'high' : 'max');
    await settle();
  }
  w.posts.splice(0);
  act(P(), 'preset-save').click();
  await settle(); await settle();
  const sent = w.posts.find((p) => p.url === 'control' && p.body.action === 'preset' && p.body.args[0] === 'save');
  assert.ok(sent, 'Save sent no `preset save` to control');
  const set = JSON.parse(sent.body.args[sent.body.args.indexOf('--set') + 1]);
  assert.deepEqual([set.fix, set.testFix], [{ cli: 'opencode', model: 'openrouter/vendor/m-1', effort: 'high' },
    { cli: 'opencode', model: 'openrouter/vendor/m-1', effort: 'max' }], 'Save drops a seat\'s OpenCode effort');
});
