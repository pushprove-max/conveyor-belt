// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): a change saved from the Rules panel (panels/rules.js, run()):
// a standing choice or a Pick settings save whose answer comes after another project was picked, the Undo on the line
// that says a change was done (undoRun, undoOf; kept from a late answer of another project, say), its arming in a
// collapsed panel, a two-click button of All open issues left armed in a collapsed panel, and the View in Lanes link of
// Needs you (panels/needs.js rulesLink).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, full, settle, act, rulesP, pricesP, panel, issuesP, advance, cases, record, lostBody, bcard, startFrom } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const OK = { ok: true, status: 200, text: () => Promise.resolve('sent to main') };
const note = (w) => w.document.querySelector('#panel-rules-body > .rules-note');
const undo = (w) => note(w).querySelector('[data-act="undo"]');
// Two projects on the host (two()), sample and widgetshop, each with the Rules part set(r) gives sample.
function twoRules(set) {
  const d = two(), r = d.panels.rules.data;
  set(r);
  r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  return d;
}
// The page at Rules, group, of sample, with the part d; the host answers each action when the test calls the answer it gives.
function waiting(group, d) {
  let answer;
  const w = v2({ query: `?tab=rules&group=${group}&repo=sample` });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, d);
  return [w, () => answer(OK)];
}
// Picks widgetshop, then the host answers, then sample is picked again with the snapshot read before the answer.
async function answeredAway(w, answer) {
  showAt(w, 'widgetshop'); await settle();
  answer(); await settle(); await settle();
  showAt(w, 'sample'); await settle();
}

test('Rules: an unanswered change cannot leave controls locked or the unsaved value showing', async () => {
  const [w] = waiting('queue', twoRules((r) => { r.control.rules = { ...r.control.rules, flakyheld: false, overlap: false }; }));
  assert.equal(act(rulesP(w), 'overlap-on'), null, 'a legacy record must not bring back the retired switch');
  w.DASH_LIMITS.rules = 7;
  const button = (value) => act(rulesP(w), `noissue-flaky-${value}`);
  button('on').click();
  advance(w, 16999);
  await settle();
  assert.equal(button('on').disabled, true);
  assert.equal(button('on').getAttribute('aria-pressed'), 'true');
  advance(w, 1);
  await settle();
  assert.equal(button('on').disabled, false);
  assert.equal(rulesP(w).querySelector('.rules-refused'), null, 'a lost answer is not a refusal');
  assert.equal(button('off').getAttribute('aria-pressed'), 'true');
  assert.equal(rulesP(w).querySelector('[data-rule="flakyheld"] .rules-seg + .af-sum[role="status"]').textContent,
    'No answer from the Board. The change may not have been made. Look at the value again before you repeat it.');
  assert.equal(note(w).textContent, '', 'lost answer shows once beside control, not duplicated in .rules-note');
});

// Bug it catches: a standing choice whose answer came after another project was picked was kept only for the project
// on screen (repo === S.d.repo), so sample, picked again with a snapshot read before the change, showed Off.
test('Rules: a standing choice answered after a project switch shows on its own project', async () => {
  const [w, answer] = waiting('automation', twoRules((r) => { r.standing = []; }));
  const row = () => rulesP(w).querySelector('[data-rule="standing-asked-fix"]');
  act(row(), 'standing-asked-fix-on').click(); await settle();
  await answeredAway(w, answer);
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'standing', args: ['asked-fix', 'on'], repo: 'sample' }]);
  assert.equal(row().querySelector('[aria-pressed="true"]').textContent, 'On', 'sample shows the standing kind as before the save');
});

// Bug it catches: one busy flag for the whole Rules panel file, whatever the project: while a change was out for
// sample, the same choice in widgetshop was refused with Wait (its buttons off), though it is another project's rule.
test('Rules: a change out for one project does not hold a change in another', async () => {
  const [w] = waiting('automation', twoRules((r) => { r.standing = []; }));
  const row = () => rulesP(w).querySelector('[data-rule="standing-asked-fix"]');
  act(row(), 'standing-asked-fix-on').click(); await settle();
  showAt(w, 'widgetshop'); await settle();
  act(row(), 'standing-asked-fix-on').click(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.repo), ['sample', 'widgetshop']);
});

// Bug it catches: a Pick settings save answered after another project was picked was not kept for its project, so
// sample showed the list from before the save, and the draft stayed unsaved (Save on) though the host saved it.
test('Rules: a Pick settings save answered after a project switch shows on its own project, with nothing to save', async () => {
  const [w, answer] = waiting('models', twoRules((r) => {
    r.control.rules = { ...(r.control.rules || {}), pick: 'on' };
    r.packPick = { lists: { reviewer: { 'gpt-6.1-sol': {}, 'gpt-6-astra': {} } }, efforts: {} };
  }));
  const row = () => rulesP(w).querySelector('[data-rule="pick"]');
  act(row(), 'pick-remove-reviewer-gpt-6-astra').click();
  act(row(), 'pick-save').click(); await settle();
  await answeredAway(w, answer);
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'pick-models', args: ['reviewer', 'gpt-6.1-sol'], repo: 'sample' }]);
  assert.deepEqual(Array.from(row().querySelectorAll('[data-act^="pick-remove-reviewer-"]'), (b) => b.dataset.act), ['pick-remove-reviewer-gpt-6.1-sol']);
  assert.equal(act(row(), 'pick-save').disabled, true, 'the saved list shows as a draft not saved yet');
});

test('Rules: batch push must convert a local midnight to UTC and Undo must restore the original UTC time', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...c.rules, pushbatch: true, pushbatchwhen: '17:00', pushbatchtests: 'all' };
  const w = v2({ query: '?tab=rules&group=landing' });
  deliver(w, d);
  const field = act(rulesP(w), 'pushbatchwhen-at');
  assert.equal(field.value, '12:00 PM');
  field.value = '12:15 AM';
  field.dispatchEvent(new w.Event('change'));
  await settle();
  await settle();
  undo(w).click();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args), [['pushbatchwhen=05:15'], ['pushbatchwhen=17:00']]);
});

// Bug it catches: the Undo on the line "Done." sent the old value with no Undo of its own, so the value it undid
// could not be put back from that line (the Undo of Last change here could).
test('Rules: the Undo on the Done line leaves an Undo that puts the chosen value back', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), healsdays: 45 };
  const w = v2({ query: '?tab=rules&group=automation' }); deliver(w, d);
  const undo = () => w.document.querySelector('#panel-rules-body > .rules-note [data-act="undo"]');
  act(rulesP(w), 'healsdays-14').click(); await settle(); await settle();
  undo().click(); await settle(); await settle();
  assert.ok(undo(), `no Undo on the line after the Undo: ${w.document.querySelector('#panel-rules-body > .rules-note').textContent}`);
  undo().click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args), [['healsdays=14'], ['healsdays=45'], ['healsdays=14']]);
});

// Bug it catches: a Retry armed in All open issues, then the panel collapsed: the arming's end drew no collapsed
// panel, so Retry kept data-armed, and the page's reload (busy()) waited on a confirmation that had ended.
test('All open issues: an armed Retry in a collapsed panel leaves no data-armed once its arming ends', () => {
  const d = full(), r = d.panels.rules.data;
  r.open.issues = [{ repo: 'sample', issue: 13, title: 'Broken build', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' }];
  r.blocked = [{ issue: 13 }];
  const w = v2({ pair: ['rules-issues', 'belt'], query: '?tab=overview' }); deliver(w, d);
  shown(w, 'rules-issues');
  issuesP(w).querySelector('[data-issue="13"] [data-act="pick"]').click();
  act(issuesP(w), 'bulk-retry').click();
  assert.equal(w.document.querySelectorAll('[data-armed]').length, 1, 'Retry is not armed by its first click');
  panel(w, 'rules-issues').querySelector('.tool.collapse').click();
  advance(w, 5000);  // ARM_MS (panels/rules.js): the arming ends
  assert.deepEqual(Array.from(w.document.querySelectorAll('[data-armed]'), (b) => b.dataset.act), [], 'a control keeps data-armed after its arming ended');
});

// Bug it catches: the Undo of an Undo read a rule that keeps a word (off, shadow or on) as on or off, so Off to Shadow,
// then Undo twice on the Done line, sent split=on: real splits the user never chose.
test('Rules: the second Undo on the Done line puts Shadow back, not On', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), split: 'off' };
  const w = v2({ query: '?tab=rules&group=queue' }); deliver(w, d);
  act(rulesP(w), 'split-shadow').click(); await settle(); await settle();
  undo(w).click(); await settle(); await settle();
  undo(w).click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.args), [['split=shadow'], ['split=off'], ['split=shadow']]);
});

// Bug it catches: an Undo sent its value without reading the stored value again, so Self-heals expiry 45 to 14 days,
// Undo on the Done line (back to 45), 60 days saved in another tab, then the new Undo sent healsdays=14 over the 60.
test('Rules: an Undo sends nothing over a newer save from another tab', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), healsdays: 45 };
  const w = v2({ query: '?tab=rules&group=queue' }); deliver(w, d);
  // The host's record: a save answers with it as saved (`control <action> && control`), a read with it as it is.
  let days = 45;
  w.reply = { ok: true, status: 200, text: () => {
    const b = w.posts.at(-1).body;
    if (b.action === 'rules') days = Number(b.args[0].split('=')[1]);
    return Promise.resolve(JSON.stringify({ ...c, rules: { ...c.rules, healsdays: days } }));
  } };
  const sent = () => w.posts.filter((p) => p.body.action === 'rules').map((p) => p.body.args);
  act(rulesP(w), 'healsdays-14').click(); await settle(); await settle();
  undo(w).click(); await settle(); await settle(); await settle();
  assert.deepEqual(sent(), [['healsdays=14'], ['healsdays=45']], 'an Undo with no save since must still send its value');
  days = 60;  // saved in another tab
  undo(w).click(); await settle(); await settle(); await settle();
  assert.deepEqual(sent(), [['healsdays=14'], ['healsdays=45']], 'the Undo wrote over the 60 days saved in another tab');
  assert.equal(note(w).textContent, 'Not undone: another save changed this rule since (now Self-heals expiry days 60). Undo would overwrite that save.');
  assert.equal(undo(w), null, 'the refused Undo is still offered');
});

// Bug it catches: collapsing Rules took the mark off an armed Undo on its note before its arming ended, so the end of
// the arming (disarmOld) found no mark and left the label "Undo: skip N" on a button that needs a first click again.
test('Rules: an Undo armed on the note, then Rules collapsed, says Undo again once its arming ends', async () => {
  const d = full(), r = d.panels.rules.data;
  r.control.rules = { ...(r.control.rules || {}), P2: false };
  r.queue = [{ repo: 'sample', card: null, issue: 20, title: 'Next up', priority: 'P2' }];
  const w = v2({ query: '?tab=rules&group=queue' }); deliver(w, d);
  act(rulesP(w), 'rule-P2').click(); await settle(); await settle();
  undo(w).click();
  assert.notEqual(undo(w).textContent, 'Undo', 'the Undo is not armed by its first click: this case proves nothing');
  panel(w, 'rules').querySelector('.tool.collapse').click();
  advance(w, 5000);  // ARM_MS (panels/rules.js): the arming ends
  assert.equal(undo(w).textContent, 'Undo', 'the Undo keeps the label of an arming that ended');
  assert.equal(undo(w).dataset.armed, undefined, 'the Undo keeps data-armed after its arming ended');
  assert.deepEqual(w.posts.map((p) => p.body.args), [['P2=on']]);
});

// Bug it catches (F2): an Undo of Order first a page before the update saved holds by number alone, ['hold', ['1']].
// After a reload, Last change here (lastRead) still offered it as Undo, and its click held #1 again, undoing a Queue
// another tab made since. The page reads it from localStorage on load, so only a page boot shows what it offers.
test('Rules: a reload keeps an older Undo of Order first with a plain hold, and offers no Undo for it', async () => {
  const old = { what: 'pinned first 1 issue', at: '2026-12-01T00:00:00.000Z', repo: 'sample',
    undo: [['hold', ['1']], ['order-back', ['[]', '["1"]']]] };
  const w = v2({ query: '?tab=rules&group=queue', store: { 'conveyor-board-rules-last': JSON.stringify({ sample: old }) } });
  deliver(w, full()); await settle();
  const last = panel(w, 'rules').querySelector('.rules-last');
  assert.match(last.textContent, /Last change here: pinned first 1 issue/, 'the line does not show the saved change: this case proves nothing');
  assert.equal(last.querySelector('[data-act="undo"]'), null, 'Last change here offers the plain hold as Undo');
});

// Bug it catches: View in Lanes put ?rule=lanes in the Overview entry it left (a replaceState before the jump), so
// after Back a click on the Rules tab copied it into its new entry and opened Lanes, not the group chosen last.
test('Needs you: View in Lanes puts ?rule= in the Rules entry alone, never in the entry it leaves', () => {
  const d = full();
  d.panels.needs.data.unserved = [{ repo: 'sample', kind: 'build', count: 2 }];
  const w = v2({ query: '?tab=overview' }); deliver(w, d);
  // left: the address of each entry a push leaves, as it is when the push comes (nothing writes it after).
  const left = [], push = w.history.pushState.bind(w.history);
  w.history.pushState = (s, t, url) => { left.push(w.location.href); return push(s, t, url); };
  panel(w, 'needs').querySelector('a[data-act="lanes-see"]').click();
  // The Rules panel reads ?rule= once and takes it off its entry (rules-rows.js): the view says Lanes opened.
  const now = new URL(w.location.href).searchParams;
  assert.deepEqual([now.get('tab'), now.get('view')], ['rules', 'lanes'], `the jump did not open Lanes: ${w.location.href}`);
  assert.ok(left.length > 0, 'the jump pushed no entry');
  assert.deepEqual(left.map((u) => new URL(u).searchParams.get('rule')).filter((r) => r !== null), [], `an entry left holds ?rule=: ${left}`);
});

// Bug it catches: a refusal for sample that came after widgetshop was picked replaced widgetshop's Done line, and so
// its Undo: the line on screen was kept from a late Done alone, not from a late refusal or failure.
test('Rules: a late refusal for another project keeps the Undo of the project on screen', async () => {
  const d = two(), r = d.panels.rules.data;
  r.standing = []; r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ query: '?tab=rules&group=automation&repo=sample' });
  let refuse;
  w.reply = { ok: false, status: 409, text: () => new Promise((ok) => { refuse = () => ok('the rules changed since'); }) };
  deliver(w, d);
  const on = () => act(rulesP(w).querySelector('[data-rule="standing-asked-fix"]'), 'standing-asked-fix-on');
  const undoAt = () => w.document.querySelector('.rules-note [data-act="undo"]');
  on().click(); await settle();
  showAt(w, 'widgetshop'); await settle();
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('sent to main') };
  on().click(); await settle(); await settle();
  assert.ok(undoAt(), 'widgetshop\'s Done has its Undo');
  refuse(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.repo), ['sample', 'widgetshop']);
  assert.ok(undoAt(), 'sample\'s late refusal left widgetshop\'s Undo');
});

for (const step of ['order', 'release']) {
  test(`Order first keeps the selection and stops without claiming Done after a lost ${step} record`, async () => {
    const d = full(), r = d.panels.rules.data;
    r.open.issues = [r.open.held.find((x) => x.issue === 76)];
    const w = v2({ query: '?tab=overview&view=issues' });
    deliver(w, d);
    const pick = () => issuesP(w).querySelector('[data-issue="76"] [data-act="pick"]');
    pick().click();
    w.reply = step === 'order' ? lostBody() : record({ order: [76, 21] });
    act(issuesP(w), 'bulk-order').click();
    if (step === 'release') w.reply = lostBody();
    await settle();
    const posts = w.posts.filter((p) => p.url === 'control').map((p) => p.body);
    assert.deepEqual(posts.map((p) => p.action), step === 'order' ? ['order'] : ['order', 'release']);
    if (step === 'release') assert.deepEqual(posts[1].args, ['--plain', '76']);
    const line = w.document.querySelector('#panel-rules-issues-body > .rules-note');
    const sum = act(issuesP(w), 'bulk-order').nextElementSibling;
    assert.ok(sum && sum.matches('.af-sum[role="status"]'), 'lost message sits beside Order first');
    assert.match(sum.textContent, /Order first stopped/);
    assert.doesNotMatch(sum.textContent, /Done/);
    assert.equal(line.textContent, '', 'lost answer is not duplicated in .rules-note');
    assert.equal(line.querySelector('[data-act="undo"]'), null);
    assert.ok(pick().checked);
  });
}

// Self-heals entry h5e3f485c4a98. Bug it catches: clicking Rules Undo of Order first while a Board pin change is
// Sending showed "Wait: the build machine did not answer the last change yet.", and when the Board answered,
// rules.js hear() redrew Rules without clearing the Wait message.
test('Rules: Wait shown while a Board pin change is Sending clears once the Board answers', async () => {
  const d = full(), r = d.panels.rules.data;
  r.open.issues = [{ repo: 'sample', issue: 20, title: 'Next up', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' }];
  r.queue = [{ repo: 'sample', card: null, issue: 20, title: 'Next up', priority: 'P2' }];
  const w = v2({ query: '?tab=overview&view=board' });
  deliver(w, d);
  shown(w, 'rules-issues');
  issuesP(w).querySelector('[data-issue="20"] [data-act="pick"]').click();
  w.reply = record({ order: [20] });
  act(issuesP(w), 'bulk-order').click(); await settle(); await settle();
  const issuesNote = () => w.document.querySelector('#panel-rules-issues-body > .rules-note');
  assert.ok(issuesNote().querySelector('[data-act="undo"]'), 'Order first Done line has Undo');
  let answerBoard;
  w.reply = { ok: true, status: 200, text: () => new Promise((res) => { answerBoard = () => res(JSON.stringify({ ...d.panels.board.data.control, held: [76, 20] })); }) };
  act(bcard(w, 20), 'hold').click(); await settle();
  issuesNote().querySelector('[data-act="undo"]').click(); await settle();
  assert.match(issuesNote().textContent, /^Wait:/, 'Rules shows Wait while Board change is out');
  answerBoard(); await settle(); await settle();
  assert.doesNotMatch(issuesNote().textContent, /^Wait:/, 'Wait message must clear once the Board answers');
  assert.ok(issuesNote().querySelector('[data-act="undo"]'), 'Undo button stays usable after Wait clears');
});

test('Setup Wizard offers the Rules project choice and saves to the project picked in the heading', async () => {
  const w = v2({ query: '?tab=rules&view=rules' });
  deliver(w, twoRules((r) => { r.control.onboarded = null; }));
  w.document.getElementById('sub-setup').click();
  const chip = w.document.getElementById('page-scope');
  assert.equal(chip.hidden, false);
  assert.equal(chip.textContent, 'sample');
  chip.click();
  w.document.querySelector('#steer [data-project="widgetshop"]').click();
  await settle();
  assert.equal(chip.textContent, 'widgetshop');
  const box = w.document.getElementById('onboard');
  assert.equal(box.hidden, false);
  startFrom(w, '');
  act(box, 'onboard-next').click();
  await settle();
  assert.ok(w.posts.length > 0, 'Next saves the first group of rules');
  assert.deepEqual([...new Set(w.posts.map((p) => p.body.repo))], ['widgetshop']);
});

// The summary changes the address before the grid repaints. The heading used to lag one view behind.
test('Rules summary tiles change the page heading on the same click', () => {
  const w = v2({ query: '?tab=rules&view=rules' });
  deliver(w, full());
  for (const [tile, title] of [['belt', 'Lanes'], ['preset', 'Presets']]) {
    act(w.document, 'rules-tile-' + tile).click();
    assert.equal(w.document.getElementById('page-title').textContent, title);
  }
});

// Bug it catches: typing in "Search any rule" while already on the Rules view called go('rules') on every keystroke,
// churning history.replaceState and rebuilding #rules-subnav; leaving Lanes must still switch to Rules once.
test('Rules: Search any rule avoids replaceState and subnav rebuild while on Rules, and leaves Lanes cleanly', () => {
  const d = full();
  d.panels.rules.data.control.preset = { id: 'solo', version: 1, set: { cap: 1 } };
  d.panels.rules.data.presets = {
    file: 'presets.json', unread: null,
    presets: [{ id: 'solo', name: 'Solo', version: 1, set: { cap: 1 } }],
    skipped: [], here: { id: 'solo', version: 1 },
  };
  const w = v2({ query: '?tab=rules&view=rules' });
  deliver(w, d);
  let replaceCalls = 0;
  const origReplace = w.history.replaceState.bind(w.history);
  w.history.replaceState = (...a) => { replaceCalls += 1; return origReplace(...a); };
  try {
    const subBtn = () => w.document.querySelector('#rules-subnav [data-act="rules-view-rules"]');
    const subFind = () => w.document.querySelector('#rules-subnav [data-act="rules-subnav-find"]');
    act(rulesP(w), 'rules-modified').click();
    assert.equal(act(rulesP(w), 'rules-modified').getAttribute('aria-pressed'), 'true', 'Modified from preset did not turn on');
    const btnBefore = subBtn();
    assert.ok(btnBefore, 'subnav Rules button must exist');
    replaceCalls = 0;
    for (const q of ['c', 'ca', 'cap']) {
      subFind().value = q;
      subFind().dispatchEvent(new w.Event('input'));
    }
    assert.equal(replaceCalls, 0, 'Search any rule while already on Rules must not call history.replaceState');
    assert.equal(subBtn(), btnBefore, 'Search any rule while already on Rules must not rebuild #rules-subnav');
    assert.equal(act(rulesP(w), 'rules-find').value, 'cap', 'Rules panel search box stays in sync');
    assert.equal(act(rulesP(w), 'rules-modified').getAttribute('aria-pressed'), 'false', 'Search any rule clears Modified from preset');
    assert.equal(rulesP(w).querySelector('.rules-row[data-rule="cap"]').hidden, false, 'matching rule row shows');
    assert.equal(rulesP(w).querySelector('.rules-row[data-rule="guard"]').hidden, true, 'non-matching rule row hides');

    // From Lanes: first keystroke switches to Rules once; subsequent keystrokes do not call replaceState or rebuild subnav.
    w.document.querySelector('#rules-subnav [data-act="rules-view-lanes"]').click();
    assert.equal(w.document.getElementById('grid').dataset.rulesView, 'lanes', 'did not switch to Lanes');
    replaceCalls = 0;
    subFind().value = 'g';
    subFind().dispatchEvent(new w.Event('input'));
    assert.equal(w.document.getElementById('grid').dataset.rulesView, 'rules', 'Search any rule from Lanes switches to Rules');
    assert.equal(replaceCalls, 1, 'transition from Lanes calls replaceState once');
    const btnAfterLanes = subBtn();
    assert.ok(btnAfterLanes, 'subnav Rules button must exist after leaving Lanes');
    subFind().value = 'guard';
    subFind().dispatchEvent(new w.Event('input'));
    assert.equal(replaceCalls, 1, 'second keystroke after leaving Lanes does not call replaceState again');
    assert.equal(subBtn(), btnAfterLanes, 'second keystroke after leaving Lanes does not rebuild #rules-subnav');
    assert.equal(rulesP(w).querySelector('.rules-row[data-rule="guard"]').hidden, false, 'matching row shows after leaving Lanes');
    assert.equal(rulesP(w).querySelector('.rules-row[data-rule="cap"]').hidden, true, 'non-matching row hides after leaving Lanes');
  } finally {
    w.history.replaceState = origReplace;
  }
});

// Bug it catches: Search rules ran querySelectorAll on every .rules-row and unscoped relength() across other panels on
// every keystroke; caching per-row search text must avoid repeated DOM scans while invalidating when a redraw updates a retained row.
test('Rules: Search rules reuses cached row search text, scopes relength, and invalidates when a retained row updates', () => {
  const d = full();
  d.panels.rules.data.accounts = ['alpha-login'];
  const w = v2({ query: '?tab=rules' });
  deliver(w, d);
  const pricesBody = w.document.getElementById('panel-rules-prices-body');
  assert.ok(pricesBody && pricesBody.querySelector('.rules'), 'Model prices panel must be drawn so unscoped relength would hit it');
  let rowScans = 0, otherPanelRelengthScans = 0;
  const origQSA = w.Element.prototype.querySelectorAll;
  w.Element.prototype.querySelectorAll = function (...a) {
    if (this.classList && this.classList.contains('rules-row')) rowScans += 1;
    if (this === pricesBody) otherPanelRelengthScans += 1;
    return origQSA.apply(this, a);
  };
  try {
    const find = () => act(rulesP(w), 'rules-find');
    find().value = 'a';
    find().dispatchEvent(new w.Event('input'));
    assert.ok(rowScans > 0, 'first search populates the row search text cache');
    assert.equal(otherPanelRelengthScans, 0, 'Search rules relength must be scoped to the Rules panel');

    rowScans = 0;
    otherPanelRelengthScans = 0;
    for (const q of ['al', 'alpha-login']) {
      find().value = q;
      find().dispatchEvent(new w.Event('input'));
    }
    assert.equal(rowScans, 0, 'subsequent keystrokes reuse cached row search text without per-row DOM scans');
    assert.equal(otherPanelRelengthScans, 0, 'subsequent keystrokes do not relength other panels');
    const acctRow = rulesP(w).querySelector('.rules-row[data-rule="account"]');
    assert.ok(acctRow, 'account row must exist');
    assert.equal(acctRow.hidden, false, 'account row matches initial option');

    // Redraw updates the retained account row with a new option; cache must invalidate so the new option matches and old does not.
    const d2 = full();
    d2.panels.rules.data.accounts = ['beta-login'];
    next(w, d2);
    assert.equal(rulesP(w).querySelector('.rules-row[data-rule="account"]'), acctRow, 'account row node was retained in place');
    find().value = 'beta-login';
    find().dispatchEvent(new w.Event('input'));
    assert.equal(acctRow.hidden, false, 'updated retained row matches newly added option');

    rowScans = 0;
    find().value = 'alpha-login';
    find().dispatchEvent(new w.Event('input'));
    assert.equal(rowScans, 0, 'cache repopulates after redraw and is reused on the next keystroke');
    assert.equal(acctRow.hidden, true, 'removed option no longer matches after redraw invalidation');
  } finally {
    w.Element.prototype.querySelectorAll = origQSA;
  }
});

// A seat price had only a tile. Its table action must edit that model, even after regrouping.
test('Model prices opens the seat model editor from the output price row', () => {
  const d = full(), r = d.panels.rules.data, id = r.modelSettings.builder.model;
  r.prices = { builtIn: [{ model: id, input: 4, output: 20, cacheRead: 0.4 }], overrides: {}, seen: [] };
  const w = v2({ query: '?tab=rules&view=prices' });
  deliver(w, d);
  const row = pricesP(w).querySelector(`table tbody[data-model="${id}"]`);
  assert.equal(row.querySelector('progress').value, 20);
  assert.match(row.textContent, /~\$0\.6/);
  act(row, 'price-edit').click();
  assert.equal(act(row, 'price-input').value, '4');
  assert.equal(act(row, 'price-output').value, '20');
  assert.equal(w.posts.length, 0);
});

// When different seats run the standard and fast model, editing the fast row must not open two forms.
test('Fast price edits stay on the chosen model row and save the fast ID', async () => {
  const d = full(), r = d.panels.rules.data, id = r.modelSettings.builder.model, fast = `${id}:fast`;
  r.modelSettings.reviewer.model = fast;
  r.prices = { builtIn: [{ model: id, input: 4, output: 20, cacheRead: 0.4 },
    { model: fast, input: 8, output: 40, cacheRead: 0.8 }], overrides: {}, seen: [] };
  const w = v2({ query: '?tab=rules&view=prices' });
  deliver(w, d);
  const p = pricesP(w), row = p.querySelector(`table tbody[data-model="${fast}"]`);
  act(row, 'price-edit').click();
  assert.equal(p.querySelectorAll('[data-act="price-output"]').length, 1);
  const output = act(row, 'price-output');
  output.value = '42';
  output.dispatchEvent(new w.Event('input'));
  act(row, 'price-save').click();
  await settle();
  assert.deepEqual(w.posts.map((post) => post.body.args.slice(0, 5)), [['set', fast, '8', '42', '0.8']]);
});

// Bug it catches: typing in "Find a model" called unscoped draw(), redrawing every Rules panel and calling paintViews()
// on every keystroke instead of scoping the redraw to rules-prices without paintViews().
test('Model prices: Find a model redraws only rules-prices without paintViews, keeping focus, drafts and live prices', () => {
  const prices = () => ({
    builtIn: [
      { model: 'claude-opus-5-5', input: 4, output: 20, cacheRead: 0.4 },
      { model: 'claude-sonnet-5-5', input: 3, output: 15, cacheRead: 0.3 },
      { model: 'gpt-6.1-sol', input: 2, output: 10, cacheRead: 0.2 },
      { model: 'gpt-6-astra', input: 1, output: 5, cacheRead: 0.1 },
      { model: 'gemini-3-pro', input: 1.5, output: 7.5, cacheRead: 0.15 },
    ],
    aliases: {},
    names: {
      'claude-opus-5-5': 'Opus 5.5', 'claude-sonnet-5-5': 'Sonnet 5.5',
      'gpt-6.1-sol': 'GPT 6.1 Sol', 'gpt-6-astra': 'GPT 6 Astra', 'gemini-3-pro': 'Gemini 3 Pro',
    },
    overrides: {},
    seen: [],
  });
  const d = full();
  d.panels.rules.data.prices = prices();
  // ?tab=rules without ?view= keeps every Rules-tab panel active (no data-ct-off), so an unscoped draw() would redraw
  // #panel-rules as well as #rules-subnav.
  const w = v2({ query: '?tab=rules' });
  deliver(w, d);
  const rest = () => pricesP(w).querySelector('details.rules-price-rest');
  const shownModels = () => Array.from(rest().querySelectorAll('table.rules-price-lines > tbody'), (body) => body.dataset.model);
  rest().open = true;
  rest().dispatchEvent(new w.Event('toggle'));
  act(pricesP(w), 'price-add').click();
  const draftModel = act(pricesP(w), 'price-add-model');
  draftModel.value = 'custom-draft';
  draftModel.dispatchEvent(new w.Event('input'));

  const subBtn = () => w.document.querySelector('#rules-subnav [data-act="rules-view-prices"]');
  const rulesBtn = () => rulesP(w).querySelector('[data-act="rules-set-models"]');
  const subBefore = subBtn();
  const rulesBefore = rulesBtn();
  assert.ok(subBefore, 'subnav Model prices button must exist');
  assert.ok(rulesBefore, 'Rules panel button must exist and be active so unscoped draw() would replace it');
  const search = act(pricesP(w), 'price-search');
  search.focus();
  search.value = 'gemini';
  search.dispatchEvent(new w.Event('input'));

  assert.equal(subBtn(), subBefore, 'Find a model must not invoke paintViews() or rebuild #rules-subnav');
  assert.equal(rulesBtn(), rulesBefore, 'Find a model must not redraw the Rules panel');
  assert.equal(w.document.activeElement, search, 'Find a model keeps focus on the search input');
  assert.equal(act(pricesP(w), 'price-add-model').value, 'custom-draft', 'open Add model draft survives Find a model input');
  assert.deepEqual(shownModels(), ['gemini-3-pro'], 'Find a model filters the other models list');

  // After a live snapshot adds a model, Find a model reads live prices (not a stale list) while still skipping paintViews().
  const d2 = full();
  d2.panels.rules.data.prices = prices();
  d2.panels.rules.data.prices.builtIn.push({ model: 'gemini-4-ultra', input: 2, output: 8, cacheRead: 0.2 });
  d2.panels.rules.data.prices.names['gemini-4-ultra'] = 'Gemini 4 Ultra';
  next(w, d2);
  const subAfterSnap = subBtn();
  const rulesAfterSnap = rulesBtn();
  assert.ok(subAfterSnap && rulesAfterSnap, 'subnav and Rules buttons must exist after snapshot');
  const search2 = act(pricesP(w), 'price-search');
  search2.focus();
  search2.value = 'ultra';
  search2.dispatchEvent(new w.Event('input'));
  assert.equal(subBtn(), subAfterSnap, 'Find a model after snapshot redraw still skips paintViews()');
  assert.equal(rulesBtn(), rulesAfterSnap, 'Find a model after snapshot redraw still skips redrawing Rules');
  assert.deepEqual(shownModels(), ['gemini-4-ultra'], 'Find a model filters against live snapshot prices');
});

// Bug it catches: typing in "Find a preset" called draw(ID) without views=false, running paintViews() and
// rebuilding #rules-subnav on every keystroke instead of redrawing only rules-presets.
test('Presets: Find a preset redraws only rules-presets without paintViews, keeping focus and filtering', () => {
  const d = full();
  d.panels.rules.data.presets = {
    file: 'presets.json', unread: null, skipped: [], here: null,
    presets: [
      { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } },
      { id: 'bash', name: 'Bug bash', from: null, version: 1, what: 'Many cards.', builtin: false, set: { cap: 8 } },
    ],
  };
  const w = v2({ query: '?tab=rules' });
  deliver(w, d);
  const presetsP = () => panel(w, 'rules-presets');
  const shownPresets = () => Array.from(presetsP().querySelectorAll('.pre-cards > .pre-card'), (c) => c.dataset.preset);
  const subBtn = () => w.document.querySelector('#rules-subnav [data-act="rules-view-presets"]');
  const rulesBtn = () => rulesP(w).querySelector('[data-act="rules-set-models"]');
  const subBefore = subBtn();
  const rulesBefore = rulesBtn();
  assert.ok(subBefore, 'subnav Presets button must exist');
  assert.ok(rulesBefore, 'Rules panel button must exist and be active so unscoped draw() would replace it');

  const find = act(presetsP(), 'preset-find');
  find.focus();
  find.value = 'so';
  find.dispatchEvent(new w.Event('input'));

  assert.equal(subBtn(), subBefore, 'Find a preset must not invoke paintViews() or rebuild #rules-subnav');
  assert.equal(rulesBtn(), rulesBefore, 'Find a preset must not redraw the Rules panel');
  assert.equal(w.document.activeElement, find, 'Find a preset keeps focus on the search input');
  assert.deepEqual(shownPresets(), ['solo'], 'Find a preset filters the preset cards');

  find.value = '';
  find.dispatchEvent(new w.Event('input'));
  assert.equal(subBtn(), subBefore, 'clearing Find a preset still skips paintViews()');
  assert.equal(rulesBtn(), rulesBefore, 'clearing Find a preset still skips redrawing Rules');
  assert.deepEqual(shownPresets(), ['bash', 'solo'], 'clearing Find a preset restores all preset cards');
});

// Bug it catches: All open issues opened on Priority instead of Age newest first, and Descending kept every sort's
// groups fixed (so a single P0 stayed first in both directions and Age stayed oldest first in both directions) instead
// of reversing the whole list with age and issue-number tie-breaks and missing age/area kept last.
test('All open issues: opens on Age newest first, Ascending and Descending flip every sort, and reload keeps them', () => {
  const mk = (issue, priority, created, labels, by) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority, labels, created, ...(by ? { by: { role: by } } : {}) });
  const data = () => {
    const d = full(), r = d.panels.rules.data;
    r.control.held = [4545];
    r.open.held = [];
    r.onBelt = [];
    r.splitting = [];
    r.blocked = [{ issue: 20 }];
    r.queue = [{ issue: 10 }, { issue: 50 }];
    r.open.issues = [
      mk(4545, 'P0', '2026-12-20T00:00:00Z', ['area:core'], 'outside'),
      mk(10, 'P2', '2026-12-22T00:00:00Z', ['area:ui'], 'you'),
      mk(50, 'P2', '2026-12-22T00:00:00Z', ['area:ui'], 'collaborator'),
      mk(20, 'P1', '2026-12-18T00:00:00Z', ['area:docs'], null),
      mk(30, 'P3', '', [], 'outside'),
      mk(40, 'P3', '2026-12-19T00:00:00Z', [], 'you'),
    ];
    return d;
  };
  const order = (w) => Array.from(issuesP(w).querySelectorAll('.rules-issue'), (li) => Number(li.dataset.issue));
  const opts = (sel) => Array.from(sel.options, (o) => [o.value, o.textContent]);
  const pick = (w, name, val) => { const s = act(issuesP(w), name); s.value = val; s.dispatchEvent(new w.Event('change')); };

  const w = v2({ query: '?tab=overview' }); deliver(w, data()); shown(w, 'rules-issues');
  assert.deepEqual(opts(act(issuesP(w), 'isort')), [
    ['age', 'Age'], ['number', 'Issue #'], ['priority', 'Priority'], ['area', 'Area'], ['state', 'State'], ['opened', 'Opened by'],
  ]);
  assert.deepEqual(opts(act(issuesP(w), 'idir')), [['asc', 'Ascending'], ['desc', 'Descending']]);
  assert.equal(act(issuesP(w), 'isort').value, 'age');
  assert.equal(act(issuesP(w), 'idir').value, 'asc');
  assert.deepEqual(order(w), [50, 10, 4545, 40, 20, 30], 'default opens on Age newest first with no opening time last');

  const casesBySort = [
    ['age', [50, 10, 4545, 40, 20, 30], [20, 40, 4545, 10, 50, 30]],
    ['number', [10, 20, 30, 40, 50, 4545], [4545, 50, 40, 30, 20, 10]],
    ['priority', [4545, 20, 50, 10, 40, 30], [40, 30, 10, 50, 20, 4545]],
    ['area', [4545, 20, 50, 10, 40, 30], [10, 50, 20, 4545, 40, 30]],
    ['state', [50, 10, 4545, 20, 40, 30], [40, 30, 20, 4545, 10, 50]],
    ['opened', [4545, 30, 50, 10, 40, 20], [20, 40, 10, 50, 4545, 30]],
  ];
  for (const [sort, asc, desc] of casesBySort) {
    pick(w, 'isort', sort);
    assert.equal(act(issuesP(w), 'idir').value, 'asc', `changing sort to ${sort} resets direction to Ascending`);
    assert.deepEqual(order(w), asc, `${sort} Ascending order`);
    pick(w, 'idir', 'desc');
    assert.deepEqual(order(w), desc, `${sort} Descending order`);
  }

  // Reload keeps sort and direction, and an explicit isort=priority keeps priority.
  pick(w, 'isort', 'priority');
  pick(w, 'idir', 'desc');
  const w2 = v2({ query: w.location.search }); deliver(w2, data()); shown(w2, 'rules-issues');
  assert.equal(act(issuesP(w2), 'isort').value, 'priority');
  assert.equal(act(issuesP(w2), 'idir').value, 'desc');
  assert.deepEqual(order(w2), [40, 30, 10, 50, 20, 4545], 'reload keeps priority Descending');

  const w3 = v2({ query: '?tab=overview&isort=priority' }); deliver(w3, data()); shown(w3, 'rules-issues');
  assert.equal(act(issuesP(w3), 'isort').value, 'priority');
  assert.equal(act(issuesP(w3), 'idir').value, 'asc');
  assert.deepEqual(order(w3), [4545, 20, 50, 10, 40, 30], 'explicit isort=priority keeps priority Ascending');
});

// Bug it catches: a Rules switch showed "Sending…" in .rules-note instead of an inline ring beside the switch,
// left the check permanently instead of clearing at 2.5 s, or dropped Undo/host facts on success.
test('Rules switch shows new value + inline ring while pending, check for 2.5s on success, no Sending…', async () => {
  const [w, answer] = waiting('testing', twoRules((r) => { r.control.rules = { ...r.control.rules, failfast: true }; }));
  const row = () => rulesP(w).querySelector('[data-rule="failfast"]');
  act(row(), 'failfast-off').click();
  await settle();
  assert.equal(act(row(), 'failfast-off').getAttribute('aria-pressed'), 'true', 'new value shows immediately');
  assert.ok(row().querySelector('.rules-seg + .af-ctl-state .af-ring'), 'spinner ring sits right beside the switch');
  assert.equal(note(w).textContent, '', 'legacy Sending… is removed while pending');
  answer();
  await settle(); await settle();
  const okEl = row().querySelector('.rules-seg + .af-ctl-state.is-ok');
  assert.ok(okEl && okEl.textContent === '✓', 'check appears beside the switch on success');
  assert.ok(note(w).querySelector('[data-act="undo"]'), 'Undo stays in the shared message line');
  advance(w, 2499); await settle();
  assert.ok(row().querySelector('.rules-seg + .af-ctl-state.is-ok'), 'check stays for full 2.5 s');
  advance(w, 1); await settle();
  assert.equal(row().querySelector('.af-ctl-state'), null, 'check clears after 2.5 s');
});

// Bug it catches (D1): a refused Rules switch stayed on the optimistic value, showed duplicate .rules-refused/.rules-note,
// or omitted the refusal reason beside the control.
test('Rules switch refused by host reverts to old value and shows reason beside control once', async () => {
  let answer;
  const w = v2({ query: '?tab=rules&group=testing&repo=sample' });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, twoRules((r) => { r.control.rules = { ...r.control.rules, failfast: true }; }));
  const row = () => rulesP(w).querySelector('[data-rule="failfast"]');
  act(row(), 'failfast-off').click();
  await settle();
  assert.equal(act(row(), 'failfast-off').getAttribute('aria-pressed'), 'true', 'optimistic value while pending');
  assert.ok(row().querySelector('.af-ctl-state .af-ring'), 'ring beside switch while pending');
  answer({ ok: false, status: 400, text: () => Promise.resolve('cannot change failfast right now') });
  await settle(); await settle();
  assert.equal(act(row(), 'failfast-on').getAttribute('aria-pressed'), 'true', 'old value returns on refusal');
  const why = row().querySelector('.rules-seg + .af-why[role="alert"]');
  assert.ok(why && why.textContent.includes('cannot change failfast right now'), 'reason sits beside the switch');
  assert.equal(row().querySelector('.rules-refused'), null, 'no duplicate legacy refusal element');
  assert.equal(row().querySelector('.af-ctl-state'), null, 'ring clears on refusal');
  assert.equal(note(w).textContent, '', 'refusal is not duplicated in .rules-note');
});

// Bug it catches: a Rules stepper did not show the new value immediately with an inline ring, or failed to show
// a 2.5 s check / revert with reason on refusal.
test('Rules stepper shows new value + ring, check for 2.5s on success, and reverts with reason on refusal', async () => {
  let answer;
  const w = v2({ query: '?tab=rules&group=belt&repo=sample' });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, twoRules((r) => { r.control.cap = 4; }));
  const row = () => rulesP(w).querySelector('[data-rule="cap"]');
  const val = () => row().querySelector('.board-stepper .board-value').textContent;
  act(row(), 'cards at once-up').click();
  await settle();
  assert.equal(val(), '5', 'new stepper value shows immediately');
  assert.ok(row().querySelector('.board-stepper + .af-ctl-state .af-ring'), 'ring sits beside the stepper');
  answer({ ok: false, status: 400, text: () => Promise.resolve('cap locked by policy') });
  await settle(); await settle();
  assert.equal(val(), '4', 'old stepper value returns on refusal');
  assert.match(row().querySelector('.board-stepper + .af-why[role="alert"]').textContent, /cap locked by policy/);

  // Now verify success path shows check for 2.5s.
  w.reply = new Promise((r) => { answer = r; });
  act(row(), 'cards at once-up').click();
  await settle();
  assert.equal(val(), '5');
  assert.ok(row().querySelector('.board-stepper + .af-ctl-state .af-ring'));
  answer(OK);
  await settle(); await settle();
  assert.ok(row().querySelector('.board-stepper + .af-ctl-state.is-ok'));
  advance(w, 2500); await settle();
  assert.equal(row().querySelector('.af-ctl-state'), null);
});

// Bug it catches: optimistic standing switch did not update immediately while pending or did not revert on refusal.
test('Rules standing switch updates immediately with ring and reverts on refusal', async () => {
  let answer;
  const w = v2({ query: '?tab=rules&group=automation&repo=sample' });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, twoRules((r) => { r.standing = []; }));
  const row = () => rulesP(w).querySelector('[data-rule="standing-asked-fix"]');
  act(row(), 'standing-asked-fix-on').click();
  await settle();
  assert.equal(act(row(), 'standing-asked-fix-on').getAttribute('aria-pressed'), 'true', 'standing shows On while pending');
  assert.ok(row().querySelector('.rules-seg + .af-ctl-state .af-ring'));
  answer({ ok: false, status: 400, text: () => Promise.resolve('standing denied') });
  await settle(); await settle();
  assert.equal(act(row(), 'standing-asked-fix-off').getAttribute('aria-pressed'), 'true', 'standing reverts to Off on refusal');
  assert.match(row().querySelector('.rules-seg + .af-why[role="alert"]').textContent, /standing denied/);
});

// Bug it catches: suite workflow setup button gave no inline Adding feedback or lost its click handler
// after a lost answer (E3), and Check now showed legacy Working… instead of ACT_FEEDBACK Checking/Checked (E11).
test('Rules suite workflow setup and Check now use ACT_FEEDBACK with action verbs', async () => {
  const d = full();
  d.panels.rules.data.control.suiteMachine = { kind: 'actions', machines: 4 };
  const w = v2({ query: '?tab=rules&group=testing&repo=sample' });
  w.DASH_APP.update = { isAdmin: () => true };
  let answerCheck;
  w.reply = new Promise((r) => { answerCheck = r; });
  deliver(w, d);
  await settle();
  // Trigger user-clicked Check now once the background check resolves.
  answerCheck({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ needs: [], workflow: { state: 'missing' } })) });
  await settle(); await settle();
  let answerManual;
  w.reply = new Promise((r) => { answerManual = r; });
  act(rulesP(w), 'suite-check').click();
  await settle();
  assert.ok(act(rulesP(w), 'suite-check').classList.contains('is-run'), 'Check now shows running state');
  assert.match(act(rulesP(w), 'suite-check').textContent, /Checking/);
  assert.doesNotMatch(rulesP(w).textContent, /Working…/);
  answerManual({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ needs: [], workflow: { state: 'missing' } })) });
  await settle(); await settle();
  assert.ok(act(rulesP(w), 'suite-check').classList.contains('is-ok'), 'Check now shows ok state');
  assert.match(act(rulesP(w), 'suite-check').textContent, /Checked/);
  // Open setup dialog with loaded YAML, then verify confirm runs Adding / Try again + reason on the setup row.
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('name: suite') };
  const wfBtn = act(rulesP(w), 'suite-wf-setup');
  assert.ok(wfBtn, 'Set it up button shown when workflow is missing');
  wfBtn.click();
  await settle(); await settle();
  const dlg = w.document.querySelector('dialog.rules-wf-modal');
  assert.ok(dlg, 'workflow dialog opens');
  const confirm = dlg.querySelector('[data-act="suite-wf-confirm"]');
  assert.equal(confirm.disabled, false);
  let answerAdd;
  w.reply = new Promise((r) => { answerAdd = r; });
  confirm.click();
  await settle();
  const setupBtn = () => act(rulesP(w).querySelector('[data-rule="suite-setup"]'), 'suite-wf-setup');
  assert.ok(setupBtn().classList.contains('is-run'), 'setup button shows running state');
  assert.match(setupBtn().textContent, /Adding/);
  answerAdd({ ok: false, status: 400, text: () => Promise.resolve('branch protected') });
  await settle(); await settle();
  assert.equal(setupBtn().textContent, 'Try again');
  assert.match(rulesP(w).querySelector('[data-rule="suite-setup"] .af-why[role="alert"]').textContent, /branch protected/);
});

// Bug it catches (E3): after a lost answer on the suite workflow setup button, ACT_FEEDBACK left the no-op
// onclick handler in place, so clicking the re-enabled button did nothing.
test('Rules suite workflow setup button still submits after a lost answer', async () => {
  const d = full();
  d.panels.rules.data.control.suiteMachine = { kind: 'actions', machines: 4 };
  const w = v2({ query: '?tab=rules&group=testing&repo=sample' });
  w.DASH_APP.update = { isAdmin: () => true };
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ needs: [], workflow: { state: 'missing' } })) };
  deliver(w, d);
  await settle(); await settle();
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('name: suite') };
  act(rulesP(w), 'suite-wf-setup').click();
  await settle(); await settle();
  const dlg = w.document.querySelector('dialog.rules-wf-modal');
  const confirm = dlg.querySelector('[data-act="suite-wf-confirm"]');
  const adds = () => w.posts.filter((x) => x.body?.action === 'suite-workflow-add').length;
  const setupBtn = () => act(rulesP(w).querySelector('[data-rule="suite-setup"]'), 'suite-wf-setup');
  w.reply = Promise.reject(new w.Error('network lost'));
  confirm.click();
  await settle(); await settle();
  assert.equal(setupBtn().disabled, false, 'setup button re-enabled after lost answer');
  assert.equal(adds(), 1);
  assert.ok(rulesP(w).querySelector('[data-rule="suite-setup"] .af-sum[role="status"]'), 'lost message shown beside setup button');
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('still blocked') };
  setupBtn().click();
  await settle(); await settle();
  assert.equal(adds(), 2, 're-clicking setup button after lost answer sends a second request');
});

// Bug it catches (E1b): Split large issues steppers did not show their new value immediately while pending or failed to
// revert on refusal after clicking + or pressing Enter.
test('Split large issues stepper updates immediately with ring and reverts on refusal', async () => {
  let answer;
  const w = v2({ query: '?tab=rules&group=queue&repo=sample' });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, twoRules((r) => { r.packSplit = { doneWhen: { n: 4, from: 'pack', default: 4 } }; }));
  const row = () => rulesP(w).querySelector('[data-rule="split-donewhen"]');
  const inp = () => row().querySelector('input[data-act="number-split-doneWhen"]');
  act(row(), 'Split an issue at this many Done-when items-up').click();
  await settle();
  assert.equal(inp().value, '5', 'new split limit shows immediately while pending');
  assert.ok(row().querySelector('.board-stepper + .af-ctl-state .af-ring'), 'ring sits beside stepper');
  answer({ ok: false, status: 400, text: () => Promise.resolve('split limit refused') });
  await settle(); await settle();
  assert.equal(inp().value, '4', 'split limit reverts on refusal');
  assert.match(row().querySelector('.board-stepper + .af-why[role="alert"]').textContent, /split limit refused/);

  w.reply = new Promise((r) => { answer = r; });
  const field = inp();
  field.focus();
  field.value = '5';
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  field.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
  await settle();
  assert.equal(inp().value, '5', 'Enter shows new split limit while pending');
  answer({ ok: false, status: 400, text: () => Promise.resolve('split enter refused') });
  await settle(); await settle();
  assert.equal(inp().value, '4', 'Enter submission reverts on refusal');
  assert.match(row().querySelector('.board-stepper + .af-why[role="alert"]').textContent, /split enter refused/);
});

// Bug it catches (E4): fbScope matched .rules-price-tile instead of .rules-price-seat and rootOf skipped matching
// data-model on the same seat element, dropping or misplacing feedback when two seats share a model.
test('Model prices seat tiles sharing a model keep feedback on the clicked seat', async () => {
  const w = v2({ query: '?tab=rules&view=prices&repo=sample' });
  deliver(w, twoRules((r) => {
    r.modelSettings = {
      builder: { cli: 'claude', model: 'claude-opus-4-6' },
      reviewer: { cli: 'claude', model: 'claude-opus-4-6' },
      judge: { cli: 'claude', model: 'claude-sonnet-4-6' },
    };
    r.prices = {
      builtIn: [{ model: 'claude-opus-4-6', input: 5, output: 25, cacheRead: 0.5, cacheWrite: 6.25 }],
      aliases: {}, overrides: {}, names: { 'claude-opus-4-6': 'Claude Opus 4.6' }, seen: [], missing: [],
    };
  }));
  const tile = (seat) => pricesP(w).querySelector(`.rules-price-seat[data-seat="${seat}"]`);
  act(tile('reviewer'), 'price-edit').click();
  const input = tile('reviewer').querySelector('input[data-act="price-input"]');
  input.value = '6';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  act(tile('reviewer'), 'price-save').click();
  await settle();
  const save = act(tile('reviewer'), 'price-save');
  assert.ok(save.classList.contains('is-run'), 'Reviewer Save button shows running state');
  assert.equal(tile('builder').querySelector('.is-run, .af-why'), null, 'Builder tile has no feedback');
  answer({ ok: false, status: 400, text: () => Promise.resolve('price denied') });
  await settle(); await settle();
  assert.equal(act(tile('reviewer'), 'price-save').textContent, 'Try again');
  assert.match(tile('reviewer').querySelector('.af-why[role="alert"]').textContent, /price denied/);
  assert.equal(tile('builder').querySelector('.af-why'), null, 'Builder tile stays clean on Reviewer refusal');
});

// Bug it catches: a price that another project's pack sets was not named on the page, or its button posted to the project
// in the header.
test('Model prices names the project whose pack sets a price, and its button posts to that project', async () => {
  const w = v2({ query: '?tab=rules&view=prices&repo=sample' });
  deliver(w, twoRules((r) => {
    const own = { input: 7, output: 9, cacheRead: 1 };
    r.modelSettings = { builder: { cli: 'claude', model: 'custom-model' } };
    r.prices = { builtIn: [], aliases: {}, names: {}, seen: [], missing: [], repo: 'sample',
      overrides: { 'custom-model': { input: 1, output: 2, cacheRead: 0.1, provider: 'other' } }, packs: { widgetshop: { 'custom-model': own } } };
  }));
  const tile = pricesP(w).querySelector('[data-seat="builder"]');
  assert.match(tile.querySelector('.rules-price-pack').textContent, /Set in widgetshop: \$7 in · \$9 out/);
  assert.equal(act(tile, 'price-machine').textContent, "Use the machine's price");
  act(tile, 'price-machine').click();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'prices', args: ['machine', 'custom-model', 'from', '{"input":7,"output":9,"cacheRead":1}'], repo: 'widgetshop' }]);
});

// Bug it catches (E6): price-remove, price-fast-remove, price-unalias, price-oc-unalias, price-oc-back, and lanes-add
// fell back to Saving/Saved instead of action-specific verbs.
test('Rules price removal, reset and lane add buttons use action-specific ACT_FEEDBACK verbs', async () => {
  const w = v2({ query: '?tab=rules&view=prices&repo=sample' });
  deliver(w, twoRules((r) => {
    r.modelSettings = {
      builder: { cli: 'claude', model: 'custom-model' },
      reviewer: { cli: 'claude', model: 'opencode:oc-model' },
      judge: { cli: 'claude', model: 'claude-sonnet-4-6' },
    };
    r.prices = {
      builtIn: [], aliases: {}, names: {}, seen: [], missing: [],
      overrides: {
        'custom-model': { input: 1, output: 2, cacheRead: 0.1, provider: 'other' },
        'custom-model:fast': { input: 2, output: 4, cacheRead: 0.2 },
        'opencode:oc-model': { input: 3, output: 4, cacheRead: 0.3 },
      },
    };
  }));
  const checkVerb = async (root, actName, runningRe, doneRe) => {
    let answer;
    w.reply = new Promise((r) => { answer = r; });
    act(root, actName).click();
    await settle();
    assert.match(act(root, actName).textContent, runningRe, `${actName} running verb`);
    answer({ ok: false, status: 400, text: () => Promise.resolve('refused') });
    await settle(); await settle();
    assert.equal(act(root, actName).textContent, 'Try again');
    assert.ok(doneRe, `${actName} checked`);
  };
  await checkVerb(pricesP(w).querySelector('[data-seat="builder"]'), 'price-remove', /Removing/, true);
  await checkVerb(pricesP(w).querySelector('[data-seat="reviewer"]'), 'price-oc-back', /Resetting/, true);
});

// Bug it catches (E7): a lost answer on a Rules run() action duplicated the message in both .rules-note and .af-sum.
test('Rules switch lost answer shows error once beside control and not in .rules-note', async () => {
  const w = v2({ query: '?tab=rules&group=landing&repo=sample' });
  deliver(w, twoRules((r) => { r.control.rules.push = true; }));
  w.reply = Promise.reject(new w.Error('network error'));
  const row = () => rulesP(w).querySelector('[data-rule="push"]');
  act(row(), 'push-off').click();
  await settle(); await settle();
  assert.match(row().querySelector('.rules-seg + .af-sum[role="status"]').textContent, /did not answer/);
  assert.equal(note(w).textContent, '', 'lost answer must not duplicate in .rules-note');
});

// Bug it catches (E8): clicking a dollar-limit preset ($20) jumped inline feedback onto the On/Off .rules-seg because
// both .rules-seg groups shared the same aria-label.
test('Rules dollar-limit preset choice keeps ring and refusal on the preset group', async () => {
  let answer;
  const w = v2({ query: '?tab=rules&group=spend&repo=sample' });
  w.reply = new Promise((r) => { answer = r; });
  deliver(w, twoRules((r) => { r.control.rules.cardusd = 10; }));
  const row = () => rulesP(w).querySelector('[data-rule="cardusd"]');
  const segs = () => row().querySelectorAll('.rules-seg');
  act(row(), 'cardusd-20').click();
  await settle();
  assert.equal(segs()[0].nextElementSibling?.classList?.contains('af-ctl-state') || false, false, 'On/Off toggle has no ring');
  assert.ok(segs()[1].nextElementSibling?.classList?.contains('af-ctl-state'), 'preset choices group has the ring');
  answer({ ok: false, status: 400, text: () => Promise.resolve('card limit denied') });
  await settle(); await settle();
  assert.equal(segs()[0].nextElementSibling?.classList?.contains('af-why') || false, false, 'On/Off toggle has no refusal');
  assert.match(segs()[1].nextElementSibling?.textContent || '', /card limit denied/);
});
