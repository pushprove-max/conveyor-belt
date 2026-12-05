// SPDX-License-Identifier: Apache-2.0
// Live Floor's On the Belt on Control Tower v2 (panels/belt.js, parts/belt-inspect.js, parts/belt-reviews.js) in
// jsdom: the List | Stages toggle and the Stages board with its Push terminus, the card's note chips, the 4-tab Card
// Inspector (Steps & Timeline, Reviews, Done when, Seats & Actions), Live Activity, the Landing PR line with its
// merge control, and a card's buttons under its step track. The rules they draw from are tested with no page in dashboard-logic.ct2-belt.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, settle, full, clone, panel, trackOf, timesOf, counts, cases, pushP, act, cssAt, cssRule, countTiles } from './dashboard-view.helpers.mjs';
import { v2, live, snap, $, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
async function settled() { for (let i = 0; i < 6; i += 1) await settle(); }
const at = (s) => iso(T0 - 1000000 + s * 1000);
const R1 = '2026-01-01T00:01:00Z', R2 = '2026-01-01T00:02:00Z';
const A = '[P1] lib/a.sh:3 The guard skips an empty list. Proof: The loop reads `$1` unset.';
const B = '[P1] lib/b.sh:9 The lock is never freed. Proof: No trap removes it.';
// The seats the rule Pick settings gave c3-63: the Judge's pick in Shadow (the card runs on the project's), a clamp on
// the builder, a trial reviewer, and the weekly-limit guard's reason.
const SEATS = { mode: 'shadow', guard: 'The weekly limit guard holds the project\'s seats at 90% of the week.',
  builder: { model: 'claude-fable-5-2', effort: 'high', why: 'A wide change.', clamp: 'xhigh is over the project ceiling: high' },
  run: { reviewer: { model: 'gpt-6-astra', effort: 'low', by: 'trial' } } };

// The snapshot: c3-63 (sample) in its Land step after a lint run, a failed test run and a test step with its wait and
// run, a follow-up on lane 2 that took a slot beyond the cap and that the rule Split large issues would split in
// two; c4-5 (widgetshop) in Build; c8-8 (widgetshop) landed and waiting for its push.
function data() {
  const d = full(), cards = d.panels.belt.data.cards, c = cards[0], b = d.panels.board.data;
  Object.assign(c, { step: 'landing', lane: 2, cardKind: 'followup', followup: true, acts: ['shut'], doneWhen: { items: 3, met: 2 },
    split: { result: 'split', slices: 2 }, beyond: 'main is red', stalls: 1, live: { action: 'Bash: npm test -- --grep `belt`', turns: 3, lastOutputAt: iso(T0 - 6000) },
    reviews: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 2, 0, 0), judge: { ran: true, accepted: 2, declined: 1, outside: 1, selfheals: 0 }, survived: [{ id: 'E1', rounds: 1 }] },
      { round: 2, verdict: 'NO-GO', counts: counts(0, 1, 0, 0) }] });
  c.track = trackOf('++++>.', 'landing', { records: [{ name: 'picked', state: 'done', sec: null, at: at(0) },
    { name: 'lint', state: 'done', sec: 5, at: at(10), lint: [{ n: 1, run: 'bash .conveyor/lint-shell.sh {files}', result: 'findings', sec: 4, findings: 2 }] },
    { name: 'tests failed', state: 'failed', sec: 60, at: at(20), failures: { of: 5, timeout: { sec: 60, file: 'tests/slow.test.sh' }, files: [
      { file: 'n.test.mjs', sec: 3, cases: [{ name: 'adds', line: 'not ok 1 - adds', expected: '3', actual: '7' }] }, { file: 'tests/slow.test.sh', cases: [] }] } },
    { name: 'landing', state: 'now', sec: null }] });
  Object.assign(c.track.steps[3], { wait: 40, run: 60 });
  cards.push({ ...cards[1], card: 'c8-8', issue: 8, title: 'Pushed one', step: 'push', landed: true, acts: [], ...timesOf(),
    reviews: [{ round: 1, verdict: 'GO', counts: counts(0, 1, 0, 0) }], track: trackOf('+++++>', 'pushing') });
  Object.assign(b.review[0], { doneWhen: { items: 3, met: 2, failed: [] }, seats: SEATS });
  // Each project's cap (the Belt part's byRepo) and push facts (pushes): sample has nothing to push; widgetshop has two
  // landed commits origin lacks, c8-8's and one of a card no longer on the belt.
  Object.assign(d.panels.belt.data, { cap: 5, byRepo: { sample: { cap: 2, building: null }, widgetshop: { cap: 3, building: null } }, pushes: [
    { repo: 'sample', lastPushAt: iso(T0 - 38 * 60000), unpushed: [], suite: 'passed', landingPr: { number: 12, url: 'https://example.com/pr/12' }, checkRun: null },
    { repo: 'widgetshop', unpushed: [{ card: 'c8-8', issue: 8, sha: 'abc1234def' }, { card: 'c6-6', issue: 6, sha: 'f00ba12' }], suite: 'running', landingPr: null,
      checkRun: { name: 'nightly', done: 4, all: 10, failed: 1 } }],
  // Each project's queued and held follow-ups: sample holds one follow-up card; widgetshop has a follow-up issue queued.
  followups: [{ repo: 'sample', cards: [{ card: 'c9-h', cardKind: 'followup', held: true, waitsFor: [], rule: null, release: null }], queue: [] },
    { repo: 'widgetshop', cards: [], queue: [{ issue: 41, followup: true }] }] });
  return d;
}
function page(query = '') {
  const w = v2(query ? { query: `?tab=overview&${query}` } : { tab: 'overview' });
  deliver(w, data());
  return w;
}
const belt = (w) => panel(w, 'belt');
const row = (w, key) => belt(w).querySelector(`li[data-key="${key}"]`);
const insp = (w) => $(w, '#card-inspect');
const tabs = (w) => Array.from(insp(w).querySelectorAll('.insp-tabs [role="tab"]'), (b) => [b.textContent, b.getAttribute('aria-selected')]);
// A fold opened as a reader opens it, with the toggle the browser fires then (jsdom fires it on a later turn).
const open = (w, det) => { det.open = true; det.dispatchEvent(new w.Event('toggle')); };
const tabTo = (w, k) => insp(w).querySelector(`.insp-tabs [data-tab="${k}"]`).click();

const head = (w) => belt(w).closest('.panel');
const stagesOf = (w) => { head(w).querySelector('[data-belt-view="stages"]').click(); return belt(w).querySelector('.belt-stages'); };

// Bugs it catches: On the Belt on v2 opened in Stages (or with no toggle), a toggle that does not move the view, a
// Stages board with a column missing, a card in the wrong column; the row's beyondCap and splitNote (and its stalls)
// left as lines under the row (with Done when and seats, which v2 shows in the Inspector) in place of chips, and a
// "Waiting behind" chip that does not say what the card does while it waits.
test('List is the default; Stages shows the six columns; the row notes are chips', () => {
  const d = data();
  d.panels.belt.data.cards[1].gaveWay = 8;
  const w = v2({ tab: 'overview' });
  deliver(w, d);
  const seg = head(w).querySelector('.belt-view');
  assert.deepEqual(Array.from(seg.querySelectorAll('button'), (b) => [b.textContent, b.getAttribute('aria-pressed')]), [['List', 'true'], ['Stages', 'false']]);
  assert.deepEqual([belt(w).querySelector('.rows.belt').hidden, belt(w).querySelector('.belt-stages').hidden], [false, true]);
  // The notes are chips in the card's Inspector, never on its row (the row keeps its head, meta line, track and buttons).
  const notesOf = (k) => {
    assert.equal(row(w, k).querySelector('[data-note]'), null, `${k}: no note chip on the row`);
    row(w, k).querySelector('[data-act="inspect"]').click();
    const top = insp(w).querySelector('.insp-top');
    key(w, 'Escape', w.document.activeElement);
    return top;
  };
  const notes = Array.from(notesOf('sample:c3-63').querySelectorAll('.chip'), (x) => [x.dataset.note || '', x.textContent]).filter(([n, t]) => n || t.startsWith('Stalled'));
  assert.deepEqual(notes, [['', 'Stalled once'], ['beyond', 'beyond the cap: main is red'], ['split', 'Would have split into 2']]);
  const wait = notesOf('widgetshop:c4-5').querySelector('[data-note="gaveway"]');
  assert.deepEqual([wait.textContent, wait.dataset.tip], ['Waiting behind #8', 'It let #8 land first. While it waits, it fits its change onto main.']);
  assert.equal(belt(w).querySelector('.board-foot'), null, 'no Done when or seats under a v2 row: they are in the Inspector');
  const board = stagesOf(w);
  assert.deepEqual([belt(w).querySelector('.rows.belt').hidden, board.hidden], [true, false]);
  assert.deepEqual(Array.from(board.querySelectorAll('.stage-col'), (col) => [col.dataset.stage, Array.from(col.querySelectorAll('.pcard[data-key]:not(.pcard-push)'), (p) => p.dataset.key)]),
    [['Build', ['widgetshop:c4-5']], ['Review', []], ['Fix', []], ['Test', []], ['Land', ['sample:c3-63']], ['Push', []]]);
  assert.match(board.querySelector('[data-stage="Land"] .pcard').textContent, /Card 2.*beyond the cap: main is red.*Would have split into 2/);
});

// Bugs it catches: the Push terminus counted the belt's landed rows in place of the commits origin lacks, left out a
// project with nothing to push (and its suite, Landing PR and check run), and its link opened Push & Checks on the
// project already steered, not the one clicked.
test('Stages: the Push terminus has a box a project in scope, with its unpushed commits, suite, Landing PR and check run; its link steers that project', () => {
  const w = page(), push = stagesOf(w).querySelector('.stage-push');
  assert.equal(push.querySelector('.stage-n').textContent, '2', 'the commits origin lacks, not the 1 landed card on the belt');
  const box = (repo) => push.querySelector(`.pcard-push[data-repo="${repo}"]`), chips = (repo) => Array.from(box(repo).querySelectorAll('.chip'), (c) => c.textContent);
  assert.deepEqual(chips('sample'), ['All pushed', 'Suite green', 'PR #12']);
  assert.deepEqual(chips('widgetshop'), ['2 unpushed', 'Suite running']);
  assert.equal(box('widgetshop').querySelector('.pcard-refs').textContent, '#8 abc1234, #6 f00ba12');
  assert.deepEqual([box('widgetshop').querySelector('.pcard-run-head').textContent, box('sample').querySelector('.pcard-run').hidden], ['nightly4/10', true]);
  box('widgetshop').querySelector('a.pcard-link').click();
  const at = new URL(w.location.href).searchParams;
  assert.deepEqual([at.get('view'), at.get('repo')], ['push', 'widgetshop'], 'Push & Checks of the project clicked is in the address');
  assert.ok(head(w).hasAttribute('data-ct-off'), 'On the Belt is off the page: Push & Checks shows');
});

// Bug it catches: a project with everything pushed showed "All pushed" with no last push time (Health shows the same
// record's lastPushAt), as the mockup's Push box does; and a box with commits to push that showed one too.
test('Stages: an all-pushed box says when the project last pushed, or that no push is recorded', () => {
  const w = page(), last = (repo) => stagesOf(w).querySelector(`.pcard-push[data-repo="${repo}"] .pcard-last`);
  assert.deepEqual([last('sample').hidden, last('sample').textContent], [false, 'Last push 38 min ago']);
  assert.equal(last('widgetshop').hidden, true, 'a box with unpushed commits lists them, with no last push line');
  const d = data();
  d.panels.belt.data.pushes[0].lastPushAt = null;
  next(w, d);
  assert.deepEqual([last('sample').hidden, last('sample').textContent], [false, 'No push recorded']);
});

// Bugs it catches: a Stages card with no `now:` control to its Live Activity, or no time, cost, tokens or effort; a
// card rebuilt by each snapshot, so the Inspect button its Inspector was opened from left the page (Esc then put the
// focus nowhere); and a lane chip that names the wrong one of the 7 LANE_KINDS.
test('Stages: a card has its time, cost, tokens, effort and `now:` to Live Activity, stays the same node, and names its lane\'s kind', () => {
  const w = page(), land = () => stagesOf(w).querySelector('[data-stage="Land"] .pcard');
  const card = land();
  assert.match(card.querySelector('.pcard-facts').textContent, /in this step\$1\.25 · 412k tokens$/, 'its time, cost ($1.25) and tokens');
  const d = data(); d.panels.belt.data.cards[0].effort = 'high'; next(w, d);
  assert.equal(card.querySelector('.pcard-model').textContent, 'gpt-x · high', 'its model and effort');
  const go = card.querySelector('[data-act="inspect"]');
  go.focus();
  go.click();
  next(w, data());
  assert.equal(land(), card, 'a new snapshot keeps the card');
  key(w, 'Escape', w.document.activeElement);
  assert.equal(w.document.activeElement, go, 'Esc gives the focus back to the Inspect pressed');
  card.querySelector('[data-act="live-activity"]').click();
  assert.equal($(w, '#live-activity h2').textContent, 'Live Activity: #63 (sample)');
  key(w, 'Escape', w.document.activeElement);
  const kinds = { issue: 'GitHub issues', followup: 'Review follow-ups', test: 'Test fixes', red: 'Main-red fixes', release: 'Release fixes', hand: 'Hand branches', heal: 'Self-heals' };
  const seen = Object.keys(kinds).map((k) => {
    const d = data();
    d.panels.belt.data.cards[0].cardKind = k;
    next(w, d);
    return land().querySelector(`.lane-chip.lk-${k}`).getAttribute('aria-label');
  });
  assert.deepEqual(seen, Object.values(kinds).map((n) => `Card 2: ${n}`));
});

// Bug it catches: a tap on a Stages card's chip that has a tooltip ("Waiting behind #8") opened the tooltip and then
// the card's Inspector over it, as the chip is neither a button nor a link.
test('Stages: a tap on a card\'s "Waiting behind" chip opens its tooltip, not the Inspector', () => {
  const w = v2({ tab: 'overview' }), d = data();
  d.panels.belt.data.cards[0].gaveWay = 8;
  deliver(w, d);
  const chip = stagesOf(w).querySelector('[data-stage="Land"] .pcard [data-note="gaveway"]');
  chip.click();
  assert.deepEqual([$(w, '#tip').hidden, $(w, '#tip').textContent], [false, 'It let #8 land first. While it waits, it fits its change onto main.'], 'the chip\'s tooltip');
  assert.ok(!insp(w) || insp(w).hidden, 'the Inspector stays shut after a tap on the chip');
});

// Bugs it catches: a count of the cap not cut to the project Show picks, or follow-ups counted from every project, or
// from the follow-up cards on the belt in place of those queued and held (sample's c3-63 on the belt is not one: its
// held c9-h is); and an idle project shown as the empty state with no count, no List | Stages toggle and no Push column.
test('the count and follow-ups are of the project shown; an idle project keeps its count, toggle and Push column', () => {
  assert.match(head(page()).textContent, /2 follow-ups/, 'every project: sample\'s held card and widgetshop\'s queued issue');
  const one = page('project=sample');
  assert.match(head(one).querySelector('.panel-count').textContent, /^1 of 2$/);
  assert.match(head(one).textContent, /1 follow-up(?!s)/);
  // sample goes idle: its one card leaves the belt, widgetshop's stay.
  const d = data();
  d.panels.belt.data.cards.splice(0, 1);
  next(one, d);
  assert.deepEqual([head(one).querySelector('.panel-count').textContent, Boolean(head(one).querySelector('.belt-view')), /1 follow-up(?!s)/.test(head(one).textContent)],
    ['0 of 2', true, true], 'the held follow-up is still counted with the belt empty');
  assert.equal(belt(one).querySelector('.state-empty:not([hidden]) .state-title').textContent, 'The belt is empty');
  assert.deepEqual(Array.from(stagesOf(one).querySelectorAll('.stage-push .pcard-push'), (b) => b.dataset.repo), ['sample']);
});

// Bugs it catches: no Inspector on v2, one with a tab missing or with no count, a Steps & Timeline with no Lint
// command fold, no failing Test file fold (Expected, Got, Timed out) or no wait · run split, tabs the arrow keys do not
// move, and Esc that leaves the focus nowhere. Live Activity: a `now:` line with no way to its raw command.
test('Inspect opens the 4 tabs; Steps & Timeline has the lint and test folds and wait · run; Live Activity shows the raw command', () => {
  const w = page();
  const go = row(w, 'sample:c3-63').querySelector('[data-act="inspect"]');
  go.focus();
  go.click();
  assert.equal(w.CT_OVERLAYS.kind(), 'drawer');
  assert.deepEqual(tabs(w), [['Steps & Timeline', 'true'], ['Reviews (2)', 'false'], ['Done when (2/3)', 'false'], ['Seats & Actions', 'false']]);
  const body = insp(w).querySelector('.insp-body');
  assert.ok(body.querySelector('ol.track6 .step6'), 'the step track');
  assert.match(body.querySelector('ol.track6').textContent, /✓Testwait 40 s · run 1 min▶Land/, 'the Test step\'s wait · run split');
  assert.ok(body.querySelector('details.track-detail[open] .lint-fold .lint-cmd'), 'a Lint command fold');
  const files = Array.from(body.querySelectorAll('.test-fails .test-files > li .test-file-head'), (x) => Array.from(x.children, (y) => y.textContent.trim()).slice(0, 2));
  assert.deepEqual(files, [['n.test.mjs', 'Failed'], ['tests/slow.test.sh', 'Timed out']]);
  assert.deepEqual(Array.from(body.querySelectorAll('.test-fails .finding-part'), (p) => p.dataset.part).slice(0, 3), ['Case', 'Expected', 'Got']);
  key(w, 'ArrowRight', insp(w).querySelector('.insp-tabs [data-tab="steps"]'));
  assert.equal(tabs(w)[1][1], 'true', 'the arrow key moves to Reviews');
  assert.equal(w.document.activeElement.dataset.tab, 'reviews');
  key(w, 'Escape', w.document.activeElement);
  assert.deepEqual([insp(w).hidden, w.document.activeElement], [true, go], 'Esc closes it, the focus back on Inspect');
  // "now:" is in the Inspector's live line, not on the row.
  assert.equal(row(w, 'sample:c3-63').querySelector('[data-act="live-activity"]'), null);
  go.click();
  const now = insp(w).querySelector('.insp-live [data-act="live-activity"]');
  assert.equal(now.textContent, 'now: running a command');
  now.click();
  const live = $(w, '#live-activity');
  assert.deepEqual([w.CT_OVERLAYS.kind(), live.querySelector('h2').textContent], ['modal', 'Live Activity: #63 (sample)']);
  assert.match(live.querySelector('.term-body').textContent, /Bash: npm test -- --grep belt/, 'the raw action, in the terminal box');
  live.querySelector('[data-act="open-inspector"]').click();
  assert.deepEqual([w.CT_OVERLAYS.kind(), insp(w).hidden], ['drawer', false], 'Open Card Inspector opens it in the slot');
});

// Bugs it catches: the Reviews tab without the judge's full breakdown (a zero left out), without the findings that
// came back (r.survived), or with a finding's Fix row that says the wrong one of the 7 outcomes, or nothing, to the
// reader; a finding with no Reviewed lines fold, one that does not read GET /excerpts when opened, or one a new
// snapshot (a new token count) closes.
test('Reviews: the full judge breakdown, r.survived, all 7 Fix outcomes and Reviewed lines from GET /excerpts', async () => {
  const w = page();
  const reply = (card, reviews) => ({ ok: true, status: 200, json: () => Promise.resolve({ card, reviews }) });
  w.excerptsReply = { ok: true, json: () => Promise.resolve({ excerpts: [{ review: R1, at: 'lib/a.sh:3', side: 'new', from: 3, lines: ['for x in $1'] }] }) };
  // What the Fix row of each finding of card's reviews says to the reader (GET reviews answers reviews), each fold
  // opened in its Reviews tab.
  const outcomes = async (card, reviews) => {
    w.reviewsReply = reply(card, reviews);
    row(w, card).querySelector('[data-act="inspect"]').click();
    tabTo(w, 'reviews');
    insp(w).querySelectorAll('details.review-fold').forEach((f) => open(w, f));
    await settled();
    return Array.from(insp(w).querySelectorAll('.dw-row[data-row="Fix"]'), (r) => r.textContent.replace(/^Fix/, '').trim());
  };
  assert.deepEqual(await outcomes('sample:c3-63', [
    { round: 1, time: R1, findings: [{ text: A, sort: 'accepted' }, { text: B, sort: 'accepted' }, { text: '[P2] lib/c.sh:1 A slow loop.', sort: 'declined', reason: 'not this change' },
      { text: '[P2] lib/d.sh:2 Another file leaks.', sort: 'outside', reason: 'not in the change' }, { text: '[P3] docs/x.md:4 A typo.', sort: 'selfheals', effect: 'docs', reason: 'a doc fix' }] },
    { round: 2, time: R2, findings: [{ text: '[P1] lib/e.sh:5 A new bug.', sort: 'accepted' }],
      answers: [{ id: 'E1', answer: 'holds', first: { round: 1, line: A } }, { id: 'E2', answer: 'The lock is still held.', first: { round: 1, line: B } }] }]),
  ['✓ Fix holdsFix round 1 fixed it. Review 2 says the fix holds.', '⚠ Came backReview 2 found it again.', 'None: the judge declined it.',
    'The judge found it outside the change. To be filed as a follow-up.', 'The judge sent it to the self-heals list.', 'Waiting for the next review.'],
  'round 1, then round 2 of a card still running');
  const blocks = insp(w).querySelectorAll('.insp-review');
  assert.deepEqual(Array.from(blocks[0].querySelectorAll('.insp-judge .chip'), (c) => c.textContent), ['Accepted 2', 'Declined 1', 'Outside 1', 'Self-heals 0']);
  assert.equal(blocks[1].querySelector('.insp-judge'), null, 'a review the judge did not read has no breakdown');
  assert.equal(blocks[0].querySelector('.survived').textContent, 'E1 came back after 1 fix round');
  const lines = blocks[0].querySelector('details.finding-lines');
  open(w, lines);
  await settled();
  assert.deepEqual(w.excerptsAsks, ['excerpts?repo=sample&card=c3-63']);
  assert.match(lines.querySelector('code.finding-lines-text').textContent, /3 for x in \$1/);
  const tokens = data();
  tokens.panels.belt.data.cards[0].tokens = { claude: 500000, codex: 0 };
  next(w, tokens);
  await settled();
  assert.deepEqual([lines.isConnected, lines.open], [true, true], 'a new token count keeps Reviewed lines open');
  key(w, 'Escape', w.document.activeElement);
  assert.deepEqual(await outcomes('widgetshop:c8-8', [{ round: 1, time: R1, findings: [{ text: '[P1] lib/f.sh:6 Never fixed.', sort: 'accepted' }] }]),
    ['⚠ Not fixedNo fix round came after this review.'], 'a landed card\'s last review: no fix round came');
});

// Bugs it catches: the Done when tab with no count or no check; Seats & Actions without the per-seat Judge's reason,
// Clamped:, the Shadow, trial and guard callouts; Pick for me whose Apply needs a second click (or a Save); a Stop,
// keep work that acts on one press.
test('Done when has its count; Seats & Actions has the Judge, Clamped, Shadow, trial and guard lines, a 1-click Apply and the final Stop guard', async () => {
  const w = page();
  row(w, 'sample:c3-63').querySelector('[data-act="inspect"]').click();
  tabTo(w, 'donewhen');
  assert.equal(insp(w).querySelector('.insp-body > details.board-donewhen > summary').textContent, 'Done when: 2 of 3 met');
  tabTo(w, 'seats');
  const body = insp(w).querySelector('.insp-body'), seat = (k) => body.querySelector(`.board-seat[data-seat="${k}"]`);
  const builder = Array.from(seat('builder').querySelectorAll('.why-line'), (l) => l.textContent);
  assert.deepEqual(builder, ['The Judge chose claude-fable-5-2 · high; the card does not run on it, as the rule Auto-pick models by card group is in Shadow.',
    'A wide change.', 'Clamped: xhigh is over the project ceiling: high']);
  assert.equal(seat('reviewer').querySelector('.board-seat-by').textContent, 'trial');
  assert.match(body.querySelector('.board-seats-line > .why-block[data-by="code"]').textContent, /weekly limit guard/);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ builder: { model: 'claude-opus-5-5', effort: 'high', why: 'Wide.' },
    reviewer: { model: 'gpt-6.1-sol', effort: 'low', why: 'Small.' }, judge: { model: 'claude-sonnet-5-5', effort: 'medium', why: 'Few.' } })) };
  body.querySelector('[data-act="seats-pick"]').click();
  await settled();
  w.posts.splice(0);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('set') };
  insp(w).querySelector('[data-act="seats-apply"]').click();
  await settled();
  assert.deepEqual(w.posts.map((p) => p.body.args.slice(0, 2)), [['63', 'builder'], ['63', 'reviewer'], ['63', 'judge']], 'Apply sends the three seats on one click');
  const stop = insp(w).querySelector('.card-acts [data-act="stop-card"]');
  assert.equal(stop.dataset.guard, 'final');
  w.posts.splice(0);
  stop.click();
  await settled();
  assert.deepEqual(w.posts, [], 'the first press of Stop, keep work only asks');
  // Bug it catches: each snapshot drew the Inspector's buttons anew, so the armed Stop lost its first press.
  const costs = data();
  costs.panels.belt.data.cards[0].usd = 9.5;
  next(w, costs);
  assert.equal(insp(w).querySelector('.card-acts [data-act="stop-card"]'), stop, 'a new cost keeps the armed button');
  stop.click();
  await settled();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'stop-card', args: ['c3-63'], repo: 'sample' }]);
});

// widgetshop's own Board part (as data.js holds it under others; repos: every project): its running c4-5 (issue 5)
// with a Done-when check and the seats the rule Pick settings gave it; sample's part lists its own cards alone.
const WSEATS = { mode: 'on', builder: { model: 'claude-opus-5-5', effort: 'high', why: 'A plugin change.' }, run: { builder: { model: 'claude-opus-5-5', effort: 'high', by: 'judge' } } };
function widgetshop(d) {
  const b = d.panels.board.data, c = b.building.find((x) => x.card === 'c4-5');
  b.building = b.building.filter((x) => x.repo === 'sample');
  d.panels.belt.data.cards.find((x) => x.card === 'c4-5').doneWhen = { items: 2, met: 1 };
  const part = { ...clone(b), repo: 'widgetshop', repoUrl: 'https://example.com/widgetshop', control: { ...clone(b.control), cards: {} },
    building: [{ ...c, doneWhen: { items: 2, met: 1, failed: ['D2: the `x` check fails'] }, seats: WSEATS }], review: [], waiting: [], blocked: [], landed: [] };
  delete part.others;
  return Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: part } });
}
const JUDGE = { builder: { model: 'claude-opus-5-5', effort: 'high', why: 'Wide.' }, reviewer: { model: 'gpt-6.1-sol', effort: 'low', why: 'Small.' }, judge: { model: 'claude-sonnet-5-5', effort: 'medium', why: 'Few.' } };
const inspectWidget = (w) => row(w, 'widgetshop:c4-5').querySelector('[data-act="inspect"]').click();

// Bug it catches (F3's proof): with every project shown and sample steered, the Inspector of a running widgetshop
// issue searched sample's cards alone, so Done when showed only its count and Seats & Actions had no Pick for me or
// Apply; or its pick and Apply went to sample, the project steered.
test('Inspector: a card of another project has its Done-when items, and its Pick for me and Apply act on that project', async () => {
  const d = data();
  widgetshop(d);
  const w = v2({ tab: 'overview' });
  deliver(w, d);
  inspectWidget(w);
  tabTo(w, 'donewhen');
  const dw = insp(w).querySelector('.insp-body > details.board-donewhen');
  assert.equal(dw.querySelector('summary').textContent, 'Done when: 1 of 2 met, 1 failed');
  w.donewhenReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c4-5', items: [
    { n: 1, text: 'the widget case', builder: 'D1 met: the case runs', reviewer: null },
    { n: 2, text: 'the second widget thing', builder: null, reviewer: null }] }) };
  open(w, dw);
  await settled();
  assert.deepEqual(w.donewhenAsks, ['donewhen?repo=widgetshop&card=c4-5'], 'the items are read from the card\'s own project');
  // The items themselves show in the Inspector, not only the request or an error after it.
  assert.deepEqual(Array.from(insp(w).querySelectorAll('.insp-body .board-donewhen-items > li .dw-text'), (t) => t.textContent).filter((t) => /widget/.test(t)),
    ['the widget case', 'the second widget thing'], 'the Inspector shows widgetshop\'s Done-when items');
  tabTo(w, 'seats');
  const body = insp(w).querySelector('.insp-body');
  assert.equal(body.querySelector('.board-seat[data-seat="builder"] .board-seat-by').textContent, "Judge's pick");
  w.posts.splice(0);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(JUDGE)) };
  body.querySelector('[data-act="seats-pick"]').click();
  await settled();
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('set') };
  insp(w).querySelector('[data-act="seats-apply"]').click();
  await settled();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.args.slice(0, 2), p.body.repo]),
    [['card', ['5', 'pick'], 'widgetshop'], ['card', ['5', 'builder'], 'widgetshop'], ['card', ['5', 'reviewer'], 'widgetshop'], ['card', ['5', 'judge'], 'widgetshop']]);
  assert.equal(new URL(w.location.href).searchParams.get('repo'), null, 'acting on widgetshop does not steer it');
});

// Bug it catches: the Inspector took the card's lines out of their .board-foot, which routes what a seat action says
// (S.from) and holds the line it is said on (.board-foot > .board-note), so Save with no edit said nothing there.
test('Inspector: Save of a card of another project\'s Settings, with no edit, says "Nothing changed." in the Inspector', () => {
  const d = data();
  widgetshop(d);
  const w = v2({ tab: 'overview' });
  deliver(w, d);
  inspectWidget(w);
  tabTo(w, 'seats');
  const body = () => insp(w).querySelector('.insp-body');
  body().querySelector('[data-act="seats"]').click();
  body().querySelector('[data-act="seats-save"]').click();
  assert.deepEqual(Array.from(body().querySelectorAll('.board-note'), (n) => n.textContent), ['Nothing changed.'], 'the Inspector\'s line after Save');
  assert.deepEqual(w.posts, [], 'nothing is sent');
});

// Bug it catches: on a live feed, whose snapshot holds the steered project's Board part alone, the Inspector of
// another project's card never asked for that project's part (so never showed its seats), asked again at each draw
// after the ask failed, or said nothing while it waited.
test('Inspector: on a live feed, a card of another project asks for that project\'s Board part once, and says why it did not come', async () => {
  const whole = data(), REPOS = ['sample', 'widgetshop'], part = widgetshop(whole).others.widgetshop;
  const cutOf = () => { const c = clone(whole); c.panels.board.data.others = {}; c.revs = Object.fromEntries(Object.keys(c.panels).map((k) => [k, 1])); c.revsRun = 'run-1'; return c; };
  const w = live({ tab: 'overview' }, cutOf());
  w.partBody = () => null;
  w.partError = 'the build machine did not answer';
  await settled();
  inspectWidget(w);
  tabTo(w, 'seats');
  await settled();
  const asked = () => (w.partAsks || []).filter((u) => u === 'part?repo=widgetshop&tab=overview').length;
  assert.equal(insp(w).querySelector('.board-reading').textContent, 'The Board data of widgetshop did not come: the build machine did not answer');
  tabTo(w, 'donewhen');
  tabTo(w, 'seats');
  await settled();
  assert.equal(asked(), 1, 'a failed ask is not sent again before the next snapshot');
  w.partBody = (url) => ({ panels: Object.fromEntries(['board', 'rules'].map((k) => [k, { error: null, data: k === 'board' ? { ...part, repos: REPOS, others: {} } : { ...whole.panels.rules.data, repo: 'widgetshop', repos: REPOS, others: {} } }])) });
  snap(w, cutOf());
  await settled();
  assert.equal(asked(), 2, 'the next snapshot asks again');
  assert.ok(insp(w).querySelector('.insp-body [data-act="seats-pick"]'), 'once it comes, Pick for me shows');
  assert.equal(insp(w).querySelector('.board-reading'), null);
});

// Bug it catches: the Inspector of a card that left the belt went on as if the card was there (its Stop, keep work,
// Start over and seat buttons still offered against the card that left), also when it was the last card, or a new
// snapshot with the card still on the belt said it left.
test('the Inspector says when its card left the belt, and offers no button for it', () => {
  const w = page();
  row(w, 'sample:c3-63').querySelector('[data-act="inspect"]').click();
  tabTo(w, 'seats');
  next(w, data());
  assert.deepEqual([insp(w).hidden, insp(w).querySelector('.insp-gone')], [false, null], 'still on the belt: no note');
  assert.ok(insp(w).querySelector('.card-acts [data-act="stop-card"]'), 'Stop, keep work while it is on the belt');
  const gone = data();
  gone.panels.belt.data.cards = [];
  next(w, gone);
  assert.equal(insp(w).querySelector('.insp-gone').textContent, 'This card left the belt. What shows here is as it was then.');
  assert.deepEqual(Array.from(insp(w).querySelectorAll('.insp-body button'), (b) => b.textContent), [], 'no button acts on a card that left');
  assert.ok(insp(w).querySelector('.insp-body .board-seat'), 'its seats still show');
});

// Push & Checks (?view=push): the Board's push panel (parts/board-push.js) and its check runs, on v2. The snapshot:
// one landed card not pushed, a push in progress on it at its pre-push hook, main 3 commits ahead of the remote, and a
// red full test run with one case of each of the 4 verdicts, a reuse scope and a wait for a test slot.
const SHA = 'a'.repeat(40);
const VERDICTS = [{ case: 'code.test: breaks', verdict: 'fix', issue: 101 }, { case: 'flaky.test: flips', verdict: 'flaky' },
  { case: 'net.test: fetch', verdict: 'declined', why: 'outside the code: ECONNREFUSED' }, { case: 'old.test: old', verdict: 'unconfirmed', why: 'it fails at origin too' }];
const PUSHING = { pid: 42, stage: 'hook', since: iso(T0 - 30000), started: iso(T0 - 90000), sha: SHA, log: 'logs/push-1.log', line: '3/9 passed', stale: false, cards: [{ card: 'c1-7', issue: 7 }] };
function pushData(over = {}) {
  const d = full();
  Object.assign(d.panels.board.data, { unpushed: [{ card: 'c1-7', issue: 7, since: iso(T0 - 600000) }],
    fullTest: { command: true, why: null, running: null, last: { time: iso(T0 - 60000), id: '0123456789ab', kind: 'run', sha: SHA, state: 'failed', yieldSec: 90,
      reused: { ran: ['x.test.mjs'], kept: 4, sha: SHA }, unconfirmed: [{ case: 'old.test: old' }], cases: VERDICTS } },
    pushing: PUSHING, pushLast: { time: iso(T0 - 3600000), by: 'now', started: true, sha: SHA, ok: true, ahead: 3 }, ...over });
  return d;
}
function pushPage(over) {
  const w = v2({ query: '?tab=overview&view=push' });
  deliver(w, pushData(over));
  return w;
}
const ctl = (w, k) => pushP(w).querySelector(`[data-push="${k}"]`);
const flat = (el) => el.textContent.replace(/\s+/g, ' ');

// Bugs it catches: a push in progress that drops main's commits ahead of the remote (drawn only after a push ended),
// and Push landed and Push now left on while a push holds the push lock (the host then starts no push), with no
// Cannot work now line or Auto-push note; a stale push that keeps them off, or says nothing of its process.
test('Push & Checks: a running push shows its stage, PID, time, cards, log and commits ahead, and turns the push buttons off; a stale one says so', () => {
  const w = pushPage();
  assert.ok(!pushP(w).closest('.panel').hasAttribute('data-ct-off'), 'Push & Checks shows the push panel');
  const st = ctl(w, 'landed').querySelector('.board-push-state');
  assert.equal(st.dataset.state, 'running');
  for (const s of ['Pre-push hook running on aaaaaaaaaaaa since ', ' · pid 42 · under a minute', 'Cards in this push: #7 · Push started ', '3/9 passed', 'Log: logs/push-1.log',
    'Main is still 3 commits ahead of the remote.']) assert.ok(flat(st).includes(s), `the push says ${s}: ${flat(st)}`);
  assert.deepEqual([act(pushP(w), 'push-landed').disabled, act(pushP(w), 'push-now').disabled], [true, true]);
  const why = ctl(w, 'landed').querySelector('.board-push-why');
  assert.equal(why.textContent, 'Cannot work now: a push is under way for this project.');
  assert.match(why.nextElementSibling.textContent, /^With the rule Auto-push landed cards On/, 'the Auto-push note is under the reason');
  next(w, pushData({ pushing: { ...PUSHING, stale: true } }));
  const stale = ctl(w, 'landed').querySelector('.board-push-state');
  assert.equal(stale.dataset.state, 'stale');
  assert.equal(flat(stale), 'The push on aaaaaaaaaaaa is stale: its process (pid 42) is gone and the push did not end.Log: logs/push-1.logMain is still 3 commits ahead of the remote.');
  assert.deepEqual([act(pushP(w), 'push-landed').disabled, act(pushP(w), 'push-now').disabled], [false, false], 'a stale push holds nothing: both buttons work');
});

// Bug it catches (F1's proof): a running push whose pre-push hook wrote several lines showed only the snapshot's newest
// line and the log's path, so the other lines could not be read in the panel; a tail item that is not text is left out,
// and the newest line is not drawn twice when the log's lines hold it.
test('Push & Checks: a running push shows each of the last lines of its log', () => {
  const w = pushPage({ pushing: { ...PUSHING, tail: ['lint ok', 'a.test ok', 7, '3/9 passed'] } });
  const st = ctl(w, 'landed').querySelector('.board-push-state');
  assert.deepEqual(Array.from(st.querySelectorAll('.term-box .term-body > .t-line .t-txt'), (x) => x.textContent), ['lint ok', 'a.test ok', '3/9 passed']);
  assert.equal(st.querySelector('.board-push-line'), null, 'the newest line is in the log box once');
  assert.ok(flat(st).includes('Log: logs/push-1.log'), 'the log path still shows');
});

// Bug it catches (F2's proof): with every project shown and two projects with landed cards not pushed, Push & Checks
// drew the controls of the project steered alone; or a click in the other project's controls went to the project
// steered, or armed its button; an ok Merge of its pull request left its Merge to click again (send's done is the
// project steered's alone). Once widgetshop has nothing to push or check, only sample's controls show.
test('Push & Checks: with every project shown, each project with landed cards has its own controls, and they act on it', async () => {
  const two = (un, pr = null) => {
    const d = pushData({ pushing: null }), b = d.panels.board.data;
    const ws = { ...clone(b), repo: 'widgetshop', unpushed: un, fullTest: { command: true, why: null, running: null, last: null }, landingPr: pr, pushLast: null };
    delete ws.others;
    Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: ws } });
    return d;
  };
  const w = v2({ query: '?tab=overview&view=push' });
  deliver(w, two([{ card: 'c2-9', issue: 9, since: iso(T0 - 60000) }]));
  const secs = () => Array.from(pushP(w).querySelectorAll('.board-pushes > .board-push'));
  assert.deepEqual(secs().map((s) => [s.dataset.repo, s.querySelector('.project-tag').textContent, s.querySelector('[data-push="landed"] .board-value').textContent]),
    [['sample', 'sample', '1 landed, not pushed'], ['widgetshop', 'widgetshop', '1 landed, not pushed']]);
  act(secs()[1], 'push-now').click();
  assert.equal(act(secs()[0], 'push-now').getAttribute('aria-pressed'), 'false', 'a first click in widgetshop\'s controls does not arm sample\'s');
  act(secs()[1], 'push-now').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'push-now', args: [], repo: 'widgetshop' }]);
  await settled();
  next(w, two([{ card: 'c2-9', issue: 9, since: iso(T0 - 60000) }], { number: 12, url: 'https://example.com/pr/12', cards: 1 }));
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('merged pull request #12'), headers: { get: () => null } };
  act(secs()[1], 'merge-pr').click();
  act(secs()[1], 'merge-pr').click();
  await settled();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.repo]), [['merge-pr', 'widgetshop']]);
  assert.equal(act(secs()[1], 'merge-pr'), null, 'an ok Merge of widgetshop\'s pull request takes its Merge off');
  next(w, two([]));
  assert.deepEqual(secs().map((s) => s.dataset.repo), ['sample'], 'a project with nothing to push or check has no controls while another has');
});

// sample (with landed cards unless un is []) and widgetshop (1 landed card) on the host; others: widgetshop's record
// in the part (false: a live feed's snapshot, which holds the steered project's alone); over: more of sample's record.
function twoPush(un, others = true, over = {}) {
  const d = pushData({ pushing: null, unpushed: un, fullTest: { command: true, why: null, running: null, last: null }, landingPr: null, checkRuns: [], ...over }), b = d.panels.board.data;
  const ws = { ...clone(b), repo: 'widgetshop', unpushed: [{ card: 'c2-9', issue: 9, since: iso(T0 - 60000) }] };
  delete ws.others;
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: others ? { widgetshop: ws } : {} });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  return d;
}

// Bugs it catches: a button kept by the in-place redraw sent to the project of its first draw, so after steering
// widgetshop, Push now, Run full test suite, Push anyway or Merge under sample's name acted on widgetshop; and the
// only project with something to push, under another project steered, showed its controls with no name, so they
// read as the steered project's.
test('Push & Checks: after steering, each button acts on its own section\'s project, and a lone section of another project is named', async () => {
  const w = v2({ query: '?tab=overview&view=push' }), secs = () => Array.from(pushP(w).querySelectorAll('.board-pushes > .board-push'));
  const red = { command: true, why: null, running: null, last: { time: iso(T0 - 60000), id: '0123456789ab', kind: 'run', sha: SHA, state: 'failed', cases: VERDICTS } };
  deliver(w, twoPush([{ card: 'c1-7', issue: 7, since: iso(T0 - 600000) }], true, { fullTest: red, landingPr: { number: 12, url: 'https://example.com/pr/12', cards: 1 } }));
  const steer = (r) => $(w, `#steer [data-project="${r}"]`).click();
  steer('widgetshop');
  await settled();
  assert.deepEqual(secs().map((s) => s.dataset.repo), ['sample', 'widgetshop']);
  for (const a of ['push-now', 'full-test', 'push-anyway', 'merge-pr']) {
    act(secs()[0], a).click();
    act(secs()[0], a).click();
    await settled();
  }
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args[0], p.body.repo]),
    [['push-now', undefined, 'sample'], ['full-test', undefined, 'sample'], ['full-test', 'anyway', 'sample'], ['merge-pr', '12', 'sample']]);
  steer('sample');
  next(w, twoPush([]));
  await settled();
  assert.deepEqual(secs().map((s) => [s.dataset.repo, s.querySelector('.project-tag')?.textContent]), [['widgetshop', 'widgetshop']]);
});

// Bug it catches: on a live feed, On the Belt drew Push & Checks while it was hidden (no ask for a project it lacks);
// a click on Push & Checks showed that drawing with no new draw, so it never asked for widgetshop's record.
test('Push & Checks: shown from On the Belt on a live feed, it asks at once for a project it lacks', async () => {
  const cut = twoPush([{ card: 'c1-7', issue: 7, since: iso(T0 - 600000) }], false);
  cut.revs = Object.fromEntries(Object.keys(cut.panels).map((k) => [k, 1])); cut.revsRun = 'run-1';
  const w = live({ query: '?tab=overview&view=active' }, cut), asked = () => (w.partAsks || []).filter((u) => u === 'part?repo=widgetshop&tab=overview').length;
  w.partBody = () => null;
  w.partError = 'the build machine did not answer';
  await settled();
  assert.equal(asked(), 0, 'hidden, it asks for nothing');
  $(w, '#subribbon [data-sub="push"]').click();
  await settled();
  assert.equal(asked(), 1);
  assert.match(pushP(w).textContent, /did not send the push controls of widgetshop/);
});

// Bug it catches: on a live feed with widgetshop steered and its Board data not come, showing Push & Checks drew the
// Board's last record (sample's) over the panel's load error, so Push now under Show widgetshop pushed sample.
test('Push & Checks: shown while the steered project\'s data did not come, it keeps the error and offers no button', async () => {
  const cut = twoPush([{ card: 'c1-7', issue: 7, since: iso(T0 - 600000) }], false);
  cut.revs = Object.fromEntries(Object.keys(cut.panels).map((k) => [k, 1])); cut.revsRun = 'run-1';
  const w = live({ query: '?tab=overview&view=active' }, cut);
  w.partBody = () => null;
  w.partError = 'the build machine did not answer';
  await settled();
  $(w, '#steer [data-project="widgetshop"]').click();
  await settled();
  const was = pushP(w).dataset.state;
  $(w, '#subribbon [data-sub="push"]').click();
  await settled();
  assert.equal(pushP(w).querySelector('.board-push'), null, 'no project\'s push controls');
  assert.deepEqual([was, pushP(w).dataset.state], ['error', 'error']);
});

// Bug it catches (the finding's proof): on a live feed holding only sample, Push & Checks asked for widgetshop, and
// widgetshop was steered while that ask was out. When the ask failed, the page drew the load error, then the ask's
// callback drew sample's controls over it from the Board's last record, so Push now under Show widgetshop pushed sample.
test('Push & Checks: a project ask that fails after that project is steered keeps the error and offers no button', async () => {
  const cut = twoPush([{ card: 'c1-7', issue: 7, since: iso(T0 - 600000) }], false);
  cut.revs = Object.fromEntries(Object.keys(cut.panels).map((k) => [k, 1])); cut.revsRun = 'run-1';
  // As live() opens the feed, with the server's answer set before the first snapshot, which asks for widgetshop.
  const w = v2({ query: '?tab=overview&view=push', feed: true });
  let fail = null;
  // The answer to the ask for widgetshop is held until the test fails it (an ok answer whose body does not read).
  w.partBody = (url) => (url === 'part?repo=widgetshop&tab=overview' ? new Promise((_, no) => { fail = () => no(new Error('the build machine did not answer')); }) : null);
  w.sources[0].readyState = 1; w.sources[0].emit('open');
  snap(w, cut);
  await settled();
  assert.equal(typeof fail, 'function', `widgetshop is asked for: ${(w.partAsks || []).join(', ')}`);
  assert.ok(pushP(w).querySelector('.board-push[data-repo="sample"]'), 'sample\'s controls show while the ask is out');
  $(w, '#steer [data-project="widgetshop"]').click();
  await settled();
  fail();
  await settled();
  assert.equal(pushP(w).querySelector('.board-push'), null, 'no project\'s push controls under Show widgetshop');
  assert.equal(pushP(w).dataset.state, 'error');
});

// Bugs it catches: a suite case verdict drawn as "not judged" (or the flaky one without its one rerun), a red run with
// no reuse scope or yield wait, an error run over 24 hours old still shown with its chip, Push anyway that pushes on
// one click or does not name the failed cases, and a check run that lists every lane at once in place of 5 at a time.
test('Push & Checks: the 4 suite verdicts, reuse scope, yield wait, old-error aging, Push anyway\'s confirm and Check Runs paging', () => {
  const lanes = Array.from({ length: 12 }, (_, i) => ({ name: `l${i}`, state: 'passed', started: null, sec: 5 }));
  const w = pushPage({ pushing: null, checkRuns: [{ repo: 'sample', name: 'nightly', sha: '0123456789ab', started: iso(T0 - 60000), ended: null, lanes,
    counts: { passed: 12, failed: 0, running: 0, queued: 0, reused: 0 }, done: 12, all: 12 }] });
  const last = ctl(w, 'full-test').querySelector('.board-push-last');
  assert.deepEqual(Array.from(last.querySelectorAll('.board-push-case'), (x) => [x.dataset.verdict, x.lastChild.textContent]), [
    ['fix', 'fix card #101'], ['flaky', 'flaky: passed its one rerun'], ['declined', 'declined: outside the code: ECONNREFUSED'],
    ['unconfirmed', 'not confirmed as a code bug, no issue filed: it fails at origin too']]);
  assert.equal(last.querySelector('[data-figure="suite-scope"]').textContent, 'Reran 1 file, reused 4 passed files from aaaaaaaaaaaa');
  assert.equal(last.querySelector('[data-figure="yield"]').textContent, 'Waited 1 min for card test runs to get a test slot');
  const anyway = () => act(pushP(w), 'push-anyway');
  anyway().click();
  assert.equal(w.posts.length, 0, 'the first click of Push anyway sends nothing');
  assert.equal(anyway().textContent, 'Click again: push 1 landed card over a red suite, with no new run. These cases failed: code.test: breaks, flaky.test: flips, net.test: fetch, old.test: old.');
  const tile = () => pushP(w).querySelector('[data-figure="checkrun"]');
  open(w, tile().querySelector('.board-check-lanes'));
  assert.equal(tile().querySelectorAll('.board-check-list li').length, 5, 'Check Runs shows 5 lanes first');
  act(tile(), 'lanes-more').click();
  assert.equal(tile().querySelectorAll('.board-check-list li').length, 10, 'and 5 more on Show more');
  const old = pushData({ pushing: null });
  old.panels.board.data.fullTest.last = { time: iso(T0 - 2 * 86400000 - 60000), kind: 'run', sha: SHA, state: 'error', reason: 'the runner was killed' };
  next(w, old);
  const aged = ctl(w, 'full-test').querySelector('.board-push-last');
  assert.deepEqual([aged.querySelector('.chip'), aged.textContent], [null, 'The last full test, 2 days ago, ended without a result: the runner was killed']);
});

// Bug it catches (#2875): on the v2 page a red run's failed cases showed all open on every load, pushing the rest of
// Push & Checks far down; or a fold the reader opened that the next refresh closed.
test('Push & Checks: a red run\'s failed cases are one closed fold that counts them, still open after a refresh once opened', () => {
  const w = pushPage({ pushing: null });
  const last = () => ctl(w, 'full-test').querySelector('.board-push-last');
  const fold = () => last().querySelector(':scope > details.board-push-fold');
  assert.equal(fold().open, false, 'closed on first draw');
  assert.deepEqual(countTiles(fold().querySelector(':scope > summary')), ['4 failed cases', '1 confirmed as a code bug', '1 flaky', '1 declined', '1 not confirmed as a code bug']);
  // Bug it catches too (#2955): the failed counts drawn as one sentence, or with no colour: each is a count tile, in
  // the shared .fact-row so the tiles have its gap and do not touch.
  assert.deepEqual(Array.from(fold().querySelectorAll(':scope > summary > .fact-row > .fact-count'), (t) => t.className),
    ['fact-count fact-bad', 'fact-count fact-bad', 'fact-count fact-warn', 'fact-count', 'fact-count']);
  assert.equal(fold().querySelectorAll('.board-push-case').length, 4, 'every case is in the fold');
  for (const [what, el] of [['the run line', last().querySelector('.board-push-head')], ['the not confirmed note', last().querySelector('[data-figure="unconfirmed"]')],
    ['Push anyway', act(pushP(w), 'push-anyway')]]) {
    assert.ok(el, `${what} is drawn`);
    assert.equal(el.closest('details'), null, `${what} stays outside the fold`);
  }
  open(w, fold());
  const more = pushData({ pushing: null });
  more.panels.board.data.fullTest.last.cases = [...VERDICTS, { case: 'new.test: new', verdict: 'declined', why: 'outside the code: ENOSPC' }];
  next(w, more);
  assert.deepEqual(countTiles(fold().querySelector(':scope > summary')), ['5 failed cases', '1 confirmed as a code bug', '1 flaky', '2 declined', '1 not confirmed as a code bug'], 'the refresh drew the new case');
  assert.equal(fold().open, true, 'the fold the reader opened is still open after the refresh');
});

// A card's buttons under its step track on On the Belt (panels/belt.js cardActs; docs/board.md, Tabs and panels: Card buttons), with
// v2's Inspect after them. Each shows only for a command the snapshot's acts names (actsnap(), lib/snapshot.sh): Skip
// tests, land for land, Skip tests, fix for fix, Stop, keep work and Start over for shut. Each sends its actions.json
// action, with the card id alone, on its second press. The snapshot: c3-63 in Review (shut takes it), c4-5 in its Test
// step (acts: the commands that take it now), c4-6 in its Land step waiting for a release run (shut leaves it to land:
// no command takes it), and c4-7 with no acts read.
function actsData(acts) {
  const d = full(), cards = d.panels.belt.data.cards;
  cards[0].acts = ['shut'];
  Object.assign(cards[1], { step: 'tests', acts, track: trackOf('+++>..', 'tests', { tests: { done: 4, of: 10, failed: 0 } }) });
  cards.push({ ...cards[1], card: 'c4-6', issue: 6, title: 'Landing one', step: 'landing', acts: [], track: trackOf('+++++>', 'landing') });
  cards.push({ ...cards[1], card: 'c4-7', issue: 7, title: 'Unread one', acts: undefined });
  return d;
}
const actsPage = (acts) => { const w = v2({ tab: 'overview' }); deliver(w, actsData(acts)); return w; };
// The card's own buttons, without v2's Inspect.
const actsOf = (w, key) => Array.from(row(w, key).querySelectorAll('.card-acts button:not([data-act="inspect"])'), (b) => b.textContent);

// Bug it catches: a card on the belt with no button to end its Test step, stop it or start it over (the owner had to
// run skip-tests, shut and retry --fresh on the host), or a button shown where its command can only be refused: a
// Skip tests on a card in Tests that waits for a test slot or runs its tests before its first review (acts without
// land), Skip tests, fix before the run (or its first try) has a failure, Stop, keep work and Start over on a card
// that waits in its Land step for a release run (acts without shut: shut leaves it to land); or Skip tests, fix gone
// while the run again of a failed first try has no failure of its own yet (acts still has fix).
test('a card in Tests shows Skip tests, land; Skip tests, fix comes only after a failure; Stop and Start over show on every card shut takes', () => {
  const w = actsPage(['shut']);
  assert.deepEqual(actsOf(w, 'sample:c3-63'), ['Stop, keep work', 'Start over'], 'a card in Review (acts: shut): no Skip tests');
  assert.deepEqual(actsOf(w, 'widgetshop:c4-5'), ['Stop, keep work', 'Start over'], 'a card in Tests whose run skip-tests would refuse: no Skip tests');
  for (const card of ['widgetshop:c4-6', 'widgetshop:c4-7']) {
    assert.deepEqual(Array.from(row(w, card).querySelectorAll('.card-acts button'), (b) => b.dataset.act), ['inspect'], `${card}: a card no command takes (or no acts read) shows Inspect alone`);
  }
  next(w, actsData(['land', 'other', 'toString', 'shut', 'shut']));
  assert.deepEqual(actsOf(w, 'widgetshop:c4-5'), ['Skip tests, land', 'Stop, keep work', 'Start over'], 'its run runs with no failure yet; an unknown command is not drawn, nor one twice');
  const land = row(w, 'widgetshop:c4-5').querySelector('[data-act="skip-tests-land"]');
  next(w, actsData(['land', 'fix', 'shut']));
  assert.deepEqual(actsOf(w, 'widgetshop:c4-5'), ['Skip tests, land', 'Skip tests, fix', 'Stop, keep work', 'Start over'], 'after a failure (the track counts none: a first try\'s)');
  assert.equal(row(w, 'widgetshop:c4-5').querySelector('.card-acts button:first-of-type').dataset.act, 'inspect', 'Inspect before the card\'s buttons');
  assert.ok(row(w, 'widgetshop:c4-5').querySelector('.card-acts').previousElementSibling.classList.contains('track6'), 'the buttons follow the step track');
  assert.notEqual(row(w, 'widgetshop:c4-5').querySelector('[data-act="skip-tests-land"]'), land, 'drawn again when which buttons apply changed');
  const kept = row(w, 'widgetshop:c4-5').querySelector('[data-act="stop-card"]');
  const d = actsData(['land', 'fix', 'shut']);
  d.panels.belt.data.cards[1].usd = 9.5;
  next(w, d);
  assert.equal(row(w, 'widgetshop:c4-5').querySelector('[data-act="stop-card"]'), kept, 'a new cost keeps the buttons, so an armed one stays armed');
});

// Bug it catches: a card's buttons in one row that runs off a phone's screen (the row without the class of the
// wrapping rule, or that rule without wrap), the track's line that does not wrap them under the track or packs them to
// the row's right end, a row button taller than 30px on a phone or a desk (the 30px rule gone, inside a width, or a
// button its selector does not match), or the Inspector's buttons losing their 44px tap target on a phone. A stylesheet
// case: jsdom lays nothing out, so it reads ct-shell.css at a phone's width and a desk's (cssAt).
test('a card\'s buttons wrap on the track\'s line at the left, 30px high on the row at every width, 44px in the Inspector on a phone', () => {
  const w = actsPage(['land', 'fix', 'shut']);
  assert.ok(row(w, 'widgetshop:c4-5').querySelector('.card-acts').classList.contains('answer'), 'the row has the class of the wrapping rule');
  const buttons = Array.from(row(w, 'widgetshop:c4-5').querySelectorAll('.card-acts button'));
  assert.equal(buttons.length, 5, 'the 4 buttons and Inspect');
  for (const b of buttons) assert.ok(b.matches('.track-line .card-acts .btn'), `${b.textContent}: matched by the 30px rule's selector`);
  assert.equal(cssRule('.answer')['flex-wrap'], 'wrap', 'the row (.answer card-acts) wraps');
  const line = cssRule('.track-line');
  assert.equal(line.display, 'flex', 'the track and the buttons share one line (not stacked)');
  assert.equal(line['flex-wrap'], 'wrap', 'the buttons wrap under the track');
  assert.equal(line['justify-content'], 'flex-start', 'at the left, never at the row\'s right end');
  // The 30px rule (3 classes) outweighs the phone's 44px rule (2 classes) on the row.
  for (const width of [390, 1440]) assert.match(cssAt(width), /\.track-line \.card-acts \.btn \{ min-height: 30px; padding-block: 0; \}/, `${width}px: each row button 30px high`);
  assert.match(cssAt(390), /\.card-acts \.btn \{ min-height: 44px; \}/, 'a phone: each Inspector button 44px high');
  assert.doesNotMatch(cssAt(1440).replaceAll('.track-line .card-acts .btn', ''), /\.card-acts \.btn/,'a desk keeps the site\'s button height in the Inspector');
  row(w, 'widgetshop:c4-5').querySelector('[data-act="inspect"]').click();
  tabTo(w, 'seats');
  const own = insp(w).querySelector('.card-acts .btn');
  assert.ok(own && !own.matches('.track-line .card-acts .btn'), 'the Inspector\'s buttons are not the row\'s 30px ones');
});

// Bug it catches: a card's button that acts on one press (a stray tap stops a card or drops its work), sends another
// action or another card, or stays out of use after the host refused it.
test('each of a card\'s buttons sends its action with the card id only on its second press, and a refusal gives the buttons back', async () => {
  const w = actsPage(['land', 'fix', 'shut']);
  const own = (key) => Array.from(row(w, key).querySelectorAll('.card-acts button:not([data-act="inspect"])'));
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: card c4-5 is not in its Test step') };
  // Bug it catches: a button that asks another action's question (Start over says the work is kept, or Stop, keep work
  // says it is dropped), so the user confirms what the button will not do.
  const asks = {
    'skip-tests-land': 'Click again: stop the tests of this card and land it',
    'skip-tests-fix': 'Click again: stop the tests of this card and fix what failed',
    'stop-card': 'Click again: stop this card and keep its work',
    'start-over': 'Click again: stop this card, drop its work and build it again',
  };
  for (const [action, ask] of Object.entries(asks)) {
    const b = row(w, 'widgetshop:c4-5').querySelector(`[data-act="${action}"]`), sent = w.posts.length;
    b.click();
    await settled();
    assert.equal(w.posts.length, sent, `${action}: the first press sends nothing`);
    assert.ok(b.hasAttribute('data-armed'), `${action}: the first press arms it`);
    assert.equal(b.textContent, ask, `${action}: the armed button asks its own action's question`);
    b.click();
    await settled();
    assert.deepEqual(w.posts.slice(sent), [{ url: 'control', body: { action, args: ['c4-5'], repo: 'widgetshop' } }], `${action}: the second press sends it`);
    assert.ok(own('widgetshop:c4-5').every((x) => !x.disabled), `${action}: refused, its buttons can be pressed again`);
    assert.equal(row(w, 'widgetshop:c4-5').querySelector('.card-acts .answer-note').textContent, 'Not done: conveyor: card c4-5 is not in its Test step');
  }
  // Bug it catches: the host's reply drawn as plain text, its command shown with its backticks.
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('conveyor: issue #63 is shut; `conveyor.sh retry 63` gives it back') };
  const stop = row(w, 'sample:c3-63').querySelector('[data-act="stop-card"]');
  stop.click(); stop.click();
  await settled();
  assert.deepEqual(w.posts.at(-1), { url: 'control', body: { action: 'stop-card', args: ['c3-63'], repo: 'sample' } });
  const said = row(w, 'sample:c3-63').querySelector('.card-acts .answer-note');
  assert.equal(said.querySelector('code') && said.querySelector('code').textContent, 'conveyor.sh retry 63', `the command is a code span: ${said.innerHTML}`);
  assert.ok(!said.textContent.includes('`'), `no backticks shown: ${said.textContent}`);
  assert.ok(own('sample:c3-63').every((x) => x.disabled), 'sent: its buttons wait for the card to change');
});
