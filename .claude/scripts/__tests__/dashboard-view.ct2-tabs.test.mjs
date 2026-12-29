// SPDX-License-Identifier: Apache-2.0
// The page's tabs and what they keep (parts/app-tabs.js, app.js's Back and Forward): the address a move writes and
// what Back brings back, the live feed of the project in view after Back or Forward, a tip on a head tile the fit
// hides, and the line under a panel that says its snapshot is behind. On Control Tower v2's page (index.html).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { full, deliver, next, iso, cases, settle } from './dashboard-view.helpers.mjs';
import { v2, live, two, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const query = (w) => new URL(w.location.href).searchParams;

test('returning to AI CLIs before Check now finishes must not leave stale versions beside the new badge', async () => {
  const d = full(), pending = Promise.withResolvers();
  const codex = { state: 'up-to-date', version: '1.0', latest: '1.0', busyCards: [], busyProcesses: [] };
  const cached = { twoMachine: true, checkedAt: new Date(Date.parse(d.updatedAt) - 7 * 3600000).toISOString(),
    host: { clis: { codex } }, local: { error: 'Local probe failed', clis: {} }, drift: { clis: {} }, history: [] };
  d.panels.health.data.cliVersions = cached;
  const w = live({ list: ['health'], query: '?tab=overview&view=health' }, d);
  const fetch = w.fetch;
  w.fetch = async (url, options) => {
    if (url === 'api/clis') return { ok: true, json: async () => cached };
    if (url === 'api/clis/check') return pending.promise;
    return fetch(url, options);
  };
  $(w, '#sub-clis').click();
  await settle();
  $(w, '.health-clis button').click();
  $(w, '#sub-health').click();
  $(w, '#sub-clis').click();
  await settle();
  assert.match($(w, '.cli-versions tbody').textContent, /Up to date/);
  pending.resolve({ ok: true, json: async () => ({ ...cached, checkedAt: d.updatedAt,
    host: { clis: { codex: { ...codex, state: 'update-available', latest: '3.0' } } } }) });
  await settle();
  assert.equal($(w, '#sub-clis .sub-count')?.textContent, '1');
  assert.match($(w, '.cli-versions tbody').textContent, /Codex CLI.*Update available.*1\.0 → 3\.0/);
  assert.equal($(w, '.health-clis time').dateTime, d.updatedAt);
});

// Bug it catches: Back and Forward left a connecting feed subscribed to the previous project.
test('Back or Forward with the feed lost reopens it for the project of the address now in view', () => {
  const w = live({ query: '?tab=overview&project=sample&repo=sample' }, two());
  const es = w.sources[0];
  assert.equal(es.url, 'wss://dash.test/ws/feed?repo=sample');
  assert.deepEqual(w.eventSources, [], 'an EventSource per Board tab would exhaust HTTP connections');
  w.history.pushState({ tab: 'rules' }, '', '?tab=rules&project=widgetshop&repo=widgetshop');
  es.readyState = 0;  // still connecting to the previous project
  w.dispatchEvent(new w.PopStateEvent('popstate', { state: { tab: 'rules' } }));
  assert.equal(es.readyState, 2, 'the feed of sample is closed');
  assert.deepEqual(w.sources.slice(1).map((s) => s.url), ['wss://dash.test/ws/feed?repo=widgetshop'], 'one new feed, for widgetshop');
});

// Bug it catches: the Stages board's Push & Checks link (and Back or Forward) changed ?repo= on the tab in view, and
// the redraw at popstate never asked for that project's parts, so its controls waited for data until the next snapshot.
test('An address on the same tab with another ?repo= asks for that project\'s parts at once', async () => {
  const at = (repo) => { const u = new URL(w.CT_SHELL.addressOf(w.location.href, 'live', 'push')); u.searchParams.set('repo', repo); return u.toString(); };
  const d = two();
  ['board', 'rules'].forEach((id) => { d.panels[id].data.repos = ['sample', 'widgetshop']; });  // the feed holds sample's alone
  const w = live({ query: '?tab=overview' }, d);
  w.history.pushState(null, '', at('sample'));
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  w.partAsks = [];
  w.history.pushState(null, '', at('widgetshop'));
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.ok(w.partAsks.some((u) => u.startsWith('part?repo=widgetshop&')), `no part of widgetshop was asked for: ${w.partAsks}`);
});

// Bug it catches: Rules › Self-heals wrote ?view= and ?group= into the Self-heals address before it pushed Rules, so
// Back brought them back on Self-heals.
test('Rules › Self-heals puts its view and group in the Rules address alone: Back returns to Self-heals as it was', async () => {
  const w = v2({ query: '?tab=selfheals' }), d = full();
  const entry = { repo: 'sample', id: 'b1', area: 'area:board', effect: 'harm', why: 'w', time: iso(w.clock - 86400000), finding: '[P1] src/b1.js:4 the row lags' };
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], entries: [entry], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  const was = w.location.href, link = $(w, '.sh-rules');
  assert.ok(link, 'no Rules › Self-heals link');
  link.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }));
  assert.equal(query(w).get('tab'), 'rules');
  assert.equal(query(w).get('view'), 'settings', `the Rules address: ${w.location.href}`);
  // Rules' draw reads ?group= once and clears it, so the group the Rules address got shows as the group Rules opens.
  const pressed = Array.from(w.document.querySelectorAll('[data-act^="rules-set-"][aria-pressed="true"]'), (b) => b.dataset.act);
  assert.deepEqual(pressed, ['rules-set-automation'], `the Rules group opened, at ${w.location.href}`);
  const back = new Promise((r) => w.addEventListener('popstate', r, { once: true }));  // jsdom moves Back in a later task
  w.history.back();
  await back;
  assert.equal(w.location.href, was, 'the Self-heals address in Back is the one left');
});

// Bug it catches: a click with Ctrl, Command, Shift or Alt held, or with the middle button, went to Rules in this tab
// (its default prevented), not to the link's new tab or window; or the link named another view, group or project.
test('Rules › Self-heals leaves each modified or middle click to the browser, and its link names the view, group and project', () => {
  const w = v2({ query: '?tab=selfheals&project=sample&repo=sample' }), d = full();
  const entry = { repo: 'sample', id: 'b2', area: 'area:board', effect: 'harm', why: 'w', time: iso(w.clock - 86400000), finding: '[P1] src/b2.js:4 the row lags' };
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], entries: [entry], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  const was = w.location.href, link = $(w, '.sh-rules'), at = new URL(link.href, was).searchParams;
  assert.deepEqual(['tab', 'view', 'group', 'project', 'repo'].map((k) => at.get(k)), ['rules', 'settings', 'automation', 'sample', 'sample'], `the link: ${link.href}`);
  [{ ctrlKey: true }, { metaKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }].forEach((mods) => {
    const go = link.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0, ...mods }));
    assert.equal(go, true, `a click with ${JSON.stringify(mods)}: its default is left to the browser`);
    assert.equal(w.location.href, was, `a click with ${JSON.stringify(mods)}: the address of this tab`);
  });
});

// Bug it catches: a tab's new address (setTab's push) dropped only ?view=, so Rules' one-time ?rule= and ?group=,
// never read while Rules showed no project's rules, went on to the tab opened. Here Health's link to the Tests page.
test('A move to another tab by a panel\'s link drops Rules\' ?rule= and ?group=', () => {
  const d = full();
  d.panels.health.data.records[0].flaky = [{ case: 'tests/a.test.sh: one', count: 2, cards: 0, issue: null, files: ['tests/a.test.sh'] }];
  const w = v2({ query: '?tab=overview&view=health&group=automation&rule=dayusd', open: ['health'] });
  deliver(w, d);
  const link = $(w, '#panel-health [data-act="flaky-tests"]');
  assert.ok(link, 'no link to the flaky files on the Tests page');
  link.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }));
  assert.equal(query(w).get('tab'), 'tests');
  assert.deepEqual([query(w).get('rule'), query(w).get('group')], [null, null], w.location.href);
});

// Bug it catches: a fit that hid a head tile left a tip open on it, and the next draw placed the tip from the hidden
// tile's empty box, in the page's corner.
test('A tip open on a head tile closes when a fit hides that tile', () => {
  const d = full();
  d.panels.cost.data.cards.weekLeftOut = 2;  // Cost, 7 days (the first tile a fit hides) has a mark with a tip
  const w = live({ query: '?tab=overview' }, d), stats = $(w, '#stats');
  let room = 2000;
  Object.defineProperty(stats, 'clientWidth', { configurable: true, get: () => room });
  const own = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () { return this.matches('#stats > .stat') ? { left: 0, top: 0, right: 200, bottom: 20, width: 200, height: 20 } : own.call(this); };
  const mark = $(w, '#stats > .stat[data-stat="week"] [data-tip]');
  assert.ok(mark, 'Cost, 7 days has no mark with a tip');
  mark.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true }));
  assert.equal($(w, '#tip').hidden, false, 'the tip opens');
  room = 1000;
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: w.innerWidth - 400 });
  w.dispatchEvent(new w.Event('resize'));
  assert.equal(mark.closest('.stat').hidden, true, 'the fit hides Cost, 7 days');
  assert.equal($(w, '#tip').hidden, true, 'the tip of the hidden tile is closed');
});

// Bug it catches: a Metrics project tab drew the panel again in place with no pass over its help lines, so the Recent
// cards help line stayed on a project with no recent cards, under no list.
test('Metrics: a project tab with no recent cards shows no Recent cards help line, and the tab back shows it', () => {
  const w = v2({ query: '?tab=overview&view=metrics', open: ['metrics'] }), d = full(), m = d.panels.metrics.data;
  m.records.push({ ...m.records[0], repo: 'second' });
  deliver(w, d);
  const body = $(w, '#panel-metrics .panel-body');
  const line = () => Array.from(body.querySelectorAll('.help-line[data-help]')).filter((x) => x.textContent.startsWith('lead: issue opened'));
  const tab = (repo) => body.querySelector(`.metrics-tab[data-repo="${repo}"]`).click();
  assert.equal(line().length, 1, 'sample shows the Recent cards help line');
  tab('second');
  assert.ok(!body.querySelector('.recent-cards'), 'second has no Recent cards');
  assert.equal(line().length, 0, `no help line is left with no list: ${line().map((x) => x.outerHTML)}`);
  tab('sample');
  assert.equal(line().length, 1, 'back on sample, the help line shows again');
});

// Bug it catches: behind() checked only the panel's last child, so with Needs you's help line after the note it moved
// the note past the line on each draw, and the help lines were made anew while a project stayed behind.
test('Needs you: a new draw while the same project stays behind keeps the note and its help line in place', async () => {
  const w = v2({ open: ['needs'] }), d = full();
  d.panels.needs.data.behind = [{ repo: 'sample', at: iso(w.clock - 60000) }];
  deliver(w, d);
  const body = w.document.querySelector('#panel-needs .panel-body'), line = body.querySelector('.behind + .help-line[data-help]');
  assert.ok(line, `no help line after the behind note: ${body.innerHTML.slice(-400)}`);
  const d2 = full();
  d2.panels.needs.data.behind = d.panels.needs.data.behind;
  d2.panels.needs.data.items = (d2.panels.needs.data.items || []).slice(1);
  next(w, d2);
  await settle();
  assert.equal(body.querySelector('.behind + .help-line[data-help]'), line, 'the help line is the same node, after the note');
});

// Bug it catches: the old Board's KPI tiles linked index.html?tab=overview#panel-<id>, but the page's address reader
// gave route() no panel ids, so a saved link opened On the Belt and hid the panel it named. One page a link.
for (const [panel, dest, sub] of [['cost', 'telemetry', 'cost'], ['board', 'queue', 'board'], ['landed', 'live', 'landed']]) {
  test(`a saved KPI tile link #panel-${panel} opens the view that shows it`, () => {
    const w = v2({ query: `?tab=overview#panel-${panel}` });
    deliver(w, full());
    const at = w.document.documentElement.dataset;
    assert.deepEqual([at.ctDest, at.ctSub], [dest, sub]);
  });
}
