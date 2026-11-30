// SPDX-License-Identifier: Apache-2.0
// The panels of #1940 drawn in place (ctx.patch, parts/app-parts.js): a row stays the node it is when it moves to
// another list (a Health check that turns failing), when a row before it leaves (each list keyed by the id its data
// carries), and a control on the page acts on and shows the draw on the page (an F-number's explanation, the bulk
// dismissal's note, a focused field). The row identity of each panel: dashboard-inplace.test.mjs.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, panel, expand, deliver, next, full, clone, settle, cases, T0, iso } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const bodyOf = (w, id) => panel(w, id).querySelector('.panel-body');
// The patch of the page's parts, as app.js hands it to the panels (DASH_APP.core).
const coreOf = (w) => { let app = null; w.DASH_APP.core((a) => { app = a; return {}; }); return app; };
const patchOf = (w) => coreOf(w).patch;
// Each node is the very node it was (===). deepEqual is no identity check here: jsdom keeps a node's state in private
// fields, so it takes a new node drawn the same as equal to the old one.
const sameNodes = (now, was, msg) => {
  assert.equal(now.length, was.length, `${msg}: ${now.length} nodes, not ${was.length}`);
  now.forEach((n, i) => assert.equal(n, was[i], `${msg}: node ${i} is a new node`));
};

// Bug it catches: the identity checks below used deepEqual, which succeeds when a row is drawn anew as a new node.
test('sameNodes: a new node drawn the same as the old one is refused', () => {
  const d = boot().document, draw = () => { const dt = d.createElement('dt'); dt.textContent = 'Codex limit'; return dt; };
  const old = draw(), now = draw();
  assert.deepEqual([now], [old], 'jsdom: deepEqual takes the two nodes as equal');
  assert.throws(() => sameNodes([now], [old], 'x'), /node 0 is a new node/, 'a new node is refused');
  assert.throws(() => sameNodes([], [old], 'x'), /0 nodes, not 1/, 'a node that left is refused');
  sameNodes([old, now], [old, now], 'the same two nodes');
});

// Bug it catches: patch matched a key only among one parent's children, so a check that crossed its limit (Codex at
// 89% then 90%) was taken out of "checks fine" and drawn anew in the failing list, and back.
test('health: a check that turns failing, then fine again, moves between the fold and the list as the same nodes', () => {
  const w = boot(), data = full();
  data.panels.health.data.limit.codex.usedPct = 89;
  deliver(w, data);
  const body = bodyOf(w, 'health'), dt = () => body.querySelector('dt[data-key="dt:Codex limit"]'), dd = () => body.querySelector('dd[data-key="dd:Codex limit"]');
  const was = [dt(), dd()];
  assert.ok(was[0] && was[0].closest('details.checks-fine'), `at 89% the Codex limit is a check fine: ${body.innerHTML.slice(0, 300)}`);
  const more = clone(data);
  more.panels.health.data.limit.codex.usedPct = 90;
  next(w, more);
  sameNodes([dt(), dd()], was, 'at 90% the label and the line are the nodes they were');
  assert.equal(dt().closest('details.checks-fine'), null, 'and they are in the failing list, out of the fold');
  assert.equal(dd().querySelector('.chip').textContent, '90% used', 'with the new figure');
  next(w, data);
  sameNodes([dt(), dd()], was, 'at 89% again the same nodes');
  assert.ok(dt().closest('details.checks-fine'), 'back in the fold');
});

// Bug it catches: a list with no keys was matched by place, so when its first row left, that row's node was given the
// next row's data and the next row's node was taken out (Cost's groups and trials, Health's flaky cases).
test('cost and health: when the first row of a list leaves, each row after it stays the node it was', () => {
  const w = boot(), data = full();
  expand(w, 'cost');  // collapsed, Cost is not drawn until it opens
  const pick = (group) => ({ repo: 'sample', group, model: 'claude-x', effort: null, cards: 2, usd: 4, landed: 2, estimate: 0, firstTry: 1, reviews: 2, open: 0 });
  data.panels.cost.data.cards.picks = [pick('docs'), pick('engine')];
  data.panels.cost.data.cards.trials = { dropped: [{ repo: 'sample', group: 'docs', model: 'claude-x', effort: null, cards: ['c1-1', 'c2-2'] }, { repo: 'sample', group: 'engine', model: 'claude-x', effort: null, cards: ['c3-3', 'c4-4'] }], flagged: [] };
  data.panels.health.data.records[0].flaky = [{ case: 'a.test.sh: one', count: 2 }, { case: 'b.test.sh: two', count: 1 }];
  deliver(w, data);
  const cost = bodyOf(w, 'cost'), health = bodyOf(w, 'health');
  const rows = () => ({
    group: cost.querySelector('table.picks tr[data-group="engine"]'), trial: cost.querySelector('ul.trials > li[data-dropped="engine"]'),
    flaky: Array.from(health.querySelectorAll('ul.flaky-list > li')).find((li) => li.textContent.includes('b.test.sh')),
  });
  const was = rows();
  assert.ok(was.group && was.trial && was.flaky, `each list draws its second row: ${Object.keys(was).filter((k) => !was[k])}`);
  const more = clone(data);
  more.panels.cost.data.cards.picks.shift(); more.panels.cost.data.cards.trials.dropped.shift(); more.panels.health.data.records[0].flaky.shift();
  more.panels.cost.data.cards.picks[0].cards = 3;
  next(w, more);
  const now = rows();
  for (const k of Object.keys(was)) assert.equal(now[k], was[k], `the ${k} row that stays is the node it was`);
  assert.equal(cost.querySelectorAll('table.picks tr[data-group]').length, 1, 'the group that left is taken out');
  assert.equal(now.group.children[3].textContent, '3', 'the kept group shows its new count');
  assert.equal(health.querySelectorAll('ul.flaky-list > li').length, 1, 'the flaky case that left is taken out');
});

// Same bug, on Projects and Foremen's waiting lines.
test('machine: a waiting line after one that left stays the node it was', () => {
  const w = boot({ tab: 'rules' }), data = full();
  expand(w, 'machine');  // collapsed, Machine is not drawn until it opens
  data.panels.machine.data.foremen[0].waiting = ['Conveyor: sample: blocked: #13', 'Conveyor: sample: blocked: #14'];
  deliver(w, data);
  const lines = () => Array.from(bodyOf(w, 'machine').querySelectorAll('.foreman-waiting > li')), was = lines()[1];
  assert.equal(was && was.textContent, 'Conveyor: sample: blocked: #14');
  const more = clone(data);
  more.panels.machine.data.foremen[0].waiting.shift();
  next(w, more);
  sameNodes(lines(), [was], 'the line that stays is the node it was, and the one that left is taken out');
});

// Same bug, on Metrics' step lines and its side-by-side table.
test('metrics: a step line and a project row after one that left stay the nodes they were', () => {
  const w = boot(), data = full();
  data.panels.metrics.data.compare = { projects: [{ repo: 'sample', landed: 2, leadSec: 60, usd: 1 }, { repo: 'widgetshop', landed: 1, leadSec: 60, usd: 1 }], machine: { landed: 3, leadSec: 60, usd: 2 } };
  deliver(w, data);
  const body = bodyOf(w, 'metrics'), steps = () => Array.from(body.querySelectorAll('li[data-key="sample/c5-7"] ol.timeline > li'));
  const rows = () => ({ step: steps().find((li) => li.textContent.startsWith('test')), project: body.querySelector('table.metrics-compare tr[data-project="widgetshop"]') });
  const was = rows();
  assert.ok(was.step && was.project, `each list draws its later row: ${Object.keys(was).filter((k) => !was[k])}`);
  const more = clone(data), c = more.panels.metrics.data.cards[0];
  c.metrics = { ...c.metrics, timeline: c.metrics.timeline.slice(1) };
  more.panels.metrics.data.compare.projects.shift();
  next(w, more);
  const now = rows();
  for (const k of Object.keys(was)) assert.equal(now[k], was[k], `the ${k} row that stays is the node it was`);
  assert.equal(steps().length, 2, 'the step line that left is taken out');
  assert.equal(body.querySelector('table.metrics-compare tr[data-project="sample"]'), null, 'the project that left is taken out');
});

// Bug it catches: a row drawn again in place keeps its explanation node, but its F-number button comes anew, and the
// new button wrote its explanation into its own draw's node, off the page: a click showed nothing.
test('declined: an F-number clicked after its row was drawn again shows its explanation on the page', () => {
  const w = boot({ open: ['declined'] }), data = full();  // collapsed, it is not drawn until it opens
  const findings = [{ n: 1, finding: '[P1] a.txt:2 reads the old word. Proof: a.txt:2 still says it' }];
  data.panels.declined.data.lines = [{ repo: 'sample', id: 'd00000000000a', time: iso(T0 - 60000), card: 'c3-63', issue: 63, url: null, finding: '[P1] a.txt:2 the old word again',
    by: 'judge', why: 'the same as F1 with nothing new', built: null, dismissed: null, round: 2, findings }];
  deliver(w, data);
  const row = () => bodyOf(w, 'declined').querySelector('.rows > li'), was = row();
  const more = clone(data);
  more.panels.declined.data.lines[0].finding = '[P1] a.txt:2 the old word again, renamed';
  next(w, more);
  assert.equal(row(), was, 'the row is the node it was');
  row().querySelector('button[data-act="finding"]').click();
  const said = row().querySelector('.finding-said');
  assert.ok(said && !said.hidden, `the explanation on the page is open: ${row().innerHTML.slice(0, 400)}`);
  assert.match(said.textContent, /^F1, review round 2: /, 'and says the finding');
  assert.equal(row().querySelector('button[data-act="finding"]').getAttribute('aria-expanded'), 'true', 'the button on the page says it is open');
});

// Bug it catches: the answer's redraw put "Not dismissed" in the note on the page, then patch copied its own draw's
// empty note over it, so a refused bulk dismissal said nothing.
test('declined: a bulk dismissal the build machine refuses says why in the note on the page', async () => {
  const w = boot({ open: ['declined'] }), data = full();  // collapsed, it is not drawn until it opens
  deliver(w, data);
  const all = () => panel(w, 'declined').querySelector('.panel-head button[data-act="dismiss-all"]');
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('that line is no longer open') };
  all().click();
  await settle();
  all().click();
  for (let i = 0; i < 4; i += 1) await settle();
  assert.equal(w.posts.length, 1, 'one request was sent');
  assert.equal(bodyOf(w, 'declined').querySelector(':scope > p.foot > .answer-note').textContent, 'Not dismissed: that line is no longer open');
});

// Bug it catches: patch kept every focused field as it was, so a field the owner only focused kept the value and the
// handler of an older draw (the Release version, Benchmarks' Select all): it now comes anew, with the focus and the
// caret; a field the owner typed in stays, with the text typed.
test('patch: a focused field not typed in and a focused checkbox come anew with the focus; a field typed in stays', () => {
  const w = boot(), patch = patchOf(w), d = w.document, box = d.createElement('div');
  d.body.append(box);
  const draw = (v) => {
    const t = d.createElement('input'), c = d.createElement('input'), s = d.createElement('textarea');
    t.type = 'text'; t.className = 'version'; t.value = v; c.type = 'checkbox'; c.className = 'all'; s.className = 'body'; s.value = v;
    return [t, c, s];
  };
  patch(box, draw('1.2.0'));
  const [t, c, s] = box.children;
  t.focus(); t.setSelectionRange(2, 2);
  patch(box, draw('1.3.0'));
  assert.ok(box.children[0] !== t && box.children[0].value === '1.3.0', `a focused field not typed in shows the new value: ${box.children[0].value}`);
  assert.equal(d.activeElement, box.children[0], 'and has the focus');
  assert.notEqual(box.children[1], c, 'a checkbox comes anew at each draw');
  box.children[1].focus();
  const c2 = box.children[1];
  patch(box, draw('1.4.0'));
  assert.ok(box.children[1] !== c2 && d.activeElement === box.children[1], 'a focused checkbox comes anew with the focus');
  const s2 = box.children[2];
  s2.focus(); s2.value = 'typed'; s2.dispatchEvent(new w.Event('input', { bubbles: true }));
  patch(box, draw('1.5.0'));
  assert.ok(box.children[2] === s2 && s2.value === 'typed' && d.activeElement === s2, 'a focused field typed in stays, with its text');
  assert.notEqual(s, s2, 'the field was drawn anew before it was typed in');
  s2.blur(); s2.focus();
  patch(box, draw('1.6.0'));
  assert.ok(box.children[2] !== s2 && box.children[2].value === '1.6.0', 'a field left and focused again, not typed in since, shows the new value');
});

// Bug it catches: lines with no key were matched by place, so a fixed line after one that left took the left line's
// node, and its own was taken out.
test('patch: an unkeyed line drawn the same keeps its node when a line before it leaves', () => {
  const w = boot(), patch = patchOf(w), d = w.document, box = d.createElement('ul');
  d.body.append(box);
  const draw = (...ts) => ts.map((t) => { const li = d.createElement('li'); li.textContent = t; return li; });
  patch(box, draw('one', 'two', 'three'));
  const [, two, three] = box.children;
  patch(box, draw('two', 'three'));
  sameNodes(Array.from(box.children), [two, three],`the lines that stay are their nodes: ${box.innerHTML}`);
});

// Bug it catches: a kept row's part that changed (Needs you's fold, whose clock times a new Time wrote again) was
// drawn anew with each fold in it closed, so the reader lost the step they had open. Two folds of one kind, the second
// open: it is matched by its place among them, not by its kind alone.
test('renew: a part drawn anew keeps the folds the reader left open, each by its place among the folds of its kind', () => {
  const w = boot(), app = coreOf(w), d = w.document;
  const row = (at) => {
    const li = d.createElement('li');
    li.innerHTML = `<details class="more"><summary>More</summary><details class="step"><summary>Build ${at}</summary></details><details class="step"><summary>Review ${at}</summary></details></details>`;
    return li;
  };
  const li = app.marked(row('11:25 AM'));
  d.body.append(li);
  const more = li.querySelector('details.more');
  more.open = true;
  li.querySelectorAll('details.step')[1].open = true;
  app.renew(li, row('11:25'));
  const now = li.querySelector('details.more');
  assert.notEqual(now, more, 'the fold whose text changed is drawn anew');
  assert.deepEqual([now.open, ...Array.from(now.querySelectorAll('details.step'), (x) => x.open)], [true, false, true], `the folds are open as the reader left them: ${li.innerHTML}`);
});
