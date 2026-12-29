// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › Suite Reset (index.html; parts/tests-reset.js): the view of `conveyor.sh tests reset`
// from the snapshot's tests.reset. Its open asks for a new report; four tiles count the classes; a pressed tile lists
// its files 50 at a time, each with the three-way switch Spine, Keep, Remove (Remove off, with its reason, for a file a
// kept test file loads); Save plan posts the four lists; Review and apply posts the apply only on its second press, then
// shows the branch and the leftover lines, or the refusal; with too few whole runs the view gives the reason and no plan.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { act as findAct, deliver, next, settle, cases, TA, key } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp } = TA;
const row = (file, cls, o = {}) => ({ file, class: cls, med: 2, runs: 12, fails: 0, cards: 0, last: '2026-12-01', loadedBy: [], ...o });
// 150 never-failed files (one page is 50), one of them (h) loaded by the kept Release-Tier file r.
const NEVER = Array.from({ length: 149 }, (_, i) => row(`t/n${String(i).padStart(3, '0')}.test.sh`, 'never failed'));
const ROWS = [row('t/k.test.sh', 'spine candidate', { fails: 2 }), row('t/r.test.sh', 'release tier', { fails: 1 }),
  row('t/h.test.sh', 'never failed', { loadedBy: ['t/r.test.sh'] }), ...NEVER, row('t/none.test.sh', 'no run on record', { runs: 0, med: null })];
const REPORT = { at: '2026-12-06T00:00:00Z', whole: 14, need: 3, few: 'not enough runs on record to judge the test files', days: 90,
  tag: 'archive/pre-test-reset', branch: 'tests-reset', file: '.conveyor/tests-reset.plan.json', rows: ROWS, plan: null };
// The plan file as the view draws it with no switch moved: the one a saved plan gives.
const SAVED = { spine: ['t/k.test.sh'], keep: ['t/r.test.sh', 't/h.test.sh'], remove: NEVER.map((r) => r.file), undecided: ['t/none.test.sh'] };
// The committed plan's blob id (the report's committedId), and that of another plan committed after the review.
const ID = '0123456789abcdef0123456789abcdef01234567', ID2 = 'fedcba9876543210fedcba9876543210fedcba98';
function data(report) {
  const d = snap();
  d.panels.tests.data.tests.reset = report;
  return d;
}
function show(report = REPORT) {
  const w = v2({ query: '?tab=tests&view=reset' }); deliver(w, data(report));
  return w;
}
const view = (w) => tp(w).querySelector('section.tests-reset');
const tile = (w, k) => view(w).querySelector(`[data-act="reset-tile"][data-tile="${k}"]`);
const fileRow = (w, f) => Array.from(view(w).querySelectorAll('.tests-reset-file')).find((r) => r.dataset.file === f);
const sw = (w, f, k) => fileRow(w, f).querySelector(`[data-act="reset-${k}"]`);
const act = (w, a) => view(w).querySelector(`[data-act="${a}"]`);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => [p.url, p.body]); };

test('A pending plan save must not lock local searches, filters or selections across Tests views', async () => {
  const w = show();
  await settle();
  let finish;
  w.replies = { control: new Promise((resolve) => { finish = resolve; }) };
  act(w, 'reset-save').click();
  await settle();
  try {
    assert.ok(act(w, 'reset-save').disabled);
    assert.ok(act(w, 'reset-all-spine').disabled);
    const search = () => tp(w).querySelector('.vfy-search');
    assert.equal(search().disabled, false);
    TA.type(search(), 't/h.');
    assert.ok(fileRow(w, 't/h.test.sh'));
    w.document.querySelector('#subribbon [data-sub="history"]').click();
    tp(w).querySelector('.vfy-kpis').lastChild.click();
    assert.equal(search().disabled, false);
    const judge = () => [...tp(w).querySelectorAll('.tests-filters button')].find((b) => b.textContent === 'Judge');
    judge().click();
    assert.equal(judge().getAttribute('aria-pressed'), 'true');
    w.document.querySelector('#subribbon [data-sub="explorer"]').click();
    const explorer = (name) => findAct(tp(w), name);
    explorer('figure-slower').click();
    explorer('reset-filters').click();
    assert.equal(explorer('reset-filters'), null);
    tp(w).querySelector('.vfy-selbar').firstChild.click();
    assert.ok(explorer('select-all').checked);
  } finally {
    finish(TA.reply('saved'));
    await settle();
  }
});

test('Suite Reset bulk changes leave locked helpers kept and search limits assignment without losing the draft', async () => {
  const w = show();
  await settle();
  w.posts.length = 0;
  assert.ok(act(w, 'reset-save').closest('.vfy-dock'));
  assert.ok(act(w, 'reset-review').closest('.vfy-dock'));
  act(w, 'reset-all-remove').click();
  TA.type(view(w).querySelector('.vfy-search'), 't/h.');
  assert.equal(sw(w, 't/h.test.sh', 'keep').getAttribute('aria-pressed'), 'true');
  act(w, 'reset-all-spine').click();
  const [[, body]] = await sent(w, () => act(w, 'reset-save').click());
  const plan = JSON.parse(body.args[1]);
  assert.deepEqual(plan.spine, ['t/h.test.sh']);
  assert.ok(plan.remove.includes('t/r.test.sh'));
  act(w, 'reset-defaults').click();
  assert.ok(sw(w, 't/h.test.sh', 'remove').disabled);
});

// Bug it catches: the view's open asks no new report (it would show one up to an hour old), the tiles count the wrong
// class or are plain text in place of the site's tile buttons, a press lists another class's files or all at once
// (150 rows drawn in place of 50), or a file a kept test file loads may be switched to Remove, with no reason said.
test('Suite Reset: the open asks for the report, four tiles, the files of a pressed tile 50 at a time, Remove off for a loaded file', async () => {
  const w = show();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'tests-reset', args: ['report'], repo: 'sample' }]], 'the open asks for a report once');
  assert.deepEqual(['spine', 'release', 'never', 'none'].map((k) => [k, tile(w, k).matches('button.tests-tile'), tile(w, k).querySelector('.tests-tile-big').textContent]),
    [['spine', true, '1'], ['release', true, '1'], ['never', true, '150'], ['none', true, '1']]);
  assert.equal(view(w).querySelectorAll('.tests-reset-file').length, 50, 'all classes appear on the first page before a tile is pressed');
  tile(w, 'never').click();
  assert.equal(tile(w, 'never').getAttribute('aria-pressed'), 'true');
  const files = Array.from(view(w).querySelectorAll('.tests-reset-file'), (r) => r.dataset.file);
  assert.match(fileRow(w, 't/h.test.sh').textContent, /last change 12\/01\/2026/, 'a git date must not move to the previous day');
  assert.equal(files.length, 50, 'the first page of the tile');
  assert.ok(files.every((f) => f === 't/h.test.sh' || f.startsWith('t/n')), `a file of another class: ${files}`);
  assert.ok(view(w).querySelector('[data-act="list-more"]').textContent.includes('Show 50 more'));
  // The switch: three parts of one group; h is kept for r, so its Remove is off with the reason beside it.
  const seg = fileRow(w, 't/h.test.sh').querySelector('.rules-seg[role="group"]');
  assert.deepEqual(Array.from(seg.querySelectorAll('button'), (b) => [b.textContent, b.getAttribute('aria-pressed'), b.disabled]),
    [['Spine', 'false', false], ['Keep', 'true', false], ['Remove', 'false', true]]);
  const why = w.document.getElementById(sw(w, 't/h.test.sh', 'remove').getAttribute('aria-describedby'));
  assert.ok(why && why.textContent.includes('Loaded by 1 kept test file: t/r.test.sh'), `the reason: ${why && why.textContent}`);
  assert.equal(sw(w, 't/n000.test.sh', 'remove').getAttribute('aria-pressed'), 'true', 'a never-failed file no kept file loads is removed');
  // Bug it catches: Show 50 more drawn from the first draw's plan (the kept box's old callback), so a switch moved
  // after that draw shows its old part again.
  sw(w, 't/n000.test.sh', 'keep').click();
  view(w).querySelector('[data-act="list-more"]').click();
  assert.equal(view(w).querySelectorAll('.tests-reset-file').length, 100, 'Show 50 more draws the next page');
  view(w).querySelector('[data-act="list-more"]').click();
  assert.equal(view(w).querySelectorAll('.tests-reset-file').length, 150, 'the third page draws the rest');
  assert.deepEqual(['keep', 'remove'].map((k) => sw(w, 't/n000.test.sh', k).getAttribute('aria-pressed')), ['true', 'false'], 'the moved switch after Show more');
  // Bug it catches: a reopen of the view in the same page asks no new report (it would show a plan that
  // `tests reset plan` replaced since), or a redraw of the open view asks one each time.
  w.posts.splice(0);
  next(w, data(REPORT)); await settle();
  assert.deepEqual(w.posts.splice(0), [], 'a new snapshot of the open view asks nothing');
  w.document.querySelector('#subribbon [data-sub="explorer"]').click();
  w.document.querySelector('#subribbon [data-sub="reset"]').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'tests-reset', args: ['report'], repo: 'sample' }]], 'the reopen asks again');
  // Bug it catches: a return from another top-level tab kept the Tests panel with its old Suite reset section, so
  // ask() found it and sent no report: the view showed the old report until the hourly rebuild.
  w.document.querySelector('#nav-rules').click();
  w.document.querySelector('#nav-tests').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'tests-reset', args: ['report'], repo: 'sample' }]], 'the return from Rules asks again');
});

// Bug it catches: after a direct switch from one tile to another, placed() kept the first tile's Show more box, whose
// go paged the first tile: Show 50 more on Never failed then left it at 50 of 150 rows and hid the button.
test('Suite Reset: Show 50 more after a direct tile switch pages the tile now shown', async () => {
  const w = show();
  await settle();
  tile(w, 'release').click();
  tile(w, 'never').click();
  assert.equal(view(w).querySelectorAll('.tests-reset-file').length, 50, 'the first page of Never failed');
  view(w).querySelector('[data-act="list-more"]').click();
  assert.equal(w.document.activeElement, view(w).querySelectorAll('.tests-reset-file')[50], 'the heading must not shift focus to the last old file');
  assert.equal(view(w).querySelector('.vfy-search').placeholder, 'Filter test file path (/)');
  const localSearch = view(w).querySelector('.vfy-search');
  key(w, w.document.body, '/');
  assert.equal(w.document.activeElement, localSearch, 'slash left Suite Reset for the Board');
  assert.equal(view(w).querySelectorAll('.tests-reset-file').length, 100, 'Show 50 more draws the next page of Never failed');
});

// Bug it catches: Save plan posts something other than the plan's four lists (a switch moved here lost, a file kept
// for its loader sent to remove, which the engine refuses), or Review and apply posts the apply on its first press.
test('Suite Reset: Save plan posts the four lists; Review and apply posts the apply on its second press only', async () => {
  const w = show();
  await settle(); w.posts.splice(0);
  tile(w, 'never').click();
  sw(w, 't/n000.test.sh', 'keep').click();
  tile(w, 'release').click();
  sw(w, 't/r.test.sh', 'remove').click();  // r goes: nothing kept loads h now, but its switch says keep
  const [[url, body]] = await sent(w, () => act(w, 'reset-save').click());
  assert.equal(url, 'control');
  assert.deepEqual([body.action, body.args[0], body.repo], ['tests-reset', 'plan', 'sample']);
  const plan = JSON.parse(body.args[1]);
  assert.deepEqual(Object.keys(plan), ['spine', 'keep', 'remove', 'undecided']);
  assert.deepEqual([plan.spine, plan.keep, plan.undecided], [['t/k.test.sh'], ['t/n000.test.sh'], ['t/none.test.sh']]);
  assert.deepEqual(plan.remove.slice(0, 3), ['t/r.test.sh', 't/h.test.sh', 't/n001.test.sh'], 'r removed, so h may go too');
  assert.equal(plan.remove.length, 150);
  // Bug it catches: Review and apply on switches not in the plan file: it would describe them, and the apply would
  // remove the plan file's files.
  const go = act(w, 'reset-review');
  assert.ok(go.disabled && w.document.getElementById(go.getAttribute('aria-describedby')).textContent.startsWith('Save the plan first'), 'Review before the plan file has the plan');
  // Bug it catches: Review and apply on a plan saved and not committed: the apply reads the committed plan, so the
  // review would show counts the apply does not use.
  next(w, data({ ...REPORT, plan, committed: SAVED, committedId: ID2 })); await settle(); w.posts.splice(0);
  assert.ok(act(w, 'reset-review').disabled && w.document.getElementById(act(w, 'reset-review').getAttribute('aria-describedby')).textContent.startsWith('Commit the plan file'),
    'Review before main has the plan committed');
  // Bug it catches: the reason drew the plan's path as plain text, not as a code span of the Board's text parts.
  assert.equal(w.document.getElementById(act(w, 'reset-review').getAttribute('aria-describedby')).querySelector('code').textContent, '.conveyor/tests-reset.plan.json');
  next(w, data({ ...REPORT, plan, committed: plan, committedId: ID })); await settle(); w.posts.splice(0);
  assert.deepEqual(await sent(w, () => act(w, 'reset-review').click()), [], 'the first press posts nothing');
  assert.ok(view(w).querySelector('.tests-reset-review').textContent.includes('archive/pre-test-reset'), 'the review says what the apply does');
  sw(w, 't/r.test.sh', 'keep').click();
  assert.deepEqual([view(w).querySelector('.tests-reset-review'), act(w, 'reset-apply'), act(w, 'reset-review').disabled], [null, null, true], 'a switch moved after the review');
  sw(w, 't/r.test.sh', 'remove').click();
  // Bug it catches: a new report with another committed plan (main changed it, then reverted it) leaves the first press
  // armed, so the second press applies a plan no review showed; the confirm must stay closed once main has the
  // reviewed plan again, until Review and apply is pressed anew.
  next(w, data({ ...REPORT, plan, committed: plan, committedId: ID2 })); await settle(); w.posts.splice(0);
  assert.deepEqual([view(w).querySelector('.tests-reset-review'), act(w, 'reset-apply')], [null, null], 'a report with another committed plan closes the confirm');
  next(w, data({ ...REPORT, plan, committed: plan, committedId: ID })); await settle(); w.posts.splice(0);
  assert.equal(act(w, 'reset-apply'), null, 'the plan back on main: the confirm stays closed');
  assert.deepEqual(await sent(w, () => act(w, 'reset-review').click()), [], 'the first press again posts nothing');
  // Bug it catches: the apply posted with no id of the plan reviewed, so the engine applied whatever plan main had
  // committed by the press (one reverted after the report, say), not the one the review showed.
  assert.deepEqual(await sent(w, () => act(w, 'reset-apply').click()), [['control', { action: 'tests-reset', args: ['apply', '--plan', ID], repo: 'sample' }]]);
});

// Bug it catches: after the apply the view shows no branch, the wrong count, or not the lines that still name a removed
// file; a refusal shown as a branch made.
test('Suite Reset: the result shows the branch, the files removed and the leftover lines; a refusal its reason', async () => {
  const w = show({ ...REPORT, plan: SAVED, committed: SAVED, committedId: ID });  // a plan saved and committed: Review and apply is off for any other
  await settle();
  w.replies = { control: TA.reply(['conveyor: tests reset apply: made the branch tests-reset: 149 test file(s) removed, the Card Spine kept as it was',
    'Lines of the branch that still name a removed file (2): correct each on the branch', 'docs/a.md:3:run n001.test.sh', 'run.sh:9:. t/n002.test.sh',
    'conveyor: tests reset apply: nothing landed and main is unchanged: land the branch with conveyor.sh land-branch tests-reset'].join('\n')) };
  act(w, 'reset-review').click();
  // A long file list must not push the second click or its answer below the dock.
  for (const name of ['reset-back', 'reset-apply']) assert.ok(act(w, name).closest('.vfy-dock'), name);
  await sent(w, () => act(w, 'reset-apply').click());
  const res = view(w).querySelector('.vfy-dock .tests-reset-result');
  assert.ok(res.querySelector('.chip.chip-ok').textContent.includes('Branch made'), res.innerHTML);
  assert.ok(res.textContent.includes('tests-reset · 149 test files removed'), res.textContent);
  assert.deepEqual(Array.from(res.querySelectorAll('.tests-reset-lines code'), (c) => c.textContent), ['docs/a.md:3:run n001.test.sh', 'run.sh:9:. t/n002.test.sh']);
  const why = 'tests reset apply: the tag archive/pre-test-reset exists: a reset was applied before; nothing changed';
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve(why) } };
  act(w, 'reset-review').click();
  await sent(w, () => act(w, 'reset-apply').click());
  const no = view(w).querySelector('.tests-reset-result .rules-refused');
  assert.ok(no && no.textContent.includes(why), `the refusal: ${view(w).querySelector('.tests-reset-result').textContent}`);
  assert.equal(view(w).querySelector('.tests-reset-result .chip-ok'), null, 'a refusal shows no branch');
});

// Bug it catches: the view drops the replay's results (no count of the missed past bugs, no list), lists a bug with
// no switch for its test file, keeps the count when a missed bug's file is moved to Keep, or says nothing (or no
// command) when no replay was run.
// Bug it catches too: a switch pressed in one place (the tile's list, or one missed bug) is focused after the redraw in
// another place that shows the same file (the first bug that names it), so the keyboard user loses their place.
test('Suite Reset: the missed past bugs of the replay under the tiles, each file with its switch; "No replay yet" with none', async () => {
  const w = show();
  const part = () => view(w).querySelector('.tests-reset-replay');
  assert.ok(part() && part().textContent.startsWith('No replay yet'), `with no replay: ${part() && part().textContent}`);
  assert.equal(part().querySelector('code').textContent, 'conveyor.sh tests reset replay', 'the command, as code');
  const replay = { head: 'h1', plan: 'p1', commits: [
    { sha: 'a1b2c3d4e5f6a7', subject: 'fix: the `n000` path', class: 'missed', failing: [{ file: 't/n000.test.sh', list: 'remove' }] },
    { sha: 'b2', subject: 'fix: r', class: 'caught by the kept set', failing: [{ file: 't/r.test.sh', list: 'keep' }] },
    { sha: 'c3', subject: 'fix: s', class: 'not shown', failing: [] },
    { sha: 'e5', subject: 'fix: two', class: 'missed', failing: [{ file: 't/n000.test.sh', list: 'remove' }, { file: 't/n001.test.sh', list: 'remove' }] },
    { sha: 'f6', subject: 'fix: h', class: 'missed', failing: [{ file: 't/h.test.sh', list: 'remove' }] }] };
  next(w, data({ ...REPORT, replay })); await settle();
  assert.equal(part().previousElementSibling, view(w).querySelector('.tests-reset-tiles'), 'under the tiles');
  assert.equal(part().querySelector('p').textContent, '2 of 5 past bugs would be missed by this plan');
  const bugs = Array.from(part().querySelectorAll('.tests-reset-bug'));
  assert.deepEqual(bugs.map((b) => b.dataset.sha), ['a1b2c3d4e5f6a7', 'e5', 'f6'], 'the bugs the replay missed alone (f6 kept now: h is on Keep)');
  assert.ok(bugs[0].querySelector('.chip-bad') && bugs[0].querySelector('code').textContent === 'a1b2c3d4e5f6', bugs[0].innerHTML);
  assert.ok(!bugs[0].textContent.includes('`') && bugs[0].querySelector('.tests-reset-subject code'), 'the subject\'s backticks as a code span');
  assert.equal(part().querySelector('.tests-reset-files > .tests-reset-bug'), null, 'the five-column file grid must not squeeze a replay group');
  const seg = (sha, f, k) => part().querySelector(`.tests-reset-bug[data-sha="${sha}"] .tests-reset-file[data-file="${f}"] [data-act="reset-${k}"]`);
  assert.deepEqual(['spine', 'keep', 'remove'].map((k) => seg('e5', 't/n000.test.sh', k).getAttribute('aria-pressed')), ['false', 'false', 'true']);
  // n000 kept: a1 and e5 each have a failing file kept, so neither is missed; both stay listed, kept now.
  seg('e5', 't/n000.test.sh', 'keep').click();
  assert.equal(part().querySelector('p').textContent, '0 of 5 past bugs would be missed by this plan', 'n000 moved to Keep');
  assert.equal(part().querySelectorAll('.tests-reset-bug .chip-ok').length, 3, 'a1 and e5 stay listed, kept now, with f6');
  assert.equal(seg('a1b2c3d4e5f6a7', 't/n000.test.sh', 'keep').getAttribute('aria-pressed'), 'true', 'one pick for the file in each place');
  assert.equal(w.document.activeElement, seg('e5', 't/n000.test.sh', 'keep'), 'the focus stays in the bug pressed, not the first bug of the file');
  tile(w, 'never').click();
  const inTile = () => view(w).querySelector('[data-item="reset-tile-files"] .tests-reset-file[data-file="t/n000.test.sh"] [data-act="reset-remove"]');
  inTile().click();
  assert.equal(part().querySelector('p').textContent, '2 of 5 past bugs would be missed by this plan', 'n000 moved back to Remove in the tile list');
  assert.equal(w.document.activeElement, inTile(), 'the focus stays in the tile list, not the replay list');
  // Bug it catches too: h (loaded by r, so Remove is off with its reason) shows in the tile's list and in f6; both rows
  // gave the reason one id, so a disabled Remove was described by the other row's reason.
  const hWhy = Array.from(view(w).querySelectorAll('.tests-reset-file[data-file="t/h.test.sh"] [data-act="reset-remove"]')).map((b) => b.getAttribute('aria-describedby'));
  assert.equal(hWhy.length, 2, 'h in the tile list and in f6');
  assert.equal(new Set(hWhy).size, 2, `one reason id for each row: ${hWhy}`);
  hWhy.forEach((id) => assert.ok(w.document.getElementById(id).closest('.tests-reset-file').contains(view(w).querySelector(`[aria-describedby="${id}"]`)), `${id} in its own row`));
  // Bug it catches too: Keep in a bug row that the pick no longer misses (b2, caught by the replay) took the row off
  // the list, so the focus fell to the page body (no other row of r with the tile closed).
  tile(w, 'release').click();
  sw(w, 't/r.test.sh', 'remove').click();
  tile(w, 'release').click();
  assert.ok(seg('b2', 't/r.test.sh', 'keep'), 'r removed: the bug b2 is missed now and listed');
  seg('b2', 't/r.test.sh', 'keep').click();
  assert.ok(part().querySelector('.tests-reset-bug[data-sha="b2"] .chip-ok'), 'r kept: b2 stays listed, kept now');
  assert.equal(w.document.activeElement, seg('b2', 't/r.test.sh', 'keep'), 'the focus stays on the Keep switch pressed');
  // Bug it catches too: a new replay kept the bugs listed under the older one, so e5, `not shown` now with no failing
  // file, stayed as "Kept now" with no test files until the page reloaded (and b2, kept, too).
  const again = { ...replay, commits: replay.commits.map((c) => (c.sha === 'e5' ? { ...c, class: 'not shown', failing: [] } : c)) };
  next(w, data({ ...REPORT, replay: again })); await settle();
  assert.deepEqual(Array.from(part().querySelectorAll('.tests-reset-bug')).map((b) => b.dataset.sha), ['a1b2c3d4e5f6a7', 'f6'],
    'the new replay lists only its own missed bugs');
});

// Bug it catches: a project with fewer whole runs than the report needs gets tiles and a plan to save, or no reason.
test('Suite Reset: with fewer than 3 whole runs the view shows the reason and no plan', () => {
  const w = show({ ...REPORT, whole: 1 });
  const note = view(w).querySelector('.warn-note');
  assert.ok(note && note.textContent.startsWith('Not enough runs on record to judge the test files: the report needs 3 whole runs'), note && note.textContent);
  assert.deepEqual([view(w).querySelectorAll('.tests-reset-tile').length, act(w, 'reset-save'), act(w, 'reset-review')], [0, null, null]);
});
