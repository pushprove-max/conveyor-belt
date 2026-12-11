// SPDX-License-Identifier: Apache-2.0
// Plan's save rules, called with plain data: the Mockup lab's Save of a new pin or box (parts/plan-mockup.js,
// window.PLAN_MOCKUP.saveNew), and Review plan's marks while Send dispositions runs and the decision a quote of a saved
// name links (parts/plan-review.js, window.PLAN_REVIEW), and the chat's read of the blocks the engine saved from an
// answer (parts/plan-md.js and parts/plan-chat.js, window.PLAN_MD and PLAN_CHAT). Their own files' cases are locked as
// this card's proved tests.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const load = (file, win) => { const ctx = { window: win }; vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${file}`, import.meta.url), 'utf8'), ctx); return ctx.window; };
const MK = load('plan-mockup.js', { addEventListener() {} }).PLAN_MOCKUP;  // its load adds a resize listener alone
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

// Bug it catches: while Send dispositions sent F1's accept, F1 could be reopened and F2 accepted; the send still
// recorded F1, which made the round stale, so F2 stayed accepted and could not be sent.
test('plan review: no mark is kept while Send dispositions runs', () => {
  const f = (id) => ({ id, disposition: null }), r = { n: 1, findings: [f('F1'), f('F2')] }, st = { disp: {} };
  assert.equal(RV.dispose(st, r.findings[0], 'accept', '', r), '');
  assert.match(RV.dispose(st, r.findings[0], 'open', '', r, true), /Send dispositions is running/, 'F1 is not reopened mid-send');
  assert.match(RV.dispose(st, r.findings[1], 'defer', '', r, true), /Send dispositions is running/, 'F2 is not marked mid-send');
  assert.deepEqual(JSON.parse(JSON.stringify(RV.dispositions(st, r))).map((d) => [d.id, d.how]), [['F1', 'accept']], 'the draft is as it was sent');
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
