// SPDX-License-Identifier: Apache-2.0
// Setup's Start from a preset on Control Tower v2's Rules destination (index.html), for a preset that holds both rules of
// a test pair the engine refuses together (testskipbad in lib/control.sh): Next on Testing & checks sends both of the
// preset's values, the Off first. The other test pairs of a preset: dashboard-view.ct2-setup-b.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, deliver, settle, full, act, cases, startFrom } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const box = (w) => w.document.getElementById('onboard');
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));

// The setup moved on to Testing & checks, the step of the test rules, the changes sent before it dropped.
async function toTesting(w) {
  for (let i = 0; i < 8 && !/Testing & checks/.test(box(w).querySelector('[aria-current="step"]').textContent); i += 1) {
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
  }
  assert.match(box(w).querySelector('[aria-current="step"]').textContent, /Testing & checks/, 'the setup reached the step of the test rules');
  w.posts.splice(0);
}
// sample, not set up, every rule at control-defaults.json and then at here; the start picked; the setup moved on to
// Testing & checks (toTesting). from: the start picked, the preset's by default ('' for Factory defaults).
// Bug it catches: it waited for a step named Limits, which the setup no longer has, so it walked past Testing & checks
// and dropped the test rules' sends: the cases then checked Next on Automation & Foreman.
async function presetLimits(here, preset, from = `preset:${preset.id}`) {
  const w = v2({ query: '?tab=rules&project=sample' }), d = full(), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), onboarded: null };
  r.control.rules = { ...r.control.rules, ...here };
  r.repoUrl = 'https://github.com/example/sample-project';
  r.presets = { file: 'presets.json', unread: null, presets: [preset], skipped: [], here: null };
  deliver(w, d);
  startFrom(w, from);
  await settle();
  await toTesting(w);
  return w;
}

// Bug it catches: the pair check read this project's value of the rule the preset also holds, so a preset with Skip
// the Test step On and Only the Test step runs tests Off, over this project's Only the Test step runs tests On, sent
// only the Off and left the Test step running; the reverse sent only testskip=off.
// Bug it catches too: Next sends by onbOrder, so it never showed whether a click on the row's copied choice (Run the
// Test step Off, the reverse Only the Test step runs tests On) sends the pair's Off before it (onbLead): each case
// clicks that choice as well.
for (const [here, set, on, off, copied] of [
  [{ teststeponly: true, testskip: false }, { testskip: true, teststeponly: false }, 'testskip=on', 'teststeponly=off', 'testskip-step-off'],
  [{ testskip: true, teststeponly: false }, { testskip: false, teststeponly: true }, 'teststeponly=on', 'testskip=off', 'teststeponly-on'],
]) {
  const rulesOf = (w) => w.posts.splice(0).map((p) => p.body).filter((p) => p.action === 'rules').flatMap((p) => p.args);
  test(`Setup: a preset holding ${off} and ${on} sends both, ${off} first, over this project's ${off.replace('=off', '')} On`, async () => {
    const w = await presetLimits(here, { id: 'p', name: 'P', from: null, version: 1, set: { rules: set } });
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
    const rules = rulesOf(w);
    assert.ok(rules.includes(on) && rules.includes(off) && rules.indexOf(off) < rules.indexOf(on),
      `Next on Testing & checks with ${JSON.stringify(here)} here and a preset's ${JSON.stringify(set)}: ${off}, then ${on}: ${JSON.stringify(rules)}`);
  });
  test(`Setup: a click on the copied ${copied} of a preset holding ${off} and ${on} sends ${off} first, over this project's ${off.replace('=off', '')} On`, async () => {
    const w = await presetLimits(here, { id: 'p', name: 'P', from: null, version: 1, set: { rules: set } });
    const b = act(box(w), copied);
    assert.ok(b, `the setup's step shows ${copied}: ${box(w).querySelector('[aria-current="step"]').textContent}`);
    b.click();
    await settle(); await settle();
    const rules = rulesOf(w);
    assert.ok(rules.includes(on) && rules.includes(off) && rules.indexOf(off) < rules.indexOf(on),
      `a click on ${copied} with ${JSON.stringify(here)} here and a preset's ${JSON.stringify(set)}: ${off}, then ${on}: ${JSON.stringify(rules)}`);
  });
}

// Bug it catches: with Test step solo and Only the Test step runs tests Off here, Keep this value on Only the Test step
// runs tests, then a preset holding only Only the Test step runs tests On: Next sent teststep=on, the change that makes
// room for the preset's On, though the kept Off stays and the saved pair needs no change.
test('Setup: a preset\'s Only the Test step runs tests On does not change Test step once this project\'s Off is kept', async () => {
  const w = await presetLimits({ teststep: 'solo', teststeponly: false }, { id: 'low', name: 'Low spend', from: null, version: 1, set: { rules: { teststeponly: true } } }, '');
  act(box(w), 'onboard-keep-teststeponly').click();
  await settle(); await settle();
  startFrom(w, 'preset:low');
  await settle();
  await toTesting(w);
  act(box(w), 'onboard-next').click();
  await settle(); await settle();
  const rules = w.posts.splice(0).map((p) => p.body).filter((p) => p.action === 'rules').flatMap((p) => p.args);
  assert.ok(!rules.includes('teststep=on') && !rules.includes('teststeponly=on'),
    `Next on Testing & checks with teststep solo here, its teststeponly Off kept, and Low spend's teststeponly On: ${JSON.stringify(rules)}`);
});
