// SPDX-License-Identifier: Apache-2.0
// A card row's reviews on Control Tower v2's Landed today (parts/belt-reviews.js row(), parts()) in jsdom: each review one row
// of parts (the state chip, a mark a severity count, the red "came back" chip and the judge chips, a 0 left out), a
// press on a judge chip that opens that kind's findings under the row, and "Fix loop ended" under each review that
// ended a fix loop. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, panel, counts, cases, css } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
async function settled() { for (let i = 0; i < 6; i += 1) await settle(); }
const ACC = '[P1] lib/a.sh:3 The guard skips an empty list.';
const DEC = '[P2] lib/c.sh:1 A slow loop.';
const ACC2 = '[P2] lib/e.sh:5 The lock is held.';
// GET reviews for c3-63: rounds 1 and 2 with kept findings; round 3 is in the snapshot but not here (not kept).
const REVIEWS = [
  { round: 1, time: '2026-01-01T00:01:00Z', findings: [{ text: ACC, sort: 'accepted', reason: 'a real gap' }, { text: DEC, sort: 'declined', reason: 'not this change' }, { text: '[P3] lib/f.sh:2 A stale cache.', sort: 'selfheals', reason: 'it heals' }] },
  { round: 2, time: '2026-01-01T00:02:00Z', findings: [{ text: ACC2, sort: 'accepted', reason: 'the lock leaks' }] }];
// Landed today's c5-7 with four finished reviews: 1 with every judge count and a finding that came back, 2 and 3 each
// ending a fix loop (the loop stopped and started again), 3 with no kept findings, 4 the judge did not read. (A card on
// the belt shows its reviews in its Card Inspector, not on its row: dashboard-view.ct2-belt-row.test.mjs.)
function page() {
  const d = full(), c = d.panels.landed.data.cards[0];
  c.reviews = 4;
  c.rounds = [
    { round: 1, verdict: 'NO-GO', counts: counts(0, 1, 3, 1), judge: { ran: true, accepted: 1, declined: 1, outside: 1, selfheals: 1 }, survived: [{ id: 'E1', rounds: 1 }] },
    { round: 2, verdict: 'NO-GO', counts: counts(0, 0, 1, 0), judge: { ran: true, accepted: 1, declined: 0, outside: 0, selfheals: 0 }, loopEnd: { stop: 'repeat', own: 2 } },
    { round: 3, verdict: 'NO-GO', counts: counts(0, 1, 0, 0), judge: { ran: true, accepted: 1, declined: 0 }, loopEnd: { stop: 'max-reviews', own: 3, rounds: 1 } },
    { round: 4, verdict: 'GO', counts: counts(0, 0, 0, 0), judge: { ran: false, why: 'the review had no finding' } }];
  const w = v2({ query: '?tab=overview&view=landed' });
  w.reviewsReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c5-7', reviews: REVIEWS }) };
  deliver(w, d);
  return w;
}
const rows = (w) => Array.from(panel(w, 'landed').querySelectorAll('.rows > li .reviews > li.review'));
const parts = (w, i) => rows(w)[i].querySelector('summary > .review-parts');
const chip = (w, i, sort) => parts(w, i).querySelector(`.review-judge > [data-sort="${sort}"]`);
const lists = (w, i) => rows(w)[i].querySelectorAll('.insp-judge-list');
const claims = (w, i) => Array.from(lists(w, i)[0].querySelectorAll('.insp-judge-item .finding-claim'), (n) => n.textContent.trim());

// Bug it catches: a card row's review drawn as the old sentence ("1 P1, 3 P2", "judge: 1 accepted, ..." as text), a
// severity count left as text and not a mark, the finding that came back as plain text, or a judge chip with 0 drawn.
test('a card row draws each review as the state chip, a mark a count, the came-back chip and the judge chips, no 0 chip and no sentence', () => {
  const w = page();
  const p = parts(w, 0);
  assert.equal(p.firstElementChild.textContent, 'Review 1: changes asked');
  assert.ok(p.firstElementChild.classList.contains('chip-warn'), 'the state chip takes the verdict tone');
  assert.deepEqual(Array.from(p.querySelectorAll(':scope > .insp-sev'), (m) => [m.textContent, m.dataset.level]), [['1 P1', 'P1'], ['3 P2', 'P2'], ['1 P3', 'P3']]);
  const back = p.querySelector(':scope > .survived');
  assert.deepEqual([back.textContent, back.classList.contains('chip-bad')], ['E1 came back after 1 fix round', true]);
  assert.deepEqual(Array.from(p.querySelectorAll('.review-judge > *'), (b) => [b.tagName, b.textContent]),
    [['BUTTON', 'Accepted 1'], ['BUTTON', 'Declined 1'], ['BUTTON', 'Outside 1'], ['BUTTON', 'Self-heals 1']]);
  assert.deepEqual(Array.from(parts(w, 1).querySelectorAll('.review-judge > *'), (b) => b.textContent), ['Accepted 1'], 'a judge chip with 0 is not drawn');
  assert.equal(parts(w, 3).querySelector('.review-judge'), null, 'a review the judge did not read has no judge chips');
  const row = rows(w)[0].parentNode;
  assert.equal(row.querySelector('.judged'), null, 'no "judge: ..." line');
  assert.doesNotMatch(row.textContent, /judge: \d|, \d P\d/, 'no sentence');
  rows(w).forEach((li, i) => assert.ok(Array.from(parts(w, i).childNodes).every((n) => n.nodeType === 1), `review ${i + 1}: every part is an element, no bare text`));
});

// Bug it catches: a judge chip on a card row that opens nothing, opens the fold in place of its list, opens the
// wrong kind, leaves two lists open on one review, touches another review's list, or waits for ever on a review whose
// findings are not kept.
test('a press on a judge chip of a card row opens that kind\'s findings under the row, one list a review; no kept findings says so', async () => {
  const w = page();
  const fold = rows(w)[0].querySelector('details.review-fold');
  chip(w, 1, 'accepted').click();
  chip(w, 0, 'accepted').click();
  await settled();
  assert.equal(fold.open, false, 'the press opens the list, not the fold');
  assert.equal(chip(w, 0, 'accepted').getAttribute('aria-expanded'), 'true');
  assert.equal(lists(w, 0)[0].parentNode.previousElementSibling, fold, 'the list is under the row');
  assert.deepEqual(claims(w, 0), ['The guard skips an empty list.']);
  chip(w, 0, 'declined').click();
  assert.equal(lists(w, 0).length, 1, 'one list open on the review');
  assert.equal(lists(w, 0)[0].querySelector('.insp-judge-head').textContent, 'Declined: not sent to the fix session');
  assert.deepEqual(claims(w, 0), ['A slow loop.']);
  assert.deepEqual(claims(w, 1), ['The lock is held.'], "review 2 keeps its own list");
  chip(w, 0, 'declined').click();
  assert.equal(lists(w, 0).length, 0, 'a second press closes it');
  chip(w, 2, 'accepted').click();
  await settled();
  assert.equal(lists(w, 2)[0].querySelector('.board-from').textContent, 'The findings of this review are not kept.');
});

// Bug it catches: a new review that redraws a card row's open judge list (first as "Reading the findings…") and so
// takes the keyboard off the link focused in it.
test('a new review keeps the focus on a link in a card row\'s open judge list', async () => {
  const w = page();
  chip(w, 0, 'selfheals').click();
  await settled();
  const go = () => lists(w, 0)[0].querySelector('a.insp-judge-go');
  go().focus();
  const d = full();
  const was = w.DASH.panels.landed.data.cards[0];
  Object.assign(d.panels.landed.data.cards[0], { reviews: 5, rounds: [...was.rounds, { round: 5, verdict: 'GO', counts: counts(0, 0, 0, 0), judge: { ran: false } }] });
  next(w, d);
  await settled();
  assert.equal(rows(w).length, 5, 'the new review is drawn');
  assert.ok(go(), 'the list is still open');
  assert.equal(w.document.activeElement, go(), 'the focus stays on the link');
});

// Bug it catches: a long review row whose parts leave the arrow's line and take a larger text size than a short row's
// (the parts box with a content width wraps under the arrow), or the card's cost in the meta row not in the cost colour.
// jsdom has no layout and no cascade, so the look is read from ct-shell.css's rules.
test('ct-shell.css: a review row keeps the arrow on its line and one text size; the card\'s cost takes the cost colour', () => {
  const esc = (s) => s.replace(/[.>]/g, '\\$&');
  const rule = (sel) => (new RegExp(`(?:^|\\} )${esc(sel)} \\{([^}]*)\\}`, 'm').exec(css) || [])[1] || '';
  assert.match(rule('.review-parts'), /flex: 1 1 0;/, 'the parts box takes no content width, so it never wraps off the arrow');
  assert.match(rule('.review-parts'), /min-width: 0;/);
  assert.match(rule('.review > .review-fold > summary'), /align-items: baseline/, 'the arrow on the first line of a row that wraps, not centred on it');
  assert.match(rule('.review-parts'), /font-size: var\(--fs-xs\)/, 'one text size, the chips\' own');
  assert.match(rule('.review-judge'), /margin-left: auto/, 'the judge chips at the row\'s right');
  // Bug it catches: on a phone a short review's judge chips stay beside it on the same line, not under the row.
  assert.match(css, /@media \(max-width: 700px\) \{ \.review-judge \{ flex-basis: 100%; margin-left: 0; \} \}/, 'on a phone the judge chips take a line of their own');
  assert.match(rule('.row-meta > .live-cost'), /color: var\(--warn\)/);
  assert.match(rule('.btn-cost'), /color: var\(--warn\)/, 'the cost colour the Board uses');
});

// Bug it catches: "Fix loop ended" drawn on one review only when a card's loop stopped and started again, put into the
// review's row as one more part (so the row is a sentence again), or with its reason changed.
test('each of two reviews that ended a fix loop shows "Fix loop ended" with its own reason under its row', () => {
  const w = page();
  const end = (i) => { const p = rows(w)[i].querySelector(':scope > .loop-end'); return p && p.textContent; };
  assert.deepEqual(rows(w).map((_, i) => end(i)), [null, 'Fix loop ended: a fixed finding came back, all findings P2 or P3 (2 reviews)',
    'Fix loop ended: review limit reached (4 reviews, 1 from earlier cards)', null]);
  assert.equal(rows(w)[1].querySelector('summary .loop-end'), null, 'not a part of the row');
});
