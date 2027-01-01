// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests tab (index.html, panels/tests.js): what stays right with no Tests panel drawn or across
// projects: the Release Tier line Diff Scan draws as the clock passes the limit, and Run scan's Started box of each
// project.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, tick, settle, cases, panel, TA, T0, cssAt } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp } = TA;
const pp = (w) => w.document.querySelector('.sh-pane-patterns');
function startScan(w) {
  const run = pp(w).querySelector('[data-act="pattern-run"]');
  run.click();
  run.click();
}
const toHeals = (d) => {
  const t = d.panels.tests.data;
  const rows = [t, ...Object.values(t.others || {})].map((x) => ({
    repo: x.repo, repoUrl: x.repoUrl || null, days: 30, areas: [], docs: { areas: [], entries: [] }, dropped: [],
    entries: (x.healsOpen || []).map((id) => ({ repo: x.repo, id, area: 'area:a', effect: 'self-heals', heal: 'wait', time: new Date(T0).toISOString(), finding: id })),
    batched: x.healsBatched || {}, clis: x.clis || null, models: x.testActions?.models || null,
    testsSeat: x.control?.tests || null, audits: {}, patternScan: x.tests?.patternScan || {},
  }));
  d.panels.declined = { error: null, data: { lines: [], rest: [], heals: rows } };
  return d;
};

test('File Explorer at 390 px does not double the page padding', () => {
  const w = v2({ query: '?tab=tests&view=explorer', width: 390 });
  deliver(w, snap());
  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);
  const content = tp(w).querySelector('.vfy-panel');
  const layers = [content, content.closest('.panel-body'), content.closest('.page-panel > .panel-body')];
  for (const side of ['paddingLeft', 'paddingRight']) {
    assert.equal(layers.reduce((sum, el) => sum + parseFloat(w.getComputedStyle(el)[side]), 0), 18, side);
  }
});

test('Commit Patterns keeps a typed model when changing effort with no listed models', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  const d = snap();
  d.panels.tests.data.clis.opencode = { models: [], efforts: ['medium', 'high'] };
  deliver(w, toHeals(d));
  await settle();
  const field = key => pp(w).querySelector(`[data-act="pattern-${key}"]`);
  TA.pick(field('cli'), 'opencode');
  TA.type(field('model'), 'prov/m-2');
  TA.pick(field('effort'), 'high');
  assert.equal(field('model').value, 'prov/m-2');
  startScan(w);
  await settle();
  assert.deepEqual(w.posts.find(p => p.body.action === 'pattern-scan')?.body.args.slice(-2),
    ['--model', 'opencode:prov/m-2:high']);
});

test('File Explorer keeps the last cache loss count visible outside the five timing tiles', () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  const d = snap();
  d.panels.tests.data.tests.unkept = 3;
  deliver(w, d);
  assert.match(tp(w).textContent, /Passes Not Kept: 3/);
  assert.equal(tp(w).querySelectorAll('.tests-figs .vfy-kpi').length, 5);
});

test('Typing an unlisted scan model must replace Default effort with the actual override effort', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  const d = snap({ model: { cli: 'opencode', model: 'prov/m', effort: null } });
  d.panels.tests.data.clis.opencode = { models: [], efforts: ['low', 'medium'] };
  deliver(w, toHeals(d));
  await settle();
  const field = key => pp(w).querySelector(`[data-act="pattern-${key}"]`);
  TA.type(field('model'), 'prov/m-2');
  assert.equal(field('effort').value, 'medium');
  assert.equal(field('model').value, 'prov/m-2');
});

test('Commit Patterns shows Default effort instead of low and sends the displayed effort after a model-only change', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w, toHeals(snap({ model: { cli: 'claude', model: 'claude-sonnet-5-5', effort: null } })));
  await settle();
  const field = key => pp(w).querySelector(`[data-act="pattern-${key}"]`);
  assert.equal(field('effort').selectedOptions[0].textContent, 'Default effort');
  TA.pick(field('model'), 'claude-opus-5-5');
  assert.equal(field('effort').value, 'medium');
  startScan(w);
  await settle();
  assert.deepEqual(w.posts.find(p => p.body.action === 'pattern-scan')?.body.args.slice(-2),
    ['--model', 'claude:claude-opus-5-5:medium']);
});

test('Commit Patterns exposes the inherited model and effort before a CLI override and sends the changed effort', async () => {
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w, toHeals(snap()));
  await settle();
  const field = key => pp(w).querySelector(`[data-act="pattern-${key}"]`);
  assert.equal(field('model').value, 'claude-sonnet-5-5');
  assert.equal(field('effort').value, 'medium');
  TA.pick(field('effort'), 'high');
  startScan(w);
  await settle();
  assert.deepEqual(w.posts.find(p => p.body.action === 'pattern-scan')?.body.args.slice(-2),
    ['--model', 'claude:claude-sonnet-5-5:high']);
});

// Bug it catches: only a Tests panel's tick drew the head notices again, and a Tests panel collapsed before its first
// part never draws, so Diff Scan kept the Release Tier line in the normal colour after the limit.
test('Diff Scan view: the Release Tier line turns to a warning as the clock passes 14 days with both Tests panels collapsed from the start', () => {
  const d = snap();
  d.panels.tests.data.tests.releaseTier = { files: 5, lastWhole: new Date(T0 - 13.99 * 86400000).toISOString(), staleDays: 14 };
  // Reduced motion: a collapse hides the body at once, with no fold timer to run. Both collapse before the first part.
  const w = v2({ pair: ['tests', 'tests-settings'], query: '?tab=tests&view=diffscan&project=sample', reducedMotion: true });
  for (const id of ['tests', 'tests-settings']) panel(w, id).querySelector('.tool.collapse').click();
  deliver(w, d);
  for (const id of ['tests', 'tests-settings']) assert.equal(panel(w, id).querySelector('.panel-body').hidden, true, `${id} is not collapsed`);
  const line = () => panel(w, 'release-diffscan').querySelector('.tests-release');
  assert.ok(line() && line().classList.contains('chip-quiet'), `a run 13.99 days ago is not drawn in the normal colour: ${line() && line().outerHTML}`);
  tick(w, 3600000);
  assert.ok(line() && line().classList.contains('chip-warn'), `the line kept the normal colour after the run passed 14 days: ${line() && line().outerHTML}`);
});

// Bug it catches: a collapsed Diff Scan deferred the redraw its tick asked once the Release Tier line turned to a
// warning, so the words it drew last never changed and each second's tick asked a layout frame again.
test('Diff Scan view: collapsed, its tick past the 14 days asks no layout each second, and its expand shows the warning', () => {
  const d = snap();
  d.panels.tests.data.tests.releaseTier = { files: 5, lastWhole: new Date(T0 - 13.99 * 86400000).toISOString(), staleDays: 14 };
  const w = v2({ pair: ['release-diffscan', 'tests-settings'], query: '?tab=tests&view=diffscan&project=sample', reducedMotion: true });
  deliver(w, d);
  panel(w, 'release-diffscan').querySelector('.tool.collapse').click();
  tick(w, 3600000);
  w.frames.splice(0).forEach((f) => f(T0));
  tick(w, 1000);
  tick(w, 1000);
  assert.equal(w.frames.length, 0, 'a tick of the collapsed Diff Scan asked a layout frame');
  panel(w, 'release-diffscan').querySelector('.tool.collapse').click();
  const line = panel(w, 'release-diffscan').querySelector('.tests-release');
  assert.ok(line && line.classList.contains('chip-warn'), `the expand drew the line in the normal colour: ${line && line.outerHTML}`);
});

// Bug it catches: Run scan kept one sent state for the page, so a scan started in a second project replaced the first
// project's, and a switch back showed Run scan with no Started box before the data showed the scan.
test('Commit patterns: a scan started in another project keeps the first project\'s Started box', async () => {
  const d = snap(), m = d.panels.machine.data, t = d.panels.tests.data;
  m.repos = ['sample', 'widgetshop']; m.projects.push({ ...m.projects[0], repo: 'widgetshop' });
  t.repos = ['sample', 'widgetshop']; t.others = { widgetshop: { ...JSON.parse(JSON.stringify(t)), repo: 'widgetshop' } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  await settle();
  const box = () => pp(w).querySelector('.tests-patterns-live');
  const start = async (repo) => {
    startScan(w);
    await settle(); await settle(); await settle();
    assert.match(box() ? box().textContent : '', /Started/, `no Started box after the build machine took the scan of ${repo}`);
  };
  await start('sample');
  showAt(w, 'widgetshop');
  await start('widgetshop');
  showAt(w, 'sample');
  assert.match(box() ? box().textContent : '', /Started/, 'the first project\'s Started box is gone after a scan was started in the other');
});

// Bug it catches: send() ran Run scan's answer callback only while the project it was sent for showed, so a scan
// whose yes came while another project showed never became Started, and a switch back found Sending with nothing
// busy and dropped it: Run scan showed no box, as if nothing was sent.
test('Commit patterns: a scan answered while another project shows keeps its Started box on the switch back', async () => {
  const d = snap(), m = d.panels.machine.data, t = d.panels.tests.data;
  m.repos = ['sample', 'widgetshop']; m.projects.push({ ...m.projects[0], repo: 'widgetshop' });
  t.repos = ['sample', 'widgetshop']; t.others = { widgetshop: { ...JSON.parse(JSON.stringify(t)), repo: 'widgetshop' } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  await settle();
  let answer;
  w.replies = { control: new Promise((yes) => { answer = yes; }) };
  startScan(w);
  await settle();
  showAt(w, 'widgetshop');
  answer({ ok: true, status: 200, text: () => Promise.resolve('conveyor: the scan started') });
  await settle(); await settle(); await settle();
  showAt(w, 'sample');
  const box = pp(w).querySelector('.tests-patterns-live');
  assert.match(box ? box.textContent : '', /Started/, 'the scan the build machine took while another project showed has no Started box after the switch back');
});

test('Commit patterns: a KPI opens Landed Impact and keeps its filter after switching views and a refresh', async () => {
  const d = snap();
  d.panels.tests.data.tests.patternScan = { latest: { id: 'scan-1', start: new Date(T0 - 3600000).toISOString(), end: new Date(T0 - 3500000).toISOString(), patterns: [], cards: [] } };
  const scan = d.panels.tests.data.tests.patternScan;
  scan.patterns = [{ id: 'fixed', status: 'landed', summary: 'Fewer hits' }, { id: 'unknown', status: 'landed' }];
  scan.tracked = [{ id: 'fixed', outcome: 'Lower after', before: { hits: 4, exposed: 40 }, after: { hits: 1, exposed: 40 } }];
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  const tiles = () => pp(w).querySelectorAll('.vfy-kpi');
  tiles()[3].click();
  assert.equal(w.document.activeElement.dataset.act, 'pattern-mode');
  tiles()[2].click();
  assert.match(tiles()[2].textContent, /1 \/ 1 lower/);
  assert.match(pp(w).querySelector('[data-item="landed:fixed"]').textContent, /4 of 40 → 1 of 40 \(-75%\)/);
  Array.from(pp(w).querySelectorAll('.tests-patterns-landed button')).find((b) => b.textContent.startsWith('No signature')).click();
  assert.equal(pp(w).querySelector('[data-item="landed:fixed"]'), null);
  w.document.querySelector('#subribbon [data-sub="entries"]').click();
  await settle();
  w.document.querySelector('#subribbon [data-sub="audits"]').click();
  await settle();
  w.document.querySelector('.sh-audits-hub [data-audit="patterns"]').click();
  await settle();
  scan.commitsSinceWatermark = 5;
  next(w, toHeals(d)); await settle();
  assert.equal(pp(w).closest('[hidden]'), null, 'the refreshed Commit Patterns results are visible');
  assert.ok(pp(w).querySelector('[data-item="landed:unknown"]'));
  assert.equal(pp(w).querySelector('[data-item="landed:fixed"]'), null);
});
