// SPDX-License-Identifier: Apache-2.0
// The Release panel's suite question (panels/release.js modeAsk()): the machine chosen in one question is no part of
// the next one. The panel's rules that use no page: dashboard-logic.release.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, cases, act, settle, next, clone, cssAt } from './dashboard-view.helpers.mjs';
import { telemetryPage } from './dashboard-view.ct2-helpers.mjs';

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
  assert.equal(act(p(), 'release-skip').disabled, false, 'skip answered: Release without tests is on again');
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
