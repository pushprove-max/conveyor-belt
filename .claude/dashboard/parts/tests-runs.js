// SPDX-License-Identifier: Apache-2.0
// The Tests page's words for what ran a run of a test file (the snapshot's tests part: a file's runs and lastRun),
// rules that use nothing of the page (window.DASH_TESTS_RULES): panels/tests.js's runBy (the Timeline, the Optimize
// preview's Last runs) and parts/tests-rows.js (Last run took on hover) read them. Tested with no page in
// dashboard-logic.ct2-tests.test.mjs.
(() => {
  'use strict';
  // The kind of a run: "whole suite", "run by hand" (a line of suiteruns.jsonl with how "hand": a run of chosen files),
  // "test-speed survey" (#1036: a time the survey saved, no card ran it), else null (a card's run).
  const runKind = (r) => (!r || typeof r !== 'object' ? null : r.whole === true ? 'whole suite' : r.hand === true ? 'run by hand'
    : r.survey === true ? 'test-speed survey' : null);
  // What ran a run, in words (#130): a whole-suite run or a run by hand with its result, a survey time, or the card's
  // issue; never a card's id, nor "card null".
  function runBy(r) {
    const k = runKind(r);
    if (k === 'whole suite' || k === 'run by hand') return `${k}${r.result === 'fail' ? ', failed' : r.result === 'ok' ? ', passed' : ''}`;
    return k || (r && Number.isFinite(r.issue) ? `card #${r.issue}` : 'a card');
  }
  window.DASH_TESTS_RULES = { runKind, runBy };
})();
