// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the Card Spine row in Testing & checks (parts/rules-spine.js),
// drawn from the Tests part's spine and files, and its picker, whose Save sends the difference as `spine add <file>...
// remove <file>...` to POST /control, the one route that runs `conveyor.sh tests spine` (dashboard_server_spine.py).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, advance, full, act, rulesP, cases, css } from './dashboard-view.helpers.mjs';
import { v2, live } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The Tests part's test files (TESTS, the helpers'): e2e's one run took 30 s.
const E2E = 'conveyor/tests/e2e.test.sh', MERGE = 'conveyor/tests/merge.test.sh', X = '.claude/scripts/__tests__/x.test.mjs';
// The snapshot whose Tests part has the Spine spine ([file, median s]...) and, when given, the test files files.
function data(spine, files) {
  const d = full(), t = d.panels.tests.data.tests;
  t.spine = { files: spine.map(([file, sec]) => ({ file, sec })), total: spine.reduce((a, [, s]) => a + s, 0), runs: true };
  if (files) t.files = files;
  return d;
}
// The page at Rules, Testing & checks, with that snapshot; reply: the host's answer to each action.
function shown(d, reply) {
  const w = v2({ query: '?tab=rules&group=testing' });
  if (reply) w.reply = reply;
  deliver(w, d);
  return w;
}
const row = (w) => rulesP(w).querySelector('.rules-row[data-rule="spine"]');
const chip = (w) => row(w).querySelector('.rules-ctl > .chip').textContent.trim();
const boxes = (w) => Array.from(row(w).querySelectorAll('[data-act^="spine-file:"]'));
const checked = (w) => boxes(w).filter((b) => b.checked).map((b) => b.value);
const box = (w, f) => boxes(w).find((b) => b.value === f);
const total = (w) => row(w).querySelector('.rules-spine-total');
const toggle = (w, f) => { const b = box(w, f); b.checked = !b.checked; b.dispatchEvent(new w.Event('change')); };
// What fn posted, each [route, body]: the route is the one that runs `conveyor.sh tests spine` (POST control,
// dashboard_server_spine.py), so a Save sent elsewhere fails.
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => [p.url, p.body]); };
const open = (w) => act(row(w), 'spine-open').click();

test('What the review will check defaults to On and sends the opposite setting after a refresh', async () => {
  const d = full();
  delete d.panels.rules.data.control.rules.willcheck;
  const w = shown(d);
  for (const [current, target] of [['on', 'off'], ['off', 'on']]) {
    const check = rulesP(w).querySelector('[data-rule="willcheck"]');
    assert.equal(act(check, `willcheck-${current}`).getAttribute('aria-pressed'), 'true');
    assert.deepEqual(await sent(w, () => act(check, `willcheck-${target}`).click()),
      [['control', { action: 'rules', args: [`willcheck=${target}`], repo: 'sample' }]]);
    if (target === 'off') {
      const saved = full();
      saved.panels.rules.data.control.rules.willcheck = false;
      next(w, saved);
    }
  }
});

test('An older record leaves bug proof Off and lets the owner turn it on', async () => {
  const d = full();
  delete d.panels.rules.data.control.rules.bugproof;
  const w = shown(d), proof = rulesP(w).querySelector('[data-rule="bugproof"]');
  assert.equal(act(proof, 'bugproof-off').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(await sent(w, () => act(proof, 'bugproof-on').click()),
    [['control', { action: 'rules', args: ['bugproof=on'], repo: 'sample' }]]);
});

// Bug it catches: the testing rules show no Card Spine, or a chip that does not say the Spine's size and time; a picker
// whose boxes do not start at the Spine's files, with no time a file or a wrong total; a Save that sends the whole list
// (which cuts a file another save added) or sends nothing, or a saved Spine the row does not show until a snapshot.
test('Card Spine row: the chip, the picker with the Spine checked, and Save posting the added and the removed files', async () => {
  const w = shown(data([[MERGE, 8.4], [X, 3.6]]));
  assert.ok(row(w), `no Card Spine row in the testing rules: ${rulesP(w).textContent.slice(0, 300)}`);
  assert.equal(row(w).closest('.rules-card, .rules-group, section').querySelector('.rules-row[data-rule="testskip"]') !== null, true,
    'the row is not in the group of Run the Test step');
  assert.match(chip(w), /2 files, 12 s$/);
  assert.equal(act(row(w), 'spine-open').textContent, 'Change');
  open(w);
  assert.deepEqual(boxes(w).map((b) => b.value), [MERGE, X, E2E], 'each test file has a box, the Spine first');
  assert.deepEqual(checked(w), [MERGE, X], 'the Spine files are checked');
  assert.deepEqual(boxes(w).map((b) => b.closest('label').querySelector('.rules-spine-time').textContent), ['8 s', '4 s', '30 s'],
    "each file's run time: the Spine's median, else the median of its runs");
  assert.ok(act(row(w), 'spine-find'), 'no search field');
  assert.equal(total(w).textContent, 'Picked: 2 files, total 12 s');
  toggle(w, E2E); toggle(w, MERGE);
  assert.equal(total(w).textContent, 'Picked: 2 files, total 34 s', 'the total follows the boxes');
  assert.deepEqual(await sent(w, () => act(row(w), 'spine-save').click()),
    [['control', { action: 'spine', args: ['add', E2E, 'remove', MERGE], repo: 'sample' }]]);
  assert.equal(boxes(w).length, 0, 'the picker closes once saved');
  assert.match(chip(w), /2 files, 34 s$/, 'the Spine saved shows at once');
});

test('Card Spine picker keeps the draft without claiming refusal after a save timeout', async () => {
  const w = shown(data([[MERGE, 8.4]]), new Promise(() => {}));
  open(w);
  toggle(w, X);
  act(row(w), 'spine-save').click();
  advance(w, 110000);
  await settle();
  assert.match(row(w).querySelector('.rules-refused').textContent, /^No answer from the Board\. The change may not have been made\./);
  assert.ok(boxes(w).find((b) => b.value === X).checked);
});

// Bug it catches: a refused save that says nothing, drops the host's reason, or shows the Spine as changed (or drops
// the files picked) though the host wrote nothing.
test('Card Spine row: a refused save shows its reason, and the Spine is unchanged', async () => {
  const why = `conveyor: tests spine add: ${E2E} cannot join the Card Spine: it is not in the tip of main; commit it first; nothing changed`;
  const w = shown(data([[MERGE, 8.4], [X, 3.6]]), { ok: false, status: 500, text: () => Promise.resolve(why) });
  open(w);
  toggle(w, E2E);
  assert.deepEqual(await sent(w, () => act(row(w), 'spine-save').click()), [['control', { action: 'spine', args: ['add', E2E], repo: 'sample' }]]);
  const no = row(w).querySelector('.rules-refused[role="alert"]');
  assert.ok(no, `no refusal drawn: ${row(w).textContent}`);
  assert.equal(no.textContent, `Not saved: ${why}`);
  assert.match(chip(w), /2 files, 12 s$/, 'the Spine shown is the one before the save');
  assert.deepEqual(checked(w), [MERGE, X, E2E], 'the files picked stay, to fix or cancel');
});

// Bug it catches: a draft kept as the whole list picked when the picker opened, so a file another tab added to the
// Spine since (a box this tab never touched) is sent as `remove`; or an open picker that keeps a file's old run time
// when the Tests part brings a new one with the Spine the same. On the live feed a change of the Tests part alone comes
// as one panel event of that part, which drew only the panels drawn from it, so the Rules tab kept the old picker.
test('Card Spine picker: a box not changed here follows the Spine and the times of a live Tests part alone', async () => {
  const w = live({ query: '?tab=rules&group=testing' }, data([[MERGE, 8.4]]));
  open(w);
  toggle(w, X);
  const tests = (spine) => { const d = data(spine); d.panels.tests.data.tests.files.find((f) => f.file === X).runs = [{ sec: 7 }, { sec: 9 }, { sec: 20 }]; return d.panels.tests; };
  const es = w.sources[0], at = full().updatedAt;
  es.emit('panel', { id: 'tests', part: tests([[MERGE, 8.4]]), updatedAt: at });
  assert.equal(box(w, X).closest('label').querySelector('.rules-spine-time').textContent, '9 s', 'the new median of X\'s runs');
  es.emit('panel', { id: 'tests', part: tests([[MERGE, 8.4], [E2E, 30]]), updatedAt: at });
  assert.deepEqual(checked(w), [MERGE, E2E, X], 'the file the other tab added is checked, and this tab\'s pick stays');
  assert.deepEqual(await sent(w, () => act(row(w), 'spine-save').click()), [['control', { action: 'spine', args: ['add', X], repo: 'sample' }]]);
});

// Bug it catches: a Rules part that changed only its readAt marked that part as one that draws nothing (S.idle), and
// the next Tests part alone, with the same Rules part, then drew nothing either: the open picker kept the old time.
test('Card Spine picker: a Tests part alone after a Rules part that changed only its readAt shows the new time', () => {
  const w = live({ query: '?tab=rules&group=testing' }, data([[MERGE, 8.4]]));
  open(w);
  const es = w.sources[0], at = full().updatedAt;
  // Two such parts: the first is drawn (the bare key the snapshot left was made before the Tests part was read), the
  // second is the one that draws nothing.
  for (const s of [1, 2]) {
    const rules = data([[MERGE, 8.4]]).panels.rules;
    rules.data.readAt = new Date(w.clock + s * 1000).toISOString();
    es.emit('panel', { id: 'rules', part: rules, updatedAt: at });
  }
  const tests = data([[MERGE, 8.4]]);
  tests.panels.tests.data.tests.files.find((f) => f.file === X).runs = [{ sec: 7 }, { sec: 9 }, { sec: 20 }];
  es.emit('panel', { id: 'tests', part: tests.panels.tests, updatedAt: at });
  assert.equal(box(w, X).closest('label').querySelector('.rules-spine-time').textContent, '9 s', 'the new median of X\'s runs');
});

// Bug it catches: after a Rules part that changed only its readAt, S.idle kept the Card Spine of that part, so a second
// Tests part alone that brought a file back to its time before drew nothing, and the open picker kept the first one's.
test('Card Spine picker: a second Tests part alone that brings back the time before shows it', () => {
  const w = live({ query: '?tab=rules&group=testing' }, data([[MERGE, 8.4]]));
  open(w);
  const es = w.sources[0], at = full().updatedAt;
  const time = () => box(w, X).closest('label').querySelector('.rules-spine-time').textContent;
  const before = time();
  // Two Rules parts that change only readAt: the second is the one that draws nothing (S.idle).
  for (const s of [1, 2]) {
    const rules = data([[MERGE, 8.4]]).panels.rules;
    rules.data.readAt = new Date(w.clock + s * 1000).toISOString();
    es.emit('panel', { id: 'rules', part: rules, updatedAt: at });
  }
  const tests = data([[MERGE, 8.4]]);
  tests.panels.tests.data.tests.files.find((f) => f.file === X).runs = [{ sec: 7 }, { sec: 9 }, { sec: 20 }];
  es.emit('panel', { id: 'tests', part: tests.panels.tests, updatedAt: at });
  assert.notEqual(time(), before, 'the first Tests part changed no time: this case proves nothing');
  es.emit('panel', { id: 'tests', part: data([[MERGE, 8.4]]).panels.tests, updatedAt: at });
  assert.equal(time(), before, 'the picker keeps the time of the first Tests part');
});

// Bug it catches: a Rules redraw (another tab changed a rule) gave the focus back by the box's action alone, the same
// on every box, so it went to the first file and the next Space press changed that file.
test('Card Spine picker: a Rules redraw keeps the focus on the box it was on', () => {
  const w = shown(data([[MERGE, 8.4]]));
  open(w);
  box(w, X).focus();
  const d = data([[MERGE, 8.4]]), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), failfast: false };
  next(w, d);
  assert.match(rulesP(w).querySelector('.rules-row[data-rule="failfast"]').textContent, /off: a card's test step/, 'the Rules were not drawn again');
  assert.equal(w.document.activeElement && w.document.activeElement.value, X, `the focus is on ${w.document.activeElement && w.document.activeElement.outerHTML}`);
  // Bug it catches: the redraw kept the focused box's list on the page (graft), and the search then filled the list of
  // its own draw, off the page: the count said no file matched while the old boxes stayed.
  const find = act(row(w), 'spine-find');
  find.value = 'no such file'; find.dispatchEvent(new w.Event('input'));
  assert.equal(row(w).querySelector('.rules-spine-more').textContent, 'No test file matches the search');
  assert.deepEqual(boxes(w).map((b) => b.value), [], 'the boxes on the page follow the search');
});

// Bug it catches: a box changed or a Cancel while a save is out: the change shows as saved though the request did not
// send it, or Cancel drops the draft the answer then reads.
test('Card Spine picker: while a save is out, the boxes and Cancel wait for its answer', async () => {
  let answer;
  const w = shown(data([[MERGE, 8.4]]), new Promise((r) => { answer = r; }));
  open(w);
  toggle(w, X);
  act(row(w), 'spine-save').click();
  await settle();
  assert.deepEqual(boxes(w).map((b) => b.disabled), [true, true, true], 'a box can change while the save is out');
  assert.equal(act(row(w), 'spine-cancel').disabled, true, 'Cancel can drop the draft while the save is out');
  answer({ ok: true, status: 200, text: () => Promise.resolve('sent to main') });
  await settle(); await settle();
  assert.equal(boxes(w).length, 0, 'the picker closes once saved');
  assert.match(chip(w), /2 files, \d+ s$/, 'the Spine saved is the one sent');
  assert.deepEqual(w.posts.map((p) => p.body.args), [['add', X]]);
});

// Bug it catches: the Rules tab of a project the live feed does not steer asks for that project's Rules part alone,
// so its Card Spine row is missing until the Tests tab is opened.
test('Card Spine row: the Rules tab of another project asks for its Tests part and then draws the row', async () => {
  const d = data([[MERGE, 8.4]]), r = d.panels.rules.data, t = d.panels.tests.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b']; r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  const bt = JSON.parse(JSON.stringify(t.tests));
  t.repos = ['sample', 'b']; t.others = {};
  const w = v2({ feed: true, query: '?tab=rules&group=testing&project=b' });
  w.partBody = (url) => (url === 'part?repo=b&tab=tests' ? { panels: { tests: { error: null, data: { repo: 'b', tests: bt } } } } : null);
  const es = w.sources[0];
  es.readyState = 1; es.emit('open'); es.emit('snapshot', d);
  await settle(); await settle();
  assert.ok((w.partAsks || []).includes('part?repo=b&tab=tests'), `the Tests part of b was not asked for: ${w.partAsks}`);
  assert.ok(row(w), 'no Card Spine row once the Tests part of b came');
  assert.match(chip(w), /1 file, 8 s$/);
});

// Bug it catches: a picker that draws every file of a large project at once, has no way to the rest, or does not warn
// that the files picked take over 120 s on each card.
test('Card Spine picker: 200 files at a time with Show more, and the total over 120 s in the warning colour', () => {
  const files = Array.from({ length: 450 }, (_, i) => ({ file: `t/f${String(i).padStart(3, '0')}.test.sh`, runs: [{ sec: 50 }] }));
  const w = shown(data([], files));
  assert.match(chip(w), /Not set$/);
  assert.equal(act(row(w), 'spine-open').textContent, 'Choose files');
  open(w);
  assert.equal(boxes(w).length, 200);
  assert.match(row(w).querySelector('.rules-spine-more').textContent, /^Showing 200 of 450 test files/);
  act(row(w), 'spine-more').click();
  assert.equal(boxes(w).length, 400);
  // A refresh used to append all but one of the boxes that Show more drew without keys.
  const changed = data([], files), shownBoxes = boxes(w);
  changed.panels.rules.data.control.guard = 80;
  next(w, changed);
  assert.equal(boxes(w).length, 400);
  assert.ok(boxes(w).every((b, i) => b === shownBoxes[i]), 'refresh replaced the refilled boxes');
  act(row(w), 'spine-more').click();
  assert.equal(boxes(w).length, 450);
  assert.equal(act(row(w), 'spine-more'), null, 'no Show more once every file shows');
  toggle(w, files[0].file); toggle(w, files[1].file);
  assert.equal(total(w).dataset.over, 'false', '100 s is not over the limit');
  toggle(w, files[2].file);
  assert.equal(total(w).textContent, 'Picked: 3 files, total 150 s');
  assert.equal(total(w).dataset.over, 'true', '150 s is drawn in the warning colour');
  // Stylesheet rule: jsdom computes no colour from ct-board.css, so the rule that colours data-over is read as text.
  assert.match(css, /\.rules-spine-total\[data-over="true"\] \.rules-spine-sum \{ color: var\(--warn\); \}/);
});

// Bug it catches: a project with no test file shows an empty picker or no row, not that there is nothing to pick.
test('Card Spine row: a project with no test file says "No test file found"', () => {
  const w = shown(data([], []));
  assert.match(chip(w), /No test file found$/);
  assert.equal(act(row(w), 'spine-open'), null, 'no picker to open');
});

// Bug it catches: a Spine that no card runs (the rule Skip the Test step on: runs false) looks set and working on its
// row, or its warning has no way to that rule, or the warning stays once cards run the Spine again.
test('Card Spine row: a warning chip linked to Skip the Test step while runs is false, none when true', () => {
  const off = data([[MERGE, 8.4]]);
  off.panels.tests.data.tests.spine.runs = false;
  const w = shown(off), a = act(row(w), 'spine-rule');
  assert.ok(a, `no warning on the row: ${row(w).outerHTML.slice(0, 600)}`);
  assert.equal(a.textContent, 'The Spine is set, but cards do not run it: Skip the Test step is on');
  assert.ok(a.querySelector('.chip.chip-warn'), `the warning is not a warning chip: ${a.outerHTML}`);
  assert.equal(new URL(a.href, 'https://board.example.com/').searchParams.get('rule'), 'testskip', `the link: ${a.href}`);
  next(w, data([[MERGE, 8.4]]));
  assert.equal(act(row(w), 'spine-rule'), null, 'a warning while cards run the Spine');
});

// Bug it catches: with All projects shown and the Rules steered to another project (?repo=b), the warning's link
// drops that project, so opened in a new tab it shows the main project's rule.
test('Card Spine row: the warning of a steered project links to that project\'s rule', () => {
  const d = data([[MERGE, 8.4]]), r = d.panels.rules.data, t = d.panels.tests.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b']; r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  const bt = JSON.parse(JSON.stringify(t));
  bt.repo = 'b'; bt.tests.spine.runs = false;
  t.repos = ['sample', 'b']; t.others = { b: bt };
  const w = v2({ query: '?tab=rules&group=testing&repo=b' }); deliver(w, d);
  const a = act(row(w), 'spine-rule');
  assert.ok(a, `no warning on the row of the steered project b: ${row(w) && row(w).outerHTML.slice(0, 600)}`);
  const url = new URL(a.href, 'https://board.example.com/');
  assert.deepEqual(['rule', 'repo', 'project'].map((k) => url.searchParams.get(k)), ['testskip', 'b', null], `the link: ${a.href}`);
});

// Bug it catches: a live Tests part alone keeps the Rules part drawn, so the open setup was taken as unchanged (shown,
// not drawn again) and its Card Spine row kept the count from before another tab added a file.
test('Card Spine row in the setup: a live Tests part alone with a new Spine draws it again', async () => {
  const d = data([[MERGE, 8.4]]);
  d.panels.rules.data.control.onboarded = null;
  const w = live({ query: '?tab=rules' }, d), ob = () => w.document.getElementById('onboard');
  const step = () => ob().querySelector('[aria-current="step"]').textContent;
  for (let i = 0; i < 9 && !step().includes('Testing & checks'); i += 1) await sent(w, () => act(ob(), 'onboard-next').click());
  const chip = () => ob().querySelector('.rules-row[data-rule="spine"] .rules-ctl > .chip').textContent.trim();
  assert.match(chip(), /1 file, 8 s$/, 'the setup\'s Card Spine row before');
  w.sources[0].emit('panel', { id: 'tests', part: data([[MERGE, 8.4], [E2E, 30]]).panels.tests, updatedAt: full().updatedAt });
  w.frames.splice(0).forEach((f) => f());  // the head, and the setup with it, is drawn on the next frame (headSoon)
  assert.match(chip(), /2 files, 38 s$/, 'a Tests part alone with a Spine of 2 files (was 1) shows them in the setup');
});

// Bug it catches: onbKeepAsked() compared OB.spine on every step, so a Card Spine update in a Tests-only panel event
// redrew Models & AI and replaced its open Builder CLI select menu even though that step does not show Card Spine.
test('Card Spine update in setup: a step without Card Spine is not redrawn when Card Spine changes', async () => {
  const d = data([[MERGE, 8.4]]);
  d.panels.rules.data.control.onboarded = null;
  const w = live({ query: '?tab=rules' }, d), ob = () => w.document.getElementById('onboard');
  const step = () => ob().querySelector('[aria-current="step"]').textContent;
  for (let i = 0; i < 9 && !step().includes('Models & AI'); i += 1) await sent(w, () => act(ob(), 'onboard-next').click());
  assert.match(step(), /Models & AI/, 'setup reached Models & AI');
  const menu = ob().querySelector('.rules-row[data-rule="builder"] select');
  assert.ok(menu, 'Models & AI has the Builder select');
  menu.focus();
  w.sources[0].emit('panel', { id: 'tests', part: data([[MERGE, 8.4], [E2E, 30]]).panels.tests, updatedAt: full().updatedAt });
  w.frames.splice(0).forEach((f) => f());
  assert.equal(ob().querySelector('.rules-row[data-rule="builder"] select'), menu, 'Card Spine update replaced the select on Models & AI');
  assert.equal(w.document.activeElement, menu, 'focus stayed on the Builder select');
});
