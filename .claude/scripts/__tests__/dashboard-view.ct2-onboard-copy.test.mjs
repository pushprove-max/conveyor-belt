// SPDX-License-Identifier: Apache-2.0
// The setup box's Copy from a project, on Control Tower v2's Rules destination (index.html): another project's values in
// place of the defaults, sent only by Next (#1789). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, deliver, full, settle, act, cases, startFrom } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
const box = (w) => w.document.getElementById('onboard');
const step = (w) => box(w).querySelector('[aria-current="step"]').textContent.replace(/^\d+\. /, '');
const steps = (w) => box(w).querySelectorAll('.onboard-step').length;
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const LIMITS = { doneWhen: { n: 4, from: 'default' }, files: { n: 6, from: 'default' }, areas: { n: 3, from: 'default' }, chars: { n: 3000, from: 'default' } };
// sample, not set up, on the build machine buildhost: every rule at control-defaults.json but Approve visible changes
// on and Only the Test step runs tests on; the area prefix scope:, the standing kind asked-fix on, the Split limits at
// their defaults. widgetshop, set up, on the build machine <host>, with other values: Build skips P3 and follow-ups,
// Never build area:infra (its prefix area:), the Split limit Done-when items 3, Land as from its pack (pull request),
// Lint check off, Cards at once 4, two lanes that lend, The Test step solo with Only the Test step runs tests off,
// Judge off, its own account and review account, the standing kind review-followup on, and no Approve visible changes
// rule (an older engine's record). over: more of widgetshop's record (its suite machine).
function snap(host, over = {}) {
  const d = full(), r = d.panels.rules.data;
  const mine = { ...clone(DEFAULTS), onboarded: null };
  Object.assign(mine.rules, { visible: true, teststeponly: true });
  const theirs = { ...clone(DEFAULTS), onboarded: { at: '2026-11-01T00:00:00Z', rules: ['build'] }, cap: 4, judgeOn: false,
    account: 'second', reviewAccount: 'second', landAs: null, lanes: [['issue'], ['test']], laneLend: true, ...over };
  Object.assign(theirs.rules, { P3: false, followups: false, lint: false, never: ['area:infra'], teststep: 'solo', teststeponly: false });
  delete theirs.rules.visible;
  Object.assign(r, { control: mine, host: 'buildhost', accounts: ['second'], pushCheck: true, repoUrl: 'https://github.com/example/sample-project',
    areaPrefix: 'scope:', packLandAs: 'main', standing: ['asked-fix'], packSplit: clone(LIMITS) });
  const other = { ...clone(r), repo: 'widgetshop', host, control: theirs, areaPrefix: 'area:', packLandAs: 'pr', standing: ['review-followup'],
    packSplit: { ...clone(LIMITS), doneWhen: { n: 3, from: 'pack' } } };
  Object.assign(r, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  return d;
}
// The cases open the page on the Rules destination, where the setup is drawn, with Show at sample: at All projects
// it shows the project choice and no setup.
const RULES_SAMPLE = '?tab=rules&project=sample';
// Picks widgetshop's card on Step 0, then shows the first step.
const copy = (w) => startFrom(w, 'widgetshop');
// Each step's Next (Finish on the last), with what it sent, by step name, up to the step <until> (not pressed); look(w,
// name) is called on each step before its Next.
async function walk(w, until = null, look = () => {}) {
  const out = {};
  for (let i = steps(w); i > 0; i -= 1) {
    const name = step(w);
    if (name === until) break;
    look(w, name);
    out[name] = await sent(w, () => act(box(w), 'onboard-next').click());
  }
  return out;
}
const args = (posts, action) => posts.filter((p) => p.action === action).map((p) => p.args);
const pressed = (w, a) => act(box(w), a).getAttribute('aria-pressed');
const rulesArgs = (posts) => args(posts, 'rules').flat();
const far = (w) => box(w).querySelector('.onboard-far');

// Bugs: the box had no way to take another project's rules; each had to be set again by hand. Picking a project
// shows its values in each step and sends nothing; Next sets them; a rule its record lacks keeps the value this
// project's record holds (#1968: this record names no rule confirmed, so the setup keeps its settings); its accounts and suite machine, from another build machine, are not copied, as one line of
// the step says. Also caught: Land as copied from the source's record alone (its pack's pull request lost), Lanes,
// Done without asking and the Split limits not copied, a Never build label sent with the other project's area prefix
// (the engine here refuses it), and The Test step solo sent while Only the Test step runs tests is still on (refused).
test('v2 Setup: Copy from a project on another build machine fills each step with its values, its accounts not', async () => {
  const w = v2({ query: RULES_SAMPLE });
  deliver(w, snap('otherhost', { suiteMachine: { kind: 'ssh', target: 'box.example.com' } }));
  assert.ok(!box(w).hidden, 'the setup box is open');
  startFrom(w, '');
  assert.equal(pressed(w, 'rule-P3'), 'true', 'before the copy, Queue & intake shows its default: P3 on');
  await settle();
  w.posts.splice(0);
  copy(w);
  await settle();
  assert.deepEqual(w.posts, [], 'picking a project saves nothing: only Next or a click confirms');
  // Each step shows widgetshop's values before its Next.
  const shown = {};
  const look = (x, name) => {
    if (name === 'Queue & intake') shown[name] = [pressed(x, 'rule-P3'), pressed(x, 'split-doneWhen-3')];
    if (name === 'Landing & push') shown[name] = [pressed(x, 'land-as-pr'), pressed(x, 'visible-on')];
    if (name === 'Models & AI') shown[name] = [pressed(x, 'judge-off')];
    if (name === 'Belt & lanes') shown[name] = [box(x).querySelector('.rules-row[data-rule="cap"] .board-value').textContent];
    if (name === 'Testing & checks') {
      shown[name] = [pressed(x, 'lint-off'), pressed(x, 'teststep-solo'), pressed(x, 'teststeponly-off'), act(box(x), 'suite-local').checked, far(x) && far(x).textContent];
    }
    if (name === 'Automation & Foreman') shown[name] = [pressed(x, 'standing-review-followup-on'), pressed(x, 'standing-asked-fix-off')];
  };
  const sends = await walk(w, null, look);
  assert.deepEqual(shown, {
    'Queue & intake': ['false', 'true'],
    // Approve visible changes, a rule widgetshop's record lacks, shows the On this project's record holds, not its default Off.
    'Landing & push': ['true', 'true'],
    'Models & AI': ['true'],
    'Belt & lanes': ['4'],
    'Testing & checks': ['true', 'true', 'true', true, 'Release suite runs on: the default, not copied. widgetshop is on another build machine.'],
    'Automation & Foreman': ['true', 'true'],
  }, 'each step shows widgetshop\'s values (its P3, Done-when limit, Land as from its pack, Lint, Judge, cap, Test step rules and standing kinds), sample\'s default for the rule widgetshop lacks, and sample\'s own suite machine with the line that says why');
  const build = rulesArgs(sends['Queue & intake']), land = sends['Landing & push'], belt = sends['Belt & lanes'], checks = sends['Testing & checks'];
  assert.ok(['P0=on', 'P3=off', 'followups=off', 'scope:infra=off'].every((a) => build.includes(a)) && !build.includes('area:infra=off'),
    `Next sets Build and Never build as widgetshop has them, the label under sample's prefix: ${JSON.stringify(sends['Queue & intake'])}`);
  assert.deepEqual(args(sends['Queue & intake'], 'split-limits'), [['doneWhen=3']], 'Next sets widgetshop\'s Done-when limit');
  assert.deepEqual(args(land, 'land-as'), [['pr']], 'Next sets Land as to widgetshop\'s, from its pack');
  assert.ok(rulesArgs(checks).includes('lint=off'), `Next sets Lint check off, as widgetshop has it: ${JSON.stringify(checks)}`);
  assert.ok(!rulesArgs(land).some((a) => a.startsWith('visible=')), `Next keeps the value this project holds for the rule widgetshop lacks: ${JSON.stringify(land)}`);
  const models = sends['Models & AI'];
  assert.ok(args(models, 'judge').some((a) => a[0] === 'off'), `Next sets the Judge off, as widgetshop has it: ${JSON.stringify(models)}`);
  assert.deepEqual(args(models, 'account'), [[]], 'the account of a project on another build machine is not copied: the default is sent');
  assert.deepEqual(args(models, 'review-account'), [[]], 'nor its review account, though widgetshop names one');
  assert.deepEqual(args(belt, 'cap'), [['4']], 'Next sets Cards at once to widgetshop\'s 4');
  assert.deepEqual(args(belt, 'lanes'), [['[["issue"],["test"]]'], ['lend', 'on']], 'Next sets widgetshop\'s lanes');
  assert.deepEqual(args(checks, 'suite-machine'), [], 'nor its suite machine: sample keeps its own');
  const lim = rulesArgs(checks);
  assert.ok(lim.indexOf('teststeponly=off') !== -1 && lim.indexOf('teststeponly=off') < lim.indexOf('teststep=solo'),
    `Only the Test step runs tests goes off before The Test step goes solo: ${JSON.stringify(checks)}`);
  assert.deepEqual(args(sends['Automation & Foreman'], 'standing').sort(), [['asked-fix', 'off'], ['review-followup', 'on']], 'Next sets the standing kinds as widgetshop has them');
  assert.equal(Object.values(sends).at(-1).at(-1).action, 'onboarded', 'Finish records the setup');
});

// Bugs: an account named on another build machine would be sent to this one; and a value both projects hold was sent
// again (Next sent suite-machine local, an action only an admin may send, so a member's setup stopped at Limits). From
// a project on the same build machine, the accounts are copied, and a suite machine the same as this one's sends nothing.
test('v2 Setup: Copy from a project on the same build machine copies its accounts and sends no value this project holds', async () => {
  const w = v2({ query: RULES_SAMPLE });
  deliver(w, snap('buildhost'));
  copy(w);
  const sends = await walk(w, 'Automation & Foreman');
  assert.deepEqual(args(sends['Models & AI'], 'account'), [['second']], 'the account of a project on the same build machine is copied');
  assert.deepEqual(args(sends['Models & AI'], 'review-account'), [['second']], 'and its review account');
  assert.equal(Object.values(sends).some((p) => p.some((x) => x.action === 'suite-machine')), false,
    `the same suite machine in both projects sends no suite-machine change: ${JSON.stringify(sends['Testing & checks'])}`);
  assert.equal(far(w), null, 'a project on the same build machine gets no line that says a rule is not copied');
});

// Bugs: a click on one choice of a copied row sent only that choice and set the row, so the row's other copied values
// were lost; and the Devbox copied into the preview of Release suite runs on started a check (which can lease a box)
// before the owner confirmed that machine.
test('v2 Setup: Copy from a project: a click in a copied row keeps its other values; a copied Devbox starts no check', async () => {
  const w = v2({ query: RULES_SAMPLE });
  deliver(w, snap('buildhost', { suiteMachine: { kind: 'devbox' } }));
  copy(w);
  await settle();
  // Kept, not dropped: a check sent when Copy from a project changes, or by the click below, is a check before the
  // owner confirmed the machine too (the bug was that both were dropped, so such a check went unseen).
  const atCopy = w.posts.splice(0).map((p) => p.body);
  const click = await sent(w, () => act(box(w), 'rule-P3').click());
  const build = rulesArgs(click);
  assert.ok(build.includes('followups=off') && build.at(-1) === 'P3=on', `a click on P3 sends the copied Build values, then P3 on: ${JSON.stringify(click)}`);
  assert.ok(!build.includes('P3=off'), `the copied P3 off, the value the click replaces, is not sent before it: ${JSON.stringify(click)}`);
  const sends = await walk(w, 'Automation & Foreman');
  await settle();
  // The Rules panel below the setup checks the machine once it is saved: only the sends before that count here.
  const all = atCopy.concat(click, Object.values(sends).flat(), w.posts.map((p) => p.body)), saved = all.findIndex((p) => p.action === 'suite-machine');
  assert.ok(saved >= 0, `Release suite runs on is confirmed: ${JSON.stringify(all)}`);
  assert.deepEqual(args(all.slice(0, saved), 'suite-machine-check'), [], 'the copied Devbox is shown with no check until Release suite runs on is confirmed');
  assert.deepEqual(args(sends['Testing & checks'], 'suite-machine'), [['devbox']], 'Next on Testing & checks confirms the copied Devbox');
});

// Bugs: a default button sent the row's copied value before its default (Land as sent pr, then main); Pick settings
// copied its switch and not the source's model lists; Lanes was drawn for this project's Cards at once (6 lanes, not
// the 4 copied); a source with lanes and no lending (`control lanes` writes the lanes alone) kept this project's
// lanes; a click on the selected Off with 1 card sent teststep=solo while Only the Test step runs tests was still on
// (the engine refuses it); and Check the box, on a copied ssh machine not saved, checked the saved machine.
test('v2 Setup: Copy from a project: a default button, Pick settings lists, Lanes and the Test step send what the box shows', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost', { suiteMachine: { kind: 'ssh', target: 'box.example.com' } }), r = d.panels.rules.data, theirs = r.others.widgetshop;
  delete theirs.control.laneLend;
  theirs.control.rules.pick = 'shadow';
  const efforts = { claude: ['low', 'medium', 'high'] };
  r.packPick = { lists: {}, efforts };
  theirs.packPick = { lists: { builder: { 'claude-opus-5-5': { min: 'low' }, 'not-allowed-here': {} } }, efforts };
  deliver(w, d);
  copy(w);
  await settle();
  w.posts.splice(0);
  await walk(w, 'Models & AI');
  assert.equal(box(w).querySelector('.rules-pick-seat[data-seat="builder"] .rules-pick-now').textContent, 'claude-opus-5-5: low or higher',
    'Pick settings shows widgetshop\'s builder list, the model this project does not allow left out');
  const models = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.ok(rulesArgs(models).includes('pick=shadow'), `Next sets Pick settings to widgetshop's Shadow: ${JSON.stringify(models)}`);
  assert.deepEqual(args(models, 'pick-models'), [['builder', 'claude-opus-5-5=low-']], 'and its builder list, with only the models this project allows');
  assert.equal(step(w), 'Belt & lanes');
  assert.equal(box(w).querySelectorAll('.rules-row[data-rule="lanes"] .lanes-grid .lanes-lane').length, 4, 'Lanes shows the 4 lanes of the copied Cards at once, not this project\'s 6');
  const belt = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.deepEqual(args(belt, 'lanes'), [['[["issue"],["test"]]'], ['lend', 'off']], `Next sets widgetshop's lanes, lending off as its record has none: ${JSON.stringify(belt)}`);
  assert.equal(step(w), 'Testing & checks');
  assert.equal(act(box(w), 'suite-check').disabled, true, 'Check the box is off for the copied ssh machine: it would check the saved one');
  const solo = await sent(w, () => act(box(w), 'teststep-solo').click());
  assert.deepEqual(args(solo, 'rules'), [['teststeponly=off'], ['teststep=solo']], 'a click on the selected Off with 1 card turns Only the Test step runs tests off first');
  await walk(w, 'Landing & push');
  // Land as is copied as Pull request (widgetshop's pack); its default here is the pack's Main, sent as default so
  // the record follows the pack.
  const dflt = await sent(w, () => act(box(w), 'onboard-default-land-as').click());
  assert.deepEqual(dflt.map((p) => [p.action, p.args]), [['land-as', ['default']]], 'the Land as default button sends the default alone, not the copied Pull request first');
});

// Bug: the Testing & checks step has Only the Test step runs tests before The Test step (their order in the Rules group), and
// Next sent them in that order: Only the Test step runs tests on while this project's The Test step is still solo,
// which the engine refuses (solobad in conveyor/lib/control.sh). The Test step goes first when the other turns on.
test('v2 Setup: Copy from a project sends The Test step before Only the Test step runs tests turns on', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost'), r = d.panels.rules.data;
  Object.assign(r.control.rules, { teststep: 'solo', teststeponly: false });
  Object.assign(r.others.widgetshop.control.rules, { teststep: 'on', teststeponly: true });
  deliver(w, d);
  copy(w);
  await walk(w, 'Testing & checks');
  const lim = rulesArgs(await sent(w, () => act(box(w), 'onboard-next').click()));
  assert.ok(lim.includes('teststep=on') && lim.indexOf('teststep=on') < lim.indexOf('teststeponly=on'),
    `Next on Testing & checks, solo and off here, on and on in widgetshop: The Test step goes on before Only the Test step runs tests: ${JSON.stringify(lim)}`);
});

// Bug: Next sent Most and Least reviews per card as two actions, ordered by the Least shown, which is capped at Most.
// With Least 8 saved and no Most saved, the pack's Most lowered to 3 shows Least 3: a copy of Most 4, Least 2 sent
// reviewsmax=4 first, which the engine refuses while the stored Least is 8 (reviewsbad(), pylib/control/rules.py). Both
// go in one `rules` action, so the engine checks the final pair.
test('v2 Setup: Copy from a project sends Most and Least reviews per card in one action, whatever Least is stored', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost'), r = d.panels.rules.data, pack = { max: 3, min: 1, minorStop: true };
  Object.assign(r, { packReviews: pack });
  Object.assign(r.control.rules, { reviewsmax: null, reviewsmin: 8 });
  Object.assign(r.others.widgetshop, { packReviews: pack });
  Object.assign(r.others.widgetshop.control.rules, { reviewsmax: 4, reviewsmin: 2 });
  deliver(w, d);
  copy(w);
  const posts = Object.values(await walk(w)).flat().filter((p) => p.action === 'rules' && p.args.some((a) => /^reviewsm(ax|in)=/.test(a)));
  assert.deepEqual(posts.map((p) => p.args.filter((a) => /^reviewsm(ax|in)=/.test(a)).sort()), [['reviewsmax=4', 'reviewsmin=2']],
    `Least 8 stored, the pack's Most 3, Most 4, Least 2 in widgetshop: one rules action with both: ${JSON.stringify(posts)}`);
});

// Bug: Next sent the rows in the Rules group's order, so Push on landing went on before Send landed cards to was saved
// as Pull request (a landing could push to the default branch in between), and Your issues start in (which wakes the
// loop) before the dependency guard. The rules that start work go last in their step when they start it.
const at = (posts, action, a) => posts.findIndex((p) => p.action === action && (!a || p.args.includes(a)));
test('v2 Setup: Next saves Send landed cards to before Push on landing, and the dependency guard before Your issues start in', async () => {
  const w = v2({ query: RULES_SAMPLE });
  // sample: push off, Main, the dependency guard off, its own and collaborators' issues start held; widgetshop: push
  // on, Pull request (from its pack), the guard on, both start in the queue.
  const d = snap('buildhost');
  Object.assign(d.panels.rules.data.control, { depGuard: false, start: 'held', startCollaborator: 'held' });
  Object.assign(d.panels.rules.data.others.widgetshop.control, { startCollaborator: 'queue' });
  d.panels.rules.data.others.widgetshop.control.rules.push = true;
  deliver(w, d);
  copy(w);
  const sends = await walk(w, 'Spend & limits');
  const pick = sends['Queue & intake'], land = sends['Landing & push'];
  const mine = pick.findIndex((p) => p.action === 'start' && p.args[0] !== 'collaborator');
  assert.ok(at(pick, 'dep-guard') !== -1 && mine !== -1 && at(pick, 'dep-guard') < mine,
    `Next on Queue & intake sends dep-guard before start queue: ${JSON.stringify(pick)}`);
  assert.ok(at(pick, 'start', 'collaborator') !== -1 && at(pick, 'dep-guard') < at(pick, 'start', 'collaborator'),
    `Next on Queue & intake sends dep-guard before start collaborator queue: ${JSON.stringify(pick)}`);
  assert.ok(at(land, 'land-as') !== -1 && at(land, 'land-as') < at(land, 'rules', 'push=on'),
    `Next on Landing & push, push off and Main here, push on and Pull request in widgetshop, sends land-as pr before push=on: ${JSON.stringify(land)}`);
});

// Bug: the rules that start work went last even when they stop it, so Push on landing went off after Send landed
// cards to was saved as Main and Push after a combined test run off: a landing held for a combined test run could be
// pushed to the default branch in between. A rule that stops work goes first in its step.
test('v2 Setup: Next saves Push on landing off before Send landed cards to and Push after a combined test run', async () => {
  const w = v2({ query: RULES_SAMPLE });
  // sample: push on, Pull request, Push after a combined test run on; widgetshop: push off, Main, combined runs off.
  const d = snap('buildhost'), r = d.panels.rules.data;
  r.control.landAs = 'pr';
  Object.assign(r.control.rules, { push: true, pushbatch: true });
  r.others.widgetshop.control.landAs = 'main';
  Object.assign(r.others.widgetshop.control.rules, { push: false, pushbatch: false });
  deliver(w, d);
  copy(w);
  const land = (await walk(w, 'Spend & limits'))['Landing & push'], off = at(land, 'rules', 'push=off');
  assert.ok(off !== -1 && at(land, 'land-as') !== -1 && off < at(land, 'land-as'),
    `Next on Landing & push, push on and Pull request here, push off and Main in widgetshop, sends push=off before land-as main: ${JSON.stringify(land)}`);
  assert.ok(at(land, 'rules', 'pushbatch=off') !== -1 && off < at(land, 'rules', 'pushbatch=off'),
    `Next on Landing & push, pushbatch on here and off in widgetshop, sends push=off before pushbatch=off: ${JSON.stringify(land)}`);
});

// Bug: Your issues start in and Collaborators' issues start in went first in their step when they changed to Held.
// Each start command wakes the loop, so the woken pick could take a forced issue with an open dependency before the
// dependency guard was saved on. The start rules go after the guard at Held too.
test('v2 Setup: Next saves the dependency guard on before Your issues and Collaborators\' issues start held', async () => {
  const w = v2({ query: RULES_SAMPLE });
  // sample: the guard off, both start in the queue; widgetshop: the guard on, both start held.
  const d = snap('buildhost'), r = d.panels.rules.data;
  Object.assign(r.control, { depGuard: false, start: 'queue', startCollaborator: 'queue' });
  Object.assign(r.others.widgetshop.control, { depGuard: true, start: 'held', startCollaborator: 'held' });
  deliver(w, d);
  copy(w);
  const pick = (await walk(w, 'Models & AI'))['Queue & intake'], guard = at(pick, 'dep-guard', 'on');
  const mine = pick.findIndex((p) => p.action === 'start' && p.args[0] === 'held');
  assert.ok(guard !== -1 && mine !== -1 && guard < mine,
    `Next on Queue & intake, guard off and queue here, guard on and held in widgetshop, sends dep-guard on before start held: ${JSON.stringify(pick)}`);
  assert.ok(at(pick, 'start', 'collaborator') !== -1 && guard < at(pick, 'start', 'collaborator'),
    `Next on Queue & intake, guard off and queue here, guard on and held in widgetshop, sends dep-guard on before start collaborator held: ${JSON.stringify(pick)}`);
});

// Bug: a Review of new rules (Lanes and The Test step new, Cards at once and Only the Test step runs tests confirmed
// before) drew Lanes for the copied Cards at once and sent Only the Test step runs tests off before solo: rules the
// box does not show, changed without being asked.
test('v2 Setup: Copy from a project in a Review changes no rule confirmed before', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost');
  d.panels.rules.data.control.onboarded = { at: '2026-11-01T00:00:00Z', rules: ['cap', 'teststeponly'] };
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  await walk(w, 'Belt & lanes');
  assert.equal(box(w).querySelectorAll('.rules-row[data-rule="lanes"] .lanes-grid .lanes-lane').length, 6, 'Lanes shows the lanes for this project\'s Cards at once, 6, not the copied 4');
  const lanes = await sent(w, () => act(box(w), 'lanes-shape-open').click());
  assert.ok(lanes.length && args(lanes, 'cap').length === 0, `a click in Lanes sends no copied Cards at once, confirmed before: ${JSON.stringify(lanes)}`);
  await walk(w, 'Testing & checks');
  // Bug: the box showed the copied Off with 1 card and Next sent teststep=solo alone, which the engine refuses while
  // Only the Test step runs tests, confirmed On before, stays on (solobad in conveyor/lib/control.sh).
  assert.equal(pressed(w, 'teststep-solo'), 'false', 'The Test step does not show the copied Off with 1 card, refused with Only the Test step runs tests on');
  const next = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.ok(!rulesArgs(next).includes('teststep=solo') && !rulesArgs(next).includes('teststeponly=off'),
    `Next sends neither the refused teststep=solo nor a change of the confirmed Only the Test step runs tests: ${JSON.stringify(next)}`);
});

// Bug: with the copied lanes and lending the same as this project's, Keep as shown on Lanes sent nothing and set
// Cards at once with it (onbSet), so the step was confirmed at this project's cap 2 while Lanes showed the copied 4.
// With no list of lanes sent after it, the cap goes with keep: the host refuses it if a lane saved since the snapshot
// has kinds it would cut.
test('v2 Setup: Copy from a project: Keep as shown on Lanes sends the copied Cards at once', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost');
  Object.assign(d.panels.rules.data.control, { cap: 2, lanes: [['issue'], ['test']], laneLend: true });
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  await walk(w, 'Belt & lanes');
  const keep = await sent(w, () => act(box(w), 'onboard-keep-lanes').click());
  assert.deepEqual(args(keep, 'cap'), [['4', 'keep']], `Keep as shown on Lanes sets Cards at once to the copied 4, with keep: ${JSON.stringify(keep)}`);
  assert.equal(args(keep, 'lanes').length, 0, `and sends no lanes, the same here: ${JSON.stringify(keep)}`);
});

// Bug: with [[],[],["test"]] and lending off in both projects, at cap 3 here and cap 2 in widgetshop, GitHub issues
// given to Card 1 sent widgetshop's `cap 2` first, which cut Card 3, and the edit, the same on Card 3 before and after,
// did not put it back. A copied Cards at once that cuts a lane with kinds is not sent: Lanes is drawn at the 3 in force.
test('v2 Setup: Copy from a project at a lower Cards at once keeps Card 3\'s Test fixes through a Lanes edit', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost', { cap: 2, lanes: [[], [], ['test']], laneLend: false });
  Object.assign(d.panels.rules.data.control, { cap: 3, lanes: [[], [], ['test']], laneLend: false });
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  await walk(w, 'Belt & lanes');
  const input = 'cap 3 here, cap 2 in widgetshop, [[],[],["test"]] in both, GitHub issues on Card 1';
  assert.equal(box(w).querySelectorAll('.rules-row[data-rule="lanes"] .lanes-lane').length, 3, `Lanes (${input}) shows the three lanes in force`);
  act(box(w), 'lanes-kind-issue').click();
  const posts = await sent(w, () => act(box(w), 'lane-1').click());
  assert.deepEqual(posts.filter((p) => p.action === 'cap' || p.action === 'lanes').map((p) => [p.action, p.args]), [['lanes', ['edit', JSON.stringify([['issue'], null, null])]]],
    `Lanes (${input}) sends no cap and Card 1 alone: ${JSON.stringify(posts)}`);
});

// Bug: with Skip the Test step on here and widgetshop holding Only the Test step runs tests on and Skip the Test step
// off (a pair the engine takes), Next on Limits sent teststeponly=on before testskip=off, and the engine refused the
// first (testskip=on with teststeponly=on): the setup stopped at Limits. The rule that turns off goes first.
test('v2 Setup: Copy from a project sends Skip the Test step off before Only the Test step runs tests on', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost'), r = d.panels.rules.data;
  Object.assign(r.control.rules, { testskip: true, teststeponly: false });
  Object.assign(r.others.widgetshop.control.rules, { teststep: 'on', teststeponly: true, testskip: false });
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  const lim = rulesArgs((await walk(w, 'What needs your yes'))['Testing & checks']);
  assert.ok(lim.indexOf('testskip=off') !== -1 && lim.indexOf('testskip=off') < lim.indexOf('teststeponly=on'),
    `Skip the Test step goes off before Only the Test step runs tests goes on: ${JSON.stringify(lim)}`);
});

// Bug: the same pair, but Keep this value on Only the Test step runs tests: it sent teststeponly=on with no copied
// testskip=off before it (onbLead led only The Test step's solo), and the engine refused it, so Set up stopped there.
test('v2 Setup: Copy from a project: Keep as shown on Only the Test step runs tests sends Skip the Test step off first', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost'), r = d.panels.rules.data;
  Object.assign(r.control.rules, { testskip: true, teststeponly: false });
  Object.assign(r.others.widgetshop.control.rules, { teststep: 'on', teststeponly: true, testskip: false });
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  await walk(w, 'Testing & checks');
  const keep = await sent(w, () => act(box(w), 'onboard-keep-teststeponly').click());
  assert.deepEqual(args(keep, 'rules'), [['testskip=off'], ['teststeponly=on']],
    `Keep as shown sends the copied Skip the Test step off, then Only the Test step runs tests on: ${JSON.stringify(keep)}`);
});

// Bug (review E9): with Only the Test step runs tests confirmed On before, a Review of new rules copied Skip the Test
// step On from widgetshop, and Next sent testskip=on alone, which the engine refuses (testskip=on with
// teststeponly=on), so Setup stopped at Limits. onbCopy kept back only a copied solo.
test('v2 Setup: Copy from a project in a Review offers no Skip the Test step On refused by a rule confirmed before', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost'), r = d.panels.rules.data;
  Object.assign(r.control.rules, { teststep: 'on', teststeponly: true, testskip: false });
  r.control.onboarded = { at: '2026-11-01T00:00:00Z', rules: ['teststeponly'] };
  Object.assign(r.others.widgetshop.control.rules, { teststep: 'on', teststeponly: false, testskip: true });
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  await walk(w, 'Testing & checks');
  assert.equal(pressed(w, 'testskip-step-off'), 'false', 'Run the Test step does not show the copied Off (Skip the Test step on), refused with Only the Test step runs tests on');
  const next = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.ok(!rulesArgs(next).includes('testskip=on') && !rulesArgs(next).includes('teststeponly=off'),
    `Next sends neither the refused testskip=on nor a change of the confirmed Only the Test step runs tests: ${JSON.stringify(next)}`);
});

// Bug (review E1): widgetshop holds Skip the Test step and Only the Test step runs tests both on (saved by an older
// engine), and both are off here. Both rows showed the copied On, Next on Limits saved teststeponly=on first, then the
// engine refused testskip=on and Setup stayed on Limits. Neither of the refused pair is offered.
test('v2 Setup: Copy from a project offers neither of a copied pair the engine refuses', async () => {
  const w = v2({ query: RULES_SAMPLE });
  const d = snap('buildhost'), r = d.panels.rules.data;
  Object.assign(r.control.rules, { teststep: 'on', testskip: false, teststeponly: false });
  Object.assign(r.others.widgetshop.control.rules, { teststep: 'on', testskip: true, teststeponly: true });
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  copy(w);
  await walk(w, 'Testing & checks');
  assert.equal(pressed(w, 'testskip-step-off'), 'false', 'Run the Test step does not show the copied Off (Skip the Test step on), refused with the copied Only the Test step runs tests On');
  assert.equal(pressed(w, 'teststeponly-on'), 'false', 'Only the Test step runs tests does not show the copied On, refused with the copied Skip the Test step On');
  const next = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.ok(!rulesArgs(next).includes('testskip=on') && !rulesArgs(next).includes('teststeponly=on'),
    `Next sends neither half of the refused pair: ${JSON.stringify(next)}`);
});
