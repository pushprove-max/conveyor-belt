// SPDX-License-Identifier: Apache-2.0
// The Release panel's suite question (panels/release.js modeAsk()): the machine chosen in one question is no part of
// the next one. The panel's rules that use no page: dashboard-logic.release.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, cases, act } from './dashboard-view.helpers.mjs';
import { telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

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
