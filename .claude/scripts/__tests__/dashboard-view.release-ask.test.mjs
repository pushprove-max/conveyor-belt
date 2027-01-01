// SPDX-License-Identifier: Apache-2.0
// The Release panel's suite question (panels/release.js modeAsk()): the machine chosen in one question is no part of
// the next one. The panel's rules that use no page: dashboard-logic.release.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, cases, act, settle, advance, next, clone, cssAt, iso, T0, panel, openedBy } from './dashboard-view.helpers.mjs';
import { telemetryPage, v2, showAt, shown, coreOf, flat, $, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('Release: failed files buried fix cards and printed relnotes rerun logs under step 1', async () => {
  const d = full(), rec = d.panels.release.data.records[0], file = d.panels.tests.data.tests.files[0].file;
  rec.release.drafts = [rec.release.next];
  const files = [file, ...Array.from({ length: 11 }, (_, i) => `test-${i}.js`)];
  const alone = files.map((f) => ({ case: f + ': relnotes', verdict: 'failed', line: 'FAIL [relnotes]: bad `tag`', area: 'Engine' }));
  alone[0].output = 'expected tag was missing';
  alone[0].area = 'Board';
  alone.push({ case: file + ': second', verdict: 'failed', line: '✖ second (0.9ms): TypeError [Error]: board.querySelectorAll is not a function (at ' + file + ':51: board.querySelectorAll())', output: 'second output kept' });
  alone.push({ case: 'retry.sh: once', verdict: 'flaky', line: 'timed out', area: 'Engine' });
  rec.suites = [{ kind: 'release', version: rec.release.next, step: 'release-prep', state: 'failed', sha: rec.release.head,
    since: d.updatedAt, ended: d.updatedAt, files: { failed: [...files, 'retry.sh'], done: 746, of: 746 }, alone,
    reasons: [`${file}: relnotes: failed (raw log): rerun failed, so it blocks the release`,
      `the whole suite failed on ${rec.release.head.slice(0, 12)} (exit 1; its output is in /path/release/wt.test); a failing status is posted`],
    fixes: [{ issue: 63, state: 'open' }, { issue: 64, state: 'open' }] }];
  const w = telemetryPage('release', { list: ['release', 'belt', 'tests'] });
  deliver(w, d);
  const panel = w.document.querySelector('#panel-release'), rows = panel.querySelectorAll('.failed-file');
  assert.equal(panel.querySelectorAll('.release-steps + .failed-next .failed-fix').length, 2);
  // Suite bar excludes flaky files from Passed (E4).
  const bar = panel.querySelector('[data-step="full-suite"] .segbar');
  assert.equal(bar.querySelector('.bench-fill-ok').style.flexGrow, '733');
  assert.equal(bar.querySelector('.bench-fill-warn').style.flexGrow, '1');
  assert.equal(bar.querySelector('.bench-fill-bad').style.flexGrow, '12');
  panel.querySelector('.failed-fix button').click();
  assert.match(w.document.querySelector('#card-inspect').textContent, /Rebuild the dashboard/);
  w.document.querySelector('#card-inspect [data-close-overlay]').click();
  assert.equal(rows.length, 13);
  assert.equal(rows[0].open, true);
  assert.equal(panel.querySelectorAll('.failed-file[open]').length, 1);
  assert.match(rows[12].textContent, /once.*timed out/);
  assert.doesNotMatch(panel.textContent, /raw log|so it blocks|FAIL \[|the whole suite failed on|wt\.test/);
  assert.doesNotMatch(panel.querySelector('.release-steps').textContent, /relnotes/);
  assert.equal(rows[0].querySelector('.failed-case code').textContent, 'tag');
  assert.match(rows[0].textContent, /board\.querySelectorAll is not a function/);
  assert.match(rows[0].querySelector('summary').textContent, /Board/);
  assert.match(rows[1].querySelector('summary').textContent, /Engine/);
  // One Show output control sits beside Open in Tests on every file row (#4508), even when multiple cases keep output (E5).
  assert.equal(rows[0].querySelectorAll('.failed-case .output').length, 0);
  assert.equal(panel.querySelectorAll('.failed-file .failed-actions .output').length, 13);
  rows[0].querySelector('.output summary').click();
  assert.match(rows[0].querySelector('.output[open]').textContent, /expected tag was missing/);
  assert.match(rows[0].querySelector('.output[open]').textContent, /second output kept/);
  rows[0].querySelector('.failed-actions > button').click();
  await settle();
  const opened = w.document.querySelector(`.tests-row[data-file="${file}"] .tests-name`);
  assert.equal(opened?.getAttribute('aria-expanded'), 'true', w.location.href + ' ' + w.document.querySelector('#panel-tests')?.textContent.slice(0, 350));
  assert.equal(w.document.querySelector('.tests-preview'), null);
});

test('Release: a run with no fix card hid the rerun action and files beyond the first 20', () => {
  const d = full(), rec = d.panels.release.data.records[0];
  rec.release.drafts = [rec.release.next];
  rec.suites = [{ kind: 'release', version: rec.release.next, step: 'release-prep', state: 'failed', sha: rec.release.head,
    since: d.updatedAt, ended: d.updatedAt, cases: Array.from({ length: 21 }, (_, i) => 'test-' + i + '.js: check') }];
  const w = telemetryPage('release');
  deliver(w, d);
  const panel = w.document.querySelector('#panel-release');
  assert.match(panel.querySelector('.failed-next').textContent, /21 tests failed.*no card fixes them/);
  assert.equal(panel.querySelectorAll('.failed-file').length, 20);
  // A live redraw before clicking Show more must not leave the button appending to a detached list (E1).
  const refreshed = clone(d);
  refreshed.panels.release.data.records[0].suites[0].ended = new Date(Date.parse(d.updatedAt) + 60e3).toISOString();
  const moreBtn = () => panel.querySelector('.failed-box .show-more [data-act="list-more"]');
  const showMoreBefore = panel.querySelector('.failed-box .show-more');
  assert.equal(showMoreBefore.hidden, false);
  next(w, refreshed);
  assert.notEqual(panel.querySelector('.failed-box .show-more'), showMoreBefore);
  moreBtn().click();
  assert.equal(panel.querySelectorAll('.failed-file').length, 21);
  // Persists across another live redraw via ctx.more.
  const refreshed2 = clone(refreshed);
  refreshed2.panels.release.data.records[0].suites[0].ended = new Date(Date.parse(d.updatedAt) + 120e3).toISOString();
  next(w, refreshed2);
  assert.equal(panel.querySelectorAll('.failed-file').length, 21);
  // A second failed suite in the same project starts collapsed to 20 files with Show more visible (E6).
  const secondRun = clone(d);
  secondRun.panels.release.data.records[0].suites[0].since = new Date(Date.parse(d.updatedAt) + 300e3).toISOString();
  secondRun.panels.release.data.records[0].suites[0].ended = new Date(Date.parse(d.updatedAt) + 360e3).toISOString();
  next(w, secondRun);
  assert.equal(panel.querySelectorAll('.failed-file').length, 20);
  assert.equal(panel.querySelector('.failed-box .show-more').hidden, false);
  const again = panel.querySelector('.failed-next button');
  assert.equal(again.textContent, 'Run full test suite');
  again.click();
  again.click();
  assert.ok(panel.querySelector('.release-mode'));
});

test('Release: closed fixes must not be hidden or tell the operator to do nothing', () => {
  const d = full(), rec = d.panels.release.data.records[0];
  rec.release.drafts = [rec.release.next];
  rec.suites = [{ kind: 'release', version: rec.release.next, step: 'release-prep', state: 'failed', sha: rec.release.head,
    since: d.updatedAt, ended: d.updatedAt, files: { failed: ['a.js', 'b.js'], done: 2, of: 2 },
    alone: [{ case: 'a.js: one', verdict: 'failed', line: 'boom' }, { case: 'b.js: two', verdict: 'failed', line: 'boom' }],
    fixes: [{ issue: 63, state: 'open' }, { issue: 64, state: 'closed' }] }];
  const w = telemetryPage('release', { list: ['release', 'belt'] });
  deliver(w, d);
  const panel = w.document.querySelector('#panel-release');
  // E3: one closed fix alongside an open fix still blocks the suite.
  const mixed = panel.querySelector('.failed-next');
  assert.ok(mixed.classList.contains('failed-manual'));
  assert.doesNotMatch(mixed.textContent, /do not have to do anything/i);
  assert.match(mixed.textContent, /#64 closed without landing/);
  assert.equal(mixed.querySelectorAll('.failed-fix').length, 1);
  // E2: closing the last fix keeps the action box with the failed-test count and Run full test suite.
  const closedOnly = clone(d);
  closedOnly.panels.release.data.records[0].suites[0].fixes = [{ issue: 64, state: 'closed' }];
  next(w, closedOnly);
  const box = panel.querySelector('.failed-next');
  assert.ok(box && box.classList.contains('failed-manual'));
  assert.match(box.textContent, /2 tests failed.*no card fixes them/);
  assert.match(box.textContent, /#64 closed without landing/);
  assert.equal(box.querySelector('button').textContent, 'Run full test suite');
});

test('Release: the last tag must not hide the next version’s blocked reason in step 3', () => {
  const d = full(), rec = d.panels.release.data.records[0];
  rec.suites = [{ kind: 'release', step: 'release', version: '1.2.0', state: 'released',
    since: d.updatedAt, ended: d.updatedAt, sha: rec.release.head }];
  const w = telemetryPage('release');
  deliver(w, d);
  const step = w.document.querySelector('#panel-release [data-step="release"]');
  assert.equal(act(step, 'release').disabled, true);
  assert.match(step.textContent, /Waiting/);
  assert.match(step.textContent, /Blocked: needs the release notes draft 1\.3\.0\.md in the state folder/);
});

test('Release: the notes link and guarded step buttons must stay with their own project after a redraw', async () => {
  const d = full(), records = d.panels.release.data.records, first = records[0];
  first.release.drafts = [first.release.next];
  const second = clone(first);
  second.repo = 'second';
  records.push(second);
  for (const r of records) {
    r.suites = [{ kind: 'release', step: 'release-prep', version: r.release.next, since: d.updatedAt, ended: d.updatedAt,
      state: 'passed', sha: r.release.head, files: { done: 2, of: 2, failed: [] } }];
  }
  second.release.patternWarnings = { count: 1, sha: second.release.head,
    items: [{ kind: 'trap', id: 'PAT-1', severity: 'P1', file: 'src/a.js', line: 2, summary: 'Long explanation' }] };
  Object.assign(second.suites[0], { state: 'failed', files: { done: 2, of: 2, failed: ['a.js'] },
    machine: { kind: 'ssh', name: 'worker', step: 'done', secs: { run: 4 } } });
  const w = telemetryPage('release', { query: '?tab=overview&view=release&notesOf=second&notes=1.3.0#release-notes' });
  w.notesBody = () => ({ text: 'Fixed.', source: 'draft' });
  deliver(w, d);
  await settle(); await settle();
  const cards = () => w.document.querySelectorAll('#panel-release .release-record');
  assert.equal(cards().length, 2);
  const [a, b] = cards();
  // A row puts short controls beside the version and wraps longer ones against the left edge.
  // Bug it catches (follow-up of #4496): .release-red .release-version kept height: 28px from .release-info .release-version,
  // making the wrapped summary card at 390 px 6 px taller than the mockup and pushing the three step cards down.
  const style = w.document.createElement('style');
  w.document.head.append(style);
  for (const width of [1440, 1280, 390]) {
    style.textContent = cssAt(width);
    for (const card of [a, b]) {
      const head = card.querySelector('.release-head');
      assert.ok(head.querySelector(':scope > .release-info + .release-go'));
      const box = w.getComputedStyle(head);
      assert.equal(box.flexDirection, card === b ? 'row' : 'column');
      assert.equal(box.alignItems, 'center');
      assert.equal(box.gap, card === b ? '8px' : '12px');
      assert.equal(w.getComputedStyle(card.querySelector('.release-version')).height, card === b ? 'auto' : '28px');
    }
  }
  style.remove();
  assert.ok(b.querySelector('[data-step="release-notes"] details[open] #release-notes'));
  assert.ok(!a.querySelector('.release-preview').open);
  assert.ok(b.querySelector('[data-step="release-notes"] .release-changes'));
  assert.ok(act(b.querySelector('.release-head'), 'release-prep'));
  assert.match(b.querySelector('.release-scan-summary').textContent, /PAT-1.*src\/a.js:2/);
  assert.doesNotMatch(b.querySelector('.release-scan').textContent, /Long explanation/);
  assert.ok(act(b, 'release-scan-open').href);
  const suite = b.querySelector('[data-step="full-suite"]');
  assert.ok(suite.querySelector('.segbar .bench-fill-bad'));
  assert.match(suite.querySelector('[data-step="run"]').textContent, /4 s/);
  const release = (i, action) => act(cards()[i].querySelector(i === 1 ? '.release-head' : '[data-step="release"]'), action);
  assert.equal(cards()[1].querySelector('[data-act="release"]'), null, 'the failed suite only offers guarded overrides');
  for (const [i, action] of [[1, 'release-anyway'], [0, 'release']]) {
    const before = w.posts.length;
    release(i, action).click();
    assert.equal(w.posts.length, before);
    release(i, action).click();
    await settle(); await settle();
  }
  assert.deepEqual(w.posts.map(({ body }) => [body.repo, ...body.args]),
    [['second', 'anyway', '1.3.0'], ['sample', '1.3.0']]);
});

test('Release warns once without blocking Draft notes and clears the warning on refresh', () => {
  const d = full();
  d.panels.release.data.records[0].release.versionCommandMissing = true;
  const w = telemetryPage('release');
  deliver(w, d);
  const p = w.document.getElementById('panel-release');
  const notes = p.querySelectorAll('.warn-note');
  assert.equal(notes.length, 1);
  assert.match(notes[0].textContent, /version files will stay unchanged/);
  assert.deepEqual([...notes[0].querySelectorAll('code')].map(el => el.textContent), ['release.versionCommand', '.conveyor/project.json']);
  assert.equal(act(p, 'release-prep').disabled, false);
  const configured = full();
  configured.panels.release.data.records[0].release.versionCommandMissing = false;
  next(w, configured);
  assert.equal(p.querySelector('.warn-note'), null);
});

// Bug it catches (R55): This machine, picked in a question that then went away with no answer, stayed pressed in the
// next question, so a run the owner did not send there ran on this machine and not on the rule's devbox.
test('Release: a new suite question starts on the rule\'s machine, not on the last question\'s pick', () => {
  const d = full();
  d.panels.release.data.records[0].suiteMachine = { kind: 'devbox', size: 'S' };
  const w = telemetryPage('release');
  deliver(w, d);
  const p = w.document.getElementById('panel-release');
  const twice = (a) => { act(p, a).click(); act(p, a).click(); };
  twice('release-prep');
  assert.ok(act(p, 'machine-local'), `no machine question after Draft notes: ${p.textContent.slice(0, 400)}`);
  act(p, 'machine-local').click();
  assert.equal(act(p, 'machine-local').getAttribute('aria-pressed'), 'true', 'This machine was not pressed by its click');
  twice('release-prep');
  assert.equal(act(p, 'machine-local').getAttribute('aria-pressed'), 'false', 'the new question kept This machine from the last one');
  assert.equal(act(p, 'machine-rule').getAttribute('aria-pressed'), 'true', 'the new question does not start on the rule\'s machine');
});

// Bug it catches: Release without tests was kept off only while the panel's message said "Sending…", and Release
// anyway's refusal (the release lock the first request holds) wrote over that message while the first request was out:
// Release without tests came back on, and a second one would stop the release the first one started.
test('Release: Release without tests stays off while its request is out, after another press is refused', async () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-01T10:00:00Z';
  Object.assign(r.release, { written: ['1.3.0'], drafts: [] });
  r.suites = [{ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: T, state: 'failed', sha: r.release.head, machine: null,
    files: { failed: ['a.test.sh'] }, cases: ['a.test.sh: one case'] }];
  const w = telemetryPage('release');
  deliver(w, d);
  const p = () => w.document.getElementById('panel-release'), twice = (a) => { act(p(), a).click(); act(p(), a).click(); };
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((res) => { answer = res; }) };
  twice('release-skip');
  await settle();
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: release-run: another release run holds the release lock') };
  twice('release-anyway');
  await settle(); await settle();
  assert.deepEqual(w.posts.map((x) => x.body.args[0]), ['skip', 'anyway'], 'Release without tests, then Release anyway, sent');
  assert.match(p().textContent, /Not done/, 'Release anyway refused while the skip request is out');
  assert.equal(act(p(), 'release-skip').disabled, true, 'skip out, anyway refused: Release without tests is still off');
  answer('started');
  await settle(); await settle();
  assert.match(act(p(), 'release-skip').textContent, /✓ Started/, 'skip answered: green Started check shows for 2.5 s');
  advance(w, 2500);
  await settle();
  assert.equal(act(p(), 'release-skip').disabled, false, 'after the 2.5 s check, Release without tests is on again');
});

// Bug it catches (#4644 slice 4): Release without tests showed "Sending…" away from the button instead of
// Starting on the button and Started in the shared feedback.
test('Release: Release without tests shows Starting in its button with no Sending… line, then Started', async () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-01T10:00:00Z';
  Object.assign(r.release, { written: ['1.3.0'], drafts: [] });
  r.suites = [{ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: T, state: 'failed', sha: r.release.head, machine: null,
    files: { failed: ['a.test.sh'] }, cases: ['a.test.sh: one case'] }];
  const w = telemetryPage('release');
  deliver(w, d);
  const p = () => w.document.getElementById('panel-release');
  let answer;
  w.reply = { ok: true, status: 200, text: () => new Promise((res) => { answer = res; }) };
  act(p(), 'release-skip').click(); act(p(), 'release-skip').click();
  await settle();
  assert.match(act(p(), 'release-skip').textContent, /Starting/, 'button shows Starting');
  assert.ok(act(p(), 'release-skip').classList.contains('is-run'), 'button has is-run');
  assert.doesNotMatch(p().textContent, /Sending…/, 'no legacy Sending… line');
  answer('started');
  await settle(); await settle();
  assert.match(act(p(), 'release-skip').textContent, /✓ Started/, 'button shows Started');
  assert.match(w.document.getElementById('toast-stack').textContent, /Started/, 'toast reports Started');
});

// Self-heals entry h6696492645fb. Bug it catches: arming Release anyway, scrolling to hold a closing: true update,
// then clicking Release anyway flushed the held redraw in app-hold.js's click capture handler (removing the button),
// but twice()'s click handler did not check isConnected and still sent `anyway`.
test('Release: a held redraw that removes an armed Release anyway on click capture stops it from sending', async () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-01T10:00:00Z';
  Object.assign(r.release, { written: ['1.3.0'], drafts: [] });
  r.suites = [{ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: T, state: 'failed', sha: r.release.head, machine: null,
    files: { failed: ['a.test.sh'] }, cases: ['a.test.sh: one case'] }];
  const w = telemetryPage('release');
  deliver(w, d);
  const p = () => w.document.getElementById('panel-release');
  const any = act(p(), 'release-anyway');
  any.click();  // first click arms Release anyway
  assert.equal(any.getAttribute('aria-pressed'), 'true', 'Release anyway must be armed');
  w.dispatchEvent(new w.Event('scroll'));
  const d2 = full();
  Object.assign(d2.panels.release.data.records[0].release, { written: ['1.3.0'], drafts: [] });
  d2.panels.release.data.records[0].suites = [{ ...r.suites[0], closing: true }];
  next(w, d2);  // held while scrolling
  assert.equal(any.isConnected, true, 'redraw is held while scrolling');
  any.click();  // capture listener flushes held redraw, removing `any` before its click listener runs
  await settle(); await settle();
  assert.equal(any.isConnected, false, 'held redraw removed Release anyway during capture');
  assert.deepEqual(w.posts, [], 'detached Release anyway must not send an anyway request');
});

// Bug it catches (review E1): while a Release reuses the suite that release-prep passed (open run with suiteResult
// copied from prep), Full suite must stay marked done while still keeping its Test files measure bar and "Runs its
// test files" mode line (docs/board.md).
test('Release: an open Release reusing a passed suite marks Full suite done and keeps its Test files bar and mode line', () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-01T10:00:00Z';
  Object.assign(r.release, { written: ['1.3.0'], drafts: [] });
  r.suites = [{ kind: 'release', step: 'release', version: '1.3.0', since: T, ended: null, state: 'running',
    sha: r.release.head, mode: 'parallel', machine: null, suiteResult: 'passed',
    files: { done: 10, of: 10, failed: [] }, cases: [] }];
  const w = telemetryPage('release');
  deliver(w, d);
  const s2 = w.document.querySelector('#panel-release [data-step="full-suite"]');
  assert.equal(s2.dataset.state, 'done', 'Full suite step must be marked done once suiteResult is passed');
  const prog = s2.querySelector('[data-figure="progress"]');
  assert.ok(prog, 'Test files progress measure must stay shown while Release reuses the passed suite');
  assert.ok(prog.querySelector('.fact-bar'), 'Test files measure must keep its progress bar');
  assert.equal(s2.querySelector('[data-figure="suite-mode"]')?.textContent, 'Runs its test files in parallel',
    'mode line must stay "Runs its test files" while the open Release reuses the suite');
});

// Two projects fixture for Show-filter checks across Release, Diff Scan, Presets, Self-heals and all registered panels.
function twoProjectsData({ sampleReleases = true, widgetReleases = true } = {}) {
  const d = two(), p = d.panels;
  const withOther = (part) => {
    const o = clone(part.data);
    o.repo = 'widgetshop';
    part.data.repos = ['sample', 'widgetshop'];
    part.data.others = { widgetshop: o };
    return o;
  };
  withOther(p.board);
  p.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } },
    { id: 'bash', name: 'Bug bash', from: null, version: 1, what: 'Many cards.', builtin: false, set: { cap: 8 } },
  ] };
  const wRules = withOther(p.rules);
  p.rules.data.control.preset = { id: 'solo', version: 1, set: { cap: 1 }, at: iso(T0) };
  wRules.control.preset = { id: 'bash', version: 1, set: { cap: 8 }, at: iso(T0) };
  withOther(p.tests);
  withOther(p.bench);
  p.machine.data.foremen = [
    { role: 'foreman', projects: ['sample'], state: 'running', pid: 1 },
    { role: 'foreman', projects: ['widgetshop'], state: 'running', pid: 2 },
  ];
  const sampleRel = p.release.data.records[0];
  sampleRel.release.releases = sampleReleases;
  sampleRel.release.patternWarnings = { sha: sampleRel.release.head, baseTag: 'v1.2.0', count: 1,
    items: [{ kind: 'pattern', id: 'sample-warn', severity: 'P2', file: 'src/sample.js', line: 10, summary: 'sample warning' }] };
  const widgetRel = clone(sampleRel);
  widgetRel.repo = 'widgetshop';
  widgetRel.url = 'https://github.com/example/widgetshop-app';
  widgetRel.release.releases = widgetReleases;
  widgetRel.release.patternWarnings = { sha: widgetRel.release.head, baseTag: 'v2.0.0', count: 1,
    items: [{ kind: 'trap', id: 'widgetshop-warn', severity: 'P1', file: 'src/widgetshop.js', line: 20, summary: 'widgetshop warning' }] };
  p.release.data.records.unshift(widgetRel);
  p.needs.data.cards.blocked.push({ ...clone(p.needs.data.cards.blocked[0]), repo: 'widgetshop', card: 'cw-1', issue: 101, title: 'Widgetshop block' });
  p.landed.data.cards.push({ ...clone(p.landed.data.cards[0]), repo: 'widgetshop', card: 'cw-4', issue: 104, title: 'Widgetshop landed' });
  p.declined.data.lines.push({ ...clone(p.declined.data.lines[0]), repo: 'widgetshop', id: 'dw-1', card: 'cw-5', issue: 105 });
  p.declined.data.heals = [
    { repo: 'sample', entries: [{ id: 'hs1', repo: 'sample', kind: 'cleanup', area: 'ui', place: 'a.js:1', count: 1 }] },
    { repo: 'widgetshop', entries: [
      { id: 'hw1', repo: 'widgetshop', kind: 'cleanup', area: 'api', place: 'b.js:1', count: 1 },
      { id: 'hw2', repo: 'widgetshop', kind: 'cleanup', area: 'api', place: 'b.js:2', count: 1 },
    ] },
  ];
  p.declined.data.healsSummary = { active: 3, byRepo: { sample: 1, widgetshop: 2 } };
  p.health.data.records.push({ ...clone(p.health.data.records[0]), repo: 'widgetshop' });
  p.health.data.limits.push({ ...clone(p.health.data.limits[0]), repo: 'widgetshop' });
  p.lanes.data.records.push({ ...clone(p.lanes.data.records[0]), repo: 'widgetshop' });
  p.cost.data.cards.perCard.push({ ...clone(p.cost.data.cards.perCard[0]), repo: 'widgetshop', card: 'cw-6', issue: 106, title: 'Widgetshop cost' });
  p.metrics.data.records.push({ ...clone(p.metrics.data.records[0]), repo: 'widgetshop' });
  p.metrics.data.cards.push({ ...clone(p.metrics.data.cards[0]), repo: 'widgetshop', card: 'cw-7', issue: 107, title: 'Widgetshop metric' });
  return d;
}

// Bug it catches (#4539): Release and Diff Scan kept projects: 'each', showing the excluded project when Show picked
// one project, and showing the other project when the picked project did not release with Conveyor.
test('Show filter: Release and Diff Scan show only the picked project, sort at All projects, and say when one does not release', () => {
  const d = twoProjectsData();
  const w = v2({ query: '?tab=overview&view=release' });
  deliver(w, d);
  // All projects: both projects are drawn, and psort=1 sorts them by project name.
  assert.deepEqual(Array.from(panel(w, 'release').querySelectorAll('.release-record'), (el) => el.dataset.project), ['widgetshop', 'sample']);
  coreOf(w).setProjectSort(true);
  assert.deepEqual(Array.from(panel(w, 'release').querySelectorAll('.release-record'), (el) => el.dataset.project), ['sample', 'widgetshop']);
  // Show at sample: no widgetshop text on Release or Diff Scan.
  showAt(w, 'sample');
  assert.doesNotMatch(panel(w, 'release').textContent, /widgetshop/i);
  assert.match(panel(w, 'release').textContent, /sample/);
  const scan = shown(w, 'release-diffscan');
  assert.doesNotMatch(scan.textContent, /widgetshop/i);
  assert.match(scan.textContent, /sample-warn/);
  assert.equal(panel(w, 'release-diffscan').querySelector('.panel-count')?.textContent || $(w, '#page-title + .panel-count').textContent, '1 warning');
  // Show at a project that does not release: exact sentence and no other project shown.
  const dNoRel = twoProjectsData({ sampleReleases: false, widgetReleases: true });
  next(w, dNoRel);
  assert.match(flat(panel(w, 'release-diffscan')), /sample does not release with Conveyor\./);
  assert.doesNotMatch(panel(w, 'release-diffscan').textContent, /widgetshop/i);
  const rel = shown(w, 'release');
  assert.match(flat(rel), /sample does not release with Conveyor\./);
  assert.doesNotMatch(rel.textContent, /widgetshop/i);
});

// Bug it catches (#4539): #release-notes and Push & Checks release links left ?project= pointing at the excluded
// project, so opening the target project's release notes showed the wrong project.
test('Show filter: #release-notes and Push & Checks release link switch Show to the target project', async () => {
  const d = twoProjectsData();
  d.panels.release.data.records[0].release.drafts = ['2.1.0'];
  d.panels.release.data.records[0].release.next = '2.1.0';
  const w = v2({ query: '?tab=overview&view=release&project=sample&notesOf=widgetshop&notes=2.1.0#release-notes' });
  w.notesBody = () => ({ text: 'Widget notes.', source: 'draft' });
  deliver(w, d);
  await settle(); await settle();
  assert.equal(new URL(w.location.href).searchParams.get('project'), 'widgetshop');
  assert.ok(panel(w, 'release').querySelector('.release-record[data-project="widgetshop"] #release-notes'));
  assert.doesNotMatch(panel(w, 'release').textContent, /sample-warn|\bsample\b/);

  // Push & Checks releaseLink rewrites ?project= when Show excludes the link's repo.
  const w2 = v2({ query: '?tab=overview&view=push&project=sample' });
  deliver(w2, twoProjectsData());
  const pushView = w2.DASH_APP.use('board-push-view', { S: { ctx: coreOf(w2) } });
  const targetLink = pushView.releaseLink('widgetshop');
  assert.equal(new URL(targetLink.href).searchParams.get('project'), 'widgetshop');
  assert.equal(new URL(targetLink.href).searchParams.get('repo'), 'widgetshop');
  targetLink.dispatchEvent(new w2.MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }));
  assert.equal(new URL(w2.location.href).searchParams.get('project'), 'widgetshop');
  assert.equal(new URL(w2.location.href).searchParams.get('view'), 'release');
  assert.doesNotMatch(panel(w2, 'release').textContent, /sample-warn|\bsample\b/);
});

// Bug it catches (#4539): switching Show away from a project and back must keep its typed version, open changes fold
// and focus (on the Scope trigger).
test('Show filter: Release keeps typed version, open changes list and focus across filter changes', () => {
  const d = twoProjectsData();
  const w = v2({ query: '?tab=overview&view=release&project=sample' });
  deliver(w, d);
  const input = panel(w, 'release').querySelector('[data-field="version"]');
  input.value = '1.9.9';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  const fold = panel(w, 'release').querySelector('details.release-changes');
  fold.open = true;
  fold.dispatchEvent(new w.Event('toggle'));
  showAt(w, 'widgetshop');
  assert.doesNotMatch(panel(w, 'release').textContent, /sample/);
  assert.equal(w.document.activeElement, $(w, '#pill-scope'));
  showAt(w, 'sample');
  assert.equal(panel(w, 'release').querySelector('[data-field="version"]').value, '1.9.9');
  assert.equal(panel(w, 'release').querySelector('details.release-changes').open, true);
  assert.equal(w.document.activeElement, $(w, '#pill-scope'));
});

// Bug it catches (#4539): Presets on this machine rendered rows for excluded projects, and the Self-heals nav badge
// counted all projects instead of the project picked by Show.
test('Show filter: Presets hides other project rows and Self-heals badge counts only the picked project', () => {
  const d = twoProjectsData();
  const w = v2({ query: '?tab=rules&view=presets' });
  deliver(w, d);
  assert.equal($(w, '#nav-selfheals .nav-badge').textContent, '3');
  assert.deepEqual(Array.from(panel(w, 'rules-presets').querySelectorAll('.pre-projects tbody tr'), (tr) => tr.dataset.repo), ['sample', 'widgetshop']);
  showAt(w, 'sample');
  assert.equal($(w, '#nav-selfheals .nav-badge').textContent, '1');
  assert.deepEqual(Array.from(panel(w, 'rules-presets').querySelectorAll('.pre-projects tbody tr'), (tr) => tr.dataset.repo), ['sample']);
  assert.doesNotMatch(panel(w, 'rules-presets').textContent, /widgetshop/i);
  assert.equal(panel(w, 'rules-presets').querySelector('.pre-card[data-preset="bash"] .pre-used').textContent, '1 other project');
  showAt(w, 'widgetshop');
  assert.equal($(w, '#nav-selfheals .nav-badge').textContent, '2');
  assert.deepEqual(Array.from(panel(w, 'rules-presets').querySelectorAll('.pre-projects tbody tr'), (tr) => tr.dataset.repo), ['widgetshop']);
  assert.equal(panel(w, 'rules-presets').querySelector('.pre-card[data-preset="solo"] .pre-used').textContent, '1 other project');
  // Same with a cut snapshot holding healsSummary only (no heals list loaded yet).
  const dCut = twoProjectsData();
  delete dCut.panels.declined.data.heals;
  next(w, dCut);
  assert.equal($(w, '#nav-selfheals .nav-badge').textContent, '2');
  showAt(w, 'sample');
  assert.equal($(w, '#nav-selfheals .nav-badge').textContent, '1');
  showAt(w, '');
  assert.equal($(w, '#nav-selfheals .nav-badge').textContent, '3');
});

// Bug it catches (#4539): any registered panel that ignores Show (e.g. projects: 'each' on Release or Diff Scan) leaks
// the excluded project's name when Show picks one project. Panels that show all projects on purpose are listed below.
test('Show filter: every registered panel hides the excluded project unless allowlisted', () => {
  const ALLOW_ALL_PROJECTS = new Map([
    ['machine-all', 'All projects limits apply to the whole machine, not one project.'],
    ['health', 'Health Status names projects that share one AI account.'],
    ['plan', 'The Plan picker can select another project without changing the Board filter.'],
  ]);
  const d = twoProjectsData();
  const w = v2({ query: '?tab=overview&view=active&project=sample' });
  deliver(w, d);
  const app = coreOf(w), errors = [], leaks = [];
  for (const [id] of app.modules) {
    if (ALLOW_ALL_PROJECTS.has(id)) continue;
    const p = shown(w, id);
    if (p.dataset.state === 'error') errors.push([id, p.textContent.slice(0, 160)]);
    if (/widgetshop/i.test(p.textContent)) leaks.push([id, p.textContent.slice(0, 160)]);
  }
  assert.deepEqual(errors, [], `panels failed to render when Show=sample: ${JSON.stringify(errors)}`);
  assert.deepEqual(leaks, [], `panels leaked excluded project "widgetshop" when Show=sample: ${JSON.stringify(leaks)}`);
});

// Bug it catches (#4613): Release step 2 showed devbox/ssh step chips instead of the GitHub Actions progress bar,
// machine-count chips, Open on GitHub, Stop, and failed file list with File fix cards.
test('Release: GitHub Actions run renders progress, machine chips, Open on GitHub, and File fix cards', async () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-30T10:00:00Z';
  const RUN_URL = 'https://github.com/example/app/actions/runs/777';
  Object.assign(r.release, { next: '1.24.0', drafts: ['1.24.0'], written: [] });
  r.suiteMachine = { kind: 'actions', machines: 12 };
  r.suites = [{
    kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: null,
    sha: 'a3f9c21000000000000000000000000000000000',
    suiteStarted: T,
    files: { done: 512, of: 782 },
    machine: { kind: 'actions', name: 'GitHub Actions (12 machines)', step: 'run', run: 777, url: RUN_URL, machines: 12, done: 7, running: 5, failed: 0 },
  }];
  const w = telemetryPage('release');
  deliver(w, d);
  const p = () => w.document.getElementById('panel-release');
  assert.match(p().textContent, /GitHub Actions.*a3f9c21/);
  assert.match(p().textContent, /512 of 782 files/);
  assert.match(p().textContent, /7 machines done/);
  assert.match(p().textContent, /5 running/);
  assert.match(p().textContent, /0 failed/);
  assert.equal(p().querySelector('.release-machine-steps'), null, 'no devbox/ssh step chips for GitHub Actions');
  const openRun = [...p().querySelectorAll('button')].find((b) => b.textContent.trim() === 'Open on GitHub');
  assert.deepEqual(openedBy(w, openRun), [[RUN_URL, '_blank', 'noopener']]);
  assert.ok(act(p(), 'release-stop'));

  // Bug it catches (#4613 E6): during non-suite open release phases (tagging/publishing), step 2 must not say "running on".
  const dTag = full(), rt = dTag.panels.release.data.records[0];
  Object.assign(rt.release, { next: '1.24.0', drafts: ['1.24.0'], written: [] });
  rt.suiteMachine = { kind: 'actions', machines: 12 };
  rt.suites = [{
    kind: 'release', step: 'release', version: '1.24.0', since: T, ended: null,
    sha: 'a3f9c21000000000000000000000000000000000',
    suiteResult: 'passed',
    machine: { kind: 'actions', name: 'GitHub Actions (12 machines)', step: 'done', run: 777, url: RUN_URL, machines: 12, done: 12, running: 0, failed: 0 },
  }];
  next(w, dTag);
  assert.doesNotMatch(p().querySelector('[data-step="full-suite"]').textContent, /GitHub Actions · running on/);
  assert.match(p().querySelector('[data-step="full-suite"]').textContent, /Done/);

  const dFail = full(), rf = dFail.panels.release.data.records[0];
  Object.assign(rf.release, { next: '1.24.0', drafts: ['1.24.0'], written: [] });
  rf.suiteMachine = { kind: 'actions', machines: 12 };
  rf.suites = [{
    kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: '2026-12-30T10:11:00Z',
    state: 'failed', sha: 'a3f9c21000000000000000000000000000000000',
    files: { done: 782, of: 782, failed: ['tests/layout.test.mjs', 'tests/panes.test.py'] },
    cases: ['tests/layout.test.mjs: one', 'tests/panes.test.py: two'],
    timedout: ['tests/panes.test.py: two'],
    alone: [
      { case: 'tests/layout.test.mjs: one', verdict: 'failed', runs: ['failed'], line: 'bad layout' },
      { case: 'tests/panes.test.py: two', verdict: 'failed', runs: ['failed'], line: 'Timed out' },
    ],
    machine: { kind: 'actions', name: 'GitHub Actions (12 machines)', step: 'done', run: 777, url: RUN_URL, machines: 12, done: 12, running: 0, failed: 2 },
  }];
  next(w, dFail);
  assert.match(p().textContent, /2 of 782 files failed/);
  assert.match(p().textContent, /tests\/layout\.test\.mjs failed again when it ran alone/);
  // Bug it catches (#4613 E5): timed-out cases in run.timedout must display "timed out" in step 2.
  assert.match(p().textContent, /tests\/panes\.test\.py timed out/);
  assert.match(p().textContent, /Blocked: the suite failed on a3f9c21/);
  const fix = act(p(), 'release-fixcards');
  assert.ok(fix, 'File fix cards button renders');
  fix.click(); fix.click();
  await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['fixcards', '1.24.0']);

  // Bug it catches (#4613 E7): when an earlier waitsOf() condition blocks step 3 (e.g. coverage map running),
  // actFail must not override Step 3's Blocked: text.
  const dCov = clone(dFail);
  dCov.panels.release.data.records[0].suites[0].coverage = 'running';
  next(w, dCov);
  assert.match(p().querySelector('[data-step="release"]').textContent, /Blocked: the run of 1\.24\.0 makes the coverage map/);
  assert.doesNotMatch(p().querySelector('[data-step="release"]').textContent, /Blocked: the suite failed on/);
});

// Bug it catches (#4645 E8): Stop must display Stopping instead of Starting while pending.
test('Release Stop displays Stopping instead of Starting while pending', async () => {
  const T = '2026-12-30T10:00:00Z';
  const d = full(), r = d.panels.release.data.records[0];
  Object.assign(r.release, { next: '1.24.0', drafts: ['1.24.0'], written: [] });
  r.suites = [{
    kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: null,
    sha: 'a3f9c21000000000000000000000000000000000',
    suiteStarted: T,
  }];
  const w = telemetryPage('release');
  const origFetch = w.fetch;
  let finish;
  w.fetch = (url, opt) => (opt?.method === 'POST'
    ? new Promise((resolve) => { finish = () => resolve({ ok: true, status: 200, text: () => Promise.resolve('OK') }); })
    : origFetch(url, opt));
  deliver(w, d);
  const stop = act(w.document.getElementById('panel-release'), 'release-stop');
  stop.click(); stop.click();
  assert.match(w.document.getElementById('panel-release').textContent, /Stopping/);
  assert.doesNotMatch(w.document.getElementById('panel-release').textContent, /Starting/);
  finish();
  await settle();
});

// Bug it catches (E5): release-actions.startFb omitted multiRepo: true, so acting on a second releasing project
// under All projects while currentRepo() returned another project dropped button state and popped a toast.
test('Release: startFb sets multiRepo so a second project keeps its button state', async () => {
  const d = full(), first = d.panels.release.data.records[0];
  first.release.drafts = [first.release.next];
  const beta = clone(first);
  beta.repo = 'beta';
  d.panels.release.data.records.push(beta);
  const w = telemetryPage('release', { query: '?tab=live&view=release&repo=sample' });
  deliver(w, d);
  await settle();
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'sample');
  w.replies = { control: new Promise(() => {}) };
  const betaCard = w.document.querySelectorAll('#panel-release .release-record')[1];
  const prep = act(betaCard, 'release-prep');
  prep.click(); prep.click();
  const modePick = betaCard.querySelector('[data-act="mode-parallel"], [data-act="mode-serial"]');
  assert.ok(modePick, 'modeAsk rendered for release-prep');
  modePick.click();
  await settle();
  const st = w.ACT_FEEDBACK.stateOf('release:beta:prep');
  assert.ok(st, 'release-actions.startFb started state for beta');
  assert.equal(st.multiRepo, true, 'release-actions.startFb sets multiRepo: true');
});
