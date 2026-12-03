// SPDX-License-Identifier: Apache-2.0
// The setup of a repository not yet onboarded (issue 250): drawn in the Rules tab's page above its panels, in steps
// (the Rules groups), that asks every project rule and shows on each Board load until Finish writes `onboarded` to the control record.
// Where it is drawn, its focus moves and the mark of the Rules tab: dashboard-view.setup-b.test.mjs.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { clone, boot, deliver, next, settle, key, full, act, rulesP, record, pickProject, CONTROL, cases, rulesByPart } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const box = (w) => w.document.getElementById('onboard');
const shown = (w) => !!box(w) && !box(w).hidden;
const line = (w) => w.document.getElementById('onboard-line');
// A project set up before gets no box by itself: its line's Review opens it on the new rules.
const review = (w) => act(line(w), 'onboard-open').click();
const step = (w) => box(w).querySelector('[aria-current="step"]').textContent;
const asked = (w) => Array.from(box(w).querySelectorAll('.onboard-body .rules-row'), (r) => r.dataset.rule);
const nextB = (w) => act(box(w), 'onboard-next');
const count = (w) => box(w).querySelector('.onboard-count').textContent;
const isSet = (w, k) => box(w).querySelector(`[data-rule="${k}"]`).dataset.set;
const pressed = (w, a) => act(box(w), a).getAttribute('aria-pressed');
// The bodies fn sent. Bug it catches: a setup action went without setup: true, so the host could not refuse it for a
// rule confirmed before; and a Rules tab action (setup false) went with it. Each body is returned without the field.
const sent = async (w, fn, setup = true) => {
  fn(); await settle();
  return w.posts.splice(0).map((p) => {
    const { setup: s, ...b } = p.body;
    assert.equal(s, setup ? true : undefined, `setup of ${JSON.stringify(p.body)}`);
    return b;
  });
};
const pick = (w, a, value) => { const s = act(box(w), a); s.value = value; s.dispatchEvent(new w.Event('change', { bubbles: true })); };
// A project whose engine knows onboarding (its record has the key), with push, visible, the accounts, Land as and
// Test before a push known too: 16 rules (ALL), Lanes the one with no default. The pack lands as one pull request.
// part: the Rules part's own fields over the fixture's.
function snap(onboarded = null, over = {}, part = {}) {
  const d = full(), c = d.panels.rules.data.control;
  d.panels.rules.data.control = { ...c, rules: { ...c.rules, push: false, visible: false }, landAs: null, account: null, reviewAccount: null, pushCheck: null, onboarded, ...over };
  Object.assign(d.panels.rules.data, { repoUrl: 'https://github.com/example/sample-project', packLandAs: 'pr', pushCheck: true }, part);
  return d;
}
// In the steps' order, as Finish sends them.
const ALL = ['build', 'never', 'dep-guard', 'start', 'builder', 'reviewer', 'judge', 'account', 'review-account', 'cap', 'lanes', 'visible', 'push', 'land-as', 'push-check', 'guard'];
const STEPS = ['1. Queue & intake', '2. Models & AI', '3. Belt & lanes', '4. Landing & push', '5. Spend & limits'];

// What a page keeps for the next visit: localStorage, sessionStorage and cookies.
const kept = (w) => JSON.stringify([w.localStorage, w.sessionStorage].map((st) => Array.from({ length: st.length }, (_, i) => [st.key(i), st.getItem(st.key(i))]).sort())
  .concat(w.document.cookie));
const leavesNothing = (w, fn, what) => { const before = kept(w); fn(); assert.equal(kept(w), before, `${what} keeps nothing for the next visit`); };

// Bug: a new repository's rules were left at whatever the defaults were, and nobody was asked. The setup shows on the
// Rules tab, Later shuts it for this visit only, and the line at the top stays to open it again.
// Bug: Later kept the setup shut on the next Board load too. Each load is a new page, so Later must leave nothing in
// what a page keeps for its next visit.
// The title names owner/repo from the repository's address, with no issue to read it from.
test('Setup: a project with no onboarded shows the setup; Later closes it for this visit only', () => {
  const w = boot({ tab: 'rules' });
  const none = (d) => ({ queue: [], held: [], open: { ...d.panels.rules.data.open, issues: [], held: [] } });
  deliver(w, snap(null, {}, none(full())));
  assert.ok(shown(w), 'the setup shows on the Rules tab');
  assert.equal(box(w).querySelector('.onboard-title').textContent, 'Set up Conveyor for example/sample-project');
  assert.deepEqual(Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent), STEPS);
  assert.equal(step(w), '1. Queue & intake');
  assert.deepEqual(asked(w), ['build', 'never', 'dep-guard', 'start']);
  // Bug (#2535): the setup's steps had no part headings, unlike the Rules tab's groups: each part asked has its own.
  // Bug (#2535 review): the check read the headings only, so a rule drawn under another part's heading passed.
  assert.deepEqual(rulesByPart(box(w).querySelector('.onboard-body'), 'h5.rules-group-name'), [['Issue filtering', ['build', 'never', 'dep-guard']], ['Where new issues start', ['start']]]);
  assert.equal(count(w), '0 of 16 rules set');
  leavesNothing(w, () => act(box(w), 'onboard-later').click(), 'Later');
  assert.ok(!shown(w), 'Later closes it');
  next(w, snap());
  assert.ok(!shown(w), 'a new snapshot in the same visit keeps it closed');
  assert.equal(line(w).hidden, false, 'the line stays on Rules while not onboarded');
  assert.match(line(w).textContent, /Conveyor is not set up for this repository yet/);
  act(line(w), 'onboard-open').click();
  assert.ok(shown(w), 'Set up opens it again');
});

// Bug guarded: a rule counted as set with nothing saved (a check that sent nothing, a refusal), a preselected choice
// sent nothing, a value in force that is not the default showed as preselected, and a choice made by keyboard left
// the focus outside the setup. Each choice is the Rules tab's command (P0_OFF, which the Rules tab's own case below
// checks the tab sends).
const stepSnap = () => snap(null, { rules: { ...CONTROL.rules, push: true, visible: false } });
const P0_OFF = [{ action: 'rules', args: ['P0=off'], repo: 'sample' }];
test('Setup: a rule is set only once saved; a preselected default sends it; each choice sends the Rules tab\'s command', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, stepSnap());
  // Bug: clicking the selected P0 turned it off, though a click on the selected choice keeps the default.
  assert.deepEqual(await sent(w, () => act(box(w), 'rule-P0').click()), [{ action: 'rules', args: ['P0=on', 'P1=on', 'P2=on', 'P3=on', 'followups=on'], repo: 'sample' }],
    'the selected P0 keeps the Build default');
  assert.equal(count(w), '1 of 16 rules set');
  assert.equal(pressed(w, 'rule-P0'), 'true');
  assert.deepEqual(await sent(w, () => act(box(w), 'rule-P0').click()), P0_OFF, 'once set, P0 off is the command the Rules tab sends');
  // Add with an empty field sends nothing: Never build is not set.
  assert.deepEqual(await sent(w, () => act(box(w), 'area-off').click()), []);
  assert.equal(isSet(w, 'never'), 'false', 'a check that sent nothing does not set the rule');
  // A change the host refuses does not set it either.
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('refused') };
  const chip = act(box(w), 'onboard-default-never');
  assert.equal(chip.textContent, 'default: none');
  assert.deepEqual(await sent(w, () => chip.click()), [{ action: 'rules', args: ['area:infra=on'], repo: 'sample' }]);
  assert.equal(isSet(w, 'never'), 'false', 'a refused change does not set the rule');
  w.reply = null;
  await sent(w, () => act(box(w), 'onboard-default-never').click());
  // A preselected choice sends its command and sets the rule.
  assert.equal(pressed(w, 'start-queue'), 'true');
  assert.deepEqual(await sent(w, () => act(box(w), 'start-queue').click()), [{ action: 'start', args: ['queue'], repo: 'sample' }]);
  assert.equal(isSet(w, 'start'), 'true');
  // Bug guarded (issue 1799): the pick-list fix must not stop the redraw of a toggle click. A click on the toggle
  // already selected sends nothing, so only the body's click redraw puts a new button in its place.
  const queue = act(box(w), 'start-queue');
  assert.deepEqual(await sent(w, () => queue.click()), [], 'a second click on start-queue sends nothing');
  assert.notEqual(act(box(w), 'start-queue'), queue, 'a click on the toggle start-queue draws the box again');
  assert.equal(act(box(w), 'onboard-default-dep-guard').textContent, 'default: On');
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-default-dep-guard').click()), [{ action: 'dep-guard', args: ['on'], repo: 'sample' }]);
  assert.equal(nextB(w).disabled, false);
  nextB(w).click();
  assert.equal(step(w), '2. Models & AI');
  // Next on Models & AI and Belt & lanes sets their 7 rules to their defaults.
  for (const at of ['3. Belt & lanes', '4. Landing & push']) { await sent(w, () => nextB(w).click()); assert.equal(step(w), at); }
  assert.deepEqual(asked(w), ['visible', 'push', 'land-as', 'push-check']);
  // Bug: Land as and Test before a push, rules added after the setup was first built, went unasked. Their default is
  // the pack's value (here one pull request), and the preselected choice sends it: `land-as default`, so the record
  // follows the pack's push.landAs.
  assert.equal(act(box(w), 'onboard-default-land-as').textContent, 'default: Pull request');
  assert.equal(pressed(w, 'land-as-pr'), 'true');
  assert.deepEqual(await sent(w, () => act(box(w), 'land-as-pr').click()), [{ action: 'land-as', args: ['default'], repo: 'sample' }]);
  assert.equal(isSet(w, 'land-as'), 'true');
  assert.deepEqual(await sent(w, () => act(box(w), 'push-check-off').click()), [{ action: 'push-check', args: ['off'], repo: 'sample' }]);
  // Push is on in the record, which names no rule confirmed: the setup shows the On the record holds, not the default
  // Off (#1968: a setup does not replace a setting the record holds).
  assert.equal(pressed(w, 'push-off'), 'false');
  assert.equal(pressed(w, 'push-on'), 'true');
  // By keyboard: the focus stays in the setup while the change is out, and comes back to the control after it.
  act(box(w), 'push-off').focus();
  act(box(w), 'push-off').click();
  assert.ok(box(w).contains(w.document.activeElement), 'the focus is in the setup while the change is out');
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'rules', args: ['push=off'], repo: 'sample', setup: true }]);
  assert.equal(w.document.activeElement.dataset.act, 'push-off', 'the focus comes back to the control');
  assert.equal(count(w), '14 of 16 rules set');
});

// Bug (issue 402): Next stayed disabled until every rule of the step was set, so a user who took the defaults of Build
// and Never build without clicking them could not go on. Next is on, sends the default of each rule not set yet
// (three of the step's four here, so a Next that set only the first would fail), as its "default:" button does, counts
// them as set and shows the next step. Never build keeps the area:infra the record holds (#1968): it sends nothing.
test('Setup: Next with Build and Never build unset writes both defaults and shows step 2', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, stepSnap());
  assert.equal(isSet(w, 'build'), 'false');
  assert.equal(isSet(w, 'never'), 'false');
  assert.equal(nextB(w).disabled, false, 'Next is on with Build and Never build unset');
  assert.deepEqual(await sent(w, () => nextB(w).click()), [{ action: 'rules', args: ['P0=on', 'P1=on', 'P2=on', 'P3=on', 'followups=on'], repo: 'sample' },
    { action: 'dep-guard', args: ['on'], repo: 'sample' },
    { action: 'start', args: ['queue'], repo: 'sample' }],
    'the defaults of each, as their default: buttons send them, Your issues start in last as it starts work');
  assert.equal(step(w), '2. Models & AI');
  assert.equal(count(w), '4 of 16 rules set');
});

// Bug (issue 402): Finish stayed disabled with a rule of the last step unset. It writes that rule's default, then
// onboarded, and the dialog closes.
test('Setup: Finish with a rule unset writes its default and closes the dialog', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'visible') }));
  review(w);
  assert.equal(nextB(w).textContent, 'Finish');
  assert.equal(nextB(w).disabled, false, 'Finish is on with Visible changes unset');
  const done = record({ rules: { ...CONTROL.rules, push: false, visible: false }, onboarded: { at: '2026-11-09T17:00:00.000Z', rules: ALL } });
  // The host's answer to onboarded is the record that says so; the default before it is answered as sent.
  Object.defineProperty(w, 'reply', { configurable: true, get: () => (w.posts.at(-1).body.action === 'onboarded' ? done : null) });
  assert.deepEqual(await sent(w, () => nextB(w).click()), [{ action: 'rules', args: ['visible=off'], repo: 'sample' },
    { action: 'onboarded', args: ALL.filter((k) => k !== 'visible').concat(['visible']), repo: 'sample' }]);
  await settle();
  assert.ok(!shown(w), 'the dialog closes');
});

// Bug guarded: the setup's P0 off differed from the Rules tab's. The case above compares the setup's to P0_OFF;
// this one proves P0_OFF is what the Rules tab sends on the same snapshot, the setup shut with Later.
test('Setup: the Rules tab sends P0_OFF for P0 on the setup\'s snapshot', async () => {
  const tab = boot({ tab: 'rules' });
  deliver(tab, stepSnap());
  act(box(tab), 'onboard-later').click();
  assert.deepEqual(await sent(tab, () => act(rulesP(tab), 'rule-P0').click(), false), P0_OFF);
});

// Bug guarded: the setup reopened for ever, or not when the engine added a rule; a model picked stayed a draft until
// Save; the Judge's default left its always-accepted kinds in force. Finish writes onboarded with every rule's key;
// the setup and the line go (the case after it proves a later load does not open it).
test('Setup: Finish writes onboarded and the setup stops opening', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap(null, { guard: 98, judgeAlways: ['security'] }, { cap: null }));
  for (let i = 0; i < STEPS.length; i += 1) {
    for (const k of asked(w)) {
      if (k === 'judge-always') continue;  // part of the Judge's rule, set with it (the case after this one)
      if (k === 'builder') {
        // A model picked is saved at once, with no Save.
        pick(w, 'builder-cli', 'codex');
        await settle();
        assert.deepEqual(w.posts.splice(0), [], 'a CLI with no model picked sends nothing');
        assert.equal(isSet(w, 'builder'), 'false');
        assert.deepEqual(await sent(w, () => pick(w, 'builder-model', 'gpt-6-astra')), [{ action: 'model', args: ['codex', 'gpt-6-astra'], repo: 'sample' }]);
        assert.equal(isSet(w, 'builder'), 'true');
        continue;
      }
      if (k === 'reviewer') {
        // Bug: Codex, then Default before a model was picked, came back to the role in force: no command, not set.
        pick(w, 'reviewer-cli', 'codex');
        await settle();
        assert.deepEqual(await sent(w, () => pick(w, 'reviewer-cli', '')), [{ action: 'reviewer', args: ['default'], repo: 'sample' }]);
        assert.equal(isSet(w, 'reviewer'), 'true');
        continue;
      }
      if (k === 'cap') {
        // Bug: with no cap in the snapshot, both steps were off ('–') until the default was saved first.
        const up = act(box(w), 'cards at once-up');
        assert.equal(up.previousSibling.textContent, '6', 'the default cap, control-defaults.json\'s');
        assert.equal(act(box(w), 'onboard-default-cap').textContent, 'default: 6');
        assert.deepEqual(await sent(w, () => up.click()), [{ action: 'cap', args: ['7'], repo: 'sample' }]);
        continue;
      }
      // Lanes has no default here: kept as shown, it sends nothing.
      if (k === 'lanes') { assert.deepEqual(await sent(w, () => act(box(w), 'onboard-keep-lanes').click()), []); continue; }
      const posts = await sent(w, () => act(box(w), `onboard-default-${k}`).click());
      if (k === 'judge') {
        assert.deepEqual(posts.map((p) => [p.action, p.args]), [['judge', ['on']], ['judge', ['default']], ['judge', ['always']]],
          'the Judge default is on, on its default model, accepting no kind always');
      }
    }
    if (i < STEPS.length - 1) { assert.equal(nextB(w).textContent, 'Next'); nextB(w).click(); }
  }
  assert.equal(step(w), STEPS.at(-1));
  assert.equal(count(w), '16 of 16 rules set');
  assert.equal(nextB(w).textContent, 'Finish');
  const on = { at: '2026-11-09T17:00:00.000Z', rules: ALL };
  w.reply = record({ rules: { ...CONTROL.rules, push: false, visible: false }, onboarded: on });
  assert.deepEqual(await sent(w, () => nextB(w).click()), [{ action: 'onboarded', args: ALL, repo: 'sample' }]);
  await settle();
  assert.ok(!shown(w), 'the setup closes');
  assert.equal(line(w).hidden, true, 'the line goes');
});

// Bug guarded: the Models step drew the Judge without the kinds it always accepts, once their row was apart from the
// Judge's on the Rules tab, so the setup could not set them. Their row comes with the Judge, not as a rule to confirm.
// Bug guarded: Add set only the Always accept row, so Next still sent the Judge's defaults, `judge always` with no
// kind among them, and cleared the kinds just added. Add sets the Judge's rule.
test('Setup: the Judge step shows Always accept; Add sends the kinds and sets the Judge, so Next keeps them', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'judge') }));
  review(w);
  assert.deepEqual(asked(w), ['judge', 'judge-always']);
  assert.equal(count(w), '0 of 1 rules set', 'Always accept is not a rule of its own to confirm');
  const kind = act(box(w), 'judge-kind');
  kind.value = 'security';
  kind.dispatchEvent(new w.Event('input'));
  w.reply = record({ judgeAlways: ['security'], onboarded: { at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'judge') } });
  assert.deepEqual(await sent(w, () => act(box(w), 'judge-kind-add').click()), [{ action: 'judge', args: ['always', 'security'], repo: 'sample' }]);
  assert.equal(count(w), '1 of 1 rules set', 'Add set the Judge');
  assert.deepEqual(await sent(w, () => nextB(w).click()), [{ action: 'onboarded', args: ALL.filter((k) => k !== 'judge').concat('judge'), repo: 'sample' }],
    'Finish sends no Judge default over the kinds');
});

// Bug guarded: a click on a pressed rare-case level of the Judge not yet set was taken as "the default": it sent
// the Judge's defaults (on, its default model, no always-accept kinds) and left the level set. It takes the level out.
test('Setup: a click on a pressed rare-case level of an unset Judge takes it out and sends no Judge default', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'judge') }, { judgeRare: ['P3'], judgeAlways: ['security'] }));
  review(w);
  assert.equal(pressed(w, 'judge-rare-P3'), 'true');
  assert.deepEqual(await sent(w, () => act(box(w), 'judge-rare-P3').click()), [{ action: 'judge', args: ['rare', 'none'], repo: 'sample' }],
    'clicking the pressed P3 of an unset Judge sends judge rare none, not the Judge defaults');
});

// Bug guarded: the setup's copy of a rule and the Rules tab's own gave their pick lists one id (rules-kinds), and a
// field takes the first list in the page with its id: with the saved Judge always accepting security, the setup's
// default Judge offers security, so the tab's field offered it too, though its own list leaves it out.
test('Setup: the setup\'s and the Rules tab\'s Always accept fields each offer their own list of kinds', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'judge') }, { judgeAlways: ['security'] }));
  review(w);
  const offers = (f) => Array.from(w.document.getElementById(f.getAttribute('list'))?.querySelectorAll('option') || [], (o) => o.value);
  const fields = Array.from(w.document.querySelectorAll('[data-act="judge-kind"]'));
  const inBox = fields.find((f) => box(w).contains(f)), onTab = fields.find((f) => !box(w).contains(f));
  assert.ok(inBox && onTab, 'both the setup and the Rules tab draw the Always accept field');
  assert.ok(offers(inBox).includes('security'), `the setup's default Judge offers security: ${offers(inBox)}`);
  assert.ok(!offers(onTab).includes('security'), `the Rules tab's Judge, which always accepts security, does not offer it: ${offers(onTab)}`);
});

// Bug guarded: the setup reopened on every load after Finish.
test('Setup: an onboarded project does not open the setup on a Board load', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-09T17:00:00.000Z', rules: ALL }));
  assert.ok(!shown(w), 'an onboarded project does not open it');
  assert.equal(line(w).hidden, true);
});

// Bug guarded: a rule the engine added later went unasked, or every rule was asked again, or (the owner, 2026-11-28)
// the box popped up on each visit of a project set up before. Such a record shows a line naming the new rule, no box;
// Review opens the box at that rule's step alone.
test('Setup: a record whose onboarded.rules lacks one rule shows a Review line, and Review opens only that rule\'s step', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'visible') }));
  assert.ok(!shown(w), 'a project set up before gets no box by itself');
  assert.equal(line(w).hidden, false);
  assert.match(line(w).textContent, /1 new rule to review\./);
  assert.equal(act(line(w), 'onboard-open').textContent, 'Review');
  // A screen reader reads the label, not the text: without its update the Review button is announced as Set up.
  assert.equal(act(line(w), 'onboard-open').getAttribute('aria-label'), 'Review the new rules',
    'the Review button of a record lacking the visible rule is named for Review');
  review(w);
  assert.ok(shown(w));
  assert.match(box(w).querySelector('.onboard-title').textContent, /^New rules for /);
  assert.deepEqual(Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent), ['1. Landing & push']);
  assert.deepEqual(asked(w), ['visible']);
  assert.equal(count(w), '0 of 1 rules set');
  assert.equal(nextB(w).textContent, 'Finish');
  assert.deepEqual(await sent(w, () => act(box(w), 'visible-on').click()), [{ action: 'rules', args: ['visible=on'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => nextB(w).click()), [{ action: 'onboarded', args: ALL.filter((k) => k !== 'visible').concat(['visible']), repo: 'sample' }],
    'the rules confirmed before are kept');
});

// Bug guarded (#1790): the setup box never asked Flaky-test issues start held, so a project's setup left it unset;
// or its default sent the rule on. A record with rules.flakyheld, all else confirmed, asks it in Queue & intake,
// at Off.
test('Setup: a record with rules.flakyheld asks Flaky-test issues start held, its default Off', async () => {
  const w = boot({ tab: 'rules' });
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ALL });
  d.panels.rules.data.control.rules.flakyheld = false;
  deliver(w, d);
  review(w);
  assert.ok(shown(w), 'Review opens the setup on the rule not yet confirmed');
  assert.deepEqual(Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent), ['1. Queue & intake']);
  assert.deepEqual(asked(w), ['flakyheld']);
  // Bug it catches too: the row showed On while its default button sent Off, so the owner confirmed a value not shown.
  assert.deepEqual([pressed(w, 'noissue-flaky-on'), pressed(w, 'noissue-flaky-off')], ['false', 'true'], 'before a choice, the switch shows Off');
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-default-flakyheld').click()), [{ action: 'rules', args: ['flakyheld=off'], repo: 'sample' }]);
});

// Bug: rules.docsweeps was in NOT_ASKED, so neither a new project's setup nor a project set up before it asked it. A
// record with rules.docsweeps, onboarded with every other rule, is asked it in Automation & Foreman, at Off.
test('Setup: a record with rules.docsweeps not in onboarded.rules asks Automatic docs sweeps in Automation & Foreman, its default Off', async () => {
  const w = boot({ tab: 'rules' });
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ALL });
  d.panels.rules.data.control.rules.docsweeps = false;
  deliver(w, d);
  assert.match(line(w).textContent, /1 new rule to review\./, 'the line counts docsweeps as a new rule');
  review(w);
  assert.ok(shown(w), 'Review opens the setup on the rule not yet confirmed');
  assert.deepEqual(Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent), ['1. Automation & Foreman']);
  assert.deepEqual(asked(w), ['docsweeps']);
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-default-docsweeps').click()), [{ action: 'rules', args: ['docsweeps=off'], repo: 'sample' }]);
});

// Bug guarded: a project on an engine with no onboarding was asked to set up, and its Finish had nowhere to go.
test('Setup: a record with no onboarded key is never asked', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, full());
  assert.ok(!shown(w) && (!line(w) || line(w).hidden), 'a record with no onboarded key (an older engine) is never asked');
});

// Bug guarded: after another project was picked under Show, with no new snapshot, Set up still sent to
// the project picked before.
test('Setup: a project picked under Show is the one Set up sends to', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = snap();
  const other = { ...clone(d.panels.rules.data), repo: 'widgetshop', repoUrl: 'https://github.com/example/WidgetShop' };
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  act(box(w), 'onboard-later').click();
  pickProject(w, 'widgetshop');
  act(line(w), 'onboard-open').click();
  assert.ok(shown(w));
  assert.equal(box(w).querySelector('.onboard-title').textContent, 'Set up Conveyor for example/WidgetShop');
  nextB(w).click();  // past Step 0 (sample is a project to start from) to the first step
  assert.deepEqual(await sent(w, () => act(box(w), 'rule-P0').click()), [{ action: 'rules', args: ['P0=on', 'P1=on', 'P2=on', 'P3=on', 'followups=on'], repo: 'widgetshop' }]);
});

// Bug guarded (issue 1430): Show at All projects clears ?project= and keeps ?repo=, so on a reload the setup of the
// project left in ?repo= opened over the Rules tab's project choice, though no project is in view. Also: a switch to
// the Rules tab (key 3) from another tab drew the setup over the choice.
test('Setup: with every project shown, the setup of the project left in ?repo= does not open over the project choice', () => {
  const w = boot({ query: '?tab=belt3d&repo=widgetshop' });
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ALL });
  const other = { ...clone(d.panels.rules.data), repo: 'widgetshop', repoUrl: 'https://github.com/example/WidgetShop' };
  other.control = { ...other.control, onboarded: null };
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  assert.ok(!shown(w), 'on 3D View no setup is drawn');
  key(w, w.document.activeElement, '3');
  // Each panel of one project has the choice (issue 2641): the projects it names, once each.
  assert.deepEqual([...new Set(Array.from(w.document.querySelectorAll('#grid [data-act="pick-project"]'), (b) => b.dataset.project))], ['sample', 'widgetshop'], 'the Rules tab shows the project choice');
  assert.ok(!shown(w), 'no setup opens over the choice');
  pickProject(w, 'widgetshop');
  assert.ok(shown(w), 'picked, widgetshop\'s setup opens');
});

// Bug guarded: a save from the setup whose reply came after a switch to the project choice (Show at All projects)
// drew the tab again, and that draw opened the setup over the project choice.
test('Setup: a reply to a setup save after a switch to the project choice does not open the box over it', async () => {
  const w = boot({ query: '?tab=rules&project=widgetshop' });
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ALL });
  const other = { ...clone(d.panels.rules.data), repo: 'widgetshop', repoUrl: 'https://github.com/example/WidgetShop' };
  other.control = { ...other.control, onboarded: null };
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  assert.ok(shown(w), 'with Show at widgetshop, its setup shows');
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  nextB(w).click();  // past Step 0 (sample is a project to start from) to the first step
  act(box(w), 'rule-P0').click();
  pickProject(w, '');
  assert.ok(w.document.querySelector('#grid [data-act="pick-project"]'), 'Show at All projects: the Rules tab shows the project choice');
  assert.ok(!shown(w), 'the switch to the project choice shuts the box');
  answer(record({ onboarded: null }));
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body.repo), ['widgetshop'], 'the save was sent for widgetshop');
  assert.ok(!shown(w), 'the reply to the save does not open the box over the project choice');
});

// Bug guarded: a switch to an onboarded project left the box of the one before open, its controls sending to the
// project now shown.
test('Setup: a switch to an onboarded project shuts the box of the one before', async () => {
  const w = boot({ query: '?tab=rules&project=sample' });
  const d = snap();
  const other = { ...clone(d.panels.rules.data), repo: 'widgetshop', repoUrl: 'https://github.com/example/WidgetShop' };
  other.control = { ...other.control, onboarded: { at: '2026-11-01T00:00:00Z', rules: ALL } };
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  assert.ok(shown(w), 'the box opens for sample');
  pickProject(w, 'widgetshop');
  assert.ok(!shown(w), 'the box of sample is shut once widgetshop shows');
  assert.equal(line(w).hidden, true);
});

// Bug (issue 1799): a mouse click on a pick list redrew the box, which put a new <select> in place of the one clicked,
// and the list that had opened on it closed at once. A click on a <select> (or its <option>) keeps that element.
test('Setup: a click on a pick list keeps it in place', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: ALL.filter((k) => k !== 'builder' && k !== 'judge') }));
  review(w);
  const cli = act(box(w), 'builder-cli');
  assert.equal(cli.tagName, 'SELECT');
  cli.dispatchEvent(new w.MouseEvent('click', { bubbles: true }));
  assert.equal(act(box(w), 'builder-cli'), cli, 'a click on the <select> builder-cli leaves that same element');
  cli.querySelector('option').dispatchEvent(new w.MouseEvent('click', { bubbles: true }));
  assert.equal(act(box(w), 'builder-cli'), cli, 'a click on an <option> of builder-cli leaves the <select> in place');
});
