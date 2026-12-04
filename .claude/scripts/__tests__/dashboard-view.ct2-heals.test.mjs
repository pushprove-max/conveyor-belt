// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Self-heals workspace (issue 2783) on its page, in jsdom: the live page's parts (parts/heals-page.js,
// heals-audit.js, heals-check.js) as v2.html draws them, and the Batch Composer (parts/heals-sheet.js) as a drawer in
// the overlay slot (parts/ct-overlays.js) over the page, whose address Back and a reload follow. index.html's sheet,
// drawn in place of the page, is dashboard-view.heals-sheet.test.mjs's. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { T0, iso, deliver, next, settle, full, panel, P, cases } from './dashboard-view.helpers.mjs';
import { v2, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const CSS = readFileSync(new URL('../../dashboard/app.css', import.meta.url), 'utf8');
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
const sheetOf = (w) => w.location.search && new URL(w.location.href).searchParams.get('sheet');
const drawer = (w) => $(w, '#overlay-bg > .sh-drawer');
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

// Bugs it catches: v2.html left out a part of the live Self-heals page: Audit self-heal patterns or Check which are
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

// Bugs it catches: the docs list's File docs sweep card opened no drawer on v2.html, or drew the sheet in place of the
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
  assert.equal(words(foot.querySelector('.sh-sheet-said')), 'Project: sample · 1 entry kept', 'a docs sweep is one card: no estimate');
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
  assert.equal(words(foot.querySelector('.sh-sheet-said')), 'Project: sample · 2 entries kept · 1 card estimated');
  // jsdom has no layout, so the sticky rule that keeps the footer in view as the drawer scrolls is read from app.css.
  assert.match(CSS, /\.sh-sheet-bar \{[^}]*position: sticky; bottom: 0;/);
  // Likewise read from app.css (no layout): a short sheet fills the drawer and its entries take the space left, so the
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
