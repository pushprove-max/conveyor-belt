// SPDX-License-Identifier: Apache-2.0
// The Card Inspector's judge chips on Control Tower v2 (parts/belt-inspect.js judgeRow, parts/belt-reviews.js sorted())
// in jsdom: each review's Accepted, Declined, Outside and Self-heals chips, a press that opens that kind's findings
// (as GET reviews gives them) under the review, one list open a review, a chip with 0, a review with no kept findings,
// and the judge's text line that the Inspector no longer draws. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, deliver, settle, full, panel, trackOf, counts, cases } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
async function settled() { for (let i = 0; i < 6; i += 1) await settle(); }
const R1 = '2026-01-01T00:01:00Z', R2 = '2026-01-01T00:02:00Z';
const ACC = '[P1] lib/a.sh:3 The guard skips an empty list. Proof: The loop reads `$1` unset.';
const DEC = '[P2] lib/c.sh:1 A slow loop.';
const OUT = '[P2] lib/d.sh:2 Another file leaks.';
const HEAL = '[P3] docs/x.md:4 A typo.';
const ACC2 = '[P2] lib/e.sh:5 The lock is held.';
const DEC2 = '[P3] lib/f.sh:6 A long name.';
const ACC3 = '[P2] lib/g.sh:7 The retry never ends.';
// GET reviews for c3-63: round 1 with two accepted findings and one of each other sort, round 2 with one accepted and one declined. Round 3
// is in the snapshot but not here: its findings are not kept.
const REVIEWS = [
  { round: 1, time: R1, findings: [{ text: ACC, sort: 'accepted', reason: 'a real gap' }, { text: ACC3, sort: 'accepted', reason: 'it loops' }, { text: DEC, sort: 'declined', reason: 'not this change' },
    { text: OUT, sort: 'outside', reason: 'not in the change' }, { text: HEAL, sort: 'selfheals', effect: 'self-heals', reason: 'a doc fix' }] },
  { round: 2, time: R2, findings: [{ text: ACC2, sort: 'accepted', reason: 'the lock leaks' }, { text: DEC2, sort: 'declined', reason: 'naming only' }] }];
// c3-63 (sample) with three finished reviews the judge read, the third with no findings kept; the follow-up for OUT
// is filed as #100101.
function page() {
  const d = full(), c = d.panels.belt.data.cards[0];
  Object.assign(c, {
    reviews: [
      { round: 1, verdict: 'NO-GO', counts: counts(0, 1, 3, 1), judge: { ran: true, accepted: 2, declined: 1, outside: 1, selfheals: 1 }, survived: [{ id: 'E1', rounds: 1 }] },
      { round: 2, verdict: 'NO-GO', counts: counts(0, 0, 1, 1), judge: { ran: true, accepted: 1, declined: 1, outside: 0, selfheals: 0 }, loopEnd: { stop: 'repeat', own: 2 } },
      { round: 3, verdict: 'NO-GO', counts: counts(0, 1, 0, 0), judge: { ran: true, accepted: 1, declined: 0, outside: 0, selfheals: 0 } }],
    track: trackOf('+++>', 'fixing', { records: [{ name: 'follow-ups filed', state: 'done', sec: 2, n: 1, outside: [{ finding: OUT, issue: 100101 }] }] }),
  });
  const w = v2({ tab: 'overview' });
  w.reviewsReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c3-63', reviews: REVIEWS }) };
  deliver(w, d);
  panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] [data-act="inspect"]').click();
  insp(w).querySelector('.insp-tabs [data-tab="reviews"]').click();
  return w;
}
const insp = (w) => $(w, '#card-inspect');
const review = (w, i) => insp(w).querySelectorAll('.insp-review')[i];
const chip = (w, i, sort) => review(w, i).querySelector(`.insp-judge [data-sort="${sort}"]`);
const list = (w, i) => review(w, i).querySelector('.insp-judge-list');
const expanded = (w, i) => Array.from(review(w, i).querySelectorAll('.insp-judge button'), (b) => `${b.dataset.sort}:${b.getAttribute('aria-expanded')}`);
// Each entry of a review's open list: its level, its place, the reviewer's claim and the judge's reason.
const entries = (w, i) => Array.from(list(w, i).querySelectorAll('.insp-judge-item'), (li) => [li.querySelector('.declined-level').textContent,
  li.querySelector('.declined-at').textContent, li.querySelector('.finding-claim').textContent.trim(), li.querySelector('.why-block').textContent]);

// Bug it catches: an Accepted chip that is no button or opens nothing (the owner cannot see which findings the fix
// session must fix), a list without the finding's level, place or the judge's reason, a list that shows only the
// first finding of its kind (round 1 has two accepted), or a second press that leaves the list open.
test('a press on Accepted opens its findings with level, place and the judge\'s reason; a second press closes it', async () => {
  const w = page();
  const acc = chip(w, 0, 'accepted');
  assert.equal(acc.tagName, 'BUTTON');
  assert.equal(acc.getAttribute('aria-expanded'), 'false');
  assert.equal(list(w, 0), null, 'no list before a press');
  acc.click();
  await settled();
  assert.equal(acc.getAttribute('aria-expanded'), 'true');
  assert.equal(list(w, 0).querySelector('.insp-judge-head').textContent, 'Accepted: the fix session must fix these');
  assert.deepEqual(entries(w, 0), [['[P1]', 'lib/a.sh:3', 'The guard skips an empty list.', 'Why the judge accepted ita real gap'],
    ['[P2]', 'lib/g.sh:7', 'The retry never ends.', 'Why the judge accepted itit loops']]);
  assert.ok(list(w, 0).compareDocumentPosition(review(w, 0).querySelector('.insp-judge')) & w.Node.DOCUMENT_POSITION_PRECEDING, 'the list is under the chips');
  acc.click();
  assert.equal(acc.getAttribute('aria-expanded'), 'false');
  assert.equal(list(w, 0), null, 'a second press closes it');
});

// Bug it catches: two lists open at once on one review, a press that opens the wrong kind, or a press on one review
// that opens or closes a list of another review.
test('Declined while Accepted is open closes Accepted and opens Declined; another review\'s list stays as it was', async () => {
  const w = page();
  chip(w, 1, 'accepted').click();
  chip(w, 0, 'accepted').click();
  await settled();
  chip(w, 0, 'declined').click();
  assert.deepEqual(expanded(w, 0), ['accepted:false', 'declined:true', 'outside:false', 'selfheals:false']);
  assert.equal(review(w, 0).querySelectorAll('.insp-judge-list').length, 1, 'one list open on the review');
  assert.equal(list(w, 0).querySelector('.insp-judge-head').textContent, 'Declined: not sent to the fix session');
  assert.deepEqual(entries(w, 0), [['[P2]', 'lib/c.sh:1', 'A slow loop.', 'Why the judge declined itnot this change']]);
  assert.deepEqual(expanded(w, 1), ['accepted:true', 'declined:false'], 'review 2 keeps its Accepted open');
  assert.deepEqual(entries(w, 1), [['[P2]', 'lib/e.sh:5', 'The lock is held.', 'Why the judge accepted itthe lock leaks']]);
});

// Bug it catches: a chip with 0 drawn as a button that opens an empty list, or a review whose findings are not kept
// that opens nothing, or a list that waits for ever, when pressed.
test('a chip with 0 is no button; a review with no kept findings says so on a press', async () => {
  const w = page();
  const zero = Array.from(review(w, 1).querySelectorAll('.insp-judge .chip')).filter((c) => /^(Outside|Self-heals) 0$/.test(c.textContent));
  assert.deepEqual(zero.map((c) => [c.tagName, c.getAttribute('aria-disabled')]), [['SPAN', 'true'], ['SPAN', 'true']]);
  chip(w, 2, 'accepted').click();
  await settled();
  assert.equal(list(w, 2).querySelector('.board-from').textContent, 'The findings of this review are not kept.');
  assert.equal(list(w, 2).querySelector('.insp-judge-item'), null);
});

// Bug it catches: an outside finding with no way to its follow-up, or a self-heals finding with no way to the
// Self-heals list, in the Inspector.
test('an outside finding links to its follow-up; a self-heals finding links to the Self-heals list', async () => {
  const w = page();
  chip(w, 0, 'outside').click();
  await settled();
  const out = list(w, 0).querySelector('.insp-judge-item');
  assert.match(out.querySelector('.finding-sorted').textContent, /^The judge found it outside the change\. Filed as a follow-up: #100101$/);
  assert.match(out.querySelector('.finding-sorted a').getAttribute('href'), /\/issues\/100101$/);
  chip(w, 0, 'selfheals').click();
  const heal = list(w, 0).querySelector('.insp-judge-item');
  assert.equal(list(w, 0).querySelector('.insp-judge-head').textContent, "Self-heals: kept on the list for its area's batch card");
  const go = heal.querySelector('a[data-act="open-selfheals"]');
  assert.equal(go.textContent, 'Open in Self-heals');
  // The link opens the Self-heals list: the page at its address shows #panel-selfheals in view. A link to a page
  // that does not show it (index.html?tab=overview#panel-selfheals) fails here. The page is loaded by the link's query
  // and fragment only, so its path is checked apart: a link to another page (/account.html?tab=…#panel-selfheals),
  // which the Board server refuses, fails the first check.
  const u = new URL(go.href), x = v2({ query: `${u.search}${u.hash}` });
  assert.equal(u.pathname, new URL(w.location.href).pathname, `the link opens the Board page: ${go.href}`);
  deliver(x, full());
  const sh = panel(x, 'selfheals');
  assert.ok(sh && !sh.hasAttribute('data-ct-off'), `the Self-heals list is in view at ${go.href}`);
});

// Bug it catches: the Inspector drawing the counts two times (the "judge: ..." line beside its chips), or the change
// taking that line off the belt's card row too, where no chips say it. Also: "Fix loop ended" left out of the review
// or drawn before its open list.
test('the Inspector draws no "judge: ..." line, its card row on the belt still does; Fix loop ended is the review\'s last line', async () => {
  const w = page();
  assert.equal(insp(w).querySelector('.judged'), null);
  assert.doesNotMatch(insp(w).querySelector('.insp-body').textContent, /judge: \d+ accepted/);
  const row = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  assert.match(row.querySelector('.judged').textContent, /^judge: 2 accepted, 1 declined, 1 outside the change, 1 to the self-heals or docs list$/);
  chip(w, 1, 'accepted').click();
  await settled();
  assert.equal(review(w, 1).lastElementChild.textContent, 'Fix loop ended: a fixed finding came back, all findings P2 or P3 (2 reviews)');
  assert.equal(review(w, 1).lastElementChild.previousElementSibling.firstElementChild, list(w, 1));
  assert.deepEqual(Array.from(review(w, 0).querySelectorAll('summary .insp-sev'), (m) => [m.textContent, m.dataset.level]), [['1 P1', 'P1'], ['3 P2', 'P2'], ['1 P3', 'P3']]);
  assert.equal(review(w, 0).querySelector('summary .survived').textContent, 'E1 came back after 1 fix round');
});

// Bug it catches: an open list lost when the owner looks at another tab of the same card's Inspector, or one still
// open when the Inspector is closed and opened again on that card (the open list is forgotten on a close).
test('an open list stays across a tab switch and is gone when the Inspector opens again', async () => {
  const w = page();
  chip(w, 0, 'declined').click();
  await settled();
  const tab = (t) => insp(w).querySelector(`.insp-tabs [data-tab="${t}"]`).click();
  tab('steps');
  tab('reviews');
  assert.deepEqual(expanded(w, 0), ['accepted:false', 'declined:true', 'outside:false', 'selfheals:false']);
  assert.equal(list(w, 0).querySelector('.insp-judge-head').textContent, 'Declined: not sent to the fix session');
  insp(w).querySelector('[data-close-overlay]').click();
  assert.equal(w.CT_OVERLAYS.shows(insp(w)), false, 'the Inspector closed');
  panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] [data-act="inspect"]').click();
  tab('reviews');
  assert.deepEqual(expanded(w, 0), ['accepted:false', 'declined:false', 'outside:false', 'selfheals:false']);
  assert.equal(list(w, 0), null, 'no list open after the Inspector opened again');
});
