// SPDX-License-Identifier: Apache-2.0
// The Release panel's suite question (panels/release.js modeAsk()): the machine chosen in one question is no part of
// the next one. The panel's rules that use no page: dashboard-logic.release.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, cases, act, settle, next } from './dashboard-view.helpers.mjs';
import { telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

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

// Bug it catches: Release anyway showed over a failed prep on main's head while that ended run still held the release
// lock (closing: hostfinish() in release-prep.sh), so its click sent a release that the held lock refused. The case
// above shows Release anyway for the same run with no closing.
test('Release: Release anyway waits while the failed run still holds the release lock', () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-01T10:00:00Z';
  Object.assign(r.release, { written: ['1.3.0'], drafts: [] });
  r.suites = [{ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: T, state: 'failed', sha: r.release.head, machine: null,
    files: { failed: ['a.test.sh'] }, cases: ['a.test.sh: one case'], closing: true }];
  const w = telemetryPage('release');
  deliver(w, d);
  assert.equal(act(w.document.getElementById('panel-release'), 'release-anyway'), null, 'failed prep on the head, closing: true: no Release anyway');
});
