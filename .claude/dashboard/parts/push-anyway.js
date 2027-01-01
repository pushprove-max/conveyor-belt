// SPDX-License-Identifier: Apache-2.0
// When Push anyway (`push-anyway`, actions.json) is offered and what its second press says: the one source of both for
// the Board (parts/board-push.js, parts/needs-ask.js), the /pulse page (parts/units-actions.js) and the Pulse pane
// (hooks/actions.ts). The Board loads this file with the panel files' parts (panels/index.js DASH_PARTS), pulse.html by
// its own line, and the pane imports it. It sets DASH_PUSH_ANYWAY on the global object, as it uses nothing of the page.
(() => {
  'use strict';
  // The stages of a push that Push anyway can stop (pushing() in conveyor/lib/push.sh): all before `git push` sends the
  // commits. Its pre-push hook can run tests, and `git push` sends nothing until the hook ends.
  const BEFORE = ['worktree', 'choosing', 'checking', 'tests', 'retry', 'search', 'ready', 'hook'];
  const names = (v) => (Array.isArray(v) ? v.filter((x) => typeof x === 'string' && x) : []);
  // Whether s can be the path of a test file, not the name of a case or a job. parts/failed-tests.js reads it too.
  const isFilePath = (s) => typeof s === 'string' && !/\s/.test(s) && /(?:\/|\.[a-z0-9]{1,8}$)/i.test(s);
  // The test file of a suite's failed case c: its own file (fullunits(), conveyor/lib/fulllimit.sh), or, with none known
  // (null), its name, whole. A record that an older engine saved has no file key: its "<file>: <case>" is read by the
  // path check.
  const fileOf = (c) => {
    if (c?.file !== undefined) return c.file ?? c.case;
    const file = typeof c?.case === 'string' ? c.case.split(': ')[0] : null;
    return isFilePath(file) ? file : c?.case;
  };
  // The failed test files of a suite's cases, each once. A flaky case passed its rerun, so it names no file (as the red
  // of wholerun(), conveyor/lib/fulltest.sh).
  const suiteFiles = (cases) => [...new Set(names((Array.isArray(cases) ? cases : []).filter((c) => c?.verdict !== 'flaky').map(fileOf)))];
  // What a second press does. count: the landed commits that wait (null: not known); failed: the failed test files;
  // ended: whether the tests came to an end.
  function ask(count, failed, ended) {
    const files = names(failed);
    return `push ${Number.isInteger(count) ? `${count} landed ${count === 1 ? 'commit' : 'commits'}` : 'what landed'} with no tests.`
      + (files.length ? ` Failed tests: ${files.join(', ')}.` : ended ? ' The last push names no failed test.' : '')
      + (ended ? '' : ' The tests did not end.');
  }
  const ms = (t) => { const v = typeof t === 'string' ? Date.parse(t) : NaN; return Number.isNaN(v) ? null : v; };
  // Whether red run x's commit can hold a landing of un (unpushed: {sha, since}). The Board cannot see that commit's
  // history, so it says no only when each landing landed after the run started (x.started, falling back to x.time when
  // absent). A landing that is the run's commit, or that landed before that cutoff, can be in it; a time not known
  // counts as can.
  const runHolds = (x, un) => {
    const at = ms(x.started) ?? ms(x.time);
    return un.some((u) => (typeof x.sha === 'string' && u?.sha === x.sha) || at === null || !(ms(u?.since) > at));
  };
  // Whether red run x holds landed commits back: a failed action run, or one of Push landed that did not end (cut at its
  // time limit, or an error: it never started its push), landed commits in un that its commit can hold (runHolds) and
  // a configured full test command. A run under way changes nothing: Run full test suite pushes nothing, and offer reads
  // the suite of Push landed first.
  // A red run that pushed all the same (fullheld, conveyor/lib/fulllimit.sh) holds nothing back.
  const canAnyway = (x, f, un) => Boolean(x && x.kind === 'run' && x.pushed?.ok !== true
    && (x.state === 'failed' || (x.push === true && ['cut', 'error'].includes(x.state))) && Array.isArray(un) && runHolds(x, un) && f && f.command === true);
  // The commit that a press pushes (push-anyway --at): the newest landing that the page shows. A card that landed since
  // is not in the words of the press, and the engine then refuses it. un is in the order the cards landed.
  const newest = (un) => { const sha = Array.isArray(un) ? un[un.length - 1]?.sha : null; return typeof sha === 'string' && sha ? sha : null; };
  // { ask: those words, at: that commit }, or null when Push anyway is not offered. unpushed, pushing, last and error:
  // the snapshot's health.unpushed, pushing, pushLast and pushError; fullTest: the snapshot's fullTest.
  function offer({ unpushed, pushing, last, error, fullTest }) {
    const at = newest(unpushed), count = at && unpushed.length, say = (failed, ended) => ({ ask: ask(count, failed, ended), at });
    if (!at || pushing?.unknown) return null;
    if (pushing && (pushing.stale === true || (pushing.by !== 'anyway' && BEFORE.includes(pushing.stage))))
      return say(pushing.files?.failed, false);
    if (pushing) return null;
    // Push landed runs the full suite before it starts its push.
    if (fullTest?.running?.how === 'push') return say(fullTest.running.counts?.files?.failed, false);
    const suite = canAnyway(fullTest?.last, fullTest, unpushed) ? suiteFiles(fullTest.last.cases) : null;
    const suiteEnded = !suite || fullTest.last.state === 'failed';
    const both = (files) => [...new Set([...names(files), ...(suite || [])])];
    if (last && last.ok !== true) {
      // The failure of the last push, or, when the last one started none, of the push before it.
      const same = error && (last.started === false || error.sha === last.sha) ? error : null;
      const failed = names(same?.failedChecks);
      return say(both(failed.length ? failed : [last.check]), suiteEnded && !last.stopped && same?.kind !== 'timeout');
    }
    if (error) return say(both(names(error.failedChecks).length ? error.failedChecks : [error.check]), suiteEnded && error.kind !== 'timeout');
    return suite && say(suite, suiteEnded);
  }
  globalThis.DASH_PUSH_ANYWAY = { ask, offer, runHolds, canAnyway, isFilePath };
})();
