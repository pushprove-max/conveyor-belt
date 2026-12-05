// SPDX-License-Identifier: Apache-2.0
// The Setup box on Control Tower v2's Rules destination (index.html) changes only the rules it asks (#1968): a Review of
// new rules, with or without a project or a preset to start from, sends no change to a rule the record confirmed
// before, each action goes with setup: true, the host's refusal shows, and a record that names no rule confirmed while
// it holds settings keeps them. The steps and what each sends: dashboard-view.ct2-onboard.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, deliver, next, full, settle, act, rulesP, cases, startFrom } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
const box = (w) => w.document.getElementById('onboard');
const line = (w) => w.document.getElementById('onboard-line');
const AT = '2026-11-29T08:31:38Z';
const NEW = ['followupdepth', 'harmbatch'];
// The three rules the owner set, as the record holds them (the live case: Land as, Merge PR and Start changed).
const MINE = { landAs: 'pr', prMerge: 'button', start: 'queue' };
// sample on the build machine buildhost, its record control-defaults.json with MINE and onboarded over it, the pack's
// push.landAs main; widgetshop, on the same machine, with the other value of each of the three and of the two new
// rules; and the preset Other, which holds those values too.
function snap(onboarded) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), ...MINE, onboarded };
  const theirs = { ...clone(DEFAULTS), landAs: 'main', prMerge: 'release', start: 'held', startCollaborator: 'held', onboarded: { at: AT, rules: ['build'] } };
  Object.assign(theirs.rules, { followupdepth: 2, harmbatch: true });
  Object.assign(r, { repoUrl: 'https://github.com/example/sample-project', host: 'buildhost', pushCheck: true, packLandAs: 'main', packPrMerge: 'button',
    presets: { file: 'presets.json', unread: null, here: null, skipped: [],
      presets: [{ id: 'other', name: 'Other', from: null, version: 1, set: { landAs: 'main', prMerge: 'release', start: 'held', rules: { followupdepth: 2, harmbatch: true } } }] } });
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', control: theirs } };
  r.repos = ['sample', 'widgetshop'];
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  return d;
}
// Every rule the Rules tab draws for this record: the record that confirms each of them but NEW is set up but for NEW.
const ROWS = (() => {
  const w = v2({ query: '?tab=rules&project=sample' }), d = snap(null);
  delete d.panels.rules.data.control.onboarded;
  deliver(w, d);
  return Array.from(rulesP(w).querySelectorAll('.rules-row'), (r) => r.dataset.rule);
})();
const SETUP = { at: AT, rules: ROWS.filter((k) => !NEW.includes(k)) };
const open = (w) => act(line(w), 'onboard-open').click();
const from = startFrom;
// Next on each step, Finish on the last, until the setup shuts: the bodies sent.
async function finish(w) {
  for (let i = 0; i < 10 && !box(w).hidden; i += 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  assert.ok(box(w).hidden, 'Finish shut the setup');
  return w.posts.splice(0).map((p) => p.body);
}
// The bodies a Review of NEW sends, its values v (followupdepth, harmbatch), then onboarded with every rule.
const ONLY_NEW = (v) => [{ action: 'rules', args: [`followupdepth=${v[0]}`], repo: 'sample', setup: true },
  { action: 'rules', args: [`harmbatch=${v[1]}`], repo: 'sample', setup: true },
  { action: 'onboarded', args: SETUP.rules.concat(NEW), repo: 'sample', setup: true }];
// After the setup, the Rules tab still shows the three at the record's values.
function keeps(w, what) {
  for (const a of ['land-as-pr', 'pr-merge-button', 'start-queue']) {
    assert.equal(act(rulesP(w), a).getAttribute('aria-pressed'), 'true', `${what}: the Rules tab shows ${a} after Finish`);
  }
}

// Bug it catches: a Review of the two new rules sent changes of rules confirmed before (Land as, Merge PR, Start), or
// sent its actions without setup: true, so the host could not refuse them.
test('Setup asks: Review, then Finish, sends only the two new rules and onboarded, with setup: true', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(SETUP));
  open(w);
  assert.equal(box(w).querySelector('.onboard-count').textContent, '0 of 2 rules set');
  assert.deepEqual(await finish(w), ONLY_NEW([3, 'off']), 'Review then Finish, Land as pr, Merge PR button and Start queue confirmed');
  keeps(w, 'Review');
});

// Bug it catches: a project picked under Start from a preset or a project gave its values for rules the box does not ask.
test('Setup asks: Copy from another project gives values only for the two new rules', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(SETUP));
  open(w);
  from(w, 'widgetshop');
  assert.deepEqual(await finish(w), ONLY_NEW([2, 'on']), 'Review from widgetshop (Land as main, Merge PR release, Start held), then Finish');
  keeps(w, 'Review from widgetshop');
});

// Bug it catches: a preset gave its values for rules the box does not ask.
test('Setup asks: a preset gives values only for the two new rules', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(SETUP));
  open(w);
  from(w, 'preset:other');
  assert.deepEqual(await finish(w), ONLY_NEW([2, 'on']), 'Review from the preset Other (Land as main, Merge PR release, Start held), then Finish');
  keeps(w, 'Review from the preset Other');
});

// The live record's onboarded.rules as its Finish wrote them, in order (the engine then kept the list sent, as sent):
// names the Rules tab no longer draws (wholeSuite, split-donewhen) come from the record read at Finish, and the two new
// rules are last. Finish sends the record's list less the rules the box asks, then the rules it asks.
const LIVE = ['build', 'never', 'land-as', 'push', 'push-check', 'dep-guard', 'start', 'wholeSuite', 'builder', 'reviewer',
  'judge', 'account', 'review-account', 'cap', 'guard', 'visible', 'split', 'split-donewhen', 'split-files', 'split-areas',
  'split-chars', 'pick', 'healsdays', 'pr-merge', 'pushbatch', 'lint', 'serena', 'lanes', 'atonce', 'suite-mode', 'suite',
  'failfast', 'teststep', 'teststeponly', 'testskip', 'cardusd', 'issueusd', 'standing-asked-fix', 'standing-review-followup',
  'standing-release-check', 'standing-fixed-block', 'standing-review-retry', 'testissues', 'foremanissues',
  'followupissues', 'releaseissues', 'splitissues', 'flakyheld', 'start-collaborator', 'docsweeps', 'followupdepth', 'harmbatch'];
const inLive = (ks) => ks.filter((k) => LIVE.includes(k));

// Bug it catches: the live case's setup was taken for a Review that changed Land as and Start. A Review on the live
// record's list, the two new rules not yet confirmed, sends no Land as, Merge PR or Start, and its Finish writes the
// live record's list in its order. Rows the record predates count as confirmed, so the box asks only the two.
test('Setup asks: a Review on the live record\'s list sends none of the three and writes that list in its order', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap({ at: AT, rules: LIVE.filter((k) => !NEW.includes(k)).concat(ROWS.filter((k) => !LIVE.includes(k))) }));
  open(w);
  assert.equal(box(w).querySelector('.onboard-count').textContent, '0 of 2 rules set');
  const sends = await finish(w);
  assert.deepEqual(sends.filter((b) => ['land-as', 'pr-merge', 'start'].includes(b.action)), [], `Review on the live list sent: ${JSON.stringify(sends)}`);
  assert.deepEqual(inLive(sends.find((b) => b.action === 'onboarded').args), LIVE, 'Finish writes the live record\'s list in its order');
});

// Bug it catches: the live record was taken for the Finish of a box opened on every rule (the path of the next test).
// Such a box's Finish writes the rules in the Rules tab's order, Push on landing before Send landed cards to, which the live record
// does not have: the box that wrote it asked only the two new rules.
test('Setup asks: a box opened on every rule writes onboarded in another order than the live record', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap({ at: AT, rules: [] }));
  assert.ok(!box(w).hidden, 'a record that confirms no rule opens the setup');
  const ob = inLive((await finish(w)).find((b) => b.action === 'onboarded').args);
  // Bug it catches too: a Finish that left push out passed, as indexOf gives -1 for it: both must be written.
  assert.deepEqual(['push', 'land-as'].filter((k) => !ob.includes(k)), [], `the box on every rule writes push and land-as: ${JSON.stringify(ob)}`);
  assert.ok(ob.indexOf('push') < ob.indexOf('land-as'), `the box on every rule writes the Rules tab's order: ${JSON.stringify(ob)}`);
  assert.notDeepEqual(ob, LIVE, 'the box on every rule does not write the live record\'s list');
});

// Bug it catches: a snapshot read while the record named no rule confirmed opened the box on every rule, and a preset
// whose Start is Held (here Other) was picked; the record read next confirmed all but the two new ones, yet the open
// box kept asking every rule, and Next through its steps sent `start held` and `land-as default` (the pack's main) over
// the owner's Queue and Pull request. A path the old Board had. Its Finish writes another list than the live record
// holds (the test above), but Next then Later on it writes no list at all: the next test.
test('Setup asks: a box opened on every rule asks only the new ones once the record confirms the rest', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap({ at: AT, rules: [] }));
  assert.ok(!box(w).hidden, 'a record that confirms no rule opens the setup');
  from(w, 'preset:other');
  next(w, snap(SETUP));
  await settle();
  assert.equal(box(w).querySelector('.onboard-count').textContent, '0 of 2 rules set', 'the open setup asks only the two new rules');
  assert.deepEqual(await finish(w), ONLY_NEW([2, 'on']), 'Finish from the preset Other (Start held) after the record read next confirms all but the two');
  keeps(w, 'a box opened on every rule');
});

// Bug it catches: the live record's order was taken to rule out a box opened on every rule. Next sends each step's
// rules at once and only Finish writes onboarded, so that box can send `start held` and `land-as default`, be shut with
// Later, and a Review of the two new rules on the record read next then writes the live record's list in its order:
// the order cannot tell the two apart (from the preset Other here, Land as goes as main). Each of those sends goes with
// setup: true: the host refuses it for a rule the record confirms when it reads it (confirmed_land_as_refused,
// dashboard-server-setup.test.sh), and takes it on a record that confirms none, as here.
test('Setup asks: Next then Later on a box opened on every rule, then a Review, writes the live record\'s list', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap({ at: AT, rules: [] }));
  assert.ok(!box(w).hidden, 'a record that confirms no rule opens the setup');
  from(w, 'preset:other');
  const at = () => box(w).querySelector('[aria-current="step"]').textContent;
  for (let i = 0; i < 10 && !at().includes('Automation & Foreman'); i += 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  // Harm batches, the other new rule, is in the last step, whose Next is Finish: its default button saves it alone.
  act(box(w), 'onboard-default-harmbatch').click(); await settle(); await settle();
  const early = w.posts.splice(0).map((p) => p.body);
  const two = early.filter((b) => b.action === 'land-as' || (b.action === 'start' && b.args[0] !== 'collaborator'));
  assert.deepEqual(two.map((b) => [b.action, b.args[0], b.setup]).sort(), [['land-as', 'main', true], ['start', 'held', true]], `Next on the box from the preset Other sent: ${JSON.stringify(early)}`);
  assert.ok(early.every((b) => b.action !== 'onboarded'), `Next wrote no onboarded list: ${JSON.stringify(early)}`);
  act(box(w), 'onboard-later').click();
  assert.ok(box(w).hidden, 'Later shut the setup');
  assert.deepEqual(w.posts, [], 'Later sent nothing');
  // The record read next holds what Next saved (the preset's values over the owner's) and confirms all but the two.
  const after = snap({ at: AT, rules: LIVE.filter((k) => !NEW.includes(k)).concat(ROWS.filter((k) => !LIVE.includes(k))) });
  Object.assign(after.panels.rules.data.control, { landAs: 'main', prMerge: 'release', start: 'held', startCollaborator: 'held' });
  Object.assign(after.panels.rules.data.control.rules, { followupdepth: 2, harmbatch: true });
  next(w, after);
  await settle();
  open(w);
  // Next saved the two in this visit already, so the Review counts them set.
  assert.equal(box(w).querySelector('.onboard-count').textContent, '2 of 2 rules set', 'the Review asks only the two new rules');
  const sends = await finish(w);
  assert.deepEqual(inLive(sends.find((b) => b.action === 'onboarded').args), LIVE, `the Review after Next then Later writes the live record's list in its order: ${JSON.stringify(sends)}`);
});

// Bug it catches: a refresh that confirmed the rule of a step already sent left the step index as it was, so it
// pointed one step on: Landing and push was passed over, and Finish confirmed Land as without sending it.
test('Setup asks: a rule confirmed while the setup is open keeps the step shown', async () => {
  const ASK = ['followupdepth', 'land-as', 'guard'], rest = (ks) => ({ at: AT, rules: ROWS.filter((k) => !ks.includes(k)) });
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(rest(ASK)));
  open(w);
  const head = () => box(w).querySelector('.onboard-body h3').textContent;
  const first = head();
  act(box(w), 'onboard-next').click(); await settle(); await settle();
  const second = head();
  assert.notEqual(second, first, 'Next shows the second step');
  next(w, snap(rest(['land-as', 'guard'])));
  await settle();
  assert.equal(head(), second, `the refresh that confirms followupdepth keeps ${second} shown`);
  const sends = await finish(w);
  assert.ok(sends.some((b) => b.action === 'land-as'), `Finish after the refresh sent Land as: ${JSON.stringify(sends)}`);
});

// Bug it catches: Finish sent onboarded in a run of its own, which read the panel acted in last; a click on the Rules
// panel while the step's changes were out sent onboarded without setup: true, so the host could not check it.
test('Setup asks: Finish sends onboarded with setup: true after a click on the Rules panel', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(SETUP));
  open(w);
  for (let i = 0; i < 10 && act(box(w), 'onboard-next').textContent !== 'Finish'; i += 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  let release;
  w.reply = new Promise((r) => { release = r; });
  act(box(w), 'onboard-next').click();
  await settle();
  w.reply = null;
  assert.ok(w.posts.length > 0 && w.posts.every((p) => p.body.action !== 'onboarded'), `the step's changes are out: ${JSON.stringify(w.posts)}`);
  rulesP(w).querySelector('.rules').dispatchEvent(new w.MouseEvent('click', { bubbles: true }));
  release({ ok: true, status: 200, text: () => Promise.resolve('sent to main') });
  for (let i = 0; i < 4; i += 1) await settle();
  const ob = w.posts.map((p) => p.body).filter((b) => b.action === 'onboarded');
  assert.equal(ob.length, 1, `Finish sent onboarded once: ${JSON.stringify(w.posts)}`);
  assert.equal(ob[0].setup, true, `onboarded after a click on the Rules panel: ${JSON.stringify(ob[0])}`);
});

// Bug it catches: a Review open on the two new rules, which the record read next confirms (saved from another page)
// while it names another rule new, stayed open on the two, and Next would send them again.
test('Setup asks: a Review whose rules the record read next confirms shuts, and the line names the rule left', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(SETUP));
  open(w);
  assert.equal(box(w).querySelector('.onboard-count').textContent, '0 of 2 rules set');
  next(w, snap({ at: AT, rules: ROWS.filter((k) => k !== 'docsweeps') }));
  await settle();
  assert.ok(box(w).hidden, 'the setup shuts: none of its rules is left to ask');
  assert.equal(line(w).querySelector('span').textContent, '1 new rule to review.', 'the line names the rule left, docsweeps');
  assert.deepEqual(w.posts, [], 'nothing was sent');
});

// Bug it catches: the box hid the host's refusal of a setup action for a rule confirmed before.
test('Setup asks: the host\'s refusal shows in the box, and the setup stays', async () => {
  const w = v2({ query: '?tab=rules&project=sample' });
  deliver(w, snap(SETUP));
  open(w);
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('land-as is already set; the setup does not change it') };
  act(box(w), 'onboard-next').click();
  await settle(); await settle();
  assert.match(box(w).querySelector('.rules-note').textContent, /land-as is already set; the setup does not change it/, 'the box shows the refusal');
  assert.ok(!box(w).hidden, 'the setup stays open');
});

// Bug it catches: a record that holds settings but names no rule confirmed (onboarded null, as a record with no
// onboarded key reads; rules empty; or no rules list) showed each rule at its default, and Next sent `land-as default`
// and `start collaborator held` over the record's Pull request and Queue. Start at Queue, its default, sends its
// default, which changes nothing. A rule the record holds at its default shows the default:
// dashboard-view.ct2-setup-preset.test.mjs.
for (const [name, onboarded] of [['onboarded null', null], ['an empty list', { at: AT, rules: [] }], ['no rules list', { at: AT }]]) {
  test(`Setup asks: a record that names no rule confirmed (${name}) shows and keeps its own values`, async () => {
    const w = v2({ query: '?tab=rules&project=sample' });
    const d = snap(onboarded);
    d.panels.rules.data.control.startCollaborator = 'queue';
    deliver(w, d);
    assert.ok(!box(w).hidden, 'the setup opens');
    let shown = null;
    for (let i = 0; i < 10 && !box(w).hidden; i += 1) {
      // A click on the selected Pull request keeps it: it sends no `land-as default`.
      if (box(w).querySelector('[data-act="land-as-pr"]')) { shown = act(box(w), 'land-as-pr').getAttribute('aria-pressed'); act(box(w), 'land-as-pr').click(); await settle(); }
      act(box(w), 'onboard-next').click(); await settle(); await settle();
    }
    assert.equal(shown, 'true', `onboarded ${JSON.stringify(onboarded)}: Send landed cards to shows the record's Pull request, not the pack's Main`);
    const sent = w.posts.splice(0).map((p) => p.body).filter((b) => ['land-as', 'pr-merge', 'start'].includes(b.action));
    assert.deepEqual(sent.map((b) => [b.action, b.args]), [['start', ['queue']]], `onboarded ${JSON.stringify(onboarded)}: the setup sends no change of Land as, Merge PR or Start`);
  });
}
