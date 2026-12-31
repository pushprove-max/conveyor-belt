// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination on its page in jsdom: the lanes planner at Rules › Lanes, under Cards at once
// (parts/rules-lanes.js): the control record's lanes and laneLend, sent as `control lanes edit <json>` and
// `control lanes lend on|off`, and the queue now through them. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, ruled, rulesP, issuesP, key } from './dashboard-view.helpers.mjs';
import { coreOf, v2 } from './dashboard-view.ct2-helpers.mjs';

// The Rules part at <cap> cards at once (the record's), with its lanes (undefined: no key) and laneLend, and its queue:
// #21 pinned, a review follow-up #20, #22, and a ready Tests page card; more(part), when given, changes it further.
function data(cap, lanes, lend, more) {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, cap };
  if (lanes !== undefined) r.control.lanes = lanes;
  if (lend !== undefined) r.control.laneLend = lend;
  r.queue = r.queue.map((x) => ({ ...x, cardKind: x.issue === 20 ? 'followup' : 'issue' }));
  r.cards = [{ card: 'c20261101T000000-sample-0', title: 'Split the test file f.test.sh', kind: 'Tests page', cardKind: 'test', held: false, rule: null, waitsFor: [], pins: ['c20261101T000000-sample-0'] }];
  // No card on the belt, as no lane is held: the forecast starts at most Cards at once less the cards on the belt.
  r.building = 0;
  if (more) more(r);
  return d;
}
// v2's page at Rules › Lanes (the view that draws the whole planner) shown with that part, and the host answering each
// change with the record as it was: the page then shows that record again, so each action of a case starts from the
// same lanes.
function shownWith(cap, lanes, lend, more) {
  const w = v2({ query: '?tab=rules&view=lanes' }), d = data(cap, lanes, lend, more), rec = JSON.stringify(d.panels.rules.data.control);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(rec) };
  deliver(w, d);
  return w;
}
const row = (w) => ruled(w).querySelector('[data-rule="lanes"]');
const lane = (w, n) => act(row(w), `lane-${n}`);
// The changes sent, without the change each Undo step undoes (undoes: undoRun, panels/rules.js;
// dashboard-view.ct2-rules-undo-check.test.mjs checks it).
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map(({ body: { undoes, ...b } }) => b); };
// A change sends a lane for each card at once, Card 1 first: the lanes it changes, null for each other (`lanes edit`).
const lanesSent = (edit) => [{ action: 'lanes', args: ['edit', JSON.stringify(edit)], repo: 'sample' }];

test('Add lane raises Cards at once without replacing the existing lanes or their kinds', async () => {
  const w = shownWith(2, [['issue'], ['test']], true);
  const add = act(ruled(w), 'lanes-add');
  assert.equal(add.hidden, false);
  assert.deepEqual(await sent(w, () => add.click()), [{ action: 'cap', args: ['3'], repo: 'sample' }]);
});
// Its Undo sends the lanes it changes back, from the lanes the host answered the change with (`lanes edit ... from`).
const undoSent = (edit, held) => [{ action: 'lanes', args: ['edit', JSON.stringify(edit), 'from', JSON.stringify(held)], repo: 'sample' }];
// A starting shape sends every lane drawn, from the record's lanes as the snapshot has them: the same form.
const shapeSent = undoSent;
// The Undo of a lower cap sends the cap and the lanes it cut in one step (`cap <back> keep edit ... from`, capSend()).
const capUndoSent = (back, edit, held) => [{ action: 'cap', args: [back, 'keep', 'edit', JSON.stringify(edit), 'from', JSON.stringify(held)], repo: 'sample' }];
// Each lane's kinds as shown, in order, with their numbers: ["1 Test fixes", ...] a lane.
const shown = (w) => Array.from(row(w).querySelectorAll('.lanes-lane'), (l) => Array.from(l.querySelectorAll('.lanes-body .lanes-tok'),
  (t) => `${t.querySelector('.lanes-rank').textContent} ${t.children[1].textContent}`));
// The queue now: each card's kind, what it is, and where it would start.
const queue = (w) => Array.from(row(w).querySelectorAll('.lanes-q'), (q) => [q.querySelector('.lanes-kind').textContent, q.querySelector('.lanes-what').textContent, q.querySelector('.chip').textContent]);
const alerts = (w) => Array.from(row(w).querySelectorAll('.lanes-alerts .chip'), (c) => c.textContent);
// A drop of <data> (what a drag carries) on el.
function drop(w, el, data) {
  const e = new w.Event('drop', { bubbles: true, cancelable: true });
  e.dataTransfer = { getData: () => data };
  el.dispatchEvent(e);
}

// Bug this guards: with one card at once the tab offered lanes that cannot apply: the one lane runs every kind.
// Bug this guards too: the row's heading and its Cards at once note were not the approved texts.
test('Rules lanes: at 1 card at once, the one open lane and its line, and no kinds to pick', () => {
  const w = shownWith(1, [['test']]);
  assert.equal(row(w).querySelector('.rules-key .rules-what').textContent, 'What each card on the belt may run', 'the heading at 1 card at once');
  // The note's own chip, checked whole: a match on the start of the controls' text also took `Cards at once set to 10`.
  assert.deepEqual(Array.from(row(w).querySelectorAll('.rules-ctl .lanes-one > .chip'), (c) => c.textContent), ['Cards at once set to 1'], 'the note at 1 card at once');
  assert.equal(row(w).closest('[data-set]').dataset.set, 'belt', 'the row is in the Belt & lanes set');
  assert.match(row(w).textContent, /Card 1.*Any kind: the only lane.*With one card at once there is one lane, and it runs every kind\. The tray and the lanes show from 2 cards at once\./, 'the line of the mockup');
  assert.equal(row(w).querySelector('[data-act^="lanes-kind-"]'), null, 'no tray of kinds');
});

// Bug this guards: at 1 card at once the one open lane showed only a note, not the card it would start now nor the queue
// through it, so a ready issue was nowhere in Rules › Lanes. With Card 1 held it runs a card now and starts none; with
// nothing queued it says so.
test('Rules lanes: at 1 card at once, the one lane says what it would start now, over the queue through it', () => {
  const now = (w) => row(w).querySelector('.lanes-one > .lanes-lane > .lanes-now').textContent;
  let w = shownWith(1);
  assert.match(now(w), /would start now.*#21 Later/, 'the first card in pick order');
  assert.deepEqual(queue(w).map((q) => [q[1], q[2]]), [['#21 Later', 'starts on Card 1'], ['Split the test file f.test.sh', 'waits for its lane'],
    ['#20 Next up', 'waits for its lane'], ['#22 Last', 'waits for its lane']]);
  assert.deepEqual(alerts(w), ['Every kind has a lane'], 'the open lane runs every kind');
  w = shownWith(1, undefined, undefined, (r) => { r.lanesHeld = [1]; });
  assert.match(now(w), /it runs a card now/);
  assert.deepEqual(queue(w).map((q) => q[2]), Array(4).fill('waits for its lane'), 'Card 1 held: nothing starts');
  w = shownWith(1, undefined, undefined, (r) => { r.queue = []; r.cards = []; });
  assert.match(now(w), /nothing it runs is queued/);
  assert.equal(row(w).querySelector('.lanes-queue .board-empty').textContent, 'Nothing is queued.');
});

// Bug it catches: Cards at once lowered from 2 to 1 while the card on Card 2 still builds (building 1, lanesHeld [2]):
// the forecast read Card 1 as free and said an issue would start now, though the belt was at its cap.
test('Rules lanes: at 1 card at once with a card still on Card 2, nothing would start now', () => {
  const w = shownWith(1, undefined, undefined, (r) => { r.lanesHeld = [2]; r.building = 1; });
  assert.match(row(w).querySelector('.lanes-one > .lanes-lane > .lanes-now').textContent, /the belt is full/, 'Card 1 free, the belt full');
  assert.deepEqual(queue(w).map((q) => q[2]), Array(4).fill('waits for its lane'), 'building 1 at cap 1: nothing starts');
});

// Bugs this guards: a lane's kinds showed out of their order or with no number; a tap on a kind, then on a lane (or Enter
// on each), gave the lane nothing, or gave it the kind first; Escape kept the kind picked.
test('Rules lanes: the lanes in order with their numbers, and a kind picked then a lane goes last on it', async () => {
  const w = shownWith(3, [[], ['test', 'red']]);
  // Bug this guards too: the heading was not the approved text, or the 1 card at once note showed at 3.
  assert.equal(row(w).querySelector('.rules-key .rules-what').textContent, 'What each card on the belt may run', 'the heading at 3 cards at once');
  assert.doesNotMatch(row(w).textContent, /Cards at once set to 1/, 'no 1 card at once note at 3');
  assert.deepEqual(shown(w),[[], ['1 Test fixes', '2 Main-red fixes'], []], 'each lane its kinds in order, numbered from 1');
  assert.match(lane(w, 1).textContent, /Card 1open.*Any kind/);
  assert.equal(row(w).querySelectorAll('[data-act^="lanes-kind-"]').length, 7, 'a token a kind in the tray');
  act(row(w), 'lanes-kind-release').click();
  assert.equal(act(row(w), 'lanes-kind-release').getAttribute('aria-pressed'), 'true', 'the kind picked is pressed');
  assert.equal(lane(w, 2).getAttribute('role'), 'button', 'a lane takes the kind picked');
  assert.deepEqual(await sent(w, () => lane(w, 2).click()), lanesSent([null, ['test', 'red', 'release'], null]), 'the kind goes last on the lane');
  act(row(w), 'lanes-kind-issue').click();
  assert.deepEqual(await sent(w, () => key(w, lane(w, 3), 'Enter')), lanesSent([null, null, ['issue']]), 'Enter on a lane gives it the kind');
  act(row(w), 'lanes-kind-issue').click();
  key(w, row(w), 'Escape');
  assert.equal(act(row(w), 'lanes-kind-issue').getAttribute('aria-pressed'), 'false', 'Escape drops the kind picked');
  assert.deepEqual(await sent(w, () => lane(w, 3).click()), [], 'a lane tapped with no kind picked sends nothing');
});

// Bug this guards: the count of changes out (DASH_APP.control) was one for every project, so a change out for one
// project (a Hold from the Board, not answered yet) made Order first in another project wait, though that change
// cannot move the other project's pins.
test('Order first in one project is sent while a change to another project is out', async () => {
  const w = v2({ query: '?tab=overview&view=issues' }), c = w.DASH_APP.control, d = full();
  d.panels.rules.data.open.issues = [20, 21].map((issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, priority: 'P2', labels: ['P2'] }));
  deliver(w, d);
  c.sending(1, 'widgetshop');  // the Board's change to widgetshop, still out (panels/board.js send)
  try {
    const all = issuesP(w).querySelector('[data-act="pick-all"]');
    all.checked = true; all.dispatchEvent(new w.Event('change', { bubbles: true }));
    act(issuesP(w), 'bulk-order').click();
    await settle();
    assert.deepEqual(w.posts.filter((p) => p.url === 'control').map((p) => [p.body.action, p.body.repo]).slice(0, 1), [['order', 'sample']], 'the order for sample is sent');
  } finally { c.sending(-1, 'widgetshop'); }
});

// Bugs this guards: the order of a lane's kinds could not be changed, × took off another kind, and a drag from the
// tray or from a lane put the kind in the wrong place; and each of them erased Card 4, saved past the 3 cards at once.
test('Rules lanes: up, down, × and drops change a lane\'s kinds and their order', async () => {
  const w = shownWith(3, [[], ['test', 'red'], [], ['issue']]);
  const tok = (k) => row(w).querySelector(`.lanes-lane:nth-child(2) .lanes-tok[data-kind="${k}"]`);
  assert.equal(act(row(w), 'lane-2-test-up').disabled, true, 'the first kind has no up');
  assert.deepEqual(await sent(w, () => act(row(w), 'lane-2-test-down').click()), lanesSent([null, ['red', 'test'], null]), 'down moves the kind after the next');
  assert.deepEqual(await sent(w, () => act(row(w), 'lane-2-red-up').click()), lanesSent([null, ['red', 'test'], null]), 'up moves the kind before the one above');
  assert.deepEqual(await sent(w, () => act(row(w), 'lane-2-test-off').click()), lanesSent([null, ['red'], null]), '× takes only that kind off');
  assert.deepEqual(await sent(w, () => drop(w, lane(w, 2), 'heal')), lanesSent([null, ['test', 'red', 'heal'], null]), 'a kind dropped on a lane from the tray goes last');
  assert.deepEqual(await sent(w, () => drop(w, tok('red'), 'release')), lanesSent([null, ['test', 'release', 'red'], null]), 'a kind dropped on a token goes before it');
  assert.deepEqual(await sent(w, () => drop(w, tok('test'), '1:red')), lanesSent([null, ['red', 'test'], null]), 'a token dragged above another in its lane goes before it');
  assert.deepEqual(await sent(w, () => drop(w, lane(w, 3), '1:test')), lanesSent([null, ['red'], ['test']]), 'a token dragged to another lane leaves its own, and both are sent');
  // jsdom gives a key on a button no click, so the button's own action sends nothing here: only the lane's could.
  act(row(w), 'lanes-kind-release').click();
  assert.deepEqual(await sent(w, () => key(w, act(row(w), 'lane-2-test-down'), 'Enter')), [], 'Enter on a token\'s down button, Release fixes picked, gives the lane no Release fixes');
});

// Bug this guards: lowering Cards at once dropped Card 3's kinds, and its Undo put back only the cap: Card 3 came
// back open. The host answers the cap as `control cap` does, with the lanes past it cut ([[], []]): the Undo's `from`
// is that answer, not the lanes drawn before the cap, which the host would refuse.
test('Rules lanes: Undo of a lower cap puts back the lanes it dropped', async () => {
  const w = shownWith(3, [[], [], ['test', 'red']]);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(2, [[], []]).panels.rules.data.control)) };
  assert.deepEqual(await sent(w, () => act(ruled(w), 'cards at once-down').click()), [{ action: 'cap', args: ['2'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()),
    capUndoSent('3', [null, null, ['test', 'red']], [[], []]),
    'Undo sends the cap with the lane it cut, from the lanes the host answered with, in one step');
});

// Bug this guards (self-heals list): at cap 3 with [[],[],["test"]], Cards at once lowered to 2, then Card 1 edited in
// another tab before the Board refreshed. The Undo sent the cap and its lanes as two steps; the host saved one, then
// the `from` check refused the other, so a refused Undo left part of it saved. It now sends one step, which the host
// (cap(), conveyor/pylib/control/core.py; t_undokeptcapedit) saves whole or refuses whole: nothing else is sent.
test('Rules lanes: Undo of a lower cap sends one step, so a refusal leaves no part of it saved', async () => {
  const w = shownWith(3, [[], [], ['test']]);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(2, [[], []]).panels.rules.data.control)) };
  assert.deepEqual(await sent(w, () => act(ruled(w), 'cards at once-down').click()), [{ action: 'cap', args: ['2'], repo: 'sample' }]);
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: control cap 3 keep edit: the lanes are [["red"],[]] now, not [[],[]]: they changed since; nothing changed') };
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), capUndoSent('3', [null, null, ['test']], [[], []]),
    'Undo of cap 2 (from 3), after Card 1 changed in another tab: one step, and nothing more once the host refuses it');
});

// Bug this guards: the older page kept the Undo of cap 3 lowered to 2 with [[],[],["test"]] in localStorage as two
// steps (`cap 3 keep`, then `lanes edit ... from`). Read back after the update, it still went as two: once the lanes
// changed in another tab, the host saved the cap and refused the lanes. It now goes as the one step capSend() saves.
test('Rules lanes: an Undo of a lower cap an older page kept as two steps sends one step', async () => {
  const old = { what: 'Cards at once 2', at: '2026-12-01T00:00:00.000Z', repo: 'sample', lanes: '[[],[]]', of: [['cap', ['2']]], rec: true,
    undo: [['cap', ['3', 'keep']], ['lanes', ['edit', '[null,null,["test"]]', 'from', '[[],[]]']]] };
  const w = v2({ query: '?tab=rules&view=lanes', store: { 'conveyor-board-rules-last': JSON.stringify({ sample: old }) } });  // LAST_KEY, panels/rules.js
  deliver(w, data(2, [[], []]));
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: control cap 3 keep edit: the lanes are [["red"],[]] now, not [[],[]]: they changed since; nothing changed') };
  assert.deepEqual(await sent(w, () => rulesP(w).querySelector('.rules-last [data-act="undo"]').click()), capUndoSent('3', [null, null, ['test']], [[], []]),
    'the kept Undo, sent after `control lanes` changed Card 1: one step, which the host refuses whole');
});

// Bug this guards: at 100 lanes of every kind, the Undo of Cards at once lowered to 99 sent the 100 lanes and the 99
// left beside them, over the Board's control body limit (MAX_CONTROL_BODY, dashboard_server_base.py: 8192 bytes): the
// server answered 413 and Card 100 stayed open.
test('Rules lanes: at 100 lanes of every kind, the Undo of a lower cap sends the cut lane alone, within the body limit', async () => {
  const all = ['issue', 'followup', 'test', 'red', 'release', 'hand', 'heal'], lanes = Array.from({ length: 100 }, () => all.slice());
  const w = shownWith(100, lanes);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(99, lanes.slice(0, 99)).panels.rules.data.control)) };
  assert.deepEqual(await sent(w, () => act(ruled(w), 'cards at once-down').click()), [{ action: 'cap', args: ['99'], repo: 'sample' }]);
  const posts = await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click());
  assert.deepEqual(posts, capUndoSent('100', [...Array(99).fill(null), all], lanes.slice(0, 99)),
    'Undo sends the cap with Card 100 alone, from the 99 lanes the host answered with');
  posts.forEach((p) => assert.ok(Buffer.byteLength(JSON.stringify(p)) <= 8192, `the request is within 8192 bytes: ${Buffer.byteLength(JSON.stringify(p))}`));
});

// Bug this guards: Default cuts more than one lane (at cap 100, lanes 7 to 100), and an Undo that put back only the
// first lane it cut, or each lane in the wrong place, passed the cases above, which cut one lane. Each lane here has its
// own kind, so a lane put back out of place shows.
test('Rules lanes: at 100 cards at once, the Undo of Default puts back each of the 94 lanes it cut, in place', async () => {
  const all = ['issue', 'followup', 'test', 'red', 'release', 'hand', 'heal'], lanes = Array.from({ length: 100 }, (_, i) => [all[i % all.length]]);
  const w = shownWith(100, lanes);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(null, lanes.slice(0, 6)).panels.rules.data.control)) };
  assert.deepEqual(await sent(w, () => act(ruled(w), 'cap-off').click()), [{ action: 'cap', args: ['off'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()),
    capUndoSent('100', [...Array(6).fill(null), ...lanes.slice(6)], lanes.slice(0, 6)),
    'Undo of Default (from 100) sends the cap with Card 7 to Card 100 each with its kind, from the 6 lanes the host answered with');
});

// Bug this guards: at cap 2 with more lanes saved (`control lanes`), an edit sent only the two lanes drawn, and
// `control lanes` replaced the saved list, so the others were lost with their kinds; Undo put back only the two. The
// edit and its Undo each send only the lanes they change, so the host keeps the rest (t_lanesedit).
// The host answers the edit with the lanes it saved, as `control lanes` does (self-heals list h65e2e60e98d0): answered
// with the lanes before the edit, the case expected an Undo from those, which the host's from check refuses.
test('Rules lanes: an edit and its Undo send only the lanes they change', async () => {
  const w = shownWith(2, [['issue'], [], ['test'], [], ['red']]), saved = [[], [], ['test'], [], ['red']];
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(2, saved).panels.rules.data.control)) };
  assert.deepEqual(await sent(w, () => act(row(w), 'lane-1-issue-off').click()), lanesSent([[], null]), 'Taking GitHub issues off Card 1 at cap 2 sends Card 1 open and keeps the rest');
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), undoSent([['issue'], null], saved),
    'Undo of it sends Card 1 as it was and keeps the rest, from the lanes the host saved');
});

// Bug this guards: a starting shape sent only the lanes that differ from the snapshot, null for the rest. Drawn at cap 2
// with `[["issue"],[]]`, All open sent `[[],null]`; a `control lanes '[["issue"],["test"]]'` saved before the Board's
// refresh kept Card 2 for Test fixes, and the shape showed as done. A shape sends every lane drawn; its Undo sends only
// the lanes it changed, and the host keeps each lane past those drawn (t_lanesedit).
test('Rules lanes: a starting shape sends every lane drawn, and its Undo only the lanes it changed', async () => {
  const w = shownWith(2, [['issue'], []]);
  // The host answers with the lanes All open saved (self-heals list h65e2e60e98d0): the Undo goes from those.
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(2, [[], []]).panels.rules.data.control)) };
  assert.deepEqual(await sent(w, () => act(row(w), 'lanes-shape-open').click()), shapeSent([[], []], [['issue'], []]), 'All open at cap 2 sends both lanes open, Card 2 too');
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), undoSent([['issue'], null], [[], []]),
    'Undo of All open sends Card 1 as it was and keeps Card 2 as the host has it, from the lanes the host saved');
});

// Bug this guards: the Undo of All open sent the change it undoes (undoes) with its `from <the lanes drawn>`; the
// engine made it again over the lanes All open had saved, its `from` failed, and every such Undo was refused (412)
// with no save since. The change goes without its `from` (t_undokeptlanesrare runs it on the engine).
test('Rules lanes: the Undo of a starting shape sends the change it undoes without its from', async () => {
  const w = shownWith(2, [['issue'], ['test']]);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(data(2, [[], []]).panels.rules.data.control)) };
  act(row(w), 'lanes-shape-open').click(); await settle(); await settle();
  w.posts.splice(0);
  act(rulesP(w).querySelector('.rules-note'), 'undo').click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.undoes), [[['lanes', ['edit', '[[],[]]']]]]);
});

// Bug this guards: drawn at cap 2 with `[["issue"],[]]`, after a `control lanes '[["issue"],["test"]]'` the Board had
// not read, All open saved `[[],[]]` and erased Card 2's Test fixes; its Undo, made from the lanes drawn, sent
// `[["issue"],null]`, so Card 2 stayed open. The shape goes `from` the lanes drawn, and the host, which holds others by
// now, refuses it (t_laneseditfrom): nothing is erased, and no Undo is offered for a change that was not made.
test('Rules lanes: a starting shape after a `control lanes` the Board has not read changes nothing', async () => {
  const w = shownWith(2, [['issue'], []]);
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: control lanes from: the lanes are [["issue"],["test"]] now, not [["issue"],[]]: they changed since; nothing changed') };
  assert.deepEqual(await sent(w, () => act(row(w), 'lanes-shape-open').click()), shapeSent([[], []], [['issue'], []]),
    'All open, drawn from [["issue"],[]] at cap 2, is sent from those lanes');
  assert.match(row(w).querySelector('.rules-seg + .af-why[role="alert"]').textContent, /^Not done: .*they changed since/, 'the refusal shows beside the control');
  assert.equal(rulesP(w).querySelector('.rules-note').textContent, '', 'refusal is not duplicated in .rules-note');
  assert.equal(rulesP(w).querySelector('.rules-note [data-act="undo"]'), null, 'the note offers no Undo of All open');
});

// Bug this guards: an edit that sent two whole lists went over the Board's control body limit (MAX_CONTROL_BODY,
// dashboard_server_base.py: 8192 bytes) at 100 lanes of every kind, and the server answered 413.
test('Rules lanes: at 100 lanes of every kind, a move on Card 1 sends Card 1 alone, within the body limit', async () => {
  const all = ['issue', 'followup', 'test', 'red', 'release', 'hand', 'heal'], w = shownWith(100, Array.from({ length: 100 }, () => all.slice()));
  const posts = await sent(w, () => act(row(w), 'lane-1-issue-down').click());
  assert.deepEqual(posts, lanesSent([['followup', 'issue', ...all.slice(2)], ...Array(99).fill(null)]), 'the move sends Card 1 and null for the 99 others');
  assert.ok(Buffer.byteLength(JSON.stringify(posts[0])) <= 8192, `the request is within 8192 bytes: ${Buffer.byteLength(JSON.stringify(posts[0]))}`);
});

// Bug this guards: a starting shape sent with its `from` list could go over the Board's control body limit (8192
// bytes) at 100 lanes of every kind, the longest record, and the server answered 413.
test('Rules lanes: at 100 lanes of every kind, a starting shape and its from list are within the body limit', async () => {
  const all = ['issue', 'followup', 'test', 'red', 'release', 'hand', 'heal'], lanes = Array.from({ length: 100 }, () => all.slice());
  const w = shownWith(100, lanes), posts = await sent(w, () => act(row(w), 'lanes-shape-keep').click());
  assert.deepEqual(posts, shapeSent(Array.from({ length: 100 }, (_, i) => (i === 99 ? ['test', 'red'] : [])), lanes), 'One kept for test fixes sends the 100 lanes from the 100 drawn');
  assert.ok(Buffer.byteLength(JSON.stringify(posts[0])) <= 8192, `the request is within 8192 bytes: ${Buffer.byteLength(JSON.stringify(posts[0]))}`);
});

// Bug this guards: the three starting shapes sent other lanes than the mockup's, and the lend choice sent nothing.
test('Rules lanes: the starting shapes and the lend choice', async () => {
  const w = shownWith(3, [[], [], ['test', 'red']]);
  assert.equal(act(row(w), 'lanes-shape-keep').getAttribute('aria-pressed'), 'true', 'the lanes in force are One kept for test fixes');
  assert.equal(act(row(w), 'lanes-lend-off').getAttribute('aria-pressed'), 'true', 'Stays free for them is the default');
  assert.deepEqual(await sent(w, () => act(row(w), 'lanes-shape-split').click()), shapeSent([['issue'], ['followup'], ['test', 'red']], [[], [], ['test', 'red']]), 'A lane a kind, cut to 3 lanes');
  assert.deepEqual(await sent(w, () => act(row(w), 'lanes-shape-open').click()), shapeSent([[], [], []], [[], [], ['test', 'red']]), 'All open');
  assert.deepEqual(await sent(w, () => act(row(w), 'lanes-lend-on').click()), [{ action: 'lanes', args: ['lend', 'on'], repo: 'sample' }]);
});

// Bug this guards: the tab drew at most 8 lanes, so at 9 cards at once Card 9 and its kinds were not shown, and a
// change sent 8 lanes, which dropped Card 9's kinds.
test('Rules lanes: at 9 cards at once, 9 lanes, Card 9 with its kinds, and a change sends all 9', async () => {
  const nine = [[], [], [], [], [], [], [], [], ['test']];
  const w = shownWith(9, nine);
  assert.equal(row(w).querySelectorAll('.lanes-lane').length, 9, 'a lane for each card at once');
  assert.match(lane(w, 9).textContent, /^Card 9/, 'the 9th lane is Card 9');
  assert.deepEqual(shown(w)[8], ['1 Test fixes'], 'Card 9 shows its kind');
  act(row(w), 'lanes-kind-issue').click();
  assert.deepEqual(await sent(w, () => lane(w, 1).click()), lanesSent([['issue'], ...Array(8).fill(null)]), 'the change keeps Card 9');
});

// Bug this guards: at 2 cards at once with lanes saved past them (`control lanes` keeps them, and raising Cards at once
// brings them back), a change sent only the 2 lanes shown, and its Undo the same 2: Card 3's Test fixes were erased.
// The change and its Undo send no lane past those shown (`lanes edit`), so the host keeps each as its record has it.
test('Rules lanes: at 2 cards at once, a change and its Undo keep the lanes saved past them', async () => {
  const w = shownWith(2, [[], [], ['test'], ['red']]);
  assert.equal(row(w).querySelectorAll('.lanes-lane').length, 2, 'a lane for each card at once');
  // The host answers the edit with the lanes it left, as `lanes edit` does: the Undo's `from` must be those, not the
  // lanes before the edit, which the host would refuse.
  const before = w.reply, left = JSON.stringify(data(2, [['issue'], [], ['test'], ['red']]).panels.rules.data.control);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(left) };
  act(row(w), 'lanes-kind-issue').click();
  assert.deepEqual(await sent(w, () => lane(w, 1).click()), lanesSent([['issue'], null]), 'GitHub issues on Card 1 keeps Card 3 and Card 4');
  w.reply = before;
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), undoSent([[], null], [['issue'], [], ['test'], ['red']]),
    'Undo puts back Card 1 as it was and keeps Card 3 and Card 4, from the lanes the host answered the edit with');
  assert.deepEqual(await sent(w, () => act(row(w), 'lanes-shape-open').click()), shapeSent([[], []], [[], [], ['test'], ['red']]), 'All open opens the 2 lanes shown alone');
});

// Bug this guards: both Undos of a Lanes change sent the lanes kept when the change was made, so after `control lanes`
// changed them (Card 3 to Main-red fixes) and the Board read that, Undo put Card 3's Test fixes back over them.
test('Rules lanes: Undo of a Lanes change sends nothing once the lanes changed after it', async () => {
  const w = shownWith(2, [[], [], ['test']]);
  const left = data(2, [['issue'], [], ['test']]).panels.rules.data.control;
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(left)) };
  act(row(w), 'lanes-kind-issue').click();
  assert.deepEqual(await sent(w, () => lane(w, 1).click()), lanesSent([['issue'], null]), 'GitHub issues on Card 1 at cap 2');
  const last = () => rulesP(w).querySelector('.rules-last [data-act="undo"]');
  assert.ok(last(), 'Last change here has its Undo while the lanes are those the change left');
  next(w, data(2, [['issue'], [], ['red']]));
  await settle();
  const note = rulesP(w).querySelector('.rules-note');
  assert.deepEqual(await sent(w, () => act(note, 'undo').click()), [], 'the note\'s Undo after `control lanes [["issue"],[],["red"]]` sends nothing');
  assert.match(rulesP(w).querySelector('.rules-note').textContent, /^Not undone: the lanes changed since that change/, 'and says why');
  assert.equal(last(), null, 'Last change here shows no Undo over the lanes changed since');
  assert.deepEqual(shown(w), [['1 GitHub issues'], []], 'the lanes shown are the record\'s');
});

// Bug this guards: the Board had not read the `control lanes` saved after the change yet, so its own check passed and
// Undo sent Card 1 back over them. It now sends it `from` the lanes the change left, which the host checks under
// its lock (t_laneseditfrom), and shows the host's refusal.
test('Rules lanes: Undo of a Lanes change before the Board reads a later change sends the lanes it left', async () => {
  const w = shownWith(2, [[], [], ['test']]);
  const left = data(2, [['issue'], [], ['test']]).panels.rules.data.control;
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(left)) };
  act(row(w), 'lanes-kind-issue').click();
  await sent(w, () => lane(w, 1).click());
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: control lanes from: the lanes are [["issue"],[],["red"]] now, not [["issue"],[],["test"]]: they changed since; nothing changed') };
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()),
    undoSent([[], null], [['issue'], [], ['test']]), 'the note\'s Undo names the lanes the change left');
  assert.match(rulesP(w).querySelector('.rules-note').textContent, /^Not done: .*they changed since/, 'and shows the host\'s refusal');
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-last'), 'undo').click()),
    undoSent([[], null], [['issue'], [], ['test']]), 'so does the Undo in Last change here');
});

// Bug this guards: with no record in the host's answer, the lanes the change left are not known, so an Undo could
// overwrite lanes changed since; it is not offered as one that stands.
test('Rules lanes: Undo of a Lanes change answered with no record sends nothing', async () => {
  const w = shownWith(2, [[], [], ['test']]);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('saved') };
  act(row(w), 'lanes-kind-issue').click();
  assert.deepEqual(await sent(w, () => lane(w, 1).click()), lanesSent([['issue'], null]), 'GitHub issues on Card 1 at cap 2');
  assert.equal(rulesP(w).querySelector('.rules-last [data-act="undo"]'), null, 'Last change here shows no Undo');
  assert.deepEqual(await sent(w, () => act(rulesP(w).querySelector('.rules-note'), 'undo').click()), [], 'the note\'s Undo sends nothing');
});

// Bugs this guards: the preview said a card starts on a lane that does not run its kind, or kept the queue's order
// over a lane's order of kinds; a kind no lane runs had no warning, and "Every kind has a lane" showed beside one.
test('Rules lanes: the queue now says where each card would start, and which kinds no lane runs', () => {
  let w = shownWith(2, [[], ['test']]);
  assert.deepEqual(queue(w), [['GitHub issues', '#21 Later', 'starts on Card 1'], ['Test fixes', 'Split the test file f.test.sh', 'starts on Card 2'],
    ['Review follow-ups', '#20 Next up', 'waits for its lane'], ['GitHub issues', '#22 Last', 'waits for its lane']], 'in pick order: the pinned #21, the card, then the rest');
  assert.deepEqual(alerts(w), ['Every kind has a lane']);
  assert.match(lane(w, 2).querySelector('.lanes-now').textContent, /would start now.*Split the test file/);
  w = shownWith(2, [['issue'], ['followup', 'test']]);
  assert.deepEqual(queue(w).map((q) => [q[1], q[2]]), [['#21 Later', 'starts on Card 1'], ['#20 Next up', 'starts on Card 2'],
    ['Split the test file f.test.sh', 'waits for its lane'], ['#22 Last', 'waits for its lane']],
  'Card 2 starts the follow-up, first in its order, not the test card first in the queue; those that start are listed first');
  assert.deepEqual(alerts(w), ['Main-red fixes', 'Release fixes', 'Hand branches', 'Self-heals'].map((k) => `No lane runs ${k}: they stay in the queue`));
  w = shownWith(2, [['issue'], ['release']], true);
  assert.deepEqual(queue(w).map((q) => q[2]), ['starts on Card 1', 'starts on Card 2', 'waits for its lane', 'waits for its lane'], 'with lend, Card 2 lends itself: no release fix is queued');
  // Bugs this guards: the line said a card takes the first free lane that runs its kind, and then left out a lane's
  // order of kinds (Card 2 above starts the follow-up, not the test card first in the queue). With Card 1 open and
  // Card 2 for test fixes both free and the test card first (no pins), it starts on Card 2, the lane that names its kind.
  w = shownWith(2, [[], ['test']], undefined, (r) => { r.control.order = []; });
  assert.deepEqual(queue(w)[0], ['Test fixes', 'Split the test file f.test.sh', 'starts on Card 2'], 'the test card goes to the lane that names its kind');
  assert.equal(row(w).querySelector('.lanes-queue .rules-what').textContent,
    'in pick order. A lane with kinds starts the first of its kinds, in its order, that has a card in the queue. A card starts on such a lane before an open lane, and on an open lane before a lane that lends itself.');
});

// Bug this guards: the queue now was one list, each card's part only a chip, not the three parts (would start now,
// waits for an open slot, stays in the queue), each its own list under its heading, with their counts.
test('Rules lanes: the queue now in its three parts, with a count of each', () => {
  const tiers = (w) => Array.from(row(w).querySelectorAll('.lanes-queue > .lanes-flow'), (ol) => [ol.dataset.tier, ol.previousElementSibling.textContent,
    Array.from(ol.querySelectorAll('.lanes-what'), (x) => x.textContent)]);
  const counts = (w) => Array.from(row(w).querySelectorAll('.lanes-counts .chip'), (c) => c.textContent);
  // A free lane for issues, two ready issues and a queued test fix no lane takes.
  let w = shownWith(2, [['issue'], ['release']], undefined, (r) => { r.queue = r.queue.filter((x) => x.issue !== 20); });
  assert.deepEqual(tiers(w), [['now', '1. Would start now', ['#21 Later']], ['wait', '2. Waits for an open slot', ['#22 Last']],
    ['never', '3. Stays in the queue (no lane runs its kind)', ['Split the test file f.test.sh']]]);
  assert.deepEqual(counts(w), ['1 starts now', '1 waits for slot', '1 stays in queue']);
  // Every kind has a lane: no Stays in the queue part, nor its count; a part with no card has no heading.
  w = shownWith(2, [[], []]);
  assert.deepEqual(tiers(w).map((t) => [t[0], t[2].length]), [['now', 2], ['wait', 2]]);
  assert.deepEqual(counts(w), ['2 starts now', '2 waits for slot']);
  w = shownWith(2, [[], []], undefined, (r) => { r.queue = []; r.cards = []; });
  assert.deepEqual([tiers(w), counts(w)], [[], ['0 starts now', '0 waits for slot']], 'nothing queued');
});

// Bugs this guards: the preview gave a card a lane a card on the belt holds, left out the main-red fix the pick starts
// first, and listed an issue and a card the release limit keeps off the belt, none of which the pick does.
test('Rules lanes: the queue now leaves out held lanes and what the release limit holds, and shows the main-red fix', () => {
  const w = shownWith(3, [[], ['red'], ['test']], undefined, (r) => {
    r.lanesHeld = [1];
    r.red = [{ title: 'Main is red: x.test.sh: t_x' }];
    r.queue = r.queue.map((x) => (x.issue === 21 ? { ...x, release: '1.2.0' } : x));
    r.cards.push({ card: 'c20261101T000001-sample-0', title: 'Split the test file g.test.sh', kind: 'Tests page', cardKind: 'test', held: false, rule: null, waitsFor: [], pins: ['c20261101T000001-sample-0'], release: '1.2.0' });
  });
  assert.deepEqual(queue(w), [['Main-red fixes', 'Main is red: x.test.sh: t_x', 'starts on Card 2'], ['Test fixes', 'Split the test file f.test.sh', 'starts on Card 3'],
    ['Review follow-ups', '#20 Next up', 'waits for its lane'], ['GitHub issues', '#22 Last', 'waits for its lane']], 'Card 1 held: the open lane starts nothing');
  assert.match(lane(w, 1).querySelector('.lanes-now').textContent, /it runs a card now/);
});

// Bug this guards: the preview read only the first 25 queued cards, so a lane's first kind queued after them lost its
// place to a later kind of the lane: the pick reads the whole queue.
test('Rules lanes: a lane starts the first of its kinds queued anywhere in the queue, past the 25 the preview lists', () => {
  const w = shownWith(2, [['test', 'issue'], ['release']], undefined, (r) => {
    r.queue = Array.from({ length: 25 }, (_, i) => ({ ...r.queue[2], issue: 100 + i, title: `Plain ${i}`, cardKind: 'issue' }))
      .concat([{ ...r.queue[2], issue: 126, title: 'Flaky test: a.test.sh fails at random', cardKind: 'test' }]);
    r.cards = [];
  });
  assert.match(lane(w, 1).querySelector('.lanes-now').textContent, /#126/, 'Card 1 would start the flaky-test issue #126, its first kind');
  // Bug it catches too: a part whose cards all fell past the first 25 had a count chip but no list, so #126, the one
  // card that would start now, was in no part. The first 25 are listed, then the first card of each part not listed.
  const parts = Array.from(row(w).querySelectorAll('.lanes-queue > .lanes-flow'), (ol) => [ol.dataset.tier, ol.querySelectorAll('.lanes-q').length]);
  assert.deepEqual(parts, [['now', 1], ['wait', 25]], '25 issues wait, #126 past them starts now');
  assert.match(row(w).querySelector('.lanes-flow[data-tier="now"]').textContent, /#126/);
});

// Shared helper for the live-refresh tests: adds a repo URL and a backticked issue title so queued rows render <a href>.
const withLink = (r) => {
  r.repoUrl = 'https://github.com/example/sample';
  r.queue = r.queue.map((x) => (x.issue === 22 ? { ...x, title: 'Fix `conveyor/lib/pick.sh:1` order' } : x));
};

// Bug it catches (#3852): rules-place.js lacked NEST entries and RULES.stay for Rules › Lanes, button() used
// addEventListener instead of onclick, laneToken()/laneTray() used addEventListener for dragstart/drop, and values()
// skipped carry() on unchanged subtrees; every live refresh tore out and replaced the tray, lane bodies, tokens,
// segmented bars and queue, causing jumps, dropped clicks and aborted drags, or left stale handlers on kept nodes.
test('Rules lanes: live snapshot refresh keeps Lanes DOM nodes in place and runs handlers against the new snapshot', async () => {
  const w = shownWith(2, [['test', 'red'], [], ['release']], false, withLink);
  const segs = () => row(w).querySelectorAll('.lanes > .rules-seg');
  const seg0 = segs()[0], seg1 = segs()[1], shapeOpen = act(row(w), 'lanes-shape-open'), lendOn = act(row(w), 'lanes-lend-on');
  const tray = row(w).querySelector('.lanes-tray'), trayIssue = act(row(w), 'lanes-kind-issue');
  const lane1 = lane(w, 1), lane2 = lane(w, 2), body1 = lane1.querySelector('.lanes-body'), body2 = lane2.querySelector('.lanes-body');
  const tokTest = body1.querySelector('.lanes-tok[data-kind="test"]'), tokRed = body1.querySelector('.lanes-tok[data-kind="red"]');
  const tokTestOff = act(row(w), 'lane-1-test-off'), tokTestDown = act(row(w), 'lane-1-test-down'), tokRedUp = act(row(w), 'lane-1-red-up');
  const qBox = row(w).querySelector('.lanes-queue'), qCounts = qBox.querySelector('.lanes-counts'), qAlerts = qBox.querySelector('.lanes-alerts');
  const qWaitHead = qBox.querySelector('h5.lanes-tier[data-tier="wait"]'), qWaitList = qBox.querySelector('ol.lanes-flow[data-tier="wait"]');
  const qIssue22 = qBox.querySelector('li.lanes-q[data-issue="22"]'), qLink22 = qIssue22 && qIssue22.querySelector('a[href]');
  assert.ok(seg0 && seg1 && tray && tokTest && tokRed && qLink22, 'segmented bars, tray, lane tokens and queued link are drawn');

  // Refresh 1: change belt, queue, and lanes (Card 2 gains issue, Card 3 changes to heal, Card 1 tokens stay the same).
  const d1 = data(2, [['test', 'red'], ['issue'], ['heal']], false, (r) => {
    withLink(r); r.lanesHeld = [1]; r.building = 1;
    r.queue = r.queue.filter((x) => x.issue !== 20);
  });
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(d1.panels.rules.data.control)) };
  next(w, d1); await settle();
  assert.equal(segs()[0], seg0, 'Start from .rules-seg keeps its node');
  assert.equal(segs()[1], seg1, 'Lend .rules-seg keeps its node');
  assert.equal(act(row(w), 'lanes-shape-open'), shapeOpen, 'Start from button keeps its node');
  assert.equal(act(row(w), 'lanes-lend-on'), lendOn, 'Lend button keeps its node');
  assert.equal(row(w).querySelector('.lanes-tray'), tray, '.lanes-tray keeps its node');
  assert.equal(act(row(w), 'lanes-kind-issue'), trayIssue, 'tray kind button keeps its node');
  assert.equal(lane(w, 1), lane1, 'Card 1 keeps its node');
  assert.equal(lane(w, 2), lane2, 'Card 2 keeps its node');
  assert.equal(lane1.querySelector('.lanes-body'), body1, 'Card 1 .lanes-body keeps its node');
  assert.equal(lane2.querySelector('.lanes-body'), body2, 'Card 2 .lanes-body keeps its node');
  assert.equal(body1.querySelector('.lanes-tok[data-kind="test"]'), tokTest, 'Card 1 test token keeps its node');
  assert.equal(body1.querySelector('.lanes-tok[data-kind="red"]'), tokRed, 'Card 1 red token keeps its node');
  assert.equal(act(row(w), 'lane-1-test-off'), tokTestOff, '× button keeps its node');
  assert.equal(act(row(w), 'lane-1-test-down'), tokTestDown, '↓ button keeps its node');
  assert.equal(act(row(w), 'lane-1-red-up'), tokRedUp, '↑ button keeps its node');
  assert.equal(row(w).querySelector('.lanes-queue'), qBox, '.lanes-queue keeps its node');
  assert.equal(qBox.querySelector('.lanes-counts'), qCounts, '.lanes-counts keeps its node');
  assert.equal(qBox.querySelector('.lanes-alerts'), qAlerts, '.lanes-alerts keeps its node');
  assert.equal(qBox.querySelector('h5.lanes-tier[data-tier="wait"]'), qWaitHead, 'wait tier heading keeps its node');
  assert.equal(qBox.querySelector('ol.lanes-flow[data-tier="wait"]'), qWaitList, 'wait tier list keeps its node');
  assert.equal(qBox.querySelector('li.lanes-q[data-issue="22"]'), qIssue22, 'queued issue #22 row keeps its node');
  assert.equal(qIssue22.querySelector('a[href]'), qLink22, 'queued issue #22 link keeps its node');

  // Refresh 2: change only Card 3 (off-screen past cap 2) so .lanes outerHTML is unchanged; values() must still carry on().
  const d2 = data(2, [['test', 'red'], ['issue'], ['followup']], false, (r) => {
    withLink(r); r.lanesHeld = [1]; r.building = 1;
    r.queue = r.queue.filter((x) => x.issue !== 20);
  });
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(d2.panels.rules.data.control)) };
  next(w, d2); await settle();

  // Kept ↓, ↑, drop, ×, Start from and Lend act on the latest lanes (including Card 2's new ['issue'] and off-screen
  // Card 3's ['followup']). Run tokTestOff and shapeOpen last because their optimistic draws remove Card 1 tokens.
  assert.deepEqual(await sent(w, () => tokTestDown.click()), lanesSent([['red', 'test'], null]), 'kept ↓ button acts on the newest snapshot');
  assert.deepEqual(await sent(w, () => tokRedUp.click()), lanesSent([['red', 'test'], null]), 'kept ↑ button acts on the newest snapshot');
  assert.deepEqual(await sent(w, () => drop(w, tokRed, '1:issue')), lanesSent([['test', 'issue', 'red'], []]), 'drop onto kept token reads the newest snapshot lanes');
  assert.deepEqual(await sent(w, () => tokTestOff.click()), lanesSent([['red'], null]), 'kept × button acts on the newest snapshot');
  assert.deepEqual(await sent(w, () => shapeOpen.click()), shapeSent([[], []], [['test', 'red'], ['issue'], ['followup']]), 'kept Start from button acts on the newest snapshot');
  assert.deepEqual(await sent(w, () => lendOn.click()), [{ action: 'lanes', args: ['lend', 'on'], repo: 'sample' }], 'kept Lend button works after refreshes');

  // Dragstart on a kept tray button still carries its kind.
  const got = [];
  const ds = new w.Event('dragstart', { bubbles: true, cancelable: true });
  ds.dataTransfer = { setData: (k, v) => got.push([k, v]) };
  trayIssue.dispatchEvent(ds);
  assert.deepEqual(got, [['text/plain', 'issue']], 'kept tray button dragstart sends its kind');
});

// Bug it catches (#3852): without .lanes-one in NEST and .lanes-one a[href] in RULES.stay (rules-place.js), a live
// refresh at cap 1 replaced the queue and its links.
test('Rules lanes: live snapshot refresh at cap 1 keeps queue and link nodes in place', async () => {
  const w1 = shownWith(1, undefined, false, withLink);
  const q1 = row(w1).querySelector('.lanes-one .lanes-queue'), a1 = q1.querySelector('li.lanes-q[data-issue="22"] a[href]');
  assert.ok(q1 && a1, 'cap-1 queue and link are drawn');
  next(w1, data(1, undefined, false, (r) => { withLink(r); r.lanesHeld = [1]; r.building = 1; })); await settle();
  assert.equal(row(w1).querySelector('.lanes-one .lanes-queue'), q1, 'cap-1 .lanes-queue keeps its node');
  assert.equal(q1.querySelector('li.lanes-q[data-issue="22"] a[href]'), a1, 'cap-1 queued link keeps its node');
});

test('Refused Undo must not freeze Last change here in the old quiet hours zone and clock', async () => {
  const w = shownWith(2, [[], []], false, (r) => { r.control.rules.quiet = null; });
  const row = () => rulesP(w).querySelector('[data-rule="quiet"]');
  const input = act(row(), 'quiet-window');
  input.value = '10:00 PM-6:00 AM';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  let quiet = '03:00-11:00';
  w.reply = { ok: true, status: 200, text: async () => JSON.stringify({ mode: 'run', rules: { quiet } }) };
  await sent(w, () => act(row(), 'quiet-save').click());
  const last = () => rulesP(w).querySelector('.rules-last');
  assert.match(last().textContent, /Quiet hours 10:00 PM-6:00 AM EST/);
  quiet = '04:00-12:00';  // Another tab saved a different window.
  await sent(w, () => act(last(), 'undo').click());
  await settle();
  assert.equal(last().querySelector('button'), null);
  const app = coreOf(w);
  app.change(() => { app.prefs.timezone = 'Asia/Tokyo'; app.prefs.time = '24-hour'; });
  assert.match(last().textContent, /Quiet hours 12:00-20:00 GMT\+9/);
});

test('Changing timezone from Quiet hours must convert the visible draft and retain its UTC endpoints', async () => {
  const w = shownWith(2, [[], []], false, (r) => { r.control.rules.quiet = '02:00-06:00'; });
  const qrow = () => rulesP(w).querySelector('[data-rule="quiet"]');
  const input = () => act(qrow(), 'quiet-window');
  assert.equal(input().value, '9:00 PM-1:00 AM');
  input().value = '11:30 PM-1:30 AM';
  input().dispatchEvent(new w.Event('input', { bubbles: true }));
  w.meReply = { ok: true, json: async () => ({ user: 'member', role: 'member' }) };
  qrow().querySelector('.zone-link').click();
  await settle();
  await settle();
  const select = w.document.getElementById('acct-tz-select');
  select.value = 'Asia/Tokyo';
  select.dispatchEvent(new w.Event('change'));
  assert.equal(input().value, '1:30 PM-3:30 PM');
  assert.deepEqual(await sent(w, () => act(qrow(), 'quiet-save').click()),
    [{ action: 'rules', args: ['quiet=04:30-06:30'], repo: 'sample' }]);
});

// Bug it catches: Local quiet hours missing from Rules > Belt & lanes, sent invalid or equal-bound windows, or failed
// to send quiet=HH:MM-HH:MM and quiet=off.
// Sending the user's evening as UTC would pause picks five hours early on the fixture clock.
test('Rules quiet hours: renders under Belt & lanes, validates, saves, and turns off', async () => {
  const w = shownWith(2, [[], []], false, (r) => { r.control.rules.quiet = null; });
  const qrow = () => rulesP(w).querySelector('.rules-row[data-rule="quiet"]');
  assert.ok(qrow(), 'quiet row is rendered');
  assert.equal(qrow().closest('[data-set]').dataset.set, 'belt', 'quiet row is under Belt & lanes');
  assert.equal(qrow().dataset.keys, 'rules.quiet', 'quiet row declares control-defaults key');

  const input = qrow().querySelector('[data-act="quiet-window"]');
  input.value = '22:00-22:00';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(await sent(w, () => act(qrow(), 'quiet-save').click()), [], 'equal start/end is refused client-side');

  input.value = '10:00 PM-6:00 AM';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ mode: 'run', rules: { quiet: '03:00-11:00' } })) };
  assert.deepEqual(await sent(w, () => act(qrow(), 'quiet-save').click()), [{ action: 'rules', args: ['quiet=03:00-11:00'], repo: 'sample' }]);
  assert.equal(act(qrow(), 'quiet-window').value, '10:00 PM-6:00 AM');
  assert.ok(act(qrow(), 'quiet-off'), 'Off button appears when quiet hours are active');
  // Last change here used to show the host window, or keep the clock format in use at save time.
  const last = () => rulesP(w).querySelector('.rules-last-what').textContent;
  assert.match(last(), /Quiet hours 10:00 PM-6:00 AM EST/);
  const app = coreOf(w);
  assert.deepEqual(await sent(w, () => app.change(() => { app.prefs.time = '24-hour'; })), [{ time: '24-hour' }]);
  assert.match(last(), /Quiet hours 22:00-06:00 EST/);

  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ mode: 'run', rules: { quiet: null } })) };
  assert.deepEqual(await sent(w, () => act(qrow(), 'quiet-off').click()), [{ action: 'rules', args: ['quiet=off'], repo: 'sample' }]);
  assert.match(last(), /Quiet hours off/);
});
