// SPDX-License-Identifier: Apache-2.0
// Landed today's reviews on Control Tower v2 (panels/landed.js, with parts/belt-reviews.js row()) in jsdom: each review
// of a landed card one row of the same parts as a card row On the belt (the state chip, a mark a severity count, the
// red "came back" chip and the judge chips, a 0 left out), a press on a judge chip that opens that kind's findings under
// the row, "Fix loop ended" under its review, each project's totals as three chips, and the follow-up chip as a link.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, settle, full, panel, counts, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
async function settled() { for (let i = 0; i < 6; i += 1) await settle(); }
// GET reviews for c5-7: round 1's kept findings, one accepted and one declined.
const REVIEWS = [{ round: 1, time: '2026-11-09T10:01:00Z', findings: [
  { text: '[P1] lib/a.sh:3 The guard skips an empty list.', sort: 'accepted', reason: 'a real gap' },
  { text: '[P2] lib/c.sh:1 A slow loop.', sort: 'declined', reason: 'not this change' }] }];
// c5-7 (sample, one follow-up, #31) landed on a NO-GO after two reviews: 1 with a 0 judge count and a finding that came
// back, 2 that ended the fix loop; c6-8 has one review the judge read. Their project's totals: 3 accepted, 1 declined.
function page() {
  const d = full(), [c, other] = d.panels.landed.data.cards;
  Object.assign(c, { fixes: 1, rounds: [
    { round: 1, verdict: 'NO-GO', counts: counts(0, 1, 1, 0), judge: { ran: true, accepted: 1, declined: 1, outside: 0, selfheals: 0 }, survived: [{ id: 'E1', rounds: 1 }] },
    { round: 2, verdict: 'NO-GO', counts: counts(0, 0, 1, 0), judge: { ran: true, accepted: 1, declined: 0 }, loopEnd: { stop: 'repeat', own: 2 } }] });
  Object.assign(other, { fixes: 0, rounds: [{ round: 1, verdict: 'GO', counts: counts(0, 0, 0, 0), judge: { ran: true, accepted: 1, declined: 0 } }] });
  const w = v2({ query: '?tab=overview&view=landed' });
  w.reviewsReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c5-7', reviews: REVIEWS }) };
  deliver(w, d);
  return w;
}
const card = (w) => panel(w, 'landed').querySelector('li[data-key="sample/c5-7"]');
const rows = (w) => Array.from(card(w).querySelectorAll(':scope > .reviews > li.review'));
const parts = (w, i) => rows(w)[i].querySelector('summary > .review-parts');

// Bug it catches: Landed drawing a review as its own sentence ("Review 1: changes asked, 1 P1, 1 P2, E1 came back ...",
// "judge: 1 accepted, 1 declined" as text) in place of the shared review parts, or drawing a judge chip with 0.
test('Landed draws each review as one row of the shared parts: the state chip, a mark a count, the came-back chip, the judge chips with no 0', () => {
  const w = page();
  assert.equal(rows(w).length, 2, 'one row a review');
  const p = parts(w, 0);
  assert.equal(p.firstElementChild.textContent, 'Review 1: changes asked');
  assert.ok(p.firstElementChild.classList.contains('chip-warn'), 'the state chip takes the verdict tone');
  assert.deepEqual(Array.from(p.querySelectorAll(':scope > .insp-sev'), (m) => [m.textContent, m.dataset.level]), [['1 P1', 'P1'], ['1 P2', 'P2']]);
  const back = p.querySelector(':scope > .survived');
  assert.deepEqual([back.textContent, back.classList.contains('chip-bad')], ['E1 came back after 1 fix round', true]);
  assert.deepEqual(Array.from(p.querySelectorAll('.review-judge > *'), (b) => [b.tagName, b.textContent]), [['BUTTON', 'Accepted 1'], ['BUTTON', 'Declined 1']],
    'a judge chip with 0 (Outside, Self-heals) is not drawn');
  const box = card(w).querySelector(':scope > .reviews');
  assert.equal(box.querySelector('.judged'), null, 'no "judge: ..." line');
  assert.doesNotMatch(box.textContent, /judge: \d|, \d P\d/, 'no sentence');
  assert.equal(rows(w)[1].querySelector(':scope > .loop-end').textContent, 'Fix loop ended: a fixed finding came back, all findings P2 or P3 (2 reviews)',
    'the review that ended the fix loop says so on a line under its row');
});

// Bug it catches: a Landed judge chip that opens nothing, opens the fold in place of its list, or puts the list
// somewhere other than under its own review's row.
test("a press on a Landed review's judge chip opens that kind's findings under the row", async () => {
  const w = page();
  const chip = (sort) => parts(w, 0).querySelector(`.review-judge > [data-sort="${sort}"]`);
  chip('declined').click();
  await settled();
  const lists = rows(w)[0].querySelectorAll('.insp-judge-list');
  assert.equal(lists.length, 1);
  assert.equal(rows(w)[0].querySelector('details.review-fold').open, false, 'the press opens the list, not the fold');
  assert.equal(chip('declined').getAttribute('aria-expanded'), 'true');
  assert.equal(lists[0].parentNode.previousElementSibling, rows(w)[0].querySelector('details.review-fold'), 'the list is under the row');
  assert.deepEqual(Array.from(lists[0].querySelectorAll('.insp-judge-item .finding-claim'), (n) => n.textContent.trim()), ['A slow loop.']);
  assert.equal(rows(w)[1].querySelectorAll('.insp-judge-list').length, 0, 'review 2 opens nothing');
});

// Bug it catches: each project's totals left as one sentence (", 3 findings accepted, 1 declined, 1 fix round"), a
// chip with the wrong count, or "1 became a follow-up" as text with no way to the follow-up.
test("Landed draws each project's totals as three chips with their counts, and one follow-up as a chip that links to it", () => {
  const w = page();
  const line = panel(w, 'landed').querySelector('.day-totals > p');
  assert.deepEqual(Array.from(line.querySelectorAll(':scope > .chip'), (c) => c.textContent), ['3 findings accepted', '1 declined', '1 fix round']);
  assert.doesNotMatch(line.textContent, /, \d+ findings? accepted/, 'no sentence');
  const up = card(w).querySelector('a.chip.follow-chip');
  assert.equal(up.textContent, '1 became a follow-up');
  assert.equal(up.href, 'https://github.com/example/sample-project/issues/31');
});
