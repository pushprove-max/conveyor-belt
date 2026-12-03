// SPDX-License-Identifier: Apache-2.0
// Needs you's cards whose build session asked the owner a decision (panels/needs.js, parts/needs-ask.js): the question
// and one button for each option, each sent as POST /control decide <card> <option number> --asked <time>, as
// `conveyor.sh decide` takes it. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, next, settle, full, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const CARD = 'c20261201T010000-sample-14';
const ASK = { repo: 'sample', card: CARD, issue: 14, name: null, title: 'Export page', question: 'Which format does the `export` button write?',
  options: ['CSV', 'JSON lines', 'Both, `CSV` first'], since: iso(T0 - 300000) };
const withAsks = (asks) => { const d = full(); d.panels.needs.data.cards.asks = asks; return d; };
const rows = (w) => Array.from(panel(w, 'needs').querySelectorAll('section[data-group="asks"] li[data-key]'));

// Bug it catches: a card that waited on its decision showed nowhere on Needs you, so its builder slot stayed taken until
// the owner found it in `conveyor.sh foreman status`, and the owner could answer only on the command line.
test('Needs you: a card that asks shows its question with one button per option, and a button answers it', async () => {
  const w = boot({ list: ['needs'] });
  deliver(w, withAsks([ASK]));
  const [row] = rows(w);
  assert.ok(row, 'the asking card has a row in its group');
  assert.equal(row.querySelector('.why-block .why-text').textContent, 'Which format does the export button write?', 'the question shows whole');
  assert.equal(row.querySelector('.why-block code').textContent, 'export', 'its text in backticks is a code span, not backticks');
  const buttons = Array.from(row.querySelectorAll('.answer button'));
  assert.deepEqual(buttons.map((b) => [b.dataset.option, b.textContent]), [['1', 'CSV'], ['2', 'JSON lines'], ['3', 'Both, CSV first']], 'one button per option, in order');
  // Bug: an option button collapsed its spaces (.btn's white-space: normal), so two options that differ only in them
  // looked the same; .btn-option keeps them (its rule: dashboard-view.cards-answers.test.mjs).
  assert.ok(buttons.every((b) => b.classList.contains('btn-option')), 'each option button keeps its spaces (.btn-option)');
  buttons[1].click();
  await settle();
  // Bug it catches too (--asked): a button of a question the card no longer asked answered the card's next question.
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'decide', args: [CARD, '2', '--asked', ASK.since], repo: 'sample' } }],
    'the option is sent by its number, with the time of the question it answers');
  assert.ok(row.classList.contains('is-pending') && buttons.every((b) => b.disabled), 'the row is greyed and no option can be sent again');
  buttons[0].click();
  await settle();
  assert.deepEqual(w.posts, [], 'a second option is not sent');
  // The snapshot after the answer: the card no longer asks (needsYou.asks leaves it out), so it leaves Needs you.
  next(w, withAsks([]));
  assert.deepEqual(rows(w), [], 'the answered card left Needs you');
});

// Bug it catches: the head's Needs you tile and the Overview tab's count read only the waiting and blocked cards, so with
// one asking card and nothing else the tile said a green 0 and the tab had no count over a question in Needs you.
test('Needs you: an asking card counts on the head tile and the Overview tab', () => {
  // One page for each snapshot: the tab's count holds the other panels' counts too, so the ask's is the difference.
  const page = (asks) => {
    const d = withAsks(asks), w = boot();
    Object.assign(d.panels.needs.data.cards, { waiting: [], blocked: [], opened: [] });
    deliver(w, d);
    const n = (w.document.querySelector('#tabs [data-tab="overview"] .tab-count')?.textContent || '').replace(/\D/g, '');
    return { tile: w.document.querySelector('#stats .stat[data-stat="needs"] .stat-value').textContent, tab: Number(n || 0) };
  };
  const none = page([]), one = page([ASK]);
  assert.equal(none.tile, '0', 'cards {waiting: [], blocked: [], asks: []}: the tile says 0');
  assert.equal(one.tile, '1', `cards {waiting: [], blocked: [], asks: [${CARD}]}: the tile counts the asking card`);
  assert.equal(one.tab, none.tab + 1, `cards {waiting: [], blocked: [], asks: [${CARD}]}: the Overview tab counts the asking card`);
});

// Bug it catches: an entry the page cannot answer (one option, five, an option that is no text, no card id, no asking time) drew
// buttons that sent a number `conveyor.sh decide` refuses; and a refused answer left the buttons disabled for good.
test('Needs you: an ask of another shape is left out, and a refused answer gives the buttons back', async () => {
  const w = boot({ list: ['needs'] });
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: card has an answer to its decision already') };
  deliver(w, withAsks([{ ...ASK, card: 'c20261201T010000-sample-15', options: ['Only one'] }, { ...ASK, card: 'c20261201T010000-sample-16', options: ['a', 'b', 'c', 'd', 'e'] },
    { ...ASK, card: 'c20261201T010000-sample-17', options: ['a', 3] }, { ...ASK, card: null }, { ...ASK, card: 'c20261201T010000-sample-18', since: null }, ASK]));
  const shown = rows(w);
  assert.deepEqual(shown.map((li) => li.dataset.key.includes(CARD)), [true], 'only the ask of a card id, its asking time and 2 to 4 text options is shown');
  const b = shown[0].querySelector('.answer button[data-option="1"]');
  b.click();
  await settle();
  assert.equal(w.posts.length, 1, 'the option was sent');
  assert.ok(!b.disabled && !shown[0].classList.contains('is-pending'), 'the buttons come back after a refusal');
  assert.match(shown[0].querySelector('.answer-note').textContent, /^Not done: conveyor: card has an answer to its decision already$/, 'the host\'s answer shows');
});
