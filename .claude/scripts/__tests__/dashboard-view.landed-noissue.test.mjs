// SPDX-License-Identifier: Apache-2.0
// Landed today's record of a card with no GitHub issue (#1346): its text, and File on GitHub, which sends
// card-issue (`conveyor.sh cardissue <card id>`: an issue filed with the card's title and body), then its link once
// filed. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, full, panel, act, iso, T0, cases, TA } from './dashboard-view.helpers.mjs';
// Each case opens Landed today, which starts collapsed: a collapsed panel is not drawn (app-feed.js, draw()).

const test = cases(import.meta.url);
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
  const w = boot({ tab: 'overview', open: ['landed'] });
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
  const w = boot({ tab: 'overview', open: ['landed'] });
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
  const w = boot({ tab: 'overview', open: ['landed'] });
  deliver(w, withCard({ step: 'closed', sha: null }));
  const row = rowOf(w);
  assert.ok(row && /Already fixed/.test(row.textContent), 'the closed card has its row, marked Already fixed');
  assert.equal(row.querySelector('.row-body .tests-md').textContent, 'Make it cheaper.', 'its record keeps its text');
  assert.equal(act(row, 'card-issue'), null, `the closed card offers no File on GitHub: ${row.innerHTML}`);
});

// Bug this guards: a split part shut as done on main (`shut <card> --done`: step landed, sha '', pushed null) offered
// File on GitHub, which `cardissue` always refuses as it landed no commit, and said Landed and pushed with nothing pushed.
test('Landed today: a split part shut as done on main shows Already on main and offers no File on GitHub', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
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
  const w = boot({ tab: 'overview', open: ['landed'] });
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
  const w = boot({ tab: 'overview', open: ['landed'] });
  deliver(w, withCard({ body: 'Keep <b>x</b> here.' }));
  const fold = rowOf(w).querySelector('details.row-body');
  assert.equal(fold.querySelector('b'), null, `no b element is drawn from body "Keep <b>x</b> here.": ${fold.innerHTML}`);
  assert.equal(fold.querySelector('.tests-md').textContent, 'Keep <b>x</b> here.', 'the markup shows as typed');
});

// Bug this guards (#2580): a blank body drawn through the formatter left an empty fold, not the words no text.
test('Landed today: Card text of a blank body says no text', () => {
  const w = boot({ tab: 'overview', open: ['landed'] });
  deliver(w, withCard({ body: '  \n' }));
  const fold = rowOf(w).querySelector('details.row-body');
  assert.equal(fold.querySelector('.row-body-text')?.textContent, 'no text', `body "  \\n" keeps the words no text: ${fold.innerHTML}`);
});
