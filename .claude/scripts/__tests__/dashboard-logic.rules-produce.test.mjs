// SPDX-License-Identifier: Apache-2.0
// The order of Queue forecast's "Builds next, in this order" (parts/rules-produce.js nextPlan), run as plain data:
// the issues and the ready cards with no GitHub issue, where pick takes them. And Order first's releases and their
// Undo (bulk), with the answer post() (parts/rules-moves.js) gives them.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
// One global, as the page has: app-followups.js sets DASH_FOLLOWUPS (the pick place of a card) on it, and
// rules-produce.js gives its part to DASH_APP.part.
let produce;
const ctx = vm.createContext({ DASH_APP: { part: (_, factory) => { produce = factory; }, control: { answered: () => {} } } });
ctx.window = ctx;
vm.runInContext(read('parts/app-followups.js'), ctx);
vm.runInContext(read('parts/app-reasons.js'), ctx);
vm.runInContext(read('parts/app-pins.js'), ctx);
vm.runInContext(read('parts/rules-produce.js'), ctx);
const { nextPlan } = ctx.DASH_PRODUCE_RULES;
const text = { ruleName: (name) => name };
// The plan as text, in an array of this realm (the vm's arrays are not deepEqual to this one's).
const said = (plan) => Array.from(plan, (p) => (p.cards ? p.cards.map((x) => x.card).join(',') : `#${p.issue.issue}`));

test('openIssues: a release that cleared the last reason queues the issue before the queue refresh', () => {
  const S = { ctx: { text }, d: { open: { issues: [{ issue: 1 }], held: [{ issue: 1, reasons: [] }] } } };
  const { openIssues } = produce({ S, ctl: () => ({}), list: (xs) => xs || [], num: Number, isArea: () => false });
  assert.equal(openIssues()[0].state, 'queued');
});

test('a dependency in Fit must say what it checks instead of just on the belt', () => {
  const S = { d: { beltSteps: [{ issue: 20, step: 'fit' }] } };
  const { where } = produce({ S, list: (xs) => xs || [] });
  assert.equal(where(20), 'checking that the change still fits main');
});

test('waitingAll: the start rule must not look like a manual hold', () => {
  const held = [1, 2].map((issue) => ({ issue, reasons: [{ kind: 'you', new: true }] }));
  const S = { d: { open: { held }, waits: held.map(({ issue }) => ({ issue, waitsFor: [3] })) } };
  const ctl = () => ({ held: [1, 2], handHeld: [2] });
  const { waitingAll } = produce({ S, ctl, list: (xs) => xs || [] });
  assert.deepEqual(Array.from(waitingAll(), (row) => row.also), ['also new, not released', 'also held by you']);
});

test('openIssues: only a manual hold shows Held by you, even when the start rule held it first', () => {
  const held = [{ new: true }, {}, { new: true }, { changed: 'editor' }].map((fields, i) =>
    ({ issue: i + 1, reasons: [{ kind: 'you', ...fields }] }));
  const issues = held.map(({ issue }) => ({ issue }));
  const S = { ctx: { text }, d: { open: { issues, held } } };
  const ctl = () => ({ held: [1, 2, 3, 4], handHeld: [3] });
  const { openIssues, STATES } = produce({ S, ctl, list: (xs) => xs || [], num: Number, isArea: () => false });
  const titles = new Map(STATES);
  assert.deepEqual(Array.from(openIssues(), (row) => titles.get(row.state)),
    ['New, not released', 'Held', 'Held by you', 'Held again after an edit']);
});

test('openIssues: the control hold of a split must not show as Held by you', () => {
  const cards = ['ca', 'cb'], issue = 7;
  const held = [{ issue, sliceCards: cards.map((card) => ({ card, state: 'waiting' })), reasons: [{ kind: 'split', cards, waiting: 2 }] }];
  const S = { ctx: { text }, d: { open: { issues: [{ issue }], held } } };
  const { openIssues, STATES } = produce({ S, ctl: () => ({ held: [issue] }), list: (xs) => xs || [], num: Number, isArea: () => false });
  const [row] = openIssues();
  assert.equal(new Map(STATES).get(row.state), 'Split into parts');
  assert.equal(row.waiting, 2);
  assert.equal(row.split, true);
  assert.equal(row.plainHold, false);
});

function reasonChips(row) {
  const [area, ...reasons] = row.kids.flatMap((cell) => cell.kids || []).filter((item) => item?.chip);
  assert.deepEqual([area.chip, area.tone], ['no area', 'quiet']);
  return reasons;
}

function issueRows(held, ctl) {
  const issues = held.map(({ issue }) => ({ issue }));
  const el = () => ({ dataset: {}, classList: { add() {} }, append(...xs) { this.kids = (this.kids || []).concat(xs); }, setAttribute() {}, addEventListener() {} });
  const S = {
    picked: new Set(),
    d: { open: { issues, held }, skipped: [] },
    ctx: { text, h: el, chip: (text, tone) => ({ ...el(), chip: text, tone }), issueLink: (x) => ({ ...el(), link: x.issue }), submitter: () => null, since: () => '', depRef: (n) => `#${n}` },
  };
  return produce({
    S, ctl, list: (xs) => (Array.isArray(xs) ? xs : []), num: Number,
    isArea: () => false, areaName: (a) => a, prio: () => 'P2', moveOf: () => null, moveNote: () => null, draw: () => {},
  });
}

// Bug it catches: automatic holds lose their warning tone or a plan parent without a split reason shows as a personal hold.
test('All open issues keeps warning chips for automatic and unknown holds and identifies plan parents without a split reason', () => {
  const held = [
    { issue: 1, reasons: [{ kind: 'you', changed: 'editor' }] },
    { issue: 2, reasons: [{ kind: 'you', new: true }] },
    { issue: 3, reasons: [{ kind: 'you' }] },
    { issue: 9, reasons: [{ kind: 'you' }], umbrella: [10, 11] },
    { issue: 12, reasons: [{ kind: 'you' }] },
  ];
  const { openIssues, issueRow } = issueRows(held, () => ({ held: held.map(x => x.issue), planHeld: [9, 12] }));
  const chips = Array.from(openIssues(), issueRow).flatMap(reasonChips).map(k => [k.chip, k.tone]);
  assert.deepEqual(chips, [
    ['Held again after an edit', 'warn'], ['New, not released', 'warn'], ['Held', 'warn'],
    ['Parents of parts', 'warn'], ['Parents of parts', 'warn'],
  ]);
});

// Bug it catches (#4000): openIssues defaulted every unmatched reason to 'rule' ("Skipped by a rule"), so landed
// issues open for 1 unmet item (#4545, #4461, #4493, #4508) and unknown/other/unnamed reasons showed "Skipped by a rule"
// in All open issues and were counted as skipped in Queue forecast.
test('openIssues and issueRow: landedOpen shows Landed, open for N item(s); unknown reasons show Held: reason not known', () => {
  const nums4 = [4545, 4461, 4493, 4508];
  const held = [
    ...nums4.map((issue) => ({ issue, landedOpen: 1, reasons: [{ kind: 'card', step: 'landed', open: 1 }] })),
    { issue: 10, reasons: [{ kind: 'card', step: 'landed', open: 2 }] },
    { issue: 11, reasons: [{ kind: 'rule', rule: 'area:infra' }] },
    { issue: 12, reasons: [{ kind: 'standing', rule: 'no live benefit' }] },
    { issue: 13, reasons: [{ kind: 'other' }] },
    { issue: 14, reasons: [{ kind: 'mystery' }] },
    { issue: 15, reasons: [{ kind: 'rule' }] },
    { issue: 16, reasons: [{ kind: 'standing', rule: '   ' }] },
  ];
  const { openIssues, issueRow, STATES } = issueRows(held, () => ({ held: [], order: [] }));
  const rows = new Map(openIssues().map((r) => [r.issue, r]));
  const chipOf = (issue) => reasonChips(issueRow(rows.get(issue)))[0].chip;
  for (const issue of nums4) {
    assert.equal(rows.get(issue).state, 'landedOpen', `#${issue}`);
    assert.equal(chipOf(issue), 'Landed, open for 1 item(s)', `#${issue}`);
  }
  assert.equal(rows.get(10).state, 'landedOpen');
  assert.equal(chipOf(10), 'Landed, open for 2 item(s)');
  assert.equal(rows.get(11).state, 'rule');
  assert.equal(rows.get(12).state, 'rule');
  assert.equal(new Map(STATES).get('rule'), 'Skipped by a rule');
  for (const issue of [13, 14, 15, 16]) {
    assert.equal(rows.get(issue).state, 'other', `#${issue}`);
    assert.equal(chipOf(issue), 'Held: reason not known', `#${issue}`);
  }
});

// Bug it catches: with the pins [C, 7, 5], #7 waiting on #5 and C and #5 ready, Builds next drew #7, C, #5: card C went
// in only when the list reached the ready pinned issue #5, though pick takes C first.
test('nextPlan: a card pinned before a waiting pinned issue comes before that issue', () => {
  const i7 = { issue: 7, waitsFor: [5] }, i5 = { issue: 5 }, c = { card: 'C' };
  assert.deepEqual(said(nextPlan([i7, i5], [c], ['C', 7, 5])), ['C', '#7', '#5']);
});

test('nextPlan keeps an urgent retry and a now card ahead of a pinned issue', () => {
  const issues = [{ issue: 7, pick: 0 }, { issue: 5, pick: 2 }];
  const cards = [{ card: 'A', pick: 3 }, { card: 'B', pick: 1 }];
  assert.deepEqual(said(nextPlan(issues, cards, [5])), ['#7', 'B', '#5', 'A']);
});

// Order first (bulk('order'), parts/rules-produce.js) run through its part, with run() caught: the steps it sends and
// the Undo it keeps. RELEASE_MAX 50, as the page's (panels/rules.js).
const ROWCOPY = {
  willcheck: ['What the review will check'], p3fix: ['Fix P3 review findings'],
  batchsize: ['Batch size'], harmbatch: ['Harm batch'], healbatch: ['Heals batch'],
};
function orderFirst(issues) {
  const factories = {};
  const c = vm.createContext({ DASH_APP: { part: (name, f) => { factories[name] = f; }, control: { answered: () => {} } } });
  c.window = c;
  vm.runInContext(read('parts/app-followups.js'), c);
  vm.runInContext(read('parts/app-reasons.js'), c);
  vm.runInContext(read('parts/app-pins.js'), c);
  vm.runInContext(read('parts/rules-moves.js'), c);
  vm.runInContext(read('parts/rules-produce.js'), c);
  const sent = {}, rec = { mode: 'run', order: [], held: issues.map(Number) };
  const list = (v) => (Array.isArray(v) ? v : []);
  const { keptPhrase } = factories['rules-moves']({ ROWCOPY, list, S: {} });
  const { bulk, orderBack } = factories['rules-produce']({ RELEASE_MAX: 50, S: { picked: new Set() }, list, ctl: () => rec, plural: (n, a, b) => `${n} ${n === 1 ? a : b}`,
    keptPhrase, say: () => {}, run: (steps, what, done, back) => Object.assign(sent, { steps, back }) });
  if (issues.length) bulk('order', issues.map((n) => ({ issue: Number(n), plainHold: true })));
  return Object.assign(sent, { orderBack });
}
const nums = (a, b) => Array.from({ length: b - a + 1 }, (_, i) => String(a + i));
// The host's line of a release --plain (control(), conveyor/lib/control.sh): with the time at it dated the issues ns.
const plainSaid = (ns, at) => `conveyor: control release --plain${at ? ` --at ${at}` : ''}${ns.map((n) => ` ${n}`).join('')}: saved`;
const plain = (v) => JSON.parse(JSON.stringify(v));  // the vm's arrays as this realm's
// The record's released entries (conveyor/lib/control.sh): when the host released each issue.
const T1 = '2026-01-02T03:04:05Z', T2 = '2026-01-02T03:04:09Z';
const stamps = (ns, at) => Object.fromEntries(ns.map((n) => [n, at]));

// Bug it catches: Order first of 51 held issues sends two releases of at most 50. Another tab queues #51 after the
// first release's answer and before the second release: the host skips #51 under its lock and answers success. The
// Board counted #51 as released (the record no longer held it), so Undo held #51 again and undid the other tab's Queue.
test('bulk order: Undo does not hold again an issue another tab queued between two releases', () => {
  const all = nums(1, 51), { steps, back } = orderFirst(all);
  const first = steps[0][2]({ rec: { mode: 'run', order: all.map(Number), held: all.map(Number) } });
  assert.deepEqual(plain(first.map((s) => s.slice(0, 2))), [['release', ['--plain', ...nums(1, 50)]]]);
  const second = first[0][2]({ rec: { mode: 'run', held: [51], released: stamps(nums(1, 50), T1) }, said: plainSaid(nums(1, 50), T1) });
  assert.deepEqual(plain(second.map((s) => s.slice(0, 2))), [['release', ['--plain', '51']]]);
  // The other tab's Queue took #51 first: this release released none, and the host's line names none.
  assert.deepEqual(plain(second[0][2]({ rec: { mode: 'run', held: [] }, said: plainSaid([]) })), []);
  // A plain hold too: orderBack() sends it to the host as it is, so it would hold #51 again.
  const holds = plain(back.filter((s) => s[0] === 'hold-back' || s[0] === 'hold'));
  assert.deepEqual(holds, [['hold-back', [T1, ...nums(1, 50)]]], `the Undo holds ${JSON.stringify(holds)}`);
});

// Bug it catches: Order first of 51 held issues. After the first release frees #1, another tab holds #1 before the
// host's record read, then queues #1 before the second batch ends. The receipt names #1, so the Undo held #1 again and
// undid that Queue. The Undo holds only an issue the record shows released by this release, and only while the host
// still finds that same release under its lock (hold --released, conveyor/lib/control.sh); it says which stayed queued.
test('bulk order: Undo does not hold again an issue another tab held and queued after Order first released it', () => {
  const all = nums(1, 51), { steps, back } = orderFirst(all);
  const first = steps[0][2]({ rec: { mode: 'run', order: all.map(Number), held: all.map(Number) } });
  // The record read after the first release: the other tab held #1 again in between.
  const second = first[0][2]({ rec: { mode: 'run', held: [1, 51], released: stamps(nums(2, 50), T1) }, said: plainSaid(nums(1, 50), T1) });
  second[0][2]({ rec: { mode: 'run', held: [], released: Object.assign(stamps(nums(2, 50), T1), { 1: T2, 51: T2 }) }, said: plainSaid(['51'], T2) });
  const holds = plain(back.filter((s) => s[0] === 'hold-back' || s[0] === 'hold'));  // a plain hold of #1 would hold it again
  assert.deepEqual(holds, [['hold-back', [T1, ...nums(2, 50)]], ['hold-back', [T2, '51']]],
    `the Undo holds ${JSON.stringify(holds)}`);
});

test('orderBack: a lost hold receipt cannot count as Undo holding every issue again', () => {
  const { orderBack } = orderFirst([]);
  const [hold] = orderBack([['hold-back', [T1, '2']]]);
  assert.throws(() => hold[2]({ ok: true, rec: null, said: 'the build machine answered 200, but the reply text was lost' }),
    /Undo stopped/);
});

// Bug it catches: the other tab queued #2 after the record read, so only the host can tell. The Undo's hold of #2 and
// #3 is answered with a line that names #3 alone; the line after Undo said Done and nothing of #2, which it left as is.
test('orderBack: the Undo of Order first says which issues it did not change', () => {
  const { orderBack } = orderFirst([]), notes = [];
  const sent = orderBack([['hold-back', [T1, '2', '3']]], notes);
  assert.deepEqual(plain(sent.map((s) => s.slice(0, 2))), [['hold', ['--released', T1, '2', '3']]]);
  sent[0][2]({ said: `conveyor: control hold --released ${T1} 3: saved` });
  // Not "stays queued": the host also skips #2 when another tab held it again, and its line does not say which.
  assert.deepEqual(plain(notes), ['Done. #2 was held or queued again after Order first, so Undo did not change it.']);
  // A hold-back with no time it can read is refused whole: nothing is sent.
  assert.equal(orderBack([['hold-back', ['soon', '2']]], []), null);
  // An older page's hold --released can have its time from the record read after the release (its shape does not say where it came from), so it is refused too.
  assert.equal(orderBack([['hold', ['--released', T1, '51']]], []), null);
});

// Bug it would catch: the Undo of Order first that pinned 51 issues, with no pins before, sends only the first unpin of
// 50 (the host takes at most RELEASE_MAX a request), so #51 stays pinned.
test('orderBack: the Undo of Order first that pinned 51 issues unpins all 51, 50 a request', () => {
  const { orderBack } = orderFirst([]), moved = nums(1, 51);
  const sent = orderBack([['order-back', [JSON.stringify([]), JSON.stringify(moved)]]], []);
  assert.deepEqual(plain(sent), [['unpin', moved.slice(0, 50)], ['unpin', ['51']]]);
});

// Bug it catches: post() (parts/rules-moves.js) read the two-line answer of release --plain (the host's line, then the
// record: dashboard_server_handler.py) as one JSON text, so the step had no record and no line that names the issues
// released, and bulk order counted none.
test('post: release --plain gives the host line as said and the record as rec', async () => {
  const c = vm.createContext({ document: {} });
  c.window = c;
  vm.runInContext(read('app-shared.js'), c);
  vm.runInContext(read('app.js'), c);
  vm.runInContext(read('parts/rules-moves.js'), c);
  let answer = `${plainSaid(['7'], T1)}\n{"mode":"run","held":[]}`;
  const response = { ok: true, status: 200, headers: { get: () => null }, text: async () => answer };
  const { post } = c.DASH_APP.use('rules-moves', { ROWCOPY, list: (v) => (Array.isArray(v) ? v : []),
    S: { ctx: { post: async () => response } } });
  const res = await post('release', ['--plain', '7'], 'o/r');
  assert.deepEqual(plain({ said: res.said, rec: res.rec }), { said: plainSaid(['7'], T1), rec: { mode: 'run', held: [] } });
  // The Undo's hold --released is answered the same way; read as one JSON text, it named no issue held, so the line
  // after Undo said each one stayed queued.
  const heldSaid = `conveyor: control hold --released ${T1} 7: saved`;
  answer = `${heldSaid}\n{"mode":"run","held":[7]}`;
  const again = await post('hold', ['--released', T1, '7'], 'o/r');
  assert.deepEqual(plain({ said: again.said, rec: again.rec }), { said: heldSaid, rec: { mode: 'run', held: [7] } });
  // E4: plain release stays JSON-only, while release --benefit and now split their saved line from the record.
  answer = '{"mode":"run","held":[]}';
  const plainRel = await post('release', ['7'], 'o/r');
  assert.deepEqual(plain(plainRel.rec), { mode: 'run', held: [] });
  for (const [act, args] of [['release', ['--benefit', '7']], ['now', ['7']]]) {
    const line = `conveyor: control ${act} --at ${T1} 7: saved`;
    answer = `${line}\n{"mode":"run","held":[]}`;
    const got = await post(act, args, 'o/r');
    assert.deepEqual(plain({ said: got.said, rec: got.rec }), { said: line, rec: { mode: 'run', held: [] } });
  }
  // A broken 200 body must not turn a saved change into a refusal or supply a record.
  response.text = async () => { throw new Error('connection lost'); };
  const lost = await post('release', ['--plain', '7'], 'o/r');
  assert.equal(lost.ok, true);
  assert.equal(lost.rec, null);
  assert.match(lost.said, /answered 200.*lost/);
});

// Bug it catches (#4583): openIssues() only checked d.onBelt (non-landed belt cards), so an open issue whose card
// landed and was in the push (countIn: 'belt', absent from open.held, landed: true in beltSteps) fell through to
// 'other' ("Held: reason not known") instead of 'landed' ("Landed, not pushed").
test('openIssues and shownIssues: a landed issue in the push shows Landed, not pushed and filters under landed', () => {
  const issues = [
    { issue: 4563, countIn: 'belt' },
    { issue: 4564, countIn: 'landed' },
    { issue: 4565, countIn: 'belt' },
    { issue: 4566, countIn: 'other' },
  ];
  const held = [
    { issue: 4564, reasons: [{ kind: 'card', step: 'landed', notPushed: true }] },
    { issue: 4566, reasons: [{ kind: 'mystery' }] },
  ];
  const el = () => ({ dataset: {}, classList: { add() {} }, append(...xs) { this.kids = (this.kids || []).concat(xs); }, setAttribute() {}, addEventListener() {} });
  const S = {
    picked: new Set(),
    d: {
      open: { issues, held },
      skipped: [],
      queue: [],
      onBelt: [4565],
      beltSteps: [{ issue: 4563, step: 'push', landed: true }, { issue: 4565, step: 'build', landed: false }, { issue: 4565, step: 'push', landed: true }],
      blocked: [],
    },
    ctx: { text, param: (k) => (k === 'istate' ? 'landed' : ''), h: el, chip: (t, tone) => ({ ...el(), chip: t, tone }), issueLink: (x) => ({ ...el(), link: x.issue }), submitter: () => null, since: () => '', depRef: (n) => `#${n}` },
  };
  const { openIssues, shownIssues, issueRow } = produce({
    S, ctl: () => ({ held: [], order: [] }), list: (xs) => (Array.isArray(xs) ? xs : []), num: Number,
    isArea: () => false, areaName: (a) => a, prio: () => 'P2', moveOf: () => null, moveNote: () => null, draw: () => {},
  });
  const all = openIssues();
  const byId = new Map(all.map((r) => [r.issue, r]));
  assert.equal(byId.get(4563).state, 'landed');
  assert.equal(reasonChips(issueRow(byId.get(4563)))[0].chip, 'Landed, not pushed');
  assert.equal(byId.get(4564).state, 'landed');
  assert.equal(byId.get(4565).state, 'building', 'active onBelt build takes precedence over stale landed beltSteps');
  assert.equal(byId.get(4566).state, 'other');
  assert.equal(reasonChips(issueRow(byId.get(4566)))[0].chip, 'Held: reason not known');
  assert.deepEqual(Array.from(shownIssues(all), (r) => r.issue), [4564, 4563]);
});

// Bug it catches (follow-up to #4583): openIssues() added every beltSteps entry with landed: true to landedBelt, so an
// already-pushed issue waiting for GitHub to close it (step: 'issue', landed: true, omitted from onBelt and open.held)
// showed Landed, not pushed and filtered under landed.
test('openIssues and shownIssues: a pushed landed issue waiting for GitHub close shows Card landed, not Landed, not pushed', () => {
  const issues = [
    { issue: 4583, countIn: 'belt' },
    { issue: 4563, countIn: 'belt' },
    { issue: 4565, countIn: 'belt' },
    { issue: 4567, countIn: 'belt' },
    { issue: 4568, countIn: 'belt' },
  ];
  const el = () => ({ dataset: {}, classList: { add() {} }, append(...xs) { this.kids = (this.kids || []).concat(xs); }, setAttribute() {}, addEventListener() {} });
  let filter = 'landed';
  const S = {
    picked: new Set(),
    d: {
      open: { issues, held: [] },
      skipped: [],
      queue: [],
      onBelt: [4565],
      beltSteps: [
        { issue: 4583, step: 'issue', landed: true },
        { issue: 4563, step: 'push', landed: true },
        { issue: 4565, step: 'build', landed: false },
        { issue: 4565, step: 'issue', landed: true },
        { issue: 4567, step: 'issue', landed: true },
        { issue: 4567, step: 'push', landed: true },
        { issue: 4568, step: 'unknown', landed: true },
      ],
      blocked: [],
    },
    ctx: { text, param: (k) => (k === 'istate' ? filter : ''), h: el, chip: (t, tone) => ({ ...el(), chip: t, tone }), issueLink: (x) => ({ ...el(), link: x.issue }), submitter: () => null, since: () => '', depRef: (n) => `#${n}` },
  };
  const { openIssues, shownIssues, issueRow } = produce({
    S, ctl: () => ({ held: [], order: [] }), list: (xs) => (Array.isArray(xs) ? xs : []), num: Number,
    isArea: () => false, areaName: (a) => a, prio: () => 'P2', moveOf: () => null, moveNote: () => null, draw: () => {},
  });
  const all = openIssues();
  const byId = new Map(all.map((r) => [r.issue, r]));
  assert.equal(byId.get(4583).state, 'card');
  assert.equal(byId.get(4583).cardStep, 'landed');
  assert.equal(reasonChips(issueRow(byId.get(4583)))[0].chip, 'Card landed');
  assert.equal(byId.get(4563).state, 'landed');
  assert.equal(reasonChips(issueRow(byId.get(4563)))[0].chip, 'Landed, not pushed');
  assert.equal(byId.get(4565).state, 'building', 'active onBelt build takes precedence over stale step issue beltSteps');
  assert.equal(byId.get(4567).state, 'landed', 'unpushed push entry keeps issue in landed even with another step issue entry');
  assert.equal(byId.get(4568).state, 'other', 'unrecognized landed step must not show Landed, not pushed');
  assert.deepEqual(Array.from(shownIssues(all), (r) => r.issue), [4567, 4563]);
  filter = 'card';
  assert.deepEqual(Array.from(shownIssues(all), (r) => r.issue), [4583]);
});
