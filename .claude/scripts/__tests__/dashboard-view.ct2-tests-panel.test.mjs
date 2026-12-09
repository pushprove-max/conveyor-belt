// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests tab (index.html, panels/tests.js): what a Tests panel keeps across a reply, a project
// switch and a part with no card run: the note a setting's answer is said in, Run scan's Started box, and a file
// row's issue link.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, settle, cases, P, TA } from './dashboard-view.helpers.mjs';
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
