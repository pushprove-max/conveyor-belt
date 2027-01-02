// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';

const window = { document: {} };
window.window = window;
for (const file of ['app-shared', 'app']) {
  vm.runInNewContext(readFileSync(new URL('../../dashboard/' + file + '.js', import.meta.url), 'utf8'), window);
}
for (const file of ['app-text', 'app-followups', 'app-split', 'app-worker', 'push-anyway', 'needs-actions', 'units-data']) {
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/' + file + '.js', import.meta.url), 'utf8'), window);
}

test('Pulse counts a blocked push once, excludes it with the Foreman and restores it on a question', () => {
  const repo = 'one', card = 'c20261219T090000-one-0';
  const row = { repo, card, issue: 0, push: true, name: 'Push', fix: { card, state: 'blocked' } };
  const read = () => window.UNITS.read({ board: { data: { repo } }, needs: { data: { cards: { waiting: [], blocked: [row] } } } });
  assert.equal(read().needs[0].actionable, true);
  const since = new Date().toISOString();
  // A hand run needs no prior click. A second browser sees the pending request without local state.
  row.foreman = { ask: false, since, note: 'Checking' };
  assert.equal(read().counts[3], 0);
  delete row.foreman;
  row.pushAskedAt = since;
  assert.equal(read().counts[3], 0);
  assert.match(read().groups[0].has[0].note, /With the Foreman since/);
  row.foreman = { ask: true, since, note: 'Retry?' };
  assert.equal(read().counts[3], 1);
  // Bug it catches (F2 / E3): a repeated click over an unanswered --ask note keeps the row counted until cleared.
  row.foreman.since = '2020-01-01T00:00:00Z';
  row.pushAskedAt = null;
  window.DASH_APP.needActions.sentPush(repo, card);
  assert.equal(read().counts[3], 1);
  delete row.foreman;
  assert.equal(read().counts[3], 0);
  // A tab that missed the reply should not keep its local sending state.
  row.pushAnsweredAt = new Date().toISOString();
  assert.equal(read().counts[3], 1);
});

// Bug it catches: on /pulse, or in the Foreman's group of Needs you, Push anyway on the row of a failed push named that
// push's failed tests while the full suite of Push landed ran.
test('Push anyway on a failed push has the words of the suite under way on /pulse and with the Foreman', () => {
  const repo = 'one', card = 'c20261219T090000-one-0', { pushActions, itemsOf } = window.DASH_APP.needActions;
  const row = { repo, card, issue: 0, push: true, name: 'Push', fix: { card, state: 'blocked' }, failedChecks: ['old.test.sh'], landed: 2, landedAt: 'bbb' };
  const run = (name, failed) => ({ repo: name, unpushed: [{ sha: 'aaa' }, { sha: 'bbb' }], fullTest: { running: { how: 'push', counts: { files: { failed: [failed] } } } } });
  const cards = { waiting: [], blocked: [row], pushRuns: [run('two', 'other.test.sh'), run(repo, 'new.test.sh')] };
  const words = (c) => pushActions(c).find(([id]) => id === 'push-anyway')[4];
  const said = 'push 2 landed commits with no tests. Failed tests: new.test.sh. The tests did not end.';
  assert.equal(words(window.UNITS.read({ board: { data: { repo } }, needs: { data: { cards } } }).needs[0]), said);
  row.foreman = { ask: false, since: new Date().toISOString(), note: 'Checking' };
  assert.equal(words(itemsOf({ cards }).foremanHas[0]), said);
});

test('Worker activity hides patterns, worktree paths and wrappers from all four session streams', () => {
  // Claude, Codex, OpenCode and Antigravity as watch emits them, including shared action names.
  const cases = [
    ['Searching the code for "Depends on"', 'Grep: [Dd]epends on', "command: /bin/bash -lc 'rg \"[Dd]epends on\" docs'", 'grep: \\bDepends.*on|', 'grep_search: [Dd]epends on'],
    ['Searching the code', 'Grep: \\b.*|', 'command: rg ".*"', 'glob: *', 'find_by_name: .*'],
    ['Reading push.sh', 'Read: /srv/work/c20261228T163833-example-9/push.sh', 'command: cat lib/push.sh', 'read: lib/push.sh', 'view_file: lib/push.sh'],
    ['Editing units-data.js', 'Edit: parts/units-data.js', 'file change: parts/units-data.js', 'write: parts/units-data.js', 'replace_file_content: parts/units-data.js'],
    ['Running the test status.test.sh', 'Bash: bash tests/status.test.sh', "command: /bin/bash -lc 'bash tests/status.test.sh'", 'bash: tests/status.test.sh', 'run_command: bash tests/status.test.sh'],
    ['Looking at the changes', 'Bash: git diff', "command: /bin/bash -lc '__cv_out() { git status -suall; }'", 'bash: git status', 'run_command: git diff'],
    ['Looking at the history', 'Bash: git log', 'command: git show HEAD', 'bash: git blame x', 'run_command: git log'],
    ['Reading a web page', 'WebFetch: https://example.com', 'command: curl https://example.com', 'webfetch: https://example.com', 'read_url_content'],
    ['Searching the web', 'WebSearch', 'web search', 'websearch', 'search_web: docs'],
    ['Working with a helper', 'Agent: check', 'collab tool call', 'task: check', 'invoke_subagent'],
    ['Writing its answer', 'writing', 'agent message'],
    ['Running a command check.sh', 'Bash: bash ./check.sh', "command: /bin/bash -lc '__cv_out() { bash /srv/work/check.sh; }'", 'bash: ./check.sh', 'run_command: bash ./check.sh'],
  ];
  for (const [expected, ...actions] of cases) {
    for (const action of actions) assert.equal(window.DASH_WORKER.words(action), expected, action);
  }
});

test('Hidden tests and pre-push hooks appeared as a command called running', () => {
  for (const action of ['running hidden test 1 of 3', "running the issue's hidden test files",
    "running main's pre-push hook on the card's change", "running main's pre-push hook on main at abc123"]) {
    assert.equal(window.DASH_WORKER.words(action), action);
  }
});

test('Worker activity keeps engine messages and does not mistake pipes, redirects or option values for operands', () => {
  const { words } = window.DASH_WORKER;
  for (const action of ['the judge reads the findings', "the judge's input is written (git)", 'the fast resolver merges the conflicts']) {
    assert.equal(words(action), action);
  }
  for (const suffix of [' | head -20', ' 2>/dev/null', '>output', '\ncat b.txt']) {
    assert.equal(words('Bash: cat lib/push.sh' + suffix), 'Reading push.sh');
  }
  assert.equal(words('Bash: grep -A 5 foo x.js'), 'Searching the code for "foo"');
  assert.equal(words('command: rg -g "*.js" "foo|bar" src'), 'Searching the code for "foo bar"');
});

test('Worker activity does not join relative path segments or shorten URLs in reasons', () => {
  const action = 'waiting for main to change: conveyor/tests/push.test.sh: one fail on main at 0123456789ab too';
  assert.equal(window.DASH_WORKER.words(action), action);
  const reason = 'Push rejected by https://example.com/org/repo';
  assert.equal(window.DASH_WORKER.description({ step: 'push', reason }), reason);
  assert.equal(window.DASH_WORKER.words('waiting for /tmp/tests/push.test.sh'), 'waiting for push.test.sh');
});

test('Worker activity shows Starting instead of repeating the round after failed tests or a rebuild', () => {
  const building = [
    ['fix', 2, 'fix after failed tests'],
    ['tests', 3, 'tests again'],
    ['tests', 3, 'tests after the rebuild'],
    ['review', 1, 'review 2 after the test fix'],
    ['review', 1, 'review 3 after the rebuild'],
  ].map(([step, at, label]) => ({ step, track: { at, label } }));
  const rows = window.UNITS.read({ board: { data: { repo: 'one', building } } }).belt;
  assert.equal(rows.length, building.length);
  assert.equal(rows[0].activityStep, 'Fix');
  for (const row of rows) assert.equal(row.command, 'Starting');
});

test('Worker activity drops the fix at review and times the action separately from silence', () => {
  const c = { step: 'fix', track: { at: 2, label: 'fix after review 1' }, live: { step: 'fix', action: 'Grep: [Dd]epends on' } };
  const read = () => window.UNITS.read({ board: { data: { repo: 'one', building: [c] } } }).belt[0];
  const { clock } = window.DASH_WORKER;
  const fix = read();
  assert.equal(fix.activityStep + ' · ' + fix.command, 'Fix 1 · Searching the code for "Depends on"');
  Object.assign(c, { step: 'review', review: 2, track: { at: 1 } });
  const review = read();
  assert.equal(review.activityStep + ' · ' + review.command, 'Review 2 · Starting');
  assert.equal(review.live, null);
  Object.assign(c, { step: 'landing', track: { at: 4, label: 'waiting for the landing turn' } });
  assert.equal(read().command, 'Waiting for its turn to land');
  Object.assign(c, { step: 'push', track: { at: 5, label: 'push failed; it is tried again', reason: 'Push rejected' } });
  assert.equal(read().command, 'Push rejected');
  c.track = { label: 'waiting for your decision' };
  assert.equal(read().command, 'waiting for your decision');
  assert.equal(clock(240000, 300000, 360000).text, '2 min');
  assert.equal(clock(0, 0, 300000).warn, false);
  assert.equal(clock(0, 0, 360000).text, 'no output for 6 min');
});

test('Pulse distinguishes split parts without numbering unrelated cards or invalid positions', () => {
  const { id } = window.UNITS;
  const name = 'Split part of #3409', part = { n: 2, of: 4 };
  assert.equal(id({ issue: 0, name, part }), 'Split part of #3409 (2 of 4)');
  assert.equal(id({ issue: 7, name, part }), '#7');
  assert.equal(id({ name: 'Split part of #0', part }), 'Split part of #0');
  for (const bad of [undefined, { n: 0, of: 4 }, { n: 5, of: 4 }, { n: 1.5, of: 4 }, { n: 2, of: '4' }]) {
    assert.equal(id({ name, part: bad }), name);
  }
});

test('a same-file wait names the card that lands first without claiming a landing turn', () => {
  const building = [{ step: 'waiting', waitsOn: { issue: 8 } }];
  const { belt } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.equal(belt[0].command, '#8 lands first (same files)');
});

test('card ages use Board units and missing times do not show NaN', () => {
  const building = [{ pickedAt: new Date(Date.now() - 300000).toISOString() }, {}];
  const { belt } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.deepEqual(Array.from(belt, c => c.age), ['5 min', '—']);
});

test('Pulse shows lint and its slot wait instead of just Test getting ready', () => {
  const track = { at: 3, steps: [] };
  track.steps[3] = { name: 'Test', state: 'now', ready: true };
  const action = 'waiting for a test slot (1 of 1 in use)';
  const building = [{ step: 'lint', track, live: { action } }];
  const { belt: [card] } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.equal(card.stepText, 'Lint · step 4 of 6');
  assert.equal(card.command, action);
});

test('new cards without tracks must not show undefined step numbers during lint or fit', () => {
  const building = [{ step: 'lint' }, { step: 'fit' }];
  const { belt } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.deepEqual(Array.from(belt, c => c.stepPrefix), ['Lint · step 1 of 6', 'Fit · step 4 of 6']);
});

test('Pulse names the fit check while the Test step is getting ready', () => {
  const track = { at: 3, steps: [] };
  track.steps[3] = { name: 'Test', state: 'now', ready: true };
  const building = [{ step: 'fit', track }];
  const { belt: [card] } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.equal(card.stepText, 'Fit · step 4 of 6');
  assert.equal(card.activityStep, 'Fit');
});

test('Pulse must not start the Test clock or show counts while getting ready', () => {
  const track = { at: 3, steps: [], since: '2026-12-01T10:00:00Z' };
  track.steps[3] = { name: 'Test', state: 'now', ready: true };
  const building = [{ track, stepAt: track.since, tests: { done: 2, of: 7 } }];
  const { belt: [card] } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.equal(card.stepText, 'Test: getting ready · step 4 of 6');
  assert.equal(card.command, 'Test: getting ready');
  assert.equal(card.since, null);
  assert.ok(!card.progress);
});

test('without a track, engine step names light the current bar and only prove Build and reviewed Review done', () => {
  const building = ['brief', 'review', 'tests', 'waiting', 'landing', 'issue', 'unknown'].map(step => ({ step }));
  building[2].tests = { done: 2, of: 7 };
  const { belt } = window.UNITS.read({ board: { data: { repo: 'one', building } } });
  assert.deepEqual(Array.from(belt, c => c.bars.findIndex(b => b.state === 'now')), [0, 1, 3, 4, 4, 5, -1]);
  assert.equal(belt[1].bars[0].state, 'done');
  assert.deepEqual(Array.from(belt[2].bars, b => b.state), ['done', 'todo', 'todo', 'now', 'todo', 'todo']);
  assert.match(belt[2].stepText, /^Test · step 4 of 6/);
  assert.equal(belt[2].progress.done, 2);
});

test('a listening waiter cannot hide a down watcher, but a starting watcher is healthy', () => {
  const watcher = { name: 'belt', state: 'down' };
  const foremen = [{ held: true, waiter: { running: true, state: 'listening' }, watchers: [watcher] }];
  const panels = { board: { data: { repo: 'one' } }, machine: { data: { foremen } } };
  const why = () => window.UNITS.read(panels).foremen[0].why;
  assert.equal(why(), 'belt watcher down');
  watcher.state = 'starting';
  assert.equal(why(), '');
});

test('Stop excludes cards kept running and stale or summary-only blocks cannot send another retry', () => {
  const repo = 'sample', card = 'saved';
  const panels = {
    board: { data: { repo, building: [{ card, stays: true }] } },
    belt: { data: { cards: [{ repo, card }, { repo, card: 'active' }] } },
    machine: { data: { projects: [{ repo, needs: [{ issue: 1 }] }] } },
    needs: { data: { cards: { blocked: [{ repo, card, issue: 2 }, { repo, issue: 3 }] }, retried: [{ repo, card }] } },
  };
  const view = window.UNITS.read(panels);
  assert.equal(view.groups[0].requeue, 1);
  assert.deepEqual(Array.from(view.needs.filter(c => c.actionable), c => c.issue), [3]);
});

test('a merged or malformed landing PR must not offer a merge', () => {
  const merge = landingPr => window.UNITS.read({ board: { data: { repo: 'one', landingPr } } }).mergePr;
  assert.equal(merge({ number: 12, merged: true }), null);
  assert.equal(merge({ number: '12' }), null);
  assert.equal(merge({ number: 12 }), 12);
});

test('a missing project cannot steer the primary record and a live push cannot start twice', () => {
  const data = { repo: 'one', control: { mode: 'pause' }, unpushed: [{}], pushing: {}, queue: null };
  const panels = { board: { data } };
  const read = (project) => window.UNITS.read(panels, project);
  assert.equal(read('two'), null);
  assert.equal(read().action, 'resume');
  assert.equal(read().counts[1], undefined, 'unknown queue should not read as empty');
  assert.equal(read().canPush, false);
  data.pushing.stale = true;
  assert.equal(read().canPush, true);
  data.fullTest = { command: true, running: { sha: 'abc' } };
  assert.equal(read().canPush, false, 'Push now must not interrupt a full test run');
  data.fullTest.running = null;
  assert.equal(read().canPush, true);
  data.unpushed = [];
  assert.equal(read().canPush, false);
});

test('Pulse shows no Push failed on a retry and leaves later landings out of the running push', () => {
  const repo = 'one';
  const cards = ['now', 'todo'].map((state, i) => ({ repo, card: 'c' + i, pushed: false,
    track: { steps: [...Array(5), { state }] } }));
  const board = { repo, unpushed: cards, pushing: { sha: 'abc', cards: [cards[0]] } };
  const view = window.UNITS.read({ board: { data: board }, landed: { data: { cards } } });
  assert.deepEqual(Array.from(view.landed, c => c.push), ['in this push', 'waits for push']);
  assert.equal(view.groups[0].push.waiting[0].card, 'c1');
});

test('Pulse and Live Floor never split five landings by one stale track or carry a later landing', () => {
  const cards = Array.from({ length: 5 }, (_, i) => ({ repo: 'one', card: 'c' + i, pushed: false,
    track: { steps: [...Array(5), { state: i ? 'todo' : 'now' }] } }));
  const pushing = { stage: 'worktree', cards: cards.slice() };
  const data = { repo: 'one', unpushed: cards, landed: cards, pushing };
  const both = () => [window.UNITS.read({ board: { data }, landed: { data: { cards } } }).groups[0].push,
    window.UNITS.beltRows({ cards: [], pushes: [data] })[0].batchPush.push];
  for (const p of both()) {
    assert.equal(p.head, '5 landings in one push');
    assert.deepEqual([p.current.length, p.waiting.length], [5, 0]);
  }
  delete pushing.cards;
  for (const p of both()) {
    assert.equal(p.head, '5 landings');
    assert.deepEqual([p.current.length, p.waiting.length], [0, 0]);
  }
  pushing.cards = cards.slice();
  cards.push({ repo: 'one', card: 'late', pushed: false });
  pushing.stage = 'checking';
  pushing.files = { checked: 120, total: 379 };
  for (const p of both()) {
    assert.deepEqual(Array.from(p.waiting, c => c.card), ['late']);
    assert.deepEqual([p.bar.done, p.bar.chosen], [120, 379]);
  }
  pushing.stage = 'tests';
  pushing.files = { done: ['a'], chosen: ['a', 'b'], failed: ['a'], skipped: 1 };
  for (const p of both()) {
    assert.equal(p.text, '1 of 2 test files · 1 to check again · 1 skipped, passed before');
    assert.deepEqual([p.bar.done, p.bar.chosen], [1, 2]);
  }
  pushing.files.resume = 'after the failed push of abc123456: 2 files that failed and 1 linked to 2 landings since';
  for (const p of both()) assert.ok(p.text.endsWith(pushing.files.resume));
});

test('a long retry only warns on a lost heartbeat or a gone process, never on a lost Board connection', () => {
  const { pushAge, pushProgress } = window.UNITS;
  const now = Date.now(), before = seconds => new Date(now - seconds * 1000).toISOString();
  const files = { chosen: ['a', 'b', 'c'], done: ['a', 'b'], failed: ['b'], now: 'c', started: before(600) };
  const retry = pushProgress({ stage: 'retry', files });
  assert.equal(retry.text, 'Running 3 failed files again, each alone: 2 done · 1 passed · 1 failed again');
  assert.equal(window.UNITS.formatAge(retry.fileStarted), '10 min');
  assert.equal(pushAge(before(60)), '');
  assert.equal(pushAge(before(61)), 'No sign from the push for 1 min');
  assert.equal(pushAge(before(180), false, true), '');
  assert.match(pushAge(before(1), true), /No sign from the push.*gone/);
});

// Bug it catches: a search showed the files done (0 of 1) and the time of the whole push, as if one test had hung.
test('a search shows the run, its commit and its time, and the first line the time of the search', () => {
  const pushing = { stage: 'search', since: '2026-12-31T12:32:55Z', started: '2026-12-31T12:10:00Z', sha: '42501dea4', cards: [],
    files: { chosen: ['a'], done: [], failed: ['a'], now: 'a', started: '2026-12-31T12:49:00Z', run: 2, of: 6, commit: 'fb77d53dc0123456' } };
  const read = () => window.UNITS.beltRows({ cards: [], pushes: [{ repo: 'one', unpushed: [], pushing }] })[0].batchPush.push;
  let p = read();
  assert.equal(p.text, 'Looking for the landing that broke 1 file: run 2 of at most 6, at fb77d53dc');
  assert.deepEqual([p.bar.done, p.bar.chosen, p.at, p.fileStarted], [1, 6, pushing.since, pushing.files.started]);
  pushing.stale = true;
  p = read();
  assert.deepEqual([p.tag, p.bar, p.at], ['Push stopped', null, pushing.started]);
});

// Bug it catches: between the searches of two files, the bar went back to files (1 of 2) from the runs done.
test('a search between two files counts the runs done, not the files', () => {
  const files = { chosen: ['a', 'b'], done: ['a'], failed: ['a', 'b'], run: 3, of: 8 };
  for (const now of [undefined, 'b']) {
    const p = window.UNITS.pushProgress({ stage: 'search', files: { ...files, now } });
    assert.equal(p.text, 'Looking for the landing that broke 2 files: 3 of at most 8 runs done');
    assert.deepEqual([p.bar.done, p.bar.chosen], [3, 8]);
  }
});

// Bug it catches: while the next run of a search waited for a landing to end, the Now line named its file as running.
test('a search with no run under way shows no Now file, before its first run and after it', () => {
  for (const [counts, said] of [[{}, '0 of 1'], [{ run: 1, of: 2 }, '1 of at most 2 runs done']]) {
    const p = window.UNITS.pushProgress({ stage: 'search', files: { chosen: ['a'], done: [], failed: ['a'], now: 'a', ...counts } });
    assert.equal(p.text, 'Looking for the landing that broke 1 file: ' + said);
    assert.equal(p.file, null);
  }
});

test('Pulse uses current push membership over stale tracks and never calls unreadable progress idle', () => {
  const repo = 'one';
  const cards = ['todo', 'now'].map((state, i) => ({ repo, card: 'c' + i, pushed: false,
    track: { steps: [...Array(5), { state }] } }));
  const data = { repo, unpushed: cards, pushing: { cards: [cards[0]], stage: 'tests' } };
  const read = () => window.UNITS.read({ board: { data }, landed: { data: { cards } } });
  const { current, waiting } = read().groups[0].push;
  assert.deepEqual([current[0].card, waiting[0].card], ['c0', 'c1']);
  data.pushing = { unknown: 'Cannot read push records' };
  assert.equal(read().groups[0].push.text, data.pushing.unknown);
  assert.equal(read().canPush, false);
});

test('Pulse and Live Floor keep picked titles when a landed row is missing or untitled', () => {
  const repo = 'one', name = 'Split part of #1';
  const unpushed = [{ card: 'part', issue: 0, name, title: 'Update the Board' },
    { card: 'a', title: 'Picked' }, { card: 'b', title: 'Old' }];
  const landed = [{ repo, card: 'a', title: '' }, { repo, card: 'b', title: 'Landed' }];
  for (const state of ['waiting', 'pushing', 'pushError']) {
    const data = { repo, unpushed, landed };
    if (state !== 'waiting') data[state] = { cards: [unpushed[0]], stage: 'tests' };
    const pulse = window.UNITS.read({ board: { data }, health: { data: { records: [data] } } }).groups[0].push;
    const floor = window.UNITS.beltRows({ cards: [], pushes: [data] })[0].batchPush.push;
    for (const push of [pulse, floor]) {
      const part = (state === 'waiting' ? push.waiting : push.current).at(-1);
      assert.equal(part.name, name);
      assert.equal(part.title, 'Update the Board');
      assert.deepEqual(Array.from(push.waiting.slice(0, 2), c => c.title), ['Landed', 'Picked']);
    }
  }
});

test('Pulse dates a failed push from failure even when the start was earlier or unrecorded', () => {
  const repo = 'one', pushError = { time: '2026-01-01T00:39:00Z' };
  const board = { data: { repo, unpushed: [{ card: 'c1' }] } };
  const health = { data: { records: [{ repo, pushError }] } };
  const push = () => window.UNITS.read({ board, health }).groups[0].push;
  assert.equal(push().at, pushError.time);
  pushError.started = '2026-01-01T00:00:00Z';
  assert.equal(push().at, pushError.time);
});

test('a push fix in lint or fit must not be called Build or Test', () => {
  const repo = 'one', fix = { step: 'lint' };
  const health = { data: { records: [{ repo, pushError: { kind: 'check', fix } }] } };
  const board = { data: { repo, unpushed: [{ card: 'c1' }] } };
  const label = () => window.UNITS.read({ board, health }).groups[0].push.facts[1][1];
  assert.equal(label(), 'in Lint');
  fix.step = 'fit';
  assert.equal(label(), 'in Fit');
});

test('Pulse keeps later landings out of a failed push and clears its failure on retry', () => {
  const repo = 'one';
  const cards = Array.from({ length: 7 }, (_, i) => ({ repo, card: 'c' + i, pushed: false, usd: 2,
    track: { steps: [...Array(5), { state: i < 4 ? 'failed' : 'todo' }] } }));
  const board = { repo, unpushed: cards };
  const pushError = { kind: 'check', sha: 'abc1234def', failedChecks: ['first.test', 'other.test'], fix: { state: 'build', since: new Date(Date.now() - 240000).toISOString() } };
  const health = { data: { records: [{ repo, pushError }] } };
  const read = () => window.UNITS.read({ board: { data: board }, landed: { data: { cards } }, health });
  const view = read(), push = view.groups[0].push;
  assert.equal(view.pushCount, 7);
  assert.equal(push.tag, 'Push failed');
  assert.equal(push.text, '2 test files failed');
  assert.deepEqual([push.current.length, push.waiting.length], [4, 3]);
  assert.deepEqual(Array.from(push.facts, f => f[1]), ['first.test', 'other.test', 'in Build · 4 min', 'The push runs again when the fix lands']);
  // Raw stage names lost the step time in Test and Land.
  for (const [state, step, label] of [['test', 'tests', 'Test'], ['land', 'landing', 'Land']]) {
    Object.assign(pushError.fix, { state, step });
    assert.equal(read().groups[0].push.facts[2][1], 'in ' + label + ' · 4 min');
  }
  assert.ok(view.landed.every(c => c.push !== 'Push failed' && c.usd === 2));
  assert.equal(window.UNITS.panelImpact('health', 'board', null, health), 'body');
  board.pushing = { stage: 'tests', files: { chosen: ['first.test'] } };
  assert.equal(read().groups[0].push.text, '');
});

test('Pulse keeps a failed manual batch together despite pending tracks and never promises an automatic retry', () => {
  const repo = 'one';
  const cards = Array.from({ length: 7 }, (_, i) => ({ repo, card: 'c' + i, pushed: false,
    track: { steps: [...Array(5), { state: 'todo' }] } }));
  const board = { repo, control: { rules: { push: false } }, unpushed: cards };
  const pushError = { cards: cards.slice(0, 4), kind: 'check', failedChecks: ['batch lint'] };
  const health = { data: { records: [{ repo, pushError }] } };
  const read = () => window.UNITS.read({ board: { data: board }, landed: { data: { cards } }, health });
  const view = read(), push = view.groups[0].push;
  assert.equal(window.UNITS.panelImpact('health', 'landed', null, health), 'body');
  assert.deepEqual([push.current.length, push.waiting.length], [4, 3]);
  assert.ok(view.landed.every(c => c.push === (pushError.cards.some(x => x.card === c.card) ? 'in this push' : 'waits for push')));
  assert.equal(push.text, '1 check failed');
  assert.equal(push.facts[2][1], 'Use Push now when the fix lands');
  pushError.failedChecks = ['first.test'];
  assert.equal(read().groups[0].push.text, '1 test file failed');
  delete pushError.failedChecks;
  for (const kind of ['transport', 'timeout']) {
    pushError.kind = kind;
    assert.equal(read().groups[0].push.facts[2][1], 'Use Push now');
  }
});

test('Pulse and Live Floor cannot report an idle push while the merge waits', () => {
  const url = 'https://example.com/pull/42', control = {};
  const board = { repo: 'one', control, unpushed: [], pushLast: { ok: true }, packLandAs: 'pr',
    landingPr: { number: 42, url, cards: 2 }, packPrMerge: 'idle' };
  const pulse = () => window.UNITS.read({ board: { data: board } });
  const floor = () => window.UNITS.beltRows({ cards: [], pushes: [board] })[0]?.batchPush.push;
  for (const [rule, suffix] of [[null, ' · Idle'], ['release', ' · Release'], ['button', '']]) {
    control.prMerge = rule;
    assert.equal(pulse().mergePr, 42);
    for (const push of [pulse().groups[0].push, floor()]) {
      assert.equal(push.head, '1 pull request waits' + suffix);
      assert.equal(push.tag, 'Waits for merge');
      assert.equal(push.tone, 'warn');
      assert.equal(push.url, url);
      assert.equal(push.text, '#42, 2 cards');
    }
  }
  board.landingPr = null;
  board.landingMerged = { number: 42, merged: '2026-12-28T12:00:00Z' };
  assert.equal(pulse().mergePr, null);
  for (const push of [pulse().groups[0].push, floor()]) {
    assert.equal(push.tag, 'Merged');
    assert.equal(push.at, board.landingMerged.merged);
  }
  control.landAs = 'main';
  assert.equal(pulse().groups[0].push.tag, 'Pushed');
  assert.equal(floor(), undefined);
});

// Bug it catches (#4788): a waiting, running or failed push hid the open pull request and its card count.
test('Pulse and Live Floor keep the pull request that waits for its merge beside each push state', () => {
  const url = 'https://example.com/pull/4701', one = [{ card: 'c1', title: 'One' }];
  const states = [
    ['Waiting', { unpushed: one }],
    ['Testing', { unpushed: one, pushing: { cards: one, stage: 'tests', files: { chosen: ['a'], done: [], failed: [] } } }],
    ['Push stopped', { unpushed: one, pushing: { cards: one, stage: 'tests', stale: true } }],
    ['Push failed', { unpushed: one, pushError: { cards: one, kind: 'check' } }],
  ];
  for (const [tag, state] of states) {
    const board = { repo: 'one', control: {}, packLandAs: 'pr', packPrMerge: 'idle', landed: [],
      landingPr: { number: 4701, url, cards: 58 }, ...state };
    const both = () => [window.UNITS.read({ board: { data: board }, health: { data: { records: [board] } } }).groups[0].push,
      window.UNITS.beltRows({ cards: [], pushes: [board] })[0]?.batchPush.push];
    for (const push of both()) {
      assert.equal(push?.tag, tag);
      assert.deepEqual({ ...push.merge }, { text: '#4701, 58 cards', url, auto: 'Idle' }, tag);
    }
    board.landingPr.cards = null;
    for (const push of both()) assert.equal(push.merge.text, '#4701, not known cards');
    board.control.landAs = 'main';
    for (const push of both()) assert.equal(push?.merge ?? null, null, tag + ' straight to main');
    board.control.landAs = 'pr';
    board.landingPr = null;
    for (const push of both()) assert.equal(push?.merge ?? null, null, tag + ' with no pull request');
  }
  const idle = { repo: 'one', unpushed: [], packLandAs: 'pr', landingPr: { number: 4701, url, cards: 58 } };
  const push = window.UNITS.read({ board: { data: idle } }).groups[0].push;
  assert.equal(push.tag, 'Waits for merge');
  assert.equal(push.merge, null, 'the idle state already shows the pull request: no second row');
});

test('Pulse never dates a successful push from a refusal or failure', () => {
  const pushLast = { started: false, ok: false, sha: null, time: '2026-01-01T00:00:00Z' };
  const board = { repo: 'one', unpushed: [], pushLast };
  for (const [started, ok] of [[false, false], [true, false], [false, true]]) {
    Object.assign(pushLast, { started, ok });
    const push = window.UNITS.read({ board: { data: board } }).groups[0].push;
    assert.notEqual(push.tag, 'Pushed');
    assert.equal(push.at, undefined);
  }
});

test('Pulse uses the waiting project’s count or UTC rule and keeps unknown counts distinct from zero', () => {
  const rules = { pushbatch: true, pushbatchwhen: 5 };
  const two = { repo: 'two', control: { rules }, unpushed: Array.from({ length: 4 }, (_, i) => ({ card: 'c' + i })) };
  const board = { repo: 'one', unpushed: [], others: { two } };
  const read = () => window.UNITS.read({ board: { data: board } });
  const push = read().groups[1].push;
  assert.equal(push.text, '4 landings wait for the next push');
  assert.equal(push.facts[0][1], 'At 5 landings, or when the belt is empty');
  rules.pushbatchwhen = '16:30';
  assert.equal(read().groups[1].push.facts[0][1], 'At 16:30 UTC, or when the belt is empty');
  delete two.unpushed;
  assert.equal(read().pushCount, 'not known');
});

test('the compact list excludes Foreman-owned blocks, forced waits and split parents from owner and landing totals', () => {
  const repo = 'one';
  const board = { repo, waits: [{ issue: 9, forced: true }, { issue: 8, waitsFor: [7] }],
    queue: Array.from({ length: 7 }, (_, i) => ({ issue: i + 1 })),
    blocked: [{ card: 'owned', foreman: { note: 'Checking' } }, { card: 'ask', foreman: { note: 'Confirm', ask: true } }],
    cards: [{ card: 'held', cardKind: 'followup', held: true }, { card: 'other', cardKind: 'slice' }] };
  const cards = [{ repo, step: 'closed', split: { result: 'split' } },
    { repo, card: 'new', rounds: [{ round: 1, verdict: 'NO-GO' }, { round: 2, verdict: 'GO' }] }];
  const view = window.UNITS.read({ board: { data: board }, landed: { data: { cards } } });
  const [g] = view.groups;
  assert.equal(g.has[0].card, 'owned');
  assert.equal(view.needs.length, 1);
  assert.equal(view.needs[0].card, 'ask');
  assert.equal(g.waits.length, 1);
  assert.equal(g.waits[0].issue, 8);
  assert.equal(g.ready.length, 5);
  assert.equal(g.ready.at(-1).issue, 5);
  assert.equal(g.follow.held, 1);
  assert.equal(g.follow.next, 0);
  assert.equal(view.total, 1);
  assert.equal(view.landed[0].verdict, 'GO r2');
});

// Bug it catches (units.js:149): failed or malformed GET /part replies were silently turned into null with no error
// reason or fault entry, hiding missing project parts on Pulse.
test('partReply rejects malformed or error /part payloads and read exposes filtered part faults', () => {
  const { partReply, read } = window.UNITS;
  assert.equal(partReply({ panels: { tests: { error: null, data: { repo: 'widgetshop', testMap: {} } } } }, 'tests', 'widgetshop').data.repo, 'widgetshop');
  assert.match(partReply(null, 'tests', 'widgetshop').error, /no parts/i);
  assert.match(partReply({ panels: [] }, 'tests', 'widgetshop').error, /no parts/i);
  assert.match(partReply({ panels: {} }, 'tests', 'widgetshop').error, /no tests part/i);
  assert.equal(partReply({ panels: { tests: { error: 'data.js has no tests part', data: null } } }, 'tests', 'widgetshop').error, 'data.js has no tests part');
  assert.match(partReply({ panels: { tests: { error: null, data: [] } } }, 'tests', 'widgetshop').error, /no tests data/i);
  assert.match(partReply({ panels: { tests: { error: null, data: { repo: 'sample' } } } }, 'tests', 'widgetshop').error, /another project/i);

  const panels = {
    board: { data: { repo: 'sample', others: { widgetshop: { repo: 'widgetshop' } } } },
  };
  assert.deepEqual(Array.from(read(panels).faults), []);
  const failed = new Map([
    ['tests widgetshop', { id: 'tests', repo: 'widgetshop', why: 'the Board holds no project widgetshop' }],
    ['board widgetshop', { id: 'board', repo: 'widgetshop', why: '' }],
  ]);
  const all = read(panels, null, failed);
  assert.deepEqual(Array.from(all.faults, (f) => [f.id, f.repo, f.label, f.why]), [
    ['tests', 'widgetshop', 'Tests', 'the Board holds no project widgetshop'],
    ['board', 'widgetshop', 'Board', 'Could not read part'],
  ]);
  assert.equal(all.groups.find((g) => g.repo === 'widgetshop').testsFault, 'the Board holds no project widgetshop');
  assert.equal(all.groups.find((g) => g.repo === 'sample').testsFault, '');
  assert.deepEqual(Array.from(read(panels, 'sample', failed).faults), []);
});

// Bug it catches (#3626): units.js ran full <main> redraws on unrelated panels (rules, cost, declined, bench, belt3d)
// and on off-tab Pulse panels instead of ignoring non-Pulse panels and limiting off-tab panels to chrome/drawer updates.
test('panelImpact classifies Pulse panels per active tab and ignores non-Pulse panels', () => {
  const { panelImpact } = window.UNITS;
  const tabs = ['board', 'actions', 'belt', 'needs', 'landed'];
  for (const id of ['rules', 'cost', 'declined', 'bench', 'belt3d', '', null, 'unknown']) {
    for (const tab of tabs) assert.equal(panelImpact(id, tab), 'ignore', `${String(id)} on ${tab}`);
  }
  for (const id of ['board', 'machine']) {
    for (const tab of tabs) assert.equal(panelImpact(id, tab), 'body', `${id} on ${tab}`);
  }
  for (const id of ['metrics', 'health', 'tests']) {
    for (const tab of tabs) assert.equal(panelImpact(id, tab), 'chrome', `${id} on ${tab}`);
  }
  assert.deepEqual(tabs.map((t) => panelImpact('lanes', t)), ['body', 'chrome', 'chrome', 'chrome', 'chrome']);
  assert.deepEqual(tabs.map((t) => panelImpact('release', t)), ['body', 'body', 'chrome', 'chrome', 'chrome']);
  assert.deepEqual(tabs.map((t) => panelImpact('belt', t)), ['body', 'body', 'body', 'chrome', 'chrome']);
  assert.deepEqual(tabs.map((t) => panelImpact('needs', t)), ['body', 'body', 'chrome', 'body', 'chrome']);
  assert.deepEqual(tabs.map((t) => panelImpact('landed', t)), ['body', 'chrome', 'chrome', 'chrome', 'body']);
  assert.equal(panelImpact('metrics', 'other'), 'body');
});

// Bug it catches (#3626 E1): units-board.js copied the age formula and 10-minute step warning limit instead of using
// shared rules from units-data.js, so ticked cells could disagree with initial read() ages and warning classes.
test('formatAge and stepWarn share units-data.js age and step-warning rules', () => {
  const { formatAge, stepWarn, read } = window.UNITS;
  const now = Date.now();
  const fiveMinAgo = new Date(now - 300000).toISOString();
  const underWarn = new Date(now - 590000).toISOString();
  const overWarn = new Date(now - 605000).toISOString();
  const twoHoursLeft = new Date(now + 7205000).toISOString();
  assert.equal(formatAge(fiveMinAgo), '5 min');
  assert.equal(formatAge(fiveMinAgo, { offset: 120, suffix: ' ago' }), '7 min ago');
  assert.equal(formatAge(twoHoursLeft, { mode: 'left' }), '2 h 00 min');
  assert.equal(formatAge('not-a-date'), '—');
  assert.equal(formatAge(undefined, { mode: 'left' }), '—');
  assert.equal(stepWarn(underWarn), false);
  assert.equal(stepWarn(overWarn), true);
  assert.equal(stepWarn(undefined), false);
  const { belt } = read({ board: { data: { repo: 'one', building: [{ stepAt: underWarn }, { stepAt: overWarn }] } } });
  assert.deepEqual(Array.from(belt, c => c.warning), [stepWarn(underWarn), stepWarn(overWarn)]);
});

// Bug it catches (#3627): extracting parts/needs-actions.js from panels/needs.js must keep fix eligibility,
// split-part detection (isPart), Retry fresh gating (hasFresh), and card/issue targeting identical for Board and Pulse.
test('parts/needs-actions.js exports FIXES, fixOf, target, isPart, and hasFresh with edge-case guards', () => {
  const { FIXES, fixOf, target, isPart, hasFresh } = window.DASH_APP.needActions;
  assert.ok(Array.isArray(FIXES) && FIXES.length >= 1);
  const fixReason = 'worktree: the kept patch of card c1-42 could not be taken out of the worktree';
  assert.deepEqual(Array.from(fixOf({ issue: 42, reason: fixReason })?.[1] ?? []), ['--fresh']);
  assert.equal(fixOf({ issue: 42, reason: 'review 2 was NO-GO' }), null);
  assert.equal(fixOf({ issue: 0, reason: fixReason }), null);
  assert.equal(fixOf({ issue: 42, reason: null }), null);
  assert.equal(target({ issue: 42, card: 'c1-42' }), '42');
  assert.equal(target({ issue: 0, card: 'c1-part' }), 'c1-part');
  assert.equal(target({ issue: 0, card: '' }), '0');
  assert.equal(isPart({ issue: 0, name: 'Split part of #99' }), true);
  assert.equal(isPart({ issue: 99, name: 'Split part of #99' }), false);
  assert.equal(isPart({ issue: 0, name: 'Main is red (abc1234)' }), false);
  assert.equal(hasFresh({ issue: 0, name: 'Split part of #99', waitsOn: null }), true);
  assert.equal(hasFresh({ issue: 0, name: 'Split part of #99', waitsOn: { card: 'c1-sib' } }), false);
  assert.equal(hasFresh({ issue: 0, name: 'Split part of #99' }), false);
});

// Bug it catches (#3954): an old snapshot or record can still carry the long `no live benefit: ...` paragraph as a rule.
test('ruleName and Pulse pick shorten legacy no live benefit rule strings and leave other rules unchanged', () => {
  const { ruleName } = window.DASH_APP.text;
  const old = 'no live benefit: a "Benefit:" or "Guards:" line says "Not measured"';
  assert.equal(ruleName(old), 'no live benefit');
  assert.equal(ruleName('no live benefit:'), 'no live benefit');
  assert.equal(ruleName('no live benefit'), 'no live benefit');
  assert.equal(ruleName('other rule: detail'), 'other rule: detail');
  assert.equal(ruleName(''), '');
  assert.equal(ruleName(null), null);
  const { groups } = window.UNITS.read({ board: { data: { repo: 'one', skipped: [{ issue: 1, rule: old }, { issue: 2, rule: 'no live benefit' }] } } });
  assert.equal(groups[0].held, '2 no live benefit');
});

// Bug it catches (#4617): a row at the test step with no track guessed every earlier step was done, marking Review and
// Fix green during a card's first test before either ran, including across a build -> tests (no track) -> tests update.
test('Pulse leaves Review and Fix to do during a first test without a track, marks Review done when reviewed, and keeps prior finished steps', () => {
  const names = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
  const mkTrack = (at, states) => ({ at, steps: names.map((name, i) => ({ name, state: states[i] })) });
  const barStates = (building) => Array.from(window.UNITS.read({ board: { data: { repo: 'one', building } } }).belt, c => Array.from(c.bars, b => b.state));

  assert.deepEqual(barStates([
    { card: 'c1', step: 'tests', track: null, reviews: [] },
    { card: 'c2', step: 'tests', track: null, review: 1 },
    { card: 'c3', step: 'tests', track: null, reviews: [{ round: 1, verdict: 'GO' }] },
  ]), [
    ['done', 'todo', 'todo', 'now', 'todo', 'todo'],
    ['done', 'done', 'todo', 'now', 'todo', 'todo'],
    ['done', 'done', 'todo', 'now', 'todo', 'todo'],
  ]);

  // Build -> tests (no track, no review) -> tests (with track) never shows Review or Fix done.
  assert.deepEqual(barStates([{ card: 'c4', step: 'build', track: mkTrack(0, ['now', 'todo', 'todo', 'todo', 'todo', 'todo']) }])[0],
    ['now', 'todo', 'todo', 'todo', 'todo', 'todo']);
  assert.deepEqual(barStates([{ card: 'c4', step: 'tests', track: null, reviews: [] }])[0],
    ['done', 'todo', 'todo', 'now', 'todo', 'todo']);
  assert.deepEqual(barStates([{ card: 'c4', step: 'tests', track: mkTrack(3, ['done', 'todo', 'todo', 'now', 'todo', 'todo']) }])[0],
    ['done', 'todo', 'todo', 'now', 'todo', 'todo']);

  // A prior track with Review done keeps Review done across a no-track tests row while Fix stays todo.
  assert.deepEqual(barStates([{ card: 'c5', step: 'review', track: mkTrack(1, ['done', 'done', 'todo', 'todo', 'todo', 'todo']) }])[0],
    ['done', 'done', 'todo', 'todo', 'todo', 'todo']);
  assert.deepEqual(barStates([{ card: 'c5', step: 'tests', track: null, reviews: [] }])[0],
    ['done', 'done', 'todo', 'now', 'todo', 'todo']);

  // Once c5 leaves the belt, a fresh row with the same card id and no track does not inherit stale finished steps.
  barStates([]);
  assert.deepEqual(barStates([{ card: 'c5', step: 'tests', track: null, reviews: [] }])[0],
    ['done', 'todo', 'todo', 'now', 'todo', 'todo']);
});

// Bug it catches: Live Floor pushInfo drops GitHub Actions running, failed, or waiting states and their track states.
test('Live Floor pushInfo shapes GitHub Actions running, failed, and waiting push cards', () => {
  const unpushed = [{ card: 'c1', issue: 1, title: 'First' }, { card: 'c2', issue: 2, title: 'Second' }];
  const run = window.UNITS.beltRows({ cards: [], pushes: [{ repo: 'one', unpushed,
    pushing: { cards: unpushed, stage: 'tests', actions: true, actionsMachines: 6,
      actionsUrl: 'https://github.com/o/r/actions/runs/9', files: { chosen: Array(4), done: Array(2) } } }] })[0].batchPush;
  assert.equal(run.push.actionsRun, true);
  assert.equal(run.push.tag, 'Running');
  assert.equal(run.push.actionsMachines, 6);
  assert.equal(run.push.bar.progress, '2 of 4 test files');
  assert.deepEqual(Array.from(run.track.steps, s => s.state), ['now', 'todo']);

  // Bug caught (E11): progress stays at 0 when GitHub completes shards before files.done is populated.
  const shardRun = window.UNITS.beltRows({ cards: [], pushes: [{ repo: 'one', unpushed,
    pushing: { cards: unpushed, stage: 'tests', actions: true, actionsMachines: 2, actionsDone: 1,
      files: { chosen: Array(4), done: [] } } }] })[0].batchPush;
  assert.equal(shardRun.push.bar.done, 1);
  assert.equal(shardRun.push.bar.chosen, 2);
  assert.equal(shardRun.push.bar.progress, '1 of 2 GitHub machines');

  const failed = window.UNITS.beltRows({ cards: [], pushes: [{ repo: 'one', unpushed,
    pushError: { cards: unpushed, kind: 'check', actions: true, actionsChosen: 4, sec: 150,
      failedChecks: ['a.test.sh'], actionsUrl: 'https://github.com/o/r/actions/runs/10' } }] })[0].batchPush;
  assert.equal(failed.push.actionsFailed, true);
  assert.equal(failed.push.tag, 'Failed');
  assert.deepEqual(Array.from(failed.track.steps, s => s.state), ['failed', 'todo']);

  const wait = window.UNITS.beltRows({ cards: [], pushes: [{ repo: 'one', unpushed,
    pushError: { cards: unpushed, kind: 'transport', actions: true, actionsWait: true,
      githubReason: 'Actions is off', retryAt: '2027-01-01T10:25:00Z' } }] })[0].batchPush;
  assert.equal(wait.push.actionsWait, true);
  assert.equal(wait.push.tag, 'Waiting');
  assert.equal(wait.push.githubReason, 'Actions is off');
  assert.deepEqual(Array.from(wait.track.steps, s => s.state), ['todo', 'todo']);
});

// Bug caught (E1): a second project whose Board data has not loaded yet omitted red remoteCi from Push and the Actions band.
test('Pulse reads a second project remoteCi and repoUrl from its release record before its Board data loads', () => {
  const ctx = { document: {} };
  ctx.window = ctx;
  ctx.globalThis = ctx;
  for (const file of ['app-shared', 'app']) {
    vm.runInNewContext(readFileSync(new URL('../../dashboard/' + file + '.js', import.meta.url), 'utf8'), ctx);
  }
  for (const file of ['remote-ci', 'github-runs', 'app-text', 'app-followups', 'app-split', 'app-worker', 'push-anyway', 'needs-actions', 'units-data']) {
    vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/' + file + '.js', import.meta.url), 'utf8'), ctx);
  }
  const redCi = {
    mode: 'on', state: 'red', sha: '90e3a12000000000000000000000000000000001',
    names: ['ci-gate'], checks: [{ name: 'ci-gate', state: 'red' }],
    url: 'https://github.com/example/two/actions/runs/77',
  };
  const view = ctx.UNITS.read({
    board: { data: { repo: 'one', repoUrl: 'https://github.com/example/one', repos: ['one', 'two'], others: {} } },
    machine: { data: { projects: [{ repo: 'one' }, { repo: 'two' }] } },
    release: { data: { records: [
      { repo: 'one', url: 'https://github.com/example/one', suites: [] },
      { repo: 'two', url: 'https://github.com/example/two', suites: [], remoteCi: redCi },
    ] } },
    health: { data: { records: [{ repo: 'one' }, { repo: 'two' }] } },
  });
  const gTwo = view.groups.find((g) => g.repo === 'two');
  assert.equal(gTwo.remoteCi?.state, 'red');
  assert.equal(gTwo.repoUrl, 'https://github.com/example/two');
  assert.ok(view.githubActions.some((x) => x.kind === 'remote-ci' && x.repo === 'two' && x.state === 'red'));
});
