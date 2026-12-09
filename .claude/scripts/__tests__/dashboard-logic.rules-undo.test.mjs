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
const plainSaid = (ns) => `conveyor: control release --plain${ns.map((n) => ` ${n}`).join('')}: saved`;
const stamps = (ns, at) => Object.fromEntries(ns.map((n) => [n, at]));
const plain = (v) => JSON.parse(JSON.stringify(v));  // the vm's arrays as this realm's
const T1 = '2026-01-02T03:04:05Z', T2 = '2026-01-02T03:04:09Z';

// Bug it catches: Order first of 51 held issues; its first release frees #1 to #50 at T1. Before the host's separate
// record read, another tab holds #1 and queues it again, at T2. That read shows #1 released at T2, and the Undo kept
// `hold --released T2 1`, so it held #1 again and undid that Queue. One release dates all its issues with one time, and
// a later release has a later one (control(), conveyor/lib/control.sh): the Undo holds again only those of the earliest.
test('bulk order: Undo does not hold again an issue another tab held and queued before the record read', () => {
  const rec = { mode: 'run', order: [], held: nums(1, 51).map(Number) }, sent = {};
  const { bulk } = part('rules-produce', ['parts/app-followups.js', 'parts/rules-produce.js'])({ RELEASE_MAX: 50,
    S: { picked: new Set() }, list, ctl: () => rec, plural: (n, a, b) => `${n} ${n === 1 ? a : b}`, say: () => {},
    run: (steps, what, done, back) => Object.assign(sent, { steps, back }) });
  bulk('order', nums(1, 51).map((n) => ({ issue: Number(n), plainHold: true })));
  const first = sent.steps[0][2]({ rec });
  const second = first[0][2]({ rec: { mode: 'run', held: [51], released: Object.assign(stamps(nums(2, 50), T1), { 1: T2 }) },
    said: plainSaid(nums(1, 50)) });
  second[0][2]({ rec: { mode: 'run', held: [], released: Object.assign(stamps(nums(2, 50), T1), { 1: T2, 51: T2 }) }, said: plainSaid(['51']) });
  const holds = plain(sent.back.filter((s) => s[0] === 'hold'));
  assert.deepEqual(holds, [['hold', ['--released', T1, ...nums(2, 50)]], ['hold', ['--released', T2, '51']]],
    `the Undo holds ${JSON.stringify(holds)}`);
});

// Bug it catches: Undo of Order first, clicked before the next snapshot, left the release mark Order first set on #7.
// The snapshot after the Undo shows #7 held, so moveJudge() read that release as failed, and the row said "Not queued".
test('moveMark: the Undo hold --released drops the release mark of Order first', () => {
  const S = { moved: new Map(), d: { repo: 'o/r' } };
  const { moveMark, moveJudge } = part('rules-moves', ['parts/rules-moves.js'])({ ROWCOPY: { healbatch: ['Heals batch'] }, list, S });
  moveMark('o/r', 'release', ['--plain', '7'], { at: null, rec: { held: [] } });
  moveMark('o/r', 'hold', ['--released', T1, '7'], { out: true });
  moveJudge({ repo: 'o/r', control: { held: [7] } }, null);
  assert.equal(JSON.stringify(S.moved.get('o/r#7')), undefined, 'a mark is left on #7 after the Undo held it again');
});
