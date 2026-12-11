// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests tab (index.html, panels/tests.js): what a Tests panel keeps across a reply, a project
// switch and a part with no card run: the note a setting's answer is said in, Run scan's Started box, a closed scan
// drawer after a second scan, a closed pattern out of its tier and in the Closed patterns fold, a checked card of a
// pattern a refresh landed out of File selected cards, and a file row's issue link.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, settle, cases, P, TA, T0 } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, snap, tp, sp, rowOf, said, setSaid, type, reply } = TA;

// Bug it catches: say() read the panel last clicked when the answer came, so a click in the Tests panel while a
// setting was being saved put "Saved" in the Tests panel and left Test settings at "Sending…".
test('Test settings: a setting\'s answer is said in Test settings after a click in the Tests panel', async () => {
  const w = v2({ query: '?tab=tests&view=settings' }); deliver(w, snap());
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  type(sp(w).querySelector('[data-act="guard-perDay-field"]'), '4');
  sp(w).querySelector('[data-act="guard-perDay-save"]').click();
  assert.equal(setSaid(w), 'Sending…');
  tp(w).querySelector('[data-filter="slower"]').click();
  const before = said(w);
  answer(reply('saved'));
  await settle(); await settle(); await settle();
  assert.match(setSaid(w), /^Saved: /, 'Test settings does not say the setting was saved');
  assert.equal(said(w), before, 'the Tests panel\'s note took the answer of a setting saved in Test settings');
});

// Bug it catches: the issue chip took the project's issue address only from a run's card issue, so a file whose runs
// were all whole-suite runs (no card, no url) showed "#480" as plain text though the part has the project's repoUrl.
test('File Explorer: a file with whole-suite runs only links its issue through the project\'s repoUrl', () => {
  const d = snap(), t = d.panels.tests.data;
  t.repoUrl = P.replace(/\/issues$/, '');
  t.tests.files.forEach((f) => { f.runs = f.runs.map((r) => ({ ...r, card: null, issue: null, url: null, whole: true })); });
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  const chip = rowOf(w, MERGE).querySelector('[title="Its issue"]');
  assert.ok(chip, `no issue chip on the row of ${MERGE}`);
  assert.equal(chip.tagName, 'A', `the issue chip is not a link: ${chip.outerHTML}`);
  assert.equal(chip.getAttribute('href'), `${P}/480`);
});

// Bug it catches: a switch to another project dropped Run scan's sent state, also when the reader came back to the
// project that sent it before the data showed the scan: Run scan showed again with no Started box.
test('Commit patterns: Run scan\'s Started box stays after a switch to another project and back', async () => {
  const d = snap(), m = d.panels.machine.data, t = d.panels.tests.data;
  m.repos = ['sample', 'widgetshop']; m.projects.push({ ...m.projects[0], repo: 'widgetshop' });
  t.repos = ['sample', 'widgetshop']; t.others = { widgetshop: { ...JSON.parse(JSON.stringify(t)), repo: 'widgetshop' } };
  const w = v2({ query: '?tab=tests&view=patterns&project=sample' }); deliver(w, d);
  const box = () => tp(w).querySelector('.tests-patterns-live');
  tp(w).querySelector('[data-act="pattern-run"]').click();
  await settle(); await settle(); await settle();
  assert.match(box() ? box().textContent : '', /Started/, 'no Started box after the build machine took the scan');
  showAt(w, 'widgetshop');
  assert.equal(box(), null, 'the other project shows the Started box of a scan it did not send');
  showAt(w, 'sample');
  assert.match(box() ? box().textContent : '', /Started/, 'the Started box is gone after a switch away and back');
});

// Test Settings as a snapshot d shows it.
const settingsOf = (d) => { const w = v2({ query: '?tab=tests&view=settings' }); deliver(w, d); return w; };
const ruleBox = (w, name) => Array.from(sp(w).querySelectorAll('.tests-rule')).find((r) => r.dataset.rule === name);

// Bug it catches: the CLI menu listed only the host's CLIs, so a saved seat whose CLI is not installed showed
// "Default (none)", and In force, shown only while a change was unsaved, was hidden: the saved seat showed nowhere.
test('Test settings: a saved Tests model whose CLI is not installed shows that CLI, and In force', () => {
  const d = snap({ model: { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' } });
  delete d.panels.tests.data.clis.codex;
  const w = settingsOf(d), cli = sp(w).querySelector('[data-act="tmodel-cli"]'), was = sp(w).querySelector('.tests-in-force');
  const input = 'saved seat codex · gpt-6.1-sol · high, host CLIs claude only';
  assert.equal(cli.value, 'codex', `${input}: the CLI menu shows the saved CLI`);
  assert.equal(cli.selectedOptions[0].textContent, 'codex (not installed)', `${input}: the CLI menu says it is not installed`);
  assert.equal(was.hidden, false, `${input}: In force shows the saved seat`);
  assert.match(was.textContent, /codex.*gpt-6\.1-sol.*high/, `${input}: In force names the saved seat`);
});

// Bug it catches: the engine skips a rule of the measure budget (testrules.sh), but the Board showed it On with a
// blank Measure, as if it filed issues.
test('Test settings: an auto-file rule of the measure budget says it is ignored, not On', () => {
  const rules = { ...TA.RULES, list: [{ name: 'old budget', on: true, measure: 'budget', limit: 1, runs: 3, minRuns: 3 }] };
  const w = settingsOf(snap({ rules })), box = ruleBox(w, 'old budget');
  assert.match(box.textContent, /Ignored: no test file has a CPU budget/, 'rule old budget, measure budget, on: says it is ignored');
  assert.equal(box.querySelector('[data-act="rule-on-field"]'), null, 'rule old budget, measure budget, on: has no On field');
});

// Bug it catches: Limit and Runs in a row took their help from the snapshot's measure, so after Measure was saved as
// flaky they still showed the help of a CPU rule until the next snapshot.
test('Test settings: a Measure saved as flaky shows the count help of Limit before a new snapshot', async () => {
  const w = settingsOf(snap()), help = (k) => ruleBox(w, 'over usual').querySelector(`[data-limit="rule-${k}"] .rules-what`).textContent;
  TA.pick(ruleBox(w, 'over usual').querySelector('[data-act="rule-measure-field"]'), 'flaky');
  ruleBox(w, 'over usual').querySelector('[data-act="rule-measure-save"]').click();
  await settle(); await settle(); await settle();
  const input = 'rule over usual, measure usual saved as flaky, no new snapshot';
  assert.equal(ruleBox(w, 'over usual').querySelector('[data-act="rule-measure-field"]').value, 'flaky', `${input}: Measure shows flaky`);
  assert.match(help('limit'), /count in those days/, `${input}: the Limit help`);
  assert.equal(help('runs'), 'This rule does not use this setting.', `${input}: the Runs in a row help`);
});

// Bug it catches: the drawer's toggle listener kept the scan it was first drawn for, and the redraw keeps the drawer
// node when a second scan ends in the same view, so closing the second scan saved the first scan as closed and the
// second opened again after a switch to File Explorer and back.
test('Commit patterns: a second scan closed in the same view stays closed after a switch to File Explorer and back', async () => {
  const d = snap(), at = (n) => ({ id: `scan-${n}`, start: new Date(T0 - 3600000 * (3 - n)).toISOString(), end: new Date(T0 - 3500000 * (3 - n)).toISOString(), patterns: [], cards: [] });
  d.panels.tests.data.tests.patternScan = { latest: at(1) };
  const w = v2({ query: '?tab=tests&view=patterns&project=sample' }); deliver(w, d);
  const dr = () => tp(w).querySelector('.tests-patterns-drawer');
  d.panels.tests.data.tests.patternScan = { latest: at(2) };
  next(w, d); await settle();
  assert.equal(dr() && dr().open, true, 'the second scan does not open in a drawer');
  dr().open = false;
  await settle();
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  await settle();
  w.document.querySelector('#subribbon [data-sub="patterns"]').click();
  await settle();
  assert.ok(dr(), 'Commit Patterns has no scan drawer after the switch back');
  assert.equal(dr().open, false, 'the second scan, closed in the same view, opened again after a switch to File Explorer and back');
});

// Commit patterns with the store xs: the newest scan gives p1 and c1. The scan starts 25 hours before it ends, so
// its start and end are on two days in every time zone: the counts are of the start, when the engine reads them.
const closedScan = (xs) => {
  const d = snap(), pat = (id) => ({ id, tier: 'LINT', severity: 'P2', summary: `${id} comes back`, target: 'lib/a.sh', baselinePerWeek: 1 });
  d.panels.tests.data.tests.patternScan = { latest: { id: 'scan-1', start: new Date(T0 - 90000000).toISOString(), end: new Date(T0 - 3500000).toISOString(),
    patterns: [pat('p1'), pat('c1')], cards: [] }, patterns: xs };
  const w = v2({ query: '?tab=tests&view=patterns&project=sample' }); deliver(w, d);
  return w;
};
// Bug it catches (issue 3259): the drawer drew a pattern that a scan closed in its tier, counted it in its summary,
// listed no closed pattern with its reason, and quoted the scan's counts with no date, as if they were of today.
test('Commit patterns: a closed pattern is not in its tier, the Closed patterns fold gives its reason, the summary gives the scan\'s date', () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' },
    { id: 'c1', status: 'closed', tier: 'LINT', severity: 'P2', summary: 'c1 comes back', closedReason: 'its target lib/a.sh is no longer in the project', closedAt: new Date(T0).toISOString() }]);
  const [dr, fold] = tp(w).querySelectorAll('.tests-patterns-drawer'), input = 'store p1 proposed and c1 closed, both of the newest scan';
  const tier = Array.from(dr.querySelectorAll('[data-item="tier:LINT"] .tests-patterns-pattern')).map((x) => x.dataset.item);
  assert.deepEqual(tier, ['pattern:p1'], `${input}: the Lint tier`);
  const sum = dr.querySelector('summary').textContent;
  assert.match(sum, /: 1 pattern, 0 cards\./, `${input}: the drawer's summary counts the closed pattern: ${sum}`);
  const day = (t) => w.DASH_APP.stamp(t, { date: true, time: false });
  assert.notEqual(day(T0 - 90000000), day(T0 - 3500000), `${input}: the fixture's scan starts and ends on one day`);
  assert.ok(sum.endsWith(`The counts in each pattern are of ${day(T0 - 90000000)}.`), `${input}: the summary does not give the day the scan started: ${sum}`);
  assert.ok(fold, `${input}: no Closed patterns fold`);
  assert.equal(fold.open, false, `${input}: the Closed patterns fold is open at the start`);
  assert.equal(fold.querySelector('summary').textContent, 'Closed patterns (1)');
  const row = fold.querySelector('[data-item="closed:c1"]');
  assert.match(row ? row.textContent : '', /Closed .*: its target lib\/a\.sh is no longer in the project/, `${input}: c1's row has no reason`);
  assert.equal(fold.querySelectorAll('input, button').length, 0, `${input}: a closed pattern's row has a checkbox or a button`);
});

// Bugs it catches: after a refresh put the proposed p1 in the store as landed and c1 as closed, the button still
// filed p1's card checked before (File 1 selected card) though its checkbox was gone, and the drawer said the scan
// found no pattern that comes back though it found two.
test('Commit patterns: a refresh that lands a pattern drops its checked card from File selected cards', async () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' }, { id: 'c1', status: 'proposed' }]), d = snap();
  const pt = (n) => ({ id: n, tier: 'LINT', severity: 'P2', summary: `${n} comes back`, target: 'lib/a.sh', baselinePerWeek: 1 });
  const at = new Date(T0).toISOString(), input = 'scan of p1 and c1 with p1\'s card 1 checked, then a store of p1 landed and c1 closed';
  const scan = { id: 'scan-2', start: new Date(T0 - 90000000).toISOString(), end: new Date(T0 - 3500000).toISOString(),
    patterns: [pt('p1'), pt('c1')], cards: [{ n: 1, title: 'A check for p1', body: 'Add the check.', pattern: 'p1' }] };
  const fileBtn = () => Array.from(tp(w).querySelectorAll('.tests-patterns-drawer button')).find((b) => /^File \d+ selected/.test(b.textContent));
  d.panels.tests.data.tests.patternScan = { latest: scan, patterns: [{ id: 'p1', status: 'proposed' }, { id: 'c1', status: 'proposed' }] };
  next(w, d); await settle();
  assert.equal(fileBtn().textContent, 'File 1 selected card', `${input}: card 1 is not checked at first`);
  d.panels.tests.data.tests.patternScan = { latest: scan, patterns: [{ id: 'p1', status: 'landed', summary: 'p1 comes back' },
    { id: 'c1', status: 'closed', tier: 'LINT', severity: 'P2', summary: 'c1 comes back', closedReason: 'gone', closedAt: at }] };
  next(w, d); await settle();
  assert.equal(fileBtn().textContent, 'File 0 selected cards', `${input}: the button still files the card of the landed p1`);
  assert.equal(fileBtn().disabled, true, `${input}: the button is not disabled`);
  const dr = tp(w).querySelector('.tests-patterns-drawer');
  assert.doesNotMatch(dr.textContent, /found no pattern that comes back/, `${input}: the drawer says the scan found no pattern`);
  assert.match(dr.textContent, /Each pattern the scan found is closed or landed/, `${input}: the drawer does not say its patterns are closed or landed`);
});

// Bug it catches (issue 3259): a Closed patterns fold drawn for a store with no closed pattern.
test('Commit patterns: no Closed patterns fold when the store has no closed pattern', () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' }, { id: 'c1', status: 'dismissed', dismissReason: 'an accepted limit' }]);
  const input = 'store p1 proposed, c1 dismissed';
  assert.equal(tp(w).querySelectorAll('.tests-patterns-drawer').length, 1, `${input}: a fold beside the scan drawer`);
  assert.doesNotMatch(tp(w).textContent, /Closed patterns/, `${input}: the page has a Closed patterns fold`);
});

// Bug it catches (review of 3255, F1): a legacy proposal that the newest scan does not give, still proposed in the
// store, was on no part of the Board.
test('Commit patterns: the Earlier patterns fold lists a proposed pattern that the newest scan does not give', () => {
  const w = closedScan([{ id: 'legacy-x', status: 'proposed', tier: 'AREA-RULE', severity: 'P3', summary: 'legacy-x comes back', writtenAt: new Date(T0 - 7 * 86400000).toISOString() },
    { id: 'p1', status: 'proposed' }]);
  const input = 'store legacy-x proposed 7 days ago (not of the newest scan) and p1 proposed (of the newest scan)';
  const fold = tp(w).querySelector('[data-item="earlier"]');
  assert.ok(fold, `${input}: no Earlier patterns fold`);
  assert.equal(fold.querySelector('summary').textContent, 'Earlier patterns (1)', input);
  const row = fold.querySelector('[data-item="earlier:legacy-x"]');
  assert.match(row ? row.textContent : '', /legacy-x comes back.*Last given by a scan of .+\. The newest scan does not give it\./, `${input}: legacy-x's row`);
});
