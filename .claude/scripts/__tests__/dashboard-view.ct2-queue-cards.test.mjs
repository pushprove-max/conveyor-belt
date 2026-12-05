// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue on its page in jsdom: Queue Forecast (drawn from the Rules part, at Queue › Queue Forecast)
// and the waiting cards with no GitHub issue (the snapshot's queue.cards). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { deliver, next, settle, panel, P, CONTROL, full, act, produced, figure, issuesP, cases } from './dashboard-view.helpers.mjs';
import { v2, shown as reveal } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const issue = (n) => ({ repo: 'sample', card: null, issue: n, title: `Issue ${n}`, url: `${P}/${n}`, priority: 'P2', followup: false, retried: false, areas: [] });
const card = (k, kind, over = {}) => ({ card: `c20261102T00000${k}-sample-0`, title: `Card ${k}`, kind, priority: 'P2', created: '2026-11-02T00:00:00Z', held: false, waitsFor: [], rule: null, ...over });
// Two ready issues and these cards, with no pin, nothing held and nothing skipped among the issues.
function rules(cards, order = []) {
  const d = full(), r = d.panels.rules.data;
  Object.assign(r, { cards, queue: [issue(20), issue(22)], waits: [], skipped: [], held: [], control: { ...CONTROL, held: [], order }, open: { ...r.open, held: [] } });
  return d;
}
// v2's page at the Queue view given (Queue Forecast by default), with the snapshot d; reveal() throws when the view
// leaves its panel hidden, so no check reads a panel a user cannot see.
const VIEW_PANEL = { forecast: 'rules-produce', issues: 'rules-issues' };
const shown = (d, view = 'forecast') => { const w = v2({ query: `?tab=overview&view=${view}` }); deliver(w, d); reveal(w, VIEW_PANEL[view]); return w; };
const THREE = () => [card(1, 'Review follow-up of #3'), card(2, 'Docs sweep'), card(3, 'Split part of #2')];
// Next up's rows: an issue's number or a card's kind, then its marks; a folded run by its name and count.
const flow = (w) => Array.from(produced(w).querySelectorAll('.rules-flow > li'), (x) => (x.classList.contains('rules-cards')
  ? x.querySelector('.rules-group-toggle').textContent : [x.querySelector('.issue').textContent, x.querySelector('.rules-marks').textContent]));
const counts = (w) => ['ready', 'waiting', 'held', 'skipped'].map((k) => figure(w, k));
const unread = (w) => Array.from(produced(w).querySelectorAll('.warn-note'), (x) => x.textContent).filter((t) => /no GitHub issue/.test(t));

// Bug (#1714): the Rules tab showed no queued card with no GitHub issue and left them out of "ready to build".
test('Rules: the waiting cards with no GitHub issue show in Next up ahead of the issues, by kind, and are counted', () => {
  const w = shown(rules(THREE()));
  assert.deepEqual(flow(w), [['Review follow-up of #3', 'ready'], ['Docs sweep', 'ready'], ['Split part of #2', 'ready'], ['#20', 'ready'], ['#22', 'ready']]);
  assert.deepEqual(counts(w), ['5', '0', '0', '0']);
  assert.deepEqual(unread(w), []);
});

// Bug: the cards put ahead of a pinned issue, which pick() starts before them.
test('Rules: a pinned issue stays ahead of the cards with no GitHub issue in Next up', () => {
  const w = shown(rules(THREE(), [20]));
  assert.deepEqual(flow(w).map((x) => x[0]), ['#20', 'Review follow-up of #3', 'Docs sweep', 'Split part of #2', '#22']);
});

// Bug: Next up put every pinned issue before every card, so with order [card 2, 20] it showed #20 first while pick()
// starts card 2 first.
test('Rules: a card pinned before an issue shows before it in Next up', () => {
  const w = shown(rules(THREE(), [card(2).card, 20]));
  assert.deepEqual(flow(w).map((x) => x[0]), ['Docs sweep', '#20', 'Review follow-up of #3', 'Split part of #2', '#22'], 'order [card 2, 20]');
});

// Bug: Next up placed a card by its own id alone, not by its pins, so a split part of the ordered umbrella #9 showed
// behind the older cards while pick() starts it first.
test('Rules: a card whose parent umbrella is pinned shows by that pin in Next up', () => {
  const w = shown(rules([...THREE(), card(4, 'Split part of #9', { pins: [card(4).card, 30, 9] })], [9]));
  assert.deepEqual(flow(w).map((x) => x[0]), ['Split part of #9', 'Review follow-up of #3', 'Docs sweep', 'Split part of #2', '#20'], 'order [9], card 4 pins [its id, 30, 9]');
});

// Bug: cards that pick does not take filled Next up, so the issue Conveyor picks next dropped off it.
test('Rules: cards with no GitHub issue that cannot start take no row of Next up', () => {
  const w = shown(rules(Array.from({ length: 5 }, (_, i) => card(i, 'Foreman order', { waitsFor: [99] }))));
  assert.deepEqual(flow(w), [['#20', 'ready'], ['#22', 'ready']]);
  assert.equal(figure(w, 'waiting'), '5');
});

// Bug: with the open issues not listed, the cards the snapshot still had were neither counted nor shown.
test('Rules: with the open issues not listed, the cards with no GitHub issue still show and are counted', () => {
  const d = rules([card(1, 'Docs sweep'), card(2, 'Foreman order', { held: true }), card(3, 'Tests page', { rule: 'area:infra' })]);
  Object.assign(d.panels.rules.data, { queue: null, skipped: null, waits: null, held: null, open: null, issuesError: 'GitHub did not list the open issues.' });
  const w = shown(d);
  assert.deepEqual(flow(w), [['Docs sweep', 'ready']]);
  assert.deepEqual(counts(w), ['1', '0', '1', '1']);
  assert.match(produced(w).querySelector('.warn-note').textContent, /GitHub did not list the open issues/);
  assert.match(produced(w).querySelector('.rules-skip').textContent, /Tests page/);
});

// Bug: a review follow-up's title, its finding, showed its backticks as text.
test('Rules: text in backticks in a card title is a code span, with no backtick shown', () => {
  const w = shown(rules([card(1, 'Review follow-up of #3', { title: '[P2] `testpick()` takes a held card. It must not.' })]));
  const title = produced(w).querySelector('[data-card] .board-title');
  // The [P2] that leads it is a chip with no brackets since #2029.
  assert.equal(title.textContent, 'P2 testpick() takes a held card. It must not.');
  assert.deepEqual(Array.from(title.querySelectorAll('.chip[data-tag]'), (x) => x.dataset.tag), ['P2']);
  assert.deepEqual(Array.from(title.querySelectorAll('code.why-code'), (x) => x.textContent), ['testpick()']);
  // jsdom draws no layout, so that the title's sentences share its line can only be read from the rule of app.css.
  const css = readFileSync(new URL('../../dashboard/app.css', import.meta.url), 'utf8');
  assert.match(css, /\.rules-side \[data-card\] \.declined-line \{ display: inline; \}/);
});

// Bug: a held, waiting or skipped card shown as ready, or not shown at all, so nobody sees why it is not built.
test('Rules: a held card shows as held, a waiting one what it waits on, a skipped one its rule', async () => {
  const first = 'c20261101T000000-sample-0';
  const w = shown(rules([card(1, 'Foreman order', { held: true }), card(2, 'Review follow-up of #20', { waitsFor: [20] }), card(3, 'Docs sweep', { rule: 'area:infra' }),
    card(4, 'Tests page', { held: true, waitsFor: [first] })]));
  assert.deepEqual(counts(w), ['2', '2', '2', '1']);
  assert.deepEqual(flow(w), [['#20', 'ready'], ['#22', 'ready']]);
  assert.match(produced(w).querySelector('.rules-skip').textContent, /Docs sweep.*Conveyor never builds area:infra/);
  act(produced(w), 'waits-open').click();
  await settle();
  const waits = Array.from(produced(w).querySelectorAll('.rules-wait'), (x) => x.textContent);
  assert.match(waits[0], /Review follow-up of #20.*waits on #20 \(queued\)/);
  assert.match(waits[1], new RegExp(`Tests page.*waits on card ${first}also held`));
});

// Bug it catches: a review follow-up of the closed #7 whose "Depends on: # 8 9" line cannot be read (the snapshot of
// t_fupunread: waitsFor [7], fromParent unread) showed "waits on #7 (open)", a wrong reason that never named the line.
// An unread parent beside an open issue names each for what it is.
test('Rules: a follow-up whose parent\'s Depends on: lines cannot be read says so, not that the parent is open', async () => {
  const w = shown(rules([card(1, 'Review follow-up of #7', { waitsFor: [7], fromParent: { parent: 7, waitsFor: [], unread: true } }),
    card(2, 'Review follow-up of #9', { waitsFor: [9, 20], fromParent: { parent: 9, waitsFor: [], unread: true } })]));
  act(produced(w), 'waits-open').click();
  await settle();
  const waits = Array.from(produced(w).querySelectorAll('.rules-wait'), (x) => x.textContent);
  assert.match(waits[0], /Review follow-up of #7.*waits on the Depends on: lines of #7, which Conveyor cannot read$/);
  assert.doesNotMatch(waits[0], /#7 \(open\)/);
  assert.match(waits[1], /waits on the Depends on: lines of #9, which Conveyor cannot read, #20 \(queued\)$/);
});

// Bug: a hundred follow-ups listed one by one push every issue out of Next up.
test('Rules: a long run of cards with no GitHub issue is one row with its count, which opens', async () => {
  const w = shown(rules(Array.from({ length: 7 }, (_, i) => card(i, `Review follow-up of #${i + 1}`))));
  assert.deepEqual(flow(w), ['▸Cards with no GitHub issue7', ['#20', 'ready'], ['#22', 'ready']]);
  assert.equal(figure(w, 'ready'), '9');
  act(panel(w, 'rules-produce'), 'cards-next').click();
  await settle();
  assert.equal(act(panel(w, 'rules-produce'), 'cards-next').getAttribute('aria-expanded'), 'true');
  assert.equal(produced(w).querySelectorAll('.rules-cards [data-card]').length, 7);
});

// Bug: a record that could not be read shown as no card waiting.
test('Rules: with the record of the cards with no GitHub issue not read, the issues show and one line says so', () => {
  const w = shown(rules(null));
  assert.deepEqual(flow(w), [['#20', 'ready'], ['#22', 'ready']]);
  assert.deepEqual(unread(w), ['Conveyor could not read the cards with no GitHub issue.']);
});

// Bug it catches: a skip reason that quotes a Depends on: line was drawn as plain text, so Skipped and the waiting rows
// showed its backticks, not a code span.
test('Queue forecast: a skip reason in backticks is a code span in Skipped and in the waiting rows', async () => {
  const rule = 'Depends on: `conveyor-belt #1993oops`';
  const d = rules([card(1, 'Docs sweep', { rule, waitsFor: [20] })]), r = d.panels.rules.data;
  Object.assign(r, { skipped: [{ issue: 24, title: 'Issue 24', url: `${P}/24`, rule }],
    waits: [{ repo: 'sample', card: null, issue: 24, title: 'Issue 24', url: `${P}/24`, priority: 'P2', followup: false, retried: false, waitsFor: [20] }] });
  const w = shown(d);
  act(produced(w), 'waits-open').click();
  await settle();
  const rows = Array.from(produced(w).querySelectorAll('.rules-skip, .rules-wait'));
  assert.equal(rows.length, 4, `rule ${rule}: the issue and the card, each in Skipped and in the waiting rows: ${rows.map((x) => x.textContent).join(' | ')}`);
  rows.forEach((x) => {
    const what = `rule ${rule}, row ${x.className} ${x.dataset.issue || ''}: ${x.textContent}`;
    assert.equal(Array.from(x.querySelectorAll('.board-from code'), (c) => c.textContent).join(), 'conveyor-belt #1993oops', what);
    assert.ok(!x.textContent.includes('`'), what);
  });
});

// Bug (#2635): Queue forecast counted only the snapshot's skipped list (issues pick would take but for the record), so
// it said 0 skipped by a rule while All open issues showed issues Skipped by a rule (a standing rule, or none named);
// and it counted again an issue held by you that a rule also skips. Each panel is read in its own view: All Open
// Issues first, then Queue Forecast as a user opens it.
test('Queue forecast: skipped by a rule counts and lists the issues All open issues shows as Skipped by a rule', () => {
  const d = rules([card(1, 'Docs sweep', { rule: 'follow-ups' })]), r = d.panels.rules.data;
  const o = (n, reasons) => ({ repo: 'sample', card: null, issue: n, title: `Issue ${n}`, url: `${P}/${n}`, priority: 'P2', labels: [], reasons });
  // skipped holds each issue with a rule, as snapshot.sh gives it: #30's standing rule too.
  Object.assign(r, { skipped: [{ issue: 23, title: 'Issue 23', url: `${P}/23`, rule: 'area:infra' }, { issue: 30, title: 'Issue 30', url: `${P}/30`, rule: 'no benefit' },
    { issue: 76, title: 'Issue 76', url: `${P}/76`, rule: 'P2' }],
    control: { ...r.control, held: [76] } });
  r.open = { ...r.open, held: [o(23, [{ kind: 'rule', rule: 'area:infra' }]), o(30, [{ kind: 'standing', rule: 'no benefit' }]), o(76, [{ kind: 'you' }])],
    issues: [20, 22, 23, 30, 31, 76].map((n) => ({ repo: 'sample', issue: n, title: `Issue ${n}`, priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z' })) };
  const w = shown(d, 'issues');
  const ruled = Array.from(issuesP(w).querySelectorAll('[data-state="rule"]'), (x) => x.dataset.issue);
  assert.deepEqual(ruled, ['23', '30', '31'], 'All open issues: #23 (a rule), #30 (a standing rule), #31 (no reason named)');
  reveal(w, 'rules-produce');
  // The three issues and the one card with no GitHub issue a rule skips; #76, held by you, is counted among the held.
  assert.equal(figure(w, 'skipped'), '4');
  assert.deepEqual(Array.from(produced(w).querySelectorAll('.rules-skip[data-issue]'), (x) => [x.dataset.issue, x.querySelector('.board-from').textContent]),
    [['23', 'Conveyor never builds area:infra'], ['30', 'no benefit'], ['31', 'a rule']]);
});

// Bug (#2635): the forecast priced only the queued GitHub issues and said nothing of the ready cards with no GitHub
// issue, so 1 issue and 36 cards read as "Forecast for the queue: about $1.61".
test('Queue forecast: the dollar line names the issues it prices and the ready cards with no GitHub issue it does not', () => {
  const d = rules(THREE());
  d.panels.rules.data.forecast = { cards: 2, usd: 1.9, perCard: { usd: 0.95, pct: null }, guard: null, reading: null, pausesAt: null };
  const line = (x) => produced(shown(x)).querySelector('[data-figure="usd"]').textContent;
  assert.equal(line(d), 'Forecast for the queue: about $1.90 for 2 issues. Not priced: 3 cards with no GitHub issue.');
  // With no ready card, the line stays as it was.
  assert.equal(line(rules([])), 'Forecast for the queue: about $2.85.');
});

// Bug (#2635): the waiting count's button had aria-controls="rules-waits" while the list was closed, so it named an
// id that was not in the page.
test('Queue forecast: the waiting button names the waiting list in aria-controls only while that list is drawn', async () => {
  const w = shown(rules([card(1, 'Docs sweep', { waitsFor: [20] })]));
  const btn = () => act(produced(w), 'waits-open');
  const target = () => { const id = btn().getAttribute('aria-controls'); return id === null ? null : !!w.document.getElementById(id); };
  assert.equal(target(), null, 'closed: no aria-controls');
  btn().click();
  await settle();
  assert.equal(btn().getAttribute('aria-controls'), 'rules-waits');
  assert.equal(target(), true, 'open: aria-controls names the drawn list');
  // Bug: a refresh clears the last wait while the list is open. The list goes (S.waitsOpen stays true), so a check of
  // S.waitsOpen alone left aria-controls naming an id that was no longer in the page.
  next(w, rules([card(1, 'Docs sweep')]));
  await settle();
  assert.equal(w.document.getElementById('rules-waits'), null, 'last wait cleared: the list is gone');
  assert.equal(btn().getAttribute('aria-controls'), null, 'last wait cleared while open: no aria-controls');
  // With nothing waiting, the button is off and names no list.
  assert.equal(act(produced(shown(rules([]))), 'waits-open').getAttribute('aria-controls'), null);
});
