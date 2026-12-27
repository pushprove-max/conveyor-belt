// SPDX-License-Identifier: Apache-2.0
// The setup's Start from a preset or a project with None or a preset picked, on Control Tower v2's Rules destination
// (index.html): what Keep this value on Lanes and Next on Landing and push send (follow-ups of #1887). The other preset
// cases: dashboard-view.ct2-setup-b.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, deliver, full, settle, act, cases, startFrom } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
const box = (w) => w.document.getElementById('onboard');
const CAREFUL = { id: 'careful', name: 'Careful', from: null, version: 1, set: { cap: 2, landAs: 'pr', judgeOn: false, rules: { P3: false, push: true } } };
// A test preset named Factory default that holds each of the three landing settings at the Pack's setting (null).
const FACTORY = { id: 'factory', name: 'Factory default', from: null, version: 1, set: { cap: 6, pushCheck: null, landAs: null, prMerge: null } };
// sample, not set up, its record control-defaults.json with control over it, the pack's push.check on, push.landAs
// main and push.prMerge button, the presets
// given, all on one build machine (host), and the preset picked (null: None), or with others ({<repo>: its control record}) the other projects of the
// part and preset the one of them picked; the setup (its Review, opened, for a record that confirms rules) moved on to
// the step whose name matches at, and the changes sent before it dropped. part: a change to the Rules part (its others
// made) before it is delivered.
async function setupAt(control, presets, preset, at, others = {}, part = () => {}) {
  const w = v2({ query: '?tab=rules&project=sample' }), d = full(), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), onboarded: null, ...control };
  Object.assign(r, { repoUrl: 'https://github.com/example/sample-project', host: 'build.example.com', pushCheck: true, packLandAs: 'main', packPrMerge: 'button',
    presets: { file: 'presets.json', unread: null, presets: clone(presets), skipped: [], here: null } });
  r.others = Object.fromEntries(Object.entries(others).map(([repo, c]) => [repo, { ...clone(r), repo, others: undefined, control: c }]));
  part(r);
  deliver(w, d);
  if (box(w).hidden) act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  if (preset !== null) startFrom(w, Object.hasOwn(others, preset) ? preset : `preset:${preset}`);
  await settle();
  for (let i = 0; i < 6 && !at.test(box(w).querySelector('[aria-current="step"]').textContent); i += 1) {
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
  }
  assert.match(box(w).querySelector('[aria-current="step"]').textContent, at, 'the setup reached the step');
  w.posts.splice(0);
  return w;
}
const click = async (w, a) => { act(box(w), a).click(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bug it catches: the lane warning said to click Keep this value on Lanes, but with a preset (which holds no lanes)
// that click led with the preset's cap 2, and the engine cut Card 3 with its Test fixes, with no Undo.
test('Setup preset: Keep this value on Lanes, as the lane warning says, keeps the lanes past a preset\'s Cards at once', async () => {
  const w = await setupAt({ cap: 3, lanes: [[], [], ['test']] }, [CAREFUL], 'careful', /Belt & lanes/);
  const input = 'cap 3, lanes [[],[],["test"]], Careful picked';
  const warned = await click(w, 'onboard-next');
  assert.deepEqual(warned.filter((p) => p.action === 'cap' || p.action === 'lanes'), [], `Next on Belt & lanes (${input}) sends no cap and no lanes: ${JSON.stringify(warned)}`);
  assert.match(box(w).querySelector('.rules-note').textContent, /Click Keep this value on Lanes first\./, `Next on Belt & lanes (${input}) names Keep this value on Lanes`);
  const kept = await click(w, 'onboard-keep-lanes');
  assert.deepEqual(kept.filter((p) => p.action === 'cap' || p.action === 'lanes'), [], `Keep this value on Lanes (${input}) sends no cap and no lanes: ${JSON.stringify(kept)}`);
  const after = await click(w, 'onboard-next');
  assert.deepEqual(after.filter((p) => p.action === 'cap' || p.action === 'lanes'), [], `Next on Belt & lanes after Keep this value on Lanes (${input}) sends no cap and no lanes: ${JSON.stringify(after)}`);
  assert.doesNotMatch(box(w).querySelector('[aria-current="step"]').textContent, /Belt & lanes/, `Next on Belt & lanes after Keep this value on Lanes (${input}) moves on`);
});

// Bug it catches: with a preset (which holds no lanes) the Lanes row was drawn for the preset's cap 2, so a drop on
// Card 1 sent two lanes while Cards at once stayed at 3, and the engine dropped Card 3's Test fixes, with no Undo.
test('Setup preset: a drop on Lanes sends every lane of the Cards at once in force, not of a preset\'s', async () => {
  const w = await setupAt({ cap: 3, lanes: [[], [], ['test']] }, [CAREFUL], 'careful', /Belt & lanes/);
  const input = 'cap 3, lanes [[],[],["test"]], Careful picked, GitHub issues dropped on Card 1';
  assert.ok(act(box(w), 'lane-3'), `Lanes (${input}) shows Card 3`);
  act(box(w), 'lanes-kind-issue').click();
  const drop = new w.Event('drop', { bubbles: true, cancelable: true });
  drop.dataTransfer = { getData: () => 'issue' };
  act(box(w), 'lane-1').dispatchEvent(drop);
  await settle(); await settle();
  const sends = w.posts.splice(0).map((p) => p.body);
  assert.deepEqual(sends.filter((p) => p.action === 'cap' || p.action === 'lanes').map((p) => [p.action, p.args]),
    [['lanes', ['edit', JSON.stringify([['issue'], null, null])]]], `Lanes (${input}) sends an edit of all three lanes, Card 1 alone changed, and no cap: ${JSON.stringify(sends)}`);
});

// Bug it catches: a preset's Pack's setting of Test before a push was sent as the pack's value now (push-check on), so
// the record held a fixed on and a later change to the pack's push.check did not take effect.
test('Setup preset: Next on Landing and push sends push-check default for a preset\'s Pack\'s setting', async () => {
  const w = await setupAt({ pushCheck: false }, [FACTORY], 'factory', /Landing/);
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'push-check').map((p) => p.args), [['default']],
    `Next on Landing and push (record pushCheck false, pack push.check on, Factory default picked) sends push-check default: ${JSON.stringify(sends)}`);
});

// Bug it catches: a preset's Pack's setting of Send landed cards to and Merge PR was sent as the pack's value now
// (land-as main, pr-merge button), so later changes to the pack's push.landAs and push.prMerge did not take effect.
test('Setup preset: Next on Landing and push sends land-as default and pr-merge default for a preset\'s Pack\'s setting', async () => {
  const w = await setupAt({ landAs: 'pr', prMerge: 'idle' }, [FACTORY], 'factory', /Landing/);
  const sends = await click(w, 'onboard-next');
  const input = 'record landAs pr and prMerge idle, pack main and button, Factory default picked';
  assert.deepEqual(sends.filter((p) => p.action === 'land-as').map((p) => p.args), [['default']], `Next on Landing and push (${input}) sends land-as default: ${JSON.stringify(sends)}`);
  assert.deepEqual(sends.filter((p) => p.action === 'pr-merge').map((p) => p.args), [['default']], `Next on Landing and push (${input}) sends pr-merge default: ${JSON.stringify(sends)}`);
});

// Bug it catches: a record that already follows the pack (null) was sent a change for a preset's Pack's setting.
test('Setup preset: a record already at the Pack\'s setting is sent no change for a preset\'s Pack\'s setting', async () => {
  const w = await setupAt({ pushCheck: null, landAs: null, prMerge: null }, [FACTORY], 'factory', /Landing/);
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => ['push-check', 'land-as', 'pr-merge'].includes(p.action)), [],
    `Next on Landing and push (record pushCheck, landAs and prMerge null, Factory default picked) sends no push-check, land-as or pr-merge: ${JSON.stringify(sends)}`);
});

// Bug it catches: a preset that holds Lanes, the accounts and the suite machine (presets.json holds them since presets
// keep every setting) had them sent by the setup: another machine's logins and suite machine, and lanes for another
// project. Its Cards at once is still sent.
test('Setup preset: Finish sends no lanes, account, review-account or suite-machine of a preset, and sends its cap', async () => {
  const MACHINE = { id: 'machine', name: 'Machine', from: null, version: 1, set: { cap: 2, lanes: [['issue'], ['test']], laneLend: true,
    account: 'second', reviewAccount: 'second', suiteMachine: { kind: 'ssh', target: 'box.example.com' } } };
  const w = await setupAt({ cap: 3 }, [MACHINE], 'machine', /./);
  const input = 'record cap 3, preset cap 2, lanes [["issue"],["test"]], laneLend, account and reviewAccount second, suiteMachine ssh';
  const sends = [];
  for (let i = 0; i < 12; i += 1) {
    const last = act(box(w), 'onboard-next').textContent === 'Finish';
    sends.push(...await click(w, 'onboard-next'));
    if (last) break;
  }
  assert.ok(sends.some((p) => p.action === 'onboarded'), `the setup (${input}) reached Finish: ${JSON.stringify(sends)}`);
  // The accounts keep their default (no args, as with None: the record holds null); none is the preset's second.
  assert.deepEqual(sends.filter((p) => ['lanes', 'account', 'review-account', 'suite-machine'].includes(p.action)).map((p) => [p.action, p.args]),
    [['account', []], ['review-account', []]], `the setup (${input}) sends no lanes, suite-machine or account of the preset: ${JSON.stringify(sends)}`);
  assert.deepEqual(sends.filter((p) => p.action === 'cap').map((p) => p.args[0]), ['2'], `the setup (${input}) sends the preset's cap 2: ${JSON.stringify(sends)}`);
});

// Bug it catches: with None, the defaults of Test before a push and Send landed cards to were sent as the pack's
// values now (push-check on, land-as main), fixed settings in place of the pack's. The record holds neither (null): a
// record that holds one keeps it (#1968, dashboard-view.ct2-setup-asks.test.mjs).
test('Setup preset: with None, Next on Landing and push sends push-check default and land-as default', async () => {
  const w = await setupAt({ pushCheck: null, landAs: null }, [], null, /Landing/);
  const sends = await click(w, 'onboard-next');
  const input = 'record pushCheck and landAs null, pack push.check on and main, None picked';
  assert.deepEqual(sends.filter((p) => p.action === 'push-check').map((p) => p.args), [['default']], `Next on Landing and push (${input}) sends push-check default: ${JSON.stringify(sends)}`);
  assert.deepEqual(sends.filter((p) => p.action === 'land-as').map((p) => p.args), [['default']], `Next on Landing and push (${input}) sends land-as default: ${JSON.stringify(sends)}`);
});

// Bug it catches: a preset or project with Fix session Fresh (fixSession, `control fix-session`) was set up at Resume,
// as the setup had no copy of the row (onbCopySteps()). The preset's set is one `preset save` keeps and `preset list`
// gives the snapshot (t_fixsessionpreset, conveyor/tests/fixsession.test.sh).
test('Setup preset: Next on Models & AI sends a preset\'s Fix session fresh', async () => {
  const FRESH = { id: 'fresh', name: 'Fresh fixes', from: null, version: 1, set: { fixSession: 'fresh' } };
  const w = await setupAt({}, [FRESH], 'fresh', /Models/);
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'fix-session').map((p) => [p.args, p.setup]), [[['fresh'], true]],
    `Next on Models & AI (record fixSession resume, preset fresh) sends fix-session fresh: ${JSON.stringify(sends)}`);
});
test('Setup project: Next on Spend must not skip the copied 5-hour guard', async () => {
  const w = await setupAt({}, [], 'other', /Spend/, { other: { ...clone(DEFAULTS), guard5h: 73 } });
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'guard-5h').map((p) => [p.args, p.setup]), [[['73'], true]]);
});

// Bug it catches: a project copied on Step 0 whose record has Fix session Fresh was set up at Resume.
test('Setup project: Next on Models & AI sends the copied project\'s Fix session fresh', async () => {
  const w = await setupAt({}, [], 'other', /Models/, { other: { ...clone(DEFAULTS), fixSession: 'fresh' } });
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'fix-session').map((p) => [p.args, p.setup]), [[['fresh'], true]],
    `Next on Models & AI (record fixSession resume, project other fresh) sends fix-session fresh: ${JSON.stringify(sends)}`);
});
// Bug it catches: the Setup box had no default for Build prompt, so Next on Models & AI set it to nothing.
test('Setup: Next on Models & AI sends Build prompt\'s default, full', async () => {
  const w = await setupAt({}, [], null, /Models/);
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'build-prompt').map((p) => [p.args, p.setup]), [[['full'], true]],
    `Next on Models & AI (record with no buildPrompt) sends build-prompt full: ${JSON.stringify(sends)}`);
});
// Bug it catches: a record with buildPrompt lean, not set up yet, was set up at the default, and Next sent
// build-prompt full over the record's lean.
test('Setup: Next on Models & AI keeps the record\'s Build prompt lean', async () => {
  const w = await setupAt({ buildPrompt: 'lean' }, [], null, /Models/);
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'build-prompt'), [],
    `Next on Models & AI (record buildPrompt lean) sends no build-prompt: ${JSON.stringify(sends)}`);
});
// Bug it catches: a project set up before Build prompt was added, then set to Lean on the Rules tab, had its Lean
// put back to Full by Next in the Review of new rules (onbOwn kept no own value for a record that confirms rules).
test('Setup Review: Next on Models & AI keeps the record\'s Build prompt lean', async () => {
  const w = await setupAt({ buildPrompt: 'lean', onboarded: { at: '2026-11-01T00:00:00Z', rules: ['cap'] } }, [], null, /Models/);
  const sends = await click(w, 'onboard-next');
  assert.deepEqual(sends.filter((p) => p.action === 'build-prompt'), [],
    `Next on Models & AI in a Review (record buildPrompt lean, onboarded rules [cap]) sends no build-prompt: ${JSON.stringify(sends)}`);
});
// Bug it catches: started from another project with another ssh target, an edit to the copied target typed back
// turned Check the box on, though the target shown is not saved here: the check would read this project's saved box.
test('Setup from a project: a copied ssh target typed back keeps Check the box off', async () => {
  const w = await setupAt({ suiteMachine: { kind: 'ssh', target: 'ci@here.example.com' } }, [], 'widgetshop', /Testing/,
    { widgetshop: { ...clone(DEFAULTS), onboarded: { at: '2026-11-01T00:00:00Z', rules: [] }, suiteMachine: { kind: 'ssh', target: 'ci@there.example.com' } } });
  const target = act(box(w), 'suite-ssh-target'), type = (v) => { target.value = v; target.dispatchEvent(new w.Event('input', { bubbles: true })); };
  assert.equal(target.value, 'ci@there.example.com', 'the setup shows the copied target');
  type('ci@else.example.com');
  type('ci@there.example.com');
  assert.equal(act(box(w), 'suite-check').disabled, true, 'suite-check stays off with the copied target ci@there typed back (saved here: ci@here)');
});
// Bug it catches: a click on Lanes' lending sent the copied project's `lanes lend off` first, then its own `lanes lend
// on`: a write the click replaces at once (onbLead left out only copied rules words and seats).
test('Setup from a project: Lends itself on Lanes sends no copied lanes lend off before it', async () => {
  const w = await setupAt({}, [], 'other', /Belt & lanes/, { other: { ...clone(DEFAULTS), lanes: [['issue']] } });
  const sends = await click(w, 'lanes-lend-on');
  assert.deepEqual(sends.filter((p) => p.action === 'lanes').map((p) => p.args), [[JSON.stringify([['issue']])], ['lend', 'on']],
    `Lends itself (project other lanes [["issue"]], no laneLend) sends its copied lanes, then lend on alone: ${JSON.stringify(sends)}`);
});
// Bug it catches: both projects with lanes [["issue"],["test"],[]] and lending off, this one at cap 3 and the copied one
// at cap 2: All open sent `cap 2 keep` first, which cut the open Card 3 off the record, then the shape `from` the three
// lanes, which the host refused as changed since, with nobody else's change.
test('Setup from a project: a starting shape after the copied Cards at once is sent from the lanes that cap leaves', async () => {
  const lanes = [['issue'], ['test'], []];
  const w = await setupAt({ cap: 3, lanes, laneLend: false }, [], 'other', /Belt & lanes/, { other: { ...clone(DEFAULTS), cap: 2, lanes, laneLend: false } });
  const sends = await click(w, 'lanes-shape-open');
  assert.deepEqual(sends.filter((p) => p.action === 'cap' || p.action === 'lanes').map((p) => [p.action, p.args]),
    [['cap', ['2', 'keep']], ['lanes', ['edit', JSON.stringify([[], []]), 'from', JSON.stringify([['issue'], ['test']])]]],
    `All open (cap 3 here, 2 copied, the same lanes) sends the cap, then the shape from the two lanes the cap leaves: ${JSON.stringify(sends)}`);
});
// Bug it catches: Save on Pick settings sent the copied project's `pick-models reviewer` list first, then the edited
// one: a write the Save replaces at once (onbLead left out only copied rules words, seats and lanes lend).
test('Setup from a project: Save of an edited copied pick list sends no copied pick-models before it', async () => {
  const pick = { ...clone(DEFAULTS), rules: { ...clone(DEFAULTS.rules), pick: 'on' } };
  const w = await setupAt(pick, [], 'other', /Models & AI/, { other: pick }, (r) => {
    r.packPick = { lists: {}, efforts: {} };
    r.others.other.packPick = { lists: { reviewer: { 'gpt-6.1-sol': {}, 'gpt-6-astra': {} } }, efforts: {} };
  });
  act(box(w), 'pick-remove-reviewer-gpt-6-astra').click();
  const sends = await click(w, 'pick-save');
  assert.deepEqual(sends.filter((p) => p.action === 'pick-models').map((p) => p.args), [['reviewer', 'gpt-6.1-sol']],
    `Save (project other's reviewer list gpt-6.1-sol and gpt-6-astra, gpt-6-astra removed) sends the edited list alone: ${JSON.stringify(sends)}`);
});

// Bug it catches: on a new project, the Factory defaults card picked no preset, so Finish saved the engine's built-in
// values (cards at once 6, new issues in the queue, push off) in place of the built-in preset Factory default's.
// The page holds no record: the control actions Finish sends are what the host writes into it.
test('Setup: a new project starts on Factory defaults, and Finish sends the values of the preset factory-default', async () => {
  const shipped = JSON.parse(readFileSync(new URL('../../../conveyor/lib/presets.json', import.meta.url), 'utf8')).presets;
  const w = await setupAt({}, shipped, null, /Starting preset/);
  const factory = act(box(w), 'onboard-start-default');
  assert.equal(factory.getAttribute('aria-pressed'), 'true', 'Factory defaults is the card picked at the start');
  assert.match(factory.textContent, /Each rule starts at the value Conveyor recommends for a new project\./, 'the Factory defaults card says what it starts from');
  assert.equal(act(box(w), 'onboard-start-preset-factory-default'), null, 'Factory default has no second card as a preset');
  const sends = [];
  for (let i = 0; i < 12; i += 1) {
    const last = act(box(w), 'onboard-next').textContent === 'Finish';
    sends.push(...await click(w, 'onboard-next'));
    if (last) break;
  }
  const got = sends.map((p) => [p.action, p.args]), input = `record control-defaults.json not onboarded, presets.json shipped, Next to Finish: ${JSON.stringify(got)}`;
  assert.ok(sends.some((p) => p.action === 'onboarded'), `the setup reached Finish (${input})`);
  for (const want of [['cap', ['8', 'keep']], ['start', ['held']], ['start', ['collaborator', 'queue']], ['atonce', ['8']], ['suite-mode', ['parallel']],
    ['land-as', ['pr']], ['pr-merge', ['release']], ['rules', ['push=on']], ['guard', ['off']], ['judge', ['on']]]) {
    assert.ok(got.some((g) => JSON.stringify(g) === JSON.stringify(want)), `Finish sends ${JSON.stringify(want)} of Factory default (${input})`);
  }
  const fix = shipped.find((p) => p.id === 'factory-default').set.fixSession;
  assert.deepEqual(sends.filter((p) => p.action === 'fix-session').map((p) => p.args),
    fix === DEFAULTS.fixSession ? [] : [[fix]], 'Finish changes Fix session only when the preset differs');
});
