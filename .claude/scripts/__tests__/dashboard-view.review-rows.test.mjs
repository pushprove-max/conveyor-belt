// SPDX-License-Identifier: Apache-2.0
// A card's review step shows one findings list (#1374), from the record's review text. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, next, trackOf, full, cases, openEvery, counts, outText } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const at = (s) => iso(T0 - 1000000 + s * 1000);

const ACCEPTED = '[P3] .claude/dashboard/panels/belt.js:76 The label wraps. Proof: `tl-label` is narrow.';
const DECLINED = '[P2] .claude/scripts/__tests__/dashboard-local.test.sh:501 The retired-workflow check is too wide. Proof: it scans all files.';
const REASON = 'rare case, because the check names `one` word only.';
const TEXT = `${ACCEPTED}\nDECLINED: ${DECLINED} (judge: ${REASON})`;

// The Every step detail of a card whose review 1 is the given record, as the Board draws it.
function shown(rec) {
  const w = boot();
  const data = full();
  const card = data.panels.belt.data.cards[0];
  card.track = trackOf('+>....', 'review', { since: at(900), records: [
    { name: 'picked', state: 'done', sec: null, at: at(0) }, { name: 'review 1 (NO-GO)', state: 'done', sec: 60, at: at(10), ...rec },
    { name: 'fix 1', state: 'now', sec: null }] });
  deliver(w, data);
  const row = () => panel(w, 'belt').querySelector(`li[data-key="sample:${card.card}"]`);
  return { w, d: openEvery(w, row().querySelector('details.track-detail')), row, data };
}

// Bug it guards (#1374): the verdict chip, the findings count and the judge's counts were in the narrow label, five lines
// beside a thin bar; and a declined finding showed as one DECLINED: paragraph. Now the label is the name, one line holds
// the chips, and the findings are two rows, the declined one dimmed with the judge's reason in its own block.
test('a review with one accepted and one declined finding: name only in the label, one line of chips, two rows', () => {
  const { w, d } = shown({ output: TEXT, counts: counts(0, 0, 0, 1), judge: { ran: true, accepted: 1, declined: 1, go: false } });
  const item = Array.from(d.querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  assert.equal(item.querySelector('.tl-label').textContent, 'Review 1', 'the label holds the name only');
  const line = item.querySelector(':scope > .tl-review');
  assert.deepEqual(Array.from(line.children, (c) => c.textContent), ['changes asked', '1 P3', 'judge: 1 accepted, 1 declined']);
  assert.equal(line.querySelector('button.judged-open').textContent, '1 declined', 'the declined count is the link');
  const rows = Array.from(item.querySelectorAll(':scope > .review-findings > .output-finding'));
  assert.equal(rows.length, 2, 'one row each, accepted and declined');
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-head > .chip').textContent), ['P3', 'P2']);
  assert.equal(rows[0].classList.contains('is-declined'), false);
  assert.equal(rows[0].querySelector('.why-block'), null, 'an accepted finding has no reason block');
  assert.equal(rows[0].querySelector('.finding-text').textContent, 'The label wraps.');
  assert.equal(rows[0].querySelector('.finding-at').textContent, '.claude/dashboard/panels/belt.js:76');
  assert.ok(rows[0].querySelector('details.finding-lines'), 'Reviewed lines is kept');
  assert.equal(rows[1].classList.contains('is-declined'), true, 'the declined row is dimmed');
  assert.deepEqual(Array.from(rows[1].querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P2', 'Declined']);
  assert.equal(rows[1].querySelector('.finding-text').textContent, 'The retired-workflow check is too wide.');
  assert.equal(rows[1].querySelector('details.finding-proof').open, false, 'its proof is under a toggle');
  const why = rows[1].querySelector('.why-block');
  assert.equal(why.querySelector('.why-label').textContent, 'Why the judge declined it');
  assert.equal(why.querySelector('.why-text').textContent, REASON.replaceAll('`', ''), 'the reason, its code span drawn without backticks');
  assert.equal(why.querySelector('code.why-code').textContent, 'one');
  // The raw text is under Show output, closed, in monospace; no DECLINED: paragraph is anywhere else.
  const out = item.querySelector(':scope > details.output');
  assert.equal(out.open, false);
  // E2 of the #1883 follow-up: the lines showed `tl-label` and `one` with their backticks, as plain text. Each code span
  // and file path is the shared code span now; Copy output still gives the text with its backticks.
  assert.equal(outText(out), TEXT.replaceAll('`', ''), 'the review text, its code spans drawn without backticks');
  assert.deepEqual(Array.from(out.querySelectorAll('.output-line code.why-code'), (c) => c.textContent),
    ['.claude/dashboard/panels/belt.js:76', 'tl-label', '.claude/scripts/__tests__/dashboard-local.test.sh:501', 'one'], `code spans of ${TEXT}`);
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  out.querySelector('button.output-copy').click();
  assert.deepEqual(copied, [TEXT], 'Copy output gives the text as it is, backticks kept');
  const outside = Array.from(item.querySelectorAll('*')).filter((el) => !out.contains(el) && el.children.length === 0 && el.textContent.includes('DECLINED:'));
  assert.deepEqual(outside, [], 'no DECLINED: text outside Show output');
});

// Bug it guards (#1374): a review whose text holds no finding must keep showing its text under Show output.
test('a review with no parsed findings shows its text under Show output, and no list', () => {
  const { d } = shown({ output: 'The change looks right.\nNothing to report.' });
  const item = Array.from(d.querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  assert.equal(item.querySelector('.review-findings'), null);
  assert.equal(item.querySelector('.tl-review').textContent, 'changes asked', 'the verdict still shows under the bar');
  const out = item.querySelector(':scope > details.output');
  assert.equal(out.open, false);
  assert.equal(outText(out), 'The change looks right.\nNothing to report.');
});

// Bug it guards (#1374): a redraw of the card (a live update) drew the list again and closed a Proof the reader had opened.
test('an open Proof stays open when the card is drawn again', () => {
  const { w, d, row, data } = shown({ output: TEXT });
  const proof = d.querySelectorAll('.review-findings details.finding-proof')[1];
  proof.open = true;
  const card = data.panels.belt.data.cards[0];
  card.track.records.push({ name: 'fix 1', state: 'now', sec: null });
  next(w, data);
  const again = row().querySelectorAll('.review-findings details.finding-proof');
  assert.deepEqual(Array.from(again, (x) => x.open), [false, true]);
});

// Bug it guards (#1424): a real finding the judge found outside the card's change (an OUTSIDE: line) showed as no
// finding at all, or as declined, though the card files it as a follow-up; its row did not name the follow-up's issue,
// and a redraw after the filing kept the row drawn before it; before the card landed, the judge line and the row said
// the finding was filed already, though no follow-up existed yet.
test('a finding the judge found outside the change shows as filed as a follow-up, with its issue', () => {
  const OUT = '[P1] .claude/dashboard/panels/belt.js:12 The count skips the last card. Proof: open the Belt with two cards.';
  const why = 'real: the count is wrong on main; the card did not change belt.js.';
  const { w, row, data } = shown({ name: 'review 1 (GO)', output: `OUTSIDE: ${OUT} (judge: ${why})`, judge: { ran: true, accepted: 0, declined: 0, outside: 1, go: true } });
  const item = () => Array.from(row().querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  const finding = () => item().querySelector(':scope > .review-findings > .output-finding');
  assert.equal(item().querySelector(':scope > .tl-review .judged').textContent, 'judge: 0 accepted, 0 declined, 1 outside the change', 'the judge line counts it apart from the declined, and not as filed before any filing');
  assert.equal(finding().classList.contains('is-declined'), false, 'it is not drawn as declined');
  assert.deepEqual(Array.from(finding().querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P1', 'To be filed as a follow-up'], 'before the card lands');
  assert.equal(finding().querySelector('.why-block .why-label').textContent, 'Why the judge found it outside the change', 'the reason does not say it was filed before any filing');
  // The card lands: its filed line names the follow-up of the finding, and the redraw shows it.
  data.panels.belt.data.cards[0].track.records.push({ name: 'follow-ups filed', state: 'done', sec: 2, n: 1, outside: [{ finding: OUT, issue: 100101 }] });
  next(w, data);
  assert.deepEqual(Array.from(finding().querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P1', 'Filed as a follow-up']);
  const link = finding().querySelector('.finding-head > .issue');
  assert.equal(link && link.textContent, '#100101', 'the row names the follow-up issue');
  assert.match(link.getAttribute('href') || '', /\/issues\/100101$/, 'and links it');
});

// Bug it guards (#1559): a finding the judge wrote to the self-heals list showed as a plain line, with no word of
// where it went or of the judge's kind and reason, and the judge line said "passed (the judge declined all 0)".
test('a finding the judge wrote to the self-heals list shows its chip and the judge\'s reason, and the judge line counts it', () => {
  const HEAL = '[P2] .claude/dashboard/panels/belt.js:12 The count is one turn late. Proof: open the Belt as a card lands.';
  const { row } = shown({ name: 'review 1 (GO)', output: `SELFHEALS: ${HEAL} (judge: self-heals: the next poll corrects it.)`, judge: { ran: true, accepted: 0, declined: 0, selfheals: 1, go: true } });
  const item = Array.from(row().querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  const finding = item.querySelector(':scope > .review-findings > .output-finding');
  assert.equal(item.querySelector(':scope > .tl-review .judged').textContent, 'judge: 0 accepted, 0 declined, 1 to the self-heals or docs list');
  assert.deepEqual(Array.from(finding.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P2', 'Self-heals list']);
  assert.equal(finding.classList.contains('is-declined'), false, 'it is not drawn as declined');
  assert.equal(finding.querySelector('.why-block .why-label').textContent, 'Why the judge sorted it as self-heals');
  assert.equal(finding.querySelector('.why-block .why-text').textContent, 'self-heals: the next poll corrects it.', "the judge's kind and reason");
});

// Bug it guards (#1563): a docs drift finding the judge wrote to the docs list showed the "Self-heals list" chip and
// "Why the judge sorted it as self-heals", so the Board named the wrong list and kind; an accepted cleanup finding
// had no kind chip.
test('a finding the judge wrote to the docs list shows the Docs list chip and its kind, and an accepted cleanup one its kind', () => {
  const DOC = '[P3] docs/board.md:9 The page omits the docs list. Proof: docs/board.md:9';
  const CLEAN = '[P3] .claude/dashboard/panels/belt.js:3 The name tmp says nothing. Proof: .claude/dashboard/panels/belt.js:3';
  const { row } = shown({ name: 'review 1 (NO-GO)', output: `SELFHEALS: ${DOC} (judge: docs drift: the page says less than the code does.)\n${CLEAN}`,
    judge: { ran: true, accepted: 1, declined: 0, selfheals: 1, kinds: [{ finding: CLEAN, effect: 'cleanup', reason: 'a name, no behaviour' }] } });
  const item = Array.from(row().querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  const [doc, clean] = item.querySelectorAll(':scope > .review-findings > .output-finding');
  assert.deepEqual(Array.from(doc.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P3', 'Docs list']);
  assert.equal(doc.querySelector('.why-block .why-label').textContent, 'Why the judge sorted it as docs drift');
  assert.deepEqual(Array.from(clean.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P3', 'Cleanup']);
});

// Bug it guards (#1559): a card's review steps showed the kind and reason of a self-heals finding alone: an accepted
// finding's row named neither its kind nor the judge's reason, and an outside harm finding's row did not name its kind.
// An outside finding is a harm one: judged() sends an outside self-heals one to the list (judge.selfheals), never to
// an OUTSIDE row.
test('an accepted finding shows the judge\'s kind and reason, and an outside one its kind', () => {
  const ACC = '[P1] .claude/dashboard/panels/belt.js:20 The record line is dropped. Proof: land two cards at once.';
  const OUT = '[P2] .claude/dashboard/panels/belt.js:40 A card record line is written twice. Proof: open the Belt as a card ends.';
  const { row } = shown({ output: `${ACC}\nOUTSIDE: ${OUT} (judge: the record is written wrong; the card did not change belt.js.)`,
    judge: { ran: true, accepted: 1, declined: 0, outside: 1, go: false, kinds: [{ finding: ACC, effect: 'harm', reason: 'a card record line is lost.' },
      { finding: OUT, effect: 'harm', reason: 'the record is written wrong; the card did not change belt.js.', outside: true }] } });
  const item = Array.from(row().querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  const [acc, out] = item.querySelectorAll(':scope > .review-findings > .output-finding');
  assert.deepEqual(Array.from(acc.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P1', 'Harm'], "the accepted finding's kind");
  assert.equal(acc.querySelector('.why-block .why-label').textContent, 'Why the judge sorted it as harm');
  assert.equal(acc.querySelector('.why-block .why-text').textContent, 'a card record line is lost.', "the judge's reason");
  assert.deepEqual(Array.from(out.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P2', 'To be filed as a follow-up', 'Harm'], "the outside finding's kind");
});

// Bug it guards (#1424): a retry that lands from a kept patch (after a yes) writes no review of its own and files the
// outside findings of the review it kept, so the filed line is on the retry and the review on its earlier attempt;
// that review's row still said "To be filed as a follow-up" after the filing.
// Bug it guards (follow-up of #1424): the earlier attempt filed the finding too, and the engine withdrew that issue when
// it refused the landing; the row linked the withdrawn issue, as the earlier attempt's filing was read last.
test('an earlier attempt\'s outside finding names the follow-up the retry filed', () => {
  const OUT = '[P2] .claude/dashboard/panels/belt.js:12 The count skips the last card. Proof: open the Belt with two cards.';
  const w = boot();
  const data = full();
  const card = data.panels.belt.data.cards[0];
  const prior = { card: 'c3-60', start: iso(T0 - 3600000), end: iso(T0 - 2400000), sec: 1200, reason: 'waits for a yes', track: trackOf('++....', '', { at: null, since: null, records: [
    { name: 'picked', state: 'done', sec: null, at: at(0) },
    { name: 'review 1 (GO)', state: 'done', sec: 60, at: at(10), output: `OUTSIDE: ${OUT} (judge: real: the count is wrong on main.)`, judge: { ran: true, accepted: 0, declined: 0, outside: 1, go: true } },
    { name: 'follow-ups filed', state: 'done', sec: 2, at: at(20), n: 1, outside: [{ finding: OUT, issue: 100099 }] }] }) };
  card.track = trackOf('+++++>', 'push', { since: at(900), records: [
    { name: 'picked', state: 'done', sec: null, at: at(100) }, { name: 'follow-ups filed', state: 'done', sec: 2, at: at(200), n: 1, outside: [{ finding: OUT, issue: 100102 }] }] });
  card.earlier = [prior];
  deliver(w, data);
  const det = openEvery(w, panel(w, 'belt').querySelector(`li[data-key="sample:${card.card}"] details.track-detail`));
  const finding = det.querySelector(':scope > details.tl-earlier .review-findings > .output-finding');
  assert.deepEqual(Array.from(finding.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P2', 'Filed as a follow-up'], 'the earlier attempt\'s review row');
  const link = finding.querySelector('.finding-head > .issue');
  assert.equal(link && link.textContent, '#100102', 'it names the issue the retry filed, not the one the earlier attempt filed and the engine withdrew');
});
