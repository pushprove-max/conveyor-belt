// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests tab (index.html, panels/tests.js): what a Tests panel keeps across a reply, a project
// switch and a part with no card run: the note a setting's answer is said in, Run scan's Started box, local specs,
// a closed pattern out of its tier and in History, a checked card of a
// pattern a refresh landed out of File selected cards, and a file row's issue link.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (index.html).
import assert from 'node:assert/strict';
import { deliver, next, settle, advance, tick, lostBody, cases, cssAt, cssRule, measures, read, P, TA, STORE, T0, key, act } from './dashboard-view.helpers.mjs';
import { coreOf, v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, snap, tp, sp, rowOf, said, setSaid, type, reply } = TA;
const pp = (w) => w.document.querySelector('.sh-pane-patterns');
const pSaid = (w) => pp(w).querySelector('.tests-note').textContent;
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

test('Test history must display Tokyo time and save local edits as UTC seconds', async () => {
  const w = v2({ query: '?tab=tests&view=settings' }), d = snap();
  d.panels.tests.data.tests.settings.historyStart = '2026-11-05T00:00:00Z';
  deliver(w, d);
  const app = coreOf(w), field = () => act(sp(w), 'history-start-field');
  // A skipped or repeated hour in New York cannot identify one cutoff.
  for (const value of ['03/08/2026, 2:30:00 AM', '11/01/2026, 1:30:00 AM', '02/31/2026, 9:00:00 AM']) {
    type(field(), value);
    act(sp(w), 'history-start-save').click();
    assert.match(setSaid(w), /Enter a date and time/);
    assert.equal(w.posts.length, 0);
  }
  act(sp(w), 'history-start-cancel').click();
  app.change(() => { app.prefs.timezone = 'Asia/Tokyo'; app.prefs.date = 'mm/dd/yyyy'; });
  assert.equal(field().value, '11/05/2026, 9:00:00 AM');
  type(field(), '11/05/2026, 12:15:32 AM');
  app.change(() => { app.prefs.time = '24-hour'; app.prefs.date = 'dd/mm/yyyy'; });
  assert.equal(field().value, '05/11/2026, 00:15:32');
  w.reply = reply('saved');
  act(sp(w), 'history-start-save').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['history-start', '2026-11-04T15:15:32Z']);
  assert.equal(field().value, '05/11/2026, 00:15:32');
  assert.match(setSaid(w), /Test history starts at 05\/11\/2026, 00:15:32/);
  act(sp(w), 'history-start-clear').click();
  act(sp(w), 'history-start-save').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['history-start', 'clear']);
  assert.equal(field().value, '');
});

test('shots must wait for the active Tests rows and lose readiness on a missing Suite Reset report', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  const d = snap(), tests = d.panels.tests;
  tests.data.testsSource = 'a';
  d.panels.tests = { data: { repo: 'sample', repos: ['sample'], testsRev: 'a' } };
  w.partBody = () => ({ panels: { tests } });
  deliver(w, d);
  const main = w.document.querySelector('main');
  assert.equal(main.dataset.drawn, undefined);
  await settle();
  assert.ok(rowOf(w, MERGE));
  assert.equal(main.dataset.drawn, 'tests/explorer');
  w.document.querySelector('#subribbon [data-sub="reset"]').click();
  assert.equal(main.dataset.drawn, undefined);
  assert.equal(tp(w).querySelector('.tests-reset').dataset.missing, 'panels.tests.data.tests.reset');
});

test('Tests feed replaces a dated read without losing the open row, scroll or filter', async () => {
  const w = v2({ query: '?tab=tests&view=explorer', feed: true });
  const d = snap(), kept = d.panels.tests;
  kept.data.testsSource = 'a';
  d.panels.tests = { error: null, data: { repo: 'sample', repos: ['sample'], others: {}, testsRev: 'b', tests: null } };
  d.revsRun = 'run';
  d.revs = { tests: 1 };
  d.partRevs = { tests: { sample: 1 } };
  let answer = { updatedAt: new Date(T0 - 120000).toISOString(), panels: { tests: kept }, refreshError: 'timeout' };
  w.partBody = () => answer;
  const feed = w.sources[0];
  feed.readyState = 1;
  feed.emit('open');
  feed.emit('snapshot', d);
  assert.match(tp(w).textContent, /Reading the tests/);
  w.document.querySelector('#subribbon [data-sub="settings"]').click();
  assert.match(sp(w).textContent, /Reading the tests/, 'Test Settings must explain the same pending read');
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  await settle();
  tick(w, 0);
  assert.match(tp(w).textContent, /could not refresh the tests/, 'a failed refresh must explain why kept rows remain');
  assert.match(w.document.getElementById('updated-at').textContent, /Tests read 2 min ago/);
  const filter = () => tp(w).querySelector('[data-filter="slower"]');
  filter().click();
  TA.open(w, MERGE);
  const pane = () => tp(w).querySelector('.tests-open [data-pane="overview"]');
  pane().scrollTop = 76;
  answer = snap();
  // A later snapshot with the same Tests revision must not date current rows as stale.
  answer.updatedAt = new Date(T0 - 60000).toISOString();
  answer.panels.tests.data.testsSource = 'b';
  answer.panels.tests.data.tests.files.push({ ...kept.data.tests.files[1], file: 'new.test.sh' });
  feed.emit('panel', { id: 'tests', rev: 2, partRevs: { sample: 2 }, part: d.panels.tests, updatedAt: d.updatedAt });
  await settle();
  tick(w, 0);
  assert.ok(rowOf(w, 'new.test.sh'));
  assert.doesNotMatch(tp(w).textContent, /could not refresh the tests/);
  assert.equal(filter().getAttribute('aria-pressed'), 'true');
  assert.equal(pane().scrollTop, 76);
  assert.doesNotMatch(w.document.getElementById('updated-at').textContent, /Tests read/);
});

// Bug it catches (#4586): a kept older-revision Tests reply showed no age line while rebuilding and waited 60s before retrying.
test('Tests views show built time for a kept older answer, retry in 5s, and clear the line with new data', async () => {
  const w = v2({ query: '?tab=tests&view=explorer', feed: true });
  const d = snap(), kept = d.panels.tests;
  kept.data.testsSource = 'a';
  d.panels.tests = { error: null, data: { repo: 'sample', repos: ['sample'], others: {}, testsRev: 'b', tests: null } };
  const builtMs = T0 - 3 * 3600000;
  let stale = true, asks = 0;
  const base = w.fetch;
  w.fetch = (url, opt) => {
    if (!/^part\?repo=sample&tab=tests/.test(url)) return base(url, opt);
    asks += 1;
    const body = stale
      ? { updatedAt: new Date(builtMs).toISOString(), panels: { tests: kept } }
      : (() => {
        const fresh = snap();
        fresh.panels.tests.data.testsSource = 'b';
        fresh.panels.tests.data.tests.files.push({ ...kept.data.tests.files[1], file: 'rebuilt.test.sh' });
        return fresh;
      })();
    const hdrs = stale ? { 'Retry-After': '5', 'X-Built-At': String(Math.floor(builtMs / 1000)) } : {};
    return Promise.resolve({ ok: true, status: 200, headers: { get: (n) => hdrs[n] ?? null }, json: async () => body });
  };
  const feed = w.sources[0];
  feed.readyState = 1;
  feed.emit('open');
  feed.emit('snapshot', d);
  await settle();
  const want = `Data from ${w.DASH_APP.stamp(builtMs)}. The Board reads the new data now.`;
  assert.ok(tp(w).textContent.includes(want), `Explorer missing stale line: ${tp(w).textContent.slice(0, 200)}`);
  assert.doesNotMatch(tp(w).textContent, /could not refresh the tests/);
  tp(w).querySelector('[data-filter="slower"]').click();
  assert.ok(tp(w).textContent.includes(want), 'stale line must survive in-panel filter redraw');
  w.document.querySelector('#subribbon [data-sub="settings"]').click();
  assert.ok(sp(w).textContent.includes(want), `Test Settings missing stale line: ${sp(w).textContent.slice(0, 200)}`);
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  assert.equal(asks, 1);
  tick(w, 4000);
  await settle();
  assert.equal(asks, 1);
  stale = false;
  tick(w, 1000);
  await settle(); await settle();
  assert.equal(asks, 2);
  assert.ok(rowOf(w, 'rebuilt.test.sh'));
  assert.ok(!tp(w).textContent.includes('The Board reads the new data now.'));
  w.document.querySelector('#subribbon [data-sub="settings"]').click();
  assert.ok(!sp(w).textContent.includes('The Board reads the new data now.'));
});

// Bug it catches (E1, #4586): drawBody removed p.readTime after early returns, leaving a previous project's
// stale-data line above the loading skeleton, project picker, or draw error.
test('Tests stale-data line clears on loading skeleton and draw error', async () => {
  const w = v2({ query: '?tab=tests&view=explorer&project=sample', feed: true });
  const d = twoProjects(), kept = d.panels.tests;
  kept.data.testsSource = 'a';
  kept.data.others = {};
  d.panels.tests = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, testsRev: 'b', tests: null } };
  const builtMs = T0 - 3 * 3600000;
  const base = w.fetch;
  w.fetch = (url, opt) => {
    if (/^part\?repo=sample&tab=tests/.test(url)) {
      const hdrs = { 'Retry-After': '5', 'X-Built-At': String(Math.floor(builtMs / 1000)) };
      return Promise.resolve({ ok: true, status: 200, headers: { get: (n) => hdrs[n] ?? null },
        json: async () => ({ updatedAt: new Date(builtMs).toISOString(), panels: { tests: kept } }) });
    }
    if (/^part\?repo=widgetshop&tab=tests/.test(url)) {
      return Promise.resolve({ ok: true, status: 202, headers: { get: (n) => (n === 'Retry-After' ? '5' : null) },
        json: async () => ({ panels: { tests: { error: null, data: { repo: 'widgetshop', repos: ['sample', 'widgetshop'], testsRev: 'w1', tests: null } } } }) });
    }
    return base(url, opt);
  };
  const feed = w.sources[0];
  feed.readyState = 1;
  feed.emit('open');
  feed.emit('snapshot', d);
  await settle();
  const want = `Data from ${w.DASH_APP.stamp(builtMs)}. The Board reads the new data now.`;
  assert.ok(tp(w).textContent.includes(want), 'expected stale line on sample before switching away');
  showAt(w, 'widgetshop');
  await settle();
  assert.match(tp(w).textContent, /Reading the tests/);
  assert.ok(!tp(w).textContent.includes('The Board reads the new data now.'), 'stale line stayed above loading skeleton');
  showAt(w, 'sample');
  await settle();
  assert.ok(tp(w).textContent.includes(want), 'expected stale line back on sample before draw error');
  const panel = coreOf(w).panels.get('tests'), render = panel.mod.render;
  panel.mod.render = () => { throw new Error('tests draw failed'); };
  try {
    panel.ctx.redraw();
    assert.ok(tp(w).querySelector('[data-draw-error]'), 'expected draw error block');
    assert.ok(!tp(w).textContent.includes('The Board reads the new data now.'), 'stale line stayed above draw error');
  } finally {
    panel.mod.render = render;
  }
});

test('Issue filing keeps the 200 when the reply body is lost and closes the filing form', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  deliver(w, snap({ acts: [TA.rec({ state: 'done', verdict: 'delete' })] }));
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="tab-judge"]').click();
  detail.querySelector('[data-act="optimize-verdict"]').click();
  w.replies = { control: lostBody() };
  tp(w).querySelector('[data-act="issue-file"]').click();
  await settle();
  assert.match(said(w), /^Done: the build machine took it, but its answer was lost/);
  assert.equal(tp(w).querySelector('[data-act="issue-file"]'), null);
});

test('Survey hours convert across midnight with a half-hour offset without changing the saved build hour', async () => {
  const d = snap(), sv = d.panels.tests.data.tests.settings.survey;
  Object.assign(sv, { on: 'weekly', next: '2026-12-28', hours: Array.from({ length: 24 }, (_, i) => Date.UTC(2026, 11, 28, i - 5, -30)) });
  const w = v2({ query: '?tab=tests&view=settings', store: { [STORE]: JSON.stringify({ time: '24-hour', date: 'dd/mm/yyyy' }) } });
  deliver(w, d);
  const hour = act(sp(w), 'survey-hour-field');
  assert.equal(hour.value, '3');
  assert.equal(hour.options.length, 24);
  assert.equal(hour.selectedOptions[0].textContent, '16:30 EST');
  assert.match(sp(w).textContent, /27\/12\/2026, 16:30 EST/);
  TA.pick(hour, '4');
  act(sp(w), 'survey-hour-save').click();
  await settle();
  assert.deepEqual(w.posts.pop().body.args, ['survey-hour', '4']);
});

test('Survey save timeout leaves the result unknown in both settings notes', async () => {
  const w = v2({ query: '?tab=tests&view=settings' });
  deliver(w, snap());
  w.replies = { control: new Promise(() => {}) };
  TA.pick(sp(w).querySelector('[data-act="survey-field"]'), 'weekly');
  sp(w).querySelector('[data-act="survey-save"]').click();
  advance(w, 110000);
  await settle();
  assert.match(setSaid(w), /^No answer from the Board\. The change may not have been made\./);
  assert.equal(sp(w).querySelector('.af-sum[role="status"]').textContent, setSaid(w));
  assert.equal(sp(w).querySelector('.rules-refused'), null);
});

test('Tests: members cannot start a map or suite plan and a late admin role unlocks both', async () => {
  const d = snap(), w = v2({ query: '?tab=tests&view=map' });
  d.panels.tests.data.testMap = { state: 'made', age: 1, tool: 'coverage' };
  deliver(w, d);
  await settle();
  for (const role of ['member', 'admin']) {
    w.DASH_APP.update.setMe({ role });
    for (const act of ['map-build', 'map-update', 'suite-plan']) {
      const b = tp(w).querySelector(`[data-act="${act}"]`);
      assert.equal(b.disabled, role === 'member', `${role} ${act}`);
      assert.equal(b.title, role === 'member' ? 'Only an admin can do this' : '', act);
    }
  }
});

// Bug it catches: say() read the panel last clicked when the answer came, so a click in the Tests panel while a
// setting was being saved put "Saved" in the Tests panel and left Test settings at "Sending…".
test('Test settings: a setting\'s answer is said in Test settings after a click in the Tests panel', async () => {
  const w = v2({ query: '?tab=tests&view=settings' }); deliver(w, snap());
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  type(sp(w).querySelector('[data-act="guard-perDay-field"]'), '4');
  sp(w).querySelector('[data-act="guard-perDay-save"]').click();
  const saveBtn = sp(w).querySelector('[data-act="guard-perDay-save"]');
  assert.equal(saveBtn.getAttribute('aria-busy'), 'true');
  assert.equal(saveBtn.textContent, 'Saving');
  assert.equal(setSaid(w), '', 'legacy Sending… is removed while pending');
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  tp(w).querySelector('[data-filter="slower"]').click();
  const before = said(w);
  answer(reply('saved'));
  await settle(); await settle(); await settle();
  assert.match(setSaid(w), /^Saved: /, 'Test settings does not say the setting was saved');
  assert.equal(said(w), before, 'the Tests panel\'s note took the answer of a setting saved in Test settings');
  w.document.querySelector('#subribbon [data-sub="settings"]').click();
  assert.match(setSaid(w), /^Saved: /, 'Test settings lost the saved answer when reopened');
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

function twoProjects() {
  const d = snap(), m = d.panels.machine.data, t = d.panels.tests.data;
  m.repos = ['sample', 'widgetshop']; m.projects.push({ ...m.projects[0], repo: 'widgetshop' });
  t.repos = ['sample', 'widgetshop']; t.others = { widgetshop: { ...JSON.parse(JSON.stringify(t)), repo: 'widgetshop' } };
  return d;
}

// Bug it catches: a switch to another project dropped Run scan's sent state, also when the reader came back to the
// project that sent it before the data showed the scan: Run scan showed again with no Started box.
test('Commit patterns: Run scan\'s Started box stays after a switch to another project and back', async () => {
  const d = twoProjects();
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  await settle();
  const box = () => pp(w).querySelector('.tests-patterns-live');
  pp(w).querySelector('[data-act="pattern-run"]').click();
  await settle();
  pp(w).querySelector('[data-act="pattern-run"]').click();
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

// Bug it catches (self-heals h868bed52f4f6): Hard box claimed the engine sets memory limits for each test slot
// and unconditionally caps thread pools, though slot_mine() (conveyor/lib/slots.sh) only pins workers to a slot core
// with taskset on Linux and sets default thread-pool limits for unset variables.
test('Settings shows the fixed hard box without snapshot metadata and keeps slow files read-only during rule edits', async () => {
  const w = settingsOf(snap());
  const box = sp(w).querySelector('[data-limit="box"]');
  assert.match(box.textContent, /Hard box for each test file.*On Linux with taskset.*pins each test worker to its slot core.*default thread-pool limits for unset variables.*no memory limit.*On \(pack-owned\)/);
  assert.doesNotMatch(box.textContent, /CPU and memory limits|and caps its thread pools/i);
  assert.equal(box.querySelector('button, input, select'), null);
  const rule = () => ruleBox(w, 'over usual');
  act(rule(), 'rule-on-field').click();
  assert.equal(act(rule(), 'rule-on-field').textContent, 'Paused');
  assert.equal(w.posts.length, 0);
  act(rule(), 'rule-on-save').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.pop().body.args, ['set', 'over usual', 'on', 'false']);
  const chip = sp(w).querySelector('.tests-purpose');
  assert.match(chip.textContent, /runs the whole loop/);
  assert.equal(chip.querySelector('button'), null);
  assert.equal(act(sp(w), 'slow-add'), null);
});

test('Settings keeps the seat draft and open guards across refresh and Cancel restores the saved seat', () => {
  const d = snap(), w = settingsOf(d);
  const field = (key) => act(sp(w), 'tmodel-' + key);
  assert.ok(field('save').disabled);
  assert.equal(sp(w).querySelector('.tests-auto-extra summary').textContent, 'Guards and filing log', 'the guards fold needs a visible name');
  assert.ok(sp(w).querySelector('.tests-auto-extra').open, 'guards and the filing log must be visible on first draw');
  TA.pick(field('effort'), 'high');
  next(w, d);
  assert.ok(sp(w).querySelector('.tests-auto-extra').open);
  assert.equal(field('effort').value, 'high');
  assert.equal(field('save').disabled, false);
  field('cancel').click();
  assert.equal(field('effort').value, d.panels.tests.data.control.tests.effort);
  assert.ok(field('save').disabled);
});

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

const workspace = (w, name) => Array.from(pp(w).querySelectorAll('.vfy-tabs button')).find((b) => b.firstChild.textContent === name).click();
const patternAct = (w, act) => pp(w).querySelector(`[data-act="pattern-${act}"]`);

test('Commit patterns: all projects repeated the project and filed chips and styled paths and proofs as prose', () => {
  const d = snap(), data = d.panels.tests.data;
  data.repoUrl = P.replace(/\/issues$/, '');
  data.tests.patternScan = { patterns: [{ id: 'p1', status: 'filed', filedIssue: 12 }],
    latest: { id: 'scan', filed: { 1: '#12' }, cards: [{ ...filingCards(1)[0], proof: ['1234567'] }],
      patterns: [{ id: 'p1', tier: 'LINT', severity: 'P1', target: 'a.js', summary: 'Repeat' }] } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w, toHeals(d));
  const meta = pp(w).querySelector('.vfy-meta');
  assert.equal(meta.querySelector('.why-code').textContent, 'a.js');
  assert.ok(pp(w).querySelector('.vfy-proofs a.tests-patterns-proof[href$="/commit/1234567"]'));
  const chips = Array.from(meta.querySelectorAll('.chip'), (c) => c.textContent);
  assert.ok(!chips.includes('sample'));
  assert.deepEqual(chips.filter((s) => s.startsWith('Filed')), ['Filed as #12']);
  assert.equal(cssRule('.tests-patterns .chip svg').display, 'none');
  const path = cssRule('.vfy-meta .why-code');
  assert.equal(path['font-style'], 'normal');
  assert.equal(path.color, 'var(--text)');
  assert.match(path.border, /solid/);
  assert.equal(cssRule('.vfy-proofs .why-code')['font-style'], 'normal');
  assert.equal(cssRule('.vfy-proofs .tests-patterns-proof')['text-decoration'], 'none');
});

test('Commit patterns: shared parts lost counts, card order and the selected or running state', async () => {
  const d = snap(), t = d.panels.tests.data.tests;
  t.patternScan = { watermarkSha: '123456789', commitsSinceWatermark: 3, latest: {
    id: 'scan', start: new Date(T0).toISOString(),
    patterns: [{ id: 'p1', tier: 'LINT', severity: 'P1', target: 'a.js', summary: 'Broken check',
      alsoFits: { hits: 2, commits: 500, days: 19 } }],
    cards: [{ ...filingCards(1)[0], proof: ['1234567'], rule: 'Keep the check.', note: 'See `a.js`.' }],
  } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w, toHeals(d));
  w.DASH_APP.update.setMe({ role: 'admin' });
  const get = (s) => pp(w).querySelector(s);
  assert.equal(w.document.getElementById('page-title').textContent, 'Code Audits');
  assert.doesNotMatch(get('.vfy-head').textContent, /Commit Patterns/);
  assert.match(get('.vfy-head').textContent, /3 commits.*1234567/);
  assert.match(get('.vfy-kpi.active').textContent, /Pending Review.*1 P1.*1 card.*1 active tier/);
  assert.ok(get('.vfy-scan-row + .vfy-scan-note .tests-patterns-mark'));
  assert.deepEqual(Array.from(pp(w).querySelectorAll('.vfy-tabs .vfy-count'), (x) => x.textContent), ['1', '0', '0', '0']);
  assert.equal(get('.vfy-filters .active .vfy-count').textContent, '1');
  assert.ok(get('.vfy-tools select + input'));
  // Reset used to show even with no filter. A search or tier choice must bring it back.
  assert.equal(patternAct(w, 'reset'), null);
  type(patternAct(w, 'search'), 'Broken');
  patternAct(w, 'reset').click();
  assert.equal(patternAct(w, 'search').value, '');
  get('[data-item="tier:LINT"]').click();
  patternAct(w, 'reset').click();
  assert.equal(patternAct(w, 'reset'), null);
  assert.ok(get('.vfy-selbar .vfy-utility button'));
  assert.match(get('.vfy-card.selected').textContent, /P1.*Lint checks.*a\.js.*Dismiss.*#1.*Check.*Broken check.*Guards:.*Proof:.*Preview spec.*Edit.*Copy/);
  // Folding the spec hid the detector count and the rule note lost its label.
  assert.equal(get('.tests-patterns-note strong').textContent.trim(), 'Rule overlap:');
  assert.match(get('.vfy-proofs').textContent, /1234567.*Also fits 2\/500 \(19d\)$/);
  assert.match(get('.vfy-dock').textContent, /1 of 1 cards selected.*#1.*Clear.*File and queue 1 card$/);
  patternAct(w, 'preview').click();
  assert.ok(get('.vfy-footer + .tests-patterns-body .tests-md'));
  patternAct(w, 'dismiss').click();
  assert.ok(get('.vfy-card .vfy-dismiss-bar input + button'));
  const ui = w.DASH_APP.use('verify-ui', coreOf(w));
  const q = { file: 'a.js', line: 2, text: '  a()' };
  const pair = ui.quotePairEl(q, { ...q, file: 'b.js' });
  assert.deepEqual(Array.from(pair.querySelectorAll('.vfy-quote-head + pre'), (x) => x.textContent), [q.text, q.text]);
  assert.match(pair.textContent, /a\.js:2.*Copy.*b\.js:2.*Copy/);
  assert.equal(ui.radarBarsEl([{ label: 'A', count: 3 }]).querySelector('strong + progress').value, 3);
  workspace(w, 'Landed Impact');
  assert.equal(patternAct(w, 'reset'), null);
  get('[data-item^="outcome:"]:not([data-item="outcome:"])').click();
  patternAct(w, 'reset').click();
  workspace(w, 'History');
  assert.equal(patternAct(w, 'reset'), null);
  get('[data-item="closed"]').click();
  patternAct(w, 'reset').click();
  assert.ok(get('.vfy-table thead th[scope="col"]'));
  assert.equal(get('.vfy-table tbody td').colSpan, 5);
  t.patternScan.running = { id: 'run', action: 'pattern-scan', state: 'running', start: T0 };
  next(w, toHeals(d)); await settle();
  assert.ok(get('.vfy-scanlive .tests-box-head progress'));
  assert.ok(get('.vfy-scanlive [data-act="pattern-stop"].btn-armed'), 'Stop scan looked quiet');
  assert.ok(get('.vfy-scanlive .tests-out'));
});

test('Commit patterns: a second scan must not inherit an open spec or draft for the same card number', async () => {
  const d = snap(), at = (n) => ({ id: `scan-${n}`, start: new Date(T0 - 3600000 * (3 - n)).toISOString(), end: new Date(T0 - 3500000 * (3 - n)).toISOString(), patterns: [], cards: [] });
  const scan = (n) => ({ ...at(n), cards: filingCards(1), patterns: [{ id: 'p1', tier: 'LINT', severity: 'P1', summary: 'Repeat', target: 'a' }] });
  d.panels.tests.data.tests.patternScan = { latest: scan(1) };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  patternAct(w, 'preview').click();
  type(patternAct(w, 'card-title'), 'Changed');
  assert.ok(pp(w).querySelector('.tests-md'));
  d.panels.tests.data.tests.patternScan = { latest: scan(2) };
  next(w, toHeals(d)); await settle();
  assert.equal(pp(w).querySelector('.tests-md'), null);
  assert.equal(patternAct(w, 'card-title').value, 'Check');
});

// Commit patterns with the store xs: the newest scan gives p1 and c1. The scan starts 24 hours, 1 minute and 40 seconds
// (86,500,000 ms) before it ends, so its start and end are on two days in every time zone: the counts are of the start,
// when the engine reads them.
const closedScan = (xs, cards = [], clusterBatches = [], clusters = []) => {
  const d = twoProjects(), pat = (id) => ({ id, tier: 'LINT', severity: 'P2', summary: `${id} comes back`, target: 'lib/a.sh', baselinePerWeek: 1 });
  d.panels.tests.data.tests.patternScan = { latest: { id: 'scan-1', start: new Date(T0 - 90000000).toISOString(), end: new Date(T0 - 3500000).toISOString(),
    patterns: [pat('p1'), pat('c1')], cards, clusterBatches, selfHeals: { clusters } }, patterns: xs };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  return w;
};
async function startFiling(cards, families) {
  const w = closedScan([{ id: 'p1', status: 'proposed' }], cards, [], families);
  await settle();
  if (families) {
    workspace(w, 'Self-Heal Triage');
    assert.equal(pp(w).querySelectorAll('.tests-patterns-family').length, families.length, 'families outside the model sample disappeared');
    workspace(w, 'Proposals');
  }
  w.DASH_APP.update.setMe({ role: 'admin' });
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  pp(w).querySelector('[data-act="pattern-file"]').click();
  pp(w).querySelector('[data-act="pattern-file"]').click();
  await settle();
  const requests = () => w.posts.filter((p) => p.body.action === 'pattern-scan-file').map((p) => p.body);
  assert.equal(requests().length, 1, pSaid(w));
  return { w, answer, requests };
}

test('Commit patterns: filing 22 cards lost the first-wave prerequisite of the second request', async () => {
  const cards = Array.from({ length: 22 }, (_, i) => ({
    n: i + 1, title: `Check ${i + 1}`, body: 'Add a check.', pattern: 'p1',
    wave: i > 0 && i <= 15 ? 1 : 2, depends: i === 0 ? [16] : [],
  }));
  const families = Array.from({ length: 20 }, (_, i) => ({ id: `group-${i}`, count: 2, areaCount: 1 }));
  const { w, answer, requests } = await startFiling(cards.reverse(), families);
  // Filing used to lock local controls, so a collapsed spec could not be read until the request ended.
  assert.equal(patternAct(w, 'file').disabled, true);
  type(patternAct(w, 'search'), 'Check'); // Show Reset while keeping all 22 cards visible.
  for (const act of ['search', 'sort', 'reset', 'expand-specs', 'spec-copy', 'card', 'clear']) {
    assert.equal(patternAct(w, act).disabled, false, act);
  }
  assert.equal(pp(w).querySelectorAll('.vfy-kpi:enabled').length, 4);
  patternAct(w, 'preview').click();
  assert.ok(pp(w).querySelector('.tests-md'));
  // Switching projects before the first reply stopped filing and left an empty result.
  showAt(w, 'widgetshop');
  w.replies.control = reply('Card 22: #122');
  answer(reply('Card 16: #116'));
  await settle();
  assert.deepEqual(requests().map((p) => p.repo), ['sample', 'sample']);
  assert.match(pSaid(w), /Filed: Card 16: #116 Card 22: #122/);
  assert.deepEqual(requests().map((p) => p.args), [
    ['scan-1', '--cards', '2,3,4,5,6,7,8,9,10,11,12,13,14,15,16', '--queue'],
    ['scan-1', '--cards', '1,17,18,19,20,21,22', '--queue'],
  ]);
});

const filingCards = (length) => Array.from({ length }, (_, i) => ({ n: i + 1, title: 'Check', body: 'Add a check.', pattern: 'p1', wave: 1 }));

test('Commit patterns: matching reaches beyond Show more without expanding the default selection', async () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' }], filingCards(66));
  w.DASH_APP.update.setMe({ role: 'admin' });
  assert.match(patternAct(w, 'file').textContent, /50 cards/);
  patternAct(w, 'matching').click();
  assert.match(patternAct(w, 'file').textContent, /66 cards/);
  patternAct(w, 'card').click();
  patternAct(w, 'file').click();
  assert.match(patternAct(w, 'file').textContent, /file and queue 65 cards/);
  assert.equal(w.posts.length, 0);
  w.replies = { control: reply('Card 2: #32') };
  patternAct(w, 'file').click();
  await settle();
  assert.deepEqual(w.posts.flatMap(({ body }) => {
    assert.equal(body.args.at(-1), '--queue');
    return body.args[2].split(',').map(Number);
  }), filingCards(66).slice(1).map(c => c.n));
});

test('Commit patterns: a second request timeout hid 15 confirmed filings out of 22 selected cards', async () => {
  const { w, answer, requests } = await startFiling(filingCards(22));
  const filed = Array.from({ length: 15 }, (_, i) => `Card ${i + 1}: #${101 + i}`);
  w.replies.control = new Promise(() => {});
  answer(reply(filed.join('\n')));
  await settle();
  assert.equal(requests().length, 2);
  advance(w, 110000);
  await settle();
  assert.ok(pSaid(w).startsWith(`Filed: ${filed.join(' ')} Request 2: No answer from the Board. The change may not have been made.`), pSaid(w));
});

test('Commit patterns: a later refusal hid the cards already filed', async () => {
  const { w, answer, requests } = await startFiling(filingCards(31));
  w.replies.control = { ...reply('card 16 refused; nothing filed'), ok: false, status: 409 };
  answer(reply('Card 15: #115'));
  await settle();
  assert.match(pSaid(w), /Filed: Card 15: #115.*Request 2: Not done: .*card 16 refused; nothing filed/);
  assert.equal(requests().length, 2);
});

test('Commit patterns: a queue failure must not offer to file the created issue again', async () => {
  const { w, answer, requests } = await startFiling(filingCards(2));
  answer({ ...reply('Card 1: filed before as c123\nCard 2, wave 1: #123\nconveyor: #123 is filed, but could not be queued: release it'), ok: false, status: 409 });
  await settle();
  assert.match(pSaid(w), /#123 is filed, but could not be queued: release it/);
  assert.equal(patternAct(w, 'file').disabled, true);
  assert.equal(requests().length, 1);
});

test('Commit patterns: Drop sent departed ids and hid refusals away from the button', async () => {
  const d = snap(), data = d.panels.tests.data;
  data.healsOpen = ['h1', 'h2', 'h3'];
  data.tests.patternScan = { latest: { id: 'scan-1', patterns: [], cards: [],
    dropStale: [{ id: 'h1' }, { id: 'h2' }], selfHeals: { dropStale: [{ id: 'h3' }] },
    promoteHarm: [{ id: 'h1' }, { id: 'h2' }] } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w, toHeals(d));
  data.healsOpen = ['h2', 'h3'];
  next(w, toHeals(d)); await settle();
  workspace(w, 'Self-Heal Triage');
  const row = (kind) => pp(w).querySelector(`.tests-patterns-${kind} .tests-act-row`);
  const press = (kind) => row(kind).querySelector('button').click();
  assert.match(row('drop').textContent, /Drop 2 stale\/duplicate/);
  assert.equal(pp(w).querySelectorAll('.tests-patterns-drop input').length, 2);
  w.replies = { control: { ...reply('list locked'), ok: false, status: 409 } };
  const arm = (kind) => {
    const before = w.posts.length;
    patternAct(w, kind + '-clear').click();
    assert.equal(row(kind).querySelector('button').disabled, true);
    patternAct(w, kind + '-all').click();
    if (kind === 'harm') assert.equal(row(kind).querySelector('.btn-primary')?.textContent, 'Move 1 up to harm', 'Move looked quiet');
    press(kind);
    assert.equal(w.posts.length, before, 'first click sent ' + kind);
    assert.match(row(kind).textContent, /Click again/);
  };
  arm('drop');
  arm('drop');
  press('drop');
  assert.match(row('drop').textContent, /Dropping/);
  await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['drop', 'h2', 'h3']);
  assert.match(row('drop').textContent, /Not done: .*list locked/);
  w.replies.control = reply('filed one card');
  arm('harm'); press('harm');
  await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['harm', 'h2']);
  assert.match(row('harm').textContent, /filed one card/);
  assert.match(row('drop').textContent, /Drop 1 stale\/duplicate/);
});

test('Commit patterns: a refresh hid the armed batch question and a family sample could enter the batch', async () => {
  const d = snap(), data = d.panels.tests.data;
  data.healsOpen = ['first', 'second', 'sample'];
  data.tests.patternScan = { latest: { id: 'scan', patterns: [], cards: [],
    clusterBatches: [{ id: 'group1', area: 'lib', ids: ['first'] }, { id: 'group2', area: 'multi', ids: ['second'] }],
    selfHeals: { clusters: [{ id: 'race', sampleIds: ['first', 'sample'], count: 2, areaCount: 1 }],
      escalationRadar: { count: 28, files: [{ file: 'a.js', count: 28 }], families: [{ family: 'race', count: 28 }],
        areas: Array.from({ length: 7 }, (_, i) => ({ area: 'dir' + i, count: i + 1 })) } } } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w, toHeals(d));
  workspace(w, 'Self-Heal Triage');
  const bars = () => pp(w).querySelectorAll('[data-item="radar:areas"] progress');
  // The loose red lists lost the column boxes, total row counts and distinct colors.
  const box = cssRule('.tests-patterns-radar-row');
  assert.equal(box.background, 'var(--surface-2)');
  assert.equal(box.padding, '12px');
  assert.equal(box['border-radius'], '8px');
  assert.match(box.border, /solid/);
  for (const [kind, count, tone] of [['areas', 7, 'accent'], ['files', 1, 'bad'], ['families', 1, 'warn']]) {
    const sel = `[data-item="radar:${kind}"]`;
    const col = pp(w).querySelector(sel);
    assert.equal(col.querySelector('.board-label span').textContent, String(count));
    assert.ok(col.querySelector('progress'));
    assert.equal(cssRule(sel + ' progress')['accent-color'], `var(--${tone})`);
  }
  // The radar called past moves generic hits.
  assert.match(pp(w).querySelector('.tests-patterns-radar .chip').textContent, /28 moved to harm/);
  assert.equal(bars().length, 6);
  assert.equal(bars()[0].value, 7);
  patternAct(w, 'radar').click();
  assert.equal(bars().length, 7);
  pp(w).querySelector('.tests-patterns-family').click();
  assert.equal(pp(w).querySelectorAll('.tests-patterns-cluster').length, 1);
  const batch = () => patternAct(w, 'cluster-batch');
  batch().click();
  data.tests.patternScan.commitsSinceWatermark = 3;
  next(w, toHeals(d)); await settle();
  assert.match(batch().textContent, /Click again/);
  assert.equal(w.posts.some((p) => p.body.action === 'heals'), false);
  w.replies = { control: reply('Batch filed') };
  batch().click();
  await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['batch', 'lib', '--queue', 'first']);
  assert.match(pp(w).querySelector('.tests-patterns-cluster').textContent, /Batch cards filed/);
});

test('Commit patterns: File prevention card was active for members despite requiring an admin', async () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' }],
    [{ n: 1, title: 'Prevent p1', body: 'Add a check.', pattern: 'p1', proof: ['entry1'] }],
    [{ id: 'cluster1', area: 'tests', ids: ['entry1'] }]);
  await settle();
  workspace(w, 'Self-Heal Triage');
  patternAct(w, 'entries').click();
  assert.match(pp(w).querySelector('.vfy-drawer').textContent, /entry1.*Copy IDs/);
  const file = () => pp(w).querySelector('[data-act="pattern-cluster-file"]');
  assert.ok(file().classList.contains('btn-primary'), 'File prevention card looked quiet');
  w.DASH_APP.update.setMe({ role: 'member' });
  assert.equal(file().disabled, true);
  assert.equal(file().title, 'Only an admin can do this');
  w.DASH_APP.update.setMe({ role: 'admin' });
  assert.equal(file().disabled, false);
  assert.equal(file().title, '');
});

test('Commit patterns: a closed pattern leaves Proposals but keeps its reason in History and counts use the scan start date', () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' },
    { id: 'c1', status: 'closed', tier: 'LINT', severity: 'P2', summary: 'c1 comes back', closedReason: 'its target lib/a.sh is no longer in the project', closedAt: new Date(T0).toISOString() }]);
  const dr = pp(w).querySelector('.tests-patterns-drawer'), input = 'store p1 proposed and c1 closed, both of the newest scan';
  const tier = Array.from(dr.querySelectorAll('.tests-patterns-pattern')).map((x) => x.dataset.item);
  assert.deepEqual(tier, ['pattern:p1'], `${input}: the Lint tier`);
  const sum = pp(w).querySelector('.tests-patterns-mark').textContent;
  assert.match(sum, /· 1 pattern, 0 cards\./, `${input}: the drawer's summary counts the closed pattern: ${sum}`);
  const day = (t) => w.DASH_APP.stamp(t, { date: true, time: false });
  assert.notEqual(day(T0 - 90000000), day(T0 - 3500000), `${input}: the fixture's scan starts and ends on one day`);
  assert.equal(pp(w).querySelector('.vfy-tabs .vfy-utility').textContent, `Counts as of ${day(T0 - 90000000)}`, input);
  workspace(w, 'History');
  const row = pp(w).querySelector('[data-item="closed:c1"]');
  assert.match(row.textContent, /Closed.*its target lib\/a\.sh is no longer in the project/);
  assert.equal(row.lastElementChild.textContent, day(T0));
  assert.equal(row.querySelectorAll('input, button').length, 0, 'closed pattern has an action');
});

// Bugs it catches: after a refresh put the proposed p1 in the store as landed and c1 as closed, openOf() still kept
// landed p1 in its tier with its card checked (File 1 selected card) instead of hiding it, and once hidden the drawer
// said the scan found no pattern that comes back though it found two.
test('Commit patterns: a refresh that lands a pattern drops its checked card from File selected cards', async () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' }, { id: 'c1', status: 'proposed' }]), d = snap();
  const pt = (n) => ({ id: n, tier: 'LINT', severity: 'P2', summary: `${n} comes back`, target: 'lib/a.sh', baselinePerWeek: 1 });
  const at = new Date(T0).toISOString(), input = 'scan of p1 and c1 with p1\'s card 1 checked, then a store of p1 landed and c1 closed';
  const scan = { id: 'scan-2', start: new Date(T0 - 90000000).toISOString(), end: new Date(T0 - 3500000).toISOString(),
    patterns: [pt('p1'), pt('c1')], cards: [{ n: 1, title: 'A check for p1', body: 'Add the check.', pattern: 'p1' }] };
  const fileBtn = () => Array.from(pp(w).querySelectorAll('.tests-patterns-drawer button')).find((b) => /^File and queue \d+/.test(b.textContent));
  d.panels.tests.data.tests.patternScan = { latest: scan, patterns: [{ id: 'p1', status: 'proposed' }, { id: 'c1', status: 'proposed' }] };
  next(w, toHeals(d)); await settle();
  assert.equal(fileBtn().textContent, 'File and queue 1 card', `${input}: card 1 is not checked at first`);
  d.panels.tests.data.tests.patternScan = { latest: scan, patterns: [{ id: 'p1', status: 'landed', summary: 'p1 comes back' },
    { id: 'c1', status: 'closed', tier: 'LINT', severity: 'P2', summary: 'c1 comes back', closedReason: 'gone', closedAt: at }] };
  next(w, toHeals(d)); await settle();
  assert.equal(fileBtn(), undefined, input);
  assert.equal(pp(w).querySelector('.vfy-dock'), null, input);
  const dr = pp(w).querySelector('.tests-patterns-drawer');
  assert.doesNotMatch(dr.textContent, /found no pattern that comes back/, `${input}: the drawer says the scan found no pattern`);
  assert.match(dr.textContent, /Each pattern the scan found is closed or landed/, `${input}: the drawer does not say its patterns are closed or landed`);
});

test('Commit patterns: a dismissed pattern stays in Proposals and does not count as closed', () => {
  const w = closedScan([{ id: 'p1', status: 'proposed' }, { id: 'c1', status: 'dismissed', dismissReason: 'an accepted limit' }]);
  const input = 'store p1 proposed, c1 dismissed';
  assert.match(pp(w).querySelector('[data-item="pattern:c1"]').textContent, /Dismissed.*an accepted limit/, input);
  workspace(w, 'History');
  assert.match(pp(w).textContent, /Closed \(0\)/, input);
  assert.equal(pp(w).querySelectorAll('.tests-patterns-history tbody [data-item]').length, 0);
});

// Bug it catches (review of 3255, F1): a legacy proposal that the newest scan does not give, still proposed in the
// store, was on no part of the Board.
test('Commit patterns: History lists a proposed pattern that the newest scan omits', () => {
  const w = closedScan([{ id: 'legacy-x', status: 'proposed', tier: 'AREA-RULE', severity: 'P3', summary: 'legacy-x comes back', writtenAt: new Date(T0 - 7 * 86400000).toISOString(),
    filedEvidence: [{ signature: 'old evidence <img>' }] },
    ...Array.from({ length: 50 }, (_, i) => ({ id: 'new-' + i, status: 'proposed' })), { id: 'p1', status: 'proposed' }]);
  const input = 'store legacy-x proposed 7 days ago (not of the newest scan) and p1 proposed (of the newest scan)';
  workspace(w, 'History');
  assert.match(pp(w).textContent, /Earlier \(51\)/, input);
  assert.equal(pp(w).querySelectorAll('.tests-patterns-history tbody tr').length, 50);
  pp(w).querySelector('.sh-audit-pages button:last-child').click();
  const row = pp(w).querySelector('[data-item="earlier:legacy-x"]');
  assert.match(row.querySelector('details').textContent, /old evidence <img>/);
  assert.equal(row.querySelector('img'), null);
  assert.match(row.textContent, /legacy-x comes back.*Proposed/, input);
  assert.equal(row.lastElementChild.textContent, w.DASH_APP.stamp(T0 - 7 * 86400000, { date: true, time: false }));
});

// Snapshot with active tracked files, a deleted historical file (tracked false, removed false) and an Optimize-removed
// file (removed true), plus edits, a judge verdict and an Optimize filing on the deleted file.
function splitSnap() {
  const DELETED = 'conveyor/tests/deleted-old.test.sh', OPT_GONE = 'conveyor/tests/opt-merged.test.sh';
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const d = snap({ acts: [
    TA.rec({ id: TA.ID1, action: 'judge', file: DELETED, state: 'done', start: at(5), end: at(4), verdict: 'speed up', text: 'Slow setup.\nVERDICT: speed up' }),
    TA.rec({ id: TA.ID2, action: 'run', file: MERGE, state: 'done', start: at(2), end: at(1), result: 'ok', cpu: 12 }),
  ] });
  const t = d.panels.tests.data;
  t.tests.files.forEach((f) => { f.tracked = true; f.removed = false; });
  t.tests.files.push(
    { file: DELETED, tracked: false, removed: false, cpu: 15, median: 7, change: 1.14, timedRuns: 5, runsOnRecord: 5,
      runs: [{ cpu: 15, sec: 45, time: at(6), issue: 401, url: `${P}/401`, whole: false }],
      lastRun: { sec: 45, cpu: 15, clockPerCpu: 3, time: at(6) }, failedSteps: 1, flaky: 2, slower: true,
      failures: [{ time: at(6), issue: 401, url: `${P}/401`, verdict: 'flaky', cases: ['oldcase'] }],
      optimize: [{ issue: 402, url: `${P}/402`, state: 'closed', time: at(7) }],
      mutation: { state: 'done', at: at(8), sha: 'abc1234', killed: 3, of: 4, survived: [{ source: 'lib/old.sh', line: 12, kind: 'branch', before: 'if a', after: 'if b' }] } },
    { file: OPT_GONE, tracked: false, removed: true, cpu: 8, median: 8, change: 0, timedRuns: 4, runsOnRecord: 4,
      runs: [{ cpu: 8, sec: 9, time: at(9), issue: 403, url: `${P}/403`, whole: false }],
      lastRun: { sec: 9, cpu: 8, clockPerCpu: 1.1, time: at(9) }, failedSteps: 0, flaky: 1, slower: true,
      optimize: [{ issue: 404, url: `${P}/404`, state: 'landed', fix: 'merged', landed: at(8), time: at(9), into: [MERGE] }] },
  );
  // Snapshot totals include untracked non-removed rows (as tests.py builds them), so Explorer must count active files.
  t.tests.totals = { files: 4, slower: 2, steps: { count: 39, waitSec: 120, runSec: 3600 } };
  t.tests.edits = [
    { file: DELETED, card: 'c-del-1', issue: 401, time: at(6), removedAsserts: 1, changedExpected: 0, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0 },
    { file: MERGE, card: 'c-act-1', issue: 451, time: at(3), removedAsserts: 0, changedExpected: 1, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0 },
  ];
  t.flaky.push({ case: `${DELETED}: oldcase`, count: 2, issue: 499, files: [DELETED], off: true });
  return { d, DELETED, OPT_GONE };
}

// Bug it catches: deleted historical files (tracked false, removed false) appeared in the active File Explorer table,
// summary figures, filter counts, bulk selection, Tests destination badge, and ?fixfails= address actions, or
// Timed files counted active clock-time-only files (timedRuns 0) instead of CPU-timed active files.
test('File Explorer & Tests badge: exclude deleted historical files from active table, counts, selection, badge and fixfails', () => {
  const { d, DELETED, OPT_GONE } = splitSnap();
  const w = v2({ query: `?tab=tests&view=explorer&fixfails=${encodeURIComponent(DELETED)}` }); deliver(w, d);
  const rows = Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
  assert.equal(rows.includes(DELETED), false, 'deleted historical file must not appear in Explorer rows');
  assert.equal(rows.includes(OPT_GONE), false, 'Optimize-removed file must not appear in Explorer rows');
  assert.equal(rows.length, 3, 'Explorer shows only the 3 active tracked files');
  assert.equal(tp(w).querySelector('[data-figure="files"] .rules-big').textContent, '3', 'Timed files counts active files only');
  assert.equal(tp(w).querySelector('[data-figure="slower"] .rules-big').textContent, '1', 'Files slower than usual counts active files only');
  assert.equal(tp(w).querySelector('[data-figure="waits"] .rules-big').textContent, '1', 'Files that wait counts active files only');
  assert.equal(tp(w).querySelectorAll('.tests-figs .vfy-kpi').length, 5);
  assert.match(tp(w).querySelector('[data-figure="wait"]').textContent, /Slot Wait.*3% wait/);
  assert.match(tp(w).querySelector('[data-figure="run"]').textContent, /Run Time.*97% work/);
  assert.equal(tp(w).querySelectorAll('[data-act="filter"]').length, 15);
  assert.equal(tp(w).querySelector('[data-filter="all"]').textContent, 'All 3', 'All filter counts active files only');
  assert.equal(tp(w).querySelector('[data-filter="flaky"]').textContent, 'Flaky 1', 'Flaky filter counts active files only');
  assert.equal(w.document.querySelector('#nav-tests .nav-badge').textContent, '1', 'Tests badge counts only active tracked flaky/slower files');
  assert.equal(w.document.querySelector('#sub-explorer .sub-count').textContent, '3', 'File Explorer view figure counts active tracked files');
  // ?fixfails= for a deleted historical file must not open an active issue preview, and names the visible view label.
  assert.equal(tp(w).querySelector('.tests-preview'), null, 'fixfails on a deleted historical file must not open a preview');
  assert.match(said(w), /no longer tracked on main.*Edits, Removed & Actions/, 'fixfails on a deleted historical file directs user to Edits, Removed & Actions');
  // Selecting all in Explorer selects only the 3 active files.
  tp(w).querySelector('[data-act="select-all"]').click();
  assert.equal(tp(w).querySelector('.tests-selbar-count').textContent, '3 selected', 'select-all selects only active files');
  // An active file with clock time only (timedRuns 0) appears in Explorer without incrementing Timed files.
  const at = new Date(T0 - 3600000).toISOString();
  d.panels.tests.data.tests.files.push({
    file: 'conveyor/tests/wall-only.test.sh', tracked: true, removed: false, cpu: null, median: null, change: null,
    timedRuns: 0, runsOnRecord: 1, runs: [{ sec: 4, cpu: null, time: at, whole: false }],
    lastRun: { sec: 4, cpu: null, clockPerCpu: null, time: at }, failedSteps: 0, flaky: 0, slower: false,
  });
  next(w, d);
  assert.equal(tp(w).querySelectorAll('.tests-row').length, 4, 'wall-only active file appears in Explorer rows');
  assert.equal(tp(w).querySelector('[data-figure="files"] .rules-big').textContent, '3', 'Timed files excludes active files with timedRuns 0 (clock time only)');
});

test('History pages edits in batches of 50 without losing new rows on refresh', () => {
  const d = snap(), w = v2({ query: '?tab=tests&view=history' });
  const t = d.panels.tests.data.tests;
  t.edits = Array.from({ length: 51 }, (_, i) => ({ issue: i + 1, file: MERGE, removedAsserts: 1, time: d.updatedAt }));
  deliver(w, d);
  const edits = () => tp(w).querySelectorAll('.tests-edit');
  assert.equal(edits().length, 50);
  t.edits.push({ ...t.edits[0], issue: 52 });
  next(w, d);
  act(tp(w), 'list-more').click();
  assert.equal(edits().length, 52);
  assert.match(edits()[51].textContent, /#52/);
});

test('Timed Files clears the status filter and keeps the file search', () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  deliver(w, snap());
  act(tp(w), 'figure-slower').click();
  type(act(tp(w), 'search'), TA.X);
  act(tp(w), 'figure-files').click();
  assert.equal(tp(w).querySelector('[data-filter="all"]').getAttribute('aria-pressed'), 'true');
  assert.equal(tp(w).querySelectorAll('.tests-row').length, 1);
  assert.ok(rowOf(w, TA.X));
});

test('Explorer toolbar follows the header after filtering and clears hidden selections', () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  deliver(w, snap());
  const bar = () => tp(w).querySelector('.vfy-selbar');
  key(w, w.document.body, '/');
  assert.equal(w.document.activeElement, act(tp(w), 'search'));
  bar().children[0].click();
  assert.ok(act(tp(w), 'select-all').checked);
  act(tp(w), 'figure-slower').click();
  bar().children[1].click();
  assert.equal(act(tp(w), 'select-all').checked, false);
  act(tp(w), 'reset-filters').click();
  assert.ok(act(tp(w), 'select-all').indeterminate);
  bar().children[2].click();
  assert.equal(tp(w).querySelector('.tests-selbar'), null);
  assert.equal(TA.open(w, MERGE).querySelector('.output-copy').textContent, 'Copy path');
});

// Bug it catches: deleted historical files were either mixed into Removed by Optimize or dropped from History, or
// exposed selection checkboxes and active-file mutation buttons when inspected.
test('History view: shows deleted historical files read-only separate from Removed by Optimize, preserves edits and Recent actions', () => {
  const { d, DELETED, OPT_GONE } = splitSnap();
  const w = v2({ query: '?tab=tests&view=history' }); deliver(w, d);
  // History must distinguish review, savings and running work, and label each filter for its tab.
  const filter = () => tp(w).querySelector('.vfy-search').placeholder;
  assert.equal(filter(), 'Filter file or issue (/)');
  const localSearch = tp(w).querySelector('.vfy-search');
  key(w, w.document.body, '/');
  assert.equal(w.document.activeElement, localSearch, 'slash left Edits for the Board');
  assert.deepEqual(Array.from(tp(w).querySelectorAll('.vfy-kpi-top .chip'), (c) => c.className),
    ['chip chip-warn', 'chip chip-ok', 'chip chip-quiet', 'chip chip-info']);
  assert.equal(tp(w).querySelector('.vfy-kpi-top .chip-ok').textContent, 'Saved CPU');
  act(tp(w), 'tab-history-removed').click();
  assert.equal(filter(), 'Filter removed files (/)');
  const removedFiles = Array.from(tp(w).querySelectorAll('.tests-removed .tests-gone'), (el) => el.dataset.file);
  assert.deepEqual(removedFiles, [OPT_GONE], 'Removed by Optimize keeps only Optimize-removed files');
  assert.deepEqual(Array.from(tp(w).querySelectorAll('.tests-removed th'), th => th.textContent),
    ['Removed File', 'Action', 'Its last run', 'Its median', 'Landed', 'Destination / Coverage', 'Issue']);
  const removed = tp(w).querySelector('.tests-gone').cells;
  assert.equal(removed[2].textContent, '8.0 CPU s');
  assert.equal(removed[3].textContent, '8.0 CPU s');
  assert.match(removed[4].textContent, /2026/);
  // Test edits by cards preserves edits of deleted historical files.
  act(tp(w), 'tab-history-edits').click();
  const editFiles = Array.from(tp(w).querySelectorAll('.tests-edits .tests-edit'), (el) => el.dataset.file);
  assert.equal(editFiles.includes(DELETED), true, 'Test edits by cards keeps edits of deleted historical files');
  // Deleted from main shows tracked === false non-removed files with no checkboxes.
  act(tp(w), 'tab-history-deleted').click();
  const hist = tp(w).querySelector('.tests-historical');
  assert.match(hist.querySelector('.tests-archive-note').textContent, /excluded from File Explorer/);
  assert.deepEqual(Array.from(hist.querySelectorAll('th'), (th) => th.textContent), ['Historical File', 'Last Recorded CPU', 'Last Run', 'Note']);
  const cells = hist.querySelector('.tests-historical-row').cells;
  assert.equal(cells.length, 4, 'archive rows must not inherit Explorer columns');
  assert.match(cells[1].textContent, /^15(\.0)?s$/);
  assert.ok(cells[2].textContent && cells[2].textContent !== '—');
  const histRows = Array.from(hist.querySelectorAll('.tests-historical-row'), (r) => r.dataset.file);
  assert.deepEqual(histRows, [DELETED], 'Deleted from main lists only untracked non-removed files');
  assert.equal(hist.querySelectorAll('input[type="checkbox"]').length, 0, 'Deleted from main has no selection checkboxes');
  // Opening the historical row renders read-only runs, edits, judge report and mutation data with no mutation controls.
  hist.querySelector('[data-act="open"]').click();
  const detail = hist.querySelector('.tests-historical-open');
  assert.equal(detail.cells[0].colSpan, 4, 'the read-only drawer spans the archive columns');
  assert.match(detail.textContent, /Deleted from main: read-only history/, 'read-only notice is shown');
  const forbidden = ['judge', 'optimize', 'fix-failures', 'run', 'more', 'debug-case', 'flaky-back', 'optimize-verdict', 'stop'];
  forbidden.forEach((act) => assert.equal(detail.querySelector(`[data-act="${act}"]`), null, `read-only detail must not render ${act}`));
  // Timeline tab shows its run and test edit.
  detail.querySelector('[data-act="tab-timeline"]').click();
  const tl = hist.querySelector('.tests-historical-open [data-pane="timeline"]');
  assert.equal(tl.hidden, false, 'Timeline tab opens on historical row');
  assert.ok(tl.querySelector('[data-kind="runs"]'), 'historical Timeline shows past runs');
  assert.ok(tl.querySelector('[data-kind="edits"]'), 'historical Timeline shows past test edits');
  // Judge tab shows the past verdict and Copy, without Optimize with this verdict.
  hist.querySelector('.tests-historical-open [data-act="tab-judge"]').click();
  const jp = hist.querySelector('.tests-historical-open [data-pane="judge"]');
  assert.match(jp.textContent, /Verdict:.*speed up/, 'historical Judge tab shows past verdict');
  assert.ok(jp.querySelector('[data-act="copy"]'), 'historical Judge tab keeps read-only Copy');
  assert.equal(jp.querySelector('[data-act="optimize-verdict"]'), null, 'historical Judge tab omits Optimize with this verdict');
  // Recent actions keeps the Optimize filing for the deleted file and renders its name as plain text, not an Explorer goto button.
  act(tp(w), 'tab-history-actions').click();
  assert.equal(filter(), 'Filter actions (/)');
  const rec = tp(w).querySelector('.tests-results');
  const gotoFiles = Array.from(rec.querySelectorAll('[data-act="goto"]'), (b) => b.textContent);
  assert.equal(gotoFiles.includes(MERGE), true, 'active file in Recent actions keeps goto button');
  assert.equal(gotoFiles.includes(DELETED), false, 'deleted historical file in Recent actions has no Explorer goto button');
  assert.ok(rec.querySelector(`[data-item="optimize|402|${DELETED}"]`), 'Recent actions keeps Optimize filing of deleted historical file');
  Array.from(tp(w).querySelectorAll('.tests-filters button')).find(b => b.textContent === 'Optimize').click();
  assert.ok(tp(w).querySelector('[data-item^="optimize|"]'));
  assert.equal(tp(w).querySelector('.tests-result-row[data-id]'), null, 'Optimize must exclude Judge and Run');
  type(tp(w).querySelector('.vfy-search'), MERGE);
  const judge = () => [...tp(w).querySelectorAll('.tests-filters button')].find((b) => b.textContent === 'Judge');
  judge().click();
  act(tp(w), 'tab-history-edits').click();
  assert.deepEqual(Array.from(tp(w).querySelectorAll('.tests-edit'), (li) => li.dataset.file), [MERGE]);
  tp(w).querySelector('.vfy-kpis').lastChild.click();
  assert.equal(judge().getAttribute('aria-pressed'), 'true');
  assert.equal(tp(w).querySelector('.vfy-search').value, MERGE);
  assert.equal(tp(w).querySelector('[data-item^="optimize|"]'), null);
});

test('Bulk Optimize can open a cached KEEP plan behind a newer run without offering Build', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  const acts = [TA.rec({ id: TA.ID2, action: 'run', state: 'done', result: 'ok' }),
    TA.rec({ action: 'optimize', state: 'done', verdict: 'KEEP', slowOnPurpose: 'Check real deadlines',
      profile: { cases: [], fileCpu: null, wallSec: 8, confidence: 'file-only' } })];
  deliver(w, snap({ acts }));
  w.reply = reply(TA.ID1);
  rowOf(w, MERGE).querySelector('[data-act="select"]').click();
  tp(w).querySelector('[data-act="bulk-optimize"]').click();
  await settle();
  tp(w).querySelector('.tests-selbar-status [data-act="goto"]').click();
  const detail = TA.opened(w, MERGE);
  assert.match(detail.textContent, /No case times reported/);
  assert.equal(detail.querySelector('[data-act="plan-build"]'), null);
  detail.querySelector('[data-act="plan-mark"]').click();
  assert.equal(detail.querySelector('[data-act="slow-mark-field"]').value, 'Check real deadlines');
});

test('Bulk Optimize excludes a file removed from main before the request', async () => {
  const { d } = splitSnap();
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  w.reply = reply(TA.ID1);
  rowOf(w, MERGE).querySelector('[data-act="select"]').click();
  rowOf(w, TA.X).querySelector('[data-act="select"]').click();
  d.panels.tests.data.tests.files.find((f) => f.file === TA.X).tracked = false;
  next(w, d); await settle();
  tp(w).querySelector('[data-act="bulk-optimize"]').click();
  await settle();
  const posted = w.posts.filter((p) => p.url === 'control').map((p) => p.body);
  assert.equal(posted.length, 1);
  assert.equal(posted[0].action, 'testaction');
  assert.deepEqual([...posted[0].args], ['optimize-bulk', MERGE]);
});

// Track marks() computations per file via slowOnPurpose (read only in marks(); non-enumerable so JSON checks skip it).
function trackMarks(d) {
  const files = d.panels.tests.data.tests.files, reads = new Map(), purpose = new Map();
  files.forEach((f) => {
    reads.set(f.file, 0); purpose.set(f.file, '');
    Object.defineProperty(f, 'slowOnPurpose', {
      configurable: true, enumerable: false,
      get() { reads.set(f.file, reads.get(f.file) + 1); return purpose.get(f.file); },
    });
  });
  return { files, reads, purpose, reset: () => files.forEach((f) => reads.set(f.file, 0)) };
}

// Bug it catches: a single Tests table draw recomputed marks() repeatedly per file across countsOf(), shownOf(),
// Status sorting, fileChips(), notesOf() and opened row details, or kept stale cached marks across draws.
test('File Explorer: caches marks() to one computation per test entry per draw and clears on next draw', () => {
  const d = snap(), { files, reads, purpose, reset } = trackMarks(d);
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  // Initial draw computes marks() at most once per file despite countsOf, shownOf, sort and fileChips lookups.
  files.forEach((f) => assert.equal(reads.get(f.file), 1, `initial draw computed marks() ${reads.get(f.file)} times for ${f.file}`));
  // Opening a row and sorting by Status call marks()/look() in several places; each draw still computes once per file.
  reset();
  rowOf(w, MERGE).querySelector('[data-act="open"]').click();
  files.forEach((f) => assert.equal(reads.get(f.file), 1, `opened-row draw computed marks() ${reads.get(f.file)} times for ${f.file}`));
  reset();
  tp(w).querySelector('[data-act="sort-status"]').click();
  files.forEach((f) => assert.equal(reads.get(f.file), 1, `status-sort draw computed marks() ${reads.get(f.file)} times for ${f.file}`));
  // Changing a file's mark inputs and delivering a new draw clears the cache and reflects the updated mark.
  reset();
  purpose.set(MERGE, 'intentional long integration check');
  files.find((f) => f.file === MERGE).slower = false;
  next(w, d);
  files.forEach((f) => assert.equal(reads.get(f.file), 1, `refresh draw computed marks() ${reads.get(f.file)} times for ${f.file}`));
  assert.match(rowOf(w, MERGE).querySelector('.tests-status').textContent, /Slow on purpose/, 'refresh after cache clear shows updated Slow on purpose mark');
});

// Bug it catches: Explorer search input triggered a full synchronous table redraw on every keystroke instead of
// coalescing rapid typing, or failed to flush cleanly on clear, Enter submit or snapshot refresh while keeping focus and caret.
test('File Explorer: debounces rapid search redraws while preserving focus, caret, and flushing on clear, Enter and refresh', () => {
  const d = snap(), { reads, reset } = trackMarks(d);
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  const s = tp(w).querySelector('[data-act="search"]');
  const visible = () => Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
  const draws = () => reads.get(MERGE);

  // Focus search box and type rapidly: input value updates immediately without synchronous table redraws.
  reset();
  s.focus();
  for (const text of ['m', 'me', 'mer', 'merge']) {
    s.value = text;
    s.setSelectionRange(text.length, text.length);
    s.dispatchEvent(new w.Event('input'));
    advance(w, 40);
  }
  assert.equal(s.value, 'merge', 'input value reflects rapid keystrokes immediately');
  assert.equal(draws(), 0, 'rapid typing coalesces and does not redraw before debounce elapses');
  assert.equal(visible().length, 3, 'table has not redrawn before debounce window elapses');

  // Move caret inside the value before debounce fires to verify caret and focus survive the coalesced redraw.
  s.setSelectionRange(2, 2);
  advance(w, 120);
  assert.equal(draws(), 1, 'rapid keystrokes coalesce into a single table redraw');
  assert.deepEqual(visible(), [MERGE], 'debounced redraw filters table to matching rows');
  assert.equal(w.document.activeElement, s, 'debounced redraw preserves focus on search input');
  assert.equal(s.selectionStart, 2, 'debounced redraw preserves caret start position');
  assert.equal(s.selectionEnd, 2, 'debounced redraw preserves caret end position');

  // Clearing the search input flushes immediately without waiting for debounce.
  reset();
  s.value = '';
  s.setSelectionRange(0, 0);
  s.dispatchEvent(new w.Event('input'));
  assert.equal(draws(), 1, 'clearing search input flushes table redraw immediately');
  assert.equal(visible().length, 3, 'clearing search restores all rows immediately');
  assert.equal(w.document.activeElement, s, 'clear flush preserves focus on search input');

  // Pressing Enter flushes a pending debounced search immediately and cancels the timer.
  reset();
  s.value = 'x.test';
  s.setSelectionRange(6, 6);
  s.dispatchEvent(new w.Event('input'));
  assert.equal(draws(), 0, 'typing before Enter does not redraw synchronously');
  s.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  assert.equal(draws(), 1, 'Enter flushes pending search immediately');
  assert.deepEqual(visible(), [TA.X], 'Enter flush filters to matching file');
  assert.equal(w.document.activeElement, s, 'Enter flush preserves focus');
  assert.equal(s.selectionStart, 6, 'Enter flush preserves caret position');
  advance(w, 300);
  assert.equal(draws(), 1, 'cancelled debounce timer does not redraw again after Enter flush');

  // Snapshot refresh while a search edit is pending flushes the query cleanly without a duplicate timer redraw.
  reset();
  s.value = 'merge';
  s.setSelectionRange(3, 3);
  s.dispatchEvent(new w.Event('input'));
  assert.equal(draws(), 0, 'typing before snapshot refresh does not redraw synchronously');
  next(w, d);
  assert.equal(draws(), 1, 'snapshot refresh flushes pending search in one draw');
  assert.deepEqual(visible(), [MERGE], 'snapshot refresh applies pending search query');
  assert.equal(w.document.activeElement, s, 'snapshot refresh preserves focus on search input');
  assert.equal(s.selectionStart, 3, 'snapshot refresh preserves caret position');
  advance(w, 300);
  assert.equal(draws(), 1, 'cancelled debounce timer does not redraw again after snapshot refresh');
});

test('Commit patterns: a snapshot must not close specs, reset filters, or lose a focused dismissal and local edit', async () => {
  const d = snap(), data = d.panels.tests.data.tests;
  data.patternScan = { latest: { id: 'scan-1', start: new Date(T0).toISOString(),
    patterns: [{ id: 'p1', tier: 'LINT', severity: 'P1', summary: 'Repeat', target: 'a' }],
    cards: [{ ...filingCards(1)[0], body: '**Check** this', rule: 'Guard this.' }] } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' }); deliver(w, toHeals(d));
  w.DASH_APP.update.setMe({ role: 'admin' });
  const act = (name) => patternAct(w, name), editor = () => pp(w).querySelector('.tests-patterns-edit');
  assert.equal(pp(w).querySelectorAll('.vfy-kpi').length, 4);
  assert.equal(pp(w).querySelectorAll('.vfy-tabs button').length, 4);
  assert.ok(pp(w).querySelector('.vfy-scanbar [data-act="pattern-run"]'));
  assert.ok(pp(w).querySelector('.vfy-selbar'));
  assert.ok(pp(w).querySelector('.vfy-dock'));
  assert.equal(act('why'), null);
  assert.equal(pp(w).querySelector('.tests-md'), null);
  act('clear').click();
  assert.equal(act('file'), null);
  pp(w).querySelector('.vfy-selbar button').click();
  assert.equal(act('file').textContent, 'File and queue 1 card');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: '/', bubbles: true }));
  assert.equal(w.document.activeElement, act('search'));
  type(act('search'), 'missing');
  assert.equal(act('preview'), null);
  type(act('search'), 'Repeat');
  act('preview').click();
  assert.equal(pp(w).querySelector('.tests-md strong').textContent, 'Check');
  act('expand-specs').click();
  assert.equal(pp(w).querySelector('.tests-md'), null);
  act('expand-specs').click();
  editor().open = true;
  // The title and Edited chip lagged behind typing, and reverting both fields left a false Edited chip.
  const edited = () => pp(w).querySelector('.vfy-meta').textContent.includes('Edited');
  act('card-title').focus();
  type(act('card-title'), 'Draft');
  assert.match(pp(w).querySelector('.tests-patterns-title').textContent, /Draft/);
  assert.equal(edited(), true);
  // Removing the only search match used to drop the editor and send the next keystroke elsewhere.
  act('search').focus();
  type(act('search'), 'Draft');
  const title = act('card-title');
  title.focus();
  type(title, 'Draf');
  assert.equal(w.document.activeElement, title);
  data.patternScan.commitsSinceWatermark = 8;
  next(w, toHeals(d)); await settle();
  assert.equal(w.document.activeElement, title);
  assert.equal(title.value, 'Draf');
  act('search').focus();
  type(act('search'), 'Repeat');
  type(act('card-body'), 'Changed');
  type(act('card-title'), 'Check');
  assert.equal(edited(), true);
  type(act('card-body'), '**Check** this');
  assert.equal(edited(), false);
  type(act('card-title'), 'Local title');
  act('dismiss').click();
  const reason = act('why');
  type(reason, 'Accepted');
  data.patternScan.commitsSinceWatermark = 9;
  next(w, toHeals(d)); await settle();
  assert.equal(w.document.activeElement, reason);
  assert.equal(act('why').value, 'Accepted');
  assert.equal(act('search').value, 'Repeat');
  assert.equal(editor().open, true);
  assert.equal(act('card-title').value, 'Local title');
  assert.ok(pp(w).querySelector('.tests-md'));
  assert.equal(act('dismiss').textContent, 'Confirm dismiss');
  assert.equal(w.posts.some((p) => p.body.action === 'pattern-scan-dismiss'), false);
  w.replies = { control: reply('Dismissed') };
  act('dismiss').click();
  await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['scan-1', 'p1', '--why', 'Accepted']);
});

// Shared assertions for Optimize drafts: Python char length <= 2500 (and UTF-16 <= 2500), printable lines (matches
// Python str.isprintable(): no Unicode C* or non-ASCII Z* chars), updated guidance, engine-parsed lines, safe quoting,
// and exactly one ## Done when section with at most 3 bullets.
function assertOptimizeDraft(title, body, file, { verdict = null, label = 'Optimize' } = {}) {
  assert.equal(title, `Optimize the test file ${file}`, `${label}: title keeps engine OPTIMIZE prefix`);
  assert.ok(body.length <= 2500, `${label}: UTF-16 length ${body.length} exceeds 2500`);
  assert.ok(Array.from(body).length <= 2500, `${label}: Unicode char length ${Array.from(body).length} exceeds 2500`);
  for (const [i, line] of body.split('\n').entries()) {
    assert.equal(/[\p{C}\p{Z}]/u.test(line.replace(/ /g, '')), false, `${label}: line ${i + 1} has non-printable char: ${JSON.stringify(line)}`);
  }
  assert.match(body, /find the real CPU or wall-time bottleneck first/i, `${label}: missing bottleneck-first opening`);
  assert.match(body, /Map every case to its protected behavior, failure mode, and real caller/, `${label}: missing invariant-mapping instruction`);
  assert.match(body, /Delete or merge a case only when another test already proves that behavior/, `${label}: missing redundancy-versus-rebuild instruction`);
  assert.match(body, /Do not weaken assertions, skip required process, concurrency, or error paths, bypass the real caller, or copy production logic/, `${label}: missing constraint instruction`);
  assert.match(body, /^[\s*_>-]*Last runs, newest first:.*(?:\d+(?:\.\d+)? CPU s|none)/m, `${label}: missing engine-parsed recent-runs line`);
  if (verdict) {
    assert.match(body, new RegExp(`^The judge's verdict \\(.*\\):\\s*${verdict}\\.$`, 'm'), `${label}: missing engine-parsed judge-verdict line for ${verdict}`);
  }
  // No code fence in a quote (fences.py QFENCE) and no unfenced code fence anywhere in the body.
  assert.doesNotMatch(body, /^ {0,3}>[ \t>]*(?:(?:[-*+]|[0-9]{1,9}[.)])[ \t]+[ \t>]*)*(?:`{3}|~{3})/m, `${label}: quoted code fence breaks fences.py`);
  assert.doesNotMatch(body, /^ {0,3}(?:`{3}|~{3})/m, `${label}: unfenced code fence in draft body`);
  // Exactly one ## Done when heading across the whole body, with 1 to 3 bullets under it.
  const headings = body.split('\n').filter((l) => /^#{1,2}\s+Done when\s*$/i.test(l));
  assert.equal(headings.length, 1, `${label}: expected exactly one Done when heading, found ${headings.length}`);
  const after = body.slice(body.search(/^#{1,2}\s+Done when\s*$/im)).split('\n').slice(1);
  const nextHead = after.findIndex((l) => /^#{1,2}\s/.test(l));
  const bullets = (nextHead >= 0 ? after.slice(0, nextHead) : after).filter((l) => /^\s*[-*+]\s+\S/.test(l));
  assert.ok(bullets.length >= 1 && bullets.length <= 3, `${label}: expected 1..3 Done-when bullets, got ${bullets.length}`);
  assert.equal(bullets.length, 3, `${label}: Optimize draft emits three Done-when bullets`);
}

test('Optimize waits for Build, shows live and inconclusive measurements, and keeps the mark editable', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  deliver(w, snap());
  const detail = TA.open(w, MERGE), find = (name) => detail.querySelector('[data-act="' + name + '"]');
  const requests = () => w.posts.filter((p) => p.url === 'control').map(({ body }) => [body.action, ...body.args]);
  w.reply = reply(TA.ID1);
  find('optimize').click();
  await settle();
  assert.deepEqual(requests(), [['testaction', 'optimize', MERGE]]);
  const plan = TA.rec({ action: 'optimize', hasText: true, text: undefined });
  next(w, snap({ acts: [plan] }));
  assert.match(detail.textContent, /Running:/);
  // A multiline cause longer than the server limit used to prefill a reason Save would reject.
  const rootCause = 'setup.sh:42\n' + 'x'.repeat(350);
  Object.assign(plan, { state: 'done', verdict: 'OPTIMIZE', rootCause,
    profile: { fileCpu: 11, wallSec: 8, confidence: 'per-case', cases: [
      { case: 'checkout', sec: 7, cpu: 6 }, { case: 'cleanup', sec: 5, cpu: null }] },
    levers: ['Reuse `setup`'], permittedHelpers: ['setup.sh'], invariants: ['Keep isolation'],
    expectedSavings: { cpu: '2–3 s', wall: '1–2 s' }, challengerNotes: { disposition: 'REVISE', objections: ['Reset state'] } });
  const d = snap({ acts: [plan] });
  // Floating-point sums in paired medians must not spill extra digits into the proof.
  const base = { cpu: 11, caseSec: 0.1 + 0.2, wallSec: 0.1 + 0.7 }, change = { cpu: 9, caseSec: 0.2, wallSec: 0.6 };
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).optimize = [{ issue: 480, state: 'blocked',
    speed: { outcome: 'inconclusive', medians: { base, change }, pairs: [2, -1, 3, -2, 2].map((delta) => ({ delta })) } }];
  next(w, d);
  for (const fact of ['Optimize Plan', '11 CPU s', '12 s sum', '8 s file wall', 'per-case', 'checkout (7 s, 6 CPU s)',
    'setup.sh:42', 'Reuse', 'Permitted helpers', '2–3 s', '1–2 s', 'Keep isolation', 'REVISE', 'Reset state',
    'inconclusive', '11 → 9', '0.3 → 0.2', '0.8 → 0.6', '2, -1, 3, -2, 2']) {
    assert.ok(detail.querySelector('.tests-box').textContent.includes(fact), fact);
  }
  find('plan-keep').click();
  assert.equal(find('plan-build'), null);
  find('plan-show').click();
  find('plan-mark').click();
  assert.equal(find('slow-mark-field').value, 'setup.sh:42 ' + 'x'.repeat(287) + '…');
  type(find('slow-mark-field'), 'Deliberate isolation');
  find('slow-mark-save').click();
  await settle();
  find('plan-build').click();
  await settle();
  assert.deepEqual(requests().slice(1), [['test-settings', 'slow-mark', MERGE, 'Deliberate isolation'], ['optimize-plan', 'build', TA.ID1]]);
});

test('Optimize drafts: Judge non-stabilise verdict retains guidance and engine-parsed lines', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const d = snap({ acts: [
    TA.rec({ id: TA.ID1, action: 'judge', file: MERGE, state: 'done', start: at(2), end: at(1), verdict: 'speed up',
      text: 'Bottleneck: repeated git init per case.\nVERDICT: speed up' }),
  ] });
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);

  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="tab-judge"]').click();
  detail.querySelector('[data-act="optimize-verdict"]').click();
  assertOptimizeDraft(
    detail.querySelector('[data-act="issue-title"]').value,
    detail.querySelector('[data-act="issue-body"]').value,
    MERGE,
    { verdict: 'speed up', label: 'Judge Optimize with this verdict' },
  );
  detail.querySelector('[data-act="issue-cancel"]').click();
});

// Bug it catches: updating draftIssue affected the separate draftFix stabilize route (row Fix failures or Judge
// "Optimize with this verdict" when verdict is stabilize), leaking Optimize guidance or title into Fix failures drafts.
test('Optimize drafts: Fix failures and Judge stabilise verdict stay on the separate draftFix route', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const d = snap({ acts: [
    TA.rec({ id: TA.ID1, action: 'judge', file: MERGE, state: 'done', start: at(2), end: at(1), verdict: 'stabilise',
      causes: [{ case: 'mergeclean', kind: 'timing', reason: 'raced on lock release' }],
      text: 'CAUSE: mergeclean | timing | raced on lock release\nVERDICT: stabilise' }),
  ] });
  const mf = d.panels.tests.data.tests.files.find((f) => f.file === MERGE);
  mf.failures = [{ time: at(3), issue: 480, url: `${P}/480`, verdict: 'flaky', cases: ['mergeclean'] }];
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);

  const checkFix = (label) => {
    const detail = TA.opened(w, MERGE);
    const title = detail.querySelector('[data-act="issue-title"]').value;
    const body = detail.querySelector('[data-act="issue-body"]').value;
    assert.equal(title, `Fix the failures of the test file ${MERGE}`, `${label}: title stays on draftFix`);
    assert.match(body, /^Make this test file succeed reliably/, `${label}: body starts with draftFix opening`);
    assert.doesNotMatch(body, /How to work:/, `${label}: Optimize instructions must not leak into draftFix`);
    assert.match(body, /CAUSE: mergeclean \| timing \| raced on lock release/, `${label}: keeps judge CAUSE line`);
    assert.match(body, /succeed in 10 runs in a row/, `${label}: keeps draftFix Done-when`);
  };

  // Row Fix failures button.
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="fix-failures"]').click();
  checkFix('row Fix failures');
  detail.querySelector('[data-act="issue-cancel"]').click();

  // Judge tab "Optimize with this verdict" when verdict is stabilize.
  detail.querySelector('[data-act="tab-judge"]').click();
  // The saved verdict leaked its British spelling into the chip.
  assert.match(detail.querySelector('.tests-verdict').textContent, /Verdict: stabilize/);
  detail.querySelector('[data-act="optimize-verdict"]').click();
  checkFix('Judge stabilise verdict');
});

// Bug it catches: max dynamic evidence (many runs, hollow cases, surviving mutants, and long judge text with fences,
// headings, control chars, non-ASCII spaces, and emoji) overflowed the 2500-char cap, dropped the verdict line or
// ## Done when, emitted non-printable lines, or let quoted fences/headings break ## Done when.
test('Optimize drafts: enforces 2500-char printable budget at max evidence and safely quotes judge fences and headings', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const makeSnap = ({ heavyLists }) => {
    const judgeText = [
      'A'.repeat(1200),
      '```bash',
      '## Done when',
      '- fake bullet inside backtick fence',
      '```',
      '~~~sh',
      '> ```',
      '## Done when',
      '- fake bullet inside tilde fence',
      '~~~',
      `tab\tcr\rnbsp\u00a0lsep\u2028esc\x1bemoji🚀`,
      'Final bottleneck: repeated repo clone per case.',
      'VERDICT: merge',
    ].join('\n');
    const d = snap({ acts: [
      TA.rec({ id: TA.ID1, action: 'judge', file: MERGE, state: 'done', start: at(2), end: at(1), verdict: 'merge', text: judgeText }),
    ] });
    const mf = d.panels.tests.data.tests.files.find((f) => f.file === MERGE);
    if (heavyLists) {
      mf.runs = Array.from({ length: 35 }, (_, i) => ({ cpu: 10 + i * 0.1, sec: 20 + i, time: at(i + 1), issue: 1000 + i, whole: false }));
      mf.hollow = Array.from({ length: 20 }, (_, i) => ({
        case: `hollow_case_${i}`, kind: 'no-assert', reason: `reason\t${i}\u00a0with \`\`\` fence and ${'x'.repeat(60)}`,
      }));
      mf.mutation = {
        state: 'done', at: at(3), sha: 'abc1234', killed: 1, of: 21,
        survived: Array.from({ length: 20 }, (_, i) => ({
          source: `conveyor/lib/mod_${i}.sh`, line: 10 + i, kind: 'branch',
          before: `if\t[ a\u00a0= ${i} ]`, after: `if [ a\u200b!= ${i} ]`,
        })),
      };
    } else {
      mf.hollow = [];
      mf.mutation = null;
    }
    return d;
  };

  // Scenario A: max runs + hollow cases + surviving mutants + long hostile judge text.
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, makeSnap({ heavyLists: true }));
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="tab-judge"]').click();
  detail.querySelector('[data-act="optimize-verdict"]').click();
  const titleA = detail.querySelector('[data-act="issue-title"]').value;
  const bodyA = detail.querySelector('[data-act="issue-body"]').value;
  assertOptimizeDraft(titleA, bodyA, MERGE, { verdict: 'merge', label: 'max evidence' });
  detail.querySelector('[data-act="issue-cancel"]').click();

  // Scenario B: long hostile judge text included and tail-truncated inside the 2500-char cap.
  next(w, makeSnap({ heavyLists: false }));
  detail.querySelector('[data-act="tab-judge"]').click();
  detail.querySelector('[data-act="optimize-verdict"]').click();
  const titleB = detail.querySelector('[data-act="issue-title"]').value;
  const bodyB = detail.querySelector('[data-act="issue-body"]').value;
  assertOptimizeDraft(titleB, bodyB, MERGE, { verdict: 'merge', label: 'truncated hostile judge text' });
  assert.match(bodyB, /^The end of its text:$/m, 'judge text heading included when room exists');
  assert.match(bodyB, /^> …/m, 'truncated judge output opens with quoted ellipsis');
  assert.match(bodyB, /Final bottleneck: repeated repo clone per case\./, 'tail of judge output is preserved');
  // Every line between "The end of its text:" and "## Done when" starts with ">".
  const bLines = bodyB.split('\n');
  const qStart = bLines.indexOf('The end of its text:') + 1;
  const qEnd = bLines.indexOf('## Done when') - 1;
  assert.ok(qEnd > qStart, 'quoted judge block has content before ## Done when');
  for (let i = qStart; i < qEnd; i += 1) {
    assert.ok(bLines[i].startsWith('>'), `quoted judge line ${i + 1} does not start with '>': ${JSON.stringify(bLines[i])}`);
  }
});

// Bug it catches: marks() scanned spine.files and testActions.actions linearly for every file on every draw (O(N*S + N*M)),
// or failed to preserve empty-array hollow: [] precedence over older judges and snapshot f.hollow, or broke outside-draw hollowOf().
test('File Explorer: builds per-draw spine and hollow-judge indexes once per draw and preserves empty-array hollow precedence', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const E2E = 'conveyor/tests/e2e.test.sh';
  const ID3 = '333333333333';
  const actsArr = [
    TA.rec({ id: '444444444444', action: 'judge', file: MERGE, state: 'running', start: at(1), hollow: [{ case: 'run_m', kind: 'no-assert' }] }),
    TA.rec({ id: '555555555555', action: 'judge', file: MERGE, state: 'done', start: at(2), end: at(2), hollow: null }),
    TA.rec({ id: TA.ID1, action: 'judge', file: MERGE, state: 'done', start: at(3), end: at(3), verdict: 'keep', hollow: [] }),
    TA.rec({ id: TA.ID2, action: 'judge', file: MERGE, state: 'done', start: at(5), end: at(5), verdict: 'speed up', hollow: [{ case: 'old_m', kind: 'no-assert' }] }),
    TA.rec({ id: ID3, action: 'judge', file: TA.X, state: 'done', start: at(4), end: at(4), verdict: 'speed up',
      hollow: [{ case: 'judge_x', kind: 'no-assert', reason: 'judge found it' }] }),
  ];
  const d = snap({ acts: actsArr });
  const spineFiles = [{ file: MERGE, sec: 12 }, { file: TA.X, sec: 2 }];
  d.panels.tests.data.tests.spine = { files: spineFiles, total: 14, runs: true };
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).hollow = [{ case: 'snap_m', kind: 'no-assert', reason: 'stale cheap check' }];
  d.panels.tests.data.tests.files.find((f) => f.file === TA.X).hollow = [];
  d.panels.tests.data.tests.files.find((f) => f.file === E2E).hollow = [{ case: 'snap_e', kind: 'no-assert', reason: 'cheap check' }];

  let spineReads = 0, actReads = 0;
  // Count element reads of spine.files[0].file (spineOff only checks spine.files.length) and testActions.actions.
  Object.defineProperty(spineFiles[0], 'file', {
    configurable: true, enumerable: true,
    get() { spineReads += 1; return MERGE; },
  });
  Object.defineProperty(d.panels.tests.data.testActions, 'actions', {
    configurable: true, enumerable: true,
    get() { actReads += 1; return actsArr; },
  });

  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  // Trigger a redraw with all 3 files: indexes are built once per draw (not once per file).
  spineReads = 0; actReads = 0;
  tp(w).querySelector('[data-act="sort-status"]').click();
  assert.equal(spineReads, 1, `spine.files[0].file read ${spineReads} times in one draw across 3 files (expected 1 index build)`);
  assert.equal(actReads, 1, `testActions.actions read ${actReads} times in one draw across 3 files (expected 1 index build)`);

  const chips = (file) => Array.from(rowOf(w, file).querySelectorAll('.tests-status .chip'), (c) => c.textContent.trim());
  assert.equal(chips(MERGE).includes('Spine'), true, 'MERGE gets Spine chip from spineIndex');
  assert.equal(chips(MERGE).includes('Hollow'), false, 'first done judge hollow: [] overrides older judge and snapshot hollow');
  assert.equal(chips(TA.X).includes('Spine'), true, 'TA.X gets Spine chip from spineIndex');
  assert.equal(chips(TA.X).includes('Hollow'), true, 'TA.X gets Hollow chip from done judge hollow');
  assert.equal(chips(E2E).includes('Spine'), false, 'non-spine file has no Spine chip');
  assert.equal(chips(E2E).includes('Hollow'), true, 'file without qualifying judge falls back to snapshot hollow');

  // Outside-draw fallback: Fix hollow cases runs draftHollow -> hollowOf() outside drawTests().
  const detailX = TA.open(w, TA.X);
  detailX.querySelector('[data-act="fix-hollow"]').click();
  assert.match(detailX.querySelector('[data-act="issue-body"]').value, /HOLLOW: judge_x \| no-assert \| judge found it/,
    'outside-draw hollowOf() fallback reads the qualifying judge hollow case');
  assert.equal(TA.open(w, MERGE).querySelector('[data-act="fix-hollow"]'), null,
    'MERGE cleared by hollow: [] does not offer Fix hollow cases');
});

// Bug it catches: non-table Tests views (map, reset, history) ran countsOf(files) and marks() across all active
// test files on every draw even though only File Explorer displays counts or uses S.filter.
test('Non-table Tests views: skip countsOf(files) on map, reset and history, and normalize filter on Explorer', () => {
  const d = snap(), { files, reads, reset } = trackMarks(d);
  const w = v2({ query: '?tab=tests&view=map' }); deliver(w, d);
  files.forEach((f) => assert.equal(reads.get(f.file), 0, `map view computed marks() ${reads.get(f.file)} times for ${f.file}`));

  for (const sub of ['reset', 'history']) {
    reset();
    w.document.querySelector(`#subribbon [data-sub="${sub}"]`).click();
    files.forEach((f) => assert.equal(reads.get(f.file), 0, `${sub} view computed marks() ${reads.get(f.file)} times for ${f.file}`));
  }

  // Switching to Explorer computes marks() once per file and enables filtering.
  reset();
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  files.forEach((f) => assert.equal(reads.get(f.file), 1, `explorer view computed marks() ${reads.get(f.file)} times for ${f.file}`));
  tp(w).querySelector('[data-filter="slower"]').click();
  assert.equal(tp(w).querySelector('[data-filter="slower"]').getAttribute('aria-pressed'), 'true');

  // On a non-table view, a snapshot update where no file is slower skips countsOf(files); returning to Explorer resets S.filter.
  w.document.querySelector('#subribbon [data-sub="map"]').click();
  reset();
  d.panels.tests.data.tests.files.forEach((f) => { f.slower = false; });
  next(w, d);
  files.forEach((f) => assert.equal(reads.get(f.file), 0, `map refresh computed marks() ${reads.get(f.file)} times for ${f.file}`));
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  assert.equal(tp(w).querySelector('[data-filter="all"]').getAttribute('aria-pressed'), 'true',
    'returning to Explorer normalizes stale S.filter back to all');
});

// Bug it catches: expanded test rows eagerly constructed all 4 tab panes (overview, timeline, judge, mutation) even though
// 3 panes were hidden, or broke Timeline (N) counts, ARIA bindings, arrow-key navigation, drafts, or scroll restoration.
test('Expanded row tabs: lazily constructs only the active pane while preserving counts, ARIA, keyboard nav, drafts and scroll', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const d = snap({ acts: [
    TA.rec({ id: TA.ID1, action: 'judge', file: MERGE, state: 'done', start: at(2), end: at(1), verdict: 'speed up',
      causes: [{ case: 'mergeclean', kind: 'setup', reason: 'clones repo each time' }],
      text: 'Slow setup.\nVERDICT: speed up' }),
  ] });
  const mf = d.panels.tests.data.tests.files.find((f) => f.file === MERGE);
  mf.optimize = [{ issue: 480, url: `${P}/480`, state: 'open', time: at(4) }];
  mf.mutation = { state: 'done', at: at(5), sha: 'abc1234', killed: 2, of: 3,
    survived: [{ source: 'conveyor/lib/merge.sh', line: 42, kind: 'branch', before: 'if a', after: 'if b' }] };
  d.panels.tests.data.tests.edits = [
    { file: MERGE, card: 'c-1', issue: 481, time: at(3), removedAsserts: 1, changedExpected: 0, skipsAdded: 0, timeoutsRaised: 0, casesDeleted: 0 },
  ];
  // Expected Timeline count: mf.runs.length + 1 optimize + 1 edit + 1 done judge.
  const expectedTl = mf.runs.length + 3;

  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  const detail = TA.open(w, MERGE);
  const pane = (k) => detail.querySelector(`[data-pane="${k}"]`);
  const tab = (k) => detail.querySelector(`[data-act="tab-${k}"]`);
  const assertOnlyActive = (active) => {
    assert.equal(tab('timeline').textContent, `Timeline (${expectedTl})`, `Timeline count on ${active} tab`);
    for (const k of ['overview', 'timeline', 'judge', 'mutation']) {
      const p = pane(k), t = tab(k);
      assert.ok(p && t, `pane and tab exist for ${k}`);
      assert.equal(p.getAttribute('role'), 'tabpanel');
      assert.equal(p.getAttribute('aria-labelledby'), t.id);
      assert.equal(t.getAttribute('aria-controls'), p.id);
      assert.equal(t.getAttribute('aria-selected'), String(k === active));
      assert.equal(p.hidden, k !== active, `pane ${k} hidden state when ${active} is active`);
      if (k === active) assert.ok(p.childNodes.length > 0, `active pane ${k} is populated`);
      else assert.equal(p.childNodes.length, 0, `inactive pane ${k} stays empty when ${active} is active`);
    }
  };

  // Initial Overview tab: only overview is constructed; open Optimize draft and edit it.
  assertOnlyActive('overview');
  assert.ok(pane('overview').querySelector('.tests-overview'));
  detail.querySelector('[data-act="tab-judge"]').click();
  detail.querySelector('[data-act="optimize-verdict"]').click();
  type(detail.querySelector('[data-act="issue-body"]'), 'Edited custom draft body');

  // Click Judge tab: Judge pane builds; overview/timeline/mutation are empty; scroll position survives refresh.
  tab('judge').click();
  assertOnlyActive('judge');
  assert.match(pane('judge').textContent, /Verdict:.*speed up/);
  assert.ok(pane('judge').querySelector('.tests-causes'), 'Judge tab renders failure causes when active');
  pane('judge').scrollTop = 95;
  next(w, d);
  assert.equal(pane('judge').scrollTop, 95, 'active pane scrollTop is restored across refresh');

  // ArrowRight from Judge tab moves to Mutation tab and lazily builds it.
  tab('judge').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }));
  assertOnlyActive('mutation');
  assert.ok(pane('mutation').querySelector('.tests-survivor'), 'Mutation tab renders survivors when active');

  // ArrowLeft twice moves to Timeline tab and builds all events.
  tab('mutation').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
  tab('judge').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
  assertOnlyActive('timeline');
  assert.equal(pane('timeline').querySelectorAll('.tests-tl-item').length, expectedTl, 'Timeline renders all events when active');

  // ArrowLeft back to Overview rebuilds overview and preserves the edited Optimize draft.
  tab('timeline').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }));
  assertOnlyActive('overview');
  assert.equal(detail.querySelector('[data-act="issue-body"]').value, 'Edited custom draft body',
    'Optimize draft body survives switching away from Overview and back');
});

test('a judge reason and Optimize evidence load without Show output even when the draft opens during the read', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  deliver(w, snap({ acts: [TA.rec({ action: 'judge', file: MERGE, state: 'done', verdict: 'split', hasText: true, text: undefined })] }));
  const reason = 'Each case rebuilds the same fixture.';
  w.fetch = async () => ({ ok: true, json: async () => ({ text: reason + '\nVERDICT: split' }) });
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="tab-judge"]').click();
  detail.querySelector('[data-act="optimize-verdict"]').click();
  await settle();
  assert.equal(detail.querySelector('.tests-diag-why').textContent, reason);
  assert.ok(detail.querySelector('[data-act="issue-body"]').value.includes(reason));
});

test('Fix failures includes the failed output without first opening its disclosure', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' }), d = snap();
  const f = d.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  f.failures = [{ time: new Date(T0).toISOString(), issue: 480, verdict: 'main', cases: ['mergeclean'], tailId: 'a'.repeat(64) }];
  deliver(w, d);
  w.fetch = async () => ({ ok: true, json: async () => ({ text: 'missing fixture' }) });
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="fix-failures"]').click();
  await settle();
  assert.match(detail.querySelector('[data-act="issue-body"]').value, /> missing fixture/);
});

test('a running log follows the next part and a late read cannot replace the final output', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  const action = TA.rec({ action: 'run', file: MERGE, hasText: true, text: undefined });
  // Log growth changes the feed revision while the running action's metadata stays the same.
  const part = (state, rev) => ({ ...snap({ acts: [{ ...action, state }] }), revs: { tests: rev } });
  deliver(w, part('running', 1));
  let late;
  const response = (text) => ({ ok: true, json: async () => ({ text }) });
  w.fetch = async () => response('partial log');
  TA.open(w, MERGE).querySelector('[data-act="show-output"]').click();
  await settle();
  assert.match(tp(w).textContent, /partial log/);
  w.fetch = () => new Promise((resolve) => { late = resolve; });
  next(w, part('running', 2));
  assert.equal(typeof late, 'function', 'the second running revision must start a log read');
  w.fetch = async () => response('complete log');
  next(w, part('done', 3));
  await settle();
  late(response('late partial log'));
  await settle();
  assert.match(tp(w).textContent, /complete log/);
  assert.doesNotMatch(tp(w).textContent, /partial log/);
});

test('a completed action without inline text reads its log on click', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' }), calls = [];
  const action = TA.rec({ state: 'done', action: 'run', hasText: true, text: undefined });
  const d = snap({ acts: [action] });
  deliver(w, d);
  w.fetch = async (url) => { calls.push(url); return { ok: true, json: async () => ({ text: 'test run log' }) }; };
  const detail = TA.open(w, MERGE);
  assert.equal(calls.length, 0);
  detail.querySelector('[data-act="show-output"]').click();
  await settle();
  assert.deepEqual(calls, [`part?repo=${d.panels.tests.data.repo}&tab=tests&output=${action.id}`]);
  assert.match(tp(w).textContent, /test run log/);
});

test('failure expansion reads only the selected tail and displays it as text', async () => {
  const w = v2({ query: '?tab=tests&view=explorer' }), d = snap(), id = 'a'.repeat(64);
  const f = d.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  f.failures = [{ card: 'c-1', issue: 501, time: new Date(T0).toISOString(), verdict: 'main', cases: ['one'], tailId: id }];
  deliver(w, d);
  const detail = TA.open(w, MERGE), calls = [];
  w.fetch = async (url) => { calls.push(url); return { ok: true, json: async () => ({ text: '<b>failed</b>' }) }; };
  const det = detail.querySelector('details.tests-fail-out');
  det.open = true;
  det.dispatchEvent(new w.Event('toggle'));
  await settle();
  assert.deepEqual(calls, [`part?repo=${d.panels.tests.data.repo}&tab=tests&output=${id}`]);
  assert.equal(det.querySelector('pre').textContent, '<b>failed</b>');
});

// Bug it catches: Overview → Failures dropped retained failure output, duplicated the disclosure per verdict line
// when partsOf() split one step, closed an opened disclosure on live redraws, or parsed tail text as HTML.
test('File Explorer Overview → Failures: shows one collapsed text-only output disclosure per step and keeps it open on redraw', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const d = snap();
  const f = d.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  const rawTail = 'Assertion failed\n<img src=x onerror=alert(1)>\n<script>window.__xss=1</script>';
  f.failures = [
    { card: 'c-1', issue: 501, url: `${P}/501`, time: at(2), verdict: 'main', cases: ['main_case', 'flaky_case'],
      caseVerdicts: { main_case: 'main', flaky_case: 'flaky' }, tail: rawTail },
    { card: 'c-2', issue: 502, url: `${P}/502`, time: at(4), verdict: 'flaky', cases: ['old_case'], tail: null },
    { card: 'c-3', issue: 503, url: `${P}/503`, time: at(6), verdict: 'flaky', cases: ['blank_case'], tail: '   ' },
  ];
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  const detail = TA.open(w, MERGE);
  const steps = () => Array.from(detail.querySelectorAll('.tests-fail-step'));
  assert.equal(steps().length, 3, 'one step wrapper per failed test step');

  // Mixed-verdict step renders two verdict lines but exactly one collapsed disclosure with literal escaped text.
  const [mixed, older, blank] = steps();
  assert.equal(mixed.querySelectorAll('.tests-fail').length, 2, 'partsOf() splits mixed-verdict step into two lines');
  assert.equal(mixed.querySelectorAll('details.tests-fail-out').length, 1, 'mixed-verdict step shows output disclosure once');
  const det = mixed.querySelector('details.tests-fail-out');
  assert.equal(det.open, false, 'output disclosure starts collapsed');
  assert.equal(det.querySelector('summary').textContent, 'Show output · End of failed output');
  const pre = det.querySelector('pre.tests-out');
  assert.equal(pre.textContent, rawTail, 'output text matches raw tail verbatim');
  assert.equal(pre.children.length, 0, 'output pre contains no parsed HTML elements');
  assert.equal(w.__xss, undefined, 'script tag inside tail was not executed');
  assert.ok(det.dataset.item, 'disclosure has a stable data-item key');

  // Older null-tail and whitespace-tail steps show "No output kept" with no disclosure toggle.
  for (const [label, el] of [['null tail', older], ['whitespace tail', blank]]) {
    assert.equal(el.querySelector('details.tests-fail-out'), null, `${label} omits disclosure toggle`);
    assert.match(el.querySelector('.tests-fail-no-out').textContent, /No output kept/, `${label} shows No output kept`);
  }

  // Opening the disclosure keeps it expanded across live redraws, including a prepended step and updated tail.
  const key = det.dataset.item;
  det.querySelector('summary').click();
  assert.equal(det.open, true, 'clicking summary opens the disclosure');
  const updatedTail = `${rawTail}\nre-run line`;
  f.failures = [
    { card: 'c-0', issue: 500, url: `${P}/500`, time: at(1), verdict: 'flaky', cases: ['new_case'], tail: 'new failure' },
    { ...f.failures[0], tail: updatedTail },
    f.failures[1],
    f.failures[2],
  ];
  next(w, d);
  const kept = detail.querySelector(`details.tests-fail-out[data-item="${key}"]`);
  assert.ok(kept, 'disclosure keeps the same data-item after a newer failure is prepended');
  assert.equal(kept.open, true, 'opened disclosure stays expanded across live redraw');
  assert.equal(kept.querySelector('pre.tests-out').textContent, updatedTail, 'live redraw updates text-only output');
  assert.equal(detail.querySelectorAll('.tests-fail-step')[0].querySelector('details.tests-fail-out').open, false,
    'newly prepended failure disclosure starts collapsed');

  // Collapsing the disclosure keeps it closed on the next live redraw.
  kept.querySelector('summary').click();
  assert.equal(kept.open, false, 'clicking summary again closes the disclosure');
  next(w, d);
  assert.equal(detail.querySelector(`details.tests-fail-out[data-item="${key}"]`).open, false,
    'closed disclosure stays closed across live redraw');
});

// Bug it catches: historical deleted files either hid retained failure output or exposed Debug/action buttons when
// showing it inline.
test('History view: deleted historical file shows read-only failure output without Debug or action buttons', () => {
  const { d, DELETED } = splitSnap();
  const del = d.panels.tests.data.tests.files.find((x) => x.file === DELETED);
  del.failures[0].tail = 'old fail line\n<b>not bold</b>';
  const w = v2({ query: '?tab=tests&view=history' }); deliver(w, d);
  act(tp(w), 'tab-history-deleted').click();
  const hist = tp(w).querySelector('.tests-historical');
  hist.querySelector('[data-act="open"]').click();
  const detail = hist.querySelector('.tests-historical-open');
  const det = detail.querySelector('details.tests-fail-out');
  assert.ok(det, 'deleted historical file shows output disclosure for retained tail');
  assert.equal(det.open, false, 'historical output disclosure starts collapsed');
  det.querySelector('summary').click();
  const pre = det.querySelector('pre.tests-out');
  assert.equal(pre.textContent, 'old fail line\n<b>not bold</b>', 'historical output shows raw text');
  assert.equal(pre.children.length, 0, 'historical output escapes markup as text');
  const forbidden = ['judge', 'optimize', 'fix-failures', 'run', 'more', 'debug-case', 'flaky-back', 'optimize-verdict', 'stop'];
  forbidden.forEach((act) => assert.equal(detail.querySelector(`[data-act="${act}"]`), null, `read-only detail must not render ${act}`));
});

// Bug it catches (#3996): Mutation tab omitted generated/noresult counts and notMutated unsupported sources, rendered
// survivors without commit-pinned links (or risked linking to HEAD on missing/invalid sha or repoUrl), and defaulted
// missing noresult on older snapshots.
test('Mutation tab: shows generated/noresult counts, folds notMutated, pins survivor links to sha and falls back to plain code', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const REPO = P.replace(/\/issues$/, '');
  const SHA = '0123456789abcdef0123456789abcdef01234567';
  const makeSnap = ({ repoUrl = REPO, mutation, mutationPlace = null } = {}) => {
    const d = snap();
    const t = d.panels.tests.data;
    t.repoUrl = repoUrl;
    const mf = t.tests.files.find((f) => f.file === MERGE);
    mf.mutation = mutation;
    mf.mutationPlace = mutationPlace;
    return d;
  };
  const mutPane = (w) => tp(w).querySelector('.tests-open [data-pane="mutation"]');
  const survivor = (source = 'conveyor/lib/merge.sh', line = 42) => ({ source, line, kind: 'branch', before: 'if a', after: 'if b' });

  // Full snapshot: counts, notMutated fold (stays open across refresh), commit-pinned links (including root-level file).
  const full = makeSnap({ mutation: {
    state: 'done', at: at(5), sha: SHA, killed: 12, of: 20, noresult: 5,
    survived: [survivor('conveyor/lib/merge.sh', 42), survivor('root.sh', 7)],
    notMutated: ['docs/note.md', 'scripts/tool.py', '', null],
  } });
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, full);
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="tab-mutation"]').click();
  const pane = mutPane(w);
  assert.equal(pane.querySelector('.tests-mut-counts').textContent.trim(), '20 generated · 5 gave no result');
  const fold = pane.querySelector('.tests-mut-not');
  assert.ok(fold, 'non-empty notMutated renders fold');
  assert.equal(fold.open, false, 'notMutated fold starts collapsed');
  assert.equal(fold.querySelector('summary').textContent, 'Sources that could not be mutated (2)');
  assert.deepEqual(Array.from(fold.querySelectorAll('.tests-mut-not-list code'), (c) => c.textContent), ['docs/note.md', 'scripts/tool.py']);
  fold.open = true;
  next(w, full);
  assert.equal(mutPane(w).querySelector('.tests-mut-not').open, true, 'notMutated fold stays open across refresh');
  const links = Array.from(mutPane(w).querySelectorAll('.tests-survivor a.tests-survivor-at'));
  assert.equal(links.length, 2, 'valid repoUrl and 40-hex sha link both nested and root survivors');
  assert.equal(links[0].getAttribute('href'), `${REPO}/blob/${SHA}/conveyor/lib/merge.sh#L42`);
  assert.equal(links[1].getAttribute('href'), `${REPO}/blob/${SHA}/root.sh#L7`);

  // Missing/short/invalid sha and missing/invalid repoUrl all fall back to plain <code> (never HEAD).
  for (const [label, opts] of [
    ['missing sha', { mutation: { state: 'done', at: at(5), killed: 1, of: 2, noresult: 0, survived: [survivor()] } }],
    ['short sha', { mutation: { state: 'done', at: at(5), sha: 'abc1234', killed: 1, of: 2, noresult: 0, survived: [survivor()] } }],
    ['invalid sha', { mutation: { state: 'done', at: at(5), sha: 'main', killed: 1, of: 2, noresult: 0, survived: [survivor()] } }],
    ['missing repoUrl', { repoUrl: null, mutation: { state: 'done', at: at(5), sha: SHA, killed: 1, of: 2, noresult: 0, survived: [survivor()] } }],
    ['invalid repoUrl', { repoUrl: 'javascript:alert(1)', mutation: { state: 'done', at: at(5), sha: SHA, killed: 1, of: 2, noresult: 0, survived: [survivor()] } }],
  ]) {
    next(w, makeSnap(opts));
    const li = mutPane(w).querySelector('.tests-survivor');
    assert.equal(li.querySelector('a'), null, `${label} must not render an anchor link`);
    const code = li.querySelector('code.why-code');
    assert.ok(code, `${label} falls back to plain code element`);
    assert.equal(code.textContent, 'conveyor/lib/merge.sh:42');
  }

  // Older snapshot without noresult or notMutated omits "gave no result" and the fold.
  next(w, makeSnap({ mutation: { state: 'done', at: at(5), sha: SHA, killed: 3, of: 4, survived: [survivor()] } }));
  assert.equal(mutPane(w).querySelector('.tests-mut-counts').textContent.trim(), '4 generated');
  assert.equal(mutPane(w).querySelector('.tests-mut-not'), null, 'missing notMutated omits fold');
  // Empty notMutated also omits the fold.
  next(w, makeSnap({ mutation: { state: 'done', at: at(5), sha: SHA, killed: 3, of: 4, noresult: 0, notMutated: [], survived: [] } }));
  assert.equal(mutPane(w).querySelector('.tests-mut-not'), null, 'empty notMutated omits fold');

  // Bug it catches (#3996 E1): counts showed 0/0 before mutants were made (running or failed with of: 0) and placed
  // the last check's counts beside Queued with nothing saying they came from the last check.
  for (const [label, opts, wantState] of [
    ['running before mutants', { mutation: { state: 'running', at: at(1), sha: SHA, tried: 0, killed: 0, of: 0, noresult: 0, survived: [] } }, /Running: it makes its mutants\./],
    ['failed before mutants', { mutation: { state: 'failed', at: at(1), sha: SHA, reason: 'no worktree', tried: 0, killed: 0, of: 0, noresult: 0, survived: [] } }, /Failed: no worktree\./],
    ['done file queued again', { mutationPlace: 2, mutation: { state: 'done', at: at(5), sha: SHA, killed: 12, of: 20, noresult: 5, survived: [] } }, /Queued: place 2 in the queue, 1 ahead\./],
  ]) {
    next(w, makeSnap(opts));
    assert.match(mutPane(w).querySelector('.tests-mut-state').textContent, wantState, `${label} keeps expected state text`);
    assert.equal(mutPane(w).querySelector('.tests-mut-counts'), null, `${label} omits generated/noresult counts`);
  }
  // A paused check used to promise an automatic resume.
  next(w, makeSnap({ mutation: { state: 'stopped', at: at(1), sha: SHA, tried: 3, of: 20, survived: [] } }));
  assert.match(mutPane(w).querySelector('.tests-mut-state').textContent, /Choose Mutation check again to resume at mutant 4 of 20/);
  // Running after mutants were generated keeps showing counts (and wins over a stale mutationPlace).
  next(w, makeSnap({ mutationPlace: 1, mutation: { state: 'running', at: at(1), sha: SHA, tried: 3, killed: 2, of: 20, noresult: 2, survived: [] } }));
  assert.equal(mutPane(w).querySelector('.tests-mut-counts').textContent.trim(), '20 generated · 2 gave no result');
});

// Bug it catches (#3996): landed Optimize Timeline entries labeled legacy {at, killed, of} mutation records without
// saying they are of generated mutants, confusing them with scorable ratios; historical deleted files must stay read-only.
test('Timeline & historical row: label legacy Optimize mutants as (of generated) and keep deleted Mutation tab read-only', () => {
  const at = (h) => new Date(T0 - h * 3600000).toISOString();
  const { d, DELETED } = splitSnap();
  const REPO = P.replace(/\/issues$/, '');
  const SHA = 'fedcba9876543210fedcba9876543210fedcba98';
  d.panels.tests.data.repoUrl = REPO;
  const mf = d.panels.tests.data.tests.files.find((f) => f.file === MERGE);
  mf.optimize = [{
    issue: 490, url: `${P}/490`, state: 'landed', fix: 'sped up', time: at(6), landed: at(4),
    before: 20, after: 10, since: null, sinceRuns: 0,
    mutantsBefore: { at: at(7), killed: 9, of: 20 },
    mutantsAfter: { at: at(3), killed: 14, of: 20 },
  }];
  const df = d.panels.tests.data.tests.files.find((f) => f.file === DELETED);
  df.mutation = {
    state: 'done', at: at(8), sha: SHA, killed: 3, of: 5, noresult: 1,
    survived: [{ source: 'lib/old.sh', line: 12, kind: 'branch', before: 'if a', after: 'if b' }],
    notMutated: ['lib/old.txt'],
  };

  // Active Timeline shows explicit legacy "(of generated)" labels with their bars.
  const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d);
  const detail = TA.open(w, MERGE);
  detail.querySelector('[data-act="tab-timeline"]').click();
  const opt = tp(w).querySelector('[data-pane="timeline"] .tests-opt');
  assert.ok(opt, 'landed Optimize entry renders on Timeline');
  const labels = Array.from(opt.querySelectorAll('.fact-measure .fact-label'), (el) => el.textContent);
  assert.equal(labels.includes('Mutants caught (of generated) before'), true, `missing before label in ${labels.join(', ')}`);
  assert.equal(labels.includes('Mutants caught (of generated) after'), true, `missing after label in ${labels.join(', ')}`);
  assert.match(opt.textContent, /9 of 20/);
  assert.match(opt.textContent, /14 of 20/);

  // Historical deleted file keeps its Mutation tab read-only with counts, fold, and commit-pinned survivor link.
  const w2 = v2({ query: '?tab=tests&view=history' }); deliver(w2, d);
  act(tp(w2), 'tab-history-deleted').click();
  const hist = tp(w2).querySelector('.tests-historical');
  hist.querySelector('[data-act="open"]').click();
  hist.querySelector('[data-act="tab-mutation"]').click();
  const hMut = hist.querySelector('.tests-historical-open [data-pane="mutation"]');
  assert.equal(hMut.querySelector('.tests-mut-counts').textContent.trim(), '5 generated · 1 gave no result');
  assert.equal(hMut.querySelector('.tests-mut-not summary').textContent, 'Sources that could not be mutated (1)');
  assert.equal(hMut.querySelector('.tests-survivor a.tests-survivor-at').getAttribute('href'), `${REPO}/blob/${SHA}/lib/old.sh#L12`);
  ['judge', 'optimize', 'run', 'more', 'mutate'].forEach((act) => assert.equal(hMut.querySelector(`[data-act="${act}"]`), null));
});

test('Suite plan selection across waves skips filed cards and keeps the filing count in sync', () => {
  const d = snap(), w = v2({ query: '?tab=tests&view=map' });
  d.panels.tests.data.tests.suitePlan = { id: TA.ID1, end: new Date(T0).toISOString(), filed: { 2: '42' },
    cards: [1, 2, 3].map((n) => ({ n, wave: n, title: `Card ${n}`, body: 'Speed up tests' })) };
  deliver(w, d);
  const bar = () => tp(w).querySelector('.tests-speed-cards .vfy-selbar');
  assert.equal(bar().firstChild.textContent, 'All 2 visible selected ✓');
  bar().children[1].click();
  assert.ok(act(tp(w), 'suite-file').disabled);
  bar().firstChild.click();
  assert.deepEqual(Array.from(tp(w).querySelectorAll('[data-act="suite-card"]'), (b) => b.checked), [true, false, true]);
});

// Bug it catches (#4518): the Suite plan drawer showed before/after CPU totals without comparing the saving with SAVES.
test('Suite plan drawer compares recorded CPU saving against SAVES on filed cards', () => {
  const d = snap(), w = v2({ query: '?tab=tests&view=map' });
  const landed = new Date(T0 - 60000).toISOString();
  d.panels.tests.data.tests.suitePlan = {
    id: TA.ID1,
    end: new Date(T0 - 120000).toISOString(),
    landed,
    before: { time: new Date(T0 - 180000).toISOString(), wall: 120, cpu: 100 },
    after: { time: new Date(T0).toISOString(), wall: 110, cpu: 95 },
    filed: { 1: '#42' },
    cards: [
      { n: 1, wave: 1, saves: 10, title: 'Card 1', body: 'Speed up tests' },
      { n: 2, wave: 1, saves: 20, title: 'Card 2', body: 'Unfiled card' },
    ],
  };
  deliver(w, d);
  const text = tp(w).querySelector('.tests-speed-after').textContent;
  assert.match(text, /CPU 100\.0 → 95\.0 CPU s · saved 5\.0 vs 10\.0 CPU s expected \(5\.0 CPU s short\)\./);
});

// Bug it catches: Suite speed's weekly card-test CPU list was hidden by default, hid the Spine chip, exclusions note or
// unmeasuredRuns count, collapsed on refresh, disabled its file buttons while another Tests action waited for its answer
// (because it used a custom act name instead of goto, which still() keeps enabled), or failed to navigate to the
// file's row in File Explorer via goto(file).
test('Suite speed: weekly card-test CPU list starts open, renders columns/Spine/note, keeps its fold, stays enabled while busy, and opens File Explorer', async () => {
  const d = snap();
  d.panels.tests.data.tests.suiteNow = {
    run: { time: new Date(T0 - 3600000).toISOString(), wall: 40, yieldSec: null, cpu: 12.5, files: 3 },
    cores: 8,
    accelerators: {},
    weeklyCardCost: {
      days: 7,
      top: [
        { file: MERGE, cpu: 18.2, runs: 4, spine: true },
        { file: TA.X, cpu: 5.5, runs: 2, spine: false },
      ],
      unmeasuredRuns: 3,
    },
  };
  const w = v2({ query: '?tab=tests&view=map' }); deliver(w, d);
  const fold = () => tp(w).querySelector('.tests-speed-weekly');
  assert.ok(fold(), 'Suite speed renders the weekly card-test CPU fold');
  // The numeric headings squeezed the file button to one letter per line on a phone.
  const file = fold().querySelector('.tests-result-file');
  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);
  assert.ok(parseFloat(w.getComputedStyle(file).minWidth) >= 120, 'leave room for a path segment before wrapping');
  assert.equal(w.getComputedStyle(file.closest('.vfy-table')).overflowX, 'auto');
  assert.equal(fold().open, true, 'the weekly CPU fold starts open');
  assert.equal(fold().querySelector('summary').textContent, 'Most CPU used by card tests · 7 days');
  assert.deepEqual(Array.from(fold().querySelectorAll('thead th'), (th) => th.textContent), ['File', 'Recorded CPU', 'Timed card runs']);
  const rows = Array.from(fold().querySelectorAll('tbody tr'));
  assert.equal(rows.length, 2, 'renders one row per weekly consumer');
  assert.match(rows[0].textContent, /Spine/, 'marks a Spine file with the Spine chip');
  assert.doesNotMatch(rows[1].textContent, /Spine/, 'does not mark a non-Spine file as Spine');
  assert.match(rows[0].textContent, /18\.2 CPU s/, 'renders recorded CPU seconds');
  assert.equal(rows[0].children[2].textContent, '4', 'renders timed card runs count');
  const note = fold().querySelector('.tests-speed-weekly-note').textContent;
  assert.match(note, /surveys, hand runs, whole-suite runs, reused passes, and carried timings are excluded/);
  assert.match(note, /3 card runs in this window had no CPU measurement/);
  // Close the fold and ensure a snapshot refresh preserves its open state.
  fold().open = false;
  next(w, d);
  assert.equal(fold().open, false, 'weekly CPU fold stays closed across refresh');
  // Start a Tests page action and hold its reply so S.busy is true; the file button must stay enabled (act "goto").
  await settle();
  w.replies = { control: new Promise(() => {}) };
  tp(w).querySelector('[data-act="suite-plan"]').click();
  await settle();
  assert.equal(tp(w).querySelector('[data-act="suite-plan"]').disabled, true, 'panel is busy: Plan suite speedup is disabled');
  const goBtn = fold().querySelector('tbody [data-act="goto"]');
  assert.ok(goBtn, 'weekly CPU file button uses the shared goto action name');
  assert.equal(goBtn.disabled, false, 'weekly CPU file button stays enabled while a Tests action waits for its answer');
  // Click the first file to navigate to File Explorer and open its row via goto(file).
  goBtn.click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctSub, 'explorer', 'clicking a file switches to File Explorer');
  assert.ok(rowOf(w, MERGE), 'File Explorer renders the clicked file row');
  assert.ok(tp(w).querySelector(`tr[data-detail][data-file="${MERGE}"]`), 'File Explorer opens the clicked file row');
});

// Bug it catches: an empty 7-day window rendered an empty table or hid unmeasuredRuns, or a missing weeklyCardCost
// object from an older snapshot falsely showed zero card-test CPU recorded; or the change added an Explorer column/chart.
test('Suite speed: empty weekly CPU window shows empty-state line; missing field omits fold; Explorer has no new column or chart', () => {
  const empty = snap();
  empty.panels.tests.data.tests.suiteNow = {
    run: null, cores: 4, accelerators: {},
    weeklyCardCost: { days: 7, top: [], unmeasuredRuns: 1 },
  };
  const w = v2({ query: '?tab=tests&view=map' }); deliver(w, empty);
  const fold = tp(w).querySelector('.tests-speed-weekly');
  assert.ok(fold, 'empty weeklyCardCost renders the fold');
  assert.equal(fold.querySelector('table'), null, 'empty weeklyCardCost renders no table');
  assert.equal(fold.querySelector('.tests-speed-weekly-empty').textContent, 'No card-test CPU was recorded in the last 7 days.');
  assert.match(fold.querySelector('.tests-speed-weekly-note').textContent, /1 card run in this window had no CPU measurement/);

  const older = snap();
  older.panels.tests.data.tests.suiteNow = { run: null, cores: 4, accelerators: {} };
  const wOld = v2({ query: '?tab=tests&view=map' }); deliver(wOld, older);
  assert.equal(tp(wOld).querySelector('.tests-speed-weekly'), null, 'missing weeklyCardCost omits the fold');

  const wExp = v2({ query: '?tab=tests&view=explorer' }); deliver(wExp, empty);
  const heads = Array.from(tp(wExp).querySelectorAll('.tests-table thead th'), (th) => th.textContent.trim());
  assert.ok(!heads.some((h) => /7 days|weekly/i.test(h)), `File Explorer must not add a weekly column: ${heads.join(', ')}`);
  assert.equal(tp(wExp).querySelector('.tests-files .tests-speed-weekly, .tests-files svg circle, .tests-files canvas'), null, 'File Explorer must not add a scatter chart');
});

// Bug it catches: Suite speed omitted Wall/CPU sparklines or yielded-run markers/labels, mis-positioned yield rings off
// the sparkline geometry, mis-ordered them above runLine(), hid skip coverage or the outcome-vs-verdict note, opened
// the diff fold by default or collapsed it on refresh, disabled goto buttons while another Tests action waited for its
// answer, rendered deleted/untracked files as broken Explorer jump buttons, or failed to open active files in Explorer.
test('Suite speed: trend sparklines mark yielded runs; previous-run summary and folded diff list work end to end', async () => {
  const d = snap();
  d.panels.tests.data.tests.files.push({ file: 'tests/old.test.sh', tracked: false, removed: false, runs: [] });
  d.panels.tests.data.tests.suiteNow = {
    run: { time: new Date(T0 - 3600000).toISOString(), wall: 60, yieldSec: 12, cpu: 25.0, files: 12 },
    cores: 8,
    accelerators: {},
    trend: [
      { time: new Date(T0 - 10800000).toISOString(), sha: 'aaa1111', wall: 40, cpu: 15.0, files: 11, yieldSec: 0 },
      { time: new Date(T0 - 7200000).toISOString(), sha: 'bbb2222', wall: 50, cpu: 20.0, files: 11, yieldSec: 15 },
      { time: new Date(T0 - 3600000).toISOString(), sha: 'ccc3333', wall: 60, cpu: 25.0, files: 12, yieldSec: 12 },
    ],
    comparison: {
      previous: { time: new Date(T0 - 7200000).toISOString(), sha: 'bbb2222', wall: 50, cpu: 20.0, files: 11, yieldSec: 15 },
      latest: { time: new Date(T0 - 3600000).toISOString(), sha: 'ccc3333', wall: 60, cpu: 25.0, files: 12, yieldSec: 12 },
      populationChanged: true,
      counts: { startedFailing: 12, passedAgain: 1, added: 2, absent: 1, unknown: 0, latestUnknown: 0 },
      skip: { skipped: 4, todo: 1, reportingFiles: 10, totalFiles: 12 },
      preview: {
        startedFailing: [MERGE, TA.X],
        passedAgain: [TA.Y],
        added: ['tests/new.test.sh'],
        absent: ['tests/old.test.sh'],
      },
      slower: [
        { file: MERGE, previous: 2.0, latest: 12.0, delta: 10.0, metric: 'sec' },
        { file: TA.X, previous: 1.0, latest: 4.5, delta: 3.5, metric: 'cpu' },
        { file: 't/s3', previous: 1.0, latest: 3.0, delta: 2.0, metric: 'cpu' },
        { file: 't/s4', previous: 1.0, latest: 2.5, delta: 1.5, metric: 'cpu' },
        { file: 't/s5', previous: 1.0, latest: 2.0, delta: 1.0, metric: 'cpu' },
        { file: 't/s6', previous: 1.0, latest: 1.5, delta: 0.5, metric: 'cpu' },
      ],
    },
  };
  const w = v2({ query: '?tab=tests&view=map' }); deliver(w, d);
  const runEl = tp(w).querySelector('.tests-speed-run');
  const trendEl = tp(w).querySelector('.tests-speed-trend');
  assert.ok(runEl && trendEl, 'renders run line and trend block');
  assert.ok(runEl.compareDocumentPosition(trendEl) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'trend renders under runLine()');

  const wallCard = trendEl.querySelector('[data-metric="wall"]');
  const cpuCard = trendEl.querySelector('[data-metric="cpu"]');
  assert.ok(wallCard && cpuCard, 'renders Wall time and Recorded CPU sparkline cards');
  assert.equal(wallCard.querySelector('.board-label').textContent, 'Wall time');
  assert.equal(cpuCard.querySelector('.board-label').textContent, 'Recorded CPU');
  const wallSvg = wallCard.querySelector('svg.spark');
  const cpuSvg = cpuCard.querySelector('svg.spark');
  assert.ok(wallSvg && cpuSvg, 'reuses metrics-spark.js .spark inline SVGs');
  assert.equal(wallSvg.querySelectorAll('circle.spark-yield').length, 2, 'marks only runs with yieldSec > 0 on Wall sparkline');
  assert.equal(cpuSvg.querySelectorAll('circle.spark-yield').length, 2, 'marks only runs with yieldSec > 0 on CPU sparkline');
  assert.deepEqual(Array.from(wallSvg.querySelectorAll('circle.spark-yield'), (c) => c.dataset.yieldIndex), ['1', '2']);
  const linePts = Array.from(wallSvg.querySelector('path.spark-line').getAttribute('d').matchAll(/[ML]([\d.]+) ([\d.]+)/g), (m) => [m[1], m[2]]);
  Array.from(wallSvg.querySelectorAll('circle.spark-yield')).forEach((c) => {
    const [lx, ly] = linePts[Number(c.dataset.yieldIndex)];
    assert.deepEqual([c.getAttribute('cx'), c.getAttribute('cy')], [lx, ly], 'yield ring matches metrics-spark.js line vertex');
  });
  assert.match(wallSvg.getAttribute('aria-label'), /Wall time.*yielded 15 s.*yielded 12 s/);
  assert.match(cpuSvg.getAttribute('aria-label'), /Recorded CPU.*20\.0 CPU s.*yielded 15 s/);
  assert.match(trendEl.querySelector('.legend').textContent, /Yielded run/);

  const summary = tp(w).querySelector('.tests-speed-summary');
  assert.ok(summary, 'renders Since the previous full run summary');
  assert.equal(summary.querySelector('.board-label').textContent, 'Since the previous full run');
  assert.deepEqual(Object.fromEntries(measures(summary)), {
    'Started failing': '12',
    'Passed again': '1',
    'Newly present': '2',
    'Absent': '1',
    'Skipped': '4',
    'Todo': '1',
  });
  assert.equal(summary.querySelector('.tests-speed-skip-coverage').textContent, 'Counts from 10 of 12 files.');
  assert.match(summary.querySelector('.tests-speed-pop-note').textContent, /11 in the previous run and 12 in the latest run/);

  const fold = () => tp(w).querySelector('.tests-speed-diff');
  assert.ok(fold(), 'renders Changes since previous run disclosure');
  assert.equal(fold().open, false, 'diff disclosure starts collapsed');
  assert.equal(fold().querySelector('summary').textContent, 'Changes since previous run');
  assert.match(fold().querySelector('.tests-speed-diff-note').textContent, /before isolated reruns.*causal verdicts/);
  assert.match(fold().querySelector('[data-item="diff-bucket:startedFailing"] .tests-speed-diff-more').textContent, /Showing 2 of 12\./);
  const absentItem = fold().querySelector('[data-item="diff:absent:tests/old.test.sh"]');
  assert.equal(absentItem.querySelector('button'), null, 'deleted file in Absent bucket gets no goto button');
  assert.equal(absentItem.querySelector('span.tests-result-file').textContent, 'tests/old.test.sh', 'deleted file renders as plain text');
  const slowerRows = Array.from(fold().querySelectorAll('.tests-speed-slower tbody tr'));
  assert.equal(slowerRows.length, 5, 'caps timing increases at top 5');
  assert.match(slowerRows[0].textContent, /2\.0 s.*12\.0 s.*\+10\.0 s/, 'shows sec fallback unit');
  assert.match(slowerRows[1].textContent, /1\.0 CPU s.*4\.5 CPU s.*\+3\.5 CPU s/, 'shows CPU s unit');
  assert.equal(slowerRows[2].querySelector('button'), null, 'untracked file in slower table gets no goto button');
  assert.equal(slowerRows[2].querySelector('span.tests-result-file').textContent, 't/s3');

  // Preserve open state across refresh.
  fold().open = true;
  next(w, d);
  assert.equal(fold().open, true, 'diff disclosure stays open across refresh');

  // Keep goto buttons enabled while another Tests action waits for its answer.
  await settle();
  w.replies = { control: new Promise(() => {}) };
  tp(w).querySelector('[data-act="suite-plan"]').click();
  await settle();
  const goBtn = fold().querySelector('[data-item="slower:' + MERGE + '"] [data-act="goto"]');
  assert.ok(goBtn, 'diff file button uses shared goto act');
  assert.equal(goBtn.disabled, false, 'diff file button stays enabled while panel is busy');
  goBtn.click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctSub, 'explorer', 'clicking a diff file opens File Explorer');
  assert.ok(tp(w).querySelector(`tr[data-detail][data-file="${MERGE}"]`), 'File Explorer opens the clicked row');
});

// Bug it catches: zero-run and single-run states rendered empty SVGs or broken comparisons, or an older snapshot
// without trend/comparison rendered spurious empty-state text.
test('Suite speed: zero-run and single-run show notes without SVGs or comparison; older snapshot omits section', () => {
  const zero = snap();
  zero.panels.tests.data.tests.suiteNow = { run: null, cores: 4, accelerators: {}, trend: [], comparison: null };
  const w0 = v2({ query: '?tab=tests&view=map' }); deliver(w0, zero);
  assert.match(tp(w0).querySelector('.tests-speed-trend-empty').textContent, /No eligible full-suite runs yet/);
  assert.equal(tp(w0).querySelector('.tests-speed svg.spark, .tests-speed-trend svg, .tests-speed-trend-empty svg'), null, 'zero runs renders no sparkline SVG');
  assert.equal(tp(w0).querySelector('.tests-speed-summary, .tests-speed-diff'), null, 'zero runs renders no comparison');

  const one = snap();
  one.panels.tests.data.tests.suiteNow = {
    run: { time: new Date(T0 - 3600000).toISOString(), wall: 20, yieldSec: 0, cpu: 10, files: 4 },
    cores: 4, accelerators: {},
    trend: [{ time: new Date(T0 - 3600000).toISOString(), sha: 'aaa1111', wall: 20, cpu: 10, files: 4, yieldSec: 0 }],
    comparison: null,
  };
  const w1 = v2({ query: '?tab=tests&view=map' }); deliver(w1, one);
  assert.match(tp(w1).querySelector('.tests-speed-trend-empty').textContent, /One full-suite run recorded/);
  assert.equal(tp(w1).querySelector('.tests-speed svg.spark, .tests-speed-trend svg, .tests-speed-trend-empty svg'), null, 'single run renders no sparkline SVG');
  assert.equal(tp(w1).querySelector('.tests-speed-summary, .tests-speed-diff'), null, 'single run renders no comparison');

  const older = snap();
  older.panels.tests.data.tests.suiteNow = { run: null, cores: 4, accelerators: {} };
  const wOld = v2({ query: '?tab=tests&view=map' }); deliver(wOld, older);
  assert.equal(tp(wOld).querySelector('.tests-speed-trend, .tests-speed-trend-empty, .tests-speed-summary, .tests-speed-diff'), null);
});

// Bug it catches: null skips rendered as 0, unknown results worded as passes, wall-only CPU rendered an empty SVG,
// or same-count swapped file sets hid the population-difference note.
test('Suite speed: unknown results, null skips, wall-only CPU, and same-count swapped files render cleanly', () => {
  const d = snap();
  d.panels.tests.data.tests.suiteNow = {
    run: { time: new Date(T0 - 3600000).toISOString(), wall: 25, yieldSec: 0, cpu: null, files: 5 },
    cores: 4, accelerators: {},
    trend: [
      { time: new Date(T0 - 7200000).toISOString(), sha: 'aaa1111', wall: 22, cpu: null, files: 5, yieldSec: 0 },
      { time: new Date(T0 - 3600000).toISOString(), sha: 'bbb2222', wall: 25, cpu: null, files: 5, yieldSec: 0 },
    ],
    comparison: {
      previous: { time: new Date(T0 - 7200000).toISOString(), sha: 'aaa1111', wall: 22, cpu: null, files: 5, yieldSec: 0 },
      latest: { time: new Date(T0 - 3600000).toISOString(), sha: 'bbb2222', wall: 25, cpu: null, files: 5, yieldSec: 0 },
      populationChanged: true,
      counts: { startedFailing: 0, passedAgain: 0, added: 1, absent: 1, unknown: 2, latestUnknown: 1 },
      skip: { skipped: null, todo: 0, reportingFiles: 1, totalFiles: 5 },
      preview: { startedFailing: [], passedAgain: [], added: ['a'], absent: ['b'] },
      slower: [],
    },
  };
  const w = v2({ query: '?tab=tests&view=map' }); deliver(w, d);
  assert.ok(tp(w).querySelector('[data-metric="wall"] svg.spark'), 'wall sparkline still renders when CPU is absent');
  assert.equal(tp(w).querySelector('[data-metric="cpu"] svg'), null, 'absent CPU readings render no empty SVG');
  assert.match(tp(w).querySelector('[data-metric="cpu"] .tests-speed-spark-empty').textContent, /No recorded CPU readings/);
  const summary = tp(w).querySelector('.tests-speed-summary');
  const got = Object.fromEntries(measures(summary));
  assert.equal(got.Skipped, 'unknown', 'null skipped renders as unknown, not 0');
  assert.equal(got.Todo, '0', 'explicit 0 todo still renders as 0');
  assert.equal(summary.querySelector('.tests-speed-skip-coverage').textContent, 'Counts from 1 of 5 files.');
  assert.match(summary.querySelector('.tests-speed-unknown-note').textContent, /2 shared files had an unknown result.*not counted as passing/);
  assert.match(summary.querySelector('.tests-speed-pop-note').textContent, /File set changed: both runs had 5 files/);
  const fold = tp(w).querySelector('.tests-speed-diff');
  assert.match(fold.querySelector('.tests-speed-slower-empty').textContent, /No comparable timing increases/);

  // Non-dict files map: totalFiles null preserves "unknown" instead of fabricating 0.
  d.panels.tests.data.tests.suiteNow.comparison.skip = { skipped: null, todo: null, reportingFiles: 0, totalFiles: null };
  d.panels.tests.data.tests.suiteNow.comparison.previous.files = null;
  d.panels.tests.data.tests.suiteNow.comparison.latest.files = null;
  next(w, d);
  assert.equal(tp(w).querySelector('.tests-speed-skip-coverage').textContent, 'Counts from 0 of unknown files.');
  assert.match(tp(w).querySelector('.tests-speed-pop-note').textContent, /File set changed between the previous and latest runs/);
});

function suitePlanSnap(ns, filed = {}) {
  const d = snap();
  d.panels.tests.data.repoUrl = P.replace(/\/issues$/, '');
  d.panels.tests.data.tests.suitePlan = {
    id: TA.ID1,
    end: new Date(T0).toISOString(),
    filed,
    cards: ns.map((n) => ({ n, wave: 1, saves: 10, title: `Card ${n}`, body: '## Done when\n- Done.' })),
  };
  return d;
}

function fakeObserver(w) {
  const list = [];
  w.IntersectionObserver = class FakeIntersectionObserver {
    constructor(cb) { this.cb = cb; this.targets = []; list.push(this); }
    observe(el) { this.targets.push(el); }
    disconnect() { this.targets = []; }
    emit(isIntersecting) { this.cb([{ isIntersecting, target: this.targets[0] }]); }
  };
  return list;
}

// Bug it catches (#4642 D1, D2, D5): suite plan filing showed no real count or current row, lost button state on
// redraw, skipped 2 s polling or never stopped it, or failed to show toast + Show when scrolled away.
test('Suite plan filing counts 1..6 of 6 from snapshots, keeps state on redraw, polls every 2s, and toasts when out of view', async () => {
  const d = suitePlanSnap([6, 9, 10, 11, 12, 13]);
  const w = v2({ query: '?tab=tests&view=map' });
  const obs = fakeObserver(w);
  w.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w, d);
  let resolvePost;
  w.replies = { control: new Promise((r) => { resolvePost = r; }) };
  const btn = () => act(tp(w), 'suite-file');
  let scrolled = null;
  const origScroll = w.Element.prototype.scrollIntoView;
  w.Element.prototype.scrollIntoView = function (opt) { if (this === btn()) scrolled = opt; };
  try {
    btn().click();
    assert.equal(btn().disabled, true);
    assert.equal(btn().textContent, 'Filing 1 of 6');
    assert.equal(btn().querySelector('[role="status"]').textContent, 'Filing 1 of 6');
    assert.equal(tp(w).querySelectorAll('.af-card.is-now').length, 1);
    // Second press does nothing.
    btn().click();
    assert.equal(w.posts.filter((p) => p.body.action === 'suite-plan-file').length, 1);
    // Hide button via IntersectionObserver: toast matches button count.
    obs.at(-1).emit(false);
    const toast = () => w.document.querySelector('#toast-stack .toast');
    assert.equal(toast().querySelector('b').textContent, 'Filing cards: 1 of 6');
    assert.equal(toast().getAttribute('role'), 'status');
    // Grow filed 1..5 across snapshots and check redraw keeps button state and links each filed row.
    const ns = [6, 9, 10, 11, 12, 13];
    for (let i = 0; i < 5; i++) {
      d.panels.tests.data.tests.suitePlan.filed[String(ns[i])] = `#${100 + ns[i]}`;
      next(w, d);
      assert.equal(btn().textContent, `Filing ${i + 2} of 6`);
      assert.equal(tp(w).querySelectorAll('.af-card.is-now').length, 1);
      assert.equal(tp(w).querySelector(`.tests-speed-card[data-item="card:${ns[i]}"] a.issue-link`).getAttribute('href'), `${P}/${100 + ns[i]}`);
      assert.equal(toast().querySelector('b').textContent, `Filing cards: ${i + 2} of 6`);
    }
    // Clicking Show brings button into view.
    Array.from(toast().querySelectorAll('button')).find((b) => b.textContent === 'Show').click();
    assert.ok(scrolled, 'Show scrolled the button into view');
    // 2 s polling asks for Tests part while running, and stops on answer.
    const beforePoll = (w.partAsks || []).length;
    advance(w, 2000);
    await settle();
    const afterPoll = (w.partAsks || []).length;
    assert.ok(afterPoll > beforePoll, '2s polling requested Tests part while filing');
    d.panels.tests.data.tests.suitePlan.filed['13'] = '#113';
    resolvePost(reply(ns.map((n) => `Card ${n}, wave 1: ${P}/${100 + n}`).join('\n')));
    await settle(); await settle();
    next(w, d);
    assert.equal(btn().textContent, '✓ 6 cards filed');
    assert.equal(btn().classList.contains('is-ok'), true);
    assert.equal(tp(w).querySelectorAll('.af-card.is-done a.issue-link').length, 6);
    const settledAsks = (w.partAsks || []).length;
    advance(w, 4000);
    await settle();
    assert.equal((w.partAsks || []).length, settledAsks, '2s polling stopped at the answer');
    // Ok state resets after 2.5 s.
    advance(w, 2600);
    await settle();
    assert.equal(btn().classList.contains('is-ok'), false);
  } finally {
    w.Element.prototype.scrollIntoView = origScroll;
  }
});

// Bug it catches (#4642 D3): refusal at card 3 of 4 failed to show 2 Filed, 1 Not filed with reason, 1 Not sent, or
// resent already-filed cards on retry.
test('Suite plan partial refusal at card 3 of 4 marks rows and retries only cards 3 and 4', async () => {
  const d = suitePlanSnap([1, 2, 3, 4]);
  const w = v2({ query: '?tab=tests&view=map' });
  w.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w, d);
  let rejectPost;
  w.replies = { control: new Promise((r) => { rejectPost = r; }) };
  act(tp(w), 'suite-file').click();
  // Snapshot records cards 1 and 2 as filed before card 3 refuses.
  d.panels.tests.data.tests.suitePlan.filed = { 1: '#201', 2: '#202' };
  next(w, d);
  rejectPost({ ...reply('card 3 of the suite plan could not be filed: GitHub did not answer.'), ok: false, status: 502 });
  await settle(); await settle();
  assert.equal(tp(w).querySelectorAll('.af-card.is-done').length, 2);
  const card3 = tp(w).querySelector('[data-item="card:3"]');
  assert.equal(card3.classList.contains('is-bad'), true);
  assert.match(card3.querySelector('.af-why[role="alert"]').textContent, /GitHub did not answer/);
  const card4 = tp(w).querySelector('[data-item="card:4"]');
  assert.equal(card4.classList.contains('is-wait'), true);
  assert.match(card4.textContent, /Not sent/);
  const btn = act(tp(w), 'suite-file');
  assert.equal(btn.textContent, 'Try the 2 again');
  assert.equal(tp(w).querySelector('.af-foot .af-sum').textContent, '2 filed, 1 not filed, 1 not sent');
  w.replies = { control: reply(`Card 3, wave 1: ${P}/203\nCard 4, wave 1: ${P}/204`) };
  btn.click();
  await settle(); await settle();
  const reqs = w.posts.filter((p) => p.body.action === 'suite-plan-file').map((p) => p.body.args);
  assert.equal(reqs.length, 2);
  assert.deepEqual(reqs[1], [TA.ID1, '--cards', '3,4']);
  assert.equal(act(tp(w), 'suite-file').textContent, '✓ 2 cards filed');
});

// Bug it catches (#4642 D4): a lost answer said "Not done" instead of showing the filed count and completing from snapshots.
test('Suite plan lost answer says no failure and completes from later snapshots', async () => {
  const d = suitePlanSnap([1, 2, 3]);
  const w = v2({ query: '?tab=tests&view=map' });
  w.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w, d);
  w.replies = { control: Promise.reject(new Error('network dropped')) };
  act(tp(w), 'suite-file').click();
  d.panels.tests.data.tests.suitePlan.filed = { 1: '#301' };
  next(w, d);
  await settle(); await settle();
  const text = tp(w).querySelector('.af-foot').textContent;
  assert.doesNotMatch(text, /not done|not filed|failed/i);
  assert.match(text, /1 of 3/);
  d.panels.tests.data.tests.suitePlan.filed = { 1: '#301', 2: '#302', 3: '#303' };
  next(w, d);
  await settle();
  assert.equal(act(tp(w), 'suite-file').textContent, '✓ 3 cards filed');
});

// Bug it catches (#4642 E1): rowState chips must come from DASH_APP.chip (carrying focusable="false").
test('ACT_FEEDBACK E1: rowState chip carries focusable="false"', () => {
  const d1 = suitePlanSnap([1, 2], { 1: '#101' });
  const w1 = v2({ query: '?tab=tests&view=map&project=sample' });
  deliver(w1, d1);
  const doneChipIco = tp(w1).querySelector('[data-item="card:1"] .chip-ok svg.ico');
  assert.equal(doneChipIco.getAttribute('focusable'), 'false');
});

// Bug it catches (#4642 E2): off-tab snapshots/polls must advance toast counts and complete lost answers.
test('ACT_FEEDBACK E2: off-tab Queue toast advances counts and completes lost answer', async () => {
  const d2 = suitePlanSnap([1, 2, 3]);
  const w2 = v2({ query: '?tab=tests&view=map&project=sample' });
  w2.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w2, d2);
  let resolveFile;
  w2.replies = { control: new Promise((r) => { resolveFile = r; }) };
  act(tp(w2), 'suite-file').click();
  w2.CT_OVERLAYS.go('queue', 'board');
  const toast2 = () => w2.document.querySelector('#toast-stack .toast');
  assert.equal(toast2().querySelector('b').textContent, 'Filing cards: 1 of 3');
  d2.panels.tests.data.tests.suitePlan.filed = { 1: '#501' };
  next(w2, d2);
  assert.equal(toast2().querySelector('b').textContent, 'Filing cards: 2 of 3');
  resolveFile(Promise.reject(new Error('dropped')));
  await settle(); await settle();
  assert.equal(toast2().querySelector('b').textContent, 'No answer from the build machine');
  d2.panels.tests.data.tests.suitePlan.filed = { 1: '#501', 2: '#502', 3: '#503' };
  next(w2, d2);
  await settle();
  assert.equal(toast2().querySelector('b').textContent, '3 cards filed');
});

// Bug it catches (#4642 E2): switching projects bled project A's running state onto project B's button.
test('ACT_FEEDBACK E2: project switch isolates running state and toast Show restores project', async () => {
  const dProj = suitePlanSnap([1, 2]);
  const pt = dProj.panels.tests.data;
  pt.repos = ['sample', 'other'];
  pt.others = { other: { ...JSON.parse(JSON.stringify(pt)), repo: 'other', repoUrl: 'https://github.com/example/other' } };
  if (dProj.panels.board?.data) dProj.panels.board.data.repos = ['sample', 'other'];
  const wProj = v2({ query: '?tab=tests&view=settings&project=sample' });
  deliver(wProj, dProj);
  wProj.replies = { control: new Promise(() => {}) };
  type(sp(wProj).querySelector('[data-act="guard-perDay-field"]'), '7');
  sp(wProj).querySelector('[data-act="guard-perDay-save"]').click();
  assert.equal(sp(wProj).querySelector('[data-act="guard-perDay-save"]').dataset.focus, 'tests-setting:sample:guard:perDay');
  assert.equal(sp(wProj).querySelector('[data-act="guard-perDay-save"]').classList.contains('is-run'), true);
  // Switch to project 'other' and confirm sample's running state does not bleed onto other's Save button.
  wProj.CT_OVERLAYS.setProject('other');
  await settle();
  const otherSave = sp(wProj).querySelector('[data-act="guard-perDay-save"]');
  assert.equal(otherSave.dataset.focus, 'tests-setting:other:guard:perDay');
  assert.equal(otherSave.classList.contains('is-run'), false);
  // Show on sample's toast restores project 'sample'.
  const pToast = wProj.document.querySelector('#toast-stack .toast');
  assert.ok(pToast, 'switching project shows toast for sample');
  Array.from(pToast.querySelectorAll('button')).find((b) => b.textContent === 'Show').click();
  await settle();
  assert.equal(sp(wProj).querySelector('[data-act="guard-perDay-save"]').dataset.focus, 'tests-setting:sample:guard:perDay');
  assert.equal(sp(wProj).querySelector('[data-act="guard-perDay-save"]').classList.contains('is-run'), true);
});

// Bug it catches (#4642 E3): lost answer on suite-plan-file wrote "Not done" to .tests-note.
test('ACT_FEEDBACK E3: lost answer on suite-plan-file writes no Not done note', async () => {
  const d3 = suitePlanSnap([1, 2]);
  const w3 = v2({ query: '?tab=tests&view=map&project=sample' });
  w3.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w3, d3);
  w3.replies = { control: Promise.reject(new Error('network dropped')) };
  act(tp(w3), 'suite-file').click();
  await settle(); await settle();
  assert.doesNotMatch(said(w3), /Not done/i);
  assert.match(said(w3), /0 of 2/);
});

// Bug it catches (#4642 E3): Test settings Save wrote a failure alert instead of using lost().
test('ACT_FEEDBACK E3: Test settings Save uses lost() on dropped answer', async () => {
  const w3s = v2({ query: '?tab=tests&view=settings&project=sample' });
  deliver(w3s, snap());
  w3s.replies = { control: Promise.reject(new Error('network dropped')) };
  type(sp(w3s).querySelector('[data-act="guard-perDay-field"]'), '6');
  sp(w3s).querySelector('[data-act="guard-perDay-save"]').click();
  await settle(); await settle();
  assert.equal(sp(w3s).querySelector('.rules-refused'), null);
  assert.equal(sp(w3s).querySelector('.af-why'), null);
  assert.match(sp(w3s).querySelector('.af-sum[role="status"]').textContent, /No answer came back/);
  assert.doesNotMatch(setSaid(w3s), /Not saved/i);
});

// Bug it catches (#4642 E4): clicking a button with document.activeElement on body lost inline feedback or data-focus.
test('ACT_FEEDBACK E4: click with activeElement on body keeps inline feedback and data-focus', () => {
  const d4 = snap();
  d4.panels.tests.data.tests.suiteNow = { cores: 4 };
  const w4 = v2({ query: '?tab=tests&view=map&project=sample' });
  w4.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w4, d4);
  w4.replies = { control: new Promise(() => {}) };
  w4.document.body.focus?.();
  const planBtn = act(tp(w4), 'suite-plan');
  planBtn.click();
  assert.equal(act(tp(w4), 'suite-plan').classList.contains('is-run'), true);
  assert.equal(act(tp(w4), 'suite-plan').dataset.focus, 'suite-plan:sample');
});

// Bug it catches (#4642 E5, E8): suite-apply showed fake count / 2s poll, and backticked refusal reasons showed raw backticks.
test('ACT_FEEDBACK E5, E8: suite-apply shows no fake count or poll and renders code spans on refusal', async () => {
  const d5 = suitePlanSnap([1], {});
  d5.panels.tests.data.tests.suitePlan.toggles = [{ setting: 'test.cache', value: 'true', reason: 'faster' }, { setting: 'testTmpfs', value: 'true', reason: 'ram' }];
  const w5 = v2({ query: '?tab=tests&view=map&project=sample' });
  w5.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w5, d5);
  let resolveApply;
  w5.replies = { control: new Promise((r) => { resolveApply = r; }) };
  const applyBtn = () => act(tp(w5), 'suite-apply');
  applyBtn().click();
  assert.equal(applyBtn().textContent, 'Applying');
  assert.equal(applyBtn().querySelector('.af-fill'), null);
  const asksBefore = (w5.partAsks || []).length;
  advance(w5, 4000);
  await settle();
  assert.equal((w5.partAsks || []).length, asksBefore, 'suite-apply must not poll /part?tab=tests');
  resolveApply({ ...reply('setting `test.cache` locked'), ok: false, status: 409 });
  await settle(); await settle();
  assert.equal(applyBtn().textContent, 'Try again');
  // E8: refusal reason with backticks renders <code> inside button alert and toast detail
  const alert5 = tp(w5).querySelector('.af-why[role="alert"]');
  assert.equal(alert5.querySelector('code').textContent, 'test.cache');
  assert.doesNotMatch(alert5.textContent, /`/);
  w5.CT_OVERLAYS.go('queue', 'board');
  const toast5 = w5.document.querySelector('#toast-stack .toast');
  assert.equal(toast5.querySelector('small code').textContent, 'test.cache');
  assert.doesNotMatch(toast5.querySelector('small').textContent, /`/);
});

// Bug it catches (#4642 E5): healsSend wave 2 refusal dropped wave 1 entries from recorded refs.
test('ACT_FEEDBACK E5: healsSend wave 2 refusal keeps wave 1 entries recorded as done', async () => {
  const d5h = snap();
  const hIds = Array.from({ length: 21 }, (_, i) => `h${i + 1}`);
  d5h.panels.tests.data.healsOpen = hIds;
  d5h.panels.tests.data.tests.patternScan = { latest: { id: 'scan-w', patterns: [], cards: [], dropStale: hIds.map((id) => ({ id })) } };
  const w5h = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  w5h.DASH_APP.healsMax = { harm: 20, drop: 20 };
  deliver(w5h, toHeals(d5h));
  workspace(w5h, 'Self-Heal Triage');
  let resolveWave1;
  w5h.replies = { control: new Promise((r) => { resolveWave1 = r; }) };
  const dropBtn = () => pp(w5h).querySelector('.tests-patterns-drop .tests-act-row button');
  dropBtn().click();
  dropBtn().click();
  w5h.replies.control = { ...reply('wave 2 locked'), ok: false, status: 409 };
  resolveWave1(reply('dropped 20'));
  await settle(); await settle();
  const hState = w5h.ACT_FEEDBACK.stateOf('tests:sample:heals:drop:scan-w');
  assert.equal(hState.refs.has('h1'), true, 'wave 1 entry h1 stays recorded as done');
  assert.equal(pp(w5h).querySelector('.tests-patterns-drop .af-why[role="alert"]').textContent, 'wave 2 locked');
});

// Bug it catches (#4642 E5 F1, E1): single-wave Promote to Harm and Drop Stale / Duplicate refusals cleared failure
// state on redraw, and storing sent IDs on pk.sent lost them across a project switch and back.
test('ACT_FEEDBACK E5: single-wave harm and drop refusals keep Try again and alert on redraw and project switch until selection changes', async () => {
  const d = twoProjects();
  d.panels.tests.data.healsOpen = ['h1', 'h2', 'd1', 'd2'];
  d.panels.tests.data.tests.patternScan = { latest: { id: 'scan-1w', patterns: [], cards: [],
    promoteHarm: [{ id: 'h1', own: true }, { id: 'h2', own: true }],
    dropStale: [{ id: 'd1' }, { id: 'd2' }] } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  w.DASH_APP.healsMax = { harm: 20, drop: 20 };
  deliver(w, toHeals(d));
  workspace(w, 'Self-Heal Triage');
  w.replies = { control: { ...reply('heals locked'), ok: false, status: 409 } };

  const harmBtn = () => pp(w).querySelector('.tests-patterns-harm .tests-act-row button');
  harmBtn().click();
  harmBtn().click();
  await settle(); await settle();
  assert.equal(harmBtn().textContent, 'Try again');
  assert.equal(pp(w).querySelector('.tests-patterns-harm .af-why[role="alert"]').textContent, 'heals locked');

  const dropBtn = () => pp(w).querySelector('.tests-patterns-drop .tests-act-row button');
  dropBtn().click();
  dropBtn().click();
  await settle(); await settle();
  assert.equal(dropBtn().textContent, 'Try again');
  assert.equal(pp(w).querySelector('.tests-patterns-drop .af-why[role="alert"]').textContent, 'heals locked');

  // Switching to another project resets S.psPick; returning to sample must keep both refusals and their alerts.
  showAt(w, 'widgetshop');
  await settle();
  assert.ok(w.document.querySelector('#toast-stack .toast'), 'switching project keeps failure toast for sample');
  showAt(w, 'sample');
  await settle();
  workspace(w, 'Self-Heal Triage');
  assert.equal(harmBtn().textContent, 'Try again');
  assert.equal(pp(w).querySelector('.tests-patterns-harm .af-why[role="alert"]').textContent, 'heals locked');
  assert.equal(dropBtn().textContent, 'Try again');
  assert.equal(pp(w).querySelector('.tests-patterns-drop .af-why[role="alert"]').textContent, 'heals locked');

  // Changing selection clears the stale failure state for the previous selection.
  pp(w).querySelector('[data-item="harm:h2"] input[type="checkbox"]').click();
  assert.equal(pp(w).querySelector('.tests-patterns-harm .af-why[role="alert"]'), null);
  assert.notEqual(harmBtn().textContent, 'Try again');
});

// Bug it catches (#4642 E6): File prevention card did not bind to pattern-cluster-file:<repo>:<cluster>.
test('ACT_FEEDBACK E6: File prevention card binds to pattern-cluster-file focus', () => {
  const d6 = snap();
  d6.panels.tests.data.tests.patternScan = { latest: { id: 'scan-c',
    patterns: [{ id: 'p1', severity: 'P1', tier: 'LINT', target: 'a.sh', summary: 's' }],
    cards: [{ n: 1, title: 'Prevent c1', body: 'Check', pattern: 'p1', wave: 1, proof: ['e1'] }],
    clusterBatches: [{ id: 'c1', area: 'lib', ids: ['e1'] }],
    selfHeals: { clusters: [{ id: 'c1', sampleIds: ['e1'], count: 1, areaCount: 1 }] } } };
  const w6 = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  w6.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w6, toHeals(d6));
  workspace(w6, 'Self-Heal Triage');
  w6.replies = { control: new Promise(() => {}) };
  const cf = () => act(pp(w6), 'pattern-cluster-file');
  assert.equal(cf().dataset.focus, 'pattern-cluster-file:sample:c1');
  cf().click();
  assert.equal(w6.posts.length, 0);
  cf().click();
  assert.equal(w6.posts.at(-1).body.args.at(-1), '--queue');
  assert.equal(cf().classList.contains('is-run'), true);
  assert.equal(cf().textContent, 'Filing 1 of 1');
});

// Bug it catches (#4642 F2): starting a second cluster filing button under a shared fbKey left the first button in
// byFocus, so sync() painted c2's running state onto c1 and overwrote c1's data-focus.
test('ACT_FEEDBACK F2: switching shared fbKey to cluster c2 does not repaint cluster c1 on sync', async () => {
  const d = snap();
  d.panels.tests.data.tests.patternScan = { latest: { id: 'scan-c2',
    patterns: [{ id: 'p1', severity: 'P1', tier: 'LINT', target: 'a.sh', summary: 's' }],
    cards: [
      { n: 1, title: 'Prevent c1', body: 'Check 1', pattern: 'p1', wave: 1, proof: ['e1'] },
      { n: 2, title: 'Prevent c2', body: 'Check 2', pattern: 'p1', wave: 1, proof: ['e2'] },
    ],
    clusterBatches: [
      { id: 'c1', area: 'lib', ids: ['e1'] },
      { id: 'c2', area: 'lib', ids: ['e2'] },
    ],
    selfHeals: { clusters: [
      { id: 'c1', sampleIds: ['e1'], count: 1, areaCount: 1 },
      { id: 'c2', sampleIds: ['e2'], count: 1, areaCount: 1 },
    ] } } };
  const w = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  w.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w, toHeals(d));
  workspace(w, 'Self-Heal Triage');
  const c1Btn = () => pp(w).querySelector('[data-item="cluster:c1"] [data-act="pattern-cluster-file"]');
  const c2Btn = () => pp(w).querySelector('[data-item="cluster:c2"] [data-act="pattern-cluster-file"]');

  w.replies = { control: { ...reply('cluster 1 refused'), ok: false, status: 409 } };
  c1Btn().click();
  c1Btn().click();
  await settle(); await settle();
  assert.equal(c1Btn().textContent, 'Try again');
  assert.equal(c1Btn().dataset.focus, 'pattern-cluster-file:sample:c1');

  w.replies = { control: new Promise(() => {}) };
  c2Btn().click();
  c2Btn().click();
  w.ACT_FEEDBACK.sync(pp(w));
  assert.equal(c1Btn().dataset.focus, 'pattern-cluster-file:sample:c1');
  assert.equal(c1Btn().classList.contains('is-run'), false);
  assert.equal(c1Btn().textContent, 'File and queue prevention cards');
  assert.equal(c2Btn().dataset.focus, 'pattern-cluster-file:sample:c2');
  assert.equal(c2Btn().classList.contains('is-run'), true);
  assert.equal(c2Btn().textContent, 'Filing 1 of 1');
});

// Bug it catches (#4642 E7, E8): partial refusal before snapshot updates filed failed to refresh summary, retry only
// unfiled cards, or render backticked row alert as <code>.
test('ACT_FEEDBACK E7, E8: late snapshot after partial refusal updates summary, renders code span and retries unfiled cards', async () => {
  const d7 = suitePlanSnap([1, 2, 3, 4]);
  const w7 = v2({ query: '?tab=tests&view=map&project=sample' });
  w7.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w7, d7);
  let reject7;
  w7.replies = { control: new Promise((r) => { reject7 = r; }) };
  act(tp(w7), 'suite-file').click();
  reject7({ ...reply('card 3 of the suite plan could not be filed: missing `## Done when`.'), ok: false, status: 502 });
  await settle(); await settle();
  // Snapshot catches up with cards 1 and 2 filed.
  d7.panels.tests.data.tests.suitePlan.filed = { 1: '#701', 2: '#702' };
  next(w7, d7);
  await settle();
  assert.equal(tp(w7).querySelector('.af-foot .af-sum').textContent, '2 filed, 1 not filed, 1 not sent');
  assert.equal(act(tp(w7), 'suite-file').textContent, 'Try the 2 again');
  // E8: card 3 row alert renders `## Done when` as <code>
  const c3Why = tp(w7).querySelector('[data-item="card:3"] .af-why[role="alert"]');
  assert.equal(c3Why.querySelector('code').textContent, '## Done when');
  assert.doesNotMatch(c3Why.textContent, /`/);
  w7.replies = { control: reply(`Card 3: ${P}/703\nCard 4: ${P}/704`) };
  act(tp(w7), 'suite-file').click();
  await settle(); await settle();
  assert.deepEqual(w7.posts.filter((p) => p.body.action === 'suite-plan-file').map((p) => p.body.args).at(-1), [TA.ID1, '--cards', '3,4']);
});

// Bug it catches (#4642 E9): settings Save refusal showed more than one role="alert", or Cancel left Try again stuck.
test('ACT_FEEDBACK E9: settings Save refusal shows one alert and Cancel clears Try again on settings and seat', async () => {
  const w9 = v2({ query: '?tab=tests&view=settings&project=sample' });
  deliver(w9, snap());
  w9.replies = { control: { ...reply('refused'), ok: false, status: 409 } };
  type(sp(w9).querySelector('[data-act="guard-perDay-field"]'), '9');
  sp(w9).querySelector('[data-act="guard-perDay-save"]').click();
  await settle(); await settle();
  const settingRow = sp(w9).querySelector('[data-limit="guard-perDay"]');
  assert.equal(settingRow.querySelectorAll('[role="alert"]').length, 1);
  settingRow.querySelector('[data-act="guard-perDay-cancel"]').click();
  assert.equal(settingRow.querySelector('[data-act="guard-perDay-save"]').hidden, true);
  assert.equal(settingRow.querySelector('[data-act="guard-perDay-save"]').textContent, 'Save');

  TA.pick(sp(w9).querySelector('[data-act="tmodel-cli"]'), 'codex');
  const modelSel = sp(w9).querySelector('[data-act="tmodel-model"]');
  const firstModel = Array.from(modelSel.options).find((o) => o.value && o.value !== '*other').value;
  TA.pick(modelSel, firstModel);
  sp(w9).querySelector('[data-act="tmodel-save"]').click();
  await settle(); await settle();
  assert.equal(sp(w9).querySelector('[data-act="tmodel-save"]').textContent, 'Try again');
  sp(w9).querySelector('[data-act="tmodel-cancel"]').click();
  assert.equal(sp(w9).querySelector('[data-act="tmodel-save"]').disabled, true);
  assert.equal(sp(w9).querySelector('[data-act="tmodel-save"]').textContent, 'Save seat');
});

// Bug it catches (#4642 E10): ct-shell.css mobile rule globally stacked and stretched .rules-ctl rows.
// source check: jsdom does not apply responsive CSS media queries to verify mobile layout rules.
test('ACT_FEEDBACK E10: ct-shell.css mobile rule wraps feedback siblings without stacking .rules-ctl', () => {
  const shellMobile = cssAt(760, read('ct-shell.css'));
  assert.doesNotMatch(shellMobile, /(?:^|[\s,}])\.rules-ctl\s*\{/);
  assert.match(shellMobile, /(?:^|[\s,}])\.rules-ctl\s+\.af-why\s*(?:,[^{]*)?\{[^}]*flex-basis:\s*100%/);
  assert.match(shellMobile, /(?:^|[\s,}])\.rules-ctl\s+\.af-sum\s*(?:,[^{]*)?\{[^}]*flex-basis:\s*100%/);
});

// Bug it catches (#4642 reload & settings): a reload during filing lacked Waiting/Filed rows with no bar, and Save
// hid its green ✓ Saved state immediately when the draft cleared.
test('Reload recovery shows Filed/Waiting with no bar, and Test settings Save shows ring then ✓ Saved', async () => {
  const d = suitePlanSnap([1, 2, 3], { 1: '#401' });
  const w = v2({ query: '?tab=tests&view=map' });
  deliver(w, d);
  assert.equal(tp(w).querySelector('[data-item="card:1"]').classList.contains('is-done'), true);
  assert.equal(tp(w).querySelector('[data-item="card:2"]').classList.contains('is-wait'), true);
  assert.equal(tp(w).querySelector('.af-fill'), null, 'reload recovery draws no bar');
  assert.equal(tp(w).querySelector('.af-ring'), null, 'reload recovery draws no spinner');

  const w2 = v2({ query: '?tab=tests&view=settings' });
  deliver(w2, snap());
  let resolveSave;
  w2.replies = { control: new Promise((r) => { resolveSave = r; }) };
  type(sp(w2).querySelector('[data-act="guard-perDay-field"]'), '5');
  const save = () => sp(w2).querySelector('[data-act="guard-perDay-save"]');
  save().click();
  assert.equal(save().textContent, 'Saving');
  assert.ok(save().querySelector('.af-ring'));
  assert.equal(save().disabled, true);
  resolveSave(reply('saved'));
  await settle(); await settle();
  assert.equal(save().hidden, false, 'Save stays visible to show ✓ Saved');
  assert.equal(save().textContent, '✓ Saved');
  assert.equal(save().classList.contains('is-ok'), true);
  advance(w2, 2600);
  await settle();
  assert.equal(save().hidden, true, 'Save hides after 2.5 s');
});
