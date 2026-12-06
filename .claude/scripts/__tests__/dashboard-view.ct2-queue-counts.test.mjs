// SPDX-License-Identifier: Apache-2.0
// The counts at the head of Control Tower v2's Queue page (open, queued, held by you, held by a label or skipped by a
// rule, on the belt: split() in parts/board-push.js) as filters of the page, in jsdom. The count each issue is in is
// countMap()'s (dashboard-logic.board-push.test.mjs). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, deliver, next, settle, withOpen, clone, board, column, inCol, act, bcard, record, P, cases, factText } from './dashboard-view.helpers.mjs';
import { queue, showAt, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// The open issues as the host counts them (each open issue's countIn): #76 and #78 held by you; #40 and #41 held by
// the label backlog, #42 and #23 skipped by a rule, #44 waiting on #20 and #77 held by you and by the label backlog
// (the page draws #44 in Held's Waiting group and #77 in Held by you, but the host counts both here); #20 and #21
// queued; #5 building, #63 in review, #7 whose card landed today and is not closed yet, and #22, on the belt and still
// in the queue. #95's card is building but its issue is closed: no count has it.
const row = (issue, title, countIn, more = {}) => ({ repo: 'sample', issue, title, url: `${P}/${issue}`, labels: [], countIn, ...more });
function snap(now = T0) {
  const d = withOpen(), b = d.panels.board.data;
  b.open.held = b.open.held.concat([
    { repo: 'sample', issue: 78, title: 'Held by you too', url: `${P}/78`, priority: 'P1', labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'sample', issue: 23, title: 'Infra thing', url: `${P}/23`, labels: [], reasons: [{ kind: 'standing', rule: 'area:infra' }] },
    { repo: 'sample', issue: 44, title: 'Second half', url: `${P}/44`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: [20] }] },
    { repo: 'sample', issue: 77, title: 'Yours and labelled', url: `${P}/77`, priority: 'P2', labels: ['backlog'], reasons: [{ kind: 'you' }, { kind: 'label', label: 'backlog' }] }]);
  b.open.issues = [...[76, 78].map((n) => row(n, `Issue ${n}`, 'you')), ...[40, 41, 42, 23, 44, 77].map((n) => row(n, `Issue ${n}`, 'labelOrRule')),
    row(20, 'Next up', 'queued'), row(21, 'Later', 'queued'), row(22, 'Last', 'belt'),
    row(5, 'Plugin thing', 'belt'), row(63, 'Rebuild the `dashboard`', 'belt'), row(7, 'Landed one', 'belt')];
  b.open.split = { queued: 2, you: 2, labelOrRule: 6, belt: 4 };
  b.open.count = 14;
  b.control.held = [76, 78, 77];
  b.building = b.building.concat([{ repo: 'sample', card: 'c9-95', issue: 95, title: 'Closed already', url: `${P}/95`, step: 'build', stepAt: b.building[0].stepAt, usd: null }]);
  if (now !== T0) d.updatedAt = new Date(now - 20000).toISOString();
  return d;
}
const counts = (w) => board(w).querySelector('.board-counts .board-split');
const tile = (w, k) => counts(w).querySelector(`[data-filter="count:${k}"]`);
const pressed = (w) => Array.from(counts(w).querySelectorAll('button[aria-pressed="true"]'), (b) => b.dataset.filter);
const line = (w) => board(w).querySelector('.board-count-line');
const beltRows = (w) => Array.from(board(w).querySelectorAll('.board-count-belt > li'));
// Every issue the page shows, Held then Queue, from the columns that are drawn.
const shownIssues = (w) => ['held', 'queue'].flatMap((k) => (column(w, k).hidden ? [] : inCol(w, k)));
const sorted = (xs) => xs.slice().sort((a, b) => a - b);
const search = (w, text) => { const t = board(w).querySelector('[data-filter="text"]'); t.value = text; t.dispatchEvent(new w.Event('input')); };

// Bug it catches: a count drawn as a plain tile that a press leaves as it is (the owner looked through 26 held
// issues for the few held by them), a filter that leaves issues of other counts on the page or drops one of its own
// (held by you showing #77, held by a label or skipped by a rule dropping #44: the page's group in place of the
// host's count; queued showing #22, which is on the belt), a pressed count with no aria-pressed, no line that says
// the filter with a way back, and a column left drawn when the filters leave it no issue.
test('Queue counts: a press on held by you leaves only your holds, presses that count, and says "Showing 2 held by you" with Show all', () => {
  const w = queue();
  deliver(w, snap());
  assert.equal(tile(w, 'you').localName, 'button', 'held by you is a button');
  assert.equal(line(w), null, 'no filter line before a press');
  tile(w, 'you').click();
  assert.deepEqual(sorted(shownIssues(w)), [76, 78], 'only the two issues held by you alone');
  assert.equal(column(w, 'queue').hidden, true, 'the Queue, with no issue held by you, is not drawn');
  assert.deepEqual(pressed(w), ['count:you'], 'held by you is the one count pressed');
  assert.equal(line(w).textContent, 'Showing 2 held by you Show all');
  assert.equal(line(w).querySelector('button.btn').textContent, 'Show all');
  search(w, 'no such title');
  assert.deepEqual([column(w, 'held').hidden, column(w, 'queue').hidden], [true, true], 'held by you and a search that matches none of them: no column drawn');
  search(w, '');
  tile(w, 'labelOrRule').click();
  assert.deepEqual(sorted(shownIssues(w)), [23, 40, 41, 42, 44, 77], 'held by a label or skipped by a rule: each issue the host counts there');
  tile(w, 'queued').click();
  assert.deepEqual([shownIssues(w), column(w, 'held').hidden], [[20, 21], true], 'queued: the Queue alone, without #22 on the belt');
});

// Bug it catches: a count filter that goes by the snapshot alone after a hold or a release on the page: #76, released
// with held by you pressed, stayed under it in the Queue; #20, held with queued pressed, stayed under it in Held.
test('Queue counts: an issue released or held on the page leaves the count it was in until the next snapshot', async () => {
  const w = queue();
  deliver(w, snap());
  tile(w, 'you').click();
  w.reply = record({ held: [78, 77] });
  act(bcard(w, 76), 'release').click();
  await settle();
  assert.deepEqual(shownIssues(w), [78], 'held by you: #76, released, is not shown');
  tile(w, 'queued').click();
  w.reply = record({ held: [78, 77, 20] });
  act(bcard(w, 20), 'hold').click();
  await settle();
  assert.deepEqual(shownIssues(w), [21], 'queued: #20, held, and #76, counted as held by you, are not shown');
  tile(w, 'count').click();
  assert.deepEqual([inCol(w, 'queue').includes(76), inCol(w, 'held').includes(20)], [true, true], 'the release and the hold moved them (else the checks above prove nothing)');
});

// Bug it catches: on a phone Held is closed to its heading (a stylesheet rule, ct-shell.css, that jsdom does not
// apply: the test reads the class it keys on), and a press on a count of Held left it closed, so none of its issues showed.
test('Queue counts: a press on a count of Held opens Held', () => {
  const w = queue();
  deliver(w, snap());
  const held = column(w, 'held'), fold = held.querySelector('.board-fold');
  assert.equal(held.classList.contains('open'), false, 'Held starts closed');
  tile(w, 'labelOrRule').click();
  assert.deepEqual([held.classList.contains('open'), fold.getAttribute('aria-expanded')], [true, 'true']);
  tile(w, 'you').click();
  assert.equal(held.classList.contains('open'), true, 'a press on the other count of Held leaves it open');
});

// Bug it catches: on the belt listing only the cards in Building and Review (dropping #7, whose card landed today and
// #22, still in the queue), listing #95, whose issue is closed, a title's backticks drawn as text, and a Show its card
// kept through a redraw that opens the card as it was.
test('Queue counts: on the belt lists each open issue the host counts there, with its title\'s code and its card now', () => {
  const w = queue();
  deliver(w, snap());
  tile(w, 'belt').click();
  assert.deepEqual([shownIssues(w), sorted(beltRows(w).map((li) => Number(li.dataset.issue)))], [[], [5, 7, 22, 63]]);
  const r63 = () => beltRows(w).find((li) => li.dataset.issue === '63');
  assert.equal(r63().querySelector('.board-part-title code')?.textContent, 'dashboard', 'the title\'s code span shows as code');
  const cost = () => {
    act(r63(), 'part-drawer').click();
    const el = w.document.querySelector('#overlay-bg .board-drawer:not([hidden])'), dt = Array.from(el.querySelectorAll('dt')).find((t) => t.textContent === 'Cost');
    const out = dt.nextElementSibling.textContent;
    w.CT_OVERLAYS.close(true);
    return out;
  };
  assert.equal(cost(), '$1.25');
  const d = snap(T0 + 15000);
  d.panels.board.data.review[0].usd = 2.5;
  next(w, d);
  assert.equal(cost(), '$2.50', 'the drawer after a redraw shows the card of the new snapshot');
});

// Bug it catches: a filter that cannot be ended, or ended by one of the three ways only.
test('Queue counts: a second press, a press on open and Show all each show every issue again', () => {
  const w = queue();
  deliver(w, snap());
  const all = sorted(shownIssues(w));
  const ends = [['a second press', () => tile(w, 'you').click()], ['open', () => tile(w, 'count').click()], ['Show all', () => line(w).querySelector('[data-act="count-all"]').click()]];
  for (const [how, end] of ends) {
    tile(w, 'you').click();
    assert.deepEqual(sorted(shownIssues(w)), [76, 78], `filtered before ${how}`);
    end();
    assert.deepEqual(sorted(shownIssues(w)), all, `${how} shows every issue`);
    assert.deepEqual([pressed(w), line(w)], [['count:count'], null], `${how}: open is pressed again and the line is gone`);
  }
});

// Bug it catches: a snapshot that redraws the page drops the filter or the pressed state, the counts that count the
// filtered list in place of the open issues, a snapshot with no split (GitHub not read) that ends the filter while the
// owner is still on Queue, and a filter kept after the owner left the Queue page.
test('Queue counts: the filter and the pressed count stay through a new snapshot, the counts keep their numbers, and leaving Queue ends it', async () => {
  const w = queue();
  deliver(w, snap());
  const all = sorted(shownIssues(w));
  tile(w, 'you').click();
  const d = snap(T0 + 15000), b = d.panels.board.data;
  b.open.held.push({ repo: 'sample', issue: 79, title: 'A third hold', url: `${P}/79`, labels: [], reasons: [{ kind: 'you' }] });
  b.open.issues.push(row(79, 'A third hold', 'you'));
  b.open.split.you = 3; b.open.count = 15; b.control.held = [76, 78, 77, 79];
  next(w, d);
  assert.deepEqual(sorted(shownIssues(w)), [76, 78, 79], 'the new snapshot is filtered too');
  assert.deepEqual(pressed(w), ['count:you']);
  assert.equal(factText(counts(w)), '15 open2 queued3 held by you6 held by a label or skipped by a rule4 on the belt', 'every count is the snapshot\'s');
  assert.equal(line(w).textContent, 'Showing 3 held by you Show all');
  const unread = snap(T0 + 30000);
  unread.panels.board.data.open = null;
  next(w, unread);
  assert.equal(line(w), null, 'no split known: no filter line');
  next(w, snap(T0 + 45000));
  assert.deepEqual([pressed(w), sorted(shownIssues(w))], [['count:you'], [76, 78]], 'the next split brings the filter back');
  $(w, '#nav-live').click();
  await settle();  // the page's root names the page left; its observer acts as a microtask
  $(w, '#nav-queue').click();
  assert.deepEqual([pressed(w), sorted(shownIssues(w))], [['count:count'], all], 'leaving the Queue page ended the filter');
});

// Bug it catches: a count of 0 that can be pressed (it would empty the page), also while another count is pressed.
test('Queue counts: a count of 0 is not active, also with another count pressed', () => {
  const w = queue();
  const d = snap();
  d.panels.board.data.open.split.queued = 0;
  deliver(w, d);
  assert.equal(tile(w, 'queued').disabled, true, '0 queued is disabled');
  assert.equal(tile(w, 'you').disabled, false);
  tile(w, 'you').click();
  assert.equal(tile(w, 'queued').disabled, true, '0 queued stays disabled with held by you pressed');
});

// Bug it catches: a count filter that the project shown replaces or ignores (another project's issues, or all of
// them), and the priority filter that the count filter drops.
test('Queue counts: the project shown, the priority and a count filter apply together', () => {
  const w = queue();
  const d = snap(), b = d.panels.board.data, other = clone(b);
  other.repo = 'widgetshop';
  other.open.held = [{ repo: 'widgetshop', issue: 301, title: 'Theirs', url: `${P}/301`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'widgetshop', issue: 302, title: 'Labelled', url: `${P}/302`, labels: ['backlog'], reasons: [{ kind: 'label', label: 'backlog' }] }];
  other.open.issues = [row(301, 'Theirs', 'you'), row(302, 'Labelled', 'labelOrRule')];
  other.control.held = [301]; other.held = []; other.skipped = [];
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  tile(w, 'you').click();
  showAt(w, 'widgetshop');
  assert.deepEqual(shownIssues(w), [301], 'widgetshop\'s issue held by you alone');
  assert.deepEqual(pressed(w), ['count:you']);
  showAt(w, 'sample');
  const prio = board(w).querySelector('[data-act="bprio"]');
  prio.value = 'P1'; prio.dispatchEvent(new w.Event('change'));
  assert.deepEqual(shownIssues(w), [78], 'held by you and P1: #78 (#76 is P2)');
});
