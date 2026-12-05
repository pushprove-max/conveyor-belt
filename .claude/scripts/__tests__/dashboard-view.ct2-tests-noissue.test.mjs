// SPDX-License-Identifier: Apache-2.0
// Control Tower v2 (index.html): the rule of the Tests page's cards with no GitHub issue (#1330, the control record's
// rules.testissues): its switch Tests page actions in Rules › Rules, Automation & Foreman, part Foreman acts without
// asking & Skip GitHub issues (#1346: On is testissues=off), sent as `control rules testissues=on|off`, and, with it On,
// the Tests destination's actions that make a card, which start the card at once (test-issue: `conveyor.sh testissue`
// starts a card of no issue when the rule is off) in place of the issue preview. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, rulesP, cases, iso, T0, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, snap, opened, open, tp, rowOf } = TA;
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// v2's page at Rules › Rules, the view of the rules' groups; at Tests › File Explorer.
const rulesPage = () => v2({ query: '?tab=rules&view=rules' });
const explorer = () => v2({ query: '?tab=tests&view=explorer' });
// The view of the Tests destination named, shown as a user shows it: by its button on the ribbon.
const view = async (w, v) => { $(w, `#sub-${v}`).click(); await settle(); };

// The Rules part with the rule as given; 'none' leaves it out (an engine before the rule).
function rulesData(v) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules, ...(v === 'none' ? {} : { testissues: v }) } };
  return d;
}
const row = (w) => rulesP(w).querySelector('.rules-set [data-rule="testissues"]');
const pressed = (w) => ['noissue-tests-on', 'noissue-tests-off'].map((a) => act(rulesP(w), a).getAttribute('aria-pressed'));

// Bugs this guards (#1346 D3, D7): the switch stayed under Picking, or was not in Automation & Foreman's part with
// the other Skip GitHub issues switches; its On kept the old meaning (files an issue), so a project that had set testissues=off saw it
// Off and one with the default saw it On; On or Off sent nothing or the opposite rule; the row did not say what Off
// does; an engine before the rule was sent a rule it refuses.
test('v2 Rules: Tests page actions, under Automation & Foreman in Skip GitHub issues for, is On for testissues off and sends the rule turned', async () => {
  const w = rulesPage();
  deliver(w, rulesData(true));
  const group = row(w).closest('.rules-group');
  assert.equal(row(w).closest('.rules-set').dataset.set, 'automation', 'the switch is in Automation & Foreman');
  assert.equal(rulesP(w).querySelector('.rules-set[data-set="queue"] [data-rule="testissues"]'), null, 'the switch is not under Queue & intake');
  // Its part is the mockup's one card for both kinds of switch (issue 2789).
  assert.ok(group && group.dataset.group === 'standing' && group.querySelector('.rules-group-name').textContent === 'Foreman acts without asking & Skip GitHub issues', 'the switch is in its part');
  assert.match(row(w).textContent, /Tests page actions/);
  assert.deepEqual(pressed(w), ['false', 'true'], 'testissues true (the default: issues filed) shows Off');
  assert.match(row(w).textContent, /off: an action on the Tests page files a GitHub issue, and the belt builds that issue as a card/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'noissue-tests-on').click()), [{ action: 'rules', args: ['testissues=off'], repo: 'sample' }]);
  next(w, rulesData(false));
  assert.deepEqual(pressed(w), ['true', 'false'], 'a project that had set testissues=off shows On');
  assert.doesNotMatch(row(w).textContent, /off:/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'noissue-tests-off').click()), [{ action: 'rules', args: ['testissues=on'], repo: 'sample' }]);
  next(w, rulesData('none'));
  assert.ok(act(rulesP(w), 'noissue-tests-on').disabled && act(rulesP(w), 'noissue-tests-off').disabled, 'an older engine is sent neither');
  assert.match(row(w).textContent, /needs a newer Conveyor/);
});

// Bugs this guards (#1347): a kind had no switch in the group, so its cards always filed an issue; or its On sent the rule
// as it is (on) in place of off; or an engine before its rule was sent it. Each of the four kinds is a row of the group
// Skip GitHub issues for: its default (rule true) shows Off, a rule false shows On, and each press sends its rule turned.
test('v2 Rules: Foreman orders, Review follow-ups, Release fix cards and Split parts are switches of Skip GitHub issues for, On for their rule off', async () => {
  const kinds = [['foremanissues', 'foreman', /Foreman orders/], ['followupissues', 'followup', /Review follow-ups/], ['releaseissues', 'release', /Release fix cards/], ['splitissues', 'split', /Split parts/]];
  const data = (v) => { const d = full(), r = d.panels.rules.data; r.control = { ...r.control, rules: { ...r.control.rules, ...Object.fromEntries(kinds.map(([k]) => [k, v])) } }; if (v === 'none') for (const [k] of kinds) delete r.control.rules[k]; return d; };
  const w = rulesPage();
  deliver(w, data(true));
  const press = (short) => ['on', 'off'].map((o) => act(rulesP(w), `noissue-${short}-${o}`).getAttribute('aria-pressed'));
  for (const [rule, short, name] of kinds) {
    const r = rulesP(w).querySelector(`.rules-group[data-group="standing"] [data-rule="${rule}"]`);
    assert.ok(r, `${rule} is a row of the part Foreman acts without asking & Skip GitHub issues, under Automation & Foreman`);
    assert.match(r.textContent, name);
    assert.deepEqual(press(short), ['false', 'true'], `${rule} true (the default: issues filed) shows Off`);
    assert.deepEqual(await sent(w, () => act(rulesP(w), `noissue-${short}-on`).click()), [{ action: 'rules', args: [`${rule}=off`], repo: 'sample' }]);
  }
  next(w, data(false));
  for (const [rule, short] of kinds) {
    assert.deepEqual(press(short), ['true', 'false'], `${rule} false shows On`);
    assert.deepEqual(await sent(w, () => act(rulesP(w), `noissue-${short}-off`).click()), [{ action: 'rules', args: [`${rule}=on`], repo: 'sample' }]);
  }
  next(w, data('none'));
  for (const [, short] of kinds) assert.ok(act(rulesP(w), `noissue-${short}-on`).disabled && act(rulesP(w), `noissue-${short}-off`).disabled, `an older engine is sent neither for ${short}`);
});

// Bugs this guards (#1790 D2): rules.flakyheld had no switch on the Board, so only the command line could hold
// flaky-test issues; or its switch took the other switches' meaning (On for the rule false), so the default (false)
// showed On and On sent flakyheld=off; or it sent nothing, or was sent to an engine before the rule.
// Bug (#2535): the switch sat under Cards with no GitHub issue, though it says where a new issue starts.
test('v2 Rules: Flaky-test issues start held is a switch of Where new issues start, On for flakyheld true, and sends flakyheld turned', async () => {
  const data = (v) => { const d = full(), r = d.panels.rules.data; r.control = { ...r.control, rules: { ...r.control.rules, ...(v === 'none' ? {} : { flakyheld: v }) } }; return d; };
  const w = rulesPage();
  deliver(w, data(false));
  const r = () => rulesP(w).querySelector('.rules-group[data-group="start"] [data-rule="flakyheld"]');
  const press = () => ['on', 'off'].map((o) => act(rulesP(w), `noissue-flaky-${o}`).getAttribute('aria-pressed'));
  assert.ok(r(), 'flakyheld is a row of the part Where new issues start');
  assert.equal(r().closest('.rules-set').dataset.set, 'queue', 'the switch is in Queue & intake');
  assert.match(r().textContent, /Flaky-test issues start held/);
  assert.deepEqual(press(), ['false', 'true'], 'flakyheld false (the default) shows Off');
  assert.match(r().textContent, /off: the loop can pick a flaky-test issue/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'noissue-flaky-on').click()), [{ action: 'rules', args: ['flakyheld=on'], repo: 'sample' }]);
  next(w, data(true));
  assert.deepEqual(press(), ['true', 'false'], 'flakyheld true shows On');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'noissue-flaky-off').click()), [{ action: 'rules', args: ['flakyheld=off'], repo: 'sample' }]);
  next(w, data('none'));
  assert.ok(act(rulesP(w), 'noissue-flaky-on').disabled && act(rulesP(w), 'noissue-flaky-off').disabled, 'an older engine is sent neither');
});

// Bugs this guards: with the rule off, an action still opened the issue preview, so a card started only once the owner
// filed an issue they had turned off; or it sent another title or file than the action's, so the engine held the card
// to another check. Optimize (its own button) and Fix hollow cases (one of the other fix actions) each send their
// draft at once, with no preview, and the row says what the build machine answered.
test('v2 Tests: with Tests page issues off, Optimize and Fix hollow cases start their card at once, with no issue preview', async () => {
  const d = snap(), t = d.panels.tests.data;
  t.control = { ...t.control, rules: { testissues: false } };
  t.tests.files.find((f) => f.file === X).hollow = [{ case: 'loads', kind: 'no-assert', reason: 'no expect or assert call' }];
  const w = explorer();
  deliver(w, d);
  for (const [file, how, title] of [[MERGE, 'optimize', `Optimize the test file ${MERGE}`], [X, 'fix-hollow', `Fix the hollow cases of the test file ${X}`]]) {
    w.reply = TA.reply(`Card queued with no GitHub issue: ${title}`);
    const b = act(open(w, file), how);
    assert.match(b.getAttribute('aria-label'), /start a card with no GitHub issue about/, `${how} of ${file} says it starts a card`);
    b.click();
    await settle();
    const posts = w.posts.splice(0).map((p) => p.body);
    assert.deepEqual(posts.map((p) => [p.action, p.args[0], p.args[1]]), [['test-issue', file, title]], `${how} of ${file} sent its card at once`);
    assert.match(posts[0].args[2], /\S/, `${how} of ${file} sent its draft's text`);
    assert.equal(act(opened(w, file), 'issue-title'), null, `${how} of ${file} opened no issue preview`);
    assert.match(opened(w, file).textContent, new RegExp(`Card queued with no GitHub issue: ${title.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&')}`), `${how} of ${file}: the row says the card is queued`);
  }
});

// Bug this guards: the Tests page dropped the Optimize history entry of a card with no issue (the snapshot's optimize
// entry of issue null, named "No issue", testfiles.sh), so its landed result was not shown, and a file it deleted
// showed under Removed by Optimize with no word of the card that removed it. The Timeline is in File Explorer's
// opened row; Removed by Optimize in Edits, Removed & Actions.
test('v2 Tests history: an Optimize card of no issue shows in its row\'s Timeline and under Removed by Optimize, as "No issue"', async () => {
  const d = snap(), files = d.panels.tests.data.tests.files, GONE = 'conveyor/tests/gone.test.sh';
  const local = (o) => ({ issue: null, card: 'c20261109T120000-sample-0', name: 'No issue', time: iso(T0 - 5 * 3600000), state: 'landed', reason: null, sha: 'abc1234def5678',
    landed: iso(T0 - 4 * 3600000), into: [], after: null, since: null, sinceRuns: 0, ...o });
  files.find((f) => f.file === MERGE).optimize = [local({ fix: 'sped up', before: 11, after: 6 })];
  files.push({ file: GONE, cpu: 5, median: 6, change: null, runs: [], timedRuns: 3, removed: true, optimize: [local({ fix: 'deleted', into: [X], before: 6 })] });
  const w = explorer();
  deliver(w, d);
  const items = Array.from(open(w, MERGE).querySelectorAll('.tests-tl .tests-opt'));
  assert.deepEqual(items.map((i) => i.querySelector('.tests-tl-what').textContent), ['No issuelanded as abc1234Fixsped upCPU11.0 → 6.0 CPU s (-45%)Helped']);
  assert.equal(rowOf(w, GONE), undefined, 'the deleted file is not in the table');
  await view(w, 'history');
  assert.match(tp(w).querySelector('.tests-removed .tests-gone').textContent, new RegExp(`^${GONE}Its last run.+No issueFixdeletedLanded.+Its cases are now in${X}$`));
});

// Bug this guards: each Optimize card of no issue has issue null and name "No issue" (testfiles.sh), and that was its
// key in the Timeline and in Recent actions, so a second card on the same file took the first card's row node and
// the first card got a new one. The Timeline is read in File Explorer, Recent actions in Edits, Removed & Actions:
// each view draws only its own parts, so each list is read across a refresh in its own view.
test('v2 Tests history: a second Optimize card of no issue on a file gets a row of its own, and the first keeps its row', async () => {
  const card = (n, o) => ({ issue: null, card: null, name: 'No issue', time: iso(T0 - n * 3600000), state: 'open', reason: null, sha: null, landed: null,
    into: [], before: null, after: null, since: null, sinceRuns: 0, ...o });
  const first = card(5, { card: 'c20261109T120000-sample-0', state: 'building' }), second = card(1);
  const withCards = (list) => { const s = snap(); s.panels.tests.data.tests.files.find((f) => f.file === MERGE).optimize = list; return s; };
  const w = explorer();
  deliver(w, withCards([first]));
  open(w, MERGE);
  const timeline = () => Array.from(opened(w, MERGE).querySelectorAll('.tests-tl .tests-opt'));
  const recent = () => Array.from(tp(w).querySelectorAll('.tests-results-list li[data-item^="optimize|"]'));
  const [tl] = timeline(), tlWas = tl.textContent;
  next(w, withCards([second, first]));
  const tls = timeline();
  assert.equal(tls.length, 2, 'both cards show in the Timeline');
  assert.equal(tls[1], tl, `the first card keeps its Timeline row: keys ${tls.map((x) => x.dataset.item)}`);
  assert.equal(tl.textContent, tlWas, 'the first card\'s Timeline row still shows the first card');
  next(w, withCards([first]));
  await view(w, 'history');
  const [ra] = recent(), raWas = ra.textContent;
  next(w, withCards([second, first]));
  const ras = recent();
  assert.equal(ras.length, 2, 'both cards show in Recent actions');
  assert.equal(ras[1], ra, `the first card keeps its Recent actions row: keys ${ras.map((x) => x.dataset.item)}`);
  assert.equal(ra.textContent, raWas, 'the first card\'s Recent actions row still shows the first card');
});
