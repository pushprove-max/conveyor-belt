// SPDX-License-Identifier: Apache-2.0
// The Rules destination's Onboarding & Setup view (#2540: parts/rules-setup.js, parts/rules-studio.js) on Control
// Tower v2's page (index.html): the setup's checklist rail and Step 0's starter cards, a Review of new rules that waits on
// the Rules view, and the Setup complete card. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, deliver, settle, full, act, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
const box = (w) => w.document.getElementById('onboard');
const bar = (w) => w.document.getElementById('rules-subnav');
const view = (w) => w.document.getElementById('grid').dataset.rulesView;
const nextB = (w) => act(box(w), 'onboard-next');
const current = (w) => box(w).querySelector('.onboard-rail [aria-current="step"]').textContent;
const rows = (w) => Array.from(box(w).querySelectorAll('.onboard-body .rules-row'), (r) => r.dataset.rule).filter((k) => k !== 'judge-always');
const card = (w, a) => {
  const b = act(box(w), a);
  return b && [b.querySelector('.onboard-starter-name').textContent, b.querySelector('.onboard-starter-what').textContent,
    Array.from(b.querySelectorAll('.onboard-starter-chips .chip'), (c) => c.textContent)];
};
// The rail's done marks, Step 0 first; a card's description (aria-describedby) as its parts' texts.
const marks = (w) => Array.from(box(w).querySelectorAll('.onboard-rail .onboard-steps li'), (li) => li.classList.contains('onboard-done'));
const said = (w, a) => act(box(w), a).getAttribute('aria-describedby').split(' ').map((id) => w.document.getElementById(id).textContent);
// The setup's seven category steps (STEP_SETS of rules-setup.js), by their Rules group names.
const STEPS = ['Queue & intake', 'Models & AI', 'Belt & lanes', 'Testing & checks','Landing & push', 'Spend & limits', 'Automation & Foreman'];
const CAREFUL = { id: 'careful', name: 'Careful', from: null, version: 1, what: 'Two cards at once, landed as pull requests.',
  set: { cap: 2, landAs: 'pr', judgeOn: false, rules: { P3: false, push: true } } };
// sample, not set up (onboarded null), on the build machine buildhost, with the preset Careful and two other projects:
// widgetshop on buildhost too, farshop on otherhost. onboarded: sample's record's.
function snap(onboarded = null) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), onboarded };
  const other = (repo, host) => ({ ...clone(r), repo, host, control: { ...clone(DEFAULTS), onboarded: { at: '2026-11-01T00:00:00Z', rules: ['build'] } } });
  Object.assign(r, { host: 'buildhost', repoUrl: 'https://github.com/example/sample-project', repos: ['sample', 'widgetshop', 'farshop'],
    presets: { file: 'presets.json', unread: null, presets: [clone(CAREFUL)], skipped: [], here: null } });
  r.others = { widgetshop: other('widgetshop', 'buildhost'), farshop: other('farshop', 'otherhost') };
  d.panels.machine.data.repos = ['sample', 'widgetshop', 'farshop'];
  return d;
}
// The Rules destination with Show at sample, no view in the address: with several projects and none picked, the page
// shows the project choice and no setup.
const SAMPLE = '?tab=rules&project=sample';

// Bugs it catches: a first visit not opened on the setup view; no checklist rail, or Step 0 missing from it; the
// starter cards missing Factory defaults, a preset (with what it does and its chips) or another project (with its
// same or other build machine); a card that sends a change, or does not pick what the next steps show; Next or Back
// that loses the focus; and Finish that sends onboarded more than once, without setup: true, or without a rule asked.
test('Onboarding & Setup: a first setup opens on Step 0 in the rail, its card picks the start, and Finish sends onboarded once', async () => {
  const w = v2({ query: SAMPLE });
  deliver(w, snap());
  await settle();
  w.posts.splice(0);
  assert.equal(view(w), 'setup', 'a project not set up opens on the setup view');
  assert.equal(act(bar(w), 'rules-view-setup').firstChild.textContent, 'Onboarding & Setup');
  const rail = Array.from(box(w).querySelectorAll('.onboard-rail .onboard-steps li'), (li) => li.textContent);
  assert.equal(rail[0], '0. Starting preset or project: Factory defaults', `Step 0 heads the rail: ${rail}`);
  // Each step's button, then how many of its rules are set (F3 of the #2790 follow-up).
  assert.deepEqual(rail.slice(1).map((t) => t.replace(/ \d+ of \d+ set$/, '')), STEPS.map((s, i) => `${i + 1}. ${s}`), 'then the seven category steps, numbered');
  assert.deepEqual(marks(w), rail.map(() => false), 'no step is marked done before one is set');
  assert.equal(current(w), rail[0], 'the setup opens on Step 0');
  assert.equal(act(box(w), 'onboard-back').disabled, true, 'no step before Step 0');
  assert.deepEqual(card(w, 'onboard-start-default'), ['Factory defaults', 'Each rule starts at its default, or keeps the value this project set.', []]);
  // A screen reader hears each card's details: what it does and its chips are its description.
  assert.deepEqual(said(w, 'onboard-start-preset-careful'), [CAREFUL.what, 'Preset', '2 cards', 'Target: PR', 'Auto-push on']);
  assert.match(said(w, 'onboard-start-project-farshop').join(' '), /accounts and its suite machine keep the defaults.*Other build machine/);
  assert.deepEqual(card(w, 'onboard-start-preset-careful'), ['Careful', CAREFUL.what, ['Preset', '2 cards', 'Target: PR', 'Auto-push on']],
    'a preset card: what it does and the Presets panel\'s summary chips');
  const [near, far] = [card(w, 'onboard-start-project-widgetshop'), card(w, 'onboard-start-project-farshop')];
  assert.deepEqual([near[0], near[2]], ['widgetshop', ['Same build machine']], 'a project on this build machine says so');
  assert.deepEqual([far[0], far[2]], ['farshop', ['Other build machine']], 'a project on another build machine says so');
  assert.match(far[1], /accounts and its suite machine keep the defaults/, 'and that its build machine\'s rules are not copied');
  act(box(w), 'onboard-start-preset-careful').click();
  await settle();
  assert.deepEqual(w.posts, [], 'a card picked sends nothing');
  assert.equal(act(box(w), 'onboard-start-preset-careful').getAttribute('aria-pressed'), 'true');
  assert.equal(act(box(w), 'onboard-start-default').getAttribute('aria-pressed'), 'false');
  assert.equal(current(w), '0. Starting preset or project: Careful', 'the rail names the start picked');
  nextB(w).focus();
  nextB(w).click();
  await settle();
  assert.deepEqual(w.posts, [], 'Next on Step 0 sends nothing');
  assert.match(current(w), /^1\. /, 'Next shows the first step');
  assert.ok(box(w).querySelector('.onboard-body').contains(w.document.activeElement), 'the focus moves to the step\'s first control');
  assert.equal(act(box(w), 'rule-P3').getAttribute('aria-pressed'), 'false', 'the step shows Careful\'s P3 off');
  act(box(w), 'onboard-back').click();
  assert.equal(current(w), '0. Starting preset or project: Careful', 'Back from the first step shows Step 0');
  assert.equal(w.document.activeElement, act(box(w), 'onboard-start-default'), 'the focus moves to Step 0\'s first card');
  nextB(w).click();
  const asked = new Set(), posts = [];
  for (let i = 0; i < 10 && nextB(w).textContent !== 'Finish'; i += 1) {
    rows(w).forEach((k) => asked.add(k));
    nextB(w).click();
    await settle(); await settle();
    posts.push(...w.posts.splice(0).map((p) => p.body));
  }
  rows(w).forEach((k) => asked.add(k));
  assert.deepEqual(marks(w), [true, true, true, true, true, true, true, false], 'Step 0 and each step set are marked done; the last is not yet');
  nextB(w).click();
  await settle(); await settle();
  posts.push(...w.posts.splice(0).map((p) => p.body));
  assert.ok(posts.length > 1 && posts.every((p) => p.setup === true), `every change goes with setup: true: ${JSON.stringify(posts.filter((p) => p.setup !== true))}`);
  const onboarded = posts.filter((p) => p.action === 'onboarded');
  assert.equal(onboarded.length, 1, 'Finish sends onboarded once');
  assert.deepEqual([...onboarded[0].args].sort(), [...asked].sort(), 'with every rule the steps asked');
  assert.equal(posts.at(-1).action, 'onboarded', 'after the last step\'s rules');
});

// Bugs it catches: a project set up before taken off the Rules view by its new rules, a count on the setup's button
// not marked new, or a Review that opens on Step 0 or asks a rule confirmed before.
test('Onboarding & Setup: new rules of a project set up before wait on the Rules view until the setup button', async () => {
  const w = v2({ query: SAMPLE });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ['build', 'never'] }));
  await settle();
  assert.equal(view(w), 'rules', 'the Rules view stays');
  assert.equal(box(w).hidden, true, 'no setup opens by itself');
  const badge = act(bar(w), 'rules-view-setup').querySelector('.panel-count').textContent, n = Number(/^(\d+) new$/.exec(badge)?.[1]);
  assert.ok(n > 0, `the setup's button counts the new rules: ${badge}`);
  assert.equal(w.document.querySelector('#onboard-line span').textContent, `${n} new rules to review.`, 'the line beside Review says the same');
  act(bar(w), 'rules-view-setup').click();
  assert.equal(view(w), 'setup');
  assert.equal(box(w).hidden, false, 'the setup button opens the Review');
  assert.match(current(w), /^1\. /, 'a Review opens on its first step, not Step 0');
  assert.ok(!rows(w).includes('build') && !rows(w).includes('never'), `no rule confirmed before is asked: ${rows(w)}`);
  assert.equal(box(w).querySelector('.onboard-count').textContent, `0 of ${n} rules set`, 'the Review asks the new rules counted');
});

// Every rule the Rules destination draws for sample (its rows' data-rule): a record that confirms them all is set up.
async function allRules() {
  const w = v2({ query: `${SAMPLE}&view=rules` });
  deliver(w, snap());
  await settle();
  return [...new Set(Array.from(w.document.querySelectorAll('#panel-rules [data-rule]'), (r) => r.dataset.rule))];
}

// Bug it catches: Step 0 of a Review with one step left named its Next Finish, which only showed that step.
test('Onboarding & Setup: Step 0 of a one-step Review says Next, and the step after it Finish', async () => {
  const keys = await allRules();
  const w = v2({ query: SAMPLE });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: keys.filter((k) => k !== 'start') }));
  await settle();
  assert.equal(w.document.querySelector('#onboard-line span').textContent, '1 new rule to review.', `only start is new: ${keys}`);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  act(box(w), 'onboard-back').click();
  assert.match(current(w), /^0\. /, 'Back shows Step 0');
  assert.equal(nextB(w).textContent, 'Next', 'Step 0 is not the last step');
  nextB(w).click();
  await settle();
  assert.match(current(w), /^1\. /);
  assert.equal(nextB(w).textContent, 'Finish', 'the one step is the last');
});

// Bugs it catches: the setup view of a project set up (every rule confirmed) left empty, or its card's Back to Rules
// that sends a change or does not show the Rules view.
test('Onboarding & Setup: a project set up shows Setup complete, whose Back to Rules sends nothing', async () => {
  const keys = await allRules();
  const w = v2({ query: `${SAMPLE}&view=setup` });
  w.posts.splice(0);
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: keys }));
  await settle();
  assert.equal(view(w), 'setup');
  assert.equal(box(w).hidden, true, 'no setup to show');
  assert.equal(act(bar(w), 'rules-view-setup').querySelector('.panel-count'), null, 'no rule is new');
  const done = bar(w).querySelector('.onboard-complete');
  assert.equal(done.querySelector('.board-head').textContent, 'Setup complete');
  act(done, 'onboard-complete-back').click();
  await settle();
  assert.equal(view(w), 'rules', 'Back to Rules shows the Rules view');
  assert.deepEqual(w.posts, [], 'no control change is sent');
});

// Bug it catches: an older engine's record (no onboarded key: it confirms no rule) shown as Setup complete.
test('Onboarding & Setup: a record with no onboarded key shows no Setup complete card', async () => {
  const w = v2({ query: '?tab=rules&view=setup' });
  deliver(w, full());
  await settle();
  assert.equal(view(w), 'setup');
  assert.equal(bar(w).querySelector('.onboard-complete'), null, 'no Setup complete card');
  assert.match(bar(w).querySelector('.rules-subnav-note').textContent, /keeps no setup/, 'a line says why the view is empty');
});
