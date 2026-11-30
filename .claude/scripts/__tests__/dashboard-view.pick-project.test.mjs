// SPDX-License-Identifier: Apache-2.0
// Issue 1342: with Show at "All projects", the panels of one project at a time (the Board's and the Rules part's on
// Overview, and the Rules, Tests and Benchmarks tabs) showed the project picked last, with nothing on the tab saying it
// was one project only. They now show a choice of project and no project's data; a pick there sets the same filter as
// Show in the machine head. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { clone, boot, deliver, next, full, iso, T0, panel, expand, pickProject, tabBtn, cases, order, act, settle, ruled, STORE, TA } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPOS = ['sample', 'widgetshop'];
const choice = (w, id) => panel(w, id).querySelector('[data-act="pick-project"]');
const shown = (w) => w.document.querySelector('#machine-head [data-act="project"]').value;
// The Rules tab's first panel, Presets, holds its choice (pickFirst() in parts/app-tabs.js); Rules says where it is.
const RULES_CHOICE = 'rules-presets';

// Two projects on the host: each part that holds one project at a time carries widgetshop under others.
function two() {
  const d = full(), p = d.panels;
  p.machine.data.repos = REPOS;
  p.machine.data.projects = [p.machine.data.projects[0], { ...clone(p.machine.data.projects[0]), repo: 'widgetshop' }];
  p.board.data = { ...p.board.data, repos: REPOS, others: { widgetshop: { ...p.board.data, repo: 'widgetshop', building: [], review: [], needs: [] } } };
  p.rules.data = { ...p.rules.data, repos: REPOS, others: { widgetshop: { ...p.rules.data, repo: 'widgetshop' } } };
  p.tests.data = { ...p.tests.data, repos: REPOS, others: { widgetshop: { repo: 'widgetshop', tests: { ...clone(p.tests.data.tests), files: [] }, machine: p.tests.data.machine } } };
  p.bench.data = { ...p.bench.data, repos: REPOS, others: { widgetshop: { ...clone(p.bench.data), repo: 'widgetshop' } } };
  return d;
}

// The Overview's panels of one project at a time; its others list the rows of every project.
const ONE = ['board-loop', 'board', 'rules-issues', 'board-push', 'rules-produce'];
// What each panel the tab shows (but the machine's, which lists every project, and on Overview the panels that list
// every project's rows) has in its body: the choice and nothing else, so no project's controls, rows or "Reading the
// runs…" sit beside it.
function onlyChoice(w, where) {
  const ids = order(w).filter((id) => id !== 'machine' && (where !== 'overview' || ONE.includes(id)));
  assert.ok(ids.length, `${where}: the tab shows panels`);
  for (const id of ids) {
    const body = expand(w, id).querySelector('.panel-body');  // opened: a collapsed panel is drawn only when open
    assert.deepEqual(Array.from(body.children, (c) => c.classList.contains('state')), [true], `${where}: ${id} shows the choice and nothing else (${body.innerHTML.slice(0, 160)})`);
  }
}

// Bug: after Show went back to "All projects", each of these tabs kept the project picked last and drew its data, so
// the owner read it as "all projects" showing one.
test('Show at All projects after one project: Overview, Rules, Tests and Benchmarks show the project choice and none of the first project\'s data', () => {
  const w = boot();
  deliver(w, two());
  pickProject(w, 'sample');
  assert.ok(panel(w, 'board').querySelector('.bcard'), 'with sample picked, the Board shows its cards');
  // Each tab is drawn with sample first (the Benchmarks tab then waits on its history), then Show goes to every project.
  for (const tab of ['rules', 'tests', 'bench']) tabBtn(w, tab).click();
  pickProject(w, '');
  const url = w.location.href;
  assert.equal(shown(w), '', `Show says every project (${url})`);
  for (const [tab, id] of [['bench', 'bench'], ['tests', 'tests'], ['rules', RULES_CHOICE], ['overview', 'board-loop']]) {
    tabBtn(w, tab).click();
    assert.ok(choice(w, id), `${tab}: the project choice (${url})`);
    assert.match(panel(w, id).textContent, /holds one project's settings/, `${tab}: it says it holds one project`);
    onlyChoice(w, tab);
  }
  assert.equal(panel(w, 'board').querySelector('.panel-title').textContent, 'Held and queued issues', 'Overview: the heading names no project');
});

// Bug: a pick in the choice must be the filter itself, or the machine head would say All projects over one project.
test('A project picked from the choice shows on the tab, and Show in the machine head names it', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, two());
  assert.ok(choice(w, RULES_CHOICE), 'Show starts at every project: the choice');
  choice(w, RULES_CHOICE).click();
  const url = new URL(w.location.href).searchParams;
  assert.equal(shown(w), 'sample', 'Show names the project picked');
  assert.deepEqual([url.get('project'), url.get('repo')], ['sample', 'sample'], 'the address keeps it');
  assert.equal(choice(w, RULES_CHOICE), null, 'the choice is gone');
  assert.equal(panel(w, 'rules').querySelector('.panel-title').textContent, 'Rules', 'the heading is the panel\'s name; Show names the project');
  assert.ok(panel(w, 'rules').querySelector('.rules-row'), 'its rules');
  pickProject(w, '');
  const again = panel(w, RULES_CHOICE).querySelector('[data-project="widgetshop"]');
  assert.ok(again, 'the choice lists each project');
  again.click();
  assert.equal(shown(w), 'widgetshop');
  assert.ok(panel(w, 'rules').querySelector('.rules-row'), 'its rules');
});

// Redesign B: Pause and stop holds a project's one pause, so with Show at All projects it holds no project's bar. Bugs
// it catches: the bar of the project picked last (or of the host's first) drawn under All projects, so a press paused
// a project nobody chose; or a press on a project button that leaves Pause and stop without that project's bar.
test('Pause and stop: at All projects it says "Pick a project"; a press on a project button draws that project\'s bar', () => {
  const w = boot();
  deliver(w, two());
  const loop = () => panel(w, 'board-loop');
  assert.equal(shown(w), '', 'Show starts at All projects');
  assert.match(loop().textContent, /Pick a project/, `Pause and stop: ${loop().textContent}`);
  assert.equal(loop().querySelector('.board-bar'), null, 'no bar of any project');
  assert.equal(act(loop(), 'pause'), null, 'and no Pause');
  loop().querySelector('[data-project="widgetshop"]').click();
  assert.equal(shown(w), 'widgetshop', 'Show names the project pressed');
  assert.ok(loop().querySelector('.board-bar'), 'the bar is drawn');
  assert.equal(act(loop(), 'pause').textContent, 'Pause widgetshop after current', 'the bar of that project');
  assert.equal(choice(w, 'board-loop'), null, 'the choice is gone');
});

// Guard: a panel that lists rows of every project (projects: true) is not turned into a choice.
test('Show at All projects: a panel that lists every project\'s rows still does', () => {
  const w = boot({ tab: 'rules', open: ['machine'] });  // Projects and Foremen starts collapsed
  deliver(w, two());
  pickProject(w, '');
  assert.deepEqual(Array.from(panel(w, 'machine').querySelectorAll('.project'), (p) => p.dataset.project), REPOS);
  assert.equal(choice(w, 'machine'), null, 'no choice in it');
});

// Bug (E1): each of these panels draws itself again from its own timer or reply (Stop now's arming running out, a
// history read, a save answered), and that draw put the project last shown over the choice.
test('Overview: the arming of Stop now running out, after Show went to All projects, leaves the choice alone', () => {
  const w = boot();
  deliver(w, two());
  pickProject(w, 'sample');
  act(panel(w, 'board-loop'), 'stop').click();
  pickProject(w, '');
  const arming = w.timeouts.filter((t) => t.ms === 5000);
  assert.ok(arming.length, 'Stop now armed a timer');
  arming.forEach((t) => t.fn());
  onlyChoice(w, 'overview');
});

test('Benchmarks: a history that arrives after Show went to All projects leaves the choice alone', async () => {
  const w = boot({ tab: 'bench' });
  const real = w.fetch;
  let open; const gate = new Promise((r) => { open = r; });
  let asked = 0;
  w.fetch = (url, o) => (/^bench\?/.test(url) ? (asked += 1, gate.then(() => real(url, o))) : real(url, o));
  deliver(w, two());
  pickProject(w, 'sample');
  assert.equal(asked, 1, 'the history of sample is being read');
  pickProject(w, '');
  open();
  await settle();
  onlyChoice(w, 'bench');
});

// The answer to the next control action waits until the returned function is called: it comes after Show went to every project.
const slowReply = (w) => { let open; const gate = new Promise((r) => { open = r; }); w.reply = { ok: true, status: 200, text: () => gate.then(() => 'sent to main') }; return open; };

test('Rules: a change answered after Show went to All projects leaves the choice alone', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, two());
  pickProject(w, 'sample');
  const open = slowReply(w);
  act(ruled(w).querySelector('[data-rule="suite"]'), 'suite-devbox').click();
  assert.equal(w.posts.length, 1, 'the change is out');
  pickProject(w, '');
  open();
  await settle();
  onlyChoice(w, 'rules');
});

test('Tests: a setting saved and answered after Show went to All projects leaves the choice alone', async () => {
  const w = boot({ tab: 'tests' });
  const d = two();
  d.panels.tests.data.tests.settings.slowIssues = false;
  deliver(w, d);
  pickProject(w, 'sample');
  const sec = TA.sp(w).querySelector('.tests-limits');
  const field = act(sec, 'slow-issues-field');
  field.value = 'true'; field.dispatchEvent(new w.Event('change'));
  const open = slowReply(w);
  act(sec, 'slow-issues-save').click();
  assert.equal(w.posts.length, 1, 'the save is out');
  pickProject(w, '');
  open();
  await settle();
  onlyChoice(w, 'tests');
});

// Bug (E2): the choice sat in the first panel of the tab even when the saved layout hid it, so no choice showed.
test('A panel hidden in the layout does not hold the choice: the next panel shown does, and a hiding made later moves it', () => {
  const w = boot({ store: { [STORE]: JSON.stringify({ tabs: { overview: { hidden: ['board-loop'] } } }) } });
  deliver(w, two());
  assert.equal(panel(w, 'board-loop').hidden, true, 'the saved layout hides Pause and stop');
  assert.ok(choice(w, 'board'), 'the choice is in Held and queued issues, the first such panel shown');
  assert.equal(choice(w, 'board-loop'), null, 'and not in the hidden Pause and stop');
  const box = w.document.getElementById('show-board-loop');
  box.checked = true; box.dispatchEvent(new w.Event('change'));
  assert.ok(choice(w, 'board-loop'), 'Pause and stop shown again holds it');
  assert.equal(choice(w, 'board'), null, 'and Held and queued issues no longer does');
  box.checked = false; box.dispatchEvent(new w.Event('change'));
  assert.ok(choice(w, 'board'), 'Pause and stop hidden again: the choice moves back');
});

// Bug (E5): the live feed sends a changed part at a time, Benchmarks' own before the machine part that lists the projects.
// Benchmarks drew from the old list (one project: its data), and the machine part that added the second project drew only
// the panels of that part, so with Show at every project the tab kept the one project's data and no choice.
test('Live feed: a second project that joins after Benchmarks was drawn gives it the project choice, and one that leaves gives its data back', () => {
  const w = boot({ tab: 'bench', feed: true });
  const es = w.sources[0];
  es.readyState = 0; es.emit('error'); // the feed opens after a first failed try: the page is drawn from data.js meanwhile
  deliver(w, full());
  es.readyState = 1; es.emit('open');
  assert.equal(choice(w, 'bench'), null, 'one project on the host: Benchmarks shows its data');
  const joined = two().panels;
  es.emit('panel', { id: 'bench', part: joined.bench, updatedAt: iso(T0) });
  assert.equal(choice(w, 'bench'), null, 'the list still has one project when Benchmarks\' own part comes first');
  es.emit('panel', { id: 'machine', part: joined.machine, updatedAt: iso(T0) });
  assert.ok(choice(w, 'bench'), 'the machine part names two projects: Benchmarks shows the choice');
  assert.equal(panel(w, 'bench').dataset.state, 'empty');
  es.emit('panel', { id: 'machine', part: full().panels.machine, updatedAt: iso(T0 + 1000) });
  assert.equal(choice(w, 'bench'), null, 'one project again: the choice is gone');
  assert.equal(panel(w, 'bench').dataset.state, 'ready', 'and Benchmarks shows its data');
});

// Bug (E6): each new snapshot has a new read time, so a panel's part differs, and the choice was built again for it: the
// button that had the keyboard focus was replaced, and the focus went to the page.
test('The project choice a snapshot leaves as it is: the button with the focus keeps it', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, two());
  const button = choice(w, RULES_CHOICE);
  button.focus();
  assert.equal(w.document.activeElement, button, 'the button has the focus');
  const d = two();
  d.panels.rules.data.readAt = '2026-11-09T17:05:00Z';
  d.updatedAt = iso(T0 + 15000);
  next(w, d);
  assert.equal(choice(w, RULES_CHOICE), button, 'the same button is in the panel');
  assert.equal(w.document.activeElement, button, 'and it still has the focus');
  // A third project is another choice: drawn again, whole.
  const more = two();
  more.panels.machine.data.repos = [...REPOS, 'gadgetworks'];
  next(w, more);
  assert.deepEqual(Array.from(panel(w, RULES_CHOICE).querySelectorAll('[data-act="pick-project"]'), (b) => b.dataset.project), [...REPOS, 'gadgetworks']);
});
