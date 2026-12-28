// SPDX-License-Identifier: Apache-2.0
// The Tests page's Suite reset view's rules, data alone (parts/tests-reset.js): the report read from the snapshot, the
// tiles, each file's state in the plan with Remove's guard, the totals, and the apply's answer. The part file is run in
// a bare context that gives it only DASH_APP.part, so no page is built.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

let api = null;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/tests-reset.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { part: (name, fn) => { api = fn({}); } } } });
// Its objects come from the other context: copied as plain data, so deepEqual compares values, not prototypes.
const plain = (v) => JSON.parse(JSON.stringify(v));
const row = (file, cls, o = {}) => ({ file, class: cls, med: 1, runs: 10, fails: 0, cards: 0, last: '2026-12-01', loadedBy: [], ...o });
// k loads helpers/deep.test.sh (through a helper); r loads h.test.sh, which loads g.test.sh.
const ROWS = [row('k.test.sh', 'spine candidate', { med: 4 }), row('r.test.sh', 'release tier', { med: null }),
  row('h.test.sh', 'never failed', { loadedBy: ['r.test.sh'] }), row('g.test.sh', 'never failed', { loadedBy: ['h.test.sh', 'r.test.sh'] }),
  row('n.test.sh', 'never failed'), row('helpers/deep.test.sh', 'never failed', { loadedBy: ['k.test.sh'] }),
  row('none.test.sh', 'no run on record', { runs: 0, med: null }), row('few.test.sh', 'too few runs')];
const lists = (d) => plain(d.lists);

test('Bulk Remove skips direct and transitive locks even when the loader is in the selection', () => {
  const d = api.draftOf(ROWS, null);
  const files = (key) => api.bulkTargets(ROWS, d, key).map((r) => r.file);
  assert.deepEqual(files('remove'), ['k.test.sh', 'r.test.sh', 'n.test.sh', 'none.test.sh', 'few.test.sh']);
  assert.equal(files('keep').length, ROWS.length);
  assert.equal(files('spine').length, ROWS.length);
});

// Bug it catches: a snapshot with no report, or one of another shape, drawn as a report (a page error, or tiles of
// nothing), or a plan file that is not the four lists taken as a plan.
test('resetOf: the report checked, null for none or another shape, plan null unless four lists', () => {
  assert.equal(api.resetOf(null), null);
  assert.equal(api.resetOf({ reset: { rows: 'x', whole: 3, need: 3 } }), null);
  assert.equal(api.resetOf({ reset: { rows: [], need: 3 } }), null, 'no whole');
  const r = api.resetOf({ reset: { whole: 4, need: 3, rows: [row('a.test.sh', 'never failed'), { file: 3 }], plan: { spine: [], keep: [] } } });
  assert.deepEqual([r.rows.length, r.plan], [1, null], 'a row of another shape left out; a plan missing lists is none');
  // Bug it catches: a committed plan with no blob id (or a word that is none) taken as reviewable: the apply could not
  // name the plan reviewed, so it would make the branch of whatever plan main holds when it runs.
  const plan = { spine: [], keep: ['a.test.sh'], remove: [], undecided: [] }, id = '0123456789abcdef0123456789abcdef01234567';
  const c = (committedId) => plain(api.resetOf({ reset: { whole: 4, need: 3, rows: [], committed: plan, committedId } }));
  assert.deepEqual([c(id).committed, c(id).committedId], [plan, id]);
  assert.deepEqual([c(undefined).committed, c('HEAD').committed, c('HEAD').committedId], [null, null, null]);
});

// Bug it catches: a tile that counts the wrong class, leaves out a file of too few runs (plan puts it in undecided), or
// sums the Spine candidates' time with a file with no time as 0 or NaN.
test('tilesOf: four tiles in order, too few runs with no run on record, the Spine time summed', () => {
  const ts = plain(api.tilesOf(ROWS));
  assert.deepEqual(ts.map((t) => [t.key, t.rows.length]), [['spine', 1], ['release', 1], ['never', 4], ['none', 2]]);
  assert.equal(ts[0].sec, 4);
  assert.equal(ts[1].sec, null, 'the Release Tier file has no time');
});

// Bug it catches: Remove taken for a file a kept test file loads (save would refuse it, and apply would break the kept
// file), a file kept for a loader that is itself removed, a chain (r keeps h, h keeps g) cut at its first link, a
// switch overruled by the plan file, or a helper path of the plan's keep list (no row) dropped from a save.
test('draftOf: the class or the plan file, the picks over them, and a loaded file kept', () => {
  const d = api.draftOf(ROWS, null, new Map());
  assert.deepEqual(lists(d), { spine: ['k.test.sh'], keep: ['r.test.sh', 'h.test.sh', 'g.test.sh', 'helpers/deep.test.sh'],
    remove: ['n.test.sh'], undecided: ['none.test.sh', 'few.test.sh'] });
  assert.deepEqual(plain([...d.blocked]), [['h.test.sh', ['r.test.sh']], ['g.test.sh', ['h.test.sh', 'r.test.sh']], ['helpers/deep.test.sh', ['k.test.sh']]]);
  // r and k removed by the owner: nothing kept loads h, g or deep any more, so each may go.
  const off = api.draftOf(ROWS, null, new Map([['r.test.sh', 'remove'], ['k.test.sh', 'remove']]));
  assert.deepEqual(lists(off).remove, ['k.test.sh', 'r.test.sh', 'h.test.sh', 'g.test.sh', 'n.test.sh', 'helpers/deep.test.sh']);
  assert.equal(off.blocked.size, 0);
  const plan = { spine: [], keep: ['k.test.sh', 'helpers/h.sh'], remove: ['r.test.sh', 'h.test.sh', 'g.test.sh', 'n.test.sh'], undecided: ['few.test.sh'] };
  const p = api.draftOf(ROWS, plan, new Map([['n.test.sh', 'spine']]));
  assert.deepEqual(lists(p), { spine: ['n.test.sh'], keep: ['k.test.sh', 'helpers/h.sh', 'helpers/deep.test.sh'],
    remove: ['r.test.sh', 'h.test.sh', 'g.test.sh'], undecided: ['few.test.sh', 'none.test.sh'] });
});

// Bug it catches: totals that count undecided files as removed, a removed share of the wrong whole, or a Spine time with
// a file with no time.
test('totalsOf: Spine files and time, kept with undecided, removed and its share', () => {
  const d = api.draftOf(ROWS, null, new Map([['r.test.sh', 'spine']]));
  assert.deepEqual(plain(api.totalsOf(d, ROWS)), { spine: 2, sec: 4, keep: 5, remove: 1, share: 13 });
});

// Bug it catches: the result shows no branch, the wrong count, the engine's own lines (its last advice) as lines that
// name a removed file, or a refusal or other answer read as a branch made.
test('applyOf: the branch, the files removed and the leftover lines of the apply', () => {
  const out = ['conveyor: tests reset apply: the replay found 0 past bug(s) that this plan would miss (tests reset replay lists them)',
    'conveyor: tests reset apply: tagged main\'s head 0123456789ab as archive/pre-test-reset',
    'conveyor: tests reset apply: made the branch tests-reset: 2 test file(s) removed, 1 file(s) in test.cardSpine',
    'Lines of the branch that still name a removed file (2): correct each on the branch', 'docs/a.md:3:run old.test.sh', 'b.sh:9:. ./n.test.sh',
    'conveyor: tests reset apply: nothing landed and main is unchanged: land the branch with conveyor.sh land-branch tests-reset',
    'The two tiers expect the rule Skip the Test step off (conveyor.sh control rules testskip=off) and the rule nightly off (conveyor.sh control rules nightly=off); this command changed no rule.'].join('\n');
  assert.deepEqual(plain(api.applyOf(out)), { branch: 'tests-reset', removed: 2, lines: ['docs/a.md:3:run old.test.sh', 'b.sh:9:. ./n.test.sh'] });
  assert.deepEqual(plain(api.applyOf(out.replace(/Lines of the branch[^]*?b\.sh:9:\. \.\/n\.test\.sh/, 'No line of the branch names a removed file'))).lines, []);
  assert.equal(api.applyOf('conveyor: tests reset apply: the tag archive/pre-test-reset exists: a reset was applied before; nothing changed'), null);
});

// Bug it catches: Review and apply offered for switches moved and not saved (it would describe that draft while the
// apply removes the plan file's files), or held back for a draft that is the plan file in another order.
test('unsaved: a draft is saved only when its four lists are the plan file\'s', () => {
  const plan = { spine: ['k.test.sh'], keep: ['r.test.sh', 'h.test.sh', 'g.test.sh', 'helpers/deep.test.sh'], remove: ['n.test.sh'], undecided: ['none.test.sh', 'few.test.sh'] };
  assert.equal(api.unsaved(api.draftOf(ROWS, plan, null), plan), false, 'the plan file as drawn');
  assert.equal(api.unsaved(api.draftOf(ROWS, { ...plan, keep: [...plan.keep].reverse() }, null), plan), false, 'another order is the same plan');
  assert.equal(api.unsaved(api.draftOf(ROWS, plan, new Map([['n.test.sh', 'keep']])), plan), true, 'n moved to keep, not saved');
  assert.equal(api.unsaved(api.draftOf(ROWS, null, null), null), true, 'no plan file');
});

// Bug it catches: a plan saved and not committed (n moved to keep after the commit) let Review and apply show one
// removal fewer, while the apply reads the committed plan and removes n.
test('reviewWhy: Review and apply is on only for the plan as saved and committed on main', () => {
  const committed = { spine: ['k.test.sh'], keep: ['r.test.sh', 'h.test.sh', 'g.test.sh', 'helpers/deep.test.sh'], remove: ['n.test.sh'], undecided: ['none.test.sh', 'few.test.sh'] };
  const saved = { ...committed, keep: [...committed.keep, 'n.test.sh'], remove: [] };
  const rep = (plan, c) => ({ file: '.conveyor/tests-reset.plan.json', plan, committed: c });
  assert.match(api.reviewWhy(api.draftOf(ROWS, saved, null), rep(saved, committed)), /^Commit the plan file `\.conveyor\/tests-reset\.plan\.json` on main first/, 'saved, not committed: the path in backticks, drawn as code');
  assert.match(api.reviewWhy(api.draftOf(ROWS, saved, null), rep(saved, null)), /^Commit the plan file/, 'no plan committed');
  assert.match(api.reviewWhy(api.draftOf(ROWS, committed, new Map([['n.test.sh', 'keep']])), rep(committed, committed)), /^Save the plan first/, 'not saved');
  assert.equal(api.reviewWhy(api.draftOf(ROWS, committed, null), rep(committed, committed)), null, 'saved and committed');
});

// Bug it catches: the count of missed past bugs read from the replay's classes alone, so a file the owner moves to Keep
// (or a caught bug's file moved to Remove) does not change "<n> of <m> past bugs would be missed by this plan"; a replay
// of another shape drawn as one.
test('missedOf: the bugs this draft would miss, counted from the switches, with the replay\'s missed ones listed', () => {
  assert.equal(api.resetOf({ reset: { rows: [], whole: 3, need: 3, replay: { commits: 'x' } } }).replay, null, 'a replay of another shape');
  const rp = api.resetOf({ reset: { rows: [], whole: 3, need: 3, replay: { head: 'h', plan: 'p', commits: [
    { sha: 'a1', subject: 'fix: a', class: 'missed', failing: [{ file: 'n.test.sh', list: 'remove' }] },
    { sha: 'b2', subject: 'fix: b', class: 'caught by the kept set', failing: [{ file: 'r.test.sh', list: 'keep' }] },
    { sha: 'c3', subject: 'fix: c', class: 'missed', failing: [{ file: 'gone.test.sh', list: 'remove' }] },
    { sha: 'd4', subject: 'fix: d', class: 'not shown', failing: [] }] } } }).replay;
  const of = (picks) => plain(api.missedOf(rp, api.draftOf(ROWS, null, new Map(picks)), ROWS));
  // gone.test.sh is in no row of the report: no test file of main now, so it counts as removed.
  assert.deepEqual(of([]), { n: 2, m: 4, bugs: [{ sha: 'a1', subject: 'fix: a', files: ['n.test.sh'], missed: true },
    { sha: 'c3', subject: 'fix: c', files: ['gone.test.sh'], missed: true }] });
  const kept = of([['n.test.sh', 'keep'], ['r.test.sh', 'remove']]);
  assert.equal(kept.n, 2, 'n kept, r removed');
  assert.deepEqual(kept.bugs.map((b) => [b.sha, b.missed]), [['a1', false], ['b2', true], ['c3', true]]);
  // A bug listed before stays listed when the pick no longer misses it (b2 with r kept again): its row, and the switch
  // pressed in it, must not go from under the keyboard focus.
  assert.deepEqual(plain(api.missedOf(rp, api.draftOf(ROWS, null, new Map()), ROWS, new Set(['b2']))).bugs.map((b) => [b.sha, b.missed]),
    [['a1', true], ['b2', false], ['c3', true]]);
});

// Bug it catches: a test file that main deleted after the replay, while the plan file still keeps it, counted as kept:
// the plan's keep list gave its state, so a bug only it caught was not counted as missed (1 of 3 missed, not 2 of 3).
test('missedOf: a failing file that main no longer has counts as removed, though the plan keeps it', () => {
  const rp = api.resetOf({ reset: { rows: [], whole: 3, need: 3, replay: { head: 'h', plan: 'p', commits: [
    { sha: 'e5', subject: 'fix: e', class: 'caught by the kept set', failing: [{ file: 'gone.test.sh', list: 'keep' }] }] } } }).replay;
  const plan = { spine: [], keep: ['gone.test.sh'], remove: [], undecided: [] };
  assert.deepEqual(plain(api.missedOf(rp, api.draftOf(ROWS, plan, null), ROWS)),
    { n: 1, m: 1, bugs: [{ sha: 'e5', subject: 'fix: e', files: ['gone.test.sh'], missed: true }] });
});

// Bug it catches: a new replay kept the bugs listed under the older one: one on a new main head with the same commit
// results kept a bug as "Kept now" that neither the new replay nor the draft misses, and one that found no failing
// test for a bug kept its row with no test files.
test('shownOf: the bugs listed before count for the same replay alone', () => {
  const rp = (head, cls) => api.resetOf({ reset: { rows: [], whole: 3, need: 3, replay: { head, plan: 'p', commits: [
    { sha: 'b2', subject: 'fix: b', class: cls, failing: cls === 'not shown' ? [] : [{ file: 'r.test.sh', list: 'keep' }] }] } } }).replay;
  const was = api.shownOf(null, rp('h1', 'caught by the kept set'));
  was.shas.add('b2');
  assert.deepEqual([...api.shownOf(was, rp('h1', 'caught by the kept set')).shas], ['b2'], 'the same replay keeps its rows');
  assert.deepEqual([...api.shownOf(was, rp('h2', 'caught by the kept set')).shas], [], 'a replay on a new head, same results');
  assert.deepEqual([...api.shownOf(was, rp('h1', 'not shown')).shas], [], 'a replay that found no failing test for b2');
});
