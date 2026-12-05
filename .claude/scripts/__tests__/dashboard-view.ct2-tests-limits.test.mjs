// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › Test Settings & Auto-file (index.html) (#520): Test limits, the pack's test settings, in the
// Test settings panel (#1088); Rules › Rules keeps one line where its Machine section was. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, panel, rulesP, cases, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { tp, sp, setSaid } = TA;
const page = () => v2({ query: '?tab=tests&view=settings' });
const sec = (w) => sp(w).querySelector('.tests-limits');
const lim = (w, k) => sec(w).querySelector(`[data-limit="${k}"]`);
// The Test history section and its one row with a Save, "Test history starts at": <v> typed in its field.
const hist = (w) => sp(w).querySelector('.tests-history');
const hrow = (w) => hist(w).querySelector('[data-limit="history-start"]');
const shown = (w, a) => !act(hist(w), a).hidden;
const put = (w, v) => { const f = act(hist(w), 'history-start-field'); f.value = v; f.dispatchEvent(new w.Event('input')); };
const START = '2026-11-22T06:30:00Z';

// Issue 346. Bug: the machine room is removed, so no card waits for the load, yet a snapshot that still carries the
// machine's load drew a Load limit row whose Save sends an action the build machine refuses.
test('v2 Tests: no Load limit row, even from a snapshot that still carries the machine\'s load', () => {
  const w = page();
  const d = full();
  d.panels.tests.data.machine = { maxLoad: 30, unread: false, cores: 16, load: 31.5 };
  deliver(w, d);
  assert.match(sec(w).textContent, /^Test limits/);
  assert.equal(lim(w, 'load'), null);
  assert.doesNotMatch(sec(w).textContent, /Load limit|load now/);
});

// Bugs (each row's Save works alike; the Load limit's case, removed with it by issue 346, was on Take a file off card
// runs, removed by issue 2641, and is here on Test history starts at): a value typed was sent before Save, a new
// snapshot lost it, and a refusal from the build machine lost the value typed.
test('v2 Tests: a value typed sends nothing until Save, a new snapshot keeps it, and a refusal keeps it unsaved', async () => {
  const w = page();
  deliver(w, full());
  assert.ok(!shown(w, 'history-start-save'), 'nothing to save before a change');
  put(w, START);
  assert.ok(shown(w, 'history-start-save') && hrow(w).textContent.includes('Unsaved'), 'typed: Unsaved, with Save');
  next(w, full());
  assert.deepEqual(w.posts, [], 'typing sent nothing');
  assert.equal(act(hist(w), 'history-start-field').value, START, 'a new snapshot keeps the value typed');
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: the pack does not read') };
  act(hist(w), 'history-start-save').click();
  await settle();
  // Issue 1430: the whole request, so a Save sent with another action or for another project fails here.
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'test-settings', args: ['history-start', START], repo: 'sample' }]);
  assert.match(hrow(w).querySelector('.rules-refused').textContent, /Not saved: conveyor: the pack does not read/);
  assert.equal(act(hist(w), 'history-start-field').value, START, 'refused: the value typed stays');
  assert.ok(shown(w, 'history-start-save'), 'and still unsaved');
});

// Bug it guards: the answer's headers came but the connection dropped during its body, so r.text() rejected; that
// rejection skipped the code that clears S.busy, and every later Save said to wait until a person reloaded the page.
// And: the 200 had come, so the build machine saved the value, but the Save said "Not saved".
test('v2 Tests: a Save whose 200 breaks off during the body is saved and lets the next Save send', async () => {
  const w = page();
  deliver(w, full());
  put(w, START);
  w.reply = { ok: true, status: 200, text: () => Promise.reject(new TypeError('network error')) };
  act(hist(w), 'history-start-save').click();
  await settle();
  assert.equal(hrow(w).querySelector('.rules-refused'), null, 'a 200 is no refusal, though its text was lost');
  assert.ok(!shown(w, 'history-start-save'), 'the value is saved: nothing left to save');
  put(w, '2026-11-23T00:00:00Z');
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('saved') };
  act(hist(w), 'history-start-save').click();
  await settle();
  assert.equal(w.posts.length, 2, 'the second Save is sent, not held as busy');
});

// Issue 392. Bug: when the pack does not read, the snapshot sends tests: null, and the page still drew the settings,
// with only the Test limits heading. The Tests panel's own warning is read in File Explorer, the view that shows it.
test('v2 Tests: Test settings holds no section when the snapshot has no test figures', async () => {
  const w = page();
  const d = full();
  d.panels.tests.data.tests = null;
  deliver(w, d);
  assert.match(sp(w).querySelector('.warn-note').textContent, /could not read the test settings/);
  assert.equal(sp(w).querySelector('.tests-set-part'), null);
  assert.equal(sec(w), null);
  $(w, '#sub-explorer').click();
  await settle();
  assert.match(tp(w).querySelector('.warn-note').textContent, /could not read the test figures/);
});

// Issue 1088. Bugs: the settings were a folded section at the foot of the Tests panel; "Saves to" was said under
// almost every row; In force repeated the values the selects showed; a settings message went to the other panel.
test('v2 Test settings: its own panel holds Test actions, Test limits and Auto-file, each saying once where it saves; the Tests panel holds none', async () => {
  const w = page();
  deliver(w, TA.snap());
  assert.ok(sp(w), 'a Test settings panel');
  assert.equal(sp(w).dataset.tab, 'tests', 'on the Tests tab');
  assert.equal(sp(w).querySelector('.panel-title').textContent, 'Test settings');
  assert.ok(tp(w).compareDocumentPosition(sp(w)) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'after the Tests panel');
  assert.ok(!tp(w).contains(sp(w)) && !sp(w).contains(tp(w)), 'apart from it');
  const parts = Array.from(sp(w).querySelectorAll('.tests-set-part'));
  assert.deepEqual(parts.map((p) => p.querySelector('.tests-set-head').textContent), ['Test actions', 'Test limits', 'Test history', 'Test-speed survey', 'Auto-file']);
  // Each section says once where its rows save; no row says it again.
  assert.deepEqual(parts.map((p) => Array.from(p.querySelectorAll('.tests-where'), (x) => x.textContent)),
    [['Saves to: Control record: this project'], ['Saves to: Pack file: this project'], ['Saves to: Control record: this project'], ['Saves to: Pack file: this project'], ['Saves to: Pack file: this project']]);
  assert.equal(sp(w).querySelectorAll('.rules-row .tests-where').length, 0, 'no row says where it saves');
  assert.match(sp(w).querySelector('[data-limit="purpose"]').textContent, /conveyor\/tests\/e2e\.test\.sh: runs the whole loop/);
  // A control of the panel says what it did in the panel's own note.
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: the pack does not read') };
  act(sp(w), 'auto-on').click();
  act(sp(w), 'auto-on-confirm').click();
  await settle();
  assert.match(setSaid(w), /Not done: conveyor: the pack does not read/);
  assert.doesNotMatch(tp(w).querySelector('.tests-note').textContent, /Not done/);
  // The Tests panel keeps none of them, nor their controls, in any view that shows it: each view draws only its own
  // parts, so each is read.
  for (const view of ['explorer', 'patterns', 'map', 'history']) {
    $(w, `#sub-${view}`).click();
    await settle();
    assert.ok(tp(w).querySelector('.tests'), `${view}: the Tests panel is drawn`);
    for (const s of ['.tests-settings', '.tests-actions', '.tests-limits', '.tests-auto', '[data-act="tmodel-cli"]', '[data-act="history-start-field"]', '[data-act="auto-on"]']) {
      assert.equal(tp(w).querySelector(s), null, `${view}: ${s} is not in the Tests panel`);
    }
  }
});

// Two places for one setting drift apart: Rules keeps no Load limit, and says where the test limits are.
test('v2 Rules: no Load limit field, and one line that says test limits are on the Tests page', () => {
  const w = v2({ query: '?tab=rules&view=rules' });
  const d = full();
  d.panels.rules.data.machine = { maxLoad: 30, unread: false, cores: 16, load: 31.5 };  // as the collector gave it before #520: still not drawn
  deliver(w, d);
  assert.equal(rulesP(w).querySelector('[data-act^="load"]'), null, 'no Load limit control on Rules');
  assert.doesNotMatch(rulesP(w).textContent, /Load limit|In force: 30/);
  const line = rulesP(w).querySelector('.rules-limits');
  assert.equal(line.textContent, 'Test limits are on the Tests page.');
  assert.ok(line.closest('[data-rule="cores"]'), 'in the Reserved cores row, with the other machine limit');
  act(line, 'tests-page').click();
  assert.equal(new w.URL(w.location.href).searchParams.get('tab'), 'tests', 'its link opens the Tests page');
  assert.ok(panel(w, 'tests'));
});

// #349: no test file has a CPU budget. Bug caught: Test limits still has a CPU budget for a test file, or a list of the
// budgets of single files, though the engine holds no file to one.
test('v2 Tests: Test limits names the pack file, its row of the files slow on purpose the files; no row sets a CPU budget', () => {
  const w = page();
  deliver(w, full());
  assert.equal(sec(w).querySelector(':scope > .tests-where').textContent, 'Saves to: Pack file: this project');
  assert.match(lim(w, 'purpose').textContent, /conveyor\/tests\/e2e\.test\.sh: runs the whole loop/);
  assert.equal(lim(w, 'budget'), null, 'no CPU budget for a test file');
  assert.equal(lim(w, 'budgets'), null, 'no budgets of single files');
  assert.equal(act(sec(w), 'budget-field'), null);
});

// #457's hard box is shown only when the snapshot names it: a row for a setting the engine does not have would say
// nothing true. Bug (issue 2641): "Take a file off card runs" (the pack's slowIssues) showed an On / Off toggle whose
// own words said it has no effect, On or Off; a snapshot that names it, either way, now draws no such row.
test('v2 Tests: the #457 hard box shows when the snapshot names it; Take a file off card runs never shows', () => {
  const w = page();
  const d = full();
  delete d.panels.tests.data.tests.settings.box;
  d.panels.tests.data.tests.settings.slowIssues = true;
  deliver(w, d);
  assert.equal(lim(w, 'box'), null);
  // Bug it catches (self-heals list h98fbbd580bc5): a refresh that adds or removes the hard box row rebuilt Test
  // limits, so the Slow on purpose row, and a focus in it, was replaced. No other case checks the removal.
  const purpose = lim(w, 'purpose');
  assert.ok(purpose, 'the Slow on purpose row is drawn');
  const named = full();
  named.panels.tests.data.tests.settings.box = { on: true };
  next(w, named);
  assert.match(lim(w, 'box').textContent, /Hard box for each test file.*On/);
  assert.equal(lim(w, 'purpose'), purpose, 'the hard box row comes: Slow on purpose stays the node it was');
  next(w, full());
  assert.equal(lim(w, 'box'), null, 'a snapshot with no settings.box removes the hard box row');
  assert.equal(lim(w, 'purpose'), purpose, 'the hard box row goes: Slow on purpose stays the node it was');
  for (const on of [true, false]) {
    const s = full();
    s.panels.tests.data.tests.settings.slowIssues = on;
    next(w, s);
    assert.equal(lim(w, 'off-card-runs'), null, `slowIssues ${on}: no row`);
    assert.equal(act(sp(w), 'slow-issues-field'), null, `slowIssues ${on}: no toggle`);
    assert.doesNotMatch(sp(w).textContent, /Take a file off card runs/, `slowIssues ${on}: Test settings does not name it`);
  }
});

// Issue 1338. Bug it catches: the Test settings did not show the test history's start, or a change to it was not sent
// to `conveyor.sh test-settings history-start` (the control record), a text that is no UTC time was sent on, or the
// setting sat under the Test limits heading, which says the pack file, when it saves to the control record.
test('v2 Tests: "Test history starts at" shows the start in force, and a change posts it to test-settings history-start', async () => {
  const w = page();
  const d = full();
  d.panels.tests.data.tests.settings.historyStart = '2026-11-21T00:00:00Z';
  deliver(w, d);
  const hs = () => sp(w).querySelector('.tests-history');
  assert.equal(act(hs(), 'history-start-field').value, '2026-11-21T00:00:00Z', 'the start in force shows');
  assert.equal(hs().querySelector('.tests-where').textContent, 'Saves to: Control record: this project');
  assert.match(hs().querySelector('[data-limit="history-start"]').textContent, /^Test history starts at/);
  assert.equal(sec(w).querySelector('[data-limit="history-start"]'), null, 'not under the Test limits, which save to the pack file');
  const put = (v) => { const f = act(hs(), 'history-start-field'); f.value = v; f.dispatchEvent(new w.Event('input')); };
  put('yesterday');
  act(hs(), 'history-start-save').click();
  await settle();
  assert.deepEqual(w.posts, [], 'a text that is no UTC time is not sent');
  put('2026-11-22T06:30:00Z');
  act(hs(), 'history-start-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'test-settings', args: ['history-start', '2026-11-22T06:30:00Z'], repo: 'sample' }]);
  put('');
  act(hs(), 'history-start-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'test-settings', args: ['history-start', 'clear'], repo: 'sample' }], 'empty counts every run again');
});

// The test-speed survey is off by default: with no place on the Board to turn it on or see when it runs, a project
// files no survey unless its owner edits the pack by hand. Bugs it catches: the section or one of its choices is
// missing, the hour is not 00 to 23, the setting in force is not shown, or the line does not say it is off, or does
// not give the last survey filed and the next due date once it is on. The section is found by its id, tests-survey,
// inside the Test settings panel: a section with no such id fails each case here.
const survey = (w) => { const el = w.document.getElementById('tests-survey'); assert.ok(el && sp(w).contains(el), 'the section #tests-survey is in Test settings'); return el; };
const stateSaid = (w) => survey(w).querySelector('[data-limit="survey-state"] .board-value').textContent;
const opts = (w, a) => Array.from(act(survey(w), a).options, (o) => [o.value, o.textContent]);
test('v2 Test settings: the Test-speed survey section shows Off, Weekly and Monthly, the hour 00 to 23, and the last and next survey', () => {
  const w = page();
  deliver(w, full());
  assert.equal(survey(w).querySelector('.tests-set-head').textContent, 'Test-speed survey');
  assert.equal(survey(w).querySelector(':scope > .tests-where').textContent, 'Saves to: Pack file: this project');
  assert.deepEqual(opts(w, 'survey-field'), [['off', 'Off'], ['weekly', 'Weekly'], ['monthly', 'Monthly']]);
  assert.equal(act(survey(w), 'survey-field').value, 'off', 'off in force shows');
  const hours = opts(w, 'survey-hour-field');
  assert.deepEqual([hours.length, hours[0], hours[23]], [24, ['0', '00'], ['23', '23']]);
  assert.equal(act(survey(w), 'survey-hour-field').value, '3');
  assert.equal(stateSaid(w), 'Off: no survey is filed');
  const on = full();
  on.panels.tests.data.tests.settings.survey = { on: 'weekly', hour: 22, last: { period: '2026-W49', issue: 7, at: '2026-11-30T22:10:00Z' }, next: '2026-12-07' };
  next(w, on);
  assert.equal(act(survey(w), 'survey-field').value, 'weekly');
  assert.equal(act(survey(w), 'survey-hour-field').value, '22');
  assert.match(stateSaid(w),
    /^Last survey filed: #7 .+\. Next due: 2026-12-07, 22:00 on the build machine's clock\.$/);
});

// Bugs it catches: picking Weekly or an hour sent nothing on Save, sent another action or value than
// `conveyor.sh test-settings survey weekly` and `survey-hour 5`, or did not say what it saved, as Test limits does;
// or the line of the last and next survey still read the snapshot from before the save, and said Off, or the old
// hour's date, beside a setting saved on.
test('v2 Test settings: Weekly picked and saved sends test-settings survey weekly, the hour 05 survey-hour 5, and each says what it saved', async () => {
  const w = page();
  deliver(w, full());
  const pick = (a, v) => { const f = act(survey(w), a); f.value = v; f.dispatchEvent(new w.Event('change')); };
  pick('survey-field', 'weekly');
  assert.ok(survey(w).querySelector('[data-limit="survey"]').textContent.includes('Unsaved'), 'picked: Unsaved');
  assert.deepEqual(w.posts, [], 'picking alone sends nothing');
  act(survey(w), 'survey-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'test-settings', args: ['survey', 'weekly'], repo: 'sample' }]);
  assert.equal(setSaid(w), 'Saved: Test-speed survey is now Weekly');
  assert.equal(stateSaid(w), 'Last survey filed: none yet. Next due: shown once the build machine reads the new setting.', 'saved Weekly over an Off snapshot');
  pick('survey-hour-field', '5');
  act(survey(w), 'survey-hour-save').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'test-settings', args: ['survey-hour', '5'], repo: 'sample' }]);
  assert.equal(setSaid(w), 'Saved: Survey hour is now 05:00');
  // The snapshot that reads the saved Weekly, with the hour still 3: the hour saved here is not in it yet.
  const on = full();
  on.panels.tests.data.tests.settings.survey = { on: 'weekly', hour: 3, last: null, next: '2026-12-07' };
  next(w, on);
  assert.equal(stateSaid(w), 'Last survey filed: none yet. Next due: shown once the build machine reads the new setting.', 'the saved hour 5 over a snapshot at hour 3');
});
