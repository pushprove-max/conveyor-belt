// SPDX-License-Identifier: Apache-2.0
// A card's step track (Build, Review, Fix, Test, Land, Push), every step on one time axis, why a blocked card
// stopped, and the items not shown before in this browser. Part of app.js, which hands it `app` (its names, and its
// state through getters and setters) as it loads (DASH_APP.core); boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, SEEN_KEY, STEP_NAMES, chip, clock, codeEl, doc, earlierLine, edited, fill, form, h, judged, lintRows, list, markChips, metaPills, money, now, num, output,
    parse, pathsIn, proofAt, rawCopy, refill, repoOf, reviewFold, reviewList, setAttr, setData, setHidden, setText, since, testFails, tip, tokCount, tokenSum, took,
    when;
  const bindNames = () => ({ SEEN_KEY, STEP_NAMES, chip, clock, codeEl, doc, earlierLine, edited, fill, form, h, judged, lintRows, list,
    markChips, metaPills, money, now, num, output, parse, pathsIn, rawCopy, refill, reviewFold, reviewList, proofAt, repoOf, setAttr, setData, setHidden, setText, since,
    testFails, tip, tokCount, tokenSum, took, when } = app);
  const STEP_WORD = { done: 'done', now: 'in progress', skipped: 'skipped', failed: 'failed', todo: 'to come' };
  const STEP_MARK = { done: '✓', now: '▶', skipped: '–', failed: '✗', todo: '·' };
  const STEP_CHIP = { done: ['Done', 'ok'], now: ['Running', 'info'], failed: ['Failed', 'bad'], todo: ['To come', 'quiet'], skipped: ['Skipped', 'quiet'] };
  // The kinds a timeline row's result chip may have (track.py records: a fit's, a lint run's, a wait's).
  const RESULT_KINDS = new Set(['ok', 'warn', 'bad']);
  // The waits of a "between steps" row, each "<name>: <time>", joined by " · "; '' when it has none. The track keeps
  // only waits with a name and seconds (track.py lwaits()).
  const waitsSaid = (w) => (Array.isArray(w) ? w : []).map((x) => `${x.name}: ${took(x.sec)}`).join(' · ');
  // The step before the timeline record i (fixOf: what a fix follows), read past the "between steps" rows, as a wait
  // starts no fix, and past the "judge" rows, as a review's judge comes after its review (track.py lorder()) and the
  // review's verdict starts the fix; { name: '' } when none. It and reasonRef use nothing of the page:
  // window.DASH_TRACK_RULES gives them to dashboard-logic.app-track.test.mjs.
  const stepBefore = (all, i) => (Array.isArray(all) ? all.slice(0, Math.max(0, i)) : [])
    .filter((x) => x && typeof x === 'object' && x.name !== 'between steps' && x.name !== 'judge').pop() || { name: '' };
  const sixOf = (t) => (t && Array.isArray(t.steps) && t.steps.length === 6 && t.steps.every((s, i) => s && s.name === STEP_NAMES[i] && STEP_WORD[s.state]) ? t : null);
  // The commit a step's reason of track t links its files at, as fill()'s ref: undefined (the default branch) once the
  // card's Push step is done; null (code spans with no link) before, as a file the change adds is not on that branch yet.
  const reasonRef = (t) => { const six = sixOf(t); return six && six.steps[5].state === 'done' ? undefined : null; };
  // The place of track t's last failed step among its six (failure(), the blocked drawer's failed step), -1 with none.
  const lastFailed = (t) => { const six = sixOf(t); return six ? six.steps.map((s) => s.state).lastIndexOf('failed') : -1; };
  window.DASH_TRACK_RULES = { stepBefore, reasonRef, lastFailed, stepName, blockFindings, modelSteps };
  // "Review 2 of 3", "Fix 2": a step that ran more than once, or the round in progress. Tests that passed only when the
  // cases that had not passed ran again: "Test passed on re-run", never a plain success. A fix the Done-when check on
  // the build's reply started is Build's (track.jq replyFix), never Fix: "Build · reply check fix" while it runs. So is
  // the review gate's lint fix after the build (lintFix): "Build · lint fix"; after a fix round it is "Fix 2: lint
  // findings", as the landing gate's is; after a rebuild, "Land · lint fix".
  function stepName(s) {
    const n = num(s.n) ? s.n : 0;
    const build = buildFixName(s);
    if (build) return build;
    if (s.name === 'Test' && s.rerun === true && s.state === 'done') return 'Test passed on re-run';
    if (s.name === 'Review' && n >= 1 && (n > 1 || s.state === 'now')) return `Review ${n}${num(s.of) && n <= s.of ? ` of ${s.of}` : ''}`;
    return fixName(s, n) || s.name;
  }
  // A running Build step that rebuilds or ports the card's change after a landing conflict (track.jq back): drawn in
  // the warning colour (ct-panels.css .step6[data-back]) with the mark ↩.
  const backNow = (s) => s.name === 'Build' && s.back === true && s.state === 'now';
  // Build step s's name in its reply check fix or lint fix, or after it, or in a rebuild; null for another step or state.
  function buildFixName(s) {
    if (s.name !== 'Build') return null;
    if (backNow(s)) return 'Build: rebuilding after a conflict';
    if (s.replyFix === 'now' && s.state === 'now') return 'Build · reply check fix';
    if (s.replyFix === 'done' && s.state === 'done') return 'Build · reply check fixed';
    if (s.lintFix === 'now' && s.state === 'now') return 'Build · lint fix';
    if (s.lintFix === 'done' && s.state === 'done') return 'Build · lint fixed';
    return null;
  }
  // The fix round or the step the card is getting ready for.
  function fixName(s, n) {
    const lint = s.lintFix === 'now' && s.state === 'now';
    if (s.name === 'Fix' && lint) return `Fix ${Math.max(n, 1)}: lint findings`;
    if (s.name === 'Land' && lint) return 'Land · lint fix';
    // Between a passed review and the Test or Land step (the fit check, the lint after the review, a wait: track.jq ready).
    if (s.ready === true && s.state === 'now') return `${s.name}: getting ready`;
    if (s.name === 'Fix' && n >= 1 && (n > 1 || s.state === 'now')) return `Fix ${n}`;
    return null;
  }
  // A test step's time is its runs' wait for a test slot and their run, apart, when its records give them.
  const testTime = (s) => (num(s.wait) && num(s.run) ? `wait ${took(s.wait)} · run ${took(s.run)}` : null);
  function stepTime(s, t) {
    if (s.state === 'now') return s.name === 'Test' && s.ready === true ? null : since(t.since, '');
    if (s.state === 'skipped') return h('span', null, 'skipped');
    if ((s.state === 'done' || s.state === 'failed') && (testTime(s) || num(s.sec))) return h('span', null, testTime(s) || took(s.sec));
    return null;
  }
  // Fills `ol` (kept from one refresh to the next, each step the same node) with the steps of track t and gives back
  // the steps it drew, in order; null when t is not a six-step track. testSkip: the card's project skips the Test step
  // (the snapshot's testSkip, which the panels carry on each card): only true leaves the Test step out (five steps),
  // but a Test step that failed or is in work stays, so the step a card stopped in is never hidden; false, null or
  // missing (an older engine) draws all six. repo: the card's project, whose issue tracker a failed close names.
  function track(ol, t, testSkip, throughLand, repo) {
    const six = sixOf(t);
    if (!six) { ol.replaceChildren(); return null; }
    return drawTrack(ol, six, testSkip, throughLand, repo);
  }
  function drawTrack(ol, six, testSkip, throughLand, repo) {
    const steps = throughLand ? six.steps.slice(0, 5) : six.steps;
    const shown = steps.map((s, i) => ({ s, i })).filter((x) => !(testSkip === true && x.i === 3 && x.s.state !== 'failed' && x.s.state !== 'now'));
    list(ol, shown, (x) => x.i, () => {
      const li = h('li', 'step6'), box = h('span', 'step-chip'), mark = h('span', 'step-mark');
      mark.setAttribute('aria-hidden', 'true');
      box.append(mark, h('span', 'step-name'), h('span', 'step-time'));
      li.append(h('span', 'join'), box);
      return li;
    }, (li, x) => {
      const s = x.s, join = li.children[0], [mark, name, time] = li.children[1].children, label = stepName(s);
      // Each value is written only when it differs: every refresh of a card on the belt runs this for each step.
      setData(li, 'state', s.state);
      setData(li, 'back', backNow(s) || null);
      setHidden(join, x.i === 0);
      setAttr(join, 'aria-hidden', 'true');
      setData(join, 'filled', s.state !== 'todo');
      setText(mark, backNow(s) ? '↩' : STEP_MARK[s.state]);
      setText(name, label);
      // The step's time is drawn again only when what it shows changed (its key, kept on the node): a running step's
      // time counts on in place (since) through a refresh.
      const tk = JSON.stringify([s.state, s.ready, s.state === 'now' ? six.since : null, testTime(s), s.sec, form()]);
      if (time.key !== tk) { time.key = tk; const tm = stepTime(s, six); time.replaceChildren(...(tm ? [tm] : [])); }
      const extra = x.i === 5 && num(s.followups) && s.followups > 0 ? `, ${s.followups} follow-up${s.followups === 1 ? '' : 's'} filed` : '';
      const why = s.state === 'failed' && x.i === 5 && six.reason ? `: ${window.DASH_TRACKER.engineSaid(six.reason, repo)}` : '';
      const said = `${label}: ${STEP_WORD[s.state]}${s.state === 'done' && testTime(s) ? `, ${testTime(s)}` : s.state === 'done' && num(s.sec) ? `, took ${took(s.sec)}` : ''}${why}${extra}`;
      setAttr(li, 'aria-label', said);
      tip(li, said);
      setAttr(li, 'aria-current', s.state === 'now' ? 'step' : null);
    });
    const at = num(six.at) ? shown.findIndex((x) => x.i === six.at) : -1;
    setAttr(ol, 'aria-label', at >= 0 ? `Steps: ${stepName(shown[at].s)}, step ${at + 1} of ${shown.length}` : 'Steps of this card');
    return shown.map((x) => x.s);
  }
  // The changed lines no test reached in a test run, from the coverage report its command wrote (the record's
  // coverage: {uncovered: [{file, lines}], count, checked} or {unknown: why}): one line that sums it up, then a row a
  // file with its lines. A lead for the reviewer, never a failure. null when the record has no coverage.
  function testCoverage(c) {
    if (!c || typeof c !== 'object') return null;
    const box = h('div', 'test-coverage');
    if (typeof c.unknown === 'string') { box.append(h('p', 'test-sum', `Changed lines no test reached: unknown${c.unknown ? ` (${c.unknown})` : ''}`)); return box; }
    if (!num(c.count) || !num(c.checked)) return null;
    box.append(h('p', 'test-sum', `Changed lines no test reached: ${c.count ? c.count : 'none'} of ${c.checked}`));
    const files = (Array.isArray(c.uncovered) ? c.uncovered : []).filter((x) => x && typeof x.file === 'string' && typeof x.lines === 'string');
    if (files.length) {
      const rows = h('ul', 'test-files');
      files.forEach((x) => rows.append(h('li', 'test-file', `${x.file}: ${/[-,]/.test(x.lines) ? 'lines' : 'line'} ${x.lines}`)));
      box.append(rows);
    }
    return box;
  }
  // Every recorded step, on demand, as a timeline: one bar a step on one time axis, from the card's pick-up to now (or
  // to its end), each as long as the step ran, with its time on it. The time the issue waited in the queue is said
  // apart, so a long wait squashes no bar. The set-up (picked, worktree, dependencies, brief) is one bar that opens
  // to its parts; a review has its verdict, its findings and what the judge made of it; a failed step is red, with its reason on hover or focus; the
  // clock times are on hover or focus too, and in each item's text for a screen reader. The step in progress beats
  // (belt.js). A bar is placed by its clock times, so a pause between two steps (a restarted review waiting for its
  // turn) is a gap on the axis; from a snapshot with no times the bars follow one another.
  // card: the card's id, so the output a step keeps shows its worktree as ./.
  const SETUP = /^(picked|worktree ready|dependencies linked|brief written|making the worktree|linking dependencies|writing the brief)$/;
  const BAR_NAME = { building: 'Build', landing: 'Land', pushed: 'Push', push: 'Push', 'push failed': 'Push', 'tests passed': 'Tests', 'tests failed': 'Tests' };
  // What started a fix session, as its bar in "Show the time of every step" and the card's step pill name it ("Fix 3: main changed under it"): its
  // line's reason when it names one (a failed Done-when check on the reply, main moved, lint findings), else the step
  // before it (a NO-GO review's findings, a failed test run). The fix in progress has no line yet, so it is named only
  // where the step before it leaves one cause: failed tests; a lint line (lint findings, at either lint gate); a build,
  // rebuild or fix whose Done-when check failed (checkFailed: the check on its reply); tests that passed, or a fit to
  // main that failed (main moved: the fitting session follows a failed fit).
  // After a review it may be the findings, the commit trailers or main having moved (a GO, or a last NO-GO, still
  // lands). After a session whose reply passed its check, show "Fix N" alone until its line gives the cause.
  // all: the card's recorded steps; i: the place of one in it. null when it
  // is no fix; why is the reason, on hover.
  const FIX_CAUSE = [[/^the Done-when check failed/, 'reply check'], [/^main moved/, 'main moved'], [/^lint: /, 'lint findings']];
  // A cause as the fix's name spells it: "Fix 3: main changed under it", never the record's short "main moved".
  const FIX_NAME = { 'main moved': 'main changed under it' };
  const FIX_SAID = { 'review findings': "a NO-GO review's findings", 'tests failed': 'the changed tests failed', 'reply check': 'the Done-when check on the reply failed', 'lint findings': 'the lint commands found findings in the change',
    'main moved': 'main moved after the card made its change, and the change no longer applied to it' };
  // A fix line's lint gate, when a lint line with findings (which names its gate) started it; else null.
  const gateOf = (all, k) => (k > 0 && all[k - 1].name === 'lint' && /^lint: /.test(all[k].reason || '') ? all[k - 1].gate || null : null);
  // The Fix rounds before record i, and the step of the session before it (Build, Fix or Land), as track.jq counts them
  // for the six steps: a fix the review gate's lint or the Done-when check on a reply started is no round of its own.
  function roundsTo(all, i) {
    let last = 'Build', rounds = 0;
    all.slice(0, i).forEach((x, k) => {
      if (x.name === 'building') last = 'Build';
      else if (x.name === 'rebuild') last = 'Land';
      else if (/^fix \d+$/.test(x.name) && gateOf(all, k) !== 'review' && !/^the Done-when check failed/.test(x.reason || '')) { rounds += 1; last = 'Fix'; }
    });
    return { rounds, last };
  }
  // A fix is numbered by its Fix round, as the strip numbers it, so a fix and the review gate's lint fix after it share a
  // number; the landing gate's lint fix is a new round (track.jq). A fix that is
  // no round keeps the name the six steps give it (track.jq): the step of the session before it ("Build · lint fix",
  // "Fix 2: lint findings", "Land · reply check fix").
  function fixOf(all, i) {
    const s = all[i], m = /^fix (\d+)$/.exec(s.name), running = s.state === 'now' && /^fix\b/.test(s.name);
    if (!m && !running) return null;
    const said = (x) => (typeof x.reason === 'string' ? x.reason : '');
    const reason = said(s), p = stepBefore(all, i), prev = p.name;
    const cause = fixCause(reason, p, running);
    const why = reason || (cause ? FIX_SAID[cause] : ''), { rounds, last } = roundsTo(all, i);
    const gate = m ? gateOf(all, i) : prev === 'lint' ? p.gate || null : null;
    if (gate === 'review' || cause === 'reply check') {
      return { name: last === 'Fix' ? `Fix ${rounds}: ${cause}` : `${last} · ${gate === 'review' ? 'lint fix' : 'reply check fix'}`, why };
    }
    return { name: `Fix ${rounds + 1}${cause ? `: ${FIX_NAME[cause] || cause}` : ''}`, why };
  }
  // What started a fix (fixOf), from its line's reason, else from the step before it (p); null when neither says. A
  // fix that is running has no line yet: only the step before it says.
  function fixCause(reason, p, running) {
    const prev = p.name, causeOf = (r) => (FIX_CAUSE.find(([re]) => re.test(r)) || [])[1] || null;
    if (!running) return causeOf(reason) || (reason ? null : prev === 'tests failed' ? 'tests failed' : /^review \d+ \(NO-GO\)$/.test(prev) ? 'review findings' : null);
    const moved = prev === 'tests passed' || (prev === 'fits main' && p.state === 'failed');
    return p.checkFailed === true ? 'reply check' : prev === 'tests failed' ? 'tests failed' : prev === 'lint' ? 'lint findings' : moved ? 'main moved' : null;
  }
  // records: one per recorded line, each with its own seconds; detail (17 summed slots) from a snapshot without them.
  const stepsOf = (t) => (t && Array.isArray(t.records) ? t.records : t && Array.isArray(t.detail) ? t.detail : []).filter((s) => s && typeof s.name === 'string' && STEP_WORD[s.state]);
  function modelSteps(t) {
    return stepsOf(t).filter((s) => typeof s.model === 'string' && s.model).map((s) => barOf([s]));
  }
  // The fix in progress of track t, as fixOf names it; null when the card is in no fix or its steps were not given. The
  // review gate's lint fix after the build is Build's, after a rebuild Land's (track.jq lintFix), as the six steps name it.
  // A lint fix on Fix (the review gate's after a fix round, the landing gate's) is named as the strip names it.
  function fixNow(t) {
    const six = sixOf(t);
    if (six && six.steps[0].lintFix === 'now' && six.steps[0].state === 'now') return { name: 'Build · lint fix', why: FIX_SAID['lint findings'] };
    if (six && six.steps[2].lintFix === 'now' && six.steps[2].state === 'now') return { name: stepName(six.steps[2]), why: FIX_SAID['lint findings'] };
    if (six && six.steps[4].lintFix === 'now' && six.steps[4].state === 'now') return { name: 'Land · lint fix', why: FIX_SAID['lint findings'] };
    const all = stepsOf(t), i = all.length - 1;
    return i >= 0 && all[i].state === 'now' ? fixOf(all, i) : null;
  }
  // A bar's parts and what they say (a filing its count of follow-ups); its times are worked out as it is placed.
  function barOf(parts) {
    const states = parts.map((s) => s.state), last = parts[parts.length - 1];
    const state = ['failed', 'now', 'done'].find((x) => states.includes(x)) || (states.includes('todo') ? 'todo' : 'skipped');
    const review = /^review (\d+)(?: \((.+)\))?$/.exec(last.name), n = parts.map((s) => s.n).find(num);
    const name = (parts.length > 1 || SETUP.test(last.name) ? 'Setup' : review ? `Review ${review[1]}`
      : BAR_NAME[last.name] || last.name.charAt(0).toUpperCase() + last.name.slice(1)) + (num(n) ? ` (${n})` : '');
    const why = parts.map((s) => s.why).find((w) => typeof w === 'string' && w) || '';
    return { parts, state, name, round: review ? Number(review[1]) : null, verdict: review ? review[2] || null : null, counts: review ? last.counts : null, judge: review ? last.judge : null, why };
  }
  // A running test run's progress, from its track: its cases ("142 of 205 tests · 2 failed") when its command gave a
  // count (tests), else its files ("3 of 6 test files"); null when the track has neither (no test run in progress).
  // Before it, the list of tests the run was given (the track's list) and how its tests were found: "changed: 7 files
  // (map) · 3 test files" (3 of them ran), "changed: 7 files (by name)", or "whole suite: <why> · ..."; with the made
  // test map's age, "· map 12 commits old".
  function testProgress(t) {
    const c = t && t.tests && typeof t.tests === 'object' ? t.tests : null, f = t && t.files && typeof t.files === 'object' ? t.files : null;
    const l = t && t.list && typeof t.list === 'object' ? t.list : null;
    const mode = listSaid(l), prog = runSaid(c, f);
    return mode && prog ? `${mode} · ${prog}` : mode || prog;
  }
  // How a test run's tests were found (testProgress), from its list l; null with no list.
  function listSaid(l) {
    if (!l) return null;
    const by = l.by === 'map' ? ' (map)' : l.by === 'name' ? ' (by name)' : '';
    const age = num(l.age) ? ` · map ${l.age} ${l.age === 1 ? 'commit' : 'commits'} old` : '';
    return l.mode === 'changed' && num(l.files) ? `changed: ${l.files} ${l.files === 1 ? 'file' : 'files'}${by}${age}`
      : l.mode === 'whole' ? `whole suite${typeof l.why === 'string' && l.why ? `: ${l.why}` : ''}` : null;
  }
  // How far a test run has got (testProgress), from its cases c or else its files f; null when neither says.
  // A run of one test file at a time (files.now: the file that runs now) says that file and which of how many, as Belt 3D
  // does: the cases' count is the running file's alone, so "25 of 25 tests" would read as the whole run done.
  function runSaid(c, f) {
    const one = fileSaid(c, f);
    if (one) return one;
    if (c && num(c.done) && num(c.of)) return `${c.done} of ${c.of} tests${failedSaid(c)}`;
    if (!f || !num(f.run)) return null;
    let prog = `${f.run}${num(f.of) ? ` of ${f.of}` : ''} test ${(num(f.of) ? f.of : f.run) === 1 ? 'file' : 'files'}`;
    // A run that ran more test files than it selected (over) says so apart, never as "N of M" with N above M.
    if (num(f.over) && f.over > 0) prog += ` · ${f.over} more ${f.over === 1 ? 'file' : 'files'} than selected`;
    return prog;
  }
  // runSaid's line for a run of one file at a time: "file N of M: <file>", or null when files.now names no file.
  function fileSaid(c, f) {
    const on = window.DASH_APP.currentFile(f);
    return on ? `file ${on.number} of ${f.of}: ${on.file}${failedSaid(c)}` : null;
  }
  // " · N failed" when the cases c say some failed, else ''.
  function failedSaid(c) {
    return c && num(c.failed) && c.failed > 0 ? ` · ${c.failed} failed` : '';
  }
  // was: the timeline this one replaces, if any: whether it and its set-up were open is kept. A timeline with a step in
  // progress has retime(), which sets that step's bar's width and the time texts again as its time grows (belt.js, each
  // second), and changes nothing else. data-card names the card, so a panel that draws its rows anew finds was.
  // A card's overall time with earlier attempts (the snapshot's earlier) says on hover that it includes them.
  function earlierTip(el, earlier) {
    const n = Array.isArray(earlier) ? earlier.length : 0;
    if (n) tip(el, `Includes ${n === 1 ? 'the earlier attempt' : `the ${n} earlier attempts`}: "Show the time of every step" shows ${n === 1 ? 'its' : 'their'} steps`);
    return el;
  }
  // earlier: the earlier cards of the same work (the snapshot's earlier, the first first), each above the steps as one
  // closed line: one that ended is its parts (earlierLine, app-parts.js: the times, the time, a bad Ended chip and the
  // part Ended because with its reason); one a review blocked is "Earlier attempt: <start> to <end>, <time>, blocked:
  // the fix did not hold after <n> rounds" or "..., blocked: the last review still holds a P0 finding". Any reason
  // longer than its first sentence is cut to it, and the line opens to the reason in full
  // and its own steps: the card's overall time counts their seconds, so the steps it is made of are all here.
  // repoUrl: the card's repository (repoOf), in which its review findings' file paths link to their lines; repo: its
  // record, whose findings' places open the lines the review read (output). filed: the follow-ups filed for the findings
  // the judge found outside a card's change (filedOf); an earlier attempt's line is given its later cards' too, as a
  // card that lands from a kept patch files the findings of the review it kept, with no review of its own.
  // testSkip: the card's project skips the Test step (as track() reads it): only true leaves out the test run that
  // was skipped (its `tests skipped` record, or a `tests` slot skipped), in this card's steps and its earlier attempts'. cost: the card's dollars, finished dollars, tokens, finished tokens and reading flag, { usd, done, tokens, doneTokens, reading } (stepPills, app-steps.js), its usd and tokens also on the total line (totalSaid).
  function trackDetail(t, card, was, earlier, repoUrl, repo, filed, testSkip, cost) {
    const det = h('details', 'track-detail'), sum = h('summary', null, 'Show the time of every step');
    if (typeof card === 'string') det.dataset.card = card;
    const total = h('p', 'tl-total'), ol = h('ol', 'timeline');
    // What was drawn before of this card's own steps, never of an earlier attempt's inside it. was may be the
    // "Show the time of every step" of an earlier card id (a retry): its own steps are one of this card's earlier
    // attempts now, which keeps their open output boxes, and this card's steps take nothing from it.
    const mine = was && was.dataset.card === card ? was.querySelector(':scope > ol.timeline') : null;
    const ups = filed || filedOf(t, earlier);
    const before = earlierLines(was, earlier, repoUrl, repo, ups, testSkip);
    const all = stepsOf(t).filter((s) => !(testSkip === true && (s.name === 'tests skipped' || (s.name === 'tests' && s.state === 'skipped'))));
    const { bars, wait } = barsOf(t, all);
    bars.forEach((b, i) => {
      const item = barItem(b, { t, card, mine, all, repoUrl, repo, filed: ups, cost });
      // track.py places a review's Judge immediately after it. Split judges have no review.
      const review = b.round || (b.parts[0].name === 'judge' && bars[i - 1]?.round);
      if (review) {
        item.dataset.reviewRound = String(review);
        item.dataset.reviewStep = b.round ? 'review' : 'judge';
      }
      ol.append(item);
    });
    placeBars(det, total, bars, t, wait, cost);
    ol.setAttribute('aria-label', 'The time of every step, in order, on one time axis');
    det.append(sum, ...before, total, ol);
    det.hidden = !ol.children.length && !before.length;
    det.open = Boolean(was && was.open);
    det.dataset.form = form();
    det.drawn = drawnOf(t, earlier, testSkip, det.dataset.form);
    det.redraw = (live = det) => trackDetail(t, card, live, earlier, repoUrl, repo, filed, testSkip, cost);
    // Closed, a card's own timeline (not an earlier attempt's line in it) is what its shell takes back (FILLED).
    // Reading det.drawn keeps the key current after ctx.patch morphs the open timeline in place.
    det.addEventListener('toggle', () => {
      if (!det.open && !det.classList.contains('tl-earlier') && det.drawn) keepFilled(det, det.dataset.card, det.drawn);
    });
    return det;
  }
  // The closed lines of the earlier attempts (trackDetail's earlier), each one's own "Show the time of every step" drawn over the one
  // was had for it, with filed, the follow-ups of every attempt.
  function earlierLines(was, earlier, repoUrl, repo, filed, testSkip) {
    return (Array.isArray(earlier) ? earlier : []).filter((e) => e && typeof e === 'object' && e.track && typeof e.track === 'object').map((e) => {
      const prior = Boolean(was && was.dataset.card === e.card);
      const old = prior ? was : was ? Array.from(was.querySelectorAll(':scope > details.tl-earlier')).find((x) => x.dataset.card === e.card) : null;
      const d = trackDetail(e.track, e.card, old, null, repoUrl, repo, filed, testSkip);
      // The earlier card's "Show the time of every step" was the whole box, never this line: the line starts closed.
      if (prior) d.open = false;
      d.classList.add('tl-earlier');
      d.hidden = false;
      const r = earlierReason(e);
      const { block, last, full } = r;
      const times = `${when(e.start)} to ${when(e.end)}`, long = num(e.sec) ? took(e.sec) : 'time not read';
      // One that ended (not blocked by a review) is drawn as parts: its times, its duration, Ended and Ended because. One
      // a review blocked keeps its line, its state a bad "blocked" chip and its reason the words after it.
      if (block || last) d.firstChild.replaceChildren(`Earlier attempt: ${times}, ${long}, `, chip('blocked', 'bad'), `: ${block ? `the fix did not hold after ${block[2]} ${block[3]}` : `the last review ${last[1]}`}`);
      else d.firstChild.replaceChildren(...earlierLine(times, long, full ? first(full) : 'no reason recorded'));
      const why = earlierWhy(r, repoUrl, saidLines(e.track));
      if (why) d.firstChild.after(why);
      return d;
    });
  }
  // An earlier attempt's reason (earlierLines), read as one of the two review blocks or as any other reason. retried:
  // why the loop retried the card itself (snapshot.sh earlier), kept out of the reason: inside a review block it would
  // be read as the end of the finding. Any other reason shows it after a "; ", as its row does.
  function earlierReason(e) {
    const bare = typeof e.reason === 'string' ? e.reason.trim() : '';
    const retried = typeof e.retried === 'string' ? e.retried.trim() : '';
    // A review block, "the fix for [P1] ... did not hold after 1 round", may carry a note after it in brackets (the
    // finding's comment on the issue was refused): the note is not part of the finding. The other review block, "review
    // 2 is the last review and still holds a P0 finding, so it files no follow-up: [P0] ...", is the finding after the colon.
    const block = /^(the fix for \[P[0-3]\][\s\S]*?\s+did not hold after (\d+) (rounds?))(\s+\[[\s\S]*)?$/.exec(bare);
    const last = block ? null : /^review \d+ is the last review and (still holds [^:]*?), so it files no follow-up: (\[P[0-3]\][\s\S]*)$/.exec(bare);
    const full = block || last || !retried ? bare : bare ? `${bare}; ${retried}` : retried;
    return { block, last, retried, full };
  }
  // saidLines(t): the lines of the reviews' findings in the track t (a NO-GO review's output), whole (wholeWords).
  const saidLines = (t) => stepsOf(t).filter((s) => /^review \d/.test(s.name) && typeof s.output === 'string').flatMap((s) => s.output.split('\n'));
  // What an earlier attempt's short line leaves out (earlierReason's r), to open above its steps, else null: a review
  // block's finding, as the Declined panel draws it (level, linked place, claim, proof), its note and the retry note,
  // or any other reason in full. said: the lines its reviews wrote whole (saidLines).
  function earlierWhy({ block, last, retried, full }, repoUrl, said) {
    const known = new Set(pathsIn(full));
    const body = block ? reviewWhy(block[1], repoUrl, known, false, said) : last ? findingRows(last[2], '', repoUrl, known, false, said) : full && first(full) !== full ? clipped(full, repoUrl, known) : null;
    if (!body) return null;
    const why = whyBlock(block || last ? 'Why it blocked' : 'Why it ended', body);
    if (block && block[4]) why.append(fill(h('div', 'why-text why-full'), block[4].trim(), repoUrl, known, 'why'));
    if ((block || last) && retried) why.append(fill(h('div', 'why-text why-full'), retried, repoUrl, known, 'why'));
    return why;
  }
  // The follow-ups filed for the findings the judge found outside a card's change (a filed line's outside), in its
  // track t and its earlier attempts' (earlier: each with its track): a Map from the finding to its issue number or
  // follow-up card id, the last filing's. The earlier attempts are read first and this card last: a later filing of a
  // finding replaces an earlier one, as the engine withdraws the follow-up it filed for a landing it then refused, and
  // the retry files its replacement.
  const filedOf = (t, earlier) => new Map([...(Array.isArray(earlier) ? earlier : []).map((e) => e && e.track), t]
    .flatMap((x) => stepsOf(x)).flatMap((x) => (x.name === 'follow-ups filed' && Array.isArray(x.outside) ? x.outside : []))
    .filter((o) => o && typeof o.finding === 'string' && (typeof o.issue === 'number' || typeof o.issue === 'string')).map((o) => [o.finding, o.issue]));
  // The bars of track t (all: its steps), one a step and one for the set-up steps together, and the queue's wait.
  function barsOf(t, all) {
    let wait = null;
    const groups = [];
    all.forEach((s) => {
      if (s.name === 'queued') { if (num(s.sec)) wait = s.sec; return; }
      const prev = groups[groups.length - 1];
      if (SETUP.test(s.name) && prev && SETUP.test(prev[0].name)) prev.push(s); else groups.push([s]);
    });
    // A fix is named by what started it, its reason on hover and on a tap; the one in progress as the pill names it (fixNow).
    const bars = groups.map((g) => { const b = barOf(g), i = all.indexOf(g[0]), f = g.length !== 1 ? null : i === all.length - 1 && g[0].state === 'now' ? fixNow(t) : fixOf(all, i); return f ? Object.assign(b, { name: f.name, said: f.why }) : b; });
    return { bars, wait };
  }
  // The row of bar b in "Show the time of every step": its name, a chip of its state, its pills (metaPills), its time and its lane on the time axis (ct-panels.css,
  // .tl-item), then what its steps say. at: the track (t), the card, the timeline drawn before (mine), the steps
  // (all), and the repository for the findings (repoUrl, repo).
  // A step between a review and the landing (Fits main, Lint, Between steps): its result chip (track.py records),
  // and each wait's name and time.
  function betweenSaid(b) {
    const one = b.parts.length === 1 ? b.parts[0] : null, els = [];
    if (!one) return els;
    if (Array.isArray(one.chip) && typeof one.chip[0] === 'string' && RESULT_KINDS.has(one.chip[1])) els.push(chip(...one.chip));
    const waits = waitsSaid(one.waits);
    if (waits) els.push(h('span', 'tl-findings', waits));
    return els;
  }
  function barItem(b, at) {
    const li = h('li', 'tl-item'), label = h('span', 'tl-label', b.name), lane = h('span', 'tl-lane'), bar = h('span', 'tl-bar'), state = chip(...STEP_CHIP[b.state]);
    if (b.said) tip(label, b.said);
    li.dataset.state = b.state;
    li.tabIndex = 0;
    if (b.state === 'now') li.setAttribute('aria-current', 'step');
    if (b.parts.some((s) => s.rerun === true)) label.append(chip('passed on re-run', 'warn')); const cs = b.parts.map((s) => s.cases).filter((n) => num(n) && n > 0).pop(); if (cs) label.append(chip(`${cs} ${cs === 1 ? 'test' : 'tests'}`, 'quiet')); // a test run's case total (track.jq cases), its last run's: kept once the run's live record goes
    lane.setAttribute('aria-hidden', 'true');
    lane.append(bar);
    state.classList.add('tl-state');
    Object.assign(b, { lane, bar, dur: h('span', 'tl-dur'), tip: h('span', 'tl-tip') });
    li.append(label, state, metaPills(b, at.cost, at.all), b.dur, lane, b.tip);
    // A review's state chip and a mark a severity count (the review parts, parts/belt-reviews.js parts(), with no judge
    // chips) and what the judge made of it (its declined count opening the card's lines in the Declined panel) are one
    // line under the bar: the label is too narrow for them. A review with findings has that line as the summary of one
    // closed fold that holds its findings and the copy of its raw text (reviewFold).
    const { head } = window.DASH_APP.use('belt-reviews', {}).parts(app, { round: b.round, verdict: b.verdict, counts: b.counts }, { zero: false, press: () => {} });
    const jd = judged(b, at.card), line = h('p', 'tl-review');
    line.append(...(b.verdict ? head : head.slice(1)));
    if (jd) line.append(jd);
    line.append(...betweenSaid(b));
    const said = b.parts.flatMap((s) => stepSaid(b, s, at)), held = said.filter((e) => e.matches('.review-findings, .review-raw'));
    if (held.length) li.append(reviewFold(line, held, at.mine, held[0].dataset.step)); else if (line.childNodes.length) li.append(line);
    // The test run in progress says how far it has got.
    const prog = b.state === 'now' ? testProgress(at.t) : null;
    if (prog) li.append(h('p', 'tl-tests', prog));
    // The set-up opens to the steps it folds.
    if (b.name === 'Setup') {
      const parts = h('details', 'tl-parts'), inner = h('ol', null);
      parts.append(h('summary', null, `${b.parts.length} ${b.parts.length === 1 ? 'step' : 'steps'}`), inner);
      inner.append(...b.parts.map((s) => h('li', `detail-${s.state}`, `${s.name}: ${STEP_WORD[s.state]}${num(s.sec) ? `, ${took(s.sec)}` : ''}`)));
      parts.open = Boolean(at.mine && at.mine.querySelector('.tl-parts[open]'));
      li.append(parts);
    }
    li.append(...said.filter((e) => !held.includes(e)));
    return li;
  }
  // What step s of bar b says under the bar. A blocked step's sentence and the output it failed on, and a NO-GO review's
  // findings, as Needs you shows them. A lint step with its commands shows a row for each in place of its reason
  // (lintRows). A reason (a judge's free text too, track.jq) draws its code as code (fill), its files linked only once
  // the card is pushed (reasonRef). A failed test run shows its
  // failing files in place of its reason, a row a file that opens to its cases (testFails), and its output under "Show
  // full output". Its output stays open through a redraw: the toggle it replaces is the one of the same step (its place
  // among the card's steps, which only grow).
  function stepSaid(b, s, at) {
    const els = [];
    const step = `${at.all.indexOf(s)}:${s.name}`;
    // Its bar's words on hover or focus say the same line, not the exit code.
    const fails = testFails(s.failures, false, { step, mine: at.mine });
    const lint = lintRows(s.lint, step, at.mine);
    if (fails) { els.push(fails); b.why = fails.firstChild.textContent; }
    else if (lint) {
      els.push(lint);
      // The rows say each command's result: the one note of the reason they do not is kept (lintline(), lib/lint.sh).
      if (/(^|; )tools ran as installed(;|$)/.test(s.why || '')) els.push(h('p', 'detail-why', 'Tools ran as installed'));
    }
    else if (typeof s.why === 'string' && s.why) els.push(fill(h('p', 'detail-why'), s.why, at.repoUrl, new Set(pathsIn(s.why)), 'detail-why', undefined, reasonRef(at.t)));
    const cov = testCoverage(s.coverage);
    if (cov) els.push(cov);
    const rv = window.RULES_ACCOUNTS_RULES?.rolloverView?.(s, money);
    if (rv && !rv.single) {
      const box = h('div', 'tl-rollover');
      const head = h('div', 'tl-rollover-head');
      head.append(chip(rv.headerChip, rv.zeroPaidApi ? 'ok' : 'warn'));
      const listEl = h('div', 'tl-rollover-list');
      for (const a of rv.attempts) {
        const entry = h('div', 'tl-rollover-item');
        const hrow = h('div', 'tl-rollover-item-head');
        hrow.append(h('span', 'tl-rollover-title', a.label), h('span', `chip ${a.chipCls}`, a.chipText), chip(a.status.label, a.status.tone));
        const body = h('div', 'tl-rollover-body');
        if (Array.isArray(a.noteParts) && a.noteParts.length) {
          for (const part of a.noteParts) {
            body.append(part.code !== undefined ? h('code', null, part.code) : part.text);
          }
        } else {
          body.append(a.note);
        }
        entry.append(hrow, body);
        listEl.append(entry);
      }
      box.append(head, listEl);
      els.push(box);
    }
    const old = at.mine ? Array.from(at.mine.querySelectorAll('details.output')).find((x) => x.dataset.step === step) : null;
    // A review's findings are one list of rows under the bar; in place of its Show output, a button copies its raw text.
    const review = /^review \d/.test(s.name);
    const was = review && at.mine ? Array.from(at.mine.querySelectorAll('.review-findings')).find((x) => x.dataset.step === step) : null;
    const rows = review ? reviewList(s.output, at.card, was, at.repoUrl, at.repo, s.at, at.filed, s.judge) : null;
    if (rows) { rows.dataset.step = step; els.push(rows); }
    const out = rows ? rawCopy(s.output, at.card) : output(s.output, at.card, s.name === 'tests failed' ? 'Show full output' : null, old, at.repoUrl, at.repo, review ? s.at : null);
    if (out) { out.dataset.step = step; els.push(out); }
    return els;
  }
  const barRunning = (b) => b.parts[b.parts.length - 1].state === 'now';
  // Bar b's seconds, start and end (b.secs, b.start, b.end); the step in progress of track t counts to now. b.timed:
  // the bar has a time to show, a step that ran with its seconds read or the one in progress.
  function measureBar(b, t) {
    const sec = (s) => (s.state === 'now' ? Math.max(0, (now() - (parse(t.since) ?? now())) / 1000) : num(s.sec) ? Math.max(0, s.sec) : 0);
    b.secs = b.parts.reduce((a, s) => a + sec(s), 0);
    b.timed = b.state !== 'todo' && b.state !== 'skipped' && b.parts.some((s) => s.state === 'now' || num(s.sec));
    b.end = barRunning(b) ? now() : parse(b.parts[b.parts.length - 1].at);
    b.start = b.end === null ? null : b.end - b.secs * 1000;
  }
  // Bar b's time in its own column, never on the bar, and its words on hover. A step with no time shows no time and no bar.
  function barWords(b) {
    const time = b.timed ? took(b.secs) : '';
    b.dur.textContent = time;
    b.bar.hidden = !time;
    const clocks = b.start !== null && b.end !== null ? `${clock(new Date(b.start).toISOString())} to ${b.state === 'now' ? 'now' : clock(new Date(b.end).toISOString())}` : '';
    if (clocks && b.timed) setData(b.tip.parentElement, 'clocks', clocks);
    const reason = b.state === 'failed' ? `: ${b.why ? b.why.split('\n')[0] : b.parts[b.parts.length - 1].name}` : '';
    // The step's state is a chip in its row's colour (STEP_CHIP), with the step's own word; the rest stays its words.
    // The one-second tick calls this again: while the state is as drawn, only the two texts change in place, so the
    // tick adds or takes no node (ct2-timeline.test.mjs).
    const head = `${b.name}: `, rest = `${time ? `, ${time}` : ''}${clocks ? `, ${clocks}` : ''}${reason}`;
    if (b.tip.dataset.state === b.state && b.tip.childNodes.length === 3) {
      if (b.tip.firstChild.data !== head) b.tip.firstChild.data = head;
      if (b.tip.lastChild.data !== rest) b.tip.lastChild.data = rest;
      return;
    }
    b.tip.dataset.state = b.state;
    b.tip.replaceChildren(head, chip(STEP_WORD[b.state], STEP_CHIP[b.state][1]), rest);
  }
  // The total line over "Show the time of every step" (total): the axis's length and ends, the time in steps when pauses make it
  // shorter (a judge's bar not added: its seconds are in its review's), and the queue's wait apart. ax: the axis's
  // bars, its start (from), whether its bars have their times (timed), whether a step runs (open), and the wait. cost:
  // trackDetail's; its usd and tokens end the line, and nothing with neither: "· $0.10 · 38k tokens so far" while the
  // card is in flight, "· $3.63 · 1.2M tokens" once it has ended (ended). A card with no step running can still be in flight (a
  // landed card waits for Push, its last step to come: track.py adds no running row for that wait), so it has ended
  // only when each of its six steps (track.steps) has: none runs or is to come; with no six steps, when no step runs.
  function totalSaid(total, ax) {
    const { bars, from, timed, open, wait, cost, t } = ax;
    const six = sixOf(t);
    const ended = !open && (six ? six.steps.every((s) => s.state !== 'now' && s.state !== 'todo') : true);
    const to = Math.max(from, ...bars.map((b) => b.from + b.secs * 1000)), span = to - from, work = bars.reduce((a, b) => a + (b.parts[0].name === 'judge' ? 0 : b.secs), 0);
    const at = (ms) => when(new Date(ms).toISOString());
    const rawTok = cost && cost.reading !== false ? tokenSum(cost.tokens) : null;
    const tok = rawTok !== null && (ended || rawTok > 0) ? rawTok : null;
    const spend = [cost && num(cost.usd) ? money(cost.usd) : null, tok !== null ? `${tokCount(tok)} tokens` : null].filter(Boolean);
    const text = (timed ? `${took(span / 1000)} from ${at(from)} to ${open ? 'now' : at(to)}${work < span / 1000 - 60 ? `, ${took(work)} of it in steps` : ''}` : `${took(work)} in steps`)
      + (num(wait) ? ` · waited ${took(wait)} in the queue before` : '')
      + (spend.length ? ` · ${spend.join(' · ')}${ended ? '' : ' so far'}` : '');
    // The line is one line high and may be cut (ct-panels.css, .tl-total): its full text is its tip.
    if (total.textContent !== text) { total.textContent = text; tip(total, text); }
  }
  // Each bar's time, place and length on the axis and its words, at the draw. The axis is fixed then: while a step
  // runs it has room after now (a tenth of its length, a minute at least) for that bar to grow into each second, and
  // only that bar's length and the time texts change till the next draw. A tick that put the axis again moved every
  // bar under the reader each second.
  function placeBars(det, total, bars, t, wait, cost) {
    const open = bars.some((b) => b.state === 'now');
    bars.forEach((b) => measureBar(b, t));
    const timed = bars.length > 0 && bars.every((b) => b.start !== null);
    let off = 0;
    bars.forEach((b) => { b.from = timed ? b.start : off; off = b.from + b.secs * 1000; });
    const from = bars.length ? Math.min(...bars.map((b) => b.from)) : 0;
    const said = () => totalSaid(total, { bars, from, timed, open, wait, cost, t });
    const span = Math.max(from, ...bars.map((b) => b.from + b.secs * 1000)) - from, axis = span + (open ? Math.max(60000, span / 10) : 0);
    // Left and width are shares of the axis; a step of no measurable time has no bar (barWords hides it).
    const share = (ms) => (axis > 0 ? (ms / axis) * 100 : 0);
    bars.forEach((b) => {
      b.left = share(b.from - from);
      b.width = share(b.secs * 1000);
      b.bar.style.left = `${b.left.toFixed(2)}%`;
      b.bar.style.width = `${b.width.toFixed(2)}%`;
      barWords(b);
    });
    said();
    // Each second: the running bar grows, to the axis's end at most, and the texts count on; no node moves (a node
    // moved under the reader moves the page). live lets a kept node morphed by ctx.patch retime its own children.
    if (open) {
      det.retime = (live = det) => {
        const tot = live.querySelector(':scope > p.tl-total'), items = live.querySelector(':scope > ol.timeline')?.children;
        if (!tot || !items) return;
        bars.forEach((b, i) => {
          if (!barRunning(b) || !items[i]) return;
          const li = items[i], dur = li.querySelector(':scope > .tl-dur'), bar = li.querySelector(':scope > .tl-lane > .tl-bar'), tipEl = li.querySelector(':scope > .tl-tip');
          if (!dur || !bar || !tipEl) return;
          Object.assign(b, { dur, bar, tip: tipEl });
          measureBar(b, t);
          b.width = Math.min(100 - b.left, share(b.secs * 1000));
          b.bar.style.width = `${b.width.toFixed(2)}%`;
          barWords(b);
        });
        totalSaid(tot, { bars, from, timed, open, wait, cost, t });
      };
    }
  }
  // A closed "Show the time of every step" with no steps drawn in it, only its summary (the panel draws them when it opens): it is
  // hidden as trackDetail's is, when it has no step and no earlier attempt to show.
  // newest (panels/landed.js, panels/needs.js): given, the shell draws its steps in itself on its first open, from the
  // card newest(det) gives then (the row's card of the last draw, as a kept shell's own card can be an older one), and
  // keeps them when it closes: it opens again with what it drew. A panel draws an open one again as trackDetail, and a
  // closed one as its shell (it draws its steps again on its next open). The row's record of how it was drawn takes the
  // steps drawn in it (refill), so a kept row of Needs you that did not change stays as it is.
  // A redraw of a closed row empties its fold (Landed today) or puts a new shell in its place (Needs you); the shell
  // that opens next takes back the steps the card's fold drew last (FILLED), when none of them is on the page, so a
  // fold in them the owner opened (Setup's steps, a review's findings) stays open. When the card changed since, its
  // newest steps are drawn over them in place (refill), which keeps each fold's open state.
  function trackShell(t, card, earlier, newest) {
    const det = h('details', 'track-detail');
    det.append(h('summary', null, 'Show the time of every step'));
    if (typeof card === 'string') det.dataset.card = card;
    const prior = Array.isArray(earlier) && earlier.some((e) => e && typeof e === 'object' && e.track && typeof e.track === 'object');
    det.hidden = !stepsOf(t).some((s) => s.name !== 'queued') && !prior;
    if (typeof newest === 'function') {
      det.addEventListener('toggle', () => {
        if (!det.open) { if (det.drawn) keepFilled(det, det.dataset.card, det.drawn); return; }
        if (det.querySelector(':scope > ol.timeline')) return;
        const c = newest(det), drawn = drawnOf(c.track, c.earlier, c.testSkip, form()), kept = typeof card === 'string' ? FILLED.get(card) : null;
        const back = !!kept && kept.parts.every((n) => !n.isConnected);
        if (back) edited(det, () => det.append(...kept.parts));
        if (!back || kept.drawn !== drawn) {
          const full = trackDetail(c.track, c.card, null, c.earlier, repoOf(c), c.repo, undefined, c.testSkip);
          full.open = true;
          refill(det, full);
        }
        det.drawn = drawn;
        keepFilled(det, card, drawn);
      });
    }
    return det;
  }
  // The steps a card's fold drew last, by card id: {parts: its nodes but the summary, drawn: the card's track, earlier
  // attempts, testSkip and the Time and Date form they were drawn from (drawnOf)}. One a card, for the page's life. A
  // shell records them as it opens and as it closes; an open timeline a panel drew (trackDetail) records them as it
  // closes, so the fold that opens next takes back the last nodes the owner saw, with the folds opened in them.
  const FILLED = new Map();
  const drawnOf = (t, earlier, testSkip, f) => JSON.stringify([t, earlier, testSkip, f]);
  function keepFilled(det, card, drawn) {
    if (typeof card === 'string') FILLED.set(card, { parts: Array.from(det.children).filter((n) => n.tagName !== 'SUMMARY'), drawn });
  }

  // Why a blocked card stopped, as one sentence first ("2 tests failed after 3 fix rounds: a, b", "Review said NO-GO
  // three times", "Push refused: the check typecheck failed"), and its explanation under it, shown without a tap (no
  // <details>, so a phone, with no hover, reads it too). c: the card as Needs you has it (reason, track, reviews, push, check).
  const TIMES = ['', 'once', 'twice', 'three times'];
  // The umbrella of a split and one whose parts still have to land (parts/app-split.js, which Pulse shares): Landed
  // today (panels/landed.js) and an umbrella part's drawer (parts/board-drawers.js) say so, and Landed today counts every
  // other row as a landing (DASH_APP.splitUmbrella).
  const { splitUmbrella, splitNotBuilt } = window.DASH_SPLIT;
  const { firstSentence } = window.DASH_SENTENCE;
  function failure(c) {
    const full = typeof c.reason === 'string' && c.reason.trim() ? c.reason.trim() : 'no reason recorded';
    const at = lastFailed(c.track);
    const { names, timeout, fails, rounds, fixes } = failedTests(stepsOf(c.track), full);
    const nogo = (Array.isArray(c.reviews) ? c.reviews : []).filter((r) => r && r.verdict === 'NO-GO').length;
    // A review that could not finish ("review 2: review failed (exit 3; …)", "review 2 ended without one clear
    // verdict") stopped the card, not an earlier round's NO-GO: its own sentence leads.
    const reviewBroke = /^review \d+(:| ended\b)/i.test(full);
    let said, tests = null;
    if (c.push || /^push\b/i.test(full)) said = pushRefused(c, full);
    else if (names.length) { tests = { names, fixes }; said = testsSaid(names, rounds); }
    else if (timeout) said = `The tests timed out${typeof timeout.file === 'string' && timeout.file ? ` in ${timeout.file}` : ''}${rounds}`;
    else if (nogo && !reviewBroke && (at === 1 || /NO-GO/.test(full))) said = `Review asked for changes ${TIMES[nogo] || `${nogo} times`}`;
    else said = first(full);
    const checks = ranNoTest(fails);
    return { said, full, fails: checks ? null : fails, checks, tests };
  }
  // The sentence of a card its failed tests stopped (failure): "5 tests failed after 2 fix rounds: a, b, c and 2 more".
  const testsSaid = (names, rounds) => `${names.length} test${names.length === 1 ? '' : 's'} failed${rounds}: ${names.slice(0, 3).join(', ')}${names.length > 3 ? ` and ${names.length - 3} more` : ''}`;
  // The sentence a blocked card leads with (failure's said), drawn: a card its tests stopped (tests) as parts, a bad
  // "Tests failed" chip, a count tile of the tests and one of the fix rounds, then the tests' names as code, 3 and an
  // "N more" button (app-facts.js names, in its place at: the card and the line); any other as its sentence, with code
  // spans and paths as fill draws them.
  function saidEl(f, repoUrl, known, at) {
    if (!f.tests) return fill(h('p', 'reason why-said'), f.said, repoUrl, known, 'why-said');
    const { count, names } = app.findingText, n = f.tests.names.length, k = f.tests.fixes, p = h('p', 'reason why-said fact-row');
    p.append(chip('Tests failed', 'bad'), count(n, n === 1 ? 'test' : 'tests', 'bad'));
    if (k) p.append(count(k, k === 1 ? 'fix round' : 'fix rounds'));
    p.append(names(f.tests.names, 'test', null, at));
    return p;
  }
  // A failed run of no test files ("of" 0, no timeout) is a command that failed before any test ran (the project's
  // checks): it names no test, so its output is what the card leads with. A run of files whose failure names no case
  // (a Python test file) is a test failure and keeps its files.
  function ranNoTest(fails) {
    return !!fails && !fails.timeout && fails.of === 0;
  }
  // The failed tests of a blocked card (failure), from its steps recs: the cases' names, the timeout, the last failed
  // run's failures and the fix rounds full counts (" after 3 fix rounds"). The failed tests are the cause only when the
  // card stopped for them (its reason full: "the changed tests failed again…"): a card whose fix of those tests then
  // failed ("fix: …") stopped for its fix, and an earlier run's names are not why.
  function failedTests(recs, full) {
    const names = [];
    let timeout = null, fails = null;
    const byTests = /\b(?:tests|checks) failed\b/i.test(full) && !/^fix\b/i.test(full);
    if (byTests) recs.filter((s) => s.state === 'failed' && s.failures && typeof s.failures === 'object').slice(-1).forEach((s) => {
      (Array.isArray(s.failures.files) ? s.failures.files : []).forEach((f) => (f && Array.isArray(f.cases) ? f.cases : []).forEach((x) => { if (x && typeof x.name === 'string') names.push(x.name); }));
      if (s.failures.timeout && typeof s.failures.timeout === 'object') timeout = s.failures.timeout;
      fails = s.failures;
    });
    const m = /\bthe changed tests failed again (?:after their (\d+) fix rounds?|the same way as before an earlier test-fix round[^(\n]*,\s*after (\d+) fix rounds?)\b/.exec(full.split('\n')[0]);
    const n = m ? m[1] || m[2] : undefined;
    return { names, timeout, fails, rounds: n ? ` after ${n} fix round${n === '1' ? '' : 's'}` : '', fixes: n ? Number(n) : 0 };
  }
  // The sentence of a card whose push was refused (failure): the check that failed, else the reason's first sentence.
  function pushRefused(c, full) {
    const failedPush = /\bFAILED:?\s+([A-Za-z0-9_.:/-]+)/.exec(full);
    return `Push refused: ${c.check ? `the check ${c.check} failed` : failedPush ? `the check ${failedPush[1]} failed` : first(full.replace(/^push failed:?\s*/i, ''))}`;
  }
  // The first sentence of a text, cut at a word to 140 characters at most.
  function first(s) {
    const one = firstSentence(s);
    if (one.length <= 140) return one;
    const cut = one.slice(0, 140), sp = cut.lastIndexOf(' ');
    return `${(sp > 60 ? cut.slice(0, sp) : cut).replace(/[\s,:;]+$/, '')}…`;
  }
  // The sentence a blocked card leads with, then its explanation, shown without a tap in a block labelled "Why it
  // blocked" (ct-panels.css .why-block), by the kind of block: a review block ("the fix for [P1] ... did not hold after 1
  // round") draws its finding as the Declined panel does (level, linked place, claim, proof); a test block its failing
  // files and cases with their first failure lines (testFails); any other the reason as recorded, in full. A sentence
  // that already says the whole reason has no block. Code spans and file paths are drawn as fill draws them, linked in
  // the card's repository (repoOf). brief (reviewWhy): only the first finding, with the first sentence of its proof.
  const SHOWN_LINES = 12;
  // A repeat's block can name an unapproved change or a new P0 first, joined to the repeated P0 or P1 by "; " (card.sh
  // cardfix()): the recorded reason is one line, so that join, like a new line, starts a finding's row (reviewWhy).
  // joinAt(s) gives where the join starts in the reason's findings s, or -1 for none. Only a reason
  // that starts with a P0 or an approval mark has it, and only its first "; [P0]" or "; [P1]" outside quotes and code spans (a '"', or
  // a "'" that starts a word, opens a quote that only the same mark closes, a "'" only where it ends a word or ends a
  // quoted name of one word before "s" ('Stop's): a mark inside another quote or a code span, a '\"' inside a '"'
  // quote, or an apostrophe, is text; as in Markdown, a run of backticks opens a span that the next run of as many
  // closes, and a run that none closes is text, unless a join sits at the cut below: then the cut took its closing
  // run, and its span runs to the cut), or right after the first finding's 300 characters (card.sh keeps no more of it,
  // so a quote or code span it opened may not close), is it: the findings' texts are as the review wrote them. Bugs:
  // a proof that quoted "; [P2]" drew as a second finding, one that quoted "; [P1]" after the join as a third, and a
  // P0 proof that quoted "; [P1]" was cut there, its rest drawn as a false finding that took the repeated P1 in its
  // proof (also when the engine cut the P0 before its closing quote or backtick, and when a code span before the
  // quote, with one backtick or more each side, held a '"'); a single repeated P0 whose proof quoted "; [P1]" (no
  // join at all) was split there too, as the first quoted marker stood in for a join that was not found; one that
  // quoted it in single quotes, or after a '\"' in its quote, was split; a join after a P0 that cited a '"' in a code
  // span, or a quoted name in the possessive form, was taken as inside a quote.
  function joinAt(s) {
    const atCut = (i) => [...s.slice(0, i)].length === 300;
    const joins = /^\[P0\]|^\[P[1-3]\]\s*\[visible-unapproved\]/.test(s) ? [...s.matchAll(/; \[P[01]\]/g)].map((x) => x.index) : [];
    const cutAt = joins.find(atCut) ?? -1;
    const ticks = [...s.matchAll(/`+/g)], spans = [];
    for (let k = 0; k < ticks.length; k++) {
      const e = ticks.findIndex((t, j) => j > k && t[0].length === ticks[k][0].length);
      if (e < 0) {
        if (ticks[k].index < cutAt) spans.push([ticks[k].index, cutAt]);
        continue;
      }
      spans.push([ticks[k].index, ticks[e].index + ticks[e][0].length]);
      k = e;
    }
    const inCode = (i) => spans.some(([a, b]) => i >= a && i < b);
    const outside = (i) => {
      const word = (c) => /\w/.test(c ?? '');
      let q = '', at = 0;
      const closes = (k) => s[k] === q && (q !== "'" || !word(s[k + 1]) || (/^s(?!\w)/.test(s.slice(k + 1)) && !/\s/.test(s.slice(at, k))));
      for (let k = 0; k < i; k++) {
        const c = s[k];
        if (inCode(k)) continue;
        if (q === '"' && c === '\\') k++;
        else if (q) { if (closes(k)) q = ''; }
        else if (c === '"' || (c === "'" && !word(s[k - 1]))) { q = c; at = k; }
      }
      return q === '' && !inCode(i);
    };
    return joins.find((i) => outside(i) || atCut(i)) ?? -1;
  }
  // wholeWords(t, said): a finding of exactly 300 characters (with the spaces the cut left before " did not hold") is one
  // card.sh cut (joinAt), maybe inside a word or a code span: it ends at its last whole word, outside any open span, then
  // "…". Its last word is whole when the line of said (saidLines) that starts with t goes on with a space, the end, or
  // closing marks then either ("notice." or "`.inputs`,"); a line that is t was not cut. With no such line, only a last
  // word that ends in a closing backtick, or a cut at a space, is whole. Any other finding is as it came. Bug: the cut
  // gives no sign of a word it left whole, so the Board dropped one ("The same…" for a cut before " accepts").
  function wholeWords(t, said) {
    if ([...t].length !== 300) return t;
    const rest = said.find((l) => l.startsWith(t))?.slice(t.length);
    if (rest === '') return t;
    const whole = rest === undefined ? /\s$/.test(t) || t.endsWith('`') : /^[.,;:!?)\]}'"’”`]*(\s|$)/.test(rest);
    let end = whole ? t : t.replace(/\S+$/, '');
    const ticks = [...end.matchAll(/`+/g)];
    for (let k = 0; k < ticks.length; k++) {
      const e = ticks.findIndex((x, j) => j > k && x[0].length === ticks[k][0].length);
      if (e < 0) { end = end.slice(0, ticks[k].index); break; }
      k = e;
    }
    return `${end.trimEnd()}…`;
  }
  // tidy: the earlier attempt's saidLines: its cut finding is drawn by wholeWords; the other panels draw it as cut.
  function reviewWhy(full, repoUrl, known, brief, tidy) {
    // m[2]: the spaces the finding itself ended with, before the one space card.sh writes: they count in its 300 characters.
    const m = /^the fix for (\[P[0-3]\][\s\S]*?)(\s*)\sdid not hold after \d+ rounds?$/.exec(full);
    return m ? findingRows(m[1], m[2], repoUrl, known, brief, tidy) : null;
  }
  // The rows of the findings in text, a review block's (cut by card.sh); spaces: those its last finding ended with.
  function blockFindings(text, spaces, brief, tidy) {
    const join = joinAt(text);
    return (join < 0 ? text : `${text.slice(0, join)}\n${text.slice(join + 2)}`).split(/\n(?=\[P[0-3]\])/).slice(0, brief ? 1 : Infinity).map((t, i, parts) => {
      // f[2]: the marks after the level, each [E<n>] id drawn as a chip beside it (markChips).
      return /^\[(P[0-3])\]\s*((?:\[(?:E\d+|cleanup|visible-unapproved)\]\s*)*)(?:(\S+:\d+(?:[-–]\d+)?)[:,]?\s+(?=\S))?([\s\S]*)$/.exec((tidy ? wholeWords(i === parts.length - 1 ? t + spaces : t, tidy) : t).trim());
    }).filter(Boolean);
  }
  function findingRows(text, spaces, repoUrl, known, brief, tidy) {
    const rows = h('ol', 'output-findings');
    blockFindings(text, spaces, brief, tidy).forEach((f) => {
      const { at: cut, label } = proofAt(f[4]), claim = (cut < 0 ? f[4] : f[4].slice(0, cut)).trim(), proof = cut < 0 ? '' : f[4].slice(cut + label.length).trim();
      const row = h('li', 'output-finding'), head = h('div', 'finding-head'), said = h('p', 'finding-text');
      said.append(fill(h('strong', 'finding-claim'), claim, repoUrl, known, 'finding'));
      head.append(chip(f[1], f[1] === 'P0' || f[1] === 'P1' ? 'warn' : 'quiet'), ...markChips(f[2]), said);
      row.append(head);
      if (f[3]) { const p = h('p', 'finding-at'); p.append(codeEl(repoUrl, f[3], known, 'finding-at-link').el); row.append(p); }
      if (proof) row.append(h('p', 'finding-proof-label', 'Proof:'), fill(h('div', 'finding-proof-text'), brief ? first(proof) : proof, repoUrl, known, 'finding'));
      rows.append(row);
    });
    return rows.children.length ? rows : null;
  }
  // The reason whole, or its first SHOWN_LINES lines and a "Show all" button that shows the rest.
  function clipped(full, repoUrl, known) {
    const lines = full.split('\n'), draw = (t) => fill(h('div', 'why-text why-full'), t, repoUrl, known, 'why');
    if (lines.length <= SHOWN_LINES) return draw(full);
    const box = h('div', 'why-clip'), btn = h('button', 'btn btn-quiet show-all', 'Show all');
    btn.type = 'button';
    let part = draw(lines.slice(0, SHOWN_LINES).join('\n'));
    btn.addEventListener('click', () => { const all = draw(full); part.replaceWith(all); part = all; btn.remove(); });
    box.append(part, btn);
    return box;
  }
  function failureLine(c) {
    const f = failure(c), { said, full, fails } = f;
    const repoUrl = repoOf(c), known = new Set(pathsIn(full));
    const out = doc.createDocumentFragment();
    out.append(saidEl(f, repoUrl, known, `${c.card} failure`));
    const body = reviewWhy(full, repoUrl, known) || (fails && testFails(fails)) || (said !== full && clipped(full, repoUrl, known));
    if (body) out.append(whyBlock('Why it blocked', body));
    return out;
  }
  const whyBlock = (label, body) => { const box = h('div', 'reason why-block'); box.append(h('strong', 'why-label', label), body); return box; };
  // The short form, for Needs you, so its next step and buttons come right under the failure: {lead, rest}. lead is the
  // sentence, then the first finding (its level, place, claim and the first sentence of its proof) or the first failing
  // test file with its first failing case, in "Why it blocked"; rest is the whole explanation as failureLine draws it,
  // in "Why it blocked, in full", or null when the lead already says all of it. A plain reason leads with its sentence.
  function failureShort(c) {
    const f = failure(c), { said, full, fails, checks } = f;
    const repoUrl = repoOf(c), known = new Set(pathsIn(full));
    const lead = doc.createDocumentFragment();
    lead.append(saidEl(f, repoUrl, known, `${c.card} failure lead`));
    // A card the project's checks stopped leads with their output (the ShellCheck line); that is all of its reason.
    if (checks && said !== full) {
      lead.append(whyBlock('Why it blocked', clipped(full, repoUrl, known)));
      return { lead, rest: null };
    }
    const one = reviewWhy(full, repoUrl, known, true) || (fails && testFails(fails, true));
    if (one) lead.append(whyBlock('Why it blocked', one));
    const body = reviewWhy(full, repoUrl, known) || (fails && testFails(fails)) || (said !== full && clipped(full, repoUrl, known));
    return { lead, rest: body ? whyBlock('Why it blocked, in full', body) : null };
  }
  function seenStore() {
    let seen;
    try { seen = JSON.parse(window.localStorage.getItem(SEEN_KEY)); } catch { seen = null; }
    return Array.isArray(seen) ? seen.filter((k) => typeof k === 'string') : null;
  }
  // The keys not shown before in this browser, and the record of what is shown now. The first visit shows none as
  // new: everything on a page just opened would light up at once.
  function fresh(keys) {
    const seen = seenStore();
    try { window.localStorage.setItem(SEEN_KEY, JSON.stringify(keys)); } catch { /* a browser that keeps nothing shows no item as new */ }
    return seen === null ? [] : keys.filter((k) => !seen.includes(k));
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    return { track, drawTrack, fixNow, testProgress, earlierTip, trackDetail, trackShell, filedOf, failure, failureLine, failureShort,
      splitUmbrella, splitNotBuilt, fresh };
  });
})();
