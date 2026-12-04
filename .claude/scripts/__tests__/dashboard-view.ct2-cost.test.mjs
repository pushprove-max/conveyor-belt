// SPDX-License-Identifier: Apache-2.0
// Cost on Control Tower v2's page (v2.html), at Telemetry's Cost & Judge Replay: its first-review GO line, and a
// refresh that leaves in place what did not change (issue 2012), in Cost and in Live Floor's On the Belt. Shared
// setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, deliver, tick, full, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';
// v2's page at Telemetry's Cost & Judge Replay, the view that shows Cost.
const COST = '?tab=overview&view=cost';

const test = cases(import.meta.url);

// Cost shows firstGo, the share of the reviewed landings of the 7 days whose first review was GO: the measure of how
// often a card needs no fix round. Cost, fed the cost part's cards with over set on it.
function firstGo(over) {
  const w = v2({ query: COST });
  const data = full();
  Object.assign(data.panels.cost.data.cards, over);
  deliver(w, data);
  return shown(w, 'cost').querySelector('[data-figure="firstGo"]');
}

// Bug: the snapshot measured firstGo and the Board showed it nowhere.
test('Cost shows the first-review GO share and how many reviewed landings it is over', () => {
  const line = firstGo({ firstGo: 0.667, firstGoCount: 2, firstGoOf: 3 });
  assert.ok(line, 'Cost has no firstGo line for 2 of 3');
  assert.equal(line.textContent, 'First review GO: 67% of 3 reviewed cards that landed in the last 7 days.');
});

// Bug: the Board rebuilt the GOs from the share to 3 places: 0.125 of 1004 is 125.5, so 125 of 1004 (62 of 502 and
// 63 of 502 in two projects, or one project's) said 13%, not 12%. The percent is of the whole count.
test('Cost shows the first-review GO percent of the whole count, not of the rounded share', () => {
  assert.equal(firstGo({ firstGo: 0.125, firstGoCount: 125, firstGoOf: 1004 })?.textContent,
    'First review GO: 12% of 1004 reviewed cards that landed in the last 7 days.', 'firstGo 0.125, 125 of 1004');
});

// Bug: 0.145 * 100 is below 14.5 in floating point, so 29 of 200 said 14%, not the 15% it rounds to.
test('Cost rounds the first-review GO percent of a half-way count up', () => {
  assert.equal(firstGo({ firstGo: 0.145, firstGoCount: 29, firstGoOf: 200 })?.textContent,
    'First review GO: 15% of 200 reviewed cards that landed in the last 7 days.', 'firstGo 0.145, 29 of 200');
});

// A host from before firstGo, or a week with no reviewed landing, gives no share: no line says 0%.
test('Cost shows no first-review line without a share', () => {
  assert.equal(firstGo({ firstGo: null, firstGoCount: null, firstGoOf: 0 }), null, 'Cost drew a firstGo line for firstGo null of 0');
});

// A refresh: Cost's rows sort by the week's dollars, so they change places while cards run, and a moved row that kept
// the `enter` class ran its fade from blank again; each changed draw also took the help lines off and put them back.
const P = 'https://github.com/example/sample/issues';
const card = (issue, weekUsd) => ({ repo: 'sample', card: `c1-${issue}`, issue, title: `Card ${issue}`, url: `${P}/${issue}`, todayUsd: 0, weekUsd, state: 'landed' });
// Panel id shown at the view query, fed a first snapshot whose part data set(d) changed; send(set) gives it a new
// part, its data a copy of the first one that set(d) changed.
function feed(id, query, set) {
  const w = v2({ feed: true, query });
  const es = w.sources[0], data = full();
  set(data.panels[id].data);
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', data);
  const p = shown(w, id);
  const send = (change) => {
    const part = clone(data.panels[id]);
    change(part.data);
    es.emit('panel', { id, part, updatedAt: iso(T0) });
    tick(w, 1000);
    for (const f of w.frames.splice(0)) f();
  };
  return { w, p, body: p.querySelector('.panel-body'), send };
}
const costOpen = (rows) => {
  const f = feed('cost', COST, (d) => { d.cards.perCard = rows; });
  return { ...f, send: (xs) => f.send((d) => { d.cards.perCard = xs; }) };
};
// v2 draws Cost's per-card rows as a table, a row a card.
const rowsOf = (body) => Array.from(body.querySelectorAll('table.per-card tbody > tr.row'));
const issueOf = (li) => li.querySelector('.issue').textContent;
const issues = (body) => rowsOf(body).map(issueOf).join(' ');
// The help lines the page put (helpLines, parts/app-feed.js) that the mutations ms took off (removedNodes) or put in.
const helpIn = (ms, k) => ms.flatMap((m) => Array.from(m[k])).filter((n) => n.nodeType === 1 && n.matches('.help-line[data-help]'));

// Bug it catches: a row drawn after the list's first fill kept `enter`, so each time the sort moved it (insertBefore)
// the browser ran its `rise` again from opacity 0, and the Cost rows blanked and faded in at each refresh.
test('a Cost row that moves on a refresh keeps its node and shows with no enter motion', () => {
  const five = [card(1, 9), card(2, 8), card(3, 7), card(4, 6), card(5, 5)];
  const { w, p, body, send } = costOpen(five);
  send([...five, card(6, 7.5)]);  // the 6th card sorts in at the 3rd place
  assert.equal(issues(body), '#1 #2 #6 #3 #4', 'the 6th card is drawn at its place in the top 5');
  const kids = Array.from(body.children), rowOf = new Map(rowsOf(body).map((li) => [issueOf(li), li]));
  const seen = [], obs = new w.MutationObserver((ms) => seen.push(...ms));
  obs.observe(body, { childList: true });
  send([...five, card(6, 8.5)]);  // only figures change: card 6 moves up one place
  seen.push(...obs.takeRecords()); obs.disconnect();
  assert.equal(issues(body), '#1 #6 #2 #3 #4', 'card 6 moves up one place');
  assert.equal(p.dataset.state, 'ready', 'Cost stays ready');
  const now = Array.from(body.children);
  assert.equal(now.length, kids.length, 'the body has as many children');
  now.forEach((n, i) => assert.ok(n === kids[i], `body child ${i} (${n.tagName}.${n.className}) is a new node`));
  // Each card's row is the node that card had: a node given to another card would show that card with no move.
  rowsOf(body).forEach((li) => assert.ok(li === rowOf.get(issueOf(li)), `the row of ${issueOf(li)} is not the node it had`));
  const removed = seen.flatMap((m) => Array.from(m.removedNodes));
  assert.deepEqual(removed.map((n) => `${n.tagName}.${n.className}`), [], 'no child of the body was taken out');
  const entering = rowsOf(body).filter((li) => li.classList.contains('enter')).map(issueOf);
  assert.deepEqual(entering, [], 'no row keeps the enter class after the draw that added it');
});

// Bug it catches: each changed draw took the help line under the heading off and put it back, so the body under it
// moved down and up at each refresh.
test('two changed draws of Cost in a row neither take off nor add its help line', () => {
  const { w, p, send } = costOpen([card(1, 3), card(2, 2)]);
  const line = p.querySelector('.help-line[data-help]');
  assert.ok(line, 'Cost shows its help line');
  const seen = [], obs = new w.MutationObserver((ms) => seen.push(...ms));
  obs.observe(p, { childList: true, subtree: true });
  send([card(1, 3), card(2, 4)]);
  send([card(1, 5), card(2, 4)]);
  seen.push(...obs.takeRecords()); obs.disconnect();
  assert.equal(helpIn(seen, 'removedNodes').length, 0, 'the help line was taken off');
  assert.equal(helpIn(seen, 'addedNodes').length, 0, 'a help line was added');
  assert.ok(p.querySelector('.help-line[data-help]') === line, 'the help line is the same node');
  assert.equal(p.querySelectorAll('.help-line[data-help]').length, 1, 'one help line');
});

// Bug it catches: a changed draw that keeps every help line could keep one whose part is gone: Cost's line stayed
// over the "No spend in the last 7 days" state once a refresh found no spend.
test('a changed draw of Cost to no spend takes its help line off', () => {
  const { p, send } = feed('cost', COST, (d) => { d.cards.perCard = [card(1, 3)]; });
  assert.ok(p.querySelector('.help-line[data-help]'), 'Cost shows its help line');
  send((d) => { d.cards.perCard = []; d.cards.todayUsd = 0; d.cards.weekUsd = 0; d.sessions.todayUsd = 0; d.sessions.weekUsd = 0; });
  assert.equal(p.dataset.state, 'empty', 'Cost shows no spend');
  assert.equal(p.querySelectorAll('.help-line[data-help]').length, 0, 'the help line stays on an empty Cost');
});

// Bug it catches (review E1): each changed draw took the help lines in a panel's body off before it drew, and put
// them back after, so a kept row with one (On the belt's judged review) changed at each refresh.
test('a changed draw of On the belt keeps the judge help line in the review row it keeps', () => {
  const judged = (d) => { d.cards[0].reviews[0].judge = { ran: true, accepted: 1, declined: 1 }; };
  const { w, p, send } = feed('belt', '?tab=overview&view=active', judged);
  const line = Array.from(p.querySelectorAll('.help-line[data-help]')).find((x) => x.previousElementSibling && x.previousElementSibling.matches('.judged'));
  assert.ok(line, 'the judged review has its help line');
  const seen = [], obs = new w.MutationObserver((ms) => seen.push(...ms));
  obs.observe(p, { childList: true, subtree: true });
  send((d) => { judged(d); d.cards[0].live = { action: 'Read app.js', turns: 3 }; });
  seen.push(...obs.takeRecords()); obs.disconnect();
  assert.ok(p.querySelector('.live-action'), 'the new live action is drawn');
  assert.deepEqual(helpIn(seen, 'removedNodes').map((n) => n.textContent), [], 'a help line was taken off');
  assert.deepEqual(helpIn(seen, 'addedNodes').map((n) => n.textContent), [], 'a help line was added');
  assert.ok(line.isConnected && line.previousElementSibling.matches('.judged'), 'the judge help line stays under its line');
});
