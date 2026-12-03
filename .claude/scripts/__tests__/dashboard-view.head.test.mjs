// SPDX-License-Identifier: Apache-2.0
// The Board's head, its panel heads and the pages beside it, as issue 408 made them clear: the restart only where the
// fault is, the head tiles' one colour and their words for a gap or a dash, hide and width in Customize only (never
// hiding Needs you), one project picker, the machine under the login page's name and the Board's own head on the
// account page. Shared
// setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { T0, STORE, OVERVIEW, read, boot, bootFiles, panel, deliver, settle, pending, tick, full, fig, tile, act, cases, pickProject, heading, kept, next, clone, iso, P } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// UX12: "Restart collector" sat in the head on every tab all day, unexplained, while the mark said Live. It is in the
// Health panel, beside the data's age; the head shows it, as "Restart the Board's feed", only while the mark says
// Stale, No data or Feed stopped.
test('the Board\'s feed is restarted from the Health panel, and from the head only while the mark says it is at fault', async () => {
  const w = boot();
  const head = w.document.getElementById('restart');
  assert.equal(head.textContent, 'Restart the Board\'s feed');
  assert.equal(head.hidden, true, 'loading: not in the head');
  deliver(w, full());
  assert.equal(head.hidden, true, 'live: not in the head');
  const inHealth = () => panel(w, 'health').querySelector('[data-act="restart"]');
  assert.equal(inHealth().textContent, 'Restart the Board\'s feed');
  w.reply = { ok: true, status: 202, text: () => Promise.resolve('restarting') };
  // A restart costs the collector's time (issue 407): here too the first click only asks.
  assert.equal(inHealth().dataset.guard, 'spend');
  inHealth().click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click only asks');
  assert.equal(inHealth().textContent, 'Click again to restart the Board\'s feed');
  inHealth().click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'restart', body: {} }]);
  assert.match(w.document.getElementById('restart-note').textContent, /Restarting/);
  assert.match(inHealth().closest('dd').textContent, /Restarting\. The page catches up/, 'the answer shows beside the button');
  tick(w, 400000);
  assert.equal(w.document.getElementById('status').textContent, 'Stale');
  assert.equal(head.hidden, false, 'stale: in the head');
  w.reply = { ok: false, status: 429, text: () => Promise.resolve('restarted under a minute ago') };
  head.click(); head.click();
  await settle();
  assert.equal(w.document.getElementById('restart-note').textContent, 'Not restarted: restarted under a minute ago');
  const none = boot();
  pending(none, 'data.js').dispatchEvent(new none.Event('error'));
  assert.equal(none.document.getElementById('status').textContent, 'No data');
  assert.equal(none.document.getElementById('restart').hidden, false, 'no data: in the head');
});

// UX13: Today was violet and Landed today green, so colour said nothing in particular; a cost with a gap said why only
// on hover, which a phone has not. Only Needs you has a colour (red above zero); a tap on a figure that leaves
// something out, or on a dash, says why under it, and the next tap opens its panel.
test('the head tiles: only Needs you has a colour, and a tap says in words what a figure leaves out or why it is a dash', () => {
  const w = boot();
  const data = full();
  data.panels.cost.data.cards.todayLeftOut = 2;
  // A cost part that was read: no card landed in the 7 days (snapshot.sh's perLanded is null then), and the 7 days not
  // priced (the price table could not be run). Issue 445: both dashes said "Not read yet".
  Object.assign(data.panels.cost.data.cards, { perLandedUsd: null, weekUsd: null, landedAfter: { 1: 0, 2: 0, 3: 0, more: 0 } });
  delete data.panels.landed;
  deliver(w, data);
  const tones = Object.fromEntries(Array.from(w.document.querySelectorAll('#stats > .stat'), (t) => [t.dataset.stat, t.dataset.tone || null]));
  assert.deepEqual(tones, { today: null, week: null, per: null, belt: null, queued: null, landed: null, needs: 'bad' }, 'red is Needs you above zero alone');
  const gap = (k) => tile(w, k).querySelector('.stat-gap');
  assert.equal(gap('today').hidden, true, 'the words show only once asked for');
  tile(w, 'today').click();
  assert.equal(gap('today').hidden, false);
  assert.equal(gap('today').textContent, '2 steps have no price');
  assert.notEqual(w.document.activeElement, w.document.getElementById('panel-cost'), 'the first tap does not open the panel');
  tile(w, 'today').click();
  assert.equal(w.document.activeElement, w.document.getElementById('panel-cost'), 'the next tap opens its panel');
  assert.equal(fig(w, 'landed'), '—');
  tile(w, 'landed').click();
  assert.equal(gap('landed').textContent, 'Not read yet', 'a dash says it was not read');
  assert.equal(fig(w, 'per'), '—');
  tile(w, 'per').click();
  assert.equal(gap('per').textContent, 'No card landed in 7 days', 'a dash that was read says why, not "not read"');
  assert.match(tile(w, 'per').title, /\(no card landed in 7 days\)/);
  tile(w, 'week').click();
  assert.equal(gap('week').textContent, 'Not priced', 'a cost read without its prices says so');
  tile(w, 'belt').click();
  assert.equal(gap('belt').hidden, true, 'a whole figure has nothing to explain: its tap opens its panel');
  assert.equal(w.document.activeElement, w.document.getElementById('panel-belt'));
});

// UX39: a panel head carried a width word and an ×; the × read as "close", and one stray tap on a phone took Needs you
// off the page until Customize brought it back. Hiding is in Customize, which has no switch to hide Needs you, and a
// layout kept with Needs you hidden shows it. Bug (#97): width was in Customize only, a sheet away from the panel; the
// head's width control sets it there and saves it, and Customize has no width setting left.
test('D1: a panel head\'s width control sets its width and the saved layout; Customize hides panels, sets no width, and never hides Needs you', () => {
  const w = boot();
  deliver(w, full());
  for (const id of OVERVIEW) {
    const tools = Array.from(panel(w, id).querySelectorAll('.panel-head .tool'), (t) => t.className.replace('tool ', ''));
    assert.deepEqual(tools, ['drag', 'size', 'move move-up', 'move move-down', 'collapse'], `${id}: the head sizes, moves and collapses, nothing else`);
  }
  const size = panel(w, 'belt').querySelector('.panel-head select.size');
  assert.equal(size.id, 'size-belt');
  assert.equal(size.value, 'wide');
  size.value = 'small'; size.dispatchEvent(new w.Event('change'));
  assert.equal(panel(w, 'belt').dataset.size, 'small', 'the panel takes the width');
  assert.equal(kept(w).sizes.belt, 'small', 'and the layout keeps it');
  assert.equal(panel(w, 'belt').hidden, false, 'the width control hides nothing');
  const sheet = w.document.getElementById('customize-body');
  assert.equal(sheet.querySelector('select'), null, 'Customize has no width setting');
  assert.equal(sheet.querySelector('#size-belt'), null);
  const row = (id) => w.document.getElementById(`show-${id}`).closest('.custom-row');
  assert.equal(w.document.getElementById('show-needs').disabled, true, 'no switch hides Needs you');
  assert.equal(row('needs').querySelector('label').textContent, 'Needs you (always shown)');
  assert.ok(w.document.getElementById('show-belt'), 'another panel can be hidden');
  const again = boot({ store: { [STORE]: JSON.stringify({ tabs: { overview: { hidden: ['needs', 'belt'] } } }) } });
  assert.equal(panel(again, 'needs').hidden, false, 'a kept layout that hid Needs you shows it');
  assert.equal(panel(again, 'belt').hidden, true, 'and keeps the other panel hidden');
});

// UX34: the bar said "All projects" while the Board and the Rules each showed one project from a select of their own,
// so a figure could not be told apart from another. Show in the machine head is the one select; the Board and the
// Rules show the project it picks and name it in their heading. With Show at every project they show a choice of
// project (buttons that set Show, issue 1342), not a select and not the last project.
// Redesign B: a heading is the panel's short name; the machine head's Show names the project, not the heading.
test('one project select: the Board and the Rules have no select of their own, follow Show, and keep their headings', () => {
  const d = full();
  const two = ['sample', 'widgetshop'];
  d.panels.machine.data.repos = two;
  Object.assign(d.panels.board.data, { repos: two, others: { widgetshop: { ...d.panels.board.data, repo: 'widgetshop' } } });
  Object.assign(d.panels.rules.data, { repos: two, others: { widgetshop: { ...d.panels.rules.data, repo: 'widgetshop' } } });
  const w = boot();
  deliver(w, d);
  const show = w.document.querySelector('#machine-head [data-act="project"]');
  assert.equal(show.value, '', 'Show says every project');
  assert.equal(w.document.querySelectorAll('#grid select[data-act="repo"]').length, 0, 'no select of its own in a panel');
  pickProject(w, 'sample');
  assert.equal(heading(panel(w, 'board')), 'Held and queued issues', 'the heading does not name the project');
  assert.equal(show.value, 'sample', 'Show names the one project shown');
  pickProject(w, 'widgetshop');
  assert.equal(heading(panel(w, 'board')), 'Held and queued issues');
  w.document.getElementById('tab-rules').click();
  assert.equal(act(panel(w, 'rules'), 'repo'), null);
  assert.equal(heading(panel(w, 'rules')), 'Rules');
  assert.equal(w.document.querySelector('#machine-head [data-act="project"]').value, 'widgetshop');
});

// UX25: the login page said nothing of which machine's Board it was, which matters with more than one.
test('the login page names the machine under "Conveyor Board", from the address it was opened at', () => {
  const { JSDOM } = createRequire(import.meta.url)('jsdom');
  const at = (url) => {
    const w = new JSDOM(read('login.html'), { url, runScripts: 'outside-only' }).window;
    w.fetch = () => Promise.resolve({ ok: false, status: 401 });
    w.eval(read('login.js'));
    const p = w.document.getElementById('login-machine');
    assert.equal(p.previousElementSibling.textContent, 'Conveyor Board', 'under the name');
    return p.textContent;
  };
  assert.equal(at('https://studio.local:8443/login'), 'on studio');
  assert.equal(at('https://192.0.2.7:8443/login'), 'on 192.0.2.7', 'an address is shown as it is');
  assert.equal(at('https://localhost:8443/login'), 'on this machine');
});

// UX25: the account page had a bare head of its own, "Conveyor · Account and users" and one button back, with no
// tiles, no status mark and no tabs. It has the Board's head, drawn from the same data, its tabs links back.
test('the account page has the Board\'s head: the name, the tiles, the status mark and the tabs, each a link to the Board', () => {
  const page = read('account.html'), board = read('index.html');
  const headOf = (html) => /<header class="top">[\s\S]*?<div class="top-meta">/.exec(html)[0].replace(/ *<!--[\s\S]*?-->\n/g, '');
  assert.equal(headOf(page), headOf(board), 'the same name and tiles');
  const { JSDOM, VirtualConsole } = createRequire(import.meta.url)('jsdom');
  const w = new JSDOM(page, { url: 'https://dash.test/account.html', runScripts: 'outside-only', virtualConsole: new VirtualConsole() }).window;
  w.setInterval = () => 0;
  w.Date.now = () => T0;  // the snapshot's time: it is fresh
  w.matchMedia = () => ({ matches: false, addEventListener() {} });
  w.fetch = () => new Promise(() => {});
  Object.defineProperty(w.document, 'hidden', { get: () => false });  // jsdom's page is hidden: this one is in view
  w.eval(read('app.js')); w.eval(read('head.js')); bootFiles(w);
  assert.deepEqual(Array.from(w.document.querySelectorAll('#tabs a.tab'), (a) => [a.textContent, a.getAttribute('href')]),
    [['Overview', 'index.html?tab=overview'], ['3D View', 'index.html?tab=belt3d'], ['Rules', 'index.html?tab=rules'], ['Tests', 'index.html?tab=tests'], ['Self-heals', 'index.html?tab=selfheals'], ['Benchmarks', 'index.html?tab=bench']]);
  assert.equal(w.document.querySelectorAll('#stats > .stat').length, 7, 'the seven tiles');
  assert.equal(w.document.querySelector('#stats .stat[data-stat="needs"]').getAttribute('href'), 'index.html?tab=overview#panel-needs', 'a tile opens its panel on the Board');
  assert.equal(w.document.getElementById('status').textContent, 'Loading', 'the status mark');
  w.DASH = full();
  w.document.head.querySelector('script[src^="data.js"]').dispatchEvent(new w.Event('load'));
  assert.equal(w.document.getElementById('status').textContent, 'Polling');
  assert.equal(w.document.querySelector('#stats .stat[data-stat="needs"] .stat-value').textContent, '2', 'drawn from the Board\'s data');
  assert.equal(w.document.title, 'Conveyor: account and users', 'the Board\'s count is not put in the account page\'s title');
  assert.equal(w.document.querySelector('.top-actions [aria-current="page"]').textContent, 'Account');
  assert.equal(w.location.search, '', 'the account page\'s address is left as it is');
});

// The account page has no panels, and the feed's later changes come one panel at a time: they were dropped as for no
// panel of the page, so its tiles stayed at the snapshot's figures while its mark said Live.
test('the account page\'s head follows the live feed\'s changes, not only its snapshot', () => {
  const { JSDOM, VirtualConsole } = createRequire(import.meta.url)('jsdom');
  const w = new JSDOM(read('account.html'), { url: 'https://dash.test/account.html', runScripts: 'outside-only', virtualConsole: new VirtualConsole() }).window;
  w.setInterval = () => 0;
  w.Date.now = () => T0;
  w.matchMedia = () => ({ matches: false, addEventListener() {} });
  w.fetch = () => new Promise(() => {});
  const sources = [];
  w.EventSource = class {
    constructor(url) { this.url = url; this.on = {}; sources.push(this); }
    addEventListener(type, fn) { (this.on[type] = this.on[type] || []).push(fn); }
    close() {}
    emit(type, data) { for (const fn of this.on[type] || []) fn(data === undefined ? { type } : { type, data: JSON.stringify(data) }); }
  };
  Object.defineProperty(w.document, 'hidden', { get: () => false });  // jsdom's page is hidden: this one is in view
  w.eval(read('app.js')); w.eval(read('head.js')); bootFiles(w);
  assert.equal(sources.length, 1, 'the account page follows the feed');
  const es = sources[0], needs = () => w.document.querySelector('#stats .stat[data-stat="needs"] .stat-value').textContent;
  es.emit('open');
  es.emit('snapshot', full());
  assert.equal(needs(), '2');
  const part = JSON.parse(JSON.stringify(full().panels.needs));
  part.data.cards.waiting = [];
  part.data.cards.blocked = [];
  es.emit('panel', { id: 'needs', part, updatedAt: new Date(T0).toISOString() });
  assert.equal(needs(), '0', 'the change redraws the tile');
  assert.equal(w.document.getElementById('status').textContent, 'Live');
});

// accountHead(store): account.html with the scripts it lists before boot.js run in order, then boot.js and the files it
// loads; store: this browser's kept layout and settings. sources: the live feeds it opened (emit(type, data) sends one event).
function accountHead(store = {}) {
  const { JSDOM, VirtualConsole } = createRequire(import.meta.url)('jsdom');
  const w = new JSDOM(read('account.html'), { url: 'https://dash.test/account.html', runScripts: 'outside-only', virtualConsole: new VirtualConsole() }).window;
  for (const [k, v] of Object.entries(store)) w.localStorage.setItem(k, v);
  w.setInterval = () => 0;
  w.Date.now = () => T0;
  w.matchMedia = () => ({ matches: false, addEventListener() {} });
  w.fetch = () => new Promise(() => {});
  w.sources = [];
  w.EventSource = class {
    constructor(url) { this.url = url; this.on = {}; w.sources.push(this); }
    addEventListener(type, fn) { (this.on[type] = this.on[type] || []).push(fn); }
    close() {}
    emit(type, data) { for (const fn of this.on[type] || []) fn(data === undefined ? { type } : { type, data: JSON.stringify(data) }); }
  };
  Object.defineProperty(w.document, 'hidden', { get: () => false });  // jsdom's page is hidden: this one is in view
  const srcs = Array.from(w.document.querySelectorAll('body script[src]'), (s) => s.getAttribute('src'));
  srcs.slice(0, srcs.indexOf('boot.js')).forEach((src) => w.eval(read(src)));
  bootFiles(w);
  return w;
}

// Bug it catches (review of #2640): the account page drew its tabs as links with their names alone, so with two cards
// for the owner, one more blocked and the loop paused the Board said "Overview · 4" and Account said "Overview".
// Each tab link carries the count and the words the Board's own tab has for the same data.
test('the account page\'s tab links show the Board\'s counts for the same data', () => {
  const data = full();
  data.panels.needs.data.cards.blocked.push({ ...clone(data.panels.needs.data.cards.blocked[0]), card: 'c2-14', issue: 14 });
  data.panels.board.data.state = 'paused';
  const board = boot();
  deliver(board, data);
  const w = accountHead();
  assert.deepEqual(w.scriptErrors, [], 'the panel files load on the account page');
  w.sources[0].emit('open');
  w.sources[0].emit('snapshot', data);
  const counts = (els) => els.map((e) => [e.dataset.tab, e.querySelector('.tab-count').textContent, e.getAttribute('aria-label')]);
  const want = counts(Array.from(board.document.querySelectorAll('#tabs button.tab')));
  assert.ok(want.find(([t]) => t === 'overview')[1] !== '', 'the Board counts something on Overview');
  assert.deepEqual(counts(Array.from(w.document.querySelectorAll('#tabs a.tab'))), want);
  assert.ok(!w.document.getElementById('grid') && !w.document.querySelector('.panel[data-panel]'), 'the account page draws no Board panel');
  // A later part from the feed changes the count, as on the Board.
  const part = clone(data.panels.needs);
  part.data.cards.waiting = []; part.data.cards.blocked = [];
  w.sources[0].emit('panel', { id: 'needs', part, updatedAt: new Date(T0).toISOString() });
  assert.equal(w.document.querySelector('#tabs a.tab[data-tab="overview"] .tab-count').textContent, '· 1', 'only the pause is left');
});

// Bug it catches (review of #2640): the live feed's snapshot holds no Self-heals list, and the account page asked only
// for the parts of the tab it names (Overview), so with one live entry the Board said "Self-heals · 1" and Account
// said "Self-heals". The account page asks for the list too, and its tab link counts the entry.
test('the account page asks for the Self-heals list the snapshot leaves out, and counts it', async () => {
  const data = full(), heals = [{ repo: 'sample', repoUrl: P, sorted: null, days: 30, areas: [], dropped: [],
    entries: [{ repo: 'sample', repoUrl: P, id: 'h000000000001', card: 'c3-63', issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null,
      area: 'area:board', time: iso(T0 - 86400000), why: 'a slower redraw', finding: '[P2] heal.js:1 a heal finding', effect: 'self-heals' }] }];
  const w = accountHead(), asks = [];
  w.fetch = (url) => {
    asks.push(url);
    const panels = { declined: { data: { ...clone(data.panels.declined.data), heals } } };
    return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ panels }) });
  };
  const snap = clone(data);
  delete snap.panels.declined.data.heals;  // as the live feed sends it (shown_only() in dashboard_server_base.py)
  w.sources[0].emit('open');
  w.sources[0].emit('snapshot', snap);
  assert.ok(asks.some((u) => /^part\?repo=[^&]+&tab=heals$/.test(u)), `the page asks for the list: ${asks.join(', ')}`);
  await settle(); await settle();
  const link = w.document.querySelector('#tabs a.tab[data-tab="selfheals"]');
  assert.equal(link.querySelector('.tab-count').textContent, '· 1');
  assert.equal(link.getAttribute('aria-label'), 'Self-heals: 1 entry on the list');
});

// Bug it catches (review of #2640): the account page applied the kept theme but not the density, so with Compact chosen
// in Customize it kept Comfortable and fitted its At a glance tiles at other widths than the Board.
test('the account page takes the density kept in Customize', () => {
  const w = accountHead({ [STORE]: JSON.stringify({ density: 'compact', theme: 'dark' }) });
  assert.equal(w.document.documentElement.dataset.density, 'compact');
  assert.equal(w.document.documentElement.dataset.theme, 'dark');
});

// Issue 1538: the cap counts every card on the belt but a landed one, a card that waits on another card too. Bug it
// catches: the tile took the part's waiting count off its figure and named those cards as not counted, so the owner
// saw fewer cards against the cap than the belt held. The part still carries waiting here, as an older Board's does.
test('the On the belt tile counts every card on the belt, a waiting one too, and names none as left out', () => {
  const w = boot();
  const data = full();
  data.panels.belt.data.waiting = 1;
  deliver(w, data);
  assert.equal(fig(w, 'belt'), '2 of 3', 'two cards on the belt, one waiting: both count');
  tile(w, 'belt').click();
  assert.equal(tile(w, 'belt').querySelector('.stat-gap').hidden, true, 'no card is named as left out: the tap opens the panel');
});

// Issue 1538: a card that lands (offCap, as the loop marks it) is left out of the cap's count before it has landed
// (landed true). Bug it catches: the tile counted it, so the owner saw a full cap while the loop picked a new card.
// A card in the step landing that the loop counts (rebuilt after a landing conflict, or waiting for a release run:
// offCap false) stays in the count: filtering on the step left it out, so the tile showed a free slot the loop did not have.
test('the On the belt tile leaves out a card that lands, and counts one in the step landing that is not landing', () => {
  const w = boot();
  const data = full();
  const base = data.panels.belt.data.cards[0];
  data.panels.belt.data.cards.push({ ...base, card: 'c1-99', issue: 99, step: 'landing', landed: false, offCap: true });
  data.panels.belt.data.cards.push({ ...base, card: 'c1-98', issue: 98, step: 'landing', landed: false, offCap: false });
  deliver(w, data);
  assert.equal(fig(w, 'belt'), '3 of 3', 'four cards on the belt, one of them landing (offCap): three count');
});

// Bug it catches: the Landed today tile counted the part's cards, which hold only the newest cards each snapshot keeps
// (SNAPKEEP), so on a day with 21 landings it showed 20. It shows the part's count, the whole day; a part with no
// count (a record that gave none) is a dash, never the short list's length.
test('the Landed today tile shows the whole day\'s count, not the kept cards', () => {
  const w = boot();
  const data = full();
  data.panels.landed.data.count = 21;
  deliver(w, data);
  assert.equal(fig(w, 'landed'), '21', `count 21 with ${data.panels.landed.data.cards.length} kept cards`);
  const none = full();
  none.panels.landed.data.count = null;
  next(w, none);
  assert.equal(fig(w, 'landed'), '—', 'a part with no count shows a dash');
});

// Issue 2633: the Cards building tile counts cards against the card cap, a landing card (offCap) not among them; the
// machine head counts the machine's slots in use, a landing card among them. Bug it catches: both said "cards
// building" over "of N", so "2 of 3 Cards building" and "3 of 3 cards building now" read as two counts of one thing.
test('the Cards building tile and the machine head never give two figures for cards building', () => {
  const w = boot();
  const data = full();
  Object.assign(data.panels.machine.data, { cap: 3, used: 3 });
  data.panels.belt.data.cards.push({ ...data.panels.belt.data.cards[0], card: 'c1-99', issue: 99, step: 'landing', landed: false, offCap: true });
  deliver(w, data);
  const machine = w.document.getElementById('machine-head').textContent.replace(/\s+/g, ' ');
  assert.equal(fig(w, 'belt'), '2 of 3', 'the tile: two cards of the card cap, the landing card not counted');
  assert.match(machine, /3 of 3 machine slots in use/, `the machine head names its figure as slots: ${machine}`);
  assert.doesNotMatch(machine, /cards building/i, `only the tile says cards building: ${machine}`);
  // The phone's folded line names its figure as slots too: "3 of 3 cards" there read as a second count of cards.
  const folded = w.document.querySelector('#machine-head .machine-fold > span').textContent;
  assert.match(folded, /· 3 of 3 slots ·/, `the folded machine line says slots: ${folded}`);
});

// Issue 2633: the Landed today tile shows the snapshot's landedCount, which counts landings: the card that split its
// issue keeps its row in Landed today but landed nothing. Bug it catches: the panel counted its rows, the split's card
// too, so for the same data the tile said 398 and the panel 442. The sum is of the same cards: the split card's own
// cost ($9 here) put under "2 cards" read as the cost of those landings.
test('the Landed today tile and its panel give one count for the same data, a split card in neither', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
  const data = full();
  const cards = data.panels.landed.data.cards;
  cards.unshift({ ...cards[1], card: 'c9-91', issue: 91, title: 'Split one', usd: 9, split: { result: 'split', slices: 2, filed: [101, 102], cards: null } });
  data.panels.landed.data.count = 2;  // landedCount of these rows: the landed card and the already-fixed one
  deliver(w, data);
  const p = panel(w, 'landed');
  assert.ok(p.querySelector('li[data-key="sample/c9-91"]'), 'the split card keeps its row');
  assert.deepEqual([fig(w, 'landed'), p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['2', '2', '2 cards, $3.00 at list prices'], 'the tile, the panel count and the panel sum ($2.50 + $0.50), for three rows of which one is a split card');
  // A part with no count (a record that gave none): the tile is a dash, and the panel counts its landing rows.
  const none = clone(data);
  none.panels.landed.data.count = null;
  next(w, none);
  assert.deepEqual([fig(w, 'landed'), p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['—', '2', '2 cards, $3.00 at list prices'], 'no count: the panel counts the 2 landing rows, the split card not among them');
});

// Issue 2633: the snapshot keeps the newest rows of the day and sends the day's count beside them; the older rows come
// later from the history. Bug it catches: the panel counted the rows it had read, so before the history came the tile
// said 21 and the panel 20 (here 9 and 2), and the sum of the newest rows read as the day's. With Show at one project,
// the panel counts that project's landings (the part's byRepo), not the rows nor every project's.
test('the Landed today panel gives the day\'s count before the history comes, and a project\'s own under Show', () => {
  const two = ['sample', 'widgetshop'];
  const data = full();
  data.panels.machine.data.repos = two;
  Object.assign(data.panels.board.data, { repos: two, others: { widgetshop: { ...data.panels.board.data, repo: 'widgetshop' } } });
  Object.assign(data.panels.landed.data, { count: 9, byRepo: { sample: { count: 4 }, widgetshop: { count: 5 } } });
  data.panels.landed.data.cards.push({ ...data.panels.landed.data.cards[0], repo: 'widgetshop', card: 'c8-3', issue: 3, title: 'Widget landed' });
  const w = boot({ tab: 'overview', open: ['landed'] });
  deliver(w, data);
  const p = panel(w, 'landed');
  assert.deepEqual([fig(w, 'landed'), p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['9', '9', '9 cards, cost not read for every card yet'], 'every project: 3 rows read of the day\'s 9 landings');
  pickProject(w, 'widgetshop');
  assert.deepEqual([p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['5', '5 cards, cost not read for every card yet'], 'Show at widgetshop: its 5 landings, 1 row read');
});
