// SPDX-License-Identifier: Apache-2.0
// The Undo of Order first (bulk('order'), parts/rules-produce.js) when another tab moves an issue while Order first
// runs, and the mark that Undo leaves on the issue rows (moveMark, parts/rules-moves.js), run as plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
const list = (v) => (Array.isArray(v) ? v : []);
// The part a file gives to DASH_APP.part, from a context of its own.
function part(name, files) {
  let factory = null;
  const c = vm.createContext({ DASH_APP: { part: (n, f) => { if (n === name) factory = f; } } });
  c.window = c;
  files.forEach((f) => vm.runInContext(read(f), c));
  return factory;
}
const nums = (a, b) => Array.from({ length: b - a + 1 }, (_, i) => String(a + i));
// The host's line of a release --plain (control(), conveyor/lib/control.sh): with the time at it dated the issues ns.
const plainSaid = (ns, at) => `conveyor: control release --plain --at ${at}${ns.map((n) => ` ${n}`).join('')}: saved`;
const stamps = (ns, at) => Object.fromEntries(ns.map((n) => [n, at]));
const plain = (v) => JSON.parse(JSON.stringify(v));  // the vm's arrays as this realm's
const T1 = '2026-01-02T03:04:05Z', T2 = '2026-01-02T03:04:09Z', T3 = '2026-01-02T03:04:12Z';
// The produce part, its run() caught: the steps Order first sends and the Undo it keeps; RELEASE_MAX 50, as the page's.
const MOVES_ROWCOPY = { batchsize: ['Batch size'], harmbatch: ['Harm batch'], healbatch: ['Heals batch'] };
const producePart = () => part('rules-produce', ['parts/app-followups.js', 'parts/app-reasons.js', 'parts/rules-produce.js']);
function produce(rec, sent) {
  const { keptPhrase } = part('rules-moves', ['parts/rules-moves.js'])({ ROWCOPY: MOVES_ROWCOPY, list, S: {} });
  return producePart()({ RELEASE_MAX: 50,
    S: { picked: new Set() }, list, ctl: () => rec, plural: (n, a, b) => `${n} ${n === 1 ? a : b}`, keptPhrase, say: () => {},
    run: (steps, what, done, back) => Object.assign(sent, { steps, what, back }) });
}

test('All open issues keeps warning chips for automatic and unknown holds and identifies plan parents without a split reason', () => {
  const held = [
    { issue: 1, reasons: [{ kind: 'you', changed: 'editor' }] },
    { issue: 2, reasons: [{ kind: 'you', new: true }] },
    { issue: 3, reasons: [{ kind: 'you' }] },
    { issue: 9, reasons: [{ kind: 'you' }], umbrella: [10, 11] },
    { issue: 12, reasons: [{ kind: 'you' }] },
  ];
  const issues = held.map(({ issue }) => ({ issue }));
  const ctl = () => ({ held: issues.map(x => x.issue), planHeld: [9, 12] });
  const chips = [];
  const ctx = {
    h: () => ({ dataset: {}, append() {}, setAttribute() {}, addEventListener() {} }),
    chip: (text, tone) => chips.push([text, tone]), issueLink: () => null, submitter: () => null,
  };
  const { openIssues, issueRow } = producePart()({
    S: { picked: new Set(), d: { open: { issues, held } }, ctx }, ctl, list, num: Number,
    isArea: () => false, prio: () => 'P2', moveOf: () => null,
  });
  openIssues().forEach(issueRow);
  assert.deepEqual(chips, [
    ['Held again after an edit', 'warn'], ['New, not released', 'warn'], ['Held', 'warn'],
    ['Parents of parts', 'warn'], ['Parents of parts', 'warn'],
  ]);
});
// Order first of 51 held issues: the host's answers to its two releases, and the holds of the Undo it keeps.
function orderFirst51(firstAnswer, secondAnswer) {
  const rec = { mode: 'run', order: [], held: nums(1, 51).map(Number) }, sent = {};
  produce(rec, sent).bulk('order', nums(1, 51).map((n) => ({ issue: Number(n), plainHold: true })));
  sent.steps[0][2]({ rec })[0][2](firstAnswer)[0][2](secondAnswer);
  return plain(sent.back.filter((s) => s[0].startsWith('hold')));  // a plain hold too: one would hold with no check
}

// Bug it catches: Order first of 51 held issues; its first release frees #1 to #50 at T1. Before the host's separate
// record read, another tab holds #1 and queues it again, at T2. That read shows #1 released at T2, and the Undo kept
// `hold --released T2 1`, so it held #1 again and undid that Queue. The Undo holds again only those that read shows
// released at the time the host's line says the release dated them with.
test('bulk order: Undo does not hold again an issue another tab held and queued before the record read', () => {
  const holds = orderFirst51(
    { rec: { mode: 'run', held: [51], released: Object.assign(stamps(nums(2, 50), T1), { 1: T2 }) }, said: plainSaid(nums(1, 50), T1) },
    { rec: { mode: 'run', held: [], released: Object.assign(stamps(nums(2, 50), T1), { 1: T2, 51: T3 }) }, said: plainSaid(['51'], T3) });
  assert.deepEqual(holds, [['hold-back', [T1, ...nums(2, 50)]], ['hold-back', [T3, '51']]],
    `the Undo holds ${JSON.stringify(holds)}`);
});

// Bug it catches (F1): the second release frees #51 alone at T1; another tab holds and queues #51 at T2 before the
// host's separate record read, so that read shows #51 released at T2 alone. The Undo took the earliest time the record
// showed, T2, and its `hold --released T2 51` held #51 again, undoing that Queue. The time comes from the host's line.
test('bulk order: Undo does not hold again the one issue of a batch another tab held and queued before the record read', () => {
  const holds = orderFirst51(
    { rec: { mode: 'run', held: [51], released: stamps(nums(1, 50), T1) }, said: plainSaid(nums(1, 50), T1) },
    { rec: { mode: 'run', held: [], released: Object.assign(stamps(nums(1, 50), T1), { 51: T2 }) }, said: plainSaid(['51'], T3) });
  assert.deepEqual(holds, [['hold-back', [T1, ...nums(1, 50)]]], `the Undo holds ${JSON.stringify(holds)}`);
});

// Bug it catches (F2): an Undo of Order first an older page saved holds by number alone, ['hold', ['1']]. After an
// update, the last change here still kept it as an Undo (lastRead, panels/rules.js), and orderBack sent that hold as it
// is, so it held #1 again after another tab had held and queued it. Such an Undo is kept with no Undo; a Queue's own
// Undo, a plain hold too, and this page's Undo of Order first stay Undos.
test('orderUndoOld: an older page\'s Undo of Order first, with a plain hold, is no Undo', () => {
  const { orderUndoOld } = produce({ mode: 'run' }, {}), back = ['order-back', ['[]', '["1"]']];
  assert.equal(orderUndoOld('pinned first 1 issue', [['hold', ['1']], back]), true, 'the older Undo with its order-back');
  assert.equal(orderUndoOld('pinned first 1 issue', [['hold', ['1']]]), true, 'the older Undo of an issue not moved');
  assert.equal(orderUndoOld('pinned first 1 issue', [['hold-back', [T1, '1']], back]), false, "this page's Undo");
  assert.equal(orderUndoOld('queued 1 issue', [['hold', ['1']]]), false, "a Queue's Undo");
});

// Bug it catches: the page before this one saved its Undo of Order first as ['hold', ['--released', <time>, ...]], and
// one such time could come from the record read after the release, which can be another tab's later Queue of the issue.
// The shape does not say where its time came from. After an update, that Undo was still kept, and the host held #51
// again as its release time still matched. Only this page's shape, ['hold-back', ...], whose time comes from the host's
// line, stays an Undo.
test('orderUndoOld: an older page\'s Undo of Order first with hold --released is no Undo', () => {
  const { orderUndoOld } = produce({ mode: 'run' }, {}), back = ['order-back', ['[]', '["51"]']];
  assert.equal(orderUndoOld('pinned first 51 issues', [['hold', ['--released', T1, '51']], back]), true, 'with its order-back');
  assert.equal(orderUndoOld('pinned first 1 issue', [['hold', ['--released', T1, '51']]]), true, 'of an issue not moved');
});

// Bug it catches: Undo of Order first, clicked before the next snapshot, left the release mark Order first set on #7.
// The snapshot after the Undo shows #7 held, so moveJudge() read that release as failed, and the row said "Not queued".
test('moveMark: the Undo hold --released drops the release mark of Order first', () => {
  const S = { moved: new Map(), d: { repo: 'o/r' } };
  const { moveMark, moveJudge } = part('rules-moves', ['parts/rules-moves.js'])({ ROWCOPY: { batchsize: ['Batch size'], harmbatch: ['Harm batch'], healbatch: ['Heals batch'] }, list, S });
  moveMark('o/r', 'release', ['--plain', '7'], { at: null, rec: { held: [] } });
  moveMark('o/r', 'hold', ['--released', T1, '7'], { out: true });
  moveJudge({ repo: 'o/r', control: { held: [7] } }, null);
  assert.equal(JSON.stringify(S.moved.get('o/r#7')), undefined, 'a mark is left on #7 after the Undo held it again');
});

// Bug it catches: the Undo of Order first with no pin moved is one hold-back step, so undoRun() (panels/rules.js) put
// words() of it on Last change here, and that showed the step's own name, "hold-back".
test('words: the Undo of Order first says what it held again, not its step name', () => {
  const { words } = part('rules-moves', ['parts/rules-moves.js'])({ ROWCOPY: { batchsize: ['Batch size'], harmbatch: ['Harm batch'], healbatch: ['Heals batch'] }, list, S: {} });
  assert.equal(words('hold-back', [T1, '7']), 'held #7 again');
  assert.equal(words('hold-back', [T1, '7', '8']), 'held 2 issues again');
});

// Bug it catches: Undo of Order first held #7 back while another tab had held and queued #7 again; the host left #7
// queued, and the line after Undo said so, but Last change here said "held #7 again", as undoRun() took its words from
// the step asked before the host answered. The host's answer (orderBack()'s kept) now sets those words (keptWhat()).
test('keptWhat: Last change here of an Undo of Order first names only the issues the host held again', () => {
  const { keptWhat } = part('rules-moves', ['parts/rules-moves.js'])({ ROWCOPY: { batchsize: ['Batch size'], harmbatch: ['Harm batch'], healbatch: ['Heals batch'] }, list, S: {} });
  const notes = [], kept = [], back = [['hold-back', [T1, '7', '8']]];
  const sent = produce({ mode: 'run', held: [] }, {}).orderBack(back, notes, kept);
  sent[0][2]({ said: `conveyor: control hold --released ${T1} 8: saved` });  // the host held #8 alone
  assert.deepEqual(plain(kept), ['7']);
  // Bug it catches too: a skipped issue was named as one that "stayed queued", though the host also skips an issue
  // another tab held again, which stays held; the host's answer does not say which, so the words name both.
  assert.equal(keptWhat('held 2 issues again', back, kept), 'held #8 again; #7 was held or queued again after Order first');
  // When Undo skips its only issue, the host's line names no issue: drive that reply through orderBack() (hostNamed()).
  const oneNotes = [], oneKept = [], oneBack = [['hold-back', [T1, '7']]];
  produce({ mode: 'run', held: [] }, {}).orderBack(oneBack, oneNotes, oneKept)[0][2]({ said: `conveyor: control hold --released ${T1}: saved` });
  assert.deepEqual(plain(oneKept), ['7']);
  assert.deepEqual(plain(oneNotes), ['Done. #7 was held or queued again after Order first, so Undo did not change it.']);
  assert.equal(keptWhat('held #7 again', oneBack, oneKept), 'held no issue again: #7 was held or queued again after Order first');
  assert.equal(keptWhat('held 2 issues again', back, ['7', '8']), 'held no issue again: #7, #8 were held or queued again after Order first');
  assert.equal(keptWhat('undid: pinned order #7', [['order-back', ['[]', '["7"]']], ['hold-back', [T1, '7']]], ['7']), 'undid: pinned order #7; #7 was held or queued again after Order first');
  assert.equal(keptWhat('held #7 again', oneBack, []), 'held #7 again');
});

// Bug it catches: rules-moves.js hardcoded suite-machine defaults instead of reading suiteDefaults from the snapshot
// (control-defaults.json).
test('guessed suite-machine: reads size, idleStop and dir defaults from S.d.suiteDefaults', () => {
  const S = { d: { suiteDefaults: { size: '8x16', idleStop: '30m', dir: '~/custom-suite' } } };
  const c = { suiteMachine: { kind: 'local' } };
  const { guessed } = part('rules-moves', ['parts/rules-moves.js'])({ ROWCOPY: MOVES_ROWCOPY, list, S });
  assert.deepEqual(plain(guessed(c, 'suite-machine', ['ssh', 'ci@box.example.com'])[0].suiteMachine),
    { kind: 'ssh', target: 'ci@box.example.com', dir: '~/custom-suite' });
  assert.deepEqual(plain(guessed(c, 'suite-machine', ['ssh', 'ci@box.example.com', '--dir', '/srv/s'])[0].suiteMachine),
    { kind: 'ssh', target: 'ci@box.example.com', dir: '/srv/s' });
  assert.deepEqual(plain(guessed(c, 'suite-machine', ['devbox'])[0].suiteMachine),
    { kind: 'devbox', size: '8x16', idleStop: '30m' });
  assert.deepEqual(plain(guessed(c, 'suite-machine', ['devbox', '--box', 'hand-made'])[0].suiteMachine),
    { kind: 'devbox', size: '8x16', idleStop: '30m', box: 'hand-made' });
});
