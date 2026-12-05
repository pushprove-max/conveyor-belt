// SPDX-License-Identifier: Apache-2.0
// Board speed 6b on Control Tower v2's page (index.html): the live feed's snapshot holds only the shown project's parts (no
// others in the Board's, Rules', Tests' and Benchmarks' parts, no Self-heals list). The page asks GET part for what a
// project or destination it shows lacks, keeps the answer, and shows the panels' loading state until it comes. A
// project is shown with Show (the strip's Scope: showAt()); a destination's count is its badge on the top bar.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { clone, full, iso, T0, P, panel, tile, cases, settle, state, later, heading } from './dashboard-view.helpers.mjs';
import { v2, $, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const REPOS = ['sample', 'widgetshop'];
const WIDGET = 'Widget only issue';
// Two projects, as data.js holds them: widgetshop under others, with a held issue of its own.
function two() {
  const d = full(), p = d.panels;
  p.machine.data.repos = REPOS;
  p.machine.data.projects = [p.machine.data.projects[0], { ...clone(p.machine.data.projects[0]), repo: 'widgetshop' }];
  const held = [{ repo: 'widgetshop', card: null, issue: 5, title: WIDGET, url: `${P}/5` }];
  // Each project's split of its open issues, which the Waiting to build tile sums.
  const open = (queued, you) => ({ count: 9, split: { queued, you, labelOrRule: 0, belt: 0 }, held: [] });
  p.board.data = { ...p.board.data, open: open(2, 1), repos: REPOS, others: { widgetshop: { ...clone(p.board.data), repo: 'widgetshop', held, open: open(3, 0) } } };
  p.rules.data = { ...p.rules.data, repos: REPOS, others: { widgetshop: { ...clone(p.rules.data), repo: 'widgetshop', held } } };
  for (const k of ['tests', 'bench']) p[k].data = { ...p[k].data, repos: REPOS, others: { widgetshop: { ...clone(p[k].data), repo: 'widgetshop' } } };
  p.declined.data.heals = [{ repo: 'sample', repoUrl: P, sorted: null, days: 30, areas: [], dropped: [],
    entries: [{ repo: 'sample', repoUrl: P, id: 'h000000000001', card: 'c3-63', issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null,
      area: 'area:board', time: iso(T0 - 86400000), why: 'a slower redraw', finding: '[P2] heal.js:1 a heal finding', effect: 'self-heals' }] }];
  return d;
}
// The snapshot event of that data.js for a page that shows repo (shown_only() in dashboard_server_base.py), with each
// part's rev (1 unless revs names another), counted in the server's run `run` (revsRun).
function cut(d, revs = {}, repo = 'sample', run = 'run-1') {
  const c = clone(d);
  for (const k of ['board', 'rules', 'tests', 'bench']) {
    if (c.panels[k].data.others && repo !== 'sample') c.panels[k].data = { ...c.panels[k].data.others[repo], repos: REPOS };
    if (c.panels[k].data.others) c.panels[k].data.others = {};
  }
  delete c.panels.declined.data.heals;
  c.revs = Object.fromEntries(Object.keys(c.panels).map((k) => [k, revs[k] || 1]));
  c.revsRun = run;
  return c;
}
// v2's page on the live feed, given the snapshot, at Queue › Held & Queued (the Board panel) unless opts.query names
// another place; the server answers GET part from data.js d (part_of()).
async function live(d, opts = {}) {
  const w = v2({ feed: true, ...opts, query: opts.query || '?tab=overview&view=board' });
  w.partBody = (url) => {
    const q = new URLSearchParams(url.slice(url.indexOf('?') + 1)), repo = q.get('repo');
    if (q.get('tab') === 'heals') return { panels: { declined: { error: null, data: { heals: d.panels.declined.data.heals } } } };
    const one = (k) => ({ error: null, data: { ...d.panels[k].data.others[repo], repos: REPOS, others: {} } });
    const ids = { overview: ['board', 'rules'], rules: ['rules'], tests: ['tests'], bench: ['bench'] }[q.get('tab')];
    return { panels: Object.fromEntries(ids.map((k) => [k, one(k)])) };
  };
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', cut(d));
  return w;
}
// The asks for a project's parts, and those for the Self-heals list: each snapshot asks for the list whatever tab is in
// view, as each tab's count reads it (askParts()).
const heals = (u) => /&tab=heals$/.test(u);
const asks = (w) => (w.partAsks || []).filter((u) => !heals(u));
const healAsks = (w) => (w.partAsks || []).filter(heals);
const text = (w, id) => panel(w, id).textContent;
// A destination's button on the top bar, and its count badge.
const nav = (w, k) => $(w, `#nav-${k}`);
const badge = (w, k) => nav(w, k).querySelector('.nav-badge');

// Bug it catches: a page that asks for nothing shows sample's Board under widgetshop (project() falls back to the part
// itself), or one that asks on every switch costs a request each time.
test('switching to another project makes one part request for it and draws its panels; switching back makes none', async () => {
  const w = await live(two());
  showAt(w, 'sample');
  assert.deepEqual(asks(w), [], 'the snapshot holds the shown project: nothing is asked');
  assert.equal(tile(w, 'queued').querySelector('.stat-value').textContent, '—', 'the Waiting to build tile is a dash while widgetshop is not held, not sample\'s count alone');
  showAt(w, 'widgetshop');
  assert.deepEqual(asks(w), ['part?repo=widgetshop&tab=overview'], 'one ask, for widgetshop\'s Overview parts');
  assert.equal(state(w, 'board'), 'loading', 'until the answer, the Board shows its loading state');
  assert.ok(!text(w, 'board').includes('Split the PROD stack'), 'and not sample\'s held issue');
  await settle(); await settle();
  assert.equal(state(w, 'board'), 'ready', 'the answer draws the Board');
  assert.ok(text(w, 'board').includes(WIDGET), 'with widgetshop\'s held issue');
  assert.equal(tile(w, 'queued').querySelector('.stat-value').textContent, '5', 'both projects held: the tile sums them');
  showAt(w, 'sample');
  assert.ok(text(w, 'board').includes('Split the PROD stack'), 'back on sample: its own held issue');
  showAt(w, 'widgetshop');
  assert.ok(text(w, 'board').includes(WIDGET), 'widgetshop again, from what the page kept');
  assert.equal(asks(w).length, 1, `switching back and again asks nothing more: ${asks(w).join(', ')}`);
});

// Bugs it catches: the Self-heals destination drawn from a snapshot with no list says the list is empty; and (review
// of #2640) a fresh feed elsewhere asked for no list, so Self-heals had no count where the account page showed one.
// The reply comes while Queue is in view (self-heals list h3bc6e9b53fee): with Self-heals opened first, a reply that
// drew the count only there passed. Its loading state is checked in the server-started-again case.
test('a snapshot asks for the Self-heals list once, wherever the page is: the badge counts it and Self-heals draws its entries', async () => {
  const w = await live(two());
  assert.deepEqual(healAsks(w), ['part?repo=sample&tab=heals'], 'one ask, from Queue, for the Self-heals list');
  await settle(); await settle();
  assert.equal(badge(w, 'selfheals').textContent, '1', 'the reply on Queue counts the entry on the Self-heals badge');
  nav(w, 'selfheals').click();
  assert.ok(text(w, 'selfheals').includes('a heal finding'), `the entry shows: ${text(w, 'selfheals').slice(0, 200)}`);
  assert.equal(healAsks(w).length, 1, 'the list kept: opening Self-heals asks nothing');
});

// Bug it catches: the Self-heals answer drew every panel of the tab whole (redrawAll), so the Belt, whose part had not
// changed, replaced the issue link that held the keyboard focus.
test('the Self-heals answer leaves an unchanged Belt card\'s focused issue link in place', async () => {
  const w = await live(two(), { query: '?tab=overview&view=active' }), link = () => panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] a');
  const was = link();
  was.focus();
  assert.deepEqual(healAsks(w), ['part?repo=sample&tab=heals'], 'the list is asked for while the link has the focus');
  await settle(); await settle();
  assert.equal(badge(w, 'selfheals').textContent, '1', 'the answer came: the badge counts it');
  assert.ok(link() === was, 'the Belt keeps its issue link node');
  assert.equal(w.document.activeElement, was, `the focus stays on the link, not on ${w.document.activeElement.tagName}`);
});

// Bug it catches: Presets' "Also apply to" and Set up a project's copy list each project of the Rules part's others;
// with the snapshot's empty others they offered no other project.
test('Rules › Presets asks for the Rules part of each project the snapshot left out, then lists it', async () => {
  const d = two(), r = d.panels.rules.data;
  // A saved preset that widgetshop alone has applied: Presets names it under Used by.
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null,
    presets: [{ id: 'saved-0', name: 'Night shift', from: null, version: 1, builtin: false, set: { cap: 3 }, what: 'A saved preset.' }] };
  r.others.widgetshop.control = { ...clone(r.control), preset: { id: 'saved-0', version: 1, at: iso(T0), set: { cap: 3 }, was: null } };
  const w = await live(d, { query: '?tab=rules&view=presets&project=sample' });
  assert.deepEqual(asks(w), ['part?repo=widgetshop&tab=rules'], 'one ask, for widgetshop\'s Rules part, though sample is shown');
  assert.equal(state(w, 'rules-presets'), 'loading');
  await settle(); await settle();
  assert.equal(panel(w, 'rules-presets').querySelector('.pre-card[data-preset="saved-0"] .pre-used').textContent, 'widgetshop');
});

// Bug it catches: an ask that failed left the panel loading for good, with no reason and no way to try again.
test('a failed ask shows the panel\'s error with the server\'s reason, and the next switch asks again', async () => {
  const d = two(), w = await live(d), body = w.partBody;
  w.partBody = () => null;
  w.partError = 'the Board holds no project widgetshop';
  showAt(w, 'widgetshop');
  await settle(); await settle();
  assert.equal(state(w, 'board'), 'error', 'the failed ask is an error, not a loading state for good');
  assert.equal(panel(w, 'board').querySelector('.state-detail').dataset.tip, 'Details: the Board holds no project widgetshop');
  w.partBody = body;
  showAt(w, 'sample'); showAt(w, 'widgetshop');
  assert.equal(asks(w).length, 2, 'the next switch to it asks again');
  await settle(); await settle();
  assert.ok(text(w, 'board').includes(WIDGET));
});

// Bug it catches: with nothing steered the snapshot's Board part has an empty others, and isEmpty read others: the
// panels said there was nothing where data.js drew the part.
test('a snapshot with no project steered and one project is not drawn as empty', async () => {
  const d = full();
  for (const k of ['board', 'rules', 'tests', 'bench']) d.panels[k].data = { repo: null, repos: ['sample'], others: { sample: d.panels[k].data } };
  const w = await live(d);
  assert.notEqual(state(w, 'board'), 'empty', text(w, 'board').slice(0, 200));
  assert.deepEqual(asks(w), []);
});

// Bug it catches: the page opened the feed with no project, so each snapshot held the project the Board steers and
// not the one in view: before the first snapshot the project list that checks ?project= is not there yet. And a
// reconnect asked for the project in view when the feed first opened, whether the switch came before the feed was lost
// or after (the browser retries the URL it has).
test('the feed asks for the snapshot of the project in view, on connect and on each reconnect after a switch', async () => {
  const w = await live(two(), { query: '?tab=overview&view=board&project=widgetshop' }), es = w.sources[0];
  const urls = () => w.sources.map((s) => [s.url, s.readyState]);
  assert.equal(es.url, 'events?repo=widgetshop', 'the first feed names the project the address filters to');
  showAt(w, 'sample');
  assert.equal(w.sources.length, 1, 'a switch while the feed is open keeps it');
  es.readyState = 0; es.emit('error');  // the browser reconnects
  assert.deepEqual(urls(), [['events?repo=widgetshop', 2], ['events?repo=sample', 0]], 'the reconnect is a new feed that names sample');
  w.sources[1].readyState = 0; w.sources[1].emit('error');
  assert.equal(w.sources.length, 2, 'a reconnect with the same project in view keeps its feed');
  showAt(w, 'widgetshop');  // lost while sample showed: the browser would retry events?repo=sample
  assert.deepEqual(urls(), [['events?repo=widgetshop', 2], ['events?repo=sample', 2], ['events?repo=widgetshop', 0]],
    'a switch while the feed reconnects opens it anew for widgetshop');
});

// Bug it catches: with every project shown, a ?repo= kept from an earlier filter made the feed ask for that project,
// though on v2 ?repo= is only the project the one-project panels steer, and the Board's own project is the one to send.
test('with every project shown, the feed asks for no project, whatever ?repo= says', async () => {
  const w = await live(two(), { query: '?tab=overview&view=board&repo=widgetshop' });
  assert.equal(w.sources[0].url, 'events');
});

// Bug it catches: before GET part answered, the Rules setup drew the snapshot's project (sample, not set up) over
// widgetshop's Rules, and its Set up acted on sample; the Rules badge counted sample's setup too.
test('while widgetshop\'s Rules part loads, no setup of the snapshot\'s project shows and the Rules badge has no mark', async () => {
  const d = two(), r = d.panels.rules.data;
  r.control = { ...r.control, onboarded: null };
  delete r.others.widgetshop.control.onboarded;  // an engine that never asks: widgetshop has no setup
  const w = await live(d, { query: '?tab=rules&project=widgetshop&repo=widgetshop' });
  const hidden = (id) => { const el = w.document.getElementById(id); return !el || el.hidden; };
  // Widgetshop's Rules part, and its Overview parts: v2's Action Dock shows them on every destination (app.alsoAsks).
  assert.deepEqual(asks(w), ['part?repo=widgetshop&tab=rules', 'part?repo=widgetshop&tab=overview']);
  assert.ok(hidden('onboard') && hidden('onboard-line'), 'no setup of sample over widgetshop\'s loading Rules');
  assert.equal(badge(w, 'rules').hidden, true, 'no mark for sample\'s setup');
  await settle(); await settle();
  assert.ok(hidden('onboard') && hidden('onboard-line'), 'widgetshop drawn: still no setup');
  showAt(w, 'sample');
  assert.equal(hidden('onboard-line'), false, 'sample in view: its setup line shows');
  assert.equal(badge(w, 'rules').hidden, false, 'and its mark');
});

// Bug it catches: a snapshot held while the owner scrolled was drawn from its own parts when the scroll ended, so the
// Board showed the snapshot's project (sample) over widgetshop, whose part GET part had put in meanwhile.
test('a snapshot held during a scroll draws the project in view from the parts the page holds when the scroll ends', async () => {
  const d = two(), w = await live(d, { query: '?tab=overview&view=board&project=widgetshop&repo=widgetshop' });
  await settle(); await settle();
  w.dispatchEvent(new w.Event('scroll'));
  w.sources[0].emit('snapshot', cut(d, { board: 2 }));
  await settle(); await settle();  // GET part answers while the page still scrolls
  assert.equal(asks(w).length, 2, 'the Board part\'s new rev asks for widgetshop again');
  w.clock += 1000; later(w);  // the scroll ends: the held snapshot is drawn
  assert.ok(text(w, 'board').includes(WIDGET), `widgetshop's held issue: ${text(w, 'board').slice(0, 200)}`);
  assert.ok(!text(w, 'board').includes('Split the PROD stack'), 'not sample\'s');
});

// Bug it catches: each reconnect's snapshot replaced every part the page held, so a project the page had asked for
// was asked for again though its parts had not changed.
test('a reconnect keeps the projects asked for while their revs stay; a part with a new rev is asked for again', async () => {
  const d = two(), w = await live(d), es = w.sources[0], ask = 'part?repo=widgetshop&tab=overview';
  showAt(w, 'widgetshop');
  await settle(); await settle();
  showAt(w, 'sample');
  es.emit('snapshot', cut(d));
  showAt(w, 'widgetshop');
  assert.deepEqual(asks(w), [ask], 'the same revs: widgetshop kept, nothing asked');
  assert.ok(text(w, 'board').includes(WIDGET));
  // A snapshot of widgetshop (the feed of a page that shows it) keeps sample, the project the last one held itself.
  es.emit('snapshot', cut(d, {}, 'widgetshop'));
  showAt(w, 'sample');
  assert.deepEqual(asks(w), [ask], 'sample kept from the last snapshot');
  assert.ok(text(w, 'board').includes('Split the PROD stack'));
  es.emit('snapshot', cut(d, { board: 2 }));
  showAt(w, 'widgetshop');
  assert.deepEqual(asks(w), [ask, ask], 'a new Board rev: widgetshop is asked for again');
});

// Bug it catches: a server started again counts its revs from 1, so its first snapshot had the revs of the parts the
// page held, and the page kept an old Self-heals list (and old projects' parts) and asked for none.
test('a snapshot of a server started again asks again for what the page held, though its revs are the same', async () => {
  const d = two(), w = await live(d), es = w.sources[0], ask = 'part?repo=sample&tab=heals';
  nav(w, 'selfheals').click();
  await settle(); await settle();
  es.emit('snapshot', cut(d));
  assert.deepEqual(healAsks(w), [ask], 'the same run and revs: the list kept');
  es.emit('snapshot', cut(d, {}, 'sample', 'run-2'));
  assert.deepEqual(healAsks(w), [ask, ask], 'another run: the list asked for again');
  assert.equal(state(w, 'selfheals'), 'loading');
});

// Bug it catches: Tests and Benchmarks did not ask for another project's part, so they showed the snapshot's project,
// or nothing, for it; or drew the answer's project under the snapshot's (sample's) name.
test('Tests and Benchmarks each ask once for another project\'s part and draw it', async () => {
  const w = await live(two(), { query: '?tab=overview&view=board&project=widgetshop&repo=widgetshop' });
  for (const [t, dest, name] of [['tests', 'tests', 'Tests'], ['bench', 'benchmarks', 'Benchmarks']]) {
    nav(w, dest).click();
    assert.equal(asks(w).at(-1), `part?repo=widgetshop&tab=${t}`, `opening ${name} asks for widgetshop's part`);
    assert.equal(state(w, t), 'loading', `${t} loads until the answer`);
    await settle(); await settle();
    assert.equal(state(w, t), 'ready', `${t} drawn from the answer`);
    assert.equal(heading(panel(w, t)), `${name}: widgetshop`, `${t} names the project it draws`);
  }
  assert.equal(asks(w).length, 3, asks(w).join(', '));
});
