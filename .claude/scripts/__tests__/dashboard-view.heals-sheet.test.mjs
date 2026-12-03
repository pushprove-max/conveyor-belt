// SPDX-License-Identifier: Apache-2.0
// The Self-heals page's batch sheet (issue 1562, its second slice): File a batch card and File docs sweep card, opened
// from an area card, the checked rows' bar, the detail panel and the docs list; the entries kept or left out, the
// card's title and level, and the filing (`heals batch|docs`) with the kept entries alone. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, next, tick, full, settle, P, css, cssAt, cases, later as fire } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const DAY = 86400000;
const entry = (id, over) => ({ repo: 'sample', repoUrl: REPO, id, card: `c3-${id.slice(-2)}`, issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null, ...over });
// Two entries of area:engine/review, both in lib/a.sh (28 and 5 days left of 30); two of area:board, one an audit's
// with its "- Fix:" line; one docs entry.
const A1 = 'h0000000000a1', A2 = 'h0000000000a2', A3 = 'h0000000000a3', A4 = 'h0000000000a4', D1 = 'd0000000000d1';
const ENTRIES = [
  entry(A1, { time: iso(T0 - 2 * DAY), area: 'area:engine/review', effect: 'self-heals', why: 'the next turn picks it up', finding: '[P1] lib/a.sh:3 the poll misses a card for one turn. Proof: lib/a.sh:3' }),
  entry(A2, { time: iso(T0 - 25 * DAY), area: 'area:engine/review', effect: 'cleanup', why: 'the branch is never taken', finding: '[P3] lib/a.sh:9 a dead branch. Proof: lib/a.sh:9' }),
  entry(A3, { time: iso(T0 - 12 * DAY), area: 'area:board', effect: 'already guarded', why: 'the check at lib/guard.sh:12 refuses it first', finding: '[P2] web/board.js:7 a second click sends twice. Proof: web/board.js:7' }),
  entry(A4, { time: iso(T0 - 3 * DAY), area: 'area:board', effect: 'self-heals', why: 'a slower redraw, no wrong result',
    finding: 'R1 [P2] `board.js:40`: the list redraws late - How: the poll reads the list before the write lands - Fix: read it after the write - Raised on #12' }),
];
const page = (w) => panel(w, 'selfheals');
const q = (w, sel) => page(w).querySelector(sel);
const qa = (w, sel) => Array.from(page(w).querySelectorAll(sel));
const sheetIds = (w) => qa(w, '.sh-sheet-entries > .sh-rows .sh-sheet-row').map((r) => [r.dataset.key.split(':')[1], r.classList.contains('is-out')]);
const keep = (w, id, on) => { const b = q(w, `.sh-sheet-row[data-key="sample:${id}"] .sh-check`); b.checked = on; b.dispatchEvent(new w.Event('change', { bubbles: true })); };
const act = (w, a) => q(w, `[data-act="${a}"]`);
const DOC1 = entry(D1, { time: iso(T0 - 40 * DAY), area: 'area:docs', effect: 'docs drift', why: 'the page omits it', finding: '[P3] docs/board.md:9 omits the Self-heals tab' });
// The page's lists: the sample project's, with <docs> as its docs entries, then <more> (other projects' lists).
const heals = (docs = [DOC1], more = []) => [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: ENTRIES, dropped: [], docs: { areas: [], entries: docs } }, ...more];
// The build machine's answer to the sheet's card count (`heals batch <area> --count <id>...`): w.count(ids), a number,
// null for a refusal, or a promise of one; 1 by default. Each ask's args go to w.counts, not to w.posts (the filings).
// <feed>: the page draws from the live feed's snapshot (w.sources[0]) in place of data.js.
function open(docs, more, feed = false) {
  const w = boot({ tab: 'selfheals', feed }), data = full(), post = w.fetch;
  w.counts = []; w.count = () => 1;
  w.fetch = (url, opt) => {
    const b = url === 'control' && opt && opt.body ? JSON.parse(opt.body) : null;
    if (!b || !b.args.includes('--count')) return post(url, opt);
    w.counts.push(b.args);
    return Promise.resolve(w.count(b.args.slice(3))).then((n) => (n === null ? { ok: false, status: 409, text: () => Promise.resolve('conveyor: the self-heals list has no open entry') }
      : { ok: true, status: 200, text: () => Promise.resolve(`${n}\n`) }));
  };
  data.panels.declined.data.heals = heals(docs, more);
  if (feed) { w.sources[0].readyState = 1; w.sources[0].emit('open'); w.sources[0].emit('snapshot', data); } else deliver(w, data);
  return w;
}

// Bugs: an area had no way to file its batch card from the page; the sheet filed every entry of the area, also one the
// owner left out (it left the list, unfixed); an entry added from another area was not sent; the title did not follow
// the entries kept; after filing, a left-out entry left the list or lost its days.
test('Batch sheet: Review batch on an area card keeps and leaves out entries, adds one of another area, and files the kept ones', async () => {
  const w = open();
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  assert.equal(q(w, '.sh-entries'), null, 'the sheet is drawn in place of the page');
  assert.equal(w.document.activeElement, q(w, '.sh-sheet-title'), 'the focus goes to the sheet');
  assert.equal(q(w, '.sh-crumb').textContent, 'Self-heals list › Engine › review');
  assert.equal(q(w, '.sh-sheet-title').textContent, 'File a batch card');
  await settle();
  assert.deepEqual(qa(w, '.sh-sheet-head .sh-acts button').map((b) => b.textContent), ['Cancel', 'File held', 'File 1 batch card and queue']);
  assert.equal(q(w, '.sh-sheet-n').textContent, 'Entries in this card 2 of 2');
  assert.deepEqual(sheetIds(w), [[A2, false], [A1, false]], 'the area\'s entries, leaving soonest first, each kept');
  const row2 = q(w, `.sh-sheet-row[data-key="sample:${A2}"]`);
  assert.deepEqual([row2.querySelector('.sh-key').textContent, row2.querySelector('.sh-row-title').textContent, row2.querySelector('.sh-kind').textContent,
    row2.querySelector('.sh-at').textContent, row2.querySelector('.sh-left-n').textContent], [A2, 'a dead branch', 'Cleanup', 'lib/a.sh:9', '5 d left']);
  assert.equal(q(w, '.sh-sheet-name').value, 'Self-heals batch: review (2 entries)');
  assert.deepEqual(qa(w, '.sh-sheet-prio option').map((o) => [o.value, o.selected]), [['P3', true], ['P2', false]], 'P3 by default, or P2');
  assert.equal(q(w, '.sh-sheet-card .sh-facts dd').textContent, 'area:engine/review');
  assert.deepEqual(qa(w, '.sh-files li').map((li) => li.textContent), ['lib/a.sh2 entries'], 'bug it catches: each line of a file counted as a file of its own');
  assert.match(q(w, '.sh-how').textContent, /^How this card is reviewedEach entry is done when its Proof no longer holds\./);
  assert.match(q(w, '.sh-sheet-card .sh-hint').textContent, /^When the card lands, its entries leave the list as fixed\./);
  assert.equal(q(w, '.sh-sheet-foot').textContent, 'An entry you leave out stays on the list with its days left.');
  // Phone width is a stylesheet rule (jsdom lays nothing out): the sheet's two sides are the page's .sh-split, whose
  // rule puts them in one column, the card under the entries.
  assert.deepEqual(Array.from(q(w, '.sh-sheet-split').classList), ['sh-split', 'sh-sheet-split']);
  assert.match(css, /\.sh-how \{[^}]*background: var\(--info-bg\);/, 'the How box uses the theme\'s info colours, set in both themes');

  keep(w, A2, false);
  assert.deepEqual(sheetIds(w), [[A2, true], [A1, false]], 'the entry left out stays in the sheet, dimmed');
  // Bug it catches: the left-out row was dimmed with opacity, which blends each tag's text into its badge (the light
  // P1 tag fell to about 2.5:1, under 4.5:1). The row is marked apart from a kept row with no opacity on it or in it.
  const st = w.document.createElement('style'); st.textContent = css; w.document.head.append(st);
  const out = q(w, `.sh-sheet-row[data-key="sample:${A2}"]`), kept = q(w, `.sh-sheet-row[data-key="sample:${A1}"]`);
  for (const el of [out, ...out.querySelectorAll('*')]) assert.equal(w.getComputedStyle(el).opacity, '1', `opacity of ${el.className || el.tagName} in the left-out row`);
  assert.notEqual(w.getComputedStyle(out).backgroundColor, w.getComputedStyle(kept).backgroundColor, 'a left-out row looks apart from a kept one');
  assert.equal(q(w, '.sh-sheet-n').textContent, 'Entries in this card 1 of 2');
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File 1 batch card and queue');
  assert.equal(q(w, '.sh-sheet-name').value, 'Self-heals batch: review (1 entry)', 'the title follows the entries kept until it is edited');
  assert.deepEqual(qa(w, '.sh-files li').map((li) => li.textContent), ['lib/a.sh1 entry'], 'a left-out entry touches no file');
  act(w, 'sheet-keep-all').click();
  assert.deepEqual(sheetIds(w), [[A2, false], [A1, false]], 'Keep all keeps each again');
  keep(w, A2, false);
  act(w, 'sheet-more').click();
  assert.deepEqual(qa(w, '.sh-sheet-more li').map((li) => li.dataset.key.split(':')[1]), [A3, A4], 'the entries of the other areas, not the docs entry');
  q(w, `.sh-sheet-more li[data-key="sample:${A4}"] [data-act="sheet-add"]`).click();
  const row4 = q(w, `.sh-sheet-row[data-key="sample:${A4}"]`);
  assert.equal(row4.querySelector('.sh-fix').textContent, 'Fix: read it after the write', "an audit entry's Fix: line");
  assert.equal(q(w, '.sh-sheet-n').textContent, 'Entries in this card 2 of 3');
  await settle(); // the count of the ids now kept comes and redraws the sheet

  act(w, 'sheet-queue').click();
  await settle();
  assert.equal(w.posts.length, 0, 'the first click only asks');
  act(w, 'sheet-queue').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'heals', repo: 'sample',
    args: ['batch', 'area:engine/review', '--queue', '--prio', 'P3', '--title', 'Self-heals batch: review (2 entries)', A1, A4] } }], 'the kept entries alone, of both areas');
  assert.equal(q(w, '.sh-sheet'), null, 'filed, the sheet closes');
  assert.equal(q(w, '.sh-note').textContent, 'Filed: sent to main');
  assert.equal(q(w, `.sh-entries .sh-row[data-key="sample:${A2}"] .sh-left`).textContent, '5 d left', 'the entry left out is still on the list with its days left');
});

// Bug (issue 1922): the sheet counted its cards in the page, by a copy of the engine's packing that did not know which
// entries wait for their card, so the button named another number than the cards the batch filed. The count is the
// build machine's (`heals batch --count` of the ids kept): none until it answers, asked again when the ids change, an
// answer for ids no longer kept dropped, no number after a refusal, and no ask with no entry kept.
test('Batch sheet: the button names the card count heals batch --count gives for the entries kept', async () => {
  const w = open(), late = [];
  w.count = () => new Promise((ok) => late.push(ok));
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  assert.equal(act(w, 'sheet-queue').textContent, 'File batch cards and queue', 'no number until the build machine answers');
  assert.deepEqual(w.counts, [['batch', 'area:engine/review', '--count', A2, A1]], 'the sheet asks for the count of the ids it keeps');
  late.shift()(3);
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File 3 batch cards and queue', 'the build machine\'s count, where the page\'s copy said 1');
  w.counts.length = 0;
  act(w, 'sheet-keep-all').click();
  await settle();
  assert.deepEqual(w.counts, [], 'the same ids kept: the count is not asked again');
  keep(w, A2, false);
  assert.deepEqual(w.counts, [['batch', 'area:engine/review', '--count', A1]], 'a change of the ids kept asks again');
  assert.equal(act(w, 'sheet-queue').textContent, 'File batch cards and queue');
  keep(w, A2, true);
  late.pop()(2);
  await settle();
  late.pop()(1);
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File 2 batch cards and queue', 'the late answer for A1 alone, no longer kept, is dropped');
  w.count = () => null;
  keep(w, A1, false);
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File batch cards and queue', 'a refusal names no number');
  w.counts.length = 0;
  keep(w, A2, false);
  await settle();
  assert.deepEqual(w.counts, [], 'with no entry kept, no ask: the command would count the whole area');
  assert.equal(act(w, 'sheet-queue').textContent, 'File 0 batch cards and queue');
  assert.equal(w.posts.length, 0, 'a count files nothing');
});

// Bug: the count was kept for its ids alone, so a sheet open while a kept entry's card landed kept saying 0 cards (the
// entry waited when it was asked) though the filing then filed one. A new snapshot asks again, and the last count
// stays until the answer comes.
test('Batch sheet: a new snapshot asks the card count again', async () => {
  const w = open(), late = [];
  w.count = () => 0;
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File 0 batch cards and queue', 'the kept entries wait for their card');
  w.count = () => new Promise((ok) => late.push(ok));
  const d = full(T0 + 5000);
  d.panels.declined.data.heals = heals();
  next(w, d);
  assert.equal(w.counts.length, 2, `the new snapshot asks the count again: ${JSON.stringify(w.counts)}`);
  assert.equal(act(w, 'sheet-queue').textContent, 'File 0 batch cards and queue', 'the last count stays while the ask is on its way');
  late.shift()(1);
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File 1 batch card and queue', 'the card landed: the entry no longer waits');
});

// Bug: the list holds no waiting state, so a source card that landed changed another part alone, and the live feed
// sent no change of the list: its page was not drawn, and the open sheet kept saying 0 cards though the filing then
// filed one. Each newer snapshot asks the count again, also one that leaves the list's part as it was.
test('Batch sheet: a snapshot that leaves the list as it was asks the card count again', async () => {
  const w = open(undefined, undefined, true);
  w.count = () => 0;
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  await settle();
  assert.equal(act(w, 'sheet-queue').textContent, 'File 0 batch cards and queue', 'the kept entries wait for their card');
  const renders = page(w).dataset.renders;
  w.count = () => 1;
  w.sources[0].emit('panel', { id: 'landed', part: full().panels.landed, updatedAt: iso(T0 + 5000) });
  tick(w, 1000);
  await settle();
  assert.equal(page(w).dataset.renders, renders, 'the feed sent no change of the list: its page is not drawn again');
  assert.equal(w.counts.length, 2, `the newer snapshot asks the count again: ${JSON.stringify(w.counts)}`);
  assert.equal(act(w, 'sheet-queue').textContent, 'File 1 batch card and queue', 'the card landed: the entry no longer waits');
  tick(w, 1000);
  await settle();
  assert.equal(w.counts.length, 2, 'a second with no newer snapshot asks nothing');
});

// Bug: the count's answer drew the sheet anew, so a filing button armed by its first click lost its arming and the
// focus, and the second click asked again in place of filing. File held is made by the same lines (sheetEl()).
test('Batch sheet: a count that comes between the two clicks keeps the button armed and focused', async () => {
  const w = open(), late = [];
  w.count = () => new Promise((ok) => late.push(ok));
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  act(w, 'sheet-queue').focus();
  act(w, 'sheet-queue').click();
  assert.ok(act(w, 'sheet-queue').hasAttribute('data-armed'), 'the first click arms it');
  late.shift()(2);
  await settle();
  assert.ok(act(w, 'sheet-queue').hasAttribute('data-armed'), 'the count\'s answer kept it armed');
  assert.equal(w.document.activeElement, act(w, 'sheet-queue'), 'the count\'s answer kept the focus on it');
  act(w, 'sheet-queue').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args.slice(0, 3)), [['batch', 'area:engine/review', '--queue']], 'the second click files');
});

// Bug it catches: a count that came while the filing button was armed left the armed node as it was, so when the
// arming ended, twice() (app.js) put back the label the node was made with, which named no count.
test('Batch sheet: when the arming ends after a count came, the filing button names the count', async () => {
  const w = open(), late = [];
  w.count = () => new Promise((ok) => late.push(ok));
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  act(w, 'sheet-queue').click();
  late.shift()(2);
  await settle();
  assert.ok(act(w, 'sheet-queue').hasAttribute('data-armed'), 'the count\'s answer kept it armed');
  fire(w);
  assert.equal(act(w, 'sheet-queue').textContent, 'File 2 batch cards and queue', 'the label after the 5 s arming, with the count 2 that came while armed');
  assert.ok(!act(w, 'sheet-queue').hasAttribute('data-armed'), 'the arming ended');
});

// Bug it catches: a Cancel or Self-heals list button with the focus lost it when the count's answer drew the sheet, so
// Enter no longer cancelled. Neither has a data-focus for drawSheet() to give the focus back by.
test('Batch sheet: a count that comes keeps the focus on Cancel and on Self-heals list', async () => {
  const w = open(), late = [];
  w.count = () => new Promise((ok) => late.push(ok));
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  for (const [name, el] of [['Cancel', () => act(w, 'sheet-cancel')], ['Self-heals list', () => q(w, '.sh-crumb-list')]]) {
    el().focus();
    keep(w, A2, name !== 'Cancel');  // a change of the ids kept asks the count again
    el().focus();
    late.splice(0).forEach((ok) => ok(1));
    await settle();
    assert.equal(w.document.activeElement, el(), `${name} keeps the focus through the count's answer`);
  }
});

// Bug it catches: the Files it touches rows had no key, so when the entries of lib/a.sh left the list, the refresh
// wrote the lib/a.sh row as lib/b.sh and took out the row lib/b.sh had.
test('Batch sheet: a refresh in which a file\'s entries expire keeps the row of each other file', async () => {
  const b5 = entry(A5, { time: iso(T0 - DAY), area: 'area:engine/review', effect: 'self-heals', why: 'the next turn picks it up', finding: '[P2] lib/b.sh:4 a late poll' });
  const w = open();
  next(w, later(ENTRIES.concat(b5)));
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  await settle();
  const files = () => qa(w, '.sh-files li');
  assert.deepEqual(files().map((li) => li.textContent), ['lib/a.sh2 entries', 'lib/b.sh1 entry']);
  const b = files()[1];
  next(w, later(ENTRIES.filter((e) => e.id !== A1 && e.id !== A2).concat(b5)));
  await settle();
  assert.deepEqual(files().map((li) => li.textContent), ['lib/b.sh1 entry'], 'the lib/a.sh row left');
  assert.equal(files()[0], b, 'the lib/b.sh row is the node it was');
});

// Bug it catches: a filing button armed by a first click stayed armed after the owner left an entry out, so the next
// click filed the changed batch with no confirmation of it. File held and the docs sweep are made by the same lines.
test('Batch sheet: leaving an entry out after the first click asks again before filing the changed batch', async () => {
  const w = open();
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  await settle();
  act(w, 'sheet-queue').click(); act(w, 'sheet-held').click();
  keep(w, A2, false);
  await settle();
  assert.ok(!act(w, 'sheet-queue').hasAttribute('data-armed') && !act(w, 'sheet-held').hasAttribute('data-armed'), `leaving ${A2} out disarmed both filing buttons`);
  act(w, 'sheet-queue').click();
  await settle();
  assert.deepEqual(w.posts, [], `the click after leaving ${A2} out asks again, it files nothing`);
  act(w, 'sheet-queue').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args.slice(-1)), [[A1]], 'the click that confirms the changed batch files it');
});

// Bugs: Add to the <area> batch in the detail panel did nothing; File held queued the card; an edited title or level was
// not sent; a blank title could be filed; a refusal closed the sheet, so the owner lost what was chosen.
test('Batch sheet: from the detail panel, File held sends the edited title and level, and a refusal keeps the sheet', async () => {
  const w = open();
  q(w, `.sh-row[data-key="sample:${A3}"]`).click();
  const add = q(w, '.sh-detail [data-act="heals-batch"]');
  assert.equal(add.textContent, 'Add to the board batch');
  add.click();
  assert.deepEqual(sheetIds(w), [[A3, false], [A4, false]]);
  const name = q(w, '.sh-sheet-name');
  name.value = '  '; name.dispatchEvent(new w.Event('input'));
  assert.ok(act(w, 'sheet-held').disabled && act(w, 'sheet-queue').disabled, 'no filing with a blank title');
  name.value = 'Board: two late redraws'; name.dispatchEvent(new w.Event('input'));
  assert.ok(!act(w, 'sheet-held').disabled && !act(w, 'sheet-queue').disabled, 'bug it catches: a title typed after a blank one left both buttons off');
  const prio = q(w, '.sh-sheet-prio');
  prio.value = 'P2'; prio.dispatchEvent(new w.Event('change'));
  w.reply = { ok: false, status: 502, text: () => Promise.resolve('conveyor: the self-heals list has no open entry h0000000000a3; nothing filed') };
  act(w, 'sheet-held').click(); act(w, 'sheet-held').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['batch', 'area:board', '--held', '--prio', 'P2', '--title', 'Board: two late redraws', A3, A4]]);
  assert.equal(q(w, '.sh-sheet .sh-note').textContent, 'Not filed: conveyor: the self-heals list has no open entry h0000000000a3; nothing filed');
  assert.equal(q(w, '.sh-sheet-name').value, 'Board: two late redraws', 'the sheet keeps what was chosen');
  act(w, 'sheet-cancel').click();
  assert.equal(q(w, '.sh-sheet'), null);
  assert.ok(q(w, `.sh-entries .sh-row[data-key="sample:${A3}"]`), 'Cancel goes back to the page');
});

// Bugs: the checked rows' bar had no File a batch card, or its sheet held other entries than those checked; the sheet
// was labelled with an area that held fewer of them.
test('Batch sheet: File a batch card on the checked rows holds the rows checked, under the area of most of them', () => {
  const w = open();
  for (const id of [A1, A3, A4]) { const b = q(w, `.sh-row[data-key="sample:${id}"] .sh-check`); b.checked = true; b.dispatchEvent(new w.Event('change', { bubbles: true })); }
  q(w, '.sh-bar [data-act="heals-batch"]').click();
  assert.equal(q(w, '.sh-crumb').textContent, 'Self-heals list › Board › board');
  assert.deepEqual(sheetIds(w), [[A1, false], [A3, false], [A4, false]]);
  assert.equal(q(w, '.sh-sheet-card .sh-facts dd').textContent, 'area:board');
});

// Bug: the No area sheet said the card gets no area label ("none: the entries have no area"), but it sends '-', and
// `heals batch -` labels the card with the area of the file its first entry names, else the map's other (lib/heals.sh).
test('Batch sheet: the No area sheet says the engine sets the area label when it files, and sends -', async () => {
  const N1 = 'h0000000000n1', w = boot({ tab: 'selfheals' }), data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], dropped: [], docs: { areas: [], entries: [] },
    entries: [entry(N1, { time: iso(T0 - 2 * DAY), area: null, effect: 'cleanup', why: 'x', finding: '[P3] the poll names no file' })] }];
  deliver(w, data);
  q(w, '.sh-area[data-area=""] [data-act="heals-batch"]').click();
  assert.equal(q(w, '.sh-sheet-card .sh-facts dd').textContent,
    'Set when filed: the area of the file that the entry added first names, else the other area of the pack\'s area map. With no map, none.');
  act(w, 'sheet-queue').click(); await settle(); act(w, 'sheet-queue').click(); await settle();
  assert.equal(w.posts.splice(0)[0].body.args[1], '-', 'the No area sheet sends - for the engine to label the card');
});

// Bug: Add from other areas offered the rows of the sheet's own area that were not checked, under a control that
// names other areas.
test('Batch sheet: Add from other areas offers no row of the sheet\'s own area', () => {
  const w = open();
  const b = q(w, `.sh-row[data-key="sample:${A3}"] .sh-check`); b.checked = true; b.dispatchEvent(new w.Event('change', { bubbles: true }));
  q(w, '.sh-bar [data-act="heals-batch"]').click();
  act(w, 'sheet-more').click();
  assert.deepEqual(qa(w, '.sh-sheet-more li').map((li) => li.dataset.key.split(':')[1]), [A1, A2], `the sheet of area:board offered ${A4} of area:board`);
});

// Bug: with rows checked in two projects, File a batch card opened a sheet of one project and dropped the other's rows
// with no word to the owner.
test('Batch sheet: rows checked in two projects file no batch card, and the bar says why', () => {
  const B1 = 'h0000000000b1';
  const w = open(undefined, [{ repo: 'other', repoUrl: 'https://github.com/example/other', sorted: null, days: 30, areas: [], dropped: [], docs: { areas: [], entries: [] },
    entries: [entry(B1, { repo: 'other', repoUrl: 'https://github.com/example/other', time: iso(T0 - 2 * DAY), area: 'area:board', effect: 'cleanup', why: 'x', finding: '[P3] x.js:1 a dead line' })] }]);
  for (const k of [`sample:${A3}`, `other:${B1}`]) { const b = q(w, `.sh-row[data-key="${k}"] .sh-check`); b.checked = true; b.dispatchEvent(new w.Event('change', { bubbles: true })); }
  const file = q(w, '.sh-bar [data-act="heals-batch"]');
  assert.ok(file.disabled, 'File a batch card is off for rows of two projects');
  assert.equal(q(w, '.sh-bar .sh-hint').textContent, 'A batch card is for one project. Check the entries of one project only.');
  file.click();
  assert.equal(q(w, '.sh-sheet'), null, 'no sheet opens');
});

// Bug: a sheet open when its last entry left the list stayed set behind the empty view, and the next nonempty read
// drew that old sheet in place of the page.
test('Batch sheet: a sheet whose list empties is closed, and a later entry shows the page', () => {
  const w = open();
  q(w, '.sh-docs-area[data-area="area:docs"] [data-act="heals-docs"]').click();
  assert.ok(q(w, '.sh-sheet'));
  const empty = full();
  empty.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: [], dropped: [], docs: { areas: [], entries: [] } }];
  next(w, empty);
  assert.equal(q(w, '.sh-sheet'), null, 'the empty view');
  const back = full();
  back.panels.declined.data.heals = heals();
  next(w, back);
  assert.equal(q(w, '.sh-sheet'), null, 'the old sheet came back');
  assert.ok(q(w, '.sh-entries'), 'the page is drawn');
});

// Bugs: a docs area had no File docs sweep card; its sheet filed a self-heals batch card, or showed days left for
// entries that never expire; a docs entry left out was filed too (the docs sweep filed its whole area).
test('Batch sheet: File docs sweep card files a docs sweep card of the docs entries kept', async () => {
  const D2 = 'd0000000000d2';
  const w = open([DOC1, entry(D2, { time: iso(T0 - 5 * DAY), area: 'area:docs', effect: 'docs drift', why: 'the page omits it', finding: '[P3] docs/commands.md:4 omits heals' })]);
  q(w, '.sh-docs-area[data-area="area:docs"] [data-act="heals-docs"]').click();
  assert.equal(q(w, '.sh-sheet-title').textContent, 'File a docs sweep card');
  assert.equal(q(w, '.sh-sheet-name').value, 'Docs sweep: docs (2 entries)');
  assert.deepEqual(sheetIds(w), [[D2, false], [D1, false]]);
  assert.equal(q(w, '.sh-sheet-row .sh-left-n, .sh-sheet-row .sh-kind'), null, 'no days left and no kind for a docs entry');
  assert.equal(q(w, '.sh-sheet-foot').textContent, 'An entry you leave out stays on the docs list.');
  keep(w, D2, false);
  act(w, 'sheet-queue').click(); act(w, 'sheet-queue').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.args), [['docs', 'area:docs', '--queue', '--prio', 'P3', '--title', 'Docs sweep: docs (1 entry)', D1]]);
  assert.deepEqual(w.counts, [], 'a docs sweep is one card: no count is asked (the server refuses one for docs)');
});

// #1939: a refresh keeps an area card and a docs area, their buttons with them. Bug it catches: a kept button opened
// the sheet with the entries of the snapshot it was first drawn from, so an entry that came to the area since was left
// out of the batch card.
const A5 = 'h0000000000a5', D2 = 'd0000000000d2';
const later = (entries, docs) => { const d = full(); d.panels.declined.data.heals = heals(docs); d.panels.declined.data.heals[0].entries = entries; return d; };
test('Batch sheet: Review batch on an area card kept through a refresh holds the entries of now', () => {
  const w = open(), card = q(w, '.sh-area[data-area="area:engine/review"]');
  next(w, later(ENTRIES.concat(entry(A5, { time: iso(T0 - DAY), area: 'area:engine/review', effect: 'self-heals', why: 'the next turn picks it up', finding: '[P2] lib/b.sh:4 a late poll' }))));
  assert.equal(q(w, '.sh-area[data-area="area:engine/review"]'), card, 'the refresh keeps the area card');
  card.querySelector('[data-act="heals-batch"]').click();
  assert.deepEqual(sheetIds(w).map(([id]) => id).sort(), [A1, A2, A5], 'the sheet holds the entry that came, by the kept card');
});
test('Batch sheet: File docs sweep card on a docs area kept through a refresh holds the entries of now', () => {
  const w = open(), sec = q(w, '.sh-docs-area[data-area="area:docs"]');
  next(w, later(ENTRIES, [DOC1, entry(D2, { time: iso(T0 - DAY), area: 'area:docs', effect: 'docs drift', why: 'the guide lags', finding: '[P3] docs/cards.md:4 lags' })]));
  assert.equal(q(w, '.sh-docs-area[data-area="area:docs"]'), sec, 'the refresh keeps the docs area');
  sec.querySelector('[data-act="heals-docs"]').click();
  assert.deepEqual(sheetIds(w).map(([id]) => id), [D2, D1], 'the sheet holds the entry that came, newest first, by the kept area');
});
// #1939: a refresh writes an open sheet in place. Bug it catches: each refresh drew the sheet anew, so the title field
// the owner was typing in was a new field, the caret moved to its end, and each row was a new node.
test('Batch sheet: a refresh while the owner edits the title keeps the field, its caret and the rows, with the new text', async () => {
  const w = open();
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  await settle();
  const sheet = q(w, '.sh-sheet'), name = q(w, '.sh-sheet-name'), row = q(w, `.sh-sheet-row[data-key="sample:${A1}"]`);
  name.focus(); name.value = 'Fix the poll'; name.dispatchEvent(new w.Event('input')); name.setSelectionRange(3, 3);
  const own = w.Element.prototype.replaceChildren, calls = [];
  w.Element.prototype.replaceChildren = function (...a) { if (this.isConnected) calls.push(this.className || this.tagName); return own.apply(this, a); };
  const renamed = ENTRIES.map((e) => (e.id === A1 ? { ...e, finding: e.finding.replace('one turn', 'two turns') } : e));
  next(w, later(renamed.concat(entry(A5, { time: iso(T0 - DAY), area: 'area:engine/review', effect: 'self-heals', why: 'the next turn picks it up', finding: '[P2] lib/b.sh:4 a late poll' }))));
  await settle();
  assert.deepEqual(calls, [], 'no replaceChildren on the body or the sheet when A1 is renamed and A5 comes');
  assert.equal(q(w, '.sh-sheet'), sheet, 'the sheet is the node it was');
  assert.equal(q(w, '.sh-sheet-name'), name, 'the title field is the node it was');
  assert.equal(w.document.activeElement, name, 'the title field keeps the focus');
  assert.deepEqual([name.value, name.selectionStart, name.selectionEnd], ['Fix the poll', 3, 3], 'the typed title and its caret stay');
  assert.equal(q(w, `.sh-sheet-row[data-key="sample:${A1}"]`), row, 'the row of A1 is the node it was');
  assert.match(row.querySelector('.sh-row-title').textContent, /two turns/, 'the row shows its new text in place');
});
// Bug it catches: a refresh that takes a sheet row out (its entry expired) or puts a row in and takes one out of the
// open "Add from other areas" list must change those rows alone: each other row stays the node it was, in its place.
test('Batch sheet: a refresh in which a sheet entry expires and another area\'s entries come and go changes those rows alone', async () => {
  const w = open();
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  await settle();
  act(w, 'sheet-more').click();
  const sheet = q(w, '.sh-sheet'), name = q(w, '.sh-sheet-name'), row = q(w, `.sh-sheet-row[data-key="sample:${A1}"]`);
  const moreIds = () => qa(w, '.sh-sheet-more li').map((li) => li.dataset.key.split(':')[1]), other = q(w, `.sh-sheet-more li[data-key="sample:${A3}"]`);
  assert.deepEqual([sheetIds(w), moreIds()], [[[A2, false], [A1, false]], [A3, A4]], 'the sheet before the refresh');
  name.focus();
  // A2 (this sheet's) and A4 (another area's) expire; A6 of area:board comes.
  const A6 = 'h0000000000a6', a6 = entry(A6, { time: iso(T0 - DAY), area: 'area:board', effect: 'self-heals', why: 'a slower redraw', finding: '[P2] web/c.js:2 a late paint' });
  next(w, later(ENTRIES.filter((e) => e.id !== A2 && e.id !== A4).concat(a6)));
  await settle();
  assert.equal(q(w, '.sh-sheet'), sheet, 'the sheet is the node it was');
  assert.deepEqual(sheetIds(w), [[A1, false]], 'the row of the expired A2 left the sheet, and only it');
  assert.equal(q(w, `.sh-sheet-row[data-key="sample:${A1}"]`), row, 'the row of A1 is the node it was');
  assert.match(q(w, '.sh-sheet-n').textContent, /Entries in this card 1 of 1/, 'the count says the row that left');
  assert.deepEqual(moreIds(), [A3, A6], 'A4 left the other areas\' list and A6 came');
  assert.equal(q(w, `.sh-sheet-more li[data-key="sample:${A3}"]`), other, 'the row of A3 is the node it was');
  assert.equal(w.document.activeElement, name, 'the title field keeps the focus');
});

// Bug it catches (issue 2613): .sh-detail was sticky with no height limit, so on a wide window a panel taller than the
// window kept its foot (the rest of Files it touches, the buttons) out of view until the left list ended. It now
// scrolls inside itself, as the Presets pane does; at phone width it stacks under the list with no limit. jsdom lays
// nothing out, so the window's width is set by the CSS the page gets (cssAt) and the computed values are read.
function detailScrolls(at, overflow, max) {
  const w = open();
  const st = w.document.createElement('style'); st.textContent = cssAt(at); w.document.head.append(st);
  const given = () => `${at}px window, ${q(w, '.sh-sheet-title') ? 'batch sheet open' : 'Self-heals list'}`;
  const check = () => {
    const s = w.getComputedStyle(q(w, '.sh-detail'));
    assert.equal(s.overflowY, overflow, `overflow-y of .sh-detail (${given()})`);
    if (max) assert.ok(s.maxHeight && s.maxHeight !== 'none', `.sh-detail has a max-height (${given()}): ${s.maxHeight}`);
    else assert.ok(!s.maxHeight || s.maxHeight === 'none', `.sh-detail has no max-height (${given()}): ${s.maxHeight}`);
  };
  check();
  q(w, '.sh-area[data-area="area:engine/review"] [data-act="heals-batch"]').click();
  assert.ok(q(w, '.sh-detail.sh-sheet-card'), `the batch sheet draws its card panel (${given()})`);
  check();
}
test('Self-heals: on a wide window the entry detail and the batch card panels scroll inside themselves', () => detailScrolls(1200, 'auto', true));
test('Self-heals: at phone width the entry detail and the batch card panels have no height limit and no scroll', () => detailScrolls(800, 'visible', false));
