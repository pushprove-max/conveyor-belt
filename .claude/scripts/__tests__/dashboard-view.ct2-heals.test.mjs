// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Self-heals workspace (issue 2783) on its page, in jsdom: the live page's parts (parts/heals-page.js,
// heals-audit.js, heals-check.js) as index.html draws them, and the Batch Composer (parts/heals-sheet.js) as a drawer in
// the overlay slot (parts/ct-overlays.js) over the page, whose address Back and a reload follow. What the composer
// holds and files is dashboard-view.ct2-heals-2.test.mjs's, the tiles as filters ct2-heals-3's. Then the page's entry rows a page at a time,
// its harm entries, its area cards' kind pills and Check which are fixed. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, settle, full, panel, act, css as CSS, cssAt, cssRule, P, cases } from './dashboard-view.helpers.mjs';
import { v2, $, key, showAt, drawer } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const DAY = 86400000;
const H = (x) => `h0000000000${x}`;
const entry = (x, over) => ({ repo: 'sample', repoUrl: REPO, id: H(x), card: `c3-${x}`, issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null, area: 'area:board',
  time: iso(T0 - 2 * DAY), effect: 'self-heals', heal: 'wait', why: 'a slower redraw', finding: `[P2] ${x}.js:1 a finding. Proof: ${x}.js:1`, ...over });
const CHECK = { run: 'a1b2c3d4e5f6', time: iso(T0 - DAY), sha: 'abcdef0123456789abcdef0123456789abcdef01' };
// b1 and b2 of area:board; r1 a Real bug; u1 marked fixed with its file unchanged by the last check. Dropped: f1 fixed
// on main by #77, m1 moved up to harm (its card open), e1 moved up to harm with its card ended.
const ENTRIES = [entry('b1'), entry('b2', { time: iso(T0 - 20 * DAY) }), entry('r1', { area: 'area:engine', effect: 'harm' }),
  entry('u1', { area: 'area:engine', check: { ...CHECK, verdict: 'fixed-unchanged', why: 'see `u1.js:4`', by: 'sonnet', file: 'u1.js' } })];
const DROPPED = [entry('f1', { dropped: { time: iso(T0 - DAY), why: 'fixed', filed: 77 } }), entry('m1', { dropped: { time: iso(T0 - DAY), why: 'harm', filed: 81 } }),
  entry('e1', { dropped: { time: iso(T0 - DAY), why: 'harm', filed: 82, ended: true } })];
// over: fields of the project's list in place of these (its docs entries, no entries).
const data = (over = {}) => { const d = full(); d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: ENTRIES, dropped: DROPPED, check: null, ...over }]; return d; };
const page = (w) => panel(w, 'selfheals');
const q = (w, sel) => page(w).querySelector(sel);
const qa = (w, sel) => Array.from(page(w).querySelectorAll(sel));
const words = (el) => el.textContent.replace(/\s+/g, ' ').trim();
// The parts of a line of facts: a measure as [label, value], a count tile as [number, word].
const facts = (el) => Array.from(el.children, (x) => (x.matches('.fact-measure') ? ['measure', x.querySelector('.fact-label').textContent, x.querySelector('.fact-value').textContent]
  : x.matches('.fact-count') ? ['count', x.querySelector('.fact-n').textContent, x.querySelector('.fact-word').textContent] : [x.className, x.textContent]));
const sheetOf = (w) => w.location.search && new URL(w.location.href).searchParams.get('sheet');
const sheetRows = (w) => Array.from(drawer(w).querySelectorAll('.sh-sheet-row'), (r) => r.dataset.key);
// The page on Self-heals with the entries above, or d (o: v2()'s options). The build machine's answer to the sheet's card
// count (`heals batch <area> --count <id>...`) is w.count(ids), 1 by default; each ask's args go to w.counts.
function open(o = { tab: 'selfheals' }, d = data()) {
  const w = v2(o), post = w.fetch;
  w.counts = []; w.count = () => 1;
  w.fetch = (url, opt) => {
    const b = url === 'control' && opt && opt.body ? JSON.parse(opt.body) : null;
    if (!b || !b.args.includes('--count')) return post(url, opt);
    w.counts.push(b.args);
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(`${w.count(b.args.slice(3))}\n`) });
  };
  deliver(w, d);
  return w;
}
const review = (w) => q(w, '.sh-area[data-area="area:board"] [data-act="heals-batch"]').click();
// jsdom's Back and Forward fire popstate in a later task of Node's own (the page's timers are the test's clock, which
// does not run it): turn() waits for that task, an event barrier, not a time.
const turn = async () => { await new Promise((ok) => setImmediate(ok)); await new Promise((ok) => setTimeout(ok, 0)); await settle(); };
const back = async (w) => { w.history.back(); await turn(); };

// Bugs it catches: index.html left out a part of the live Self-heals page: Audit self-heal patterns or Check which are
// fixed on the title line, the sixth tile and the check box, a Real bug that showed days left (it never expires), a
// harm tile whose rows kept Select all shown or showed a move whose card ended, or a fixed drop with no "by #NN".
test('v2 Self-heals: the live parts show, a Real bug stays until fixed, the harm tile filters the list, a fix says by #NN', () => {
  const w = open();
  assert.deepEqual(['.sh-audit', '.sh-check-btn'].map((s) => Boolean(q(w, `.sh-head-side ${s}`))), [true, true], 'Audit self-heal patterns and Check which are fixed on the title line');
  assert.equal(words(q(w, '.sh-check-btn')), 'Check which are fixed');
  assert.deepEqual(qa(w, '.sh-tile').map((t) => t.dataset.tile).slice(-1), ['unchanged'], 'the sixth tile is Fixed, file unchanged');
  assert.equal(qa(w, '.sh-tile').length, 6);
  assert.ok(q(w, '.sh-chk'), 'the check box under the tiles');
  assert.equal(words(q(w, `.sh-row[data-key="sample:${H('r1')}"] .sh-left`)), 'stays until fixed', 'a Real bug has no days left');
  q(w, '.sh-tile[data-tile="harm"]').click();
  assert.deepEqual(qa(w, '.sh-entries .sh-rows > li').map((li) => li.dataset.key.split('|')[0]), [`sample:${H('m1')}`], 'the harm tile shows its open move alone, in the Entries list');
  assert.equal(q(w, '.sh-pick'), null, 'Select all shown is not drawn for the harm rows');
  q(w, '.sh-tile[data-tile="harm"]').click();
  q(w, '.sh-dropped-link').click();
  assert.ok(qa(w, '.sh-gone-why').some((s) => s.textContent === 'fixed on main by #77'), 'a fixed drop names the card that fixed it');
  // Bug: why it left was plain words with the issue in them; the state is a chip in its colour and the issue a link chip.
  const gone = (n) => qa(w, '.sh-gone-why').find((s) => s.querySelector('.fact-issue')?.textContent === n);
  assert.deepEqual(['#77', '#81'].map((n) => [gone(n).firstElementChild.className, gone(n).firstElementChild.textContent]),
    [['chip chip-ok', 'fixed on main'], ['chip chip-bad', 'moved up to harm']]);
  // Bug: the issue was a chip with no link (a span), so the owner could not open the card it was filed as or fixed by.
  assert.deepEqual(['#77', '#81'].map((n) => [gone(n).querySelector('.fact-issue').localName, gone(n).querySelector('.fact-issue').getAttribute('href')]),
    [['a', `${REPO}/issues/77`], ['a', `${REPO}/issues/81`]]);
});

// Bugs it catches: the Batch Composer was drawn in place of the page, so the list, its rows and its scroll were gone;
// it was not in the overlay slot (the page behind it stayed live, Esc did nothing); the address did not name it, so
// Back left the Self-heals page in place of closing it.
test('v2 Self-heals: Review batch opens the composer in a drawer over the page, and Back closes it with the rows kept', async () => {
  const w = open(), rows = qa(w, '.sh-entries .sh-row');
  const before = w.history.length;
  review(w);
  assert.ok(drawer(w) && !drawer(w).hidden, 'the composer is a drawer in the overlay slot');
  assert.equal(drawer(w).getAttribute('aria-label'), 'File a batch card');
  assert.equal(w.document.activeElement, drawer(w).querySelector('.sh-sheet-title'), 'the focus goes to the composer');
  assert.ok($(w, '#workspace').hasAttribute('inert'), 'the page behind the drawer is inert');
  assert.ok(qa(w, '.sh-entries .sh-row').every((r, i) => r === rows[i] && r.isConnected), 'the list stays drawn under the drawer: its rows and scroll stay');
  assert.equal(sheetOf(w), `batch|sample|area:board`, 'the address names the composer');
  assert.equal(w.history.length, before + 1, 'opening it is a step of Back');
  await back(w);
  assert.equal(drawer(w).hidden, true, 'Back closes the drawer');
  assert.equal(sheetOf(w), null);
  assert.ok(qa(w, '.sh-entries .sh-row').every((r, i) => r === rows[i] && r.isConnected), 'the rows are the nodes they were');
  w.history.forward(); await turn();
  assert.equal(drawer(w).hidden, false, 'Forward opens it again');
  assert.deepEqual(Array.from(drawer(w).querySelectorAll('.sh-sheet-row'), (r) => r.dataset.key), [`sample:${H('b2')}`, `sample:${H('b1')}`], "the area's entries, leaving soonest first");
});

// Bugs it catches: Esc closed the drawer but left the sheet open, so the next refresh drew it again; Cancel left the
// address naming the sheet, so a reload opened it again.
test('v2 Self-heals: Esc and Cancel end the composer and take it out of the address', async () => {
  const w = open();
  review(w);
  key(w, 'Escape', w.document.activeElement);
  await turn();
  assert.equal(drawer(w).hidden, true, 'Esc closes the drawer');
  assert.equal(sheetOf(w), null, 'and the address loses the sheet');
  next(w, data());
  assert.equal(drawer(w).hidden, true, 'a refresh does not open it again');
  review(w);
  drawer(w).querySelector('[data-act="sheet-cancel"]').click();
  assert.equal(drawer(w).hidden, true, 'Cancel closes the drawer');
  await turn();
  assert.equal(sheetOf(w), null, 'Cancel takes the sheet out of the address');
  assert.equal(drawer(w).hidden, true, 'its Back does not open it again');
});

// Bugs it catches: a reload of a composer's address showed the list with no composer; an address with a list the
// Board does not know, or an area with no entry now, opened an empty composer and stayed in the address.
test('v2 Self-heals: a reload of the address opens the composer; an unknown list or an empty area leaves the address', () => {
  const w = open({ query: `?tab=selfheals&sheet=${encodeURIComponent('batch|sample|area:board')}` });
  assert.equal(drawer(w).hidden, false, 'the reload opens the composer');
  assert.equal(drawer(w).querySelectorAll('.sh-sheet-row').length, 2);
  for (const bad of ['oops|sample|area:board', 'batch|sample|area:none', 'batch|other|area:board', '']) {
    const x = open({ query: `?tab=selfheals&sheet=${encodeURIComponent(bad)}` });
    assert.ok(!drawer(x) || drawer(x).hidden, `no composer for sheet=${bad}`);
    assert.equal(sheetOf(x), null, `the address loses sheet=${bad}`);
  }
});

// Bugs it catches: a wheel past the end of the drawer went on to scroll the list behind it, and Esc left the list (the
// window's scroll and the page's own scroll box) where that scroll took it, not where the owner left it.
test('v2 Self-heals: the drawer keeps a wheel to itself, and Esc puts the list back where it was', async () => {
  const w = open();
  let y = 640;
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => y });
  w.scrollTo = (x, to) => { y = to; };
  page(w).scrollTop = 300;
  review(w);
  // jsdom has no layout, so no wheel scrolls in it: the drawer's overscroll rule is read, and the list's move is set.
  assert.equal(drawer(w).style.overscrollBehavior, 'contain', 'a wheel past either end of the drawer stops there');
  y = 1900; page(w).scrollTop = 0;
  key(w, 'Escape', w.document.activeElement);
  await turn();
  assert.equal(drawer(w).hidden, true);
  assert.deepEqual([y, page(w).scrollTop], [640, 300], 'the list is where it was when the drawer opened');
});

// Bugs it catches: Forward, or a reload of the history entry, opened the composer with every entry of its area in
// place of the rows checked, so a filing sent an entry the owner had not checked.
test('v2 Self-heals: Forward and a reload open the composer with the rows checked, not the whole area', async () => {
  const w = open();
  const box = q(w, `.sh-row[data-key^="sample:${H('b1')}"] .sh-check`);
  box.checked = true; box.dispatchEvent(new w.Event('change', { bubbles: true }));
  q(w, '[data-focus="bar-batch"]').click();
  assert.deepEqual(sheetRows(w), [`sample:${H('b1')}`], 'the bar opens the composer with the checked row');
  await back(w);
  w.history.forward(); await turn();
  assert.deepEqual(sheetRows(w), [`sample:${H('b1')}`], 'Forward: the checked row alone');
  // A reload keeps the history entry's state: the page starts with it.
  const x = open({ query: `?tab=selfheals&sheet=${encodeURIComponent('batch|sample|area:board')}`, before: `history.replaceState(${JSON.stringify(w.history.state)}, '', location.href);` });
  assert.deepEqual(sheetRows(x), [`sample:${H('b1')}`], 'a reload: the checked row alone');
});

// Bugs it catches: a composer address whose entries had all left the list stayed in the address on the empty page, so
// the next entry of that area opened the composer with no click.
test('v2 Self-heals: the empty list takes a stale composer out of the address', () => {
  const w = open({ query: `?tab=selfheals&sheet=${encodeURIComponent('batch|sample|area:board')}` }, data({ entries: [], dropped: [] }));
  assert.equal(sheetOf(w), null, 'the empty page leaves the address');
  next(w, data());
  assert.ok(!drawer(w) || drawer(w).hidden, 'a later entry of that area opens no composer');
});

// Bugs it catches: the docs list's File docs sweep card opened no drawer on index.html, or drew the sheet in place of the
// page, or the address did not name the docs sweep; or its filing buttons sat in the header, not in the footer that
// stays in view with the project and the entries kept.
test('v2 Self-heals: File docs sweep card opens its composer in the drawer over the list, its filing in the footer', () => {
  const w = open(undefined, data({ docs: { areas: [], entries: [entry('d1', { area: 'area:docs', effect: 'docs drift' })] } }));
  q(w, '.sh-docs-area[data-area="area:docs"] [data-act="heals-docs"]').click();
  assert.ok(drawer(w) && !drawer(w).hidden, 'the docs sweep composer is a drawer in the overlay slot');
  assert.equal(drawer(w).getAttribute('aria-label'), 'File a docs sweep card');
  assert.deepEqual(sheetRows(w), [`sample:${H('d1')}`]);
  assert.equal(sheetOf(w), 'docs|sample|area:docs', 'the address names the docs sweep');
  assert.ok(q(w, '.sh-docs .sh-docs-area'), 'the docs list stays drawn under the drawer');
  const sheet = drawer(w).querySelector('.sh-sheet'), foot = sheet.lastElementChild;
  assert.ok(foot.matches('footer.sh-sheet-bar'), 'the footer is the last part of the docs sweep composer');
  assert.deepEqual(Array.from(foot.querySelectorAll('button'), (b) => b.dataset.act), ['sheet-cancel', 'sheet-held', 'sheet-queue']);
  assert.equal(sheet.querySelector('.sh-sheet-head button'), null, 'no filing control in the header');
  assert.deepEqual(facts(foot.querySelector('.sh-sheet-said')), [['measure', 'Project', 'sample'], ['count', '1', 'entry kept']], 'a docs sweep is one card: no estimate');
});

// Bugs it catches: the drawer's queue button counted the cards itself in place of `heals batch --count`'s answer, or
// kept the count of the first draw; filing sent another set of entries, or left the drawer open.
test('v2 Self-heals: the composer files the cards `heals batch --count` gives, then closes', async () => {
  const w = open();
  // Two cards for two entries, the most the engine can pack them in (a batch size setting of one entry a card); the
  // Board alone would say one card for one area.
  w.count = () => 2;
  review(w);
  await settle();
  assert.deepEqual(w.counts.splice(0), [['batch', 'area:board', '--count', H('b2'), H('b1')]], 'the count asked of the build machine');
  const queue = () => drawer(w).querySelector('[data-act="sheet-queue"]');
  assert.equal(queue().textContent, 'File 2 batch cards and queue', "the build machine's count, not one of the Board's");
  queue().click(); queue().click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals', repo: 'sample',
    args: ['batch', 'area:board', '--queue', '--prio', 'P3', '--title', 'Self-heals batch: board (2 entries)', H('b2'), H('b1')] }]);
  assert.equal(drawer(w).hidden, true, 'filed, the drawer closes');
});

// Bugs it catches: the history entry kept the composer's entries but not which ones the owner left out, so a reload
// checked an added entry of another area again, and filing sent an id the owner had left out.
test('v2 Self-heals: a reload keeps an added entry the owner left out of the card out of the filing', async () => {
  const w = open();
  review(w);
  drawer(w).querySelector('[data-act="sheet-more"]').click();
  Array.from(drawer(w).querySelectorAll('.sh-sheet-more [data-act="sheet-add"]')).find((b) => b.closest('li').dataset.key === `sample:${H('u1')}`).click();
  const box = (x) => drawer(x).querySelector(`.sh-sheet-row[data-key="sample:${H('u1')}"] .sh-check`);
  box(w).checked = false; box(w).dispatchEvent(new w.Event('change', { bubbles: true }));
  // A reload keeps the history entry's state: the page starts with it.
  const x = open({ query: `?tab=selfheals&sheet=${encodeURIComponent('batch|sample|area:board')}`, before: `history.replaceState(${JSON.stringify(w.history.state)}, '', location.href);` });
  assert.deepEqual(sheetRows(x), [`sample:${H('b2')}`, `sample:${H('b1')}`, `sample:${H('u1')}`], 'the added entry is still in the composer');
  assert.equal(box(x).checked, false, 'the entry left out stays left out');
  const queue = () => drawer(x).querySelector('[data-act="sheet-queue"]');
  queue().click(); queue().click();
  await settle(); await settle();
  assert.deepEqual(x.posts.splice(0).map((p) => p.body.args.slice(-3)), [['Self-heals batch: board (2 entries)', H('b2'), H('b1')]], 'filing sends the kept ids alone');
});

// Bugs it catches: a composer opened from a link (its history entry names no sheet) kept no entry left out, so a reload
// checked the entry again and filing sent its id.
test('v2 Self-heals: a reload of a linked composer keeps the entry the owner left out out of the filing', async () => {
  const link = `?tab=selfheals&sheet=${encodeURIComponent('batch|sample|area:board')}`, w = open({ query: link });
  const box = (x) => drawer(x).querySelector(`.sh-sheet-row[data-key="sample:${H('b2')}"] .sh-check`);
  box(w).checked = false; box(w).dispatchEvent(new w.Event('change', { bubbles: true }));
  const x = open({ query: link, before: `history.replaceState(${JSON.stringify(w.history.state)}, '', location.href);` });
  assert.equal(box(x).checked, false, 'the entry left out stays left out');
  const queue = () => drawer(x).querySelector('[data-act="sheet-queue"]');
  queue().click(); queue().click();
  await settle(); await settle();
  assert.deepEqual(x.posts.splice(0).map((p) => p.body.args.slice(-2)), [['Self-heals batch: board (1 entry)', H('b1')]], 'filing sends the kept id alone');
});

// Bugs it catches: the filing buttons sat in the composer's header, so they scrolled out of view with the entries, and
// no footer said the project and the count of entries kept.
test('v2 Self-heals: the filing controls sit in a footer that stays in view, with the project and the entries kept', async () => {
  const w = open();
  review(w);
  await settle();
  const sheet = drawer(w).querySelector('.sh-sheet'), foot = sheet.lastElementChild;
  assert.ok(foot.matches('footer.sh-sheet-bar'), 'the footer is the last part of the composer');
  assert.deepEqual(Array.from(foot.querySelectorAll('button'), (b) => b.dataset.act), ['sheet-cancel', 'sheet-held', 'sheet-queue']);
  assert.equal(sheet.querySelector('.sh-sheet-head button'), null, 'no filing control in the header');
  // Bug: the facts were one line joined with dots; the project is a measure, the entries and the cards count tiles.
  assert.deepEqual(facts(foot.querySelector('.sh-sheet-said')), [['measure', 'Project', 'sample'], ['count', '2', 'entries kept'], ['count', '1', 'card estimated']]);
  // jsdom has no layout, so the sticky rule that keeps the footer in view as the drawer scrolls is read from ct-shell.css.
  assert.match(CSS, /\.sh-sheet-bar \{[^}]*position: sticky; bottom: 0;/);
  // Likewise read from ct-shell.css (no layout): a short sheet fills the drawer and its entries take the space left, so the
  // footer sits at the drawer's bottom, not just under the last entry.
  assert.match(CSS, /\.sh-drawer > \.sh-sheet \{ flex: 1 0 auto; display: flex; flex-direction: column; \}/);
  assert.match(CSS, /\.sh-drawer > \.sh-sheet > \.sh-sheet-split \{ flex-grow: 1; \}/);
});

// Bugs it catches: Harm or self-heals opened docs/cards.md on GitHub in a new tab, in place of the help dialog in the
// Board.
test('v2 Self-heals: Harm or self-heals opens the help dialog in the Board, and Done gives the focus back', () => {
  const w = open();
  q(w, '.sh-about').open = true;
  const b = q(w, '[data-focus="about-link"]');
  assert.equal(b.tagName, 'BUTTON', 'a button, not a link to another tab');
  b.click();
  const help = $(w, '#overlay-bg > #sh-help');
  assert.ok(help && !help.hidden, 'the help dialog shows in the overlay slot');
  assert.equal(help.getAttribute('role'), 'dialog');
  assert.deepEqual(Array.from(help.querySelectorAll('[data-about]'), (li) => li.dataset.about), qa(w, '.sh-about [data-about]').map((li) => li.dataset.about), 'the rules of the list it opens from');
  assert.match(help.querySelector('a').href, /docs\/cards\.md#harm-or-self-heals$/, 'the full rules stay one link away');
  help.querySelector('[data-act="help-done"]').click();
  assert.equal(help.hidden, true, 'Done closes it');
  assert.equal(w.document.activeElement, b, 'the focus goes back to the button');
});

// Bugs it catches: the click's Automation jump (view=settings&group=automation) was not read by Rules, which then
// opened on its first group (Models), or kept ?group= in the address so it held every later pick; or the click still
// wrote the old Rules address (view=rules, no group), which the addresses the click writes show.
test('v2 Self-heals: a click on Rules › Self-heals opens Rules at the Automation group', async () => {
  const w = open(), seen = [];
  ['pushState', 'replaceState'].forEach((k) => { const was = w.history[k].bind(w.history); w.history[k] = (s, t, u) => { seen.push(new URL(u, w.location.href)); return was(s, t, u); }; });
  // Bug it catches: the link (a click with a key held opens it) went to the old Board (index.html), or v2's address
  // of the Rules panel put a second ?view= before the Automation one, so the page opened read the wrong view.
  const link = new URL(q(w, '.sh-rules').href);
  assert.deepEqual([link.pathname, link.searchParams.getAll('view'), link.searchParams.get('group')],
    [new URL(w.location.href).pathname, ['settings'], 'automation'], `the link: ${link}`);
  q(w, '.sh-rules').click();
  await settle();
  assert.ok(seen.some((u) => u.searchParams.get('view') === 'settings' && u.searchParams.get('group') === 'automation'), 'the click writes view=settings&group=automation');
  const set = $(w, '#panel-rules .rules-row[data-rule="healsdays"]').closest('.rules-set');
  assert.equal(set.hidden, false, 'the Automation group shows');
  assert.equal(set.dataset.set, 'automation');
  assert.equal(new URL(w.location.href).searchParams.get('group'), null, 'the group is read once');
});

// Bugs it catches: Audit self-heal patterns opened the Tests tab at its first view, File Explorer, not at Commit
// Patterns, where the scan it started shows.
test('v2 Self-heals: Audit self-heal patterns opens Tests at Commit Patterns', async () => {
  const w = open();
  q(w, '[data-act="heals-audit"]').click(); q(w, '[data-act="heals-audit"]').click();
  await settle(); await settle();
  const u = new URL(w.location.href);
  assert.deepEqual([u.searchParams.get('tab'), u.searchParams.get('view'), u.searchParams.get('repo')], ['tests', 'patterns', 'sample']);
  assert.equal($(w, '#sub-patterns').getAttribute('aria-selected'), 'true', 'Commit Patterns is the view shown');
});

// ---- The entry rows, a page at a time (#2628): a list of 2,400 entries drawn whole made some 52,000 nodes and froze
// the tab. ----
const RN = 250, RPAGE = 100, NEEDLE = 10, ALPHA = 3, WAIT = 5, SEEN = 7;
const rowId = (i) => `h${String(i).padStart(12, '0')}`;
// RN entries a minute apart, all with the same days left, so Leaves soonest (the default sort) puts the newest first
// and the oldest past the first page. Each of these, past the page, is the only one a way to find it shows: entry
// NEEDLE (its finding names needle.js: the search), ALPHA (area:alpha: the Area sort and its area card's pill), WAIT
// (kind Waits longer: its kind chip) and SEEN (seen again a minute ago: the Seen again tile; with more days left it is last).
const rowEntry = (i) => ({ repo: 'sample', repoUrl: REPO, id: rowId(i), card: `c3-${i}`, issue: 63, url: `${P}/63`, from: 'review',
  seen: i === SEEN ? iso(T0 - 60000) : null, sightings: i === SEEN ? 2 : null, area: i === ALPHA ? 'area:alpha' : 'area:board', effect: 'self-heals',
  heal: i === WAIT ? 'wait' : 'again', why: 'it runs again', time: iso(T0 - (RN - i) * 60000), finding: `[P2] ${i === NEEDLE ? 'needle' : `f${i}`}.js:1 a finding` });
const rowKeys = (w) => qa(w, '.sh-entries .sh-row').map((r) => r.dataset.key.split(':')[1]);
const moreBox = (w) => q(w, '.sh-list > .show-more');
function manyRows() {
  const w = v2({ tab: 'selfheals' });
  deliver(w, data({ entries: Array.from({ length: RN }, (_, i) => rowEntry(i)), dropped: [] }));
  return w;
}

// Bug it guards: every entry was drawn at once. The rows must stop at a page, while the search, each filter (a kind chip,
// a tile, an area card's pill) and the sort still read every entry, and Show more and Show all draw the rest.
test('v2 Self-heals rows: a page of rows at first; search, filters, sort, Show more and Show all reach every entry', () => {
  const w = manyRows();
  assert.deepEqual(rowKeys(w), Array.from({ length: RPAGE }, (_, i) => rowId(RN - 1 - i)), 'the first page of rows only, in the default sort');
  {
    // Bug it guards (#2986): Show more and Show all were under the last row, so the owner scrolled past 100 rows to see
    // the list was cut. The count and both buttons show on one line above the first row, and nothing is under the
    // last: no button, no count of the page's footer, no count of the panel's foot (which counted the rows twice).
    const box = moreBox(w), rows = q(w, '.sh-list > .sh-rows'), after = (a, b) => !!(a.compareDocumentPosition(b) & w.Node.DOCUMENT_POSITION_FOLLOWING);
    assert.deepEqual(Array.from(box.children, (x) => [x.textContent, x.hidden]), [[`Showing ${RPAGE} of ${RN}`, false], [`Show ${RPAGE} more`, false], [`Show all (${RN})`, false]],
      'one line: the count, then the two buttons, each shown');
    assert.equal(box.hidden, false, 'the line shows over a cut list');
    assert.ok(after(box, rows.firstElementChild), 'the line is before the first row');
    assert.ok(!qa(w, '[data-act^="list-"]').some((b) => after(rows.lastElementChild, b)), 'no Show more or Show all after the last row');
    assert.ok(!Array.from(page(w).querySelectorAll('*')).some((x) => after(rows.lastElementChild, x) && !x.closest('[hidden]') && /Showing|\bof \d/.test(x.textContent)), 'no count after the last row');
    const foot = page(w).closest('.panel').querySelector('.panel-foot');
    assert.equal(foot.hidden, true, 'the panel foot says no count under the list');
    assert.equal(foot.querySelector('.show-all').getAttribute('aria-label'), `Show all ${RN} rows of Self-heals`, 'the panel counts each entry once');
  }
  const search = q(w, '.sh-search');
  search.value = 'needle'; search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(rowKeys(w), [rowId(NEEDLE)], 'the search finds an entry past the first page');
  assert.equal(moreBox(w).hidden, true, 'no Show more under a list that is all drawn');
  search.value = ''; search.dispatchEvent(new w.Event('input'));
  q(w, 'button.sh-chip[data-kind="wait"]').click();
  assert.deepEqual(rowKeys(w), [rowId(WAIT)], 'the Waits longer chip finds an entry past the first page');
  q(w, 'button.sh-chip[data-kind="all"]').click();
  q(w, 'button.sh-tile[data-tile="seen"]').click();
  assert.deepEqual(rowKeys(w), [rowId(SEEN)], 'the Seen again tile finds an entry past the first page');
  q(w, 'button.sh-tile[data-tile="seen"]').click();
  q(w, 'button.sh-kind[data-pill="sample|area:alpha|again"]').click();
  assert.deepEqual(rowKeys(w), [rowId(ALPHA)], 'the area card\'s pill finds an entry past the first page');
  q(w, 'button.sh-kind[data-pill="sample|area:alpha|again"]').click();
  const sort = q(w, '.sh-sort');
  sort.value = 'area'; sort.dispatchEvent(new w.Event('change'));
  assert.equal(rowKeys(w)[0], rowId(ALPHA), 'the Area sort puts area:alpha, past the first page before, first');
  assert.equal(rowKeys(w).length, RPAGE, 'still a page of rows after the sort');
  // Bug it guards (#2986): with the buttons above the rows, Show more must add the next rows after the last one and
  // keep the reader's place (the focus stays on the button, not on a new row far below), and the count must follow.
  const box = moreBox(w), first = qa(w, '.sh-entries .sh-row'), more = act(box, 'list-more');
  more.focus(); more.click();
  const now = qa(w, '.sh-entries .sh-row');
  assert.equal(now.length, 2 * RPAGE, 'Show more draws one page more');
  assert.ok(first.every((r, i) => now[i] === r), 'the first page keeps its rows, in place, so the new rows follow the last one');
  assert.equal(box.firstElementChild.textContent, `Showing ${2 * RPAGE} of ${RN}`, 'the count follows the rows drawn');
  assert.equal(w.document.activeElement, more, 'the focus stays on Show more, so the page does not scroll to a new row');
  act(box, 'list-all').click();
  assert.equal(rowKeys(w).length, RN, 'Show all draws every row');
  assert.equal(box.hidden, false);
  assert.equal(box.firstElementChild.textContent, `Showing all ${RN}`);
  assert.deepEqual(Array.from(box.querySelectorAll('button'), (b) => b.hidden), [true, true], 'no button once all are drawn');
});

// Bug it guards: Select all shown checked every entry that matched, the rows past the page too, so Move up to harm and
// File a batch card acted on entries the owner never saw. It checks the rows drawn, and Show more's rows join it.
test('v2 Self-heals rows: Select all shown checks only the rows on the page', () => {
  const w = manyRows(), all = () => q(w, '.sh-pick input');
  assert.equal(all().nextSibling.textContent, `Select all shown (${RPAGE})`);
  all().checked = true; all().dispatchEvent(new w.Event('change'));
  assert.equal(q(w, '.sh-bar-n').textContent, `${RPAGE} selected`, 'only the rows drawn are checked');
  act(moreBox(w), 'list-more').click();
  assert.equal(all().nextSibling.textContent, `Select all shown (${2 * RPAGE})`, 'Show more\'s rows join it');
  assert.equal(all().checked, false, 'the new rows are not checked yet');
  assert.equal(moreBox(w).firstElementChild.textContent, `Showing ${2 * RPAGE} of ${RN}`);
  // Bug it guards (#2986): the press that draws the last rows hides Show more and moves the focus to the count above
  // it, which can be above the window: a plain focus() scrolled the page up to it. jsdom does not scroll, so the spy
  // reads the option that keeps the page still.
  const count = moreBox(w).firstElementChild, asked = [], focus = count.focus;
  count.focus = (o) => { asked.push(o); focus.call(count, o); };
  act(moreBox(w), 'list-more').click();
  assert.equal(count.textContent, `Showing all ${RN}`);
  assert.equal(w.document.activeElement, count, 'the focus goes to the count, not lost with the hidden button');
  assert.deepEqual(asked.map((o) => o && o.preventScroll), [true], 'the focus moves with no scroll');
});

// ---- Harm entries (issue 1925): an entry the judge marked harm is a real bug. The chip row shows "Real bugs N" right
// after All, in the page's red tone, and the chip filters the list to them; each one's kind pill reads "Real bug". ----
// The last two characters of each entry row's id, in the order the list draws them.
const tails = (w) => qa(w, '.sh-entries .sh-row').map((r) => r.dataset.key.split(':')[1].slice(-2));
const listEntry = (id, ago, extra) => ({ repo: 'sample', repoUrl: REPO, id: `h0000000000${id}`, card: `c3-${id}`, issue: 63, url: `${P}/63`, from: 'review',
  seen: null, sightings: null, area: 'area:board', time: iso(T0 - ago * DAY), why: 'a slower redraw', finding: `[P2] ${id}.js:1 a finding`, ...extra });
// Two harm entries (h1 with a heal, which harm does not show), a self-heals one that runs again (a1), a self-heals one
// with no way of healing (x1), and one with no effect field (read as a self-heals one: its kind from its heal, which
// the snapshot gives each entry). Each reason says "slower", a wait, so a kind read from the reason shows Waits longer.
const HARM = [
  listEntry('0h1', 5, { effect: 'harm', heal: 'wait' }),
  listEntry('0h2', 6, { effect: 'harm' }),
  listEntry('0a1', 7, { effect: 'self-heals', heal: 'again' }),
  listEntry('0x1', 9, { effect: 'self-heals', heal: null }),
  listEntry('0n1', 8, { heal: 'wait' }),
];
// The page on Self-heals with entries as sample's list.
function listOf(entries) {
  const w = v2({ tab: 'selfheals' });
  deliver(w, data({ entries, dropped: [] }));
  return w;
}

// Bugs: kindOf() read an entry with effect harm as no kind, so it had no chip, no filter and a "kind not read" pill;
// and (issue 2583) it read a self-heals entry's kind from its reason with a copy of the words of its own, so the way the
// snapshot names (heal, healof in conveyor/lib/heals.sh) was not shown: a1 read as Waits longer, x1 not as not read.
test('v2 Self-heals harm entries: a Real bugs chip after All counts and filters them, their pill reads Real bug, and a self-heals pill reads its heal', () => {
  const w = listOf(HARM);
  const chips = qa(w, '.sh-chip');
  assert.deepEqual(chips.slice(0, 2).map((c) => [c.dataset.kind, c.textContent]), [['all', 'All 5'], ['harm', 'Real bugs 2']], 'Real bugs N comes right after All');
  // jsdom draws no layout, so the dot's tone can only be read from the rule of ct-shell.css that colours it.
  assert.equal(cssRule('.sh-k-harm .sh-dot').background, 'var(--bad)', 'the chip\'s dot is in the page\'s red tone');
  // Bug it catches too: the rule was read alone, so a Real bugs chip drawn without sh-k-harm or its dot still passed.
  assert.ok(chips[1].querySelector('.sh-dot')?.matches('.sh-k-harm .sh-dot'), `the Real bugs chip's dot is one the red rule colours: ${chips[1].outerHTML}`);
  assert.deepEqual(tails(w).sort().map((id) => [id, qa(w, `.sh-row[data-key$="${id}"] .sh-row-meta .sh-kind`)[0].textContent]),
    [['a1', 'Runs again'], ['h1', 'Real bug'], ['h2', 'Real bug'], ['n1', 'Waits longer'], ['x1', 'kind not read']],
    'each harm pill reads Real bug whatever its heal; a self-heals pill and the entry with no effect field read their heal, else not read');
  chips[1].click();
  assert.deepEqual(tails(w).sort(), ['h1', 'h2'], 'the Real bugs chip shows the harm entries alone');
  assert.equal(qa(w, '.sh-chip[aria-pressed="true"]').map((c) => c.dataset.kind).join(), 'harm');
  const areaPill = qa(w, '.sh-area .sh-kind[data-kind="harm"]')[0];
  assert.equal(areaPill && areaPill.textContent, 'Real bug2', 'the area card counts its harm entries under their own pill');
});

// Bug it catches: the Board gave a Real bug days left as if it expired, so one unseen for 31 days of 30 read "0 d left",
// counted in Leave in 7 days, sorted first in Leaves soonest and filled the area bar's "leaving soon" part, though the
// engine keeps an entry of effect harm on the list (healsexpiry(), conveyor/lib/heals.sh).
test('v2 Self-heals harm entries: a Real bug unseen past the days has no days left, in no tile, row, detail, bar or sheet', () => {
  const w = listOf([listEntry('0h9', 31, { effect: 'harm' }), listEntry('0s9', 25, { effect: 'self-heals', heal: 'wait' })]);
  assert.deepEqual(tails(w), ['s9', 'h9'], 'Leaves soonest: the Real bug, which never leaves, comes last');
  const harm = '.sh-entries .sh-row[data-key$="h9"]';
  assert.equal(qa(w, `${harm} .sh-left-n`)[0].textContent, 'stays until fixed', 'the row of the Real bug shows no days left');
  assert.equal(qa(w, `${harm} svg.sh-ring`).length, 0, 'the row of the Real bug has no days-left ring');
  assert.equal(qa(w, '.sh-tile[data-tile="leaving"] .sh-tile-n')[0].textContent, '1', 'Leave in 7 days counts the self-heals entry alone');
  assert.match(qa(w, '.sh-area[data-area="area:board"] .sh-age')[0].getAttribute('aria-label'), /, 1 of 20 days or more, leaving soon, never leaving: 1 Real bug$/,
    'the age bar counts the Real bug apart, not as leaving soon');
  qa(w, `${harm} .sh-row-title`)[0].click();
  assert.equal(qa(w, '.sh-detail .sh-leaves')[0].textContent, 'stays until fixed', 'the detail of the Real bug gives no leave date');
  assert.ok(qa(w, '.sh-detail .sh-history li').some((li) => li.textContent === 'A Real bug: it stays on the list until it is fixed'), 'its history says it stays');
  qa(w, '.sh-tile[data-tile="leaving"]')[0].click();
  assert.deepEqual(tails(w), ['s9'], 'the Leave in 7 days tile shows the self-heals entry alone');
  qa(w, '.sh-tile[data-tile="leaving"]')[0].click();
  review(w);
  assert.deepEqual(Array.from(drawer(w).querySelectorAll('.sh-sheet-row .sh-left-n')).map((n) => [n.closest('li').dataset.key.slice(-2), n.textContent]), [['s9', '5 d left'], ['h9', 'stays until fixed']],
    'the batch sheet gives the Real bug no days left');
});

// ---- The area cards' kind pills (issue 1692): a kind pill shows its kind and its count as two parts spaced by the
// layout, and a click on it filters the entries to that area's entries of that kind, pressed and named above the rows
// with a clear control. ----
// Of 30 days, by days left: b1 10, b3 15, n1 18, b2 20, n2 22, e1 25. Kinds (the snapshot's heal): wait in board (b1,
// b2), engine (e1) and no area (n2); b3 runs again; n1 names no way of healing (kind not read).
const pillEntry = (id, area, ago, why, finding, heal = null) => listEntry(id, ago, { area, why, finding, heal, effect: 'self-heals' });
const PILLS = [
  pillEntry('0b1', 'area:board', 20, 'a slower redraw', '[P2] a.js:1 the badge is late', 'wait'),
  pillEntry('0b2', 'area:board', 10, 'a slower redraw', '[P2] b.js:1 the count lags', 'wait'),
  pillEntry('0b3', 'area:board', 15, 'the next turn picks it up', '[P2] c.js:1 the poll skips one turn', 'again'),
  pillEntry('0e1', 'area:engine/review', 5, 'a slower redraw', '[P2] d.js:1 the lock lags', 'wait'),
  pillEntry('0n1', null, 12, 'w', '[P3] e.js:1 no way named'),
  pillEntry('0n2', null, 8, 'a slower redraw', '[P3] f.js:1 no area', 'wait'),
];
const PILL_ORDER = ['b1', 'b3', 'n1', 'b2', 'n2', 'e1'];
const pillData = (entries = PILLS) => data({ entries, dropped: [] });
const pill = (w, area, kind) => q(w, `.sh-area[data-area="${area}"] .sh-kind[data-kind="${kind}"]`);
const pressed = (w) => qa(w, '.sh-area .sh-kind[aria-pressed="true"]').map((p) => `${p.closest('.sh-area').dataset.area}/${p.dataset.kind}`);
const pressedChips = (w) => qa(w, '.sh-chip[aria-pressed="true"]').map((c) => c.dataset.kind);
const filterSaid = (w) => { const f = q(w, '.sh-filter'); return f.hidden ? null : f.textContent; };
const searchFor = (w, v) => { const s = q(w, '.sh-search'); s.value = v; s.dispatchEvent(new w.Event('input')); };

// Bugs: the pill drew "Runs again6": its count was a span whose only gap was a space at the start of its text, which a
// flex item drops; the pills were spans, so a click showed nothing; the filter must keep the area apart (e1 is a wait
// of another area) and hold with the search, the sort and a redraw.
test('v2 Self-heals area pills: a click on a kind pill shows that area\'s entries of that kind, with the search, the sort and a redraw', () => {
  const w = listOf(PILLS);
  const p = pill(w, 'area:board', 'wait');
  assert.deepEqual(Array.from(p.children, (c) => [c.className, c.textContent]), [['sh-kind-name', 'Waits longer'], ['sh-kind-n', '2']], 'the kind and the count are two parts, no space in their text');
  // jsdom draws no layout, so the gap can only be read from the rule of ct-shell.css that spaces the count.
  assert.equal(cssRule('.sh-kind-n')['margin-left'], 'var(--sp-1)', 'the layout spaces the count from the kind');
  assert.equal(p.tagName, 'BUTTON');
  assert.equal(filterSaid(w), null, 'no filter line with no pill pressed');
  p.focus(); p.click();
  assert.deepEqual(tails(w), ['b1', 'b2'], 'only the board area\'s waits: not e1 (engine) nor n2 (no area)');
  assert.deepEqual(pressed(w), ['area:board/wait']);
  assert.deepEqual(pressedChips(w), ['wait'], 'the toolbar\'s kind chip of that kind is pressed too');
  assert.equal(filterSaid(w), 'Showing: board, Waits longer × clear');
  assert.equal(w.document.activeElement, pill(w, 'area:board', 'wait'), 'a pill pressed from the keyboard keeps the focus');
  searchFor(w, 'lags');
  assert.deepEqual(tails(w), ['b2'], 'the search narrows the pill filter (e1 also lags, in another area)');
  searchFor(w, '');
  const sort = q(w, '.sh-sort'); sort.value = 'newest'; sort.dispatchEvent(new w.Event('change'));
  assert.deepEqual(tails(w), ['b2', 'b1'], 'the sort orders the filtered entries');
  next(w, pillData(PILLS.concat(pillEntry('0b4', 'area:board', 1, 'a slower redraw', '[P2] g.js:1 a new wait', 'wait'))));
  assert.deepEqual(tails(w), ['b4', 'b2', 'b1'], 'the filter holds through a redraw and applies to the new entries');
  assert.deepEqual(pressed(w), ['area:board/wait']);
  assert.equal(pill(w, 'area:board', 'wait').querySelector('.sh-kind-n').textContent, '3');
  assert.equal(filterSaid(w), 'Showing: board, Waits longer × clear');
  pill(w, 'area:board', 'wait').focus();
  q(w, '.sh-filter-clear').click();
  assert.equal(tails(w).length, 7, 'the clear control brings every entry back');
  assert.deepEqual(pressed(w), []);
  assert.deepEqual(pressedChips(w), ['all']);
  assert.equal(filterSaid(w), null);
  assert.equal(w.document.activeElement, pill(w, 'area:board', 'wait'), 'the focus goes to the pill it cleared');
});

// Bugs: stale data: a pill of "kind not read" or of the No area card must filter to entries whose kind or area is
// missing, not to none or to all; a second click must end the filter.
test('v2 Self-heals area pills: the No area card\'s kind not read pill filters to its entry, and a second click clears it', () => {
  const w = listOf(PILLS);
  pill(w, '', '').click();
  assert.deepEqual(tails(w), ['n1'], 'the entry with no area and no kind read');
  assert.deepEqual(pressed(w), ['/']);
  assert.deepEqual(pressedChips(w), [], 'no chip names the kind not read');
  assert.equal(filterSaid(w), 'Showing: No area, kind not read × clear');
  pill(w, '', 'wait').click();
  assert.deepEqual(tails(w), ['n2'], 'a pill of the No area card filters to the entries with no area alone');
  assert.deepEqual(pressed(w), ['/wait']);
  pill(w, '', 'wait').click();
  assert.deepEqual(tails(w), PILL_ORDER, 'a second click brings every entry back');
  assert.deepEqual(pressed(w), []);
  assert.equal(filterSaid(w), null);
});

// Bug: a tile pressed before a pill stayed on, so the pill showed fewer entries than it counts (no entry of this list
// is seen again, so Seen again with the board's waits showed none), and clearing the pill left the tile's filter.
test('v2 Self-heals area pills: a pill ends a pressed tile and a tile ends a pressed pill, so clearing shows every entry', () => {
  const w = listOf(PILLS);
  const seen = () => q(w, '.sh-tile[data-tile="seen"]');
  seen().click();
  assert.deepEqual(tails(w), [], 'Seen again counts none of these entries');
  pill(w, 'area:board', 'wait').click();
  assert.deepEqual(tails(w), ['b1', 'b2'], 'the pill shows the two entries it counts, not the tile\'s none');
  assert.equal(seen().getAttribute('aria-pressed'), 'false');
  assert.equal(filterSaid(w), 'Showing: board, Waits longer × clear');
  q(w, '.sh-filter-clear').click();
  assert.deepEqual(tails(w), PILL_ORDER, 'the clear control brings every entry back, with no tile left on');
  pill(w, 'area:board', 'wait').click();
  seen().click();
  assert.deepEqual(pressed(w), [], 'the tile ends the pill');
  assert.deepEqual(pressedChips(w), ['all'], 'and the pill\'s kind');
  assert.equal(filterSaid(w), 'Showing: seen again, last 7 days × clear');
});

// Bug: a pill pressed in one project stayed on when Scope picked another, whose entries it could never match: the list
// showed none of them, with no pill on the page to press again.
test('v2 Self-heals area pills: a pill of one project ends when Scope picks another', () => {
  const w = v2({ tab: 'selfheals' }), d = pillData(), other = 'https://github.com/example/widgetshop';
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  d.panels.declined.data.heals.push({ repo: 'widgetshop', repoUrl: other, sorted: null, days: 30, areas: [], dropped: [],
    entries: [{ ...PILLS[0], repo: 'widgetshop', repoUrl: other, id: 'h00000000000w1' }] });
  deliver(w, d);
  showAt(w, 'sample');
  pill(w, 'area:board', 'wait').click();
  assert.deepEqual(tails(w), ['b1', 'b2']);
  showAt(w, 'widgetshop');
  assert.deepEqual(tails(w), ['w1'], 'the other project\'s entries show');
  assert.equal(filterSaid(w), null, 'no filter line names the first project\'s pill');
  assert.deepEqual(pressedChips(w), ['all'], 'the pill\'s kind ends with it');
});

// ---- Check which are fixed (#2741, parts/heals-check.js): the button and its estimate, the check box of a running and
// of a done check, the Fixed, file unchanged tile, the row chips, the detail panel's Last check with its two buttons,
// the chip of an entry the check dropped, and the step cards at phone and tablet width. ----
const SHA = 'abcdef0123456789abcdef0123456789abcdef01', RUN = 'a1b2c3d4e5f6', AT = iso(T0 - DAY);
const mark = (verdict, by, more) => ({ check: { run: RUN, time: AT, sha: SHA, verdict, why: `see \`${verdict}.js:4\` on main`, by, ...more } });
const chkEntry = (x, over) => entry(x, { time: iso(T0 - 20 * DAY), finding: `[P2] ${x}.js:1 a finding`, ...over });
// Of a done check: u1 fixed with its file unchanged, o1 open by Haiku, o2 open by Sonnet, n1 unsure; x1 was not checked.
const CHECKED = [chkEntry('u1', mark('fixed-unchanged', 'sonnet', { file: 'u1.js' })), chkEntry('o1', mark('open', 'haiku')), chkEntry('o2', mark('open', 'sonnet')),
  chkEntry('n1', mark('unsure', 'sonnet')), chkEntry('x1')];
// The entry it dropped: fixed on main, its file changed.
const CHECK_DROPPED = [chkEntry('d1', { dropped: { time: AT, why: 'fixed' }, check: { run: RUN, time: AT, why: 'the guard at `d1.js:9` stops it' } })];
const DONE = { id: RUN, repo: 'sample', sha: SHA, started: iso(T0 - DAY - 3600000), ended: AT, state: 'done', usd: 3, steps: [{ name: 'haiku', done: 100, of: 100 }, { name: 'sonnet', done: 4, of: 4 }, { name: 'files', done: 2, of: 2 }],
  counts: { fixedDropped: 1, fixedUnchanged: 1, open: 2, unsure: 1 }, models: { haiku: { entries: 100, usd: 1, open: 1 }, sonnet: { entries: 4, usd: 2, open: 1 } } };
const RUNNING = { ...DONE, ended: null, state: 'running', started: iso(T0 - 5 * 60000), usd: 0.4, counts: null, steps: [{ name: 'haiku', done: 30, of: 100 }, { name: 'sonnet', done: 0, of: 0 }, { name: 'files', done: 0, of: 0 }] };
// A project's list with check as its check record.
const checked = (repo, check, entries = CHECKED) => ({ repo, repoUrl: REPO, sorted: null, days: 30, areas: [], entries: entries.map((e) => ({ ...e, repo })), dropped: CHECK_DROPPED, check });
const lists = (...ls) => { const d = full(); d.panels.declined.data.heals = ls; return d; };
const checkBtn = (w) => q(w, '.sh-check-btn');
const openLists = (...ls) => { const w = v2({ tab: 'selfheals' }); deliver(w, lists(...ls)); return w; };

// Bugs it guards: the first click started a check (it costs model time) or said no cost; the estimate ignored the
// last check (or divided by the wrong count); the ask kept the count and cost of the first draw after a refresh; the
// second click posted no heals-check or posted it for no project.
test('v2 Check which are fixed: the first click names the entries and the cost from the last check, the second posts heals-check', async () => {
  const w = openLists(checked('sample', null));
  assert.equal(words(checkBtn(w)), 'Check which are fixed');
  checkBtn(w).click();
  assert.equal(w.posts.length, 0, 'the first click sends nothing');
  assert.equal(words(checkBtn(w)), 'Click again to check 5 entries (about $0.10)', 'with no check yet: $0.02 an entry');
  checkBtn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-check', args: [], repo: 'sample' }]);
  assert.equal(checkBtn(w).disabled, true, 'off until the answer comes: a second start is not sent');
  await settle(); await settle();
  assert.equal(q(w, '.sh-note').textContent, 'sent to main', 'the answer shows in the note');
  // A done check of 100 entries for $3.00 makes $0.03 an entry: 5 entries, about $0.15.
  next(w, lists(checked('sample', DONE)));
  checkBtn(w).click();
  assert.equal(words(checkBtn(w)), 'Click again to check 5 entries (about $0.15)', 'the estimate of the last check, after a refresh');
  checkBtn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-check', args: [], repo: 'sample' }]);
});

// Bugs it guards: with two projects shown the button checked one the owner did not pick (Audit's rule); a button armed
// on one project stayed armed after the project changed to another, so its second click started a check of a project
// the first click did not confirm; a refusal of the build machine (a check already running) was not said.
test('v2 Check which are fixed: disabled with two projects shown, disarmed when the project changes, and a refusal shows in the note', async () => {
  const w = openLists(checked('sample', null), checked('other', null));
  assert.equal(checkBtn(w).disabled, true);
  assert.equal(checkBtn(w).title, 'Show one project (Show, above the tabs) to audit its self-heals.');
  assert.equal(q(w, '.sh-chk').hidden, true, 'no check box with no check');
  next(w, lists(checked('sample', null)));
  checkBtn(w).click();
  next(w, lists(checked('other', null, CHECKED.slice(0, 2))));
  assert.equal(words(checkBtn(w)), 'Check which are fixed', 'the arm of the first project is gone');
  checkBtn(w).click();
  assert.equal(w.posts.length, 0, 'the first click after the change only arms the button');
  assert.equal(words(checkBtn(w)), 'Click again to check 2 entries (about $0.04)', 'the ask of the project shown now');
  next(w, lists(checked('sample', null)));
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: a self-heals check is running, started 2026-11-09T16:00:00Z; no check started') };
  checkBtn(w).click(); checkBtn(w).click();
  await settle(); await settle();
  assert.match(q(w, '.sh-note').textContent, /^Not started: /);
});

// Bugs it guards: a running check showed no steps or the wrong counts, its button still started a check (a second
// one is refused) instead of stopping it, and the box drew no state, commit or cost so far; an armed Stop check stayed
// armed when another check took the place of the one the first click confirmed.
test('v2 Check which are fixed: a running check shows the three step cards with their counts and Stop check', () => {
  const w = openLists(checked('sample', RUNNING));
  const steps = qa(w, '.sh-chk-step');
  assert.deepEqual(steps.map((s) => [s.dataset.step, words(s.querySelector('.sh-chk-step-name strong')), words(s.querySelector('.sh-chk-step-name .chip'))]),
    [['haiku', '1. Haiku reads each entry', '30 / 100'], ['sonnet', '2. Sonnet reads again', '0 / 0'], ['files', '3. Did the file change?', '0 / 0']]);
  assert.equal(steps[0].querySelector('.meter-fill').style.transform, 'scaleX(0.3)', 'the bar shows 30 of 100');
  assert.deepEqual(qa(w, '.sh-chk-head .chip').map(words), ['Running · 5 min', 'abcdef0', '$0.40 so far']);
  assert.equal(qa(w, '.sh-chk-tiles').length, 0, 'no result tiles while it runs');
  assert.equal(words(checkBtn(w)), 'Stop check');
  checkBtn(w).click();
  next(w, lists(checked('sample', { ...RUNNING, id: 'f0f0f0f0f0f0' })));
  assert.equal(words(checkBtn(w)), 'Stop check', 'not armed for the new check');
  checkBtn(w).click();
  assert.equal(w.posts.length, 0, 'the first click of Stop check sends nothing');
  checkBtn(w).click();
  // The stop names the run it confirmed: bug it guards, a stop of the project alone stopped a check started since from the CLI.
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-check-stop', args: ['f0f0f0f0f0f0'], repo: 'sample' }]);
});

// A check whose runner ended with no record of how (the snapshot says failed), and a record of a state the Board does
// not know. Bugs it guards: the button stayed Stop check for a check that no longer runs; the reason was not said, or
// was drawn as plain text with its backticks shown; a record of an unknown state drew a box with no state.
test('v2 Check which are fixed: a failed check says why and offers a new check; an unknown state draws no box', () => {
  const w = openLists(checked('sample', { ...RUNNING, state: 'failed', reason: 'its runner ended: `claude` exited 1' }));
  assert.deepEqual(qa(w, '.sh-chk-head .chip').map(words), ['Failed', 'abcdef0', '$0.40']);
  const why = q(w, '.sh-chk .sh-hint');
  assert.equal(words(why), 'Why it failed: its runner ended: claude exited 1', 'no backtick shown');
  assert.equal(why.querySelector('code') && why.querySelector('code').textContent, 'claude', 'the text in backticks is a code span');
  assert.equal(qa(w, '.sh-chk-step').length, 3, 'the steps show how far it got');
  assert.equal(words(checkBtn(w)), 'Check which are fixed');
  next(w, lists(checked('sample', { ...DONE, state: 'paused' })));
  assert.equal(q(w, '.sh-chk').hidden, true);
  assert.equal(q(w, '.sh-check-read').hidden, true, 'no last check line');
});

// Bugs it guards: a done check showed no result tiles or wrong counts; Still open did not split Haiku's from Sonnet's;
// the Fixed, file unchanged tile counted or showed other entries; a row had no check chip, or one with no check got
// one; the Last check missed its verdict, reader, reason or file, or its buttons; the buttons posted another command;
// the dropped entry did not say the check dropped it.
test('v2 Check which are fixed: a done check shows its tiles, the Fixed, file unchanged tile, the row chips and the Last check', async () => {
  const w = openLists(checked('sample', DONE));
  assert.deepEqual(qa(w, '.sh-chk-tiles .sh-tile').map((t) => [t.dataset.result, t.querySelector('.sh-tile-n').textContent, t.querySelector('.sh-tile-sub').textContent]),
    [['dropped', '1', 'left the list as fixed'], ['unchanged', '1', 'on the list, marked for you'], ['open', '2', '1 Haiku · 1 Sonnet'], ['unsure', '1', 'Sonnet could not tell']]);
  assert.deepEqual(qa(w, '.sh-chk-models dd').map(words), ['100 entries · $1.00', '4 entries · $2.00', '$0.03']);
  assert.match(words(q(w, '.sh-chk-head .chip')), /^Done · .+ · 1 h 00 min$/);
  assert.match(q(w, '.sh-check-read').textContent, /^last check .+, 2 fixed of 100$/);
  const tile = q(w, 'button.sh-tile[data-tile="unchanged"]');
  assert.deepEqual([tile.querySelector('.sh-tile-n').textContent, tile.querySelector('.sh-tile-sub').textContent], ['1', 'the check says fixed; read these']);
  const chips = () => Object.fromEntries(qa(w, '.sh-entries .sh-row').map((r) => [r.dataset.key.slice(-2), Array.from(r.querySelectorAll('.sh-row-meta .chip'), words)]));
  const all = chips();
  assert.deepEqual(all.u1, ['Check: fixed, file unchanged']);
  assert.match(all.o1[0], /^Check: open · .+/);
  assert.match(all.n1[0], /^Check: unsure · .+/);
  assert.deepEqual(all.x1, [], 'no chip for an entry with no check');
  tile.click();
  assert.deepEqual(Object.keys(chips()), ['u1'], 'the tile shows only the entries it counts');
  q(w, '.sh-entries .sh-row').click();
  const last = q(w, '.sh-last-check');
  assert.deepEqual(Array.from(last.querySelectorAll('dt'), words), ['Verdict', 'Read by', 'Why', 'File']);
  const dd = Array.from(last.querySelectorAll('dd'));
  assert.equal(words(dd[0]), 'Fixed, file unchanged');
  assert.match(words(dd[1]), /^Haiku, then Sonnet · .+ · abcdef0$/);
  assert.equal(dd[2].querySelector('code') && dd[2].querySelector('code').textContent, 'fixed-unchanged.js:4', 'the file:line of the reason is a code span');
  assert.ok(!dd[2].textContent.includes('`'), 'no backtick shown');
  assert.equal(words(dd[3]), 'u1.js · no change since the entry');
  const keep = last.querySelector('[data-act="heals-keep"]');
  assert.deepEqual([words(last.querySelector('[data-act="heals-fixed"]')), words(keep)], ['Drop as fixed', 'Keep (clear the mark)']);
  keep.click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals', args: ['keep', H('u1')], repo: 'sample' }]);
  assert.equal(q(w, '[data-act="heals-fixed"]').disabled, true, 'Drop as fixed is off until the answer of Keep comes');
  await settle(); await settle();
  const drop = q(w, '[data-act="heals-fixed"]');
  drop.click();
  assert.equal(w.posts.length, 0, 'the first click of Drop as fixed sends nothing');
  drop.click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals', args: ['fixed', H('u1')], repo: 'sample' }]);
  q(w, '.sh-dropped-link').click();
  const gone = q(w, '.sh-dropped li');
  assert.deepEqual(Array.from(gone.querySelectorAll('.sh-row-meta > .chip'), words).map((s) => s.replace(/of .+$/, 'of')), ['Fixed on main · check of']);
  assert.equal(words(gone.querySelector('.sh-check-why')), 'Sonnet: the guard at d1.js:9 stops it');
});

// An entry marked open has a Last check with no buttons: bug it guards, Drop as fixed offered for an entry the check
// did not call fixed. o2, marked open by Sonnet, left the list since for a batch card (the snapshot shows it nowhere),
// and u1, marked fixed with its file unchanged, was dropped as fixed by a landing (#90). Bugs it guards: Still open
// counted the entries the snapshot shows, 1 over "1 Haiku · 0 Sonnet" where the check's record says 2 (1 and 1); and
// u1's dropped row credited the check ("Fixed on main · check of") for the landing's fix: its mark alone is enough.
test('v2 Check which are fixed: the Last check of an open entry has no Drop as fixed or Keep', () => {
  const u1 = { ...CHECKED[0], repo: 'sample', dropped: { time: AT, why: 'fixed', filed: 90 } };
  const w = openLists({ ...checked('sample', DONE, [CHECKED[1]]), dropped: [...CHECK_DROPPED, u1] });
  const still = q(w, '.sh-chk-tiles [data-result="open"]');
  assert.deepEqual([still.querySelector('.sh-tile-n').textContent, still.querySelector('.sh-tile-sub').textContent], ['2', '1 Haiku · 1 Sonnet']);
  q(w, '.sh-entries .sh-row').click();
  assert.equal(words(q(w, '.sh-last-check dd')), 'Open');
  assert.equal(q(w, '.sh-last-check [data-act="heals-fixed"]'), null);
  assert.equal(q(w, '.sh-last-check [data-act="heals-keep"]'), null);
  q(w, '.sh-dropped-link').click();
  const rows = qa(w, '.sh-dropped li'), row = (x) => rows.find((li) => li.textContent.includes(`${x}.js:1`));
  assert.deepEqual([row('u1').querySelectorAll('.sh-row-meta > .chip').length, row('u1').querySelector('.sh-check-why')], [0, null], `a landing's fix is not the check's: ${words(row('u1'))}`);
  assert.equal(words(row('d1').querySelector('.sh-check-why')), 'Sonnet: the guard at d1.js:9 stops it', 'the check\'s own drop is still credited');
});

// A stylesheet test: jsdom lays nothing out, so the width is set by the CSS the page gets (cssAt) and the computed
// grid is read. Bug it guards: the three step cards stayed side by side at phone (390 px) and tablet (768 px) width.
// One page for all three widths: only the stylesheet changes.
test('v2 Check which are fixed: the step cards and the entries stack, and the tiles wrap, at 390 px and 768 px', () => {
  const w = openLists(checked('sample', RUNNING)), st = w.document.createElement('style');
  w.document.head.append(st);
  const stepColumns = (at) => {
    st.textContent = cssAt(at);
    return [w.getComputedStyle(q(w, '.sh-chk-steps')).gridTemplateColumns, w.getComputedStyle(q(w, '.sh-split')).gridTemplateColumns, w.getComputedStyle(q(w, '.sh-tiles')).gridTemplateColumns];
  };
  for (const at of [390, 768]) assert.deepEqual(stepColumns(at), ['minmax(0px, 1fr)', 'minmax(0px, 1fr)', 'repeat(auto-fit, minmax(170px, 1fr))'], `${at}px window`);
  assert.equal(stepColumns(1200)[0], 'repeat(3, minmax(0px, 1fr))', 'side by side on a wide window');
});
