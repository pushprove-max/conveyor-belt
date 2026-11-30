// SPDX-License-Identifier: Apache-2.0
// Setup's Start from a preset, for a preset that holds both rules of a test pair the engine refuses together
// (testskipbad in lib/control.sh): Next on Limits sends both of the preset's values, the Off first. The other test
// pairs of a preset: dashboard-view.setup-b.test.mjs. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, boot, deliver, settle, full, act, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const box = (w) => w.document.getElementById('onboard');
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));

// sample, not set up, every rule at control-defaults.json and then at here; the preset picked; the setup moved on to
// Limits, the changes sent before it dropped.
async function presetLimits(here, preset) {
  const w = boot({ query: '?tab=rules&project=sample' }), d = full(), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), onboarded: null };
  r.control.rules = { ...r.control.rules, ...here };
  r.repoUrl = 'https://github.com/example/sample-project';
  r.presets = { file: 'presets.json', unread: null, presets: [preset], skipped: [], here: null };
  deliver(w, d);
  const sel = act(box(w), 'onboard-copy');
  sel.value = `preset:${preset.id}`;
  sel.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  for (let i = 0; i < 6 && !/Limits/.test(box(w).querySelector('[aria-current="step"]').textContent); i += 1) {
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
  }
  w.posts.splice(0);
  return w;
}

// Bug it catches: the pair check read this project's value of the rule the preset also holds, so a preset with Skip
// the Test step On and Only the Test step runs tests Off, over this project's Only the Test step runs tests On, sent
// only the Off and left the Test step running; the reverse sent only testskip=off.
for (const [here, set, on, off] of [
  [{ teststeponly: true, testskip: false }, { testskip: true, teststeponly: false }, 'testskip=on', 'teststeponly=off'],
  [{ testskip: true, teststeponly: false }, { testskip: false, teststeponly: true }, 'teststeponly=on', 'testskip=off'],
]) {
  test(`Setup: a preset holding ${off} and ${on} sends both, ${off} first, over this project's ${off.replace('=off', '')} On`, async () => {
    const w = await presetLimits(here, { id: 'p', name: 'P', from: null, version: 1, set: { rules: set } });
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
    const rules = w.posts.splice(0).map((p) => p.body).filter((p) => p.action === 'rules').flatMap((p) => p.args);
    assert.ok(rules.includes(on) && rules.includes(off) && rules.indexOf(off) < rules.indexOf(on),
      `Next on Limits with ${JSON.stringify(here)} here and a preset's ${JSON.stringify(set)}: ${off}, then ${on}: ${JSON.stringify(rules)}`);
  });
}
