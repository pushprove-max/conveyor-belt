// SPDX-License-Identifier: Apache-2.0
// The Tests page's words for what ran a run of a test file (the snapshot's tests part: a file's runs and lastRun),
// rules that use nothing of the page (window.DASH_TESTS_RULES): panels/tests.js's runBy (the Timeline, the Optimize
// preview's Last runs) and parts/tests-rows.js (run kind on hover over Last run) read them; parts/tests-suite.js reads
// releaseLine (the Release Tier's line at the page's head) and spineOff (the Card Spine's warning), which
// parts/rules-spine.js reads too; parts/tests-rows.js reads mapOwn (the test map's state line and controls), and it and parts/tests-actions.js
// read optKey (an Optimize filing's row key); parts/tests-actions.js, panels/tests.js and parts/tests-mutation.js read
// runner (a file Optimize leaves out); parts/tests-actions.js reads autoRuleFields (what a rule's measure means);
// parts/tests-rows.js reads sortFiles (the table's sort); parts/tests-rows.js and panels/tests.js read spineSet / hollowIndex (marks indexes); panels/tests.js reads putBack (Put back's texts). Tested with
// no page in dashboard-logic.ct2-tests.test.mjs (optKey in dashboard-logic.tests-optkey.test.mjs, sortFiles in
// dashboard-logic.tests-sort.test.mjs).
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
  // The Release Tier's line (the snapshot's tests.releaseTier: {files, lastWhole, staleDays}, set with a Card Spine
  // only), with at, its lastWhole in ms as the Board's ctx.parse() reads it (null when there is none or it does not
  // read): {files, at, warn}, warn when at is null or over staleDays days before nowMs; null with no releaseTier.
  // doctor says the same (releasedoctor(), lib/spine.sh).
  function releaseLine(rt, at, nowMs) {
    if (!rt || typeof rt !== 'object' || !Number.isFinite(rt.files)) return null;
    const old = Number.isFinite(rt.staleDays) && at !== null && nowMs - at > rt.staleDays * 86400000;
    return { files: rt.files, at, warn: at === null || old };
  }
  // The Card Spine's warning (the snapshot's tests.spine, {files, runs}): its words while the Spine holds a file and runs
  // is false (the rule Skip the Test step is on, so no card's Test step runs it); else null. The Tests page head and
  // the Rules tab's Card Spine row both draw it.
  const SPINE_OFF = 'The Spine is set, but cards do not run it: Skip the Test step is on';
  function spineOff(sp) {
    return sp && typeof sp === 'object' && Array.isArray(sp.files) && sp.files.length > 0 && sp.runs === false ? SPINE_OFF : null;
  }
  // Whether the test map (the snapshot's testMap) is one the project keeps itself, which Conveyor does not make: its own.
  // A snapshot from an engine before own gave such a map as made with no made time (the engine reads no record of it)
  // and no tool, with toolWhy saying why; a map Conveyor made has its made time.
  function mapOwn(m) {
    if (!m || typeof m !== 'object') return false;
    if (typeof m.own === 'boolean') return m.own;
    return m.state === 'made' && m.made == null && !m.tool && typeof m.toolWhy === 'string';
  }
  // What tells one Optimize filing (an entry of a file's optimize) from another in the row keys of the Timeline and
  // Recent actions: its issue; for a card of no issue its entry's id, as two filed in one second share their time; in a
  // snapshot from before id, its card once picked; the time alone with neither.
  const optKey = (o) => o.issue ?? o.id ?? o.card ?? o.time;
  // Whether a test file of the snapshot is a runner (wholeOnly): its time is its files' time, so Optimize leaves it out,
  // in the row action, Optimize with this verdict and Bulk Optimize.
  const runner = (f) => !!f && typeof f === 'object' && f.wholeOnly === true;
  // What a saved auto-file rule's measure means for its row (parts/tests-actions.js autoRule()): ignored when budget
  // (testrules.sh skips it), else whether it is a count rule (flaky, failed: matches at its limit, uses Days, does not
  // use Runs in a row) and whether it has Least clock s (clock).
  function autoRuleFields(measure) {
    if (measure === 'budget') return { ignored: true, count: false, minClock: false,
      note: 'Ignored: no test file has a CPU budget, so this rule files no issue. Remove it, or set another measure, with conveyor.sh testrules on the build machine.',
      limitHelp: null, runsHelp: null };
    const count = measure === 'flaky' || measure === 'failed';
    return { ignored: false, count, minClock: measure === 'clock', note: null,
      limitHelp: count ? 'A file matches when its count in those days is 1 or more and is this limit or more.' : 'A file matches when its measure is over this limit.',
      runsHelp: count ? 'This rule does not use this setting.' : 'A file matches only when its last runs, this many, are all over the limit.' };
  }
  // The Tests table's files sorted by column key (parts/tests-rows.js shownOf()): up 1 for ascending, -1 for descending;
  // timed(f) whether a run timed file f, value(f) its value in the column. A file not timed has no value but its name and
  // its Mutants caught, which no run gives: a file with no value goes last either way. Equal values keep their order.
  function sortFiles(files, key, up, timed, value) {
    const by = (f) => (!['file', 'mutants'].includes(key) && !timed(f) ? null : value(f));
    return files.slice().sort((a, b) => {
      const x = by(a), y = by(b);
      if (x === null || y === null) return (x === null) - (y === null);
      return up * (typeof x === 'string' ? x.localeCompare(y) : x - y);
    });
  }
  // The texts of Put back (panels/tests.js) for flaky case c (`<file>: <case>`) of the snapshot's flaky list (flaky):
  // text, the button's own words; label, its aria-label; more, what the request and the result add. A flaky issue
  // bundled by area (flakyfile(), lib/flaky.sh) holds several cases, and Put back closes it, which puts back each of
  // them: so the button's own words, which a sighted reader sees before the click, name them all.
  function putBack(flaky, c) {
    const name = c.case.slice(c.case.indexOf(': ') + 2);
    const also = typeof c.issue !== 'number' ? [] : (Array.isArray(flaky) ? flaky : [])
      .filter((o) => !!o && typeof o === 'object' && o.issue === c.issue && typeof o.case === 'string' && o.case !== c.case)
      .map((o) => o.case).filter((x, i, a) => a.indexOf(x) === i);
    if (!also.length) return { text: `Put back a flaky case: ${name}`, label: `Put back the flaky case ${c.case}`, more: '' };
    const more = `, with the other cases of #${c.issue}: ${also.join(', ')}`;
    return { text: `Put back the ${also.length + 1} flaky cases of #${c.issue}: ${[name, ...also].join(', ')}`, label: `Put back the flaky case ${c.case}${more}`, more };
  }
  // Per-draw O(1) lookup indexes for Tests marks() (panels/tests.js, parts/tests-rows.js): spineSet holds the Card
  // Spine's file paths; hollowIndex maps each file to its first completed Judge action with an array hollow (empty
  // array included, so a cleared judge overrides snapshot f.hollow and hides older judges).
  function spineSet(spine) {
    const out = new Set();
    if (!spine || typeof spine !== 'object' || Array.isArray(spine) || !Array.isArray(spine.files)) return out;
    spine.files.forEach((x) => {
      if (x && typeof x === 'object' && !Array.isArray(x)) { const f = x.file; if (typeof f === 'string') out.add(f); }
    });
    return out;
  }
  function hollowIndex(acts) {
    const out = new Map();
    if (!Array.isArray(acts)) return out;
    acts.forEach((a) => {
      if (!a || typeof a !== 'object' || Array.isArray(a) || typeof a.id !== 'string' || a.action !== 'judge' || a.state !== 'done' || !Array.isArray(a.hollow)) return;
      const f = a.file;
      if (typeof f === 'string' && !out.has(f)) out.set(f, a);
    });
    return out;
  }
  const planSeconds = (s) => s == null ? null : Math.round(s * 1000) / 1000;
  function planFacts(a) {
    const cases = a.profile.cases;
    const cpu = cases.filter((c) => c.cpu != null).sort((x, y) => y.cpu - x.cpu);
    return {
      hot: [...new Set([...cases.slice(0, 5), ...cpu.slice(0, 5)])],
      elapsed: cases.length ? planSeconds(cases.reduce((sum, c) => sum + c.sec, 0)) : null,
      build: a.verdict === 'OPTIMIZE' && !a.built && ['APPROVE', 'REVISE'].includes(a.challengerNotes?.disposition),
      reason: a.slowOnPurpose || a.rootCause,
    };
  }
  function workShare({ runSec, waitSec }, wait = false) {
    if (!Number.isFinite(runSec) || !Number.isFinite(waitSec) || runSec + waitSec <= 0) return '';
    const work = Math.round(100 * runSec / (runSec + waitSec));
    return wait ? `${100 - work}% wait` : `${work}% work`;
  }
  // Compares a landed suite plan's recorded CPU saving (before.cpu - after.cpu) against the sum of SAVES on its filed
  // cards (tests-suite.js afterLine()). Returns null when either CPU total is missing.
  function suitePlanSaving(p) {
    const bCpu = p && p.before && Number.isFinite(p.before.cpu) ? p.before.cpu : null;
    const aCpu = p && p.after && Number.isFinite(p.after.cpu) ? p.after.cpu : null;
    if (bCpu === null || aCpu === null) return null;
    const filed = p.filed && typeof p.filed === 'object' && !Array.isArray(p.filed) ? p.filed : {};
    const filedKeys = Object.keys(filed).filter((k) => typeof filed[k] === 'string');
    const cardByN = new Map();
    for (const c of (Array.isArray(p.cards) ? p.cards : [])) {
      if (c && typeof c === 'object' && Number.isFinite(c.n)) cardByN.set(String(c.n), c);
    }
    let expected = 0, counted = 0;
    for (const k of filedKeys) {
      const c = cardByN.get(k);
      if (c && Number.isFinite(c.saves)) { expected += c.saves; counted += 1; }
    }
    const saved = bCpu - aCpu;
    const exp = counted > 0 ? expected : null;
    const delta = exp !== null ? saved - exp : null;
    return { beforeCpu: bCpu, afterCpu: aCpu, saved, expected: exp, delta, counted, total: filedKeys.length };
  }
  const deltaTone = (change) => change > 0.2 ? 'bad' : change < -0.05 ? 'ok' : 'muted';
  window.DASH_TESTS_RULES = { workShare, deltaTone, planFacts, planSeconds, runKind, runBy, releaseLine, spineOff, mapOwn, optKey, runner, autoRuleFields, sortFiles, putBack, spineSet, hollowIndex, suitePlanSaving };
})();
