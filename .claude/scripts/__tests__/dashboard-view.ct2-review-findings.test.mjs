// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page in jsdom: a card's finished review line, at Live Floor > On the Belt and Landed Today, opens
// to that review's findings (parts/belt-reviews.js), read from GET reviews (`conveyor.sh history reviews <card>`) when
// it is opened: each finding a Done-when item's block with its head and its Reviewer, Judge and Fix rows. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, panel, counts, cases } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Live Floor > Landed Today, the view that shows Landed today (and opens it), and On the Belt, the belt's.
const landedPage = () => v2({ query: '?tab=overview&view=landed' });
const beltPage = () => v2({ query: '?tab=overview&view=active' });
async function settled() { for (let i = 0; i < 6; i += 1) await settle(); }
const reply = (reviews) => ({ ok: true, status: 200, json: () => Promise.resolve({ card: 'c', reviews }) });
// A finding block as drawn: its rule, its head's chips, its claim, its place's link, and each row's label and text
// (its parts, as a chip, a reason block or a sentence, apart by a space).
const blockOf = (li) => ({
  rule: ['dw-ok', 'dw-warn', 'dw-none'].filter((c) => li.classList.contains(c)),
  chips: Array.from(li.querySelectorAll(':scope > .dw-head > .chip'), (c) => c.textContent),
  claim: li.querySelector(':scope > .dw-head > .finding-claim').textContent,
  place: (li.querySelector(':scope > .dw-head > .finding-at a') || {}).href || null,
  rows: Array.from(li.querySelectorAll(':scope > .dw-row'), (r) => [r.querySelector('.dw-label').textContent, Array.from(r.lastElementChild.childNodes, (n) => n.textContent).join(' ').replace(/\s+/g, ' ').trim()]),
});
const open = (w, det) => { det.open = true; det.dispatchEvent(new w.Event('toggle')); };
const A = '[P1] lib/a.sh:3 The guard skips an empty list. It then exits. Proof: The loop reads `$1` unset. At lib/a.sh:3: `for x in $1`';
const B = '[P1] lib/b.sh:9 The lock is never freed. Proof: No trap removes it.';

// Bug it catches: a review line said "2 P1" with no way to read those findings, nor whether the fix of each held.
test('v2 Landed Today: a landed card\'s Review 1 line opens to its two accepted findings, each with its rows and "Fix holds", and "2 of 2 fixes hold"', async () => {
  const w = landedPage();
  const data = full(), card = data.panels.landed.data.cards[0];
  Object.assign(card, { reviews: 2, rounds: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 2, 0, 0), judge: { ran: true, accepted: 2, declined: 0 } }, { round: 2, verdict: 'GO', counts: null }] });
  const ok = (f, id) => ({ id, answer: 'holds', first: { round: 1, line: f } });
  w.reviewsReply = reply([
    { round: 1, time: '2026-11-09T15:00:00Z', verdict: 'NO-GO', findings: [{ text: A, sort: 'accepted', effect: 'harm', reason: 'It loses data.' }, { text: B, sort: 'accepted', effect: 'harm', reason: 'It blocks the next card.' }], answers: [], loopEnd: null },
    { round: 2, time: '2026-11-09T16:00:00Z', verdict: 'GO', findings: [], answers: [ok(A, 'E1'), ok(B, 'E2')], loopEnd: { stop: 'go', own: 2, rounds: 0 } }]);
  deliver(w, data);
  const det = () => panel(w, 'landed').querySelector('li[data-key="sample/c5-7"] details.review-fold');
  assert.equal(det().querySelector('summary').textContent, 'Review 1: changes asked2 P1Accepted 2', 'Review 1 of c5-7 is a fold whose summary is the review row');
  assert.equal(w.reviewsAsks, undefined, 'nothing is read before the line is opened');
  open(w, det());
  assert.equal(det().querySelector('.board-from').textContent, 'Reading the findings…');
  await settled();
  assert.deepEqual(w.reviewsAsks, ['reviews?repo=sample&card=c5-7'], "the card's own reviews are asked for, once");
  const blocks = Array.from(det().querySelectorAll('.board-donewhen-items > li.why-block.dw-item'), blockOf);
  const at = (p) => `https://github.com/example/sample-project/blob/HEAD/${p}`;
  assert.deepEqual(blocks, [
    { rule: ['dw-ok'], chips: ['E1', 'P1', 'Harm'], claim: 'The guard skips an empty list.…', place: `${at('lib/a.sh')}#L3`,
      rows: [['Reviewer', 'ProofThe loop reads $1 unset.Codelib/a.sh:3for x in $1 Reviewed lines'], ['Judge', 'Accepted as harm Why the judge sorted it as harmIt loses data.'],
        ['Fix', '✓ Fix holds Fix round 1 fixed it. Review 2 says the fix holds.']] },
    { rule: ['dw-ok'], chips: ['E2', 'P1', 'Harm'], claim: 'The lock is never freed.', place: `${at('lib/b.sh')}#L9`,
      rows: [['Reviewer', 'ProofNo trap removes it. Reviewed lines'], ['Judge', 'Accepted as harm Why the judge sorted it as harmIt blocks the next card.'],
        ['Fix', '✓ Fix holds Fix round 1 fixed it. Review 2 says the fix holds.']] }], `Review 1 of c5-7 opened, with A and B answered holds by review 2`);
  assert.equal(det().querySelector('summary .review-holds.chip-ok').textContent, '2 of 2 fixes hold');
  // A draw keeps the line open and its findings read; a new review of the card reads them again.
  card.rounds = [...card.rounds, { round: 3, verdict: 'GO', counts: null }];
  next(w, data);
  assert.equal(det().dataset.count, '3', 'the panel drew the card again with its new review (an unchanged part is not drawn: app-feed.js)');
  assert.ok(det().open, 'Review 1 stays open across a draw that changed the card');
  await settled();
  assert.equal(w.reviewsAsks.length, 2, 'a card with a new review is read again');
  assert.equal(det().querySelectorAll('.dw-item').length, 2, 'and the open line shows its findings from that read');
});

// Bug it catches: a finding Review 2 restated from Review 1 (its own answers give it E1) lost what Review 3 said of
// its fix, as the answer names E1's first round, 1; a finding of a review the judge did not sort had no Judge row; and
// an outside finding the card had filed as a follow-up still said "To be filed".
test('v2 Landed Today: Review 2 shows Review 3\'s answer on the E1 it restated, a Judge row for an unsorted finding and the filed follow-up of an outside one', async () => {
  const w = landedPage();
  const data = full(), card = data.panels.landed.data.cards[0];
  const A2 = '[P1] [E1] lib/a.sh:4 The guard still skips an empty list. Proof: The new test gives it `""`.';
  const OUT = '[P2] lib/c.sh:2 The old reader drops a tab. Proof: It splits on spaces.', C = '[P2] lib/d.sh:1 A name reads badly. Proof: It says x.';
  const first = { round: 1, line: A };
  card.track = { ...card.track, records: [...((card.track && card.track.records) || []), { name: 'follow-ups filed', state: 'done', sec: 2, n: 1, outside: [{ finding: OUT, issue: 100101 }] }] };
  Object.assign(card, { reviews: 3, rounds: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }, { round: 2, verdict: 'NO-GO', counts: counts(0, 1, 1, 0) }, { round: 3, verdict: 'GO', counts: counts(0, 0, 1, 0) }] });
  w.reviewsReply = reply([
    { round: 1, time: '2026-11-09T15:00:00Z', verdict: 'NO-GO', findings: [{ text: A, sort: 'accepted', effect: 'harm', reason: 'It loses data.' }], answers: [], loopEnd: null },
    { round: 2, time: '2026-11-09T15:30:00Z', verdict: 'NO-GO', loopEnd: null, answers: [{ id: 'E1', answer: A2, first }],
      findings: [{ text: A2, sort: 'accepted', effect: 'harm', reason: 'It loses data.' }, { text: OUT, sort: 'outside', effect: 'harm', reason: 'Not this change.' }] },
    { round: 3, time: '2026-11-09T16:00:00Z', verdict: 'GO', findings: [{ text: C, sort: null, effect: null, reason: null }], answers: [{ id: 'E1', answer: 'holds', first }], loopEnd: null }]);
  deliver(w, data);
  const dets = () => Array.from(panel(w, 'landed').querySelectorAll('li[data-key="sample/c5-7"] details.review-fold'));
  open(w, dets()[1]);
  open(w, dets()[2]);
  await settled();
  const [again, out] = Array.from(dets()[1].querySelectorAll('.review-findings > li'), blockOf);
  assert.deepEqual([again.rule, again.chips, again.rows[2]], [['dw-ok'], ['P1', 'E1', 'Harm'], ['Fix', '✓ Fix holds Fix round 2 fixed it. Review 3 says the fix holds.']],
    'A2 of review 2, restated as E1, which review 3 answered "EARLIER: E1 holds"');
  assert.equal(dets()[1].querySelector('summary .review-holds').textContent, '1 of 1 fixes hold', 'review 2 counts E1 in its chip');
  assert.equal(out.rows[2][0], 'Fix');
  assert.match(out.rows[2][1], /^The judge found it outside the change\. Filed as a follow-up: #100101$/, 'OUT of review 2, filed by c5-7 as #100101');
  const [unsorted] = Array.from(dets()[2].querySelectorAll('.review-findings > li'), blockOf);
  assert.deepEqual(unsorted.rows.map((r) => r[0]), ['Reviewer', 'Judge', 'Fix'], 'C of review 3, which the judge did not sort, still has its three rows');
  assert.equal(unsorted.rows[1][1], 'No call: the judge did not sort the findings of this review.');
});

// Bug it catches: a fold whose panel the owner took off the page (another destination) while its findings were read
// kept "Reading the findings…" when the owner came back, as the read painted only the folds in the page and an
// unchanged card is not drawn again. On v2 the owner leaves for Rules (another app.js tab: none of Overview's panels is
// in the page there) and comes back by Live Floor > Landed Today.
test('v2 Landed Today: a review line opened, then left for Rules while it is read, shows its findings on return', async () => {
  const w = landedPage();
  const data = full(), card = data.panels.landed.data.cards[0];
  Object.assign(card, { reviews: 1, rounds: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }] });
  let go = null;
  w.reviewsReply = { ok: true, status: 200, json: () => new Promise((r) => { go = () => r({ card: 'c', reviews: [
    { round: 1, time: '2026-11-09T15:00:00Z', verdict: 'NO-GO', findings: [{ text: B, sort: 'accepted', effect: 'harm', reason: 'It blocks.' }], answers: [], loopEnd: null }] }); }) };
  deliver(w, data);
  const det = () => panel(w, 'landed').querySelector('li[data-key="sample/c5-7"] details.review-fold');
  open(w, det());
  await settled();
  assert.equal(det().querySelector('.board-from').textContent, 'Reading the findings…');
  const fold = det();
  $(w, '#nav-rules').click();
  assert.equal(fold.isConnected, false, 'Review 1 of c5-7 is off the page on Rules');
  go();
  await settled();
  $(w, '#nav-live').click();
  $(w, '#subribbon [data-sub="landed"]').click();
  assert.equal(det().querySelector('.board-from'), null, 'no "Reading the findings…" after the read ended');
  assert.equal(det().querySelectorAll('.review-findings > li.dw-item').length, 1, 'B of review 1 shows');
});

// The landed card c5-7 with one review whose fix loop ended on `end` (its loopEnd): A declined, B accepted; its
// Review 1 line opened and read. The two blocks, A first.
async function endedOn(end) {
  const w = landedPage();
  const data = full(), card = data.panels.landed.data.cards[0];
  Object.assign(card, { reviews: 1, rounds: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 2, 0, 0), loopEnd: end, judge: { ran: true, accepted: 1, declined: 1 } }] });
  w.reviewsReply = reply([{ round: 1, time: '2026-11-09T15:00:00Z', verdict: 'NO-GO', answers: [], loopEnd: end,
    findings: [{ text: A, sort: 'declined', effect: null, reason: 'The list is never empty: `main` fills it.' }, { text: B, sort: 'accepted', effect: 'harm', reason: 'It blocks the next card.' }] }]);
  deliver(w, data);
  const det = panel(w, 'landed').querySelector('li[data-key="sample/c5-7"] details.review-fold');
  open(w, det);
  await settled();
  return { det, blocks: Array.from(det.querySelectorAll('.review-findings > li'), blockOf) };
}

// Bug it catches: a declined finding read as one the card fixed, and a finding of the review the fix loop ended on
// read as fixed, with no word of why no fix round came; at the review limit, not the approved sentence.
test('v2 Landed Today: a declined finding is a dw-none block with Declined and no fix; one of the review the loop ended on says Not fixed and why', async () => {
  const { det, blocks: [no, left] } = await endedOn({ stop: 'max-reviews', own: 1, rounds: 2 });
  assert.deepEqual([no.rule, no.chips, no.rows[1], no.rows[2]], [['dw-none'], ['P1', 'Declined'], ['Judge', 'Declined Why the judge declined itThe list is never empty: main fills it.'],
    ['Fix', 'None: the judge declined it.']], 'the declined finding A of c5-7');
  assert.deepEqual([left.rule, left.rows[2]], [['dw-warn'], ['Fix', '⚠ Not fixed No fix round came after this review: the fix loop ended at the review limit.']],
    'the accepted finding B of the review whose loop ended on max-reviews');
  assert.equal(det.querySelector('summary .review-holds'), null, 'no review answered review 1: no "fixes hold" chip');
});

// Bug it catches: a Not fixed row of a loop that ended for another reason than the review limit lost its why, or
// did not use the approved "No fix round came after this review: <why>." form.
test('v2 Landed Today: a finding of a review whose loop ended on new P2 findings says Not fixed with that why after a colon', async () => {
  const { blocks: [, left] } = await endedOn({ stop: 'new-p2', own: 2, rounds: 0 });
  assert.deepEqual(left.rows[2], ['Fix', '⚠ Not fixed No fix round came after this review: only new P2 or P3 findings, sent to follow-ups or lists when the card lands (2 reviews).'],
    'the accepted finding B of the review whose loop ended on new-p2');
});

// Bug it catches: a finding the next review found again read as fixed, and a running card's last review gave no word
// that its findings still wait for a review; a failed read showed nothing.
test('v2 On the Belt, Card Inspector: a restated finding says Came back, the last review of a running card waits, and a failed read says why', async () => {
  const w = beltPage();
  const data = full(), card = data.panels.belt.data.cards[0], OUT = '[P2] lib/c.sh:2 The old reader drops a tab. Proof: It splits on spaces.';
  card.reviews = [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }, { round: 2, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }];
  deliver(w, data);
  // The reviews of a card on the belt are in its Card Inspector's Reviews tab, not on its row.
  const row = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  assert.equal(row.querySelector('details.review-fold'), null, 'no review on the row');
  row.querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="reviews"]').click();
  const dets = () => Array.from($(w, '#card-inspect').querySelectorAll('.insp-review details.review-fold'));
  open(w, dets()[0]);
  await settled();
  assert.equal(dets()[0].querySelector('.board-from').textContent, 'The findings did not come: no review detail', 'a 502 of GET reviews for c3-63');
  w.reviewsReply = reply([
    { round: 1, time: '2026-11-09T15:00:00Z', verdict: 'NO-GO', findings: [{ text: A, sort: 'accepted', effect: 'harm', reason: 'It loses data.' }], answers: [], loopEnd: null },
    { round: 2, time: '2026-11-09T16:00:00Z', verdict: 'NO-GO', findings: [{ text: B, sort: 'accepted', effect: 'harm', reason: 'It blocks.' }, { text: OUT, sort: 'outside', effect: 'harm', reason: 'Not this change.' }],
      answers: [{ id: 'E1', answer: `${A} Again.`, first: { round: 1, line: A } }], loopEnd: null }]);
  dets()[0].open = false; dets()[0].dispatchEvent(new w.Event('toggle'));
  open(w, dets()[0]);
  await settled();
  assert.equal(w.reviewsAsks.length, 2, 'a failed read is read again when the line opens again');
  const back = blockOf(dets()[0].querySelector('.review-findings > li'));
  assert.deepEqual([back.rule, back.chips, back.rows[2]], [['dw-warn'], ['E1', 'P1', 'Harm'], ['Fix', '⚠ Came back Review 2 found it again.']], 'A, restated by review 2');
  assert.equal(dets()[0].querySelector('summary .review-holds').textContent, '0 of 1 fixes hold');
  open(w, dets()[1]);
  await settled();
  assert.equal(w.reviewsAsks.length, 2, "Review 2 of the same card and count uses the kept read");
  const wait = blockOf(dets()[1].querySelector('.review-findings > li'));
  assert.deepEqual([wait.rule, wait.rows[2]], [['dw-warn'], ['Fix', 'Waiting for the next review.']], 'B of review 2, the last, of a running card');
  const outFix = () => blockOf(dets()[1].querySelectorAll('.review-findings > li')[1]).rows[2];
  assert.deepEqual(outFix(), ['Fix', 'The judge found it outside the change. To be filed as a follow-up.'], 'OUT of review 2, not filed yet');
  // The card files OUT with no new review: its row is drawn in place (ctx.patch), so the kept, open line is painted
  // again from its kept read (sync, parts/belt-reviews.js).
  card.track = { ...card.track, records: [...((card.track && card.track.records) || []), { name: 'follow-ups filed', state: 'done', sec: 2, n: 1, outside: [{ finding: OUT, issue: 100101 }] }] };
  next(w, data);
  await settled();
  assert.ok(dets()[1].open, 'Review 2 stays open across the draw of the filing');
  assert.equal(w.reviewsAsks.length, 2, 'a filing with no new review is not read again');
  assert.match(outFix()[1], /^The judge found it outside the change\. Filed as a follow-up: #100101$/, 'OUT of review 2, filed by c3-63 as #100101 while the line was open');
});
