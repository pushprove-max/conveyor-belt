// SPDX-License-Identifier: Apache-2.0
// Issue 407, from the Board's user-experience audit, on Control Tower v2's page (index.html): Needs you, in the Action
// Dock, is the one home for what needs the owner, every button that changes real work follows one guard rule, every
// action shows its result at once, a blocked card leads with why it failed, and a push failing while it is tried again
// is said under Needs you's tick. Each case names the bug it catches. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs. A page loads only the panels its case reads (boot's `list`): it then evaluates and
// frames fewer panels than a page of every panel.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, trackOf, counts, act, record, clone, cases, P, LIST, TAB, family, countTiles } from './dashboard-view.helpers.mjs';
import { v2, shown, showAt } from './dashboard-view.ct2-helpers.mjs';
const test = cases(import.meta.url);

// Needs you as the dock shows it (shown() throws when the page hides the panel).
const needs = (w) => shown(w, 'needs');
const blockedRow = (w, card = 'c2-13') => needs(w).querySelector(`li[data-key="blocked:${card}"]`);
// A blocked card's lines, in order, from the first under its head: what the owner reads first.
const lines = (li) => Array.from(li.children).slice(1).map((x) => (x.tagName === 'DETAILS' ? x.querySelector('summary').textContent : x.textContent));
// A page with Needs you alone and the snapshot d.
const needsPage = (d) => { const w = v2({ list: ['needs'] }); deliver(w, d); return w; };
// The rows of the folded findings under a blocked card's first one.
const moreRows = (w) => Array.from(blockedRow(w).querySelectorAll(':scope > details.block-more .output-finding'));
// The snapshot with the first blocked card's reason, and more of its keys.
const withReason = (reason, more = {}) => { const d = full(); Object.assign(d.panels.needs.data.cards.blocked[0], { reason, ...more }); return d; };

// Bug: a blocked card's headline was where it stopped ("Failed at Test (step 3 of 6)"); the cause was in hover text,
// in "Every step" or behind "Show output", or raw tool output cut off after about 90 letters before the part that says
// what broke; and the advice was a command ("conveyor.sh retry 12") beside the Retry button.
test('v2 Needs you: a blocked card leads with why it failed in one sentence and its first failing test; the rest is one click below', () => {
  const d = full();
  const tests = trackOf('+++!..', '', {
    records: [{ name: 'tests failed', state: 'failed', sec: 90, failures: { of: 41, files: [{ file: 'web/pay.test.ts', cases: [{ name: 'pays once', line: 'FAIL [pays once]: expected 1, got 2' }, { name: 'refunds', line: 'FAIL [refunds]: expected 0, got 1' }] }], timeout: null } }],
  });
  Object.assign(d.panels.needs.data.cards.blocked[0], { reason: 'tests: the changed tests failed again after their one fix round (exit 1); nothing landed.\nFAIL web/pay.test.ts', track: tests, tail: 'FAIL web/pay.test.ts' });
  const review = trackOf('+!....', '');
  d.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c3-14', issue: 14, title: 'Pay page', url: null, since: d.panels.needs.data.cards.blocked[0].since,
    reason: 'review: three rounds said NO-GO; the card stops', track: review, reviews: [1, 2, 3].map((round) => ({ round, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) })) });
  d.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c4-15', issue: 15, title: 'Pay rules', url: `${P}/15`, since: d.panels.needs.data.cards.blocked[0].since,
    reason: 'build: `make pay` failed at web/pay.ts:12. Nothing landed.' });
  const w = needsPage(d);
  const t = blockedRow(w);
  // The reason first, as parts (parts/app-track.js saidEl): the Tests failed chip, the count and the cases' names.
  const lead = t.children[1];
  assert.deepEqual([lead.classList.contains('why-said'), lead.querySelector('.chip').textContent, countTiles(lead), Array.from(lead.querySelectorAll('code'), (c) => c.textContent)],
    [true, 'Tests failed', ['2 tests'], ['pays once', 'refunds']], 'the reason first');
  assert.equal(t.querySelector('details.why'), null, 'the explanation is not folded');
  // Bug #472: the failing cases and their first failure lines were behind a tap; the first is shown.
  const cases = (el) => Array.from(el.querySelectorAll('.why-block .test-case'), (x) => x.textContent);
  assert.deepEqual(cases(t.querySelector(':scope > .why-block')), ['pays onceexpected 1, got 2'], 'the first failing case, with its first failure line, without a click');
  // Bug #501: the rest of it pushed the buttons down; it is one click below them, what Retry does, then the output.
  const more = t.querySelector(':scope > details.block-more');
  assert.deepEqual(cases(more), ['pays onceexpected 1, got 2', 'refundsexpected 0, got 1'], 'every failing case in the full reason');
  assert.deepEqual(lines(more).slice(1, 3), ['Retry puts #13 back in the queue, and a new card builds it in its turn.', 'Show output']);
  // Bug: the Retry hint named the issue as plain text; it is a link to the issue's page.
  const linkOf = (el) => Array.from(el.querySelectorAll('a.fact-issue'), (a) => [a.textContent, a.getAttribute('href')]);
  assert.deepEqual(linkOf(more.querySelector('.retry-does')), [['#13', `${P}/13`]], 'the issue in the Retry hint is a link');
  // Bug: the stopped step lost its count, or showed a run time the step does not have: the chip, then "Step 4 of 6"
  // as a measure, and no "Ran for" for a step with no time.
  assert.deepEqual(Array.from(more.querySelector('.stopped').children, (x) => x.textContent), ['Failed at Test', 'Step4 of 6 '], 'where it stopped comes after');
  assert.doesNotMatch(needs(w).textContent, /conveyor\.sh/, 'no command where a button does it');
  assert.equal(lines(blockedRow(w, 'c3-14'))[0], 'Review asked for changes three times');
  // Bug #437: a blocked card's reason showed its raw backticks and its file paths as plain text, unlike a declined
  // finding's reason: its code span and path are set apart, the path links to its line, and the whole reason is in a
  // block labelled "Why it blocked, in full".
  const f = blockedRow(w, 'c4-15'), href = `https://github.com/example/sample-project/blob/HEAD/web/pay.ts#L12`;
  const code = (el) => Array.from(el.querySelectorAll('code.why-code'), (c) => c.textContent);
  assert.deepEqual(code(f.querySelector('.why-said')), ['make pay', 'web/pay.ts:12'], 'the lead sentence sets its code and path apart');
  assert.equal(f.querySelector('.why-said a').getAttribute('href'), href, "the lead sentence's path links to its line");
  const box = f.querySelector('.why-block');
  assert.equal(box.querySelector('.why-label').textContent, 'Why it blocked, in full');
  assert.deepEqual(code(box.querySelector('.why-full')), ['make pay', 'web/pay.ts:12'], 'the whole reason sets its code and path apart');
  assert.equal(box.querySelector('.why-full a').getAttribute('href'), href, "the whole reason's path links to its line");
  assert.equal(box.querySelector('.why-full').textContent, 'build: make pay failed at web/pay.ts:12. Nothing landed.', 'the reason as written, without its backticks');
});

// Bug #472: a blocked card showed "Review asked for changes twice" and kept the unresolved finding behind a tap. The
// finding is shown with its level, linked place, claim and proof; a reason over 12 lines shows 12 and "Show all".
test('v2 Needs you: a review block shows its unresolved finding, and a long reason shows 12 lines and Show all', () => {
  const d = full(), b = d.panels.needs.data.cards.blocked, since = b[0].since;
  // Bug: a finding with the cleanup mark after its level and review id lost its linked place.
  b[0].reason = 'the fix for [P1] [E1][cleanup] conveyor/lib/card.sh:52 The loop never stops. Proof: it spins on `x` did not hold after 1 round';
  b.push({ repo: 'sample', card: 'c5-16', issue: 16, title: 'T16', url: `${P}/16`, since, reason: Array.from({ length: 30 }, (_, i) => `line ${i + 1}`).join('\n') });
  const w = needsPage(d);
  const f = blockedRow(w).querySelector(':scope > .why-block .output-finding');
  assert.equal(f.querySelector('.chip').textContent, 'P1', 'the level badge');
  // Bug it catches: the finding's [E1] id was read past and dropped, never drawn as a chip beside its level.
  assert.deepEqual(Array.from(f.querySelectorAll('.finding-head > .chip'), (c) => c.textContent), ['P1', 'E1'], `the reason ${b[0].reason}: its level and its E1 id are chips`);
  assert.equal(f.querySelector('.finding-at a').getAttribute('href'), 'https://github.com/example/sample-project/blob/HEAD/conveyor/lib/card.sh#L52', 'the place links to its line');
  assert.equal(f.querySelector('.finding-claim').textContent, 'The loop never stops.');
  assert.equal(f.querySelector('.finding-proof-text').textContent, 'it spins on x', 'the proof, without a click');
  const long = blockedRow(w, 'c5-16'), count = () => long.querySelector('.why-full').textContent.split('\n').length;
  assert.equal(count(), 12, 'the first 12 lines');
  long.querySelector('.show-all').click();
  assert.equal(count(), 30, 'Show all shows the rest');
  assert.equal(long.querySelector('.show-all'), null);
});

// Bug #878: the note that a land-branch card's change is already on main was put at the end of its reason, so a review
// block lost its finding panel (its reason no longer ended "did not hold after N rounds"). The note is its own line,
// from the snapshot's onMain, and the finding is still drawn. A row drawn before another card landed the change was
// reused as it was, so the note never came: the next snapshot's onMain adds it to the kept row.
test('v2 Needs you: a land-branch card whose change is on main says it can be shut, beside its finding', () => {
  const d = full(), b = d.panels.needs.data.cards.blocked;
  Object.assign(b[0], { issue: 0, card: 'c2-13', reason: 'the fix for [P1] a.txt:1 The word is wrong. Proof: it says two did not hold after 1 round' });
  b.push({ ...b[0], card: 'c2-14' });
  const w = needsPage(d);
  assert.equal(blockedRow(w).querySelector('.on-main'), null, 'no note before the change is on main');
  b[0].onMain = true;
  next(w, d);
  const li = blockedRow(w);
  assert.equal(li.querySelector('.on-main').textContent, 'The change of its branch is already on main. Another card landed it. To close this card, run conveyor.sh shut c2-13.');
  assert.equal(li.querySelector(':scope > .why-block .finding-claim').textContent, 'The word is wrong.', 'the finding panel is still drawn');
  assert.equal(blockedRow(w, 'c2-14').querySelector('.on-main'), null, 'a card without onMain says nothing of main');
});

// Bug #501: a blocked row showed every finding with its full proof, where it stopped, its track and its reviews before
// its next step and buttons, so the owner scrolled to act on each card. The first finding, the next step and Retry
// come first; the other findings are in one closed <details> under them, which a new part leaves as the owner set it.
test('v2 Needs you: a blocked card shows its first finding, next step and Retry before one <details> with the other findings, kept open through a new part', () => {
  const d = withReason('the fix for [P1] a.sh:1 First wrong. Proof: p1 holds. The long rest of the proof.\n[P2] b.sh:2 Second wrong. Proof: p2\n[P2] c.sh:3 Third wrong. Proof: p3 did not hold after 1 round');
  const w = needsPage(d);
  const t = blockedRow(w), more = t.querySelector(':scope > details.block-more');
  const first = t.querySelector(':scope > .why-block .output-finding'), step = t.querySelector(':scope > .block-step'), retry = t.querySelector(':scope > .answer button[data-act="retry"]');
  assert.equal(first.querySelector('.finding-claim').textContent, 'First wrong.');
  assert.equal(first.querySelector('.finding-proof-text').textContent, 'p1 holds.', 'the first sentence of its proof above the buttons');
  const order = [first, step, retry, more];
  order.slice(1).forEach((x, i) => assert.ok(order[i].compareDocumentPosition(x) & w.Node.DOCUMENT_POSITION_FOLLOWING, `${order[i].className} comes before ${x.className}`));
  const claims = (el) => Array.from(el.querySelectorAll('.finding-claim'), (x) => x.textContent);
  assert.deepEqual(claims(more).slice(1), ['Second wrong.', 'Third wrong.'], 'the second and third findings are in the <details>');
  assert.equal(more.querySelector('.finding-proof-text').textContent, 'p1 holds. The long rest of the proof.', 'with the full proof');
  assert.deepEqual(Array.from(t.querySelectorAll('.finding-claim')).filter((x) => !more.contains(x)).map((x) => x.textContent), ['First wrong.'], 'and not above it');
  assert.equal(more.open, false, 'closed at first');
  more.open = true;
  // The new part says the host took its Retry: the row's key changes, so the row is drawn anew (a part equal to the
  // last one is not drawn at all, and a row of the same key is reused, so neither proves the state is carried).
  d.panels.needs.data.retried = [{ repo: 'sample', card: 'c2-13', issue: 13 }];
  next(w, d);
  const again = blockedRow(w, 'c2-13:retried');
  assert.notEqual(again, t, 'the row is drawn anew');
  assert.equal(again.querySelector(':scope > details.block-more').open, true, 'a new part for the same card keeps it open');
  // Bug: the hint of a retried card named the issue as plain text; it is a link to the issue's page.
  const hint = again.querySelector('.retry-does');
  assert.equal(hint.textContent, '#13 is back in the queue. A new card builds it in its turn.');
  assert.equal(hint.querySelector('a.fact-issue').getAttribute('href'), `${P}/13`, 'the issue in the hint is a link');
});

// Bug: a repeat's block that names a new P0 first ("the fix for [P0] ...; [P1] ... did not hold after 1 round",
// card.sh cardfix(); the recorded reason is one line) drew one row, the P0, whose proof held the whole repeated P1.
// Each finding gets its own row, and the P0's proof ends where the P1 starts. Bug too: the P1's proof, which quotes
// "; [P1]" as the review wrote it, was split there into a third row.
test('v2 Needs you: a repeat block that names a new P0 first draws the P0 and the repeated P1 as two rows', () => {
  const reason = 'the fix for [P0] c.sh:1 Deletes the data. Proof: rm runs on /; [P1] a.sh:1 First wrong. Proof: it prints "a; [P1] b" did not hold after 1 round';
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['Deletes the data.', 'First wrong.'], `one row a finding for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, 'rm runs on /', `the P0 proof stops before the P1 for the reason ${reason}`);
  assert.equal(rows[1].querySelector('.finding-proof-text').textContent, 'it prints "a; [P1] b"', `the P1 proof is whole for the reason ${reason}`);
});

// Bug: a new P0 whose proof quotes "; [P1]" (as the review wrote it) was split at that quote: its proof was cut there,
// and the quote's rest drew as a false P1 row that held the repeated P1 in its proof. The join is the one outside quotes.
test('v2 Needs you: a new P0 whose proof quotes "; [P1]" is not split at the quote', () => {
  const reason = 'the fix for [P0] c.txt:1 deletes the data. Proof: it prints "kept; [P1] x"; [P1] b.txt:2 broken did not hold after 1 round';
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['deletes the data.', 'broken'], `one row a finding for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, 'it prints "kept; [P1] x"', `the P0 proof is whole for the reason ${reason}`);
});

// Bug: card.sh keeps only a P0's first 300 characters, so a long quote in its proof can lose its closing '"': every
// "; [P1]" then sat inside the open quote, and the Board split at the quoted one. The join right after the cut is it.
test('v2 Needs you: a new P0 cut inside its quote by the engine is not split at the quote', () => {
  const p0 = `[P0] c.txt:1 deletes the data. Proof: it prints "kept; [P1] ${'x'.repeat(300)}"`.slice(0, 300);
  const reason = `the fix for ${p0}; [P1] b.txt:2 broken did not hold after 1 round`;
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['deletes the data.', 'broken'], `one row a finding for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, p0.slice(p0.indexOf('it prints')), `the P0 proof is whole for the reason ${reason}`);
});

// Bug: the cut can also take a code span's closing backtick: the open run was read as text, so the "; [P1]" inside the
// span looked outside quotes and the Board split there, before the cut and the real join.
test('v2 Needs you: a new P0 cut inside its code span by the engine is not split in the span', () => {
  const p0 = `[P0] c.txt:1 deletes the data. Proof: it prints \`kept; [P1] ${'x'.repeat(300)}\``.slice(0, 300);
  const reason = `the fix for ${p0}; [P1] b.txt:2 broken did not hold after 1 round`;
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['deletes the data.', 'broken'], `one row a finding for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, p0.slice(p0.indexOf('it prints')), `the P0 proof is whole for the reason ${reason}`);
});

// Bug: the '"' inside a code span before the quote was counted as a quote, so the quoted "; [P1]" looked outside quotes
// and the Board split there, before the engine's 300-character cut and the real join.
test('v2 Needs you: a new P0 with a \'"\' in a code span before a cut quote is not split at the quote', () => {
  const p0 = `[P0] c.txt:1 deletes the data. Proof: it prints \`"\` then "kept; [P1] x${'x'.repeat(300)}"`.slice(0, 300);
  const reason = `the fix for ${p0}; [P1] b.txt:2 broken did not hold after 1 round`;
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['deletes the data.', 'broken'], `one row a finding for the reason ${reason}`);
  // The code span draws as a code element, without its backticks.
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, p0.slice(p0.indexOf('it prints')).replace(/`/g, ''), `the P0 proof is whole for the reason ${reason}`);
});

// Bug: each backtick flipped the code span, so two backticks each side of the '"' closed the span twice and the '"'
// opened a quote: the quoted "; [P1]" looked outside quotes and the Board split there, before the cut.
test('v2 Needs you: a new P0 with a \'"\' in a two-backtick code span before a cut quote is not split at the quote', () => {
  const p0 = `[P0] c.txt:1 deletes the data. Proof: it prints \`\`"\`\` then "kept; [P1] x${'x'.repeat(300)}"`.slice(0, 300);
  const reason = `the fix for ${p0}; [P1] b.txt:2 broken did not hold after 1 round`;
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['deletes the data.', 'broken'], `one row a finding for the reason ${reason}`);
  // The text renderer draws the two-backtick span as one code element "\"", with no backtick left as text.
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, p0.slice(p0.indexOf('it prints')).replace('``"``', '"'), `the P0 proof is whole for the reason ${reason}`);
});

// Bug: a single repeated P0 whose proof quotes "; [P1]" (cardfix() joins nothing) drew as two rows, split at the
// quote: with no join outside quotes, the first quoted marker was taken as the join.
test('v2 Needs you: a single repeated P0 whose proof quotes "; [P1]" draws as one row', () => {
  const reason = 'the fix for [P0] c.txt:1 deletes the data. Proof: it prints "kept; [P1] x" did not hold after 1 round';
  const rows = moreRows(needsPage(withReason(reason)));
  assert.equal(rows.length, 1, `one row for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, 'it prints "kept; [P1] x"', `the proof is whole for the reason ${reason}`);
});

// Bug: the same P0 with the marker in single quotes still drew as two rows: only '"' and '`' were taken as quotes.
test("v2 Needs you: a single repeated P0 whose proof quotes '; [P1]' in single quotes draws as one row", () => {
  const reason = "the fix for [P0] c.txt:1 deletes the card's data. Proof: it prints 'kept; [P1] x' did not hold after 1 round";
  const rows = moreRows(needsPage(withReason(reason)));
  assert.equal(rows.length, 1, `one row for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, "it prints 'kept; [P1] x'", `the proof is whole for the reason ${reason}`);
});

// Bug: a '\"' inside the P0's quoted proof was taken as its closing '"', so the quoted "; [P1]" after it split the
// single repeated P0 into a false second row.
test('v2 Needs you: a single repeated P0 whose quoted proof has a \'\\"\' before "; [P1]" draws as one row', () => {
  const reason = 'the fix for [P0] c.txt:1 deletes the data. Proof: it runs printf "kept \\"; [P1] x" did not hold after 1 round';
  const rows = moreRows(needsPage(withReason(reason)));
  assert.equal(rows.length, 1, `one row for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, 'it runs printf "kept \\"; [P1] x"', `the proof is whole for the reason ${reason}`);
});

// Bug: a new P0 whose proof names 'Stop' in the possessive form ('Stop's) left its "'" quote open, so the join was
// taken as inside it: one row, the repeated P1 hidden in the P0's proof.
test("v2 Needs you: a new P0 whose proof has a quoted name in the possessive form is still split from the repeated P1", () => {
  const reason = "the fix for [P0] c.sh:1 Deletes the data. Proof: 'Stop's response says the suite ended.; [P1] a.sh:1 First wrong. Proof: it fails did not hold after 1 round";
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['Deletes the data.', 'First wrong.'], `one row a finding for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, "'Stop's response says the suite ended.", `the P0 proof stops before the P1 for the reason ${reason}`);
});

// Bug: a new P0 that cites a '"' in a code span left an odd count of '"' before the join, so the join was taken as
// inside a quote: one row, the repeated P1 in the P0's proof. A mark inside another quote is text.
test('v2 Needs you: a new P0 that cites a \'"\' in a code span is still split from the repeated P1', () => {
  const reason = 'the fix for [P0] c.sh:1 Deletes the data. Proof: A row containing `"` clears the file.; [P1] a.sh:1 First wrong. Proof: it fails did not hold after 1 round';
  const rows = moreRows(needsPage(withReason(reason)));
  assert.deepEqual(rows.map((r) => r.querySelector('.finding-claim').textContent), ['Deletes the data.', 'First wrong.'], `one row a finding for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, 'A row containing " clears the file.', `the P0 proof stops before the P1 for the reason ${reason}`);
});

// Bug: a single repeated finding whose proof quotes "; [P2]" drew as two rows, split there: only the engine's join of
// a new P0 (a reason that starts with [P0]) is split at "; ".
test('v2 Needs you: a repeated finding whose proof quotes "; [P2]" draws as one row', () => {
  const reason = 'the fix for [P1] a.sh:1 First wrong. Proof: The output reads "passed; [P2] a.sh:1 wrong". did not hold after 1 round';
  const rows = moreRows(needsPage(withReason(reason)));
  assert.equal(rows.length, 1, `one row for the reason ${reason}`);
  assert.equal(rows[0].querySelector('.finding-proof-text').textContent, 'The output reads "passed; [P2] a.sh:1 wrong".', `the proof is whole for the reason ${reason}`);
});

// Bug #456: every block ended "Fix the cause. Then press Retry.", though for a review, test or no-result block Retry is
// the fix and nothing on the Board fixes anything first. Each kind's last line names its step; the review block's
// finding holds words of other kinds ("sign-in", "depends on"), which do not change its kind.
test('v2 Needs you: a blocked card\'s last line names the step its kind of block takes', () => {
  const d = full(), b = d.panels.needs.data.cards.blocked, since = b[0].since;
  const add = (card, issue, reason) => b.push({ repo: 'sample', card, issue, title: `T${issue}`, url: `${P}/${issue}`, since, reason });
  b.length = 0;
  add('c1-21', 21, 'the fix for [P1] web/pay.ts:3 the total depends on the sign-in state did not hold after 2 rounds');
  add('c1-22', 22, 'tests: the changed tests failed again after their one fix round (exit 1); nothing landed.\nFAIL sign-in.test.ts');
  add('c1-23', 23, 'its process ended without a result in its build step');
  add('c1-24', 24, "build: Claude Code's own sign-in expired (exit 1): run claude /login, then conveyor.sh control resume");
  const w = needsPage(d);
  const step = (card) => blockedRow(w, card).querySelector('.block-step').textContent;
  const retry = 'Retry: a new session gets the open finding (or the failing tests) and starts from the kept work.';
  assert.equal(step('c1-21'), retry, 'a review block: Retry is the fix');
  assert.doesNotMatch(blockedRow(w, 'c1-21').textContent, /Fix the cause/, 'nothing to fix before Retry on a review block');
  assert.equal(step('c1-22'), retry, 'a test block: Retry is the fix');
  assert.equal(step('c1-23'), retry, 'a no-result block: Retry is the fix');
  assert.equal(step('c1-24'), 'Sign in again on the build machine, as the reason says. Then press Retry.', 'a sign-in block: what to do, then Retry');
  // Bug: these two got the fallback, which told the owner to wait for the conflict to clear (Retry ports the kept
  // patch while it stands) and gave a review's NO-GO of ALREADY-DONE no review step. (Five rows show at a time.)
  b.length = 0;
  add('c1-25', 25, 'rebase onto main conflicts: error: patch failed: a.txt:1');
  add('c1-26', 26, 'the session made no change and said that main already fixes the issue. The reviewer says that main does not do what the issue asks. [P1] a.txt:1 wrong word');
  add('c1-27', 27, 'push: the remote refused the branch.');
  add('c1-28', 28, "the second session, told the reviewer's findings, made no change and said that main already fixes the issue. The reviewer says that main does not do what the issue asks. [P1] a.txt:1 wrong word");
  next(w, d);
  // Bug: the step promised the kept change on an issue rewritten since its review, which a retry builds from nothing;
  // then it promised a build from nothing where the kept change applies to main again, which a retry builds on.
  assert.equal(step('c1-25'), "Retry: a new session brings the kept change onto main as it is now. If the issue's section of what customers or staff will see changed since the review, and the kept change no longer applies to main, the new card builds the issue from nothing.", 'a landing conflict: Retry is the fix');
  // Bug: both promised kept work, which an ALREADY-DONE session, or a block before any change, does not leave.
  assert.equal(step('c1-26'), "Retry: a new session gets the reviewer's finding and builds the issue.", 'a review that rejects ALREADY-DONE is a review block, with no kept work');
  // Bug (#2805): the block after the card's one rebuild names that second session, and got the fallback step.
  assert.equal(step('c1-28'), step('c1-26'), 'a review that rejects ALREADY-DONE after the rebuild is a review block too');
  assert.match(step('c1-27'), /^Blocked because: .+\. Retry starts a new card, from the kept work if there is any\.$/, 'any other block names its reason');
  assert.doesNotMatch(step('c1-27'), /no longer stands|wait|first/i, 'the fallback asks for nothing before Retry');
});

// Bug #456: a card already retried stayed Blocked, with Retry, until its new card was picked (the snapshot that drops
// it can take long after a retry). Its own card in the retried records shows it waiting, with no Retry; an issue whose
// earlier card was retried and whose newer card blocked again stays Blocked.
test('v2 Needs you: a blocked card its host gave back shows "Retried, waiting for its turn" and no Retry', () => {
  const d = full(), n = d.panels.needs.data;
  n.cards.blocked.push({ repo: 'sample', card: 'c5-14', issue: 14, title: 'Again', url: `${P}/14`, since: n.cards.blocked[0].since, reason: 'tests failed twice' });
  n.retried = [{ repo: 'sample', card: 'c2-13', issue: 13 }, { repo: 'sample', card: 'c4-14', issue: 14 }];
  const w = needsPage(d);
  const gone = needs(w).querySelector('li[data-key="blocked:c2-13:retried"]');
  assert.ok(gone, 'the retried card is drawn as retried');
  assert.equal(gone.querySelector('.row-main .chip').textContent, 'Retried, waiting for its turn');
  assert.doesNotMatch(gone.querySelector('.row-main').textContent, /Blocked/);
  assert.equal(gone.querySelector('button[data-act="retry"]'), null, 'no Retry for a card already retried');
  const again = blockedRow(w, 'c5-14');
  assert.equal(again.querySelector('.row-main .chip').textContent, 'Blocked', 'a newer card of a retried issue is blocked');
  assert.ok(again.querySelector('button[data-act="retry"]'));
});

// Bug: a card whose tests failed, and whose fix of them then failed ("fix: …"), led with the earlier run's failing
// test names, as if they were why it stopped.
test('v2 Needs you: a blocked card leads with why it stopped, not with an earlier test run\'s names', () => {
  const track = trackOf('+++!..', '', {
    records: [{ name: 'tests failed', state: 'failed', sec: 90, failures: { of: 41, files: [{ file: 'web/pay.test.ts', cases: [{ name: 'pays once', line: '' }] }], timeout: null } },
      { name: 'stopped', state: 'failed', sec: 5, why: 'fix: the session ended with no commit.' }],
  });
  const w = needsPage(withReason('fix: the session ended with no commit.', { track }));
  assert.equal(lines(blockedRow(w))[0], 'fix: the session ended with no commit.', 'the fix that failed is the cause');
});

// Bug (R1): a card the project's checks stopped has a failed run of {of: 0, files: [{file: <the check command>, cases: []}]}:
// Needs you led with "1 of 0 test files failed" and the command as a test file, and the ShellCheck line that says what
// broke was left out of the lead (it was in the reason's text only).
test('v2 Needs you: a card the project\'s checks stopped leads with their output, never "1 of 0"', () => {
  const track = trackOf('+++!..', '', {
    records: [{ name: 'tests failed', state: 'failed', sec: 3, failures: { of: 0, files: [{ file: 'bash .conveyor/test-changed.sh', cases: [] }], timeout: null } }],
  });
  const reason = 'tests: the changed tests failed again after their one fix round (exit 1); nothing landed.\nIn conveyor/lib/x.sh line 12:\nSC2086 (info): Double quote to prevent globbing and word splitting.';
  const row = blockedRow(needsPage(withReason(reason, { track })));
  const lead = Array.from(row.querySelectorAll('.why-block')).filter((b) => !b.closest('details.block-more')).map((b) => b.textContent).join('\n');
  assert.match(lead, /SC2086 \(info\): Double quote/, 'the ShellCheck line is in the lead, not only under "The full reason and every step"');
  assert.doesNotMatch(row.textContent, /1 of 0/);
});

// Bug (E1 of its review): a test file that failed with no case named (a Python test file) has "of" above 0; clearing
// its failures as the checks' record left the lead without the failed file.
test('v2 Needs you: a failed test file that names no case keeps its file in the lead', () => {
  const track = trackOf('+++!..', '', {
    records: [{ name: 'tests failed', state: 'failed', sec: 3, failures: { of: 4, files: [{ file: 't.py', cases: [] }], timeout: null } }],
  });
  const w = needsPage(withReason('tests: the changed tests failed again after their one fix round (exit 1); nothing landed.', { track }));
  assert.match(blockedRow(w).textContent, /1 of 4 test files failed[\s\S]*t\.py/);
});

// Bug: a failed file with no case named carries the place its failure names (at), and the Board showed only the file.
test('v2 Needs you: a failed test file that names no case shows the place its failure names', () => {
  const track = trackOf('+++!..', '', {
    records: [{ name: 'tests failed', state: 'failed', sec: 3, failures: { of: 4, files: [{ file: 't.py', cases: [], at: 't.py:3: assert x' }], timeout: null } }],
  });
  const w = needsPage(withReason('tests: the changed tests failed (exit 1); nothing landed.', { track }));
  assert.equal(blockedRow(w).querySelector('.test-file .test-case-line').textContent, 't.py:3: assert x');
});

// Bug (#1884 review, F2): a file its own time limit stopped is only in ownLimit (fileeach() logs it `-- timeout`, not
// `-- FAIL`), so a run whose only failure it was led with no file and no Timed out.
test('v2 Needs you: a test file its own time limit stopped leads as a Timed out file', () => {
  const track = trackOf('+++!..', '', {
    records: [{ name: 'tests failed', state: 'failed', sec: 3, failures: { of: 4, files: [], timeout: null, ownLimit: ['tests/hang.test.sh'] } }],
  });
  const w = needsPage(withReason('tests: the changed tests failed (exit 1); nothing landed.', { track }));
  const file = blockedRow(w).querySelector('.test-file');
  assert.ok(file, `no test file row for the ownLimit failures: ${blockedRow(w).textContent}`);
  assert.equal(file.querySelector('.test-file-name').textContent, 'tests/hang.test.sh');
  assert.equal(file.querySelector('.chip').textContent, 'Timed out');
});

// Bug: a card whose first review said NO-GO and whose second review session then failed ("review 2: review failed
// (exit 3; …)", track at Review) led with "Review said NO-GO once", hiding that the review itself broke.
test('v2 Needs you: a review session that failed after an earlier NO-GO leads with its own failure', () => {
  const reason = 'review 2: review failed (exit 3; 124 is the 900s timeout)\nerror: the model refused';
  const w = needsPage(withReason(reason, { track: trackOf('+!....', ''), reviews: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }] }));
  assert.equal(lines(blockedRow(w))[0], 'review 2: review failed (exit 3; 124 is the 900s timeout)');
});

// Bug: raw tool output was the headline, cut at the card's edge ("Push failed: exit 1 (124 is t…" on a phone) before
// the part that says what broke. A reason with no known shape leads with its first sentence, cut at a word.
test('v2 Needs you: a long reason with no known shape leads with its first sentence, cut at a word, and shows the rest without a tap', () => {
  const long = `build: the session ended with no commit ${'and it said nothing more about the files it read '.repeat(4)}before it stopped. It ran 41 minutes.`;
  const w = needsPage(withReason(long));
  const said = blockedRow(w).querySelector('.why-said').textContent;
  assert.ok(said.length <= 141 && said.endsWith('…') && long.startsWith(said.slice(0, -1)), `cut at a word: ${said}`);
  assert.equal(blockedRow(w).querySelector('.why-full').textContent, long, 'the whole reason, shown without a tap');
});

// Bug: with a push failing and being retried, Health said "Failing" while Needs you showed a green tick and "Nothing
// needs you", and the card was on the belt and in Landed today at once (the collector's side is dashboard-cards.test.sh).
// Board facts as parts: the line was one sentence ("Nothing needs you. 2 pushes fail, ... A fix card (#12) is on the
// belt"), with the fix card's issue as text and no link. Bug it catches: the calm words not the one ok chip, the pushes
// not a count tile, a fix card's issue not a link to its issue, the same fix card listed twice, or more than 3 fix
// cards drawn at once with no "N more" (review E1).
test('v2 Needs you: with nothing to answer, a push failing while it is retried is a calm chip, a count tile of pushes and a link to its fix card', () => {
  const quiet = () => {
    const d = full();
    Object.assign(d.panels.needs.data, { cards: { waiting: [], blocked: [], before: [], pipeline: [] }, tests: [], engines: [], decisions: [] });
    return d;
  };
  const line = (w) => needs(w).querySelector('.needs-retrying');
  const parts = (w) => Array.from(line(w).children, (x) => [x.localName, x.className, x.textContent]);
  const ids = (w) => Array.from(line(w).querySelectorAll('.fact-names > .fact-issue'), (x) => [x.localName, x.textContent, x.getAttribute('href')]);
  const d = quiet();
  d.panels.needs.data.retrying = [{ repo: 'sample', card: 'c4-65', issue: 65, title: 'Pay page', url: `${P}/65`, fix: 69 },
    { repo: 'sample', card: 'c4-66', issue: 66, url: null, fix: 69 }, { repo: 'sample', card: 'c4-67', issue: 67, url: null, fix: 70 },
    { repo: 'sample', card: 'c4-68', issue: 68, url: `${P}/68`, fix: 71 }, { repo: 'sample', card: 'c4-72', issue: 72, url: `${P}/72`, fix: 73 }];
  const w = needsPage(d);
  assert.equal(needs(w).dataset.state, 'empty');
  assert.equal(line(w).getAttribute('role'), 'status');
  assert.deepEqual(parts(w), [
    ['span', 'chip chip-ok', 'Nothing needs you'],
    ['span', 'fact-count fact-warn', '5pushes fail, tried again'],
    ['span', 'fact-label', 'Fix cards'],
    ['span', 'fact-names', '#69#70#711 more'],
    ['span', 'chip chip-info', 'on the belt']], line(w).outerHTML);
  assert.deepEqual(ids(w), [['a', '#69', `${P}/69`], ['span', '#70', null], ['a', '#71', `${P}/71`]], 'the first 3 fix cards, each a link when its push gives the repository');
  line(w).querySelector('button.fact-more').click();
  assert.deepEqual(ids(w).slice(3), [['a', '#73', `${P}/73`]], '"1 more" opens the fourth, with its own link');
  assert.equal(line(w).querySelectorAll('.chip-ok').length, 1, '"Nothing needs you" is the one calm chip');
  const one = quiet();
  one.panels.needs.data.retrying = [{ repo: 'sample', card: 'c4-65', issue: 65, url: `${P}/65`, fix: 69 }];
  next(w, one);
  assert.deepEqual(parts(w).map((x) => x[2]), ['Nothing needs you', '1push fails, tried again', 'Fix card', '#69', 'on the belt']);
  assert.equal(line(w).querySelector('button'), null, 'one fix card: no "N more"');
  const two = quiet();
  two.panels.needs.data.retrying = [{ repo: 'sample', card: 'c4-65', issue: 65, fix: null }, { repo: 'widgetshop', card: 'c5-7', issue: 7, fix: null }];
  next(w, two);
  assert.deepEqual(parts(w).map((x) => x[2]), ['Nothing needs you', '2pushes fail, tried again'], 'no fix card: no label and no link');
  next(w, quiet());
  assert.equal(needs(w).querySelector('.needs-retrying'), null, 'nothing failing: the tick alone');
});

// The Board (Queue's Held & Queued), its loop bar (Live Floor's On the Belt) and Rules, each shown as a user shows
// it, and an issue's card on the Board.
const board = (w) => shown(w, 'board');
const loopP = (w) => shown(w, 'board-loop');
const rulesP = (w) => shown(w, 'rules');
const bcard = (w, n) => board(w).querySelector(`.bcard[data-issue="${n}"]`);
const note = (w) => board(w).querySelector('.board-note').textContent;

// Bug: Hold, Release and Move acted on one click with no way back, and their line said "within a minute" where
// others said "with the next snapshot" or "at the next reading". Each now acts on one click; its line says "in about a
// minute" and has Undo, which sends the opposite change once.
test('v2 Queue and Live Floor: Hold, Queue, Move and Pause act on one click, and the line that says so has Undo', async () => {
  const w = v2({ list: ['board', 'board-loop'], query: '?tab=overview&view=board' });
  const d = full();
  deliver(w, d);
  // at: the panel the action was done in, whose line has its Undo.
  const undo = async (body, at = board) => { act(at(w), 'undo').click(); await settle(); assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { ...body, repo: 'sample' } }]); };
  act(bcard(w, 21), 'hold').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'hold', args: ['21'], repo: 'sample' } }]);
  // The build machine's reply is shown only when the action failed (issue 415).
  assert.equal(note(w), 'Done. The Board shows it in about a minute. Undo');
  await undo({ action: 'release', args: ['21'] });
  // Release is "Queue", the one word for an issue joining the queue.
  assert.equal(act(bcard(w, 76), 'release').textContent, 'Queue');
  w.reply = record({ held: [] });
  act(bcard(w, 76), 'release').click();
  await settle();
  w.posts.splice(0);
  assert.equal(note(w), 'Done. The Board shows it in about a minute. Undo');
  w.reply = null;
  await undo({ action: 'hold', args: ['76'] });
  // A move: Undo sends the order as the record had it; with no pins before, it unpins what the move pinned, as the
  // engine refuses an order with no issues (#1798).
  next(w, full());
  const was = (d.panels.board.data.control.order || []).map(String);
  act(bcard(w, 22), 'up').click();
  await settle();
  const moved = w.posts.splice(0)[0].body;
  assert.deepEqual([moved.action, moved.args.slice(0, 2)], ['order', ['--was', JSON.stringify(was)]], 'Move up of #22: an order that names the pins it was worked out from');
  await undo(was.length ? { action: 'order', args: was } : { action: 'unpin', args: moved.args.slice(2) });
  act(loopP(w), 'pause').click();
  await settle();
  w.posts.splice(0);
  await undo({ action: 'resume', args: [] }, loopP);
  assert.equal(act(loopP(w), 'stop').dataset.guard, undefined, 'Stop now has its own second click');
  assert.ok(act(loopP(w), 'stop').classList.contains('btn-final'), 'and looks like a button that cannot be undone');
});

// Bug: Undo was sent to the project on screen when it was pressed: a card held in one project, another project
// picked, and Undo released that number in the other project. It goes to the project the change was made in; on
// Rules, it is refused until that project is picked again, then sent there. On v2 the project is picked by Show, the
// strip's Scope. This file tests the Undo of .claude/dashboard/panels/rules.js too, so a change to it selects this
// file (.conveyor/test-changed.sh).
test('v2 Queue and Rules: Undo pressed after another project is picked goes to the project the change was made in', async () => {
  const two = () => {
    const d = full();
    d.panels.machine.data.repos = ['sample', 'widgetshop'];
    Object.assign(d.panels.board.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(d.panels.board.data), repo: 'widgetshop' } } });
    Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(d.panels.rules.data), repo: 'widgetshop' } } });
    return d;
  };
  const w = v2({ list: ['machine', 'board'], query: '?tab=overview&view=board' });
  deliver(w, two());
  showAt(w, 'sample');
  act(bcard(w, 21), 'hold').click();
  await settle();
  w.posts.splice(0);
  showAt(w, 'widgetshop');
  act(board(w), 'undo').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'release', args: ['21'], repo: 'sample' } }]);
  const r = v2({ list: ['machine', 'rules'], query: '?tab=rules&view=rules' });
  deliver(r, two());
  showAt(r, 'sample');
  act(rulesP(r), 'judge-on').click();
  await settle();
  r.posts.splice(0);
  showAt(r, 'widgetshop');
  // Rules refuses it rather than sending it (issue 448): nothing goes to widgetshop, and the line says where to undo it.
  act(rulesP(r), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(r.posts.splice(0), [], 'nothing is sent to the project on screen');
  assert.equal(rulesP(r).querySelector('.rules-note').textContent, 'Not done: that Undo is for sample; pick it to undo the change there. Undo', 'the refused Undo stays on the line for when sample is picked again');
  // With that project picked again, its last change's Undo goes to it.
  showAt(r, 'sample');
  act(rulesP(r).querySelector('.rules-top .rules-last'), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(r.posts.splice(0), [{ url: 'control', body: { action: 'judge', args: ['off'], repo: 'sample' } }]);
});

// Bug: five labels sent an issue to the queue (Release, Build this, Queue again, Queue all, Build anyway) and "Build
// this" in Declined meant "file this finding as an issue". The visible words now say Queue for every one, and "Build
// this finding (costs a build)" for the finding (issue 1883: it names the cost); none of the old words is on any tab.
// One case a tab, each loading only its tab's panels. Each case is its own test() line, as the Test step counts cases
// by those lines (.conveyor/test-changed.sh filecases()).
const queueWords = (tab) => async () => {
  const d = full();
  d.panels.needs.data.cards.pipeline = [{ repo: 'sample', issue: 41, title: 'a slow gate', cost: 'not assessed', parent: 30, since: d.panels.needs.data.cards.waiting[0].since, url: null }];
  d.panels.rules.data.control = { ...d.panels.rules.data.control, depGuard: false };
  const w = v2({ query: `?tab=${tab}`, list: LIST.filter((id) => family(id).some((x) => TAB(x) === tab)) });
  deliver(w, d);
  // The views of the panels that start collapsed are opened: a collapsed panel draws no buttons.
  if (tab === 'overview') { shown(w, 'declined'); const open = act(shown(w, 'rules-produce'), 'waits-open'); if (open && !open.disabled) open.click(); await settle(); }
  // The Release panel's "Release <version>" button makes a project release, and the Merge PR rule's "Release" choice
  // means the release merges the pull request, and the lanes editor's "Release fixes" kind names a kind of card a
  // lane may run: none of them is a card joining the queue. v2 draws Needs you in the Action Dock, outside #grid, so
  // the dock's buttons are read too: an old word on Needs you's Queue button (issue 41's pipeline row) fails here.
  const words = Array.from(w.document.querySelectorAll('#grid button, #action-dock button')).filter((b) => !b.closest('#panel-release, [data-rule="pr-merge"], .lanes')).map((b) => b.textContent);
  const FILE = 'Build this finding (costs a build)';
  for (const old of ['Release', 'Build this', 'Queue again', 'Build anyway']) assert.ok(!words.some((x) => x !== FILE && (x === old || x.startsWith(`${old} `))), `${tab}: no "${old}" button: ${words.join(' | ')}`);
  if (tab === 'overview') assert.ok(words.includes('Queue') && words.includes(FILE) && words.includes('Queue anyway'), `${tab}: ${words.join(' | ')}`);
  // Needs you's own Queue button, not another panel's, holds the positive check: a Needs you button that says
  // anything else fails here even when another panel draws a Queue button.
  const needsWords = Array.from(w.document.querySelectorAll('#action-dock #panel-needs button')).map((b) => b.textContent);
  if (tab === 'overview') assert.ok(needsWords.includes('Queue'), `${tab}: Needs you's Queue button for issue 41: ${needsWords.join(' | ')}`);
};
test('v2 every tab (overview): one word, Queue, for an issue joining the queue, and File as issue in Declined', queueWords('overview'));
test('v2 every tab (rules): one word, Queue, for an issue joining the queue', queueWords('rules'));
