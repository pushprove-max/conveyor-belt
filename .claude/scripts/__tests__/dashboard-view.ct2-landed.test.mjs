// SPDX-License-Identifier: Apache-2.0
// Landed on Control Tower v2's page (index.html), at Live Floor's Landed Today (panels/landed.js): each project's line
// under the day's sum, a row's Inspect, Done-when check and seats (parts/board-cards.js, foot); the word and the note of
// a split umbrella (splitfile(), conveyor/lib/slices.sh); and a card with no GitHub issue (#1346): its Card text and
// File on GitHub, which sends card-issue (`conveyor.sh cardissue <card id>`), then its link once filed. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, panel, act, iso, T0, cases, TA, cssRule, trackOf } from './dashboard-view.helpers.mjs';
import { v2, two, $, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// v2's page at Live Floor's Landed Today, the view that shows Landed.
const landedPage = (o = {}) => v2({ query: '?tab=overview&view=landed', ...o });
const rowsOf = (w) => Array.from(panel(w, 'landed').querySelectorAll('.rows > li'));

// --- Each project's line, Inspect, Done-when and seats ---

const SHOP = 'https://github.com/example/widgetshop/issues';
// A landed card of widgetshop, issue n, at usd.
const shop = (n, usd, more = {}) => ({ repo: 'widgetshop', card: `c7-${n}`, issue: n, title: `Shop ${n}`, url: `${SHOP}/${n}`, step: 'landed', time: iso(T0 - 900000 - n),
  start: iso(T0 - 1800000), tookSec: 900, usd, reviews: 0, followups: [], sha: 'def', pushed: true, ...more });
const lines = (w) => Array.from(panel(w, 'landed').querySelectorAll('.day-totals > p'), (p) => p.textContent);

// Bug it catches: each project's line under the day's sum said only its findings and fix rounds, with no count of the
// cards it landed and no spend, so the owner could not tell which project the day's cards and cost came from. Odd
// data: a project whose count (byRepo) has more landings than its rows read says its cost is not read yet; a part with
// no byRepo counts each project's landing rows; a split umbrella (it landed nothing) is in neither count nor sum.
test('Landed today: each project\'s line counts its landings and their spend, then its findings and fix rounds', () => {
  const w = landedPage();
  const d = full(), L = d.panels.landed.data;
  L.cards.push(shop(21, 1.25), shop(22, 0.75, { estimate: true }),
    shop(23, 0.4, { step: 'closed', sha: '', split: { result: 'split', slices: 2, filed: [31, 32], cards: null } }));
  Object.assign(L, { count: 4, byRepo: { sample: { count: 2 }, widgetshop: { count: 2 } } });
  deliver(w, d);
  assert.deepEqual(lines(w), ['sample2 cards, $3.00 at list prices, 0 findings accepted, 0 declined, 0 fix rounds',
    'widgetshop2 cards, ~$2.00 at list prices, 0 findings accepted, 0 declined, 0 fix rounds'], 'byRepo sample 2, widgetshop 2');
  // widgetshop's count names a third landing whose row is not read yet: no sum of the two read as its spend.
  L.byRepo.widgetshop.count = 3; L.count = 5;
  next(w, d);
  assert.equal(lines(w)[1], 'widgetshop3 cards, cost not read for every card yet, 0 findings accepted, 0 declined, 0 fix rounds', 'byRepo widgetshop 3, 2 rows');
  // No byRepo: each project's landing rows.
  delete L.byRepo; L.count = 4;
  next(w, d);
  assert.equal(lines(w)[1], 'widgetshop2 cards, ~$2.00 at list prices, 0 findings accepted, 0 declined, 0 fix rounds', 'no byRepo');
});

// Bug it catches: on Control Tower v2 a Landed today row had no Inspect, so a landed card's Card Inspector (its steps,
// reviews, Done when and seats) could not be opened from it; and once opened, the next draw of the belt (which the
// card is not on) would call it a card that left the belt.
test('Landed today on v2: Inspect opens the card\'s Card Inspector with its reviews, and a belt draw leaves it as it is', () => {
  const w = landedPage(), d = full();
  const c = d.panels.landed.data.cards[0];
  c.rounds = [{ round: 1, verdict: 'NO-GO', counts: { P0: 0, P1: 1, P2: 0, P3: 0 } }, { round: 2, verdict: 'GO', counts: { P0: 0, P1: 0, P2: 0, P3: 0 } }];
  deliver(w, d);
  const go = rowsOf(w).find((li) => li.textContent.includes('Landed one')).querySelector('[data-act="inspect"]');
  assert.ok(go, 'the landed row c5-7 has Inspect');
  go.click();
  const insp = $(w, '#card-inspect');
  assert.equal(insp.hidden, false, 'Inspect opens the drawer');
  assert.equal(insp.querySelector('#card-inspect-title').textContent, 'Card Inspector: #7 (sample)');
  assert.deepEqual(Array.from(insp.querySelectorAll('.insp-tabs [role="tab"]'), (b) => b.textContent).slice(0, 2), ['Steps & Timeline', 'Reviews (2)'], 'its rounds are its reviews');
  // A new snapshot whose belt changed: the belt draws again.
  d.panels.belt.data.cards[0].usd += 1;
  next(w, d);
  assert.equal(insp.querySelector('.insp-gone'), null, 'a landed card is not one that left the belt');
});

// Bug it catches: the Inspector of a landed card followed only the belt's draws, so once the next snapshot said its push
// had ended, the row said so but Steps & Timeline still showed the push in progress until the Inspector was opened again.
test('Landed today on v2: an open Inspector shows the push ended once the next snapshot says so', () => {
  const w = landedPage(), d = full();
  const c = d.panels.landed.data.cards[0];
  Object.assign(c, { pushed: false, track: trackOf('+++++>', 'pushing') });
  deliver(w, d);
  rowsOf(w).find((li) => li.textContent.includes('Landed one')).querySelector('[data-act="inspect"]').click();
  const insp = $(w, '#card-inspect');
  const marks = () => Array.from(insp.querySelectorAll('.insp-body ol.track6 > li.step6'), (s) => s.dataset.state).join(' ');
  assert.equal(marks(), 'done done done done done now', 'the push in progress');
  Object.assign(c, { pushed: true, track: trackOf('++++++', 'landed') });
  next(w, d);
  assert.equal(marks(), 'done done done done done done', 'the push ended, the Inspector left open');
  assert.equal(insp.querySelector('.insp-gone'), null, 'a landed card is not one that left the belt');
});

// #2878. Bug it catches: the Card Inspector's Done when tab showed only the closed line "Done when: 1 of 2 met", so
// the owner had to open it too; or the Inspector's open leaked into the Board's kept state and opened the card's row
// in Landed today; or the owner's close in the Inspector was undone by the next draw or a tab change.
test('Card Inspector: Done when opens with its items read once; the Board row stays closed; a close holds on that card', async () => {
  const w = landedPage(), d = full();
  d.panels.board.data.landed[0].doneWhen = { items: 2, met: 1, failed: [] };
  w.donewhenReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c5-7', items: [
    { n: 1, text: 'the first thing', builder: 'D1 met: a case runs', reviewer: null }, { n: 2, text: 'the second thing', builder: null, reviewer: null }] }) };
  deliver(w, d);
  const rowDet = () => rowsOf(w).find((li) => li.textContent.includes('Landed one')).querySelector('.board-foot details.board-donewhen');
  assert.equal(rowDet().open, false, 'the Landed today row of c5-7: its line is closed before the Inspector opens');
  rowsOf(w).find((li) => li.textContent.includes('Landed one')).querySelector('[data-act="inspect"]').click();
  const insp = $(w, '#card-inspect'), det = () => insp.querySelector('.insp-body > details.board-donewhen');
  insp.querySelector('.insp-tabs [data-tab="donewhen"]').click();
  assert.equal(det().open, true, 'the Done when tab of c5-7 opens with its line open');
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(w.donewhenAsks, ['donewhen?repo=sample&card=c5-7'], 'the items are read once, on the first view');
  assert.deepEqual(Array.from(det().querySelectorAll('.board-donewhen-items > li .dw-text'), (t) => t.textContent).filter((t) => /thing/.test(t)),
    ['the first thing', 'the second thing'], 'the items of c5-7 show in the Inspector');
  assert.equal(rowDet().open, false, 'the Landed today row of c5-7 keeps its closed default');
  // The owner closes it: a new snapshot and a tab change do not open it again while the Inspector is on c5-7.
  det().open = false; det().dispatchEvent(new w.Event('toggle'));
  d.panels.belt.data.cards[0].usd += 1;
  next(w, d);
  insp.querySelector('.insp-tabs [data-tab="steps"]').click();
  insp.querySelector('.insp-tabs [data-tab="donewhen"]').click();
  assert.equal(det().open, false, 'the line the owner closed stays closed');
  assert.equal(rowDet().open, false, 'the Inspector\'s close leaves the row as it was');
  assert.equal(w.donewhenAsks.length, 1, 'no read after the close');
});

// Bug it catches: a landed card past the Board part's newest landings of the day (the 21st) has no row in that part,
// so its Landed today row and its Card Inspector's Done when tab showed only the count, never its line or its items,
// though its own landed row carries its Done-when check (foot, board-cards.js).
test('Landed today: a card the Board part no longer lists shows its Done-when line, and the Inspector reads its items', async () => {
  const w = landedPage(), d = full();
  const B = d.panels.board.data;
  B.landed = B.landed.filter((x) => x.card !== 'c5-7');
  d.panels.landed.data.cards.find((x) => x.card === 'c5-7').doneWhen = { items: 2, met: 1, failed: [] };
  w.donewhenReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c5-7', items: [
    { n: 1, text: 'the first thing', builder: null, reviewer: null }, { n: 2, text: 'the second thing', builder: null, reviewer: null }] }) };
  deliver(w, d);
  const row = rowsOf(w).find((li) => li.textContent.includes('Landed one'));
  assert.equal(row.querySelector('.board-foot details.board-donewhen > summary').textContent, 'Done when: 1 of 2 met', 'the Landed today row of c5-7 shows its line');
  row.querySelector('[data-act="inspect"]').click();
  const insp = $(w, '#card-inspect');
  insp.querySelector('.insp-tabs [data-tab="donewhen"]').click();
  const det = () => insp.querySelector('.insp-body > details.board-donewhen');
  assert.ok(det(), 'the Done when tab of c5-7 has its line, not only the count');
  assert.equal(det().open, true, 'the line opens in the Inspector');
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(w.donewhenAsks, ['donewhen?repo=sample&card=c5-7'], 'its items are read from its own row');
  assert.deepEqual(Array.from(det().querySelectorAll('.board-donewhen-items > li .dw-text'), (t) => t.textContent).filter((t) => /thing/.test(t)),
    ['the first thing', 'the second thing'], 'the items of c5-7 show in the Inspector');
});

// Bug it catches: while the Board part holds no card of the row, the row's own lines stopped before the Done-when check
// and the seats, though the landed row carries both. The old Board reached this with every project shown; v2 always
// steers one project (ct-shell.js, app.steers), so here the snapshot has no Board part yet (rowFoot, board-cards.js).
test('Landed today with no Board part yet: a row shows its Done-when check and seats from its own record', () => {
  const w = landedPage(), d = two();
  delete d.panels.board;
  Object.assign(d.panels.landed.data.cards[0], { doneWhen: { items: 3, met: 2, failed: ['the third'] }, seats: { builder: { model: 'claude-opus-5-5', by: 'judge' } } });
  deliver(w, d);
  const row = rowsOf(w).find((li) => li.textContent.includes('Landed one'));
  assert.equal(row.querySelector('.board-foot .board-donewhen > summary')?.textContent, 'Done when: 2 of 3 met, 1 failed', 'doneWhen {items: 3, met: 2, failed: 1}');
  assert.ok(row.querySelector('.board-foot .board-seats .board-seats-line'), 'seats {builder}: its seats show');
  assert.equal(row.querySelector('.board-foot button[data-act="seats"]'), null, 'a landed card has no Settings');
  const other = rowsOf(w).find((li) => li.textContent.includes('Fixed before'));
  assert.equal(other.querySelector('.board-foot'), null, 'a row with no check and no seats has no lines');
});

// Bug it catches: while the Board part holds no card of the row, the Inspector asked for the row's own lines as
// 'inspect', and rowFoot drew them only for 'landed', so the Inspector of a landed card showed only the Done-when count
// and "The seats show when the Board shows this card's project", though its row showed both.
test('Landed today with no Board part yet: Inspect shows the card\'s Done-when line and seats, as its row does', () => {
  const w = landedPage(), d = two();
  delete d.panels.board;
  Object.assign(d.panels.landed.data.cards[0], { doneWhen: { items: 3, met: 2, failed: ['the third'] }, seats: { builder: { model: 'claude-opus-5-5', by: 'judge' } } });
  deliver(w, d);
  rowsOf(w).find((li) => li.textContent.includes('Landed one')).querySelector('[data-act="inspect"]').click();
  const insp = $(w, '#card-inspect');
  insp.querySelector('.insp-tabs [data-tab="donewhen"]').click();
  assert.equal(insp.querySelector('.insp-body details.board-donewhen > summary')?.textContent, 'Done when: 2 of 3 met, 1 failed', 'the line, not only the count');
  insp.querySelector('.insp-tabs [data-tab="seats"]').click();
  assert.ok(insp.querySelector('.insp-body .board-seats .board-seats-line'), `its seats: ${insp.querySelector('.insp-body').textContent}`);
  assert.ok(!insp.querySelector('.insp-body').textContent.includes('The seats show when'), 'no word that the seats wait for the project');
});

// --- A split umbrella: its word and its note ---

const SAMPLE = 'https://github.com/example/sample/issues';
// A closed card of issue n with the split line given.
const closed = (n, split) => ({ repo: 'sample', card: `c9-${n}`, issue: n, title: `Closed ${n}`, url: `${SAMPLE}/${n}`, step: 'closed',
  time: iso(T0 - 600000 - n), start: iso(T0 - 1200000), tookSec: 600, usd: 0.2, reviews: 0, followups: [], sha: '', pushed: null, split });
const SPLITS = [
  [91, { result: 'split', slices: 2, filed: [101, 102], cards: null }, 'Split, not built', 'parts filed as issues'],
  [92, { result: 'split', slices: 2, filed: null, cards: ['c9-92-1', 'c9-92-2'] }, 'Split, not built', 'parts made cards with no issue'],
  [93, { result: 'split', slices: 3, filed: null, cards: null }, 'Already fixed', 'a shadow split filed nothing'],
  [94, { result: 'split', slices: 2, filed: [], cards: [] }, 'Already fixed', 'a split with no part filed'],
  [95, null, 'Already fixed', 'no split line'],
];  // five: the panel draws its first 5 rows (landed.js, rows)
const splitRow = (w, n) => panel(w, 'landed').querySelector(`li[data-key="sample/c9-${n}"]`);

// Bug it catches: Landed today called every closed card Already fixed, so a split issue whose parts still have to land
// read as done. Only a closed card with parts filed (issues or cards) reads Split, not built.
test('Landed today: a split umbrella reads Split, not built; any other closed card reads Already fixed', () => {
  const w = landedPage();
  const d = full();
  d.panels.landed.data.cards.unshift(...SPLITS.map(([n, s]) => closed(n, s)));
  deliver(w, d);
  for (const [n, s, want, what] of SPLITS) {
    const row = splitRow(w, n);
    assert.ok(row, `card c9-${n} (${what}, split ${JSON.stringify(s)}) has its row`);
    const chips = Array.from(row.querySelectorAll('.chip'), (c) => c.textContent);
    assert.ok(chips.includes(want), `card c9-${n} (${what}, split ${JSON.stringify(s)}) reads ${want}: ${chips.join(' | ')}`);
  }
});

// Bug it catches: the split note under a row read only split.filed, so an umbrella whose parts were made cards with no
// issue (Split parts) read "Split, not built" beside "Would have split into 2", as if nothing was made.
test('Landed today: the split note names the parts made, issues or cards, and agrees with the chip', () => {
  const w = landedPage();
  const d = full();
  d.panels.landed.data.cards.unshift(...SPLITS.map(([n, s]) => closed(n, s)));
  // The note is drawn from the Board's own landed column (cardFoot, parts/board-cards.js), as the snapshot sends it.
  d.panels.board.data.landed = [...(d.panels.board.data.landed || []), ...SPLITS.map(([n, s]) => closed(n, s))];
  deliver(w, d);
  const note = (n) => splitRow(w, n).querySelector('.board-split')?.textContent;
  assert.equal(note(91), 'Split into #101, #102', 'split {filed: [101, 102]}: the note names the issues filed');
  assert.equal(note(92), 'Split into c9-92-1, c9-92-2', 'split {filed: null, cards: [c9-92-1, c9-92-2]}: the note names the cards made');
  assert.equal(note(93), 'Would have split into 3', 'split {filed: null, cards: null} (shadow): the note says what it would have made');
});

// Bug it catches: the split note under a row built its own text, so a shadow split with no slice count (missing, null
// or not a number) read "Would have split into undefined" (or "null"). The note follows BELT_RULES.splitText: none.
test('Landed today: a shadow split with no slice count shows no split note', () => {
  const w = landedPage();
  const d = full();
  const SHADOW = [[96, { result: 'split', filed: null, cards: null }], [97, { result: 'split', slices: null, filed: [], cards: [] }],
    [98, { result: 'split', slices: 'x', filed: null, cards: null }]];
  d.panels.landed.data.cards.unshift(...SHADOW.map(([n, s]) => closed(n, s)));
  d.panels.board.data.landed = [...(d.panels.board.data.landed || []), ...SHADOW.map(([n, s]) => closed(n, s))];
  deliver(w, d);
  for (const [n, s] of SHADOW) {
    const row = splitRow(w, n);
    assert.ok(row, `card c9-${n} (split ${JSON.stringify(s)}) has its row`);
    assert.equal(row.querySelector('.board-split'), null, `card c9-${n} (split ${JSON.stringify(s)}) shows no split note: ${row.textContent}`);
  }
});

// --- A card with no GitHub issue ---

const CARD = 'c20261109T100000-sample-0', URL = 'https://github.com/example/sample/issues/90';
// The Landed part with a card of no issue that landed, its record as given (filed and filedUrl once filed).
function withCard(more) {
  const d = full();
  d.panels.landed.data.cards.unshift({ repo: 'sample', card: CARD, issue: 0, title: 'Optimize the test file f.test.sh', url: null, step: 'landed',
    time: iso(T0 - 600000), start: iso(T0 - 1200000), tookSec: 600, usd: 1, reviews: 1, followups: [], sha: 'abd', pushed: true,
    body: 'Make it cheaper.', filed: null, filedUrl: null, ...more });
  return d;
}
const rowOf = (w) => Array.from(panel(w, 'landed').querySelectorAll('li.row')).find((li) => li.textContent.includes('Optimize the test file f.test.sh'));

// Bugs this guards (#1346 D7): a landed card with no issue lost its text on the Board; File on GitHub was missing,
// sent another action or card, or showed nothing of what the build machine answered; once filed, the row still
// offered File on GitHub (a second issue) in place of the issue's link; a card of an issue offered it too.
test('Landed today: File on GitHub on a landed card with no issue sends card-issue with its card id, then links the issue filed', async () => {
  const w = landedPage();
  deliver(w, withCard({}));
  const row = rowOf(w);
  assert.ok(row, 'the card with no issue has its row');
  assert.equal(row.querySelector('.row-body .tests-md').textContent, 'Make it cheaper.', 'its record keeps its text');
  assert.equal(Array.from(panel(w, 'landed').querySelectorAll('[data-act="card-issue"]')).length, 1, 'only the card with no issue offers File on GitHub');
  w.reply = TA.reply(URL);
  act(row, 'card-issue').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'card-issue', args: [CARD], repo: 'sample' }]);
  assert.match(rowOf(w).textContent, new RegExp(`Filed: ${URL}`));
  next(w, withCard({ filed: 90, filedUrl: URL }));
  const link = rowOf(w).querySelector('a.issue-link[href="' + URL + '"]');
  assert.ok(link && link.textContent === 'Filed as #90', `the row links #90: ${rowOf(w).innerHTML}`);
  assert.equal(act(rowOf(w), 'card-issue'), null, 'a filed card offers File on GitHub no more');
});

// Bug this guards: a refusal of the build machine (the card has not landed, GitHub refused the filing) showed nothing,
// so the owner could not tell the issue was not filed.
test('Landed today: a refused File on GitHub says why, and the button stays', async () => {
  const w = landedPage();
  deliver(w, withCard({}));
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: card c20261109T100000-sample-0 has not landed; nothing filed') };
  act(rowOf(w), 'card-issue').click();
  await settle();
  assert.match(rowOf(w).textContent, /Not filed: conveyor: card c20261109T100000-sample-0 has not landed; nothing filed/);
  assert.ok(act(rowOf(w), 'card-issue') && !act(rowOf(w), 'card-issue').disabled, 'File on GitHub can be asked again');
});

// Bug this guards: a card with no issue closed as already fixed (step closed: it landed no commit) offered File on
// GitHub, which `cardissue` always refuses, as it files only for a card that landed.
test('Landed today: a card with no issue closed as already fixed keeps its text and offers no File on GitHub', () => {
  const w = landedPage();
  deliver(w, withCard({ step: 'closed', sha: null }));
  const row = rowOf(w);
  assert.ok(row && /Already fixed/.test(row.textContent), 'the closed card has its row, marked Already fixed');
  assert.equal(row.querySelector('.row-body .tests-md').textContent, 'Make it cheaper.', 'its record keeps its text');
  assert.equal(act(row, 'card-issue'), null, `the closed card offers no File on GitHub: ${row.innerHTML}`);
});

// Bug this guards: a split part shut as done on main (`shut <card> --done`: step landed, sha '', pushed null) offered
// File on GitHub, which `cardissue` always refuses as it landed no commit, and said Landed and pushed with nothing pushed.
test('Landed today: a split part shut as done on main shows Already on main and offers no File on GitHub', () => {
  const w = landedPage();
  deliver(w, withCard({ sha: '', pushed: null }));
  const row = rowOf(w);
  assert.ok(row && /Already on main/.test(row.textContent) && !/Landed and pushed/.test(row.textContent), `the part's row says Already on main, not pushed: ${row && row.textContent}`);
  assert.equal(act(row, 'card-issue'), null, `the part shut as done offers no File on GitHub: ${row.innerHTML}`);
});

// Bug this guards (#2580): Card text put the body in one paragraph as plain text, so its headings, lists and code ran
// on as one block; a `#` heading line also showed with its marks, as the formatter had no heading rule.
test('Landed today: Card text shows the body formatted, with headings, list items, code spans and code blocks', () => {
  const body = ['## Findings', '', '### F1 the `lock` is held', 'It fails:', '- first **point**', '- second point', '',
    '```', 'run --now', '```', '', '## Done when', '- D1 holds'].join('\n');
  const w = landedPage();
  deliver(w, withCard({ body }));
  const fold = rowOf(w).querySelector('details.row-body'), text = fold.querySelector('.tests-md');
  assert.ok(text, `Card text is drawn formatted for body ${JSON.stringify(body)}: ${fold.innerHTML}`);
  assert.deepEqual(Array.from(text.querySelectorAll('.board-head')).map((e) => e.textContent), ['Findings', 'F1 the lock is held', 'Done when'],
    `each heading is a board-head, without its marks: ${fold.innerHTML}`);
  assert.deepEqual(Array.from(text.querySelectorAll('li')).map((e) => e.textContent), ['first point', 'second point', 'D1 holds'], `each list item is an li: ${fold.innerHTML}`);
  assert.equal(text.querySelector('.board-head code')?.textContent, 'lock', 'a code span in a heading is a code element');
  assert.equal(text.querySelector('li strong')?.textContent, 'point', 'bold in a list item is a strong element');
  assert.equal(text.querySelector('pre code')?.textContent, 'run --now', 'the ``` block is a pre');
  assert.ok(!text.textContent.includes('#'), `no heading marks are left: ${text.textContent}`);
});

// Bug this guards (#2580): the body is the card's own words; drawn as HTML, its markup would become elements.
test('Landed today: Card text shows markup in the body as typed', () => {
  const w = landedPage();
  deliver(w, withCard({ body: 'Keep <b>x</b> here.' }));
  const fold = rowOf(w).querySelector('details.row-body');
  assert.equal(fold.querySelector('b'), null, `no b element is drawn from body "Keep <b>x</b> here.": ${fold.innerHTML}`);
  assert.equal(fold.querySelector('.tests-md').textContent, 'Keep <b>x</b> here.', 'the markup shows as typed');
});

// Bug this guards (#2580): a blank body drawn through the formatter left an empty fold, not the words no text.
test('Landed today: Card text of a blank body says no text', () => {
  const w = landedPage();
  deliver(w, withCard({ body: '  \n' }));
  const fold = rowOf(w).querySelector('details.row-body');
  assert.equal(fold.querySelector('.row-body-text')?.textContent, 'no text', `body "  \\n" keeps the words no text: ${fold.innerHTML}`);
});

// Bug this guards: a card whose record was dropped (tcput() drops the records of cards on main) comes with no body,
// and its row drew no Card text fold at all, not one that says no text.
test('Landed today: Card text of a card with no body says no text', () => {
  const w = landedPage();
  const d = withCard({});
  delete d.panels.landed.data.cards[0].body;
  deliver(w, d);
  const fold = rowOf(w).querySelector('details.row-body');
  assert.ok(fold, `a card with no body key still has its Card text fold: ${rowOf(w).innerHTML}`);
  assert.equal(fold.querySelector('.row-body-text')?.textContent, 'no text', `a card with no body says no text: ${fold.innerHTML}`);
});

// Bug this guards: a heading's text and code spans were each a flex item of .board-head (a space-between flex row), so
// "### F1 the `lock` is held" was spread across the line, and the heading's uppercase showed `lock` as LOCK.
test('Landed today: a Card text heading with a code span stays one run of words, the code in its own case', () => {
  const body = '### F1 the `lock` is held';
  const w = landedPage();
  deliver(w, withCard({ body }));
  const head = rowOf(w).querySelector('details.row-body .tests-md .board-head');
  assert.equal(head.children.length, 1, `heading of body ${JSON.stringify(body)} has one flex item: ${head.innerHTML}`);
  assert.equal(head.childNodes.length, 1, `heading of body ${JSON.stringify(body)} has no loose text node: ${head.innerHTML}`);
  assert.equal(head.firstChild.textContent, 'F1 the lock is held', `the one item holds the whole heading: ${head.innerHTML}`);
  // A stylesheet rule: jsdom lays nothing out and does not apply text-transform, so the rule itself is read.
  assert.equal(cssRule('.tests-md .board-head code')['text-transform'], 'none', 'code in a Card text heading keeps its case');
});

// --- The seats the rule Pick settings (#763) gave a card, on Landed Today and On the Belt ---

// Bugs this guards (#1047, #1086): a card did not show the seats the Judge gave it, the Judge's reason for each, or
// that a limit of the pack moved a seat; a failed pick looked like a pick; the card's seats line showed the project's
// builder at medium beside the Judge's pick at high, so the reader could not tell which seats the card runs on; a pick
// the card does not run on (Shadow, a trial) was shown as its seats; the Judge's reasons and clamps went missing on a
// card that does not run on the Judge's seats, and a clamp with no model was dropped; a builder the owner cleared
// after the card started still showed as "this card"; a Shadow card said it does not run on the seat shown above it.
const RUN = { builder: { model: 'claude-opus-5-5', effort: 'high', by: 'judge' }, reviewer: { model: 'gpt-6.1-sol', effort: 'low', by: 'judge' },
  judge: { model: 'claude-sonnet-5-5', effort: 'medium', by: 'judge' } };
const PICKED = {
  builder: { model: 'claude-opus-5-5', effort: 'high', why: 'A wide change.', asked: { model: 'claude-opus-5-5', effort: 'high' } },
  reviewer: { model: 'gpt-6.1-sol', effort: 'low', why: 'One file to read.', asked: { model: 'gpt-6.1-sol', effort: 'low' } },
  judge: { model: 'claude-sonnet-5-5', effort: 'medium', why: 'Few findings expected.', asked: { model: 'claude-sonnet-5-5', effort: 'low' },
    clamp: 'low is not one of the efforts the judge may take on claude-sonnet-5-5 (medium, high): claude-sonnet-5-5 at medium' },
  model: 'claude-opus-5-5', mode: 'on', run: RUN };
const NOTRUN = { builder: null, reviewer: null, judge: null };
const parts = (row) => Array.from(row.querySelector('.board-seat-line').children, (c) => c.textContent);
test("Board: a card shows the seats it runs on, a row each, and the Judge's reason for each in its own callout", () => {
  const w = landedPage();
  const d = full(), b = d.panels.board.data;
  b.modelSettings.builder.effort = 'medium';  // the project's builder at medium; the Judge's pick builds at high
  b.review[0].seats = PICKED;
  b.landed = [
    { repo: 'sample', card: 'c5-8', issue: 8, title: 'Failed pick', url: null, step: 'landed', usd: 1, reviews: 1, seats: { failed: 'the judge timed out', mode: 'on', run: NOTRUN } },
    { repo: 'sample', card: 'c5-9', issue: 9, title: 'Not picked', url: null, step: 'landed', usd: 1, reviews: 1, seats: null },
    { repo: 'sample', card: 'c5-10', issue: 10, title: 'Shadow pick', url: null, step: 'landed', usd: 1, reviews: 1, seats: { ...PICKED, mode: 'shadow', run: NOTRUN } },
    { repo: 'sample', card: 'c5-11', issue: 11, title: 'Trial', url: null, step: 'landed', usd: 1, reviews: 1,
      seats: { ...PICKED, reviewer: { why: 'r', asked: { model: null, effort: null }, clamp: "the pack allows the reviewer no model, so the project's reviewer stands" },
        run: { builder: { model: 'claude-sonnet-5-5', effort: 'high', by: 'trial' }, reviewer: null, judge: null } } },
    { repo: 'sample', card: 'c5-81', issue: 81, title: 'Shadow, same reviewer', url: null, step: 'landed', usd: 1, reviews: 1,
      seats: { ...PICKED, reviewer: { ...PICKED.reviewer, effort: 'medium' }, mode: 'shadow', run: NOTRUN } },
  ];
  // The pick recorded a builder the owner set; the control record has none for issue 82 now (cleared).
  b.review.push({ ...b.review[0], card: 'c3-82', issue: 82, title: 'Builder cleared',
    seats: { ...PICKED, run: { ...NOTRUN, builder: { model: 'claude-sonnet-5-5', effort: 'low', by: 'card' } } } });
  // The Board has no Review or Landed today column: these cards' rows are On the belt's and Landed today's, which
  // show the seats the Board part records for each (the snapshot's seats on belt and landed cards).
  const belt = d.panels.belt.data.cards, on = belt.find((x) => x.card === 'c3-63'), done = d.panels.landed.data.cards;
  belt.push({ ...on, card: 'c3-82', issue: 82, title: 'Builder cleared' });
  const base = done[0];
  done.splice(0, done.length, ...b.landed.map((x) => ({ ...base, ...x })));
  deliver(w, d);
  // A landed card's row on Landed Today; a card in review shows its seats in its Card Inspector (Seats), opened by
  // Inspect on its On the Belt row.
  const card = (col, n) => {
    const x = (col === 'review' ? b.review : b.landed).find((y) => y.issue === n);
    if (col !== 'review') return shown(w, 'landed').querySelector(`li[data-key="sample/${x.card}"]`);
    shown(w, 'belt').querySelector(`li[data-key="sample:${x.card}"] [data-act="inspect"]`).click();
    $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
    return $(w, '#card-inspect .insp-body');
  };
  const c = card('review', 63), row = (k) => c.querySelector(`.board-seat[data-seat="${k}"]`);
  assert.deepEqual(parts(row('builder')), ['Builder', 'claude-opus-5-5 · high', "Judge's pick"]);
  assert.deepEqual(Array.from(c.querySelectorAll('[data-seat="builder"]'), (x) => x.textContent).filter((t) => /medium/.test(t)), [],
    "the project's builder at medium is nowhere on the card");
  assert.equal(c.querySelectorAll('.board-seats-line').length, 1, 'one list of seats on the card');
  assert.deepEqual(parts(row('reviewer')), ['Reviewer', 'gpt-6.1-sol · low', "Judge's pick"]);
  const why = (k) => Array.from(row(k).querySelectorAll('.why-block'), (x) => [x.dataset.by, x.querySelector('.why-label').textContent,
    Array.from(x.querySelectorAll('.why-line'), (l) => l.textContent)]);
  assert.deepEqual(why('builder'), [['judge', 'Why the Judge chose it', ['A wide change.']]]);
  assert.deepEqual(why('reviewer'), [['judge', 'Why the Judge chose it', ['One file to read.']]], 'a seat no limit moved says nothing of a clamp');
  assert.deepEqual(why('judge'), [['judge', 'Why the Judge chose it', ['Few findings expected.',
    'Clamped: low is not one of the efforts the judge may take on claude-sonnet-5-5 (medium, high): claude-sonnet-5-5 at medium']]]);
  assert.ok(act(c, 'seats') && act(c, 'seats-pick'), 'Settings and Pick for me stay');
  // A failed pick: the card runs on the project's seats, and the callout says why.
  assert.deepEqual(Array.from(card('landed', 8).querySelectorAll('.board-seat'), (r) => parts(r)[2]), ["project's", "project's", "project's"]);
  assert.match(card('landed', 8).querySelector('.why-block').textContent, /Why the card runs on the project's seats.*The Judge's pick failed: the judge timed out/);
  assert.equal(act(card('landed', 8), 'seats'), null, 'a landed card shows its seats with no buttons');
  assert.equal(card('landed', 9).querySelector('.board-seats'), null, 'a landed card the rule did not pick shows no seats');
  const shadow = card('landed', 10);
  assert.deepEqual(Array.from(shadow.querySelectorAll('.board-seat'), (r) => parts(r)[2]), ["project's", "project's", "project's"], 'a Shadow pick is not the seats the card runs on');
  const seatLines = (el, k) => Array.from(el.querySelectorAll(`.board-seat[data-seat="${k}"] .why-block .why-line`), (l) => l.textContent);
  assert.deepEqual(seatLines(shadow, 'builder'), ['The Judge chose claude-opus-5-5 · high; the card does not run on it, as the rule Auto-pick models by card group is in Shadow.', 'A wide change.'],
    "a Shadow card keeps the Judge's reason, and says the card does not run on its seat");
  assert.deepEqual(seatLines(shadow, 'judge').slice(-1), ['Clamped: low is not one of the efforts the judge may take on claude-sonnet-5-5 (medium, high): claude-sonnet-5-5 at medium']);
  const trial = card('landed', 11);
  assert.deepEqual(Array.from(trial.querySelectorAll('.board-seat'), (r) => parts(r).slice(1)),
    [['claude-sonnet-5-5 · high', 'trial'], ['gpt-6.1-sol · medium', "project's"], ['claude-opus-5-5 · medium', "project's"]], 'a trial runs on the challenger and the project\'s reviewer and judge');
  assert.deepEqual(seatLines(trial, 'builder'), ['The Judge chose claude-opus-5-5 · high; the card does not run on it.', 'A wide change.']);
  assert.deepEqual(seatLines(trial, 'reviewer'), ['r', "Clamped: the pack allows the reviewer no model, so the project's reviewer stands"], 'a clamp with no model shows');
  assert.deepEqual(seatLines(card('landed', 81), 'reviewer'), ['One file to read.'], 'the Judge chose the seat the card runs on: no line says it does not');
  assert.deepEqual(parts(card('review', 82).querySelector('.board-seat[data-seat="builder"]')).slice(1), ['claude-opus-5-5 · medium', "project's"],
    "a builder the owner cleared runs on the project's");
});
