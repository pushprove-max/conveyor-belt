// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests tab (index.html, panels/tests.js): what a Tests panel keeps across a reply, a project
// switch and a part with no card run: the note a setting's answer is said in, Run scan's Started box, a closed scan
// drawer after a second scan, and a file row's issue link.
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
