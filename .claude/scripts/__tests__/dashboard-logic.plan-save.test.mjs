// SPDX-License-Identifier: Apache-2.0
// Plan's save rules, called with plain data: the Mockup lab's Save of a new pin or box (parts/plan-mockup.js,
// window.PLAN_MOCKUP.saveNew) and its pins held to the plan list's (stateOf()), and the decision a quote of a saved name in Review plan links (parts/plan-review.js, window.PLAN_REVIEW), and the chat's read of the blocks the engine saved from an
// answer (parts/plan-md.js and parts/plan-chat.js, window.PLAN_MD and PLAN_CHAT). Their own files' cases are locked as
// this card's proved tests.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const load = (file, win) => { const ctx = { window: win }; vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${file}`, import.meta.url), 'utf8'), ctx); return ctx.window; };
const MKW = load('plan-mockup.js', { addEventListener() {} }), MK = MKW.PLAN_MOCKUP;  // its load adds a resize listener alone
const RV = load('plan-review.js', { CT_SHELL: {} }).PLAN_REVIEW;
const CT = load('ct-shell-rules.js', { DASH_BENCH_PAGES: [] }).CT_SHELL;  // the Benchmarks views come before it
// The chat's parts share one window, as plan-chat.js reads window.PLAN_MD. The answers hold no code span, so a pattern
// that never matches stands in for the shared text part's.
const chatWin = { DASH_APP: { text: { CODE: /(?!)/, unpad: (c) => c } } };
load('plan-md.js', chatWin); load('plan-chat.js', chatWin);

// The text Save shows for a pin put on a good frame of v3 (served and its frame's check pass) when Save's read of v3
// now answers check: '' (kept) or frameCheck()'s {why, status}.
const saved = (check) => new Promise((done) => {
  const d = { kind: 'pin', seen: Promise.resolve(''), digest: 'a', text: 'Make the header shorter' }, st = { draft: d };
  MK.saveNew(st, d, { name: 'v3', digest: 'a' }, () => Promise.resolve(''), () => Promise.resolve(check), () => done('kept'), done, () => done('empty'));
});

// Bug it catches: Save's read of v3 timed out (the host's 504) and the composer said v3 was saved again since the pin
// was put, which it was not; only the server's 409 means that.
test('mockup Save: a read that did not end is not said to be v3 saved again', async () => {
  const said = await saved({ why: 'the server answered 504', status: 504 });
  assert.match(said, /not saved: v3 could not be read again to check it \(the server answered 504\)/);
  assert.doesNotMatch(said, /saved again since/, 'v3 was not saved again');
  assert.match(await saved({ why: 'the server answered 409', status: 409 }), /not saved: v3 was saved again since you put it/, 'a 409 still says so');
});

// Bug it catches: a quote of decision/d1 linked through the name as saved now, gated on the planRev: a refresh that read
// the old planRev and the new d1 (D-02) showed Open D-02 on D-01's review, and a mockup saved since (a new planRev)
// dropped Open D-01. The round's own decisionIds (plan list's, from its packet) decide it.
test('plan review: a quote of a saved name links the decision the round reviewed under it', () => {
  const r = RV.roundOf({ round: { round: 1, state: 'done', key: { planRev: 3 }, seats: [], findings: [], decisionIds: { d1: 'D-01', d2: 7 } } }).round;
  const f = { title: 'The store is unsafe', detail: '', quotes: [{ artifact: 'decision/d1', anchor: 'Files', match: '' }] };
  const now = new Map([['d1', 'D-02']]);  // d1 as saved now
  assert.deepEqual(JSON.parse(JSON.stringify(RV.linksOf(f, ['D-01', 'D-02'], [], RV.liveNames(now, r, 4)).decisions)), ['D-01'], 'D-01, at a newer planRev too');
  assert.deepEqual(JSON.parse(JSON.stringify(RV.linksOf(f, ['D-01', 'D-02'], [], RV.liveNames(now, r, 3)).decisions)), ['D-01'], 'not D-02, at the same planRev');
  assert.deepEqual(JSON.parse(JSON.stringify(RV.linksOf(f, ['D-02'], [], RV.liveNames(now, r, 3)).decisions)), [], 'no link once the plan has no D-01');
});

// An element maker of plain objects (app.js h()'s shape, with a click hook), and the labels of the buttons drawn.
const mdH = (tag, cls, text) => {
  const kids = text == null ? [] : [String(text)];
  return { tag, kids, append: (...xs) => { kids.push(...xs); }, addEventListener() {} };
};
const mdText = (n) => (typeof n === 'string' ? n : n.kids.map(mdText).join(''));
const buttons = (n) => (typeof n === 'string' ? [] : [...(n.tag === 'button' ? [mdText(n)] : []), ...n.kids.flatMap(buttons)]);

// Bug it catches (review E1, E2 and E3 of issue 3221's follow-up, and its F2): the chat drew as code a decision block
// the engine saved from a talk answer: under "- ```git status```" (a code span, which opens no fence in the engine);
// at the margin after "- <details>" (the dedent ends that HTML block in the engine); and in an answer that quotes
// "[mockup v2 saved]" last, in a plan whose engine marks each planner line (mockup: null). In a talk saved before the
// mark, such an answer is a mockup turn's, whose decision blocks the engine did not save: they stay code.
test('plan chat: the decision blocks the engine saved from a talk answer are buttons', () => {
  const dec = `\`\`\`decision\n${JSON.stringify({ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] })}\n\`\`\``;
  const answers = [`- \`\`\`git status\`\`\`\n  ${dec.replace(/\n/g, '\n  ')}`, `- <details>\n${dec}`, `${dec}\n\nThe lab says:\n\n[mockup v2 saved]`];
  const talk = (mark) => CT.planTalk(answers.flatMap((a, k) => [{ run: k + 1, role: 'user', text: 'Decide.' },
    { run: k + 1, role: 'assistant', text: a, ...mark }]), 'p1', 'seat');
  const drawn = (chat) => chat.filter((m) => m.role === 'planner').map((m) => buttons(chatWin.PLAN_MD.el(mdH, m.text,
    { decisions: new Map([['D-01', 'Store']]), decision: () => {}, ...chatWin.PLAN_CHAT.savedAs(chat, m, undefined) })));
  const one = ['Decision D-01: Store'];
  assert.deepEqual(drawn(talk({ mockup: null })), [one, one, one]);
  assert.deepEqual(drawn(talk({})), [one, one, []], 'in a talk saved before the mark, the last answer is a mockup turn');
});
// Review F1 of issue 3221's second follow-up. Bug it catches: one line with mockup (a talk turn after the upgrade) made
// every line read as marked, so an older mockup answer with no mockup field, which repeats D-01's block outside its
// page, was read as a talk answer and drew a D-01 button for a block planfinish() never saved from it.
test('plan chat: an older mockup answer stays a mockup turn after a newer marked talk turn', () => {
  const dec = `\`\`\`decision\n${JSON.stringify({ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] })}\n\`\`\``;
  const chat = CT.planTalk([{ run: 1, role: 'user', text: 'Decide.' }, { run: 1, role: 'assistant', text: dec },
    { run: 2, role: 'user', text: 'Mock it up.' }, { run: 2, role: 'assistant', text: `${dec}\n\n[mockup v1 saved]` },
    { run: 3, role: 'user', text: 'Go on.' }, { run: 3, role: 'assistant', text: 'Noted.', mockup: null }], 'p1', 'seat');
  const drawn = chat.filter((m) => m.role === 'planner').map((m) => buttons(chatWin.PLAN_MD.el(mdH, m.text,
    { decisions: new Map([['D-01', 'Store']]), decision: () => {}, ...chatWin.PLAN_CHAT.savedAs(chat, m, undefined) })));
  assert.deepEqual(drawn, [['Decision D-01: Store'], [], []]);
});
// Reviews E2 and E3 of issue 3221's third follow-up. The engine (pylib/fences.py, its loose read) saves no block from
// each answer here, so D-01 has no button. Bugs it catches: E2, "===" with no paragraph above it (under a heading item,
// or under a line of indented code) read as an underline, so "2. Example" started a list and the fence under it showed
// as a saved block, though the engine reads "===" as text and "2. Example" as more of it; E3, "<pre-box" read as a pre
// block that its "</pre>" attribute closed, though the engine reads a tag whose block runs to the blank line.
test('plan chat: accepting a question clears only that question and cannot erase later typing', () => {
  assert.equal(chatWin.PLAN_CHAT.acceptedLine('And then', 'Why B?'), 'And then');
  assert.equal(chatWin.PLAN_CHAT.acceptedLine('Why B?', 'Why B?'), '');
});

test('plan chat: no item after "===" with no paragraph above it, and no pre block at "<pre-box"', () => {
  const dec = `\`\`\`decision\n${JSON.stringify({ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] })}\n\`\`\``;
  const under = dec.replace(/^/gm, '      '), to = { kind: 'talk', notSaved: new Set(), decisions: new Map([['D-01', 'Store']]), decision: () => {} };
  const said = {
    '"===" under "- ## Intro"': `- ## Intro\n  ===\n  2. Example\n${under}`,
    '"===" under indented code': `    Intro\n===\n2. Example\n${under}`,
    'a "<pre-box" tag': `<pre-box data-example="</pre>">\n${dec}`,
  };
  for (const [k, s] of Object.entries(said)) assert.deepEqual(buttons(chatWin.PLAN_MD.el(mdH, s, to)), [], k);
});

// Mockup lab pins against the plan list's (stateOf() calls hostPins() at each draw). A pin as keepPins() PUTs it, and
// each plan record a new object, as each plan list read gives one.
const DIG = 'a'.repeat(64);
const pin = (num) => ({ id: `pin-${num}`, num, digest: DIG, viewport: 'desktop', theme: 'dark', kind: 'pin', x: 10, y: 10, w: 0, h: 0,
  note: `Note ${num}`, anchor: '', control: '', status: 'open', replies: [] });
const pins = (...nums) => nums.map(pin);
const rec = (list) => ({ id: 'p1', pins: list });
const nums = (st) => st.pins.map((p) => p.num);

// Bug F1: the lab kept each host list it read as one of its own, so a host that went back to an earlier list (a pin
// deleted in another tab) was skipped, and the deleted pin was shown and PUT back at the next change.
test('mockup lab: a pin deleted on the host after the lab read it is gone when the plan is opened again', () => {
  const dr = {};
  MK.stateOf(dr, rec([]));         // tab A opens the plan with no pins
  MK.stateOf(dr, rec(pins(1)));    // tab B adds pin 1; tab A reads it
  MK.stateOf(dr, rec([]));         // tab B deletes it; tab A reads the empty list
  assert.deepEqual(nums(MK.stateOf(dr, rec([]))), []);  // tab A opens the plan again
});

// Bug F1, the same with a list this lab sent: after the read of a list it sent, a list before it is the host's own.
// put.known is filled here as keepPins() fills it at a send: a lab made from list L holds L's text first.
test('mockup lab: a host that goes back to a list from before the lab\'s last kept list is taken', () => {
  const dr = {}, st = MK.stateOf(dr, rec(pins(1)));
  st.pins = pins(1, 2);
  st.put.known.push(MK.stateOf({}, rec(pins(1, 2))).put.known[0]);  // the PUT of pins 1 and 2
  MK.stateOf(dr, rec(pins(1)));        // a read that began before that PUT ended: not taken
  assert.deepEqual(nums(st), [1, 2]);
  MK.stateOf(dr, rec(pins(1, 2)));     // the read of the PUT
  MK.stateOf(dr, rec(pins(1)));        // another tab deletes pin 2
  assert.deepEqual(nums(st), [1]);
});

async function fire(timers) {
  timers.splice(0).forEach((fn) => fn());
  await new Promise((done) => setImmediate(done));
}

// The PUT of lab st's pins run by keepPins(), its one-second wait ended at once (a timer called by hand) and fetch
// answering res. Return the request once keepPins() has read the answer (setImmediate runs after its promise steps), with the
// window's fetch and timer taken away again.
const kept = async (st, res) => {
  const timers = [];
  let request;
  Object.assign(MKW, { setTimeout: (fn) => timers.push(fn), fetch: async (_, init) => { request = init; return res; } });
  try {
    MK.keepPins(st, { plan: { id: 'p1' }, repo: 'r', paint() {} });
    await fire(timers);
    return request;
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
};
// A plan record as a plan list read that began at time began gives it (plan-page.js readNow() hands it to listRead()).
const readAt = (list, began) => MK.listRead([rec(list)], began)[0];

// Review E1 of the follow-up. Bug it catches: the lab drew no read of its own save (Plan was left while it was sent), so
// the empty list it was made from was still in put.known, and a read begun after the save, of the host with that pin
// deleted in another tab, was passed over: the deleted pin showed and the next change PUT it back.
test('mockup lab: a pin deleted on the host after the lab\'s own save is gone, though no read of that save was drawn', async () => {
  const dr = {}, st = MK.stateOf(dr, rec([]));
  st.pins = pins(1);                                            // tab A adds pin 1
  await kept(st, { ok: true, status: 200 });
  MK.stateOf(dr, readAt([], st.put.ended - 1));                 // a read begun before the save ended: not taken
  assert.deepEqual(nums(st), [1]);
  MK.stateOf(dr, readAt([], st.put.ended + 1));                 // tab B deleted pin 1; a read begun after the save
  assert.deepEqual(nums(st), []);
});

// The host's 199 pins, and lab st of tab A made from them with two pins added (201, over the host's most) and refused
// by the host (a PUT keepPins() ran), its Undo back to pin 200 alone.
const refused = async () => {
  const host = pins(...Array.from({ length: 199 }, (_, i) => i + 1)), dr = {}, st = MK.stateOf(dr, rec(host));
  st.pins = host.concat(pins(200, 201));
  st.undo = { pins: host.concat(pins(200)), words: 'Pin 201 added' };
  const why = 'conveyor: the pins file - is not one JSON array of 200 objects at most, or an object of exactly pins and base, two such arrays; nothing changed';
  const request = await kept(st, { ok: false, status: 409, text: async () => why });
  assert.equal(request.method, 'PUT');
  assert.equal(JSON.parse(request.body).pins.length, 201, 'a PUT trimmed to 200 pins would succeed');
  assert.ok(st.said.includes(`not kept on the host: ${why}`));
  return { host, dr, st };
};

// Bug F2, and review E2 of the follow-up: after the host refused the lab's pins, a newer plan list replaced the unsaved
// pins, though the lab says they are kept at the next change.
test('mockup lab: pins the host refused stay when a newer plan list is read', async () => {
  const { host, dr, st } = await refused();
  MK.stateOf(dr, readAt(host.concat(pin(200)), st.put.ended + 1));  // tab B's one new pin, saved, read by tab A
  assert.equal(st.pins.length, 201);
});

// Review F1 of the second follow-up. Bug it catches: the lab passed over each newer plan list while the host refused
// its pins, so its Undo (or any change) PUT a list with its own pin #200 in place of the pin #200 tab B saved.
test('mockup lab: after a refused save, a pin another tab saved is kept, and no Undo goes back past it', async () => {
  const { host, dr, st } = await refused();
  const theirs = Object.assign(pin(200), { note: 'Tab B' });
  st.active = 'pin-200';
  MK.stateOf(dr, readAt(host.concat(theirs), st.put.ended + 1));  // tab B saved its pin 200; tab A reads it
  assert.equal(st.active, 'pin-202', 'the highlight follows the renumbered pin instead of jumping to tab B');
  assert.equal(st.undo, null, 'an Undo back to the list before tab B\'s pin would PUT that pin away');
  assert.equal(st.pins.find((p) => p.id === 'pin-200').note, 'Tab B', 'tab B\'s pin 200 is in the list tab A sends next');
  assert.deepEqual(Array.from(st.pins.filter((p) => p.note !== 'Tab B').slice(199), (p) => [p.num, p.note]),[[202, 'Note 200'], [201, 'Note 201']],
    'tab A\'s refused pins stay, its pin 200 under the next free number');
});

// Review E1 and E2 of the fourth follow-up. Bug it catches: a plan list read while a change's PUT waited its one second
// (or while Save checked a new pin's frame) was passed over by the next change, by Undo and by the PUT, which then
// sent the list from before it, erasing the pin 3 another tab saved.
test('mockup lab: a PUT that waited while another tab saved a pin sends that pin too', async () => {
  const dr = {}, st = MK.stateOf(dr, rec(pins(1, 2))), timers = [], sent = [];
  Object.assign(MKW, { setTimeout: (fn) => timers.push(fn),
    fetch: (url, opt) => { sent.push(JSON.parse(opt.body).pins); return Promise.resolve({ ok: true, status: 200 }); } });
  try {
    st.pins[1].status = 'addressed';                            // tab A marks pin 2 addressed: its PUT waits
    MK.keepPins(st, { plan: { id: 'p1' }, repo: 'r', paint() {} });
    MK.stateOf(dr, readAt(pins(1, 2, 3), MK.mark()));           // tab B saved pin 3; tab A reads it while the PUT waits
    await fire(timers);
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
  assert.deepEqual(sent.map((l) => l.map((p) => [p.num, p.status])), [[[1, 'open'], [2, 'addressed'], [3, 'open']]]);
});

test('mockup lab: a queued save after refusal must not move an open edit and reply to the other tab’s pin', async () => {
  const { host, dr, st } = await refused(), timers = [];
  Object.assign(MKW, { setTimeout: (fn) => timers.push(fn), fetch: async () => ({ ok: true, status: 200 }) });
  try {
    const api = { plan: { id: 'p1' }, repo: 'r', paint() {} };
    MK.change(st, api, 'Edited pin #200', () => { st.pins[199].note = 'Tab A'; });
    st.draft = { kind: 'pin', editId: 'pin-200', text: 'Another edit' };
    st.reply = { id: 'pin-200', text: 'On it' };
    MK.stateOf(dr, readAt(host.concat(pin(200)), MK.mark()));
    await fire(timers);
    assert.deepEqual([st.draft.editId, st.reply.id], ['pin-202', 'pin-202']);
    assert.equal(st.pins.find((p) => p.id === st.reply.id).note, 'Tab A');
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
});

// Review E3 of the fourth follow-up. Bug it catches: a merge that dropped pin 1 (deleted in another tab) left its open
// edit and reply on it: the composer said "New pin" and its Save failed, and the reply's text was lost unsaid.
test('mockup lab: an edit and a reply open on a pin another tab deleted are closed, the reply\'s text said', async () => {
  const dr = {}, st = MK.stateOf(dr, rec(pins(1, 2)));
  st.draft = { kind: 'pin', editId: 'pin-1', text: 'Note 1', anchor: '', why: '' };
  st.reply = { id: 'pin-1', text: 'Make it red' };
  MK.stateOf(dr, readAt(pins(2), MK.mark()));                   // tab B deleted pin 1: held while they are open
  assert.deepEqual(nums(st), [1, 2]);
  await kept(st, { ok: true, status: 200 });                    // a change's PUT takes the held list
  assert.deepEqual(Array.from(nums(st)), [2]);                 // merge() made the list in the lab's own realm
  assert.equal(st.draft, null, 'no edit left on the deleted pin 1');
  assert.equal(st.reply, null, 'no reply left on the deleted pin 1');
  assert.equal(st.said, 'Pin #1 was deleted in another tab, so your reply of it is closed: Make it red');
});

// Tab A of F1 and F2 of the fifth follow-up: a lab made from a read of pins 1 and 2 with a reply open and pin 2 marked
// addressed as change() marks it (its PUT waits), on a host as `plan pins` is (planpinsw()): it refuses a PUT whose
// base is not its pins (a PUT with no base, as before, it keeps). Timers are run by hand and fetch answers at once.
function tabA() {
  const dr = {}, st = MK.stateOf(dr, readAt(pins(1, 2), MK.mark())), host = { list: pins(1, 2), timers: [], took: [] };
  const api = { plan: { id: 'p1' }, repo: 'r', paint() {} };
  Object.assign(MKW, { setTimeout: (fn) => host.timers.push(fn), fetch: (url, opt) => {
    const b = JSON.parse(opt.body);
    if (b.base !== undefined && JSON.stringify(b.base) !== JSON.stringify(host.list)) {
      return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('conveyor: the pins on the host changed since they were read') });
    }
    host.list = b.pins; host.took.push(b.pins);
    return Promise.resolve({ ok: true, status: 200 });
  } });
  st.reply = { id: 'pin-1', text: '' };
  st.undo = { pins: st.pins.map((p) => Object.assign({}, p, { replies: p.replies.slice() })), words: 'Pin #2 addressed' };
  st.pins[1] = Object.assign({}, st.pins[1], { status: 'addressed' });
  MK.keepPins(st, api);
  return { dr, st, host, api };
}

// F1 of the fifth follow-up. Bug it catches: Undo clicked before tab A read pin 3 that tab B saved sent pins 1 and 2
// with no base, and the host replaced its list with them, erasing pin 3.
test('mockup lab: Undo sent before a read of another tab\'s pin is refused, and that pin is kept', async () => {
  const { dr, st, host, api } = tabA();
  try {
    host.list = pins(1, 2, 3);                                  // tab B saves pin 3; tab A reads nothing yet
    MK.undo(st, api);
    await fire(host.timers);
    assert.deepEqual(host.list.map((p) => p.num), [1, 2, 3], 'the host keeps tab B\'s pin 3');
    assert.match(st.said, /^The pins are not kept on the host: .*changed since they were read/);
    MK.stateOf(dr, readAt(host.list, MK.mark()));               // tab A's next read
    assert.deepEqual(Array.from(nums(st)), [1, 2, 3], 'tab A then shows pin 3');
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
});

// F2 of the fifth follow-up. Bug it catches: a read of tab B's pin 3 during the wait Undo started was skipped (the
// PUT waited), and the timer then sent pins 1 and 2 alone, erasing pin 3.
test('mockup lab: a read during the wait after Undo is merged into the PUT, so another tab\'s pin is kept', async () => {
  const { dr, st, host, api } = tabA();
  try {
    MK.undo(st, api);                                           // before the save
    host.list = pins(1, 2, 3);                                  // tab B saves pin 3
    MK.stateOf(dr, readAt(host.list, MK.mark()));               // tab A's poll reads it while Undo's PUT waits
    await fire(host.timers);
    assert.deepEqual(host.took.map((l) => l.map((p) => [p.num, p.status])), [[[1, 'open'], [2, 'open'], [3, 'open']]]);
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
});

// Tab A marks pin 2 of pins 1 and 2 addressed; the host stores that PUT, but its answer waits until answer() is
// called. tabB(list) is tab B's save, which tab A's poll then reads while the PUT is in flight; tab A clicks Undo
// before the answer. Returns the lists the host took after the first PUT.
async function undoBeforeAnswer(tabB) {
  const dr = {}, st = MK.stateOf(dr, readAt(pins(1, 2), MK.mark())), host = { list: pins(1, 2), timers: [], took: [] };
  let answer;
  const api = { plan: { id: 'p1' }, repo: 'r', paint() {}, read: () => Promise.resolve({ list: [readAt(host.list, MK.mark())] }) };
  Object.assign(MKW, { setTimeout: (fn) => host.timers.push(fn), fetch: (url, opt) => {
    const b = JSON.parse(opt.body);
    if (JSON.stringify(b.base) !== JSON.stringify(host.list)) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('changed') });
    host.list = b.pins;
    if (answer === undefined) return new Promise((done) => { answer = () => done({ ok: true, status: 200 }); });
    host.took.push(b.pins);
    return Promise.resolve({ ok: true, status: 200 });
  } });
  try {
    st.undo = { pins: st.pins.map((p) => Object.assign({}, p, { replies: p.replies.slice() })), words: 'Pin #2 addressed' };
    st.pins[1] = Object.assign({}, st.pins[1], { status: 'addressed' });
    MK.keepPins(st, api);
    await fire(host.timers);                                    // the PUT is sent and stored; no answer yet
    host.list = tabB(host.list);
    MK.stateOf(dr, readAt(host.list, MK.mark()));               // tab A's poll sees tab B's save
    MK.undo(st, api);
    await fire(host.timers);
    answer();
    await new Promise((done) => setImmediate(done));
    await fire(host.timers);
    return host.took.map((l) => l.map((p) => [p.num, p.status, p.replies.length]));
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
}

// Bug it catches: Undo sent the old open pin 2 after tab B deleted it while the PUT was in flight, and the merge kept
// it as a change of this tab, so the host stored the deleted pin again.
test('mockup lab: Undo before the PUT answers does not put back a pin another tab deleted', async () => {
  assert.deepEqual(await undoBeforeAnswer((list) => list.filter((p) => p.num !== 2)), [[[1, 'open', 0]]]);
});

// Bug it catches: the same Undo after tab B replied to pin 2 stored the old pin 2 again as a duplicate pin 3.
test('mockup lab: Undo before the PUT answers keeps another tab\'s reply and makes no duplicate pin', async () => {
  const took = await undoBeforeAnswer((list) => list.map((p) => (p.num === 2 ? Object.assign({}, p, { replies: ['Done?'] }) : p)));
  assert.deepEqual(took, [[[1, 'open', 0], [2, 'addressed', 1]]]);
});

// Tab A replies to pin 2 and marks it addressed in one PUT whose answer is lost (the fetch fails while the browser
// says it is online); the host stores that PUT when stored is true, else it never gets it (a dropped VPN route). Tab B
// then deletes pin 2, tab A clicks Undo before its poll, and the poll is taken: the lab, as it is then.
async function undoAfterLost(stored) {
  const dr = {}, st = MK.stateOf(dr, readAt(pins(1, 2), MK.mark())), host = { list: pins(1, 2) }, timers = [];
  const api = { plan: { id: 'p1' }, repo: 'r', paint() {} };
  Object.assign(MKW, { setTimeout: (fn) => timers.push(fn), fetch: (url, opt) => {
    const b = JSON.parse(opt.body);
    if (JSON.stringify(b.base) !== JSON.stringify(host.list)) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('changed') });
    if (stored) host.list = b.pins;
    return Promise.reject(new TypeError('Failed to fetch'));     // no answer comes
  } });
  try {
    if (!stored) MK.change(st, api, 'Reply to pin #1', () => { st.pins[0] = Object.assign({}, st.pins[0], { replies: ['Still local'] }); });
    MK.change(st, api, 'Reply to pin #2', () => { st.pins[1] = Object.assign({}, st.pins[1], { replies: ['On it'] }); });
    MK.change(st, api, 'Pin #2 addressed', () => { st.pins[1] = Object.assign({}, st.pins[1], { status: 'addressed' }); });
    await fire(timers);                                         // one PUT sends both changes
    assert.deepEqual(host.list.map((p) => [p.num, p.status, p.replies.length]), stored ? [[1, 'open', 0], [2, 'addressed', 1]] : [[1, 'open', 0], [2, 'open', 0]]);
    host.list = host.list.filter((p) => p.num !== 2);           // tab B deletes pin 2
    MK.undo(st, api);                                           // tab A reconnects and clicks Undo before its poll
    await fire(timers);                                         // Undo's PUT: refused, the host changed
    MK.stateOf(dr, readAt(host.list, MK.mark()));               // tab A's poll
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
  return st;
}

// Bug it catches: the host stored the PUT, tab A's Undo put back the open pin 2 with its reply, which the merge at the
// next read kept as a new change of tab A, so the next PUT stored the deleted pin again.
test('mockup lab: Undo after a PUT whose answer was lost does not put back a pin another tab deleted', async () => {
  assert.deepEqual(Array.from(nums(await undoAfterLost(true))), [1], 'the next PUT would store the deleted pin 2 again');
});

// Bug it catches: the PUT never reached the host, and the merge dropped the Undo's pin 2 as one the host may hold, so
// the reply "On it" that no page ever saved was gone with no word. The lab cannot tell this case from the one above,
// so the pin stays deleted and the reply's text is said.
test('mockup lab: recovering a dropped reply after a lost PUT leaves the refusal for the unsaved reply visible', async () => {
  const st = await undoAfterLost(false);
  assert.deepEqual(Array.from(nums(st)), [1]);
  assert.equal(st.pins[0].replies[0], 'Still local');
  assert.match(st.said, /^The pins are not kept on the host: changed\./);
  assert.equal(st.dropped[0].head, 'Pin #2 was deleted in another tab after a save whose answer was lost, so your Undo of it is not kept. If that save did not reach the host, its text was:');
  assert.deepEqual(Array.from(st.dropped[0].texts), ['On it']);
});

// Bug it catches: after a read passed over as one that may be from before the lab's last PUT ended (it may hold another
// tab's pins), the plan list read again before the next PUT failed, and the lab sent its pins from before anyway.
test('mockup lab: a failed read of the plans before a PUT is said, and the pins are not sent', async () => {
  const dr = {}, st = MK.stateOf(dr, rec([]));
  st.pins = pins(1);
  await kept(st, { ok: true, status: 200 });                    // tab A's first PUT
  MK.stateOf(dr, readAt(pins(1, 2), st.put.ended - 1));         // a read begun while it was in flight: passed over
  const timers = [], sent = [];
  Object.assign(MKW, { setTimeout: (fn) => timers.push(fn), fetch: (url, opt) => { sent.push(opt); return Promise.resolve({ ok: true, status: 200 }); } });
  try {
    st.pins = pins(1, 3);
    MK.keepPins(st, { plan: { id: 'p1' }, repo: 'r', paint() {}, read: () => Promise.resolve({ list: [], failed: 'the server answered 500' }) });
    await fire(timers);
  } finally { delete MKW.setTimeout; delete MKW.fetch; }
  assert.deepEqual(sent, [], 'no PUT is sent');
  assert.equal(st.said, 'The pins are not kept on the host: the server answered 500. They are kept at the next change.');
});

// Issue 3237 (C2). Bug it catches: an edit of a pin's note while the controls of its version were not read erased the
// control the pin was on, as its anchor typed as it was found no control to match.
test('mockup lab: an edit with the controls not read keeps the pin\'s control when its anchor is as it was', () => {
  const was = { anchor: 'button "Save"', control: 'Save' };
  assert.deepEqual({ ...MK.anchorOf(null, 'Save', was) }, { anchor: 'button "Save"', control: 'Save', why: '' });
  assert.match(MK.anchorOf(null, 'Cancel', was).why, /has not read the controls/, 'a new anchor still needs the controls');
});

// Issue 3237 (C6). Bug it catches: Fit scaled the stage alone, and the stage kept its height in the layout, so a blank
// stayed under the scaled mockup and the box scrolled for nothing: the height the scale takes off is given back.
test('mockup lab: Fit gives back the height its scale takes off', () => {
  assert.deepEqual({ ...MK.fitStyle(640, 1280, 900) }, { transform: 'scale(0.5)', marginBottom: '-450px' });
  assert.deepEqual({ ...MK.fitStyle(1440, 1280, 900) }, { transform: '', marginBottom: '' }, 'never above its own size');
});
