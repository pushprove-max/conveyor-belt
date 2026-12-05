// SPDX-License-Identifier: Apache-2.0
// Cost on Control Tower v2's page (index.html), at Telemetry's Cost & Judge Replay: its first-review GO line, and a
// refresh that leaves in place what did not change (issue 2012), in Cost and in Live Floor's On the Belt; the ~ of
// an estimated cost wherever v2 shows one (#1585); and Landed's and Cost's rows kept by card through a new part or
// history (issue 547); the rule Pick settings' table of picked cards, its trials and the judge replay (#763).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, deliver, next, tick, later, settle, full, fig, cases, panel, act, factText, countTiles } from './dashboard-view.helpers.mjs';
import { v2, shown, flat } from './dashboard-view.ct2-helpers.mjs';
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

// Bug it catches (review E1): each changed draw took the help lines off before it drew, and put them back after, so
// a kept list with one changed at each refresh. The judge's line is in the Card Inspector's Reviews tab, above the
// reviews (the belt row shows no review): a new snapshot of the open Inspector keeps it as it is.
test('a changed draw of On the belt keeps the judge help line in the Inspector\'s Reviews tab', () => {
  const judged = (d) => { d.cards[0].reviews[0].judge = { ran: true, accepted: 1, declined: 1 }; };
  const { w, p, send } = feed('belt', '?tab=overview&view=active', judged);
  assert.equal(p.querySelector('.review-judge-at, .reviews'), null, 'no review on the row');
  p.querySelector(`li[data-key="sample:c3-63"] [data-act="inspect"]`).click();
  const insp = w.document.getElementById('card-inspect');
  insp.querySelector('.insp-tabs [data-tab="reviews"]').click();
  const line = insp.querySelector('.insp-judge-help');
  assert.ok(line, 'the judged review has its help line');
  const seen = [], obs = new w.MutationObserver((ms) => seen.push(...ms));
  obs.observe(insp, { childList: true, subtree: true });
  send((d) => { judged(d); d.cards[0].live = { action: 'Read app.js', turns: 3 }; });
  seen.push(...obs.takeRecords()); obs.disconnect();
  assert.ok(insp.querySelector('.insp-live .live-action'), 'the new live action is drawn');
  assert.deepEqual(helpIn(seen, 'removedNodes').map((n) => n.textContent), [], 'a help line was taken off');
  assert.deepEqual(helpIn(seen, 'addedNodes').map((n) => n.textContent), [], 'a help line was added');
  assert.ok(line.isConnected && line.nextElementSibling.matches('.insp-review'), 'the judge help line stays above the reviews');
});

// A cost that holds a step priced as an estimate (#1585: its usage was read in part, or not at all) is shown with `~`
// before the dollars wherever the page shows it, never as exact dollars.

// Bug it catches: the head tiles, the machine head, Cost (its figures, card rows and Pick rows), Metrics (its tiles,
// summary, model chart and its tooltip, comparison with the machine's row, card rows and "this run"), Landed (its cards
// and total) and the Belt showed an estimated cost as exact dollars, a head tile whose cost became an estimate with
// its dollars the same kept the exact figure, and "this run" took its mark from the issue's cost, not the run's own.
test('v2 marks an estimated cost with ~ in the head tiles, the machine head, Cost, Metrics, Landed and the Belt', () => {
  const w = v2({ query: COST });
  deliver(w, full());
  assert.deepEqual(['today', 'week', 'per'].map((k) => fig(w, k)), ['$4.25', '$14.00', '$1.00'], 'no estimate: exact dollars');
  const data = full();
  const c = data.panels.cost.data.cards;
  Object.assign(c, { todayEstimate: 1, weekEstimate: 2, perLandedEstimate: 1 });
  Object.assign(c.perCard[0], { todayEstimate: 1, weekEstimate: 1 });
  c.picks = [{ repo: 'sample', group: 'small docs', model: 'claude-sonnet-5-5', effort: 'medium', cards: 3, landed: 2, usd: 10, firstTry: 1, reviews: 4, open: 1, estimate: 1 },
    { repo: 'sample', group: 'small code', model: 'claude-sonnet-5-5', effort: 'medium', cards: 2, landed: 1, usd: 3, firstTry: 1, reviews: 1, open: 1, estimate: 0 }];
  data.panels.machine.data.todayEstimate = 1;
  data.panels.landed.data.cards[0].estimate = true;
  data.panels.belt.data.cards[0].estimate = true;
  const m = data.panels.metrics.data.cards[0];
  m.metrics = clone(m.metrics);
  m.metrics.estimate = true;
  m.metrics.timeline[1].estimate = 'the tokens it counted, at its model\'s price';
  // Its own run is exact although its issue's cost is an estimate; the other card's run is an estimate, its issue's not.
  const run = { usd: 0.8, tokens: 400000, runSec: 600, buildSec: 200, reviewSec: 400, reviews: 1, fixes: 0, testRuns: 1 };
  Object.assign(m.metrics, { runs: 2, runSec: 1860, thisRun: { ...run, estimate: false } });
  const old = data.panels.metrics.data.cards[1];
  old.metrics = { ...old.metrics, estimate: false, runs: 2, runSec: 1860, thisRun: { ...run, estimate: true } };
  // The week's cost per landed card and its one model's are estimates; today's, the same figures, stay exact.
  const rec = data.panels.metrics.data.records[0];
  rec.week = clone(rec.week);
  rec.week.perLanded.estimate = 1;
  rec.week.perLanded.byModel['claude-sonnet-5-5'].estimate = 1;
  // The machine's cost holds the estimated project's, so it is an estimate too; the other project's stays exact.
  // sample's estimated step is of a blocked card: its cost per landed card is exact (perLandedEstimate 0), and other's
  // per landed card holds an estimated step its week's cost does not mark.
  data.panels.metrics.data.compare = { projects: [{ repo: 'sample', landed: 7, leadSec: 7110, usd: 14, usdEstimate: 1, perLandedUsd: 2, perLandedEstimate: 0 },
    { repo: 'other', landed: 1, leadSec: 600, usd: 6, usdEstimate: 0, perLandedUsd: 6, perLandedEstimate: 1 }],
    machine: { landed: 8, leadSec: 7110, usd: 20, usdEstimate: 1, perLandedUsd: 2.5, perLandedEstimate: 1 } };
  next(w, data);
  assert.deepEqual(['today', 'week', 'per'].map((k) => fig(w, k)), ['~$4.25', '~$14.00', '~$1.00'], 'the same dollars, now an estimate: each tile has ~');
  const cost = shown(w, 'cost');
  assert.deepEqual(['today', 'week', 'per'].map((k) => cost.querySelector(`[data-figure="${k}"] .num`).textContent), ['~$4.25', '~$14.00', '~$1.00'], 'Cost\'s three figures');
  // A row's Today and 7 days cells.
  const row = (n) => Array.from(Array.from(cost.querySelectorAll('table.per-card tr.row')).find((tr) => tr.querySelector('.issue').textContent === `#${n}`).cells, flat).slice(3);
  assert.deepEqual(row(63), ['~$1.25', '~$1.25'], 'a card row with an estimated step');
  assert.deepEqual(row(7), ['$2.50', '$2.50'], 'a card row with none stays exact');
  const pick = (g) => cost.querySelector(`table.picks tr[data-group="${g}"]`).cells[4].textContent;
  assert.deepEqual([pick('small docs'), pick('small code')], ['~$5.00', '$3.00'], 'a Pick row with an estimated step, and one with none');
  assert.equal(w.document.querySelector('#machine-head .machine-cost .fact-value').textContent, '~$4.25', 'the machine head\'s cost today');
  const landed = shown(w, 'landed');
  assert.match(flat(landed), /landed .*~\$2\.50/, 'a Landed card with an estimated step');
  assert.match(flat(landed.querySelector('.foot')), /^2 cards, ~\$3\.00 at list prices$/, 'the Landed total, one of its cards estimated');
  assert.match(flat(shown(w, 'belt')), /~\$1\.25/, 'a Belt card with an estimated step');
  const mp = shown(w, 'metrics');
  assert.equal(mp.querySelector('[data-tile="cost"] .num').textContent, '~$4.50', 'Metrics\' cost per landed card tile');
  const sum = (label) => Array.from(mp.querySelectorAll('table.metrics-table:not(.metrics-compare) tbody tr')).find((tr) => tr.firstChild.textContent === label);
  assert.deepEqual(Array.from(sum('Per landed card').cells).slice(1).map((td) => td.querySelector('.fact-value').textContent), ['$4.50', '~$4.50'], 'the summary: today exact, the 7 days an estimate');
  assert.equal(sum('Per landed card, by model').cells[2].querySelector('.fact-measure .fact-value').textContent, '~$3.00', 'the summary\'s model figure for the 7 days');
  const chart = mp.querySelector('[data-chart="models"]');
  assert.equal(chart.querySelector('.tick.value').textContent, '~$3.00', 'the model chart\'s bar');
  assert.match(chart.querySelector('svg').getAttribute('aria-label'), /~\$3\.00/, 'the model chart\'s words for a screen reader');
  assert.match(chart.querySelector('.bar title').textContent, /: ~\$3\.00 a landed card/, 'the model chart\'s tooltip');
  assert.deepEqual(Array.from(mp.querySelectorAll('.metrics-compare tbody tr'), (tr) => tr.children[4].textContent), ['~$14.00', '$6.00', '~$20.00'],
    'the comparison: the estimated project, the exact one, the machine over both');
  // Bug it catches: Per landed took the week's estimate mark (usdEstimate), so a landed card's exact $2.00 showed ~$2.00
  // beside a blocked card's estimated step, and an estimated per landed card of a week marked exact showed no ~.
  assert.deepEqual(Array.from(mp.querySelectorAll('.metrics-compare tbody tr'), (tr) => tr.children[5].textContent), ['$2.00', '~$6.00', '~$2.50'],
    'Per landed: each row\'s ~ is that of its landed cards\' steps');
  const metrics = flat(mp);
  // A card's "this run" row: its label, then its cost as a measure (#2957).
  const card = (title) => factText(Array.from(Array.from(mp.querySelectorAll('table.recent-cards tr.row')).find((tr) => tr.textContent.includes(title))
    .querySelectorAll('.row-meta > .fact-row')).find((r) => r.firstChild.textContent === 'this run').children[1]);
  assert.equal(card('Old record'), 'Cost ~$0.80', 'an estimated "this run" of a card whose issue cost is exact');
  assert.equal(card('Landed one'), 'Cost $0.80', 'an exact "this run" of a card whose issue cost is an estimate');
  assert.match(metrics, /Landed one.*~\$6\.00/, 'a Metrics card with an estimated step');
  assert.match(metrics, /review ?changes asked.*~\$1\.00 \(an estimate: the tokens it counted, at its model's price\)/, 'the estimated step itself, and how it was made');
  assert.match(metrics, /build.*\$2\.00/, 'the exact step');
  assert.doesNotMatch(metrics, /~\$2\.00/, 'the exact step has no ~');
});

// Bug it catches: a project's cost today showed an estimated cost as exact dollars.
test('Telemetry\'s Projects & Foremen marks an estimated project\'s cost today with ~', () => {
  const w = v2();
  const data = full();
  data.panels.machine.data.projects[0].todayEstimate = 1;
  deliver(w, data);
  assert.match(flat(shown(w, 'machine')), /Cost today~\$4\.25/, 'a project\'s cost today');
});

// Bug it catches: a Belt 3D card's details showed an estimated cost so far as exact dollars. jsdom runs no WebGL: a
// stand-in scene takes the panel's pick, as dashboard-view.belt3d.test.mjs does with its fuller one. It is set after
// v2's own canvas stand-in (getContext null), so the panel finds WebGL.
test('3D View marks an estimated cost so far with ~ in a card\'s details', async () => {
  const w = v2({ tab: 'belt3d', extra: `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
    window.DASH_BELT3D_SCENE = { createScene(o) { window.scene3d = { o, frame() { return true; }, resize() {} }; return window.scene3d; } };` });
  const data = full();
  data.panels.belt3d.data.belt.find((c) => c.card === 'c7-9').estimate = true;
  deliver(w, data);
  await settle();
  const box = w.document.querySelector('#panel-belt3d .b3-detail');
  w.scene3d.o.pick('sample:c7-9');
  // The cost is a measure (ctx.text), a count tile of turns after it: read the measure alone.
  const cost = () => Array.from(box.querySelectorAll('.fact-measure'), flat).find((t) => t.startsWith('Cost so far'));
  assert.equal(cost(), 'Cost so far~$0.50', 'an estimated card');
  w.scene3d.o.pick('sample:c3-63');
  assert.equal(cost(), 'Cost so far$1.25', 'a card with none stays exact');
});

// Landed and Cost keep their rows by card (issue 547): each new part drew every row anew, so the focus, a selection
// and an open tip in a row were lost at each change.
const nodes = (el) => Array.from(el.querySelectorAll('*'));
// Each node is the very node it was (identity, never an equal copy).
const same = (now, was, what) => {
  assert.equal(now.length, was.length, what);
  now.forEach((n, i) => assert.ok(n === was[i], `${what}: node ${i} (${n.tagName}.${n.className}) is a new node`));
};

// Bug it catches: a new Landed part with one more card drew every card's row again; the overall time's tip the owner
// had tapped open closed, and the Cost link they had focused lost the focus, at the next part. v2 shows Landed at Live
// Floor's Landed Today; Cost, at another view, is drawn too, so its focused link is checked on the same page.
test('a new Landed and Cost part or history with one more card keeps the other rows as the same nodes', async () => {
  const w = v2({ feed: true, query: '?tab=overview&view=landed', open: ['landed', 'cost'] });
  const es = w.sources[0], data = full();
  data.panels.landed.data.cards[0].earlier = [{ card: 'c5-6', start: iso(T0 - 9000000), end: iso(T0 - 8000000) }];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', data);
  const landed = shown(w, 'landed'), cost = w.document.getElementById('panel-cost');
  // A card's row found by its issue, as the page shows it now: a Landed list row, a Cost per-card table row.
  const lrow = (n) => Array.from(landed.querySelectorAll('li.row')).find((li) => li.querySelector(':scope > .row-main > .issue').textContent === `#${n}`);
  const crow = (n) => rowsOf(cost).find((tr) => issueOf(tr) === `#${n}`);
  const l1 = lrow(7), l2 = lrow(8), c1 = crow(63), c2 = crow(7);
  assert.ok(l1 && l2 && c1 && c2, 'each row is drawn under its key');
  const lnodes = [nodes(l1), nodes(l2)], cnodes = [nodes(c1), nodes(c2)];
  // The overall time's tip tapped open, and a Cost row's issue link focused.
  const overall = l1.querySelector('[data-tip]');
  // jsdom lays nothing out: the overall time is 50 px lower for each row above its own, 20 px high.
  overall.getBoundingClientRect = () => {
    const top = Array.from(l1.parentNode.children).indexOf(l1) * 50;
    return { left: 0, top, right: 100, bottom: top + 20, width: 100, height: 20 };
  };
  const frames = () => { for (const f of w.frames.splice(0)) f(); };
  overall.click();
  const pop = w.document.getElementById('tip');
  assert.equal(pop.hidden, false, 'the tapped overall time shows its tip');
  assert.equal(pop.style.top, '24px', 'the tip opens under the overall time of the first row');
  const link = c1.querySelector('a.issue');
  link.focus();
  assert.ok(w.document.activeElement === link, 'the Cost link has the focus');
  // After a new part or history (by: what came, n: the issue of the card it brought): each other row and its nodes kept.
  const kept = (by, n) => {
    assert.ok(lrow(n), `Landed draws the new card after ${by}`);
    assert.ok(crow(n), `Cost draws the new card after ${by}`);
    assert.ok(lrow(7) === l1 && lrow(8) === l2, `Landed keeps each other row after ${by}`);
    same(nodes(l1), lnodes[0], `Landed card c5-7 keeps each of its nodes after ${by}`);
    same(nodes(l2), lnodes[1], `Landed card c6-8 keeps each of its nodes after ${by}`);
    assert.ok(crow(63) === c1 && crow(7) === c2, `Cost keeps each other row after ${by}`);
    same(nodes(c1), cnodes[0], `Cost card c3-63 keeps each of its nodes after ${by}`);
    same(nodes(c2), cnodes[1], `Cost card c5-7 keeps each of its nodes after ${by}`);
    assert.ok(l1.isConnected && c1.isConnected, `the kept rows are still on the page after ${by}`);
    assert.equal(pop.hidden, false, `the open tip stays open after ${by}`);
    assert.ok(w.document.activeElement === link, `the Cost link keeps the focus after ${by}`);
  };

  const lpart = clone(data.panels.landed);
  lpart.data.cards.unshift({ repo: 'sample', card: 'c9-11', issue: 11, title: 'Landed last', url: null, step: 'landed', time: iso(T0 - 60000), start: iso(T0 - 600000), tookSec: 540, usd: 0.25, reviews: 1, followups: [], sha: 'def', pushed: true });
  es.emit('panel', { id: 'landed', part: lpart, updatedAt: iso(T0) });
  const cpart = clone(data.panels.cost);
  cpart.data.cards.perCard.push({ repo: 'sample', card: 'c9-11', issue: 11, title: 'Landed last', url: null, todayUsd: 0.25, weekUsd: 0.25, state: 'landed' });
  es.emit('panel', { id: 'cost', part: cpart, updatedAt: iso(T0) });
  tick(w, 1000);
  frames();
  kept('a new live part', 11);
  // Bug it catches: the tip stayed where the row was when it opened, over the new row now drawn there.
  assert.equal(pop.style.top, '74px', 'the open tip follows its row down one place');

  // Bug it catches: a newer history drew Landed and Cost whole, so it drew every row again, though only one card came.
  const hist = clone(full().panels);
  hist.landed.data.cards.push({ repo: 'sample', card: 'c4-12', issue: 12, title: 'Landed early', url: null, step: 'landed', time: iso(T0 - 9000000), start: iso(T0 - 9600000), tookSec: 600, usd: 0.5, reviews: 1, followups: [], sha: 'fed', pushed: true });
  hist.cost.data.cards.perCard.push({ repo: 'sample', card: 'c4-12', issue: 12, title: 'Landed early', url: null, todayUsd: 0.5, weekUsd: 0.5, state: 'landed' });
  w.historyBody = { updatedAt: iso(T0), panels: hist };
  w.clock += 60000;
  later(w);
  await settle(); await settle();
  frames();
  kept('a newer history', 12);
});

// --- The rule Pick settings in Cost (#763) ---

// Bugs this guards: the panel showed a group's whole spend as its spend per landed card (no division by the cards
// that landed), or a part sum for a group with an unpriced step. The snapshot's sum of a group's spend, blocked
// attempts in it, is the engine's (t_picktable, conveyor/tests/modelpick.test.sh); this case is given that sum. Group
// small docs: $10 over 3 cards, 2 landed (one on its first try, 4 review rounds), so $5.00 per landed card; group
// small code has a step with no price: unknown.
test("Cost: the Pick settings table divides each group's spend by its landed cards, and shows unknown for an unpriced step", () => {
  const w = v2({ query: COST });
  const d = full();
  d.panels.cost.data.cards.picks = [
    { repo: 'sample', group: 'small docs', model: 'claude-sonnet-5-5', effort: 'medium', cards: 3, landed: 2, usd: 10, firstTry: 1, reviews: 4, open: 1 },
    { repo: 'sample', group: 'small code', model: 'claude-sonnet-5-5', effort: 'medium', cards: 2, landed: 1, usd: null, firstTry: 1, reviews: 1, open: 1 },
  ];
  deliver(w, d);
  const row = (g) => Array.from(panel(w, 'cost').querySelector(`table.picks tr[data-group="${g}"]`).cells, (c) => c.textContent);
  assert.deepEqual(row('small docs').slice(1), ['small docs', 'claude-sonnet-5-5 medium', '3', '$5.00', '50%', '2.00', '1']);
  assert.deepEqual(row('small code').slice(3, 8), ['2', 'unknown: a step has no price', '100%', '1.00', '1']);
});

// Bugs this guards (#828): a group whose trial challenger was dropped after two blocked trial cards, or a trial card
// whose change touches pipeline files its issue does not name, was not shown to the owner.
test('Cost: Pick settings trials shows each dropped challenger and each flagged trial card', () => {
  const w = v2({ query: COST });
  const d = full();
  d.panels.cost.data.cards.trials = {
    dropped: [{ repo: 'sample', group: 'small docs', model: 'claude-sonnet-5-5', effort: 'medium', cards: ['c1-5', 'c1-10'] }],
    flagged: [{ repo: 'sample', card: 'c1-15', issue: 15, group: 'small code', files: ['ci/deploy.sh'] }],
  };
  deliver(w, d);
  const p = panel(w, 'cost');
  // Bug it catches: the dropped challenger as one sentence, its group, builder and blocked cards with no label (#2957).
  const dropped = p.querySelector('ul.trials li[data-dropped="small docs"]');
  assert.deepEqual([flat(dropped.querySelector('.chip')), ...Array.from(dropped.querySelectorAll('.fact-measure'), factText), ...countTiles(dropped),
    ...Array.from(dropped.querySelectorAll('.fact-card'), (c) => c.textContent), flat(dropped.querySelector('.foot'))],
  ['no more trials', 'Group small docs', 'Builder claude-sonnet-5-5', 'Effort medium','2 trial cards blocked', 'c1-5', 'c1-10', 'Cards in this group build on the default builder.'], dropped.outerHTML);
  assert.ok(dropped.querySelector('.fact-count').classList.contains('fact-bad'), 'the blocked trial cards are a red tile');
  // Bug: the line said the review and judge use the defaults, but a reviewer or judge set for the issue (control card)
  // keeps the trial and is the one used (percard, lib/control.sh).
  assert.match(p.querySelector('ul.trials li[data-flagged="c1-15"]').textContent,
    /#15: .*pipeline files .*ci\/deploy\.sh\. Its review and judge use the project's settings, unless you set them for the issue\.$/);
});

// The judge replay study (#765) beside the pick table: the last replay, Estimate (no model called) and Run.
// Bugs this guards: the panel did not show how often the replay judge agreed, the findings where it differs or its
// cost against the recorded judge's; Run was sent before the owner saw the estimate, or on one click; an estimate or
// a run went out with another model or effort than the ones picked; one left-out review read "1 reviews were" (#856).
test('Cost: the judge replay shows the last result, and runs only after its estimate and a second click', async () => {
  const w = v2({ query: COST });
  const d = full();
  d.panels.cost.data.cards.replays = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample-project', judge: { choices: ['claude-haiku-5-5'], allowed: { claude: ['claude-haiku-5-5'] }, clis: { claude: { efforts: ['low', 'medium'] } } },
    last: { time: '2026-11-08T12:00:00Z', model: 'claude-haiku-5-5', effort: 'low', reviews: 3, skipped: 1, findings: 3, agree: 2, unanswered: 1, usd: 0.3, recordedUsd: 6,
      differ: [{ card: 'c1-7', issue: 7, url: 'https://github.com/example/sample-project/issues/7', n: 2, finding: '[P2] a.txt:1 F-two', recorded: 'decline', replay: 'accept', reason: 'the change causes it: `git diff` shows it' }] } }];
  deliver(w, d);
  const box = () => panel(w, 'cost').querySelector('.replay[data-repo="sample"]');
  // Bug it catches: the last replay as one sentence whose facts have no label (#2957); the agreed findings with no bar;
  // why a review was left out cut from its sentence.
  const last = box().querySelector('.replay-last');
  // Bug it catches (#2957 review): the date of the last replay (Ran) left out of the row.
  assert.deepEqual(Array.from(last.querySelectorAll('.fact-measure'), (m) => factText(m).trim()),
    ['Model claude-haiku-5-5', 'Effort low', 'Ran 11/08/2026, 7:00 AM', 'Agreed with the recorded judge 2 of 3 findings', 'Cost $0.30', 'The recorded judge cost, on the same reviews $6.00'], last.outerHTML);
  assert.deepEqual(countTiles(last), ['3 reviews', '1 got no answer'], last.outerHTML);
  assert.equal(last.querySelector('.fact-share .fact-fill').style.width, '67%', 'the 2 of 3 findings agreed as a bar');
  // Bug it catches (#2957 review): why reviews were left out outside the Board's reason block.
  const skipped = box().querySelector('.why-block.replay-skipped');
  assert.deepEqual([skipped.dataset.by, flat(skipped.querySelector('.why-label')), flat(skipped.querySelector('.why-text'))],
    ['code', 'Left out', '1 review was left out: it had no diff, or not the diff that its judge read.'], box().outerHTML);
  const differ = box().querySelector('.replay-differ li');
  // The issue a link chip; the finding through the Board's text parts, its [P2] tag a chip.
  // Bug it catches (#2957 review): the issue chip was a span that could not open the issue.
  const issue = differ.querySelector('.row-main > .fact-issue');
  assert.deepEqual([issue.localName, issue.getAttribute('href'), issue.textContent, flat(differ.querySelector('.replay-finding .chip')), flat(differ.querySelector('.replay-finding'))],
    ['a', 'https://github.com/example/sample-project/issues/7', '#7', 'P2', 'P2 a.txt:1 F-two'], differ.outerHTML);
  // Bug it catches (#2957 review): each ruling, a state word, drawn as a measure and not a chip under its judge's name.
  assert.deepEqual([...Array.from(differ.querySelectorAll('.row-meta > *'), (x) => `${x.className}: ${flat(x)}`)],
    ['stat-label: The recorded judge', 'chip chip-quiet: decline', 'stat-label: The replay', 'chip chip-info: accept'], differ.outerHTML);
  // Bug it catches (#2957 review): the replay judge's reason as plain text, its backticks shown and not a code span.
  const why = differ.querySelector(':scope > .why-block[data-by="judge"]');
  assert.deepEqual([flat(why.querySelector('.why-label')), flat(why.querySelector('.why-text')), why.querySelector('.why-text code') && why.querySelector('.why-text code').textContent],
    ['The replay judge\'s reason', 'the change causes it: git diff shows it', 'git diff'], differ.outerHTML);
  assert.equal(act(box(), 'replay-run'), null, 'no Run before an estimate');
  const e = act(box(), 'replay-effort');
  e.value = 'low'; e.dispatchEvent(new w.Event('change'));
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('{"estimate":true,"model":"claude-haiku-5-5","effort":"low","reviews":3,"skipped":1,"findings":4,"usd":0.3,"recordedUsd":6}') };
  act(box(), 'replay-estimate').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'replay', args: ['claude-haiku-5-5', 'low', '--estimate'], repo: 'sample' }]);
  assert.match(box().querySelector('.replay-estimate').textContent, /About \$0\.30 to replay 4 findings of 3 reviews.* 1 review is left out: it has no diff, or not the diff that its judge read\./);
  // A second estimate with two left out keeps the plural.
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('{"estimate":true,"model":"claude-haiku-5-5","effort":"low","reviews":3,"skipped":2,"findings":4,"usd":0.3,"recordedUsd":6}') };
  act(box(), 'replay-estimate').click();
  await settle(); await settle();
  w.posts.splice(0);
  assert.match(box().querySelector('.replay-estimate').textContent, /About \$0\.30 to replay 4 findings of 3 reviews.* 2 reviews are left out: they have no diff, or not the diff that their judge read\./);
  act(box(), 'replay-run').click();
  await settle();
  assert.deepEqual(w.posts, [], 'one click sends no run');
  act(box(), 'replay-run').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'replay', args: ['claude-haiku-5-5', 'low'], repo: 'sample' }]);
  assert.match(box().querySelector('.answer-note').textContent, /The replay started/);
});
