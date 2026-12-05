// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page in jsdom, at Live Floor › On the Belt: a card's review step shows one findings list (#1374),
// from the record's review text. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's
// page).
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, trackOf, full, cases, counts, outText, settle } from './dashboard-view.helpers.mjs';
import { v2, shown as reveal, inspectSteps } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const at = (s) => iso(T0 - 1000000 + s * 1000);
// v2's page at Live Floor › On the Belt, the view that shows the belt; reveal() throws when it leaves the belt hidden.
const boot = () => v2({ query: '?tab=overview&view=active' });
const belt = (w) => reveal(w, 'belt');

const ACCEPTED = '[P3] .claude/dashboard/panels/belt.js:76 The label wraps. Proof: `tl-label` is narrow.';
const DECLINED = '[P2] .claude/scripts/__tests__/dashboard-local.test.sh:501 The retired-workflow check is too wide. Proof: it scans all files.';
const REASON = 'rare case, because the check names `one` word only.';
const TEXT = `${ACCEPTED}\nDECLINED: ${DECLINED} (judge: ${REASON})`;

// The Every step detail of a card whose review 1 is the given record, as the Board draws it: in the card's Card
// Inspector (inspectSteps). row(): the Inspector's tab body, drawn again there on a refresh.
function shown(rec) {
  const w = boot();
  const data = full();
  const card = data.panels.belt.data.cards[0];
  card.track = trackOf('+>....', 'review', { since: at(900), records: [
    { name: 'picked', state: 'done', sec: null, at: at(0) }, { name: 'review 1 (NO-GO)', state: 'done', sec: 60, at: at(10), ...rec },
    { name: 'fix 1', state: 'now', sec: null }] });
  deliver(w, data);
  const d = inspectSteps(w, belt(w).querySelector(`li[data-key="sample:${card.card}"]`));
  return { w, d, row: () => w.document.querySelector('#card-inspect .insp-body'), data };
}

// Bug it guards (#1374): the verdict chip, the findings count and the judge's counts were in the narrow label, five lines
// beside a thin bar; and a declined finding showed as one DECLINED: paragraph. Now the label is the name, one line holds
// the chips, and the findings are two rows, the declined one dimmed with the judge's reason in its own block.
test('a review with one accepted and one declined finding: name only in the label, one line of chips, two rows', () => {
  const { w, d } = shown({ output: TEXT, counts: counts(0, 0, 0, 1), judge: { ran: true, accepted: 1, declined: 1, go: false } });
  const item = Array.from(d.querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  assert.equal(item.querySelector('.tl-label').textContent, 'Review 1', 'the label holds the name only');
  const line = item.querySelector(':scope > details.tl-review-fold > summary.tl-review');
  assert.deepEqual(Array.from(line.children, (c) => c.textContent), ['Review 1: changes asked', '1 P3', 'judge: 1 accepted, 1 declined']);
  assert.equal(line.querySelector('button.judged-open').textContent, '1 declined', 'the declined count is the link');
  const rows = Array.from(item.querySelectorAll(':scope > details.tl-review-fold > .review-findings > .output-finding'));
  assert.equal(rows.length, 2, 'one row each, accepted and declined');
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-head > .chip').textContent), ['P3', 'P2']);
  assert.equal(rows[0].classList.contains('is-declined'), false);
  assert.equal(rows[0].querySelector('.why-block'), null, 'an accepted finding has no reason block');
  assert.equal(rows[0].querySelector('.finding-text').textContent, 'The label wraps.');
  assert.equal(rows[0].querySelector('.finding-at').textContent, '.claude/dashboard/panels/belt.js:76');
  assert.ok(rows[0].querySelector('details.finding-lines'), 'Reviewed lines is kept');
  assert.equal(rows[1].classList.contains('is-declined'), true, 'the declined row is dimmed');
  assert.equal(rows[1].querySelector('.finding-text').textContent, 'The retired-workflow check is too wide.');
  const why = rows[1].querySelector('.why-block');
  assert.equal(why.querySelector('.why-label').textContent, 'Why the judge declined it');
  assert.equal(why.querySelector('.why-text').textContent, REASON.replaceAll('`', ''), 'the reason, its code span drawn without backticks');
  assert.equal(why.querySelector('code.why-code').textContent, 'one');
  // Bug it guards (#1884): a raw text block sat under the findings. The raw text is reached only through Copy, and no
  // DECLINED: paragraph is anywhere.
  assert.equal(item.querySelector('details.output, pre'), null, 'no Show output and no raw text block');
  assert.equal(item.querySelector('.review-raw-note').textContent, 'Each finding of this review is a row above.');
  const raw = Array.from(item.querySelectorAll('*')).filter((el) => el.children.length === 0 && el.textContent.includes('DECLINED:'));
  assert.deepEqual(raw, [], 'no DECLINED: text');
});

// A review of six findings (#1884): one with an At line, more sentences and a kind; one with no At line; a declined
// one; one with no proof; one with two At parts; one whose At part quotes no code.
const HARM = '[P1] conveyor/lib/a.sh:12 The loop skips the last card. It reads one line short. Proof: Run two cards. The second waits. At conveyor/lib/a.sh:12: `for i in $(seq 1 $((n - 1)))`';
const SIX = [HARM, '[P2] b.sh:3 The scan is slow. Proof: it reads each file twice.', 'DECLINED: [P3] c.sh:1 The name is odd. Proof: x (judge: a name only.)',
  '[P3] d.sh:2 The help line is long.', '[P2] e.sh:4 One. Proof: y. At e.sh:4: `a=1` At e.sh:5: `b=2`', '[P2] f.sh:5 Two. Proof: At f.sh:5: no quote.'].join('\n');
const sixShown = () => shown({ output: SIX, counts: counts(0, 1, 3, 2), judge: { ran: true, accepted: 5, declined: 1, go: false,
  kinds: [{ finding: HARM, effect: 'harm', reason: 'a card is lost.' }] } });
const reviewItem = (d) => Array.from(d.querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));

// Bug it guards (#1884 D2): a review's findings were an open wall of rows under the bar. They are one closed fold whose
// summary is the review's line (verdict, counts, judge), and each finding in it is a closed fold of its own.
test('a review of 6 findings is one closed fold with the counts and the judge line; opened, 6 closed folds', () => {
  const item = reviewItem(sixShown().d);
  const folds = item.querySelectorAll(':scope > details.tl-review-fold');
  assert.equal(folds.length, 1, 'one fold for the review');
  assert.equal(folds[0].open, false, 'closed until asked for');
  assert.equal(item.querySelector(':scope > p.tl-review'), null, 'the line is the summary, not a second line');
  // #2954 D5: the state chip and a mark a count (the review parts); the judge, who read it, adds its line but no judge chip.
  assert.deepEqual(Array.from(folds[0].querySelector(':scope > summary.tl-review').children, (c) => c.textContent), ['Review 1: changes asked', '1 P1', '3 P2', '2 P3', 'judge: 5 accepted, 1 declined']);
  assert.equal(item.querySelector('.insp-judge-chip'), null, 'the Card Timeline draws no judge chip');
  folds[0].open = true;
  const rows = folds[0].querySelectorAll('.review-findings > li.output-finding');
  assert.equal(rows.length, 6);
  assert.deepEqual(Array.from(rows, (r) => r.querySelector(':scope > details.finding-fold').open), Array(6).fill(false), 'each finding is closed');
});

// Bug it guards (#1884 D3): a finding showed its sentence, place, proof and code as one run of text. Its summary is one
// line, and opened it has its labelled parts in order; a part with nothing to show is not drawn.
test('an opened finding has Finding, Where, Proof, Code and Judge\'s reason in order; no At line, no Code; a declined one\'s summary says Declined', () => {
  const rows = reviewItem(sixShown().d).querySelectorAll('.review-findings > li.output-finding');
  // The parts are read from inside the finding's own fold, opened, so parts drawn beside the fold fail this test.
  rows.forEach((r) => { r.querySelector(':scope > details.finding-fold').open = true; });
  const parts = (r) => Array.from(r.querySelectorAll(':scope > details.finding-fold[open] > .finding-parts > .finding-part'), (p) => p.querySelector('.finding-part-label').textContent);
  const chips = (r) => Array.from(r.querySelectorAll('summary.finding-head > .chip'), (c) => c.textContent);
  const [harm, slow, declined, bare, two, unquoted] = rows;
  assert.deepEqual(parts(harm), ['Finding', 'Where', 'Proof', 'Code', "Judge's reason"], `the parts of ${HARM}`);
  assert.deepEqual(chips(harm), ['P1', 'Harm'], 'the level chip, then the kind chip');
  const head = harm.querySelector('summary.finding-head');
  assert.equal(head.querySelector('.finding-text').textContent, 'The loop skips the last card.…', 'the first sentence, cut with an ellipsis');
  assert.equal(head.querySelector('.finding-at a > code.why-code').textContent, 'conveyor/lib/a.sh:12', 'the place is a linked code span');
  const part = (r, name) => r.querySelector(`:scope > details.finding-fold > .finding-parts > .finding-part[data-part="${name}"] > .finding-part-value`);
  assert.equal(part(harm, 'Finding').textContent, 'The loop skips the last card. It reads one line short.', 'the whole sentence');
  assert.ok(part(harm, 'Where').querySelector('details.finding-lines'), 'Where keeps the Reviewed lines fold');
  assert.deepEqual(Array.from(part(harm, 'Proof').querySelectorAll('li'), (li) => li.textContent.trim()), ['Run two cards.', 'The second waits.'], 'one list item a sentence, the At part not among them');
  const code = part(harm, 'Code').querySelectorAll('.finding-code-block');
  assert.equal(code.length, 1);
  assert.equal(code[0].querySelector('code.finding-code').textContent, 'for i in $(seq 1 $((n - 1)))', 'the quoted code is a block of its own, with no backticks');
  assert.equal(part(harm, "Judge's reason").querySelector('.finding-sorted').textContent, 'The judge accepted it as harm.', 'how the judge sorted it first');
  assert.equal(part(harm, "Judge's reason").querySelector('.why-block .why-text').textContent, 'a card is lost.', "then the judge's words");
  assert.deepEqual(parts(slow), ['Finding', 'Where', 'Proof'], 'a finding with no At line has no Code part');
  assert.deepEqual(chips(declined), ['P3', 'Declined'], "a declined finding's summary has the Declined chip");
  assert.equal(part(declined, "Judge's reason").querySelector('.finding-sorted').textContent, 'The judge declined it.');
  assert.deepEqual(parts(bare), ['Finding', 'Where'], 'a finding with no proof has no Proof and no Code part');
  assert.deepEqual(Array.from(part(two, 'Code').querySelectorAll('.finding-code-block'), (b) => [b.querySelector('code.why-code').textContent, b.querySelector('code.finding-code').textContent]),
    [['e.sh:4', 'a=1'], ['e.sh:5', 'b=2']], 'each At part is a block of its own, in order');
  assert.deepEqual(parts(unquoted), ['Finding', 'Where', 'Proof'], 'an At part that quotes no code stays in the proof');
  assert.equal(part(unquoted, 'Proof').textContent, 'At f.sh:5: no quote.');
  assert.equal(harm.querySelector('pre'), null, 'no raw text block in a finding');
});

// Bug it guards (#1884 D5): with the raw text block gone, the review's whole text must still be reachable: Copy gives
// it to the clipboard, says Copied for 2 seconds, and says so when the browser has no clipboard.
test('"Copy the raw review text" gives the whole raw text to a stub clipboard and says Copied for 2 seconds', async () => {
  const { w, d } = sixShown();
  const button = reviewItem(d).querySelector('.tl-review-fold > .review-raw > button.review-copy');
  assert.equal(button.textContent, 'Copy the raw review text');
  button.click();
  await settle();
  assert.equal(button.textContent, 'Copy is not available in this browser', 'with no clipboard');
  const copied = [], timers = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  w.setTimeout = (fn, ms) => { timers.push([fn, ms]); return timers.length; };
  button.click();
  await settle();
  assert.deepEqual(copied, [SIX], "the review's whole raw text");
  assert.equal(button.textContent, 'Copied');
  assert.deepEqual(timers.map((t) => t[1]), [2000], 'for 2 seconds');
  timers[0][0]();
  assert.equal(button.textContent, 'Copy the raw review text', 'then its label again');
});

// Bug it guards (#1374): a review whose text holds no finding must keep showing its text under Show output.
test('a review with no parsed findings shows its text under Show output, and no list', () => {
  const { d } = shown({ output: 'The change looks right.\nNothing to report.' });
  const item = Array.from(d.querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  assert.equal(item.querySelector('.review-findings'), null);
  assert.equal(item.querySelector('details.tl-review-fold'), null, 'a review with no findings has no fold, only its line');
  assert.equal(item.querySelector(':scope > p.tl-review').textContent, 'Review 1: changes asked', 'the verdict still shows under the bar');
  const out = item.querySelector(':scope > details.output');
  assert.equal(out.open, false);
  assert.equal(outText(out), 'The change looks right.\nNothing to report.');
});

// Bug it guards (#1374, #1884 D9): a redraw of the card (the same snapshot again, or a live update) drew the list again
// and closed the review fold and the finding the reader had opened.
test('an opened review fold and finding stay open when the card is drawn again', () => {
  const { w, d, row, data } = shown({ output: TEXT });
  d.querySelector('details.tl-review-fold').open = true;
  d.querySelectorAll('.review-findings details.finding-fold')[1].open = true;
  const opened = () => [row().querySelector('details.tl-review-fold').open, ...Array.from(row().querySelectorAll('.review-findings details.finding-fold'), (x) => x.open)];
  next(w, data);
  assert.deepEqual(opened(), [true, false, true], 'after a second draw of the same snapshot');
  data.panels.belt.data.cards[0].track.records.push({ name: 'fix 1', state: 'now', sec: null });
  next(w, data);
  assert.deepEqual(opened(), [true, false, true], 'after a live update of the card');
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
  const finding = () => item().querySelector(':scope > .tl-review-fold > .review-findings > .output-finding');
  assert.equal(item().querySelector(':scope > .tl-review-fold > .tl-review .judged').textContent, 'judge: 0 accepted, 0 declined, 1 outside the change', 'the judge line counts it apart from the declined, and not as filed before any filing');
  assert.equal(finding().classList.contains('is-declined'), false, 'it is not drawn as declined');
  assert.deepEqual(Array.from(finding().querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P1', 'Outside the change'], 'its summary says how the judge sorted it');
  assert.equal(finding().querySelector('.finding-sorted').textContent, 'The judge found it outside the change. To be filed as a follow-up.', 'before the card lands');
  assert.equal(finding().querySelector('.why-block .why-label').textContent, 'Why the judge found it outside the change', 'the reason does not say it was filed before any filing');
  // The card lands: its filed line names the follow-up of the finding, and the redraw shows it.
  // Bug it guards (#1884 D9): the filing draws the list again, and that closed the finding and Reviewed lines folds the owner had opened.
  item().querySelector(':scope > .tl-review-fold').open = true;
  finding().querySelector('details.finding-fold').open = true;
  finding().querySelector('details.finding-lines').open = true;
  data.panels.belt.data.cards[0].track.records.push({ name: 'follow-ups filed', state: 'done', sec: 2, n: 1, outside: [{ finding: OUT, issue: 100101 }] });
  next(w, data);
  assert.deepEqual(['.tl-review-fold', 'details.finding-fold', 'details.finding-lines'].map((s) => item().querySelector(s).open), [true, true, true],
    'the review, the finding and its Reviewed lines folds stay open after the follow-ups filed update');
  assert.match(finding().querySelector('.finding-sorted').textContent, /^The judge found it outside the change\. Filed as a follow-up: #100101$/);
  const link = finding().querySelector('.finding-sorted > .issue');
  assert.equal(link && link.textContent, '#100101', 'the row names the follow-up issue');
  assert.match(link.getAttribute('href') || '', /\/issues\/100101$/, 'and links it');
});

// Bug it guards (#1559): a finding the judge wrote to the self-heals list showed as a plain line, with no word of
// where it went or of the judge's kind and reason, and the judge line said "passed (the judge declined all 0)".
test('a finding the judge wrote to the self-heals list shows its chip and the judge\'s reason, and the judge line counts it', () => {
  const HEAL = '[P2] .claude/dashboard/panels/belt.js:12 The count is one turn late. Proof: open the Belt as a card lands.';
  const { row } = shown({ name: 'review 1 (GO)', output: `SELFHEALS: ${HEAL} (judge: self-heals: the next poll corrects it.)`, judge: { ran: true, accepted: 0, declined: 0, selfheals: 1, go: true } });
  const item = Array.from(row().querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Review'));
  const finding = item.querySelector(':scope > .tl-review-fold > .review-findings > .output-finding');
  assert.equal(item.querySelector(':scope > .tl-review-fold > .tl-review .judged').textContent, 'judge: 0 accepted, 0 declined, 1 to the self-heals or docs list');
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
  const [doc, clean] = item.querySelectorAll(':scope > .tl-review-fold > .review-findings > .output-finding');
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
  const [acc, out] = item.querySelectorAll(':scope > .tl-review-fold > .review-findings > .output-finding');
  assert.deepEqual(Array.from(acc.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P1', 'Harm'], "the accepted finding's kind");
  assert.equal(acc.querySelector('.why-block .why-label').textContent, 'Why the judge sorted it as harm');
  assert.equal(acc.querySelector('.why-block .why-text').textContent, 'a card record line is lost.', "the judge's reason");
  assert.deepEqual(Array.from(out.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P2', 'Harm', 'Outside the change'], "the outside finding's kind");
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
  const det = inspectSteps(w, belt(w).querySelector(`li[data-key="sample:${card.card}"]`));
  const finding = det.querySelector(':scope > details.tl-earlier .review-findings > .output-finding');
  assert.match(finding.querySelector('.finding-sorted').textContent, /Filed as a follow-up: #100102$/, 'the earlier attempt\'s review row');
  const link = finding.querySelector('.finding-sorted > .issue');
  assert.equal(link && link.textContent, '#100102', 'it names the issue the retry filed, not the one the earlier attempt filed and the engine withdrew');
});
