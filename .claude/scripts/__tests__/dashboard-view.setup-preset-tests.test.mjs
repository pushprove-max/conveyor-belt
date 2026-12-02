// SPDX-License-Identifier: Apache-2.0
// Setup's Start from a preset, for a preset that holds both rules of a test pair the engine refuses together
// (testskipbad in lib/control.sh): Next on Testing & checks sends both of the preset's values, the Off first. The other test
// pairs of a preset: dashboard-view.setup-b.test.mjs. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, boot, deliver, settle, full, act, cases, startFrom } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const box = (w) => w.document.getElementById('onboard');
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));

// sample, not set up, every rule at control-defaults.json and then at here; the preset picked; the setup moved on to
// Testing & checks (the step of the test rules), the changes sent before it dropped.
// Bug it catches: it waited for a step named Limits, which the setup no longer has, so it walked past Testing & checks
// and dropped the test rules' sends: the cases then checked Next on Automation & Foreman.
async function presetLimits(here, preset) {
  const w = boot({ query: '?tab=rules&project=sample' }), d = full(), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), onboarded: null };
  r.control.rules = { ...r.control.rules, ...here };
  r.repoUrl = 'https://github.com/example/sample-project';
  r.presets = { file: 'presets.json', unread: null, presets: [preset], skipped: [], here: null };
  deliver(w, d);
  startFrom(w, `preset:${preset.id}`);
  await settle();
  for (let i = 0; i < 8 && !/Testing & checks/.test(box(w).querySelector('[aria-current="step"]').textContent); i += 1) {
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
  }
  assert.match(box(w).querySelector('[aria-current="step"]').textContent, /Testing & checks/, 'the setup reached the step of the test rules');
  w.posts.splice(0);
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
