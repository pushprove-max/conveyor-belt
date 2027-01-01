// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Live Floor -> Release remote checks (panels/release.js, parts/board-push-view.js):
// Step 2 pre-suite red stop notice, Step 3 candidate status (pending, red, identical-tree landing parent,
// unconfigured, unknown), non-https link safety, two-click Release action, and Release without tests copy/skip.
import assert from 'node:assert/strict';
import { deliver, next, full, cases, act, settle, cssAt, openedBy } from './dashboard-view.helpers.mjs';
import { telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const PARENT_SHA = 'a3f9c21000000000000000000000000000000001';
const MERGE_SHA = '91d0b44000000000000000000000000000000002';
const RUN_URL = 'https://github.com/example/app/actions/runs/1002';
const GREEN_URL = 'https://github.com/example/app/actions/runs/1003';
const T = '2026-12-30T10:00:00Z';

const ci = (o = {}) => ({
  mode: 'on', sha: PARENT_SHA, names: ['ci-gate'], state: 'red',
  reason: 'ci-gate failed', url: RUN_URL, checks: [], unpushed: 0, ...o,
});

function releaseData(mutate) {
  const d = full();
  const r = d.panels.release.data.records[0];
  r.url = 'https://github.com/example/app';
  Object.assign(r.release, { releases: true, tag: 'v1.23.0', next: '1.24.0', head: PARENT_SHA, written: ['1.24.0'], drafts: [] });
  r.suites = [];
  mutate(r, d);
  return d;
}

function showRelease(mutate) {
  const w = telemetryPage('release');
  deliver(w, releaseData(mutate));
  return { w, p: () => w.document.getElementById('panel-release') };
}

// Bug caught: Release Step 2 did not display the pre-suite red stop notice or duplicated raw refusal lines.
test('Release Step 2: shows Stopped chip, pre-suite red stop notice, remote checks strip, and View failed run link', () => {
  const { p } = showRelease((r) => {
    r.remoteCi = ci({ state: 'red', url: RUN_URL });
    r.suites = [{
      kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: T, state: 'refused', sha: null, machine: null,
      reasons: [`refused before the suite; remote CI is red: ci-gate failed (${RUN_URL})`],
    }];
  });
  const s2 = p().querySelector('[data-step="full-suite"]');
  assert.ok(s2);
  assert.equal(s2.dataset.state, 'failed');
  assert.match(s2.querySelector('.section-head .chip').textContent, /Stopped/);
  const note = s2.querySelector('.bad-note');
  assert.ok(note);
  assert.match(note.textContent, /Release prep stopped before running the suite\. Remote check ci-gate failed on a3f9c21\./);
  const strip = s2.querySelector('.ci-strip');
  assert.ok(strip);
  assert.equal(strip.dataset.ci, 'red');
  assert.match(strip.textContent, /turn Checks after a push off in Rules/);
  const link = strip.querySelector('a.ci-link');
  assert.equal(link.textContent, 'View failed run');
  assert.equal(link.getAttribute('href'), RUN_URL);
  assert.equal(s2.querySelector('.release-reasons'), null, 'raw CI refusal is not duplicated');
});

// Bug caught: Release Step 3 hid identical-tree landing parent acceptance, dropped check links on pending/red,
// rendered extra chrome for unconfigured projects, or showed Passed on unknown SSH snapshots.
test('Release Step 3: shows candidate remote check states, identical-tree landing parent, and link safety', () => {
  // Identical-tree landing parent match
  const lp = showRelease((r) => {
    r.release.head = MERGE_SHA;
    r.remoteCi = ci({
      sha: MERGE_SHA, state: 'missing', url: '',
      landingParent: { sha: PARENT_SHA, state: 'green', url: GREEN_URL, identicalTree: true },
    });
    r.suites = [{ kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: T, state: 'passed', sha: MERGE_SHA, moved: false, machine: null }];
  });
  const lpStrip = lp.p().querySelector('[data-step="release"] .ci-strip');
  assert.ok(lpStrip);
  assert.equal(lpStrip.dataset.ci, 'green');
  assert.match(lpStrip.textContent, /ci-gate passed on landing parent a3f9c21 \(identical tree to merge commit 91d0b44\)\./);
  assert.equal(lpStrip.querySelector('a.ci-link').getAttribute('href'), GREEN_URL);
  assert.equal(lpStrip.querySelector('a.ci-link').textContent, 'View run');

  // Pending with empty URL falls back to commit checks page
  const pend = showRelease((r) => {
    r.remoteCi = ci({ state: 'pending', url: '' });
    r.suites = [{ kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: T, state: 'passed', sha: PARENT_SHA, moved: false, machine: null }];
  });
  const s3Pend = pend.p().querySelector('[data-step="release"]');
  assert.match(s3Pend.querySelector('.section-head .chip').textContent, /Waiting on checks/);
  assert.match(s3Pend.querySelector('.info-note').textContent, /Not released\. Remote check ci-gate is still running on a3f9c21\./);
  assert.equal(s3Pend.querySelector('.ci-strip a.ci-link').getAttribute('href'), `https://github.com/example/app/commit/${PARENT_SHA}`);

  // Non-https URL on pending is rejected
  const bad = showRelease((r) => {
    r.remoteCi = ci({ state: 'pending', url: 'javascript:alert(1)' });
  });
  assert.equal(bad.p().querySelector('[data-step="release"] a.ci-link'), null);

  // Unconfigured renders no remote checks strip
  const unc = showRelease((r) => { r.remoteCi = { mode: 'unconfigured' }; });
  assert.equal(unc.p().querySelector('.ci-strip'), null);

  // Unknown snapshot shows Unknown, never Passed
  const unk = showRelease((r) => { r.remoteCi = { mode: 'unknown', state: 'unknown', reason: 'remote CI status is unavailable' }; });
  const unkStrip = unk.p().querySelector('[data-step="release"] .ci-strip');
  assert.equal(unkStrip.dataset.ci, 'unknown');
  assert.match(unkStrip.textContent, /Unknown/);
  assert.doesNotMatch(unkStrip.textContent, /Passed/);
});

// Bug caught: Release button stopped sending the existing release-run command on pending checks, or Release without tests
// omitted the disclosure that it skips the local full suite, remote checks and the deployment test.
test('Release Step 3: two-click Release stays clickable and Release without tests sends skip with full disclosure', async () => {
  const { w, p } = showRelease((r) => {
    r.remoteCi = ci({ state: 'pending', url: RUN_URL });
    r.suites = [{ kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: T, state: 'passed', sha: PARENT_SHA, moved: false, machine: null }];
  });
  const s3 = p().querySelector('[data-step="release"]');
  const relBtn = s3.querySelector('button[data-act="release"]');
  assert.equal(relBtn.disabled, false, 'Release button stays clickable on pending remote checks');
  assert.equal(relBtn.textContent, 'Release 1.24.0');
  assert.match(s3.querySelector('.release-skip-note').textContent, /Release without tests skips the local full suite, remote checks and the deployment test\./);
  assert.ok(s3.querySelector('button[data-act="release-skip"]'), 'Release without tests sits inside Step 3');

  relBtn.click();
  await settle();
  assert.equal(w.posts.length, 0);
  relBtn.click();
  await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(w.posts[0].body.action, 'release-run');
  assert.deepEqual(w.posts[0].body.args, ['1.24.0']);

  const skipBtn = act(p(), 'release-skip');
  skipBtn.click();
  await settle();
  skipBtn.click();
  await settle();
  assert.equal(w.posts.length, 2);
  assert.equal(w.posts[1].body.action, 'release-run');
  assert.deepEqual(w.posts[1].body.args, ['skip', '1.24.0']);
});

// Bug caught: a release that waited on its deployment test, or that the test refused, showed no workflow, GitHub run,
// jobs or outcome, and its refusal stood under the full suite, which had passed.
// The step stands before Release, as in the approved mockup. Bug caught: it had a run number and a job line that the
// mockup does not have, and the count of jobs after the test had ended.
test('Release, Deployment test step: shows the test of the run, while it runs and once it failed', () => {
  const deploy = { workflow: '.github/workflows/deploy.yml', sha: PARENT_SHA, runId: '1002', url: RUN_URL, status: 'running', done: 1, of: 2, job: 'staging', step: 'Deploy', startedAt: Date.parse(T) / 1000, ended: null };
  const run = { kind: 'release', step: 'release', version: '1.24.0', since: T, ended: null, state: 'running', suiteResult: 'passed', sha: PARENT_SHA, machine: null, reasons: [] };
  const shown = (o, d) => {
    const { w, p } = showRelease((r) => { r.deployWorkflow = deploy.workflow; r.suites = [{ ...run, ...o, deploy: { ...deploy, ...d } }]; });
    const sd = p().querySelector('[data-step="deployment-test"]');
    const github = [...sd.querySelectorAll('.release-tools button')].find((b) => b.textContent === 'Open on GitHub');
    return { p, sd, rel: p().querySelector('[data-step="release"]'), chip: sd.querySelector('.section-head .chip').textContent, opened: openedBy(w, github) };
  };
  const on = shown({}, {});
  assert.deepEqual([...on.p().querySelectorAll('.release-steps .step-name')].map((x) => x.textContent),
    ['1. Release notes', '2. Full test suite', '3. Deployment test', '4. Release']);
  assert.equal(on.sd.dataset.state, 'now');
  assert.match(on.chip, /In progress/);
  assert.match(on.sd.querySelector('.release-line').textContent, /^deploy\.yml · running on a3f9c21 · .* so far$/);
  assert.equal(on.sd.querySelector('.num').textContent, '1 of 2 jobs');
  assert.doesNotMatch(on.sd.textContent, /staging|1002/);
  assert.deepEqual(on.opened, [[RUN_URL, '_blank', 'noopener']]);
  assert.ok(on.sd.querySelector('[data-act="release-stop"]'), 'Stop is in the step');
  assert.equal(on.p().querySelectorAll('[data-act="release-stop"]').length, 1);
  assert.equal(on.p().querySelector('[data-step="full-suite"]').dataset.state, 'done');
  assert.equal(on.p().querySelector('[data-step="full-suite"] .section-head .chip').textContent, 'Passed');
  assert.match(on.rel.textContent, /Blocked: the deployment test is running/);

  const reason = `the deployment test failed on a3f9c2100000 (job staging, step Deploy): ${RUN_URL}`;
  const red = shown({ ended: T, state: 'refused', reasons: [reason] }, { status: 'failed', done: 2, ended: '2026-12-30T10:07:00Z' });
  assert.equal(red.sd.dataset.state, 'failed');
  assert.match(red.sd.querySelector('.release-line').textContent, /^deploy\.yml · a3f9c21 · 7 min[^·]*$/);
  assert.equal(red.sd.querySelector('.num'), null);
  assert.equal(red.sd.querySelector('.release-reasons').textContent, 'staging failed at "Deploy"');
  assert.deepEqual(red.opened, [[RUN_URL, '_blank', 'noopener']]);
  assert.match(red.rel.textContent, /Blocked: the deployment test failed on a3f9c21/);
  assert.equal(red.p().querySelector('[data-step="full-suite"] .release-reasons'), null);
  // Bug caught: the release said Ready to release, in green, over a Release that waits for the failed test.
  const status = red.p().querySelector('[data-figure="status"]');
  assert.equal(status.textContent, 'Deployment test failed');
  assert.ok(status.classList.contains('chip-bad'));

  // A release that was killed leaves the record running: no result is known.
  assert.match(shown({ ended: T, state: 'stopped' }, {}).chip, /Not known/);
});

// Bugs caught: a failed deployment test had no way on in its step; a press sent another command than its button names;
// Run it again showed with no workflow chosen, where the host refuses it; Release stayed on beside it; File a fix card
// did not name the test shown, so a late press filed cards of a later failure; with the workflow cleared, the panel kept
// the fourth step, or said that the test blocks Release and that the next release runs it again, or hid why the last
// release was refused; the buttons had another order or emphasis than
// scene 7 of the approved mockup, "The deployment test fails".
test('Release, Deployment test step: a failed test has File a fix card and Run it again', async () => {
  const failed = (workflow) => showRelease((r) => {
    r.deployWorkflow = workflow;
    r.suites = [{ kind: 'release', step: 'release', version: '1.24.0', since: T, ended: T, state: 'refused', suiteResult: 'passed', sha: PARENT_SHA, machine: null,
      reasons: ['the deployment test failed on a3f9c2100000 (job staging, step Deploy)'],
      deploy: { workflow: '.github/workflows/deploy.yml', sha: PARENT_SHA, conveyorRun: 'release-1.24.0-4242-20261230T100000Z', runId: '1002', url: RUN_URL, status: 'failed', done: 2, of: 2, job: 'staging', step: 'Deploy', startedAt: Date.parse(T) / 1000, ended: T } }];
  });
  const { w, p } = failed('.github/workflows/deploy.yml');
  const tools = p().querySelector('[data-step="deployment-test"] .release-tools');
  assert.deepEqual([...tools.children].map((x) => x.textContent), ['File a fix card', 'Run it again', 'Open on GitHub']);
  // The drawn look, not the classes: each button is as the mockup's plain button of its class until its first click.
  const sheet = w.document.createElement('style');
  sheet.textContent = cssAt(1280);
  w.document.head.append(sheet);
  const look = (b) => { const s = w.getComputedStyle(b); return [s.borderTopStyle, s.borderTopWidth, s.borderTopColor, s.color, s.backgroundColor]; };
  const plain = (cls, pressed = 'false') => { const b = w.document.createElement('button'); b.className = cls; b.setAttribute('aria-pressed', pressed); w.document.body.append(b); const l = look(b); b.remove(); return l; };
  const armed = plain('btn btn-cost', 'true');
  const drawn = [...tools.children].map(look), approved = ['btn btn-primary', 'btn btn-quiet', 'btn btn-quiet'].map((cls) => plain(cls));
  assert.notDeepEqual(approved[0], approved[1], 'the style sheet is read');
  assert.deepEqual(drawn, approved);
  const rel = p().querySelector('[data-step="release"]');
  assert.equal(rel.querySelector('[data-act="release"]').disabled, true);
  assert.match(rel.textContent, /Blocked: the deployment test failed on a3f9c21(?!\. The next)/);
  for (const [name, args] of [['deploy-fixcard', ['fixcards', '1.24.0', 'deploy', 'release-1.24.0-4242-20261230T100000Z']], ['deploy-again', ['deploy', 'again', '1.24.0']]]) {
    const n = w.posts.length;
    act(p(), name).click();
    await settle();
    assert.equal(w.posts.length, n, `${name}: the first click sends nothing`);
    assert.deepEqual(look(act(p(), name)), armed, `${name}: the first click shows that a second one is needed`);
    act(p(), name).click();
    await settle();
    assert.equal(w.posts.length, n + 1);
    assert.equal(w.posts.at(-1).body.action, 'release-run');
    assert.deepEqual(w.posts.at(-1).body.args, args);
  }

  const cleared = failed(null).p();
  assert.deepEqual([...cleared.querySelectorAll('.release-steps .step-name')].map((x) => x.textContent), ['1. Release notes', '2. Full test suite', '3. Release']);
  assert.equal(cleared.querySelector('[data-act="deploy-again"]'), null);
  assert.equal(cleared.querySelector('[data-figure="status"]').textContent, 'Ready to release');
  assert.match(cleared.querySelector('[data-step="release"] .release-reasons').textContent, /^the deployment test failed on a3f9c2100000/);
  assert.equal(cleared.querySelector('[data-step="release"] [data-act="release"]').disabled, false);
  assert.doesNotMatch(cleared.textContent, /Blocked: the deployment test|The next release runs it again/);
});

// Bug caught: a project that chose no deployment test showed a fourth step.
test('Release: with no deployment test chosen there are three steps', () => {
  const { p } = showRelease(() => {});
  assert.deepEqual([...p().querySelectorAll('.release-steps .step-name')].map((x) => x.textContent), ['1. Release notes', '2. Full test suite', '3. Release']);
});

// Bugs caught: a workflow cleared while its test ran left the project with four steps; with three, the running test lost
// its GitHub link and its count of jobs. The release still waits for that test, so Release shows it and one Stop stays.
test('Release: a workflow cleared while its deployment test runs leaves three steps, its link, its jobs and one Stop', () => {
  const { w, p } = showRelease((r) => {
    r.deployWorkflow = null;
    r.suites = [{ kind: 'release', step: 'release', version: '1.24.0', since: T, ended: null, state: 'running', suiteResult: 'passed', sha: PARENT_SHA, machine: null, reasons: [],
      deploy: { workflow: '.github/workflows/deploy.yml', sha: PARENT_SHA, runId: '1002', url: RUN_URL, status: 'running', done: 1, of: 2, job: '', step: '', startedAt: Date.parse(T) / 1000, ended: null } }];
  });
  assert.deepEqual([...p().querySelectorAll('.release-steps .step-name')].map((x) => x.textContent), ['1. Release notes', '2. Full test suite', '3. Release']);
  assert.equal(p().querySelectorAll('[data-act="release-stop"]').length, 1);
  const rel = p().querySelector('[data-step="release"]');
  assert.match(rel.textContent, /Blocked: the deployment test is running/);
  assert.match(rel.querySelector('[data-figure="deploy"]').textContent, /^deploy\.yml · running on a3f9c21 · .* so far$/);
  assert.equal(rel.querySelector('.num').textContent, '1 of 2 jobs');
  const github = [...rel.querySelectorAll('.release-tools button')].find((b) => b.textContent === 'Open on GitHub');
  assert.deepEqual(openedBy(w, github), [[RUN_URL, '_blank', 'noopener']]);
});

// Bug caught: Stop and Open on GitHub stand in another step once the workflow is cleared, or chosen again, while the test
// runs; the refresh took the focused one out of the page and left the keyboard on no button, or on another one.
for (const label of ['Stop', 'Open on GitHub']) {
  test(`Release: ${label} keeps the keyboard focus when the workflow is cleared and chosen again while the test runs`, () => {
    const workflow = '.github/workflows/deploy.yml';
    const draw = (chosen) => (r) => {
      r.deployWorkflow = chosen;
      r.suites = [{ kind: 'release', step: 'release', version: '1.24.0', since: T, ended: null, state: 'running', suiteResult: 'passed', sha: PARENT_SHA, machine: null, reasons: [],
        deploy: { workflow, sha: PARENT_SHA, runId: '1002', url: RUN_URL, status: 'running', done: 1, of: 2, job: '', step: '', startedAt: Date.parse(T) / 1000, ended: null } }];
    };
    const { w, p } = showRelease(draw(workflow));
    const button = () => [...p().querySelectorAll('button')].find((b) => b.textContent === label);
    const inTest = () => !!button().closest('[data-step="deployment-test"]');
    assert.ok(inTest());
    button().focus();
    for (const chosen of [null, workflow]) {
      next(w, releaseData(draw(chosen)));
      assert.equal(inTest(), chosen !== null);
      assert.equal(w.document.activeElement, button());
    }
  });
}

// Bugs caught: a project with a workflow chosen showed no deployment test until a release ran one; Release anyway
// promised no new run, though it starts the deployment test.
test('Release, Deployment test step: shows before any run, and Release anyway names the test', () => {
  const { p } = showRelease((r) => {
    r.deployWorkflow = '.github/workflows/deploy.yml';
    r.suites = [{ kind: 'release', step: 'release-prep', version: '1.24.0', since: T, ended: T, state: 'failed', suiteResult: 'failed', failed: 1, cases: ['a'], sha: PARENT_SHA, machine: null, reasons: [] }];
  });
  assert.match(p().querySelector('[data-step="deployment-test"] .release-line').textContent, /^deploy\.yml · runs after the suite$/);
  act(p(), 'release-anyway').click();
  assert.match(p().textContent, /with no new suite run\. The deployment test must still pass/);
});

// Bug caught: reasonsList() called text.fill() without known paths, so a refusal reason naming a file and line
// (vendor/a.js:3: email) threw TypeError in lineUrl() and stopped the Release panel from drawing.
test('Release Step 3: draws a refusal reason naming a file and line as a repository link', () => {
  const { p } = showRelease((r) => {
    r.suites = [{
      kind: 'release', step: 'release', version: '1.24.0', since: T, ended: T, state: 'refused', sha: PARENT_SHA, machine: null,
      reasons: ['vendor/a.js:3: email'],
    }];
  });
  const s3 = p().querySelector('[data-step="release"]');
  assert.ok(s3);
  const item = s3.querySelector('.release-reasons li.reason');
  assert.ok(item);
  assert.equal(item.textContent, 'vendor/a.js:3: email');
  const line = item.querySelector('.why-line');
  assert.ok(line);
  const link = line.querySelector('a.why-at');
  assert.ok(link);
  assert.equal(link.getAttribute('href'), 'https://github.com/example/app/blob/HEAD/vendor/a.js#L3');
  assert.equal(link.textContent, 'vendor/a.js:3');
});
