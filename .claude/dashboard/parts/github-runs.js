// SPDX-License-Identifier: Apache-2.0
// Shared Conveyor GitHub Actions view model for Board, Web Pulse, and Terminal Pulse.
// Pure data-to-data module setting globalThis.DASH_GITHUB_RUNS with zero DOM calls.
// Reuses DASH_REMOTE_CI (parts/remote-ci.js) for HTTPS URL checks, SHA formatting, and remote check summaries.
(() => {
  'use strict';
  const COMPLETE_WINDOW_MS = 600 * 1000;
  const STALE_SETUP_FAIL_MS = 24 * 60 * 60 * 1000;
  const OFF_CAP_NOTE = 'uses no place on the belt';
  const DEPLOY_SAID = {
    failed: 'Failed',
    cancelled: 'Cancelled',
    'timed out': 'Timed out',
    unverified: 'Not verified',
  };
  const TERMINAL_OK_STATES = new Set(['passed', 'green', 'done', 'skipped']);
  const ACTIVE_STATES = new Set(['running', 'pending', 'waiting']);
  const REMOTE_CI_BAND_STATES = new Set(['pending', 'red', 'missing', 'unavailable']);
  const KNOWN_JOB_KINDS = new Set(['card', 'deploy', 'setup', 'write', 'probe', 'card-check']);

  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const int0 = (v) => (Number.isInteger(v) && v >= 0 ? v : 0);
  const str = (v) => (typeof v === 'string' ? v : '');
  const list = (v) => (Array.isArray(v) ? v : []);
  const fileOf = (path) => str(path).split('/').pop();

  function remoteCiApi() {
    const api = globalThis.DASH_REMOTE_CI;
    if (!api || typeof api.httpsUrl !== 'function' || typeof api.sha7 !== 'function') {
      throw new Error('DASH_REMOTE_CI is not loaded');
    }
    return api;
  }

  const safeUrl = (u) => remoteCiApi().httpsUrl(u);
  const sha7 = (s) => remoteCiApi().sha7(s);

  function parseIso(v) {
    if (typeof v !== 'string' || !v) return null;
    const ms = Date.parse(v);
    return Number.isFinite(ms) ? ms : null;
  }

  function toIso(ms) {
    return num(ms) ? new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z') : null;
  }

  function idStr(v) {
    if (typeof v === 'string' && v) return v;
    if (num(v)) return String(v);
    return '';
  }

  function actionsRunId(url) {
    const u = safeUrl(url);
    const m = u ? /\/actions\/runs\/(\d+)(?:[/?#]|$)/.exec(u) : null;
    return m ? m[1] : '';
  }

  function jobsText(jobs) {
    if (!jobs || !num(jobs.done) || !num(jobs.of)) return '';
    return jobs.of === 0
      ? 'no job started yet'
      : `${jobs.done} of ${jobs.of} ${jobs.of === 1 ? 'job' : 'jobs'} done`;
  }

  // Inline text data for a belt card waiting on GitHub checks or fixing a failed run:
  // {before, since, after, url}, or null when the card has no GitHub check activity.
  function cardInline(card, live) {
    const o = card && typeof card === 'object' ? card : {};
    const f = o.githubFix && typeof o.githubFix === 'object' ? o.githubFix : null;
    if (f) {
      const wf = str(f.workflow) || 'GitHub check';
      const at = !f.job
        ? 'GitHub did not give the failed job'
        : `the job ${f.job} ${f.jobStep ? `stopped at "${f.jobStep}"` : 'failed'}`;
      const round = num(f.fixRound) && num(f.fixRounds)
        ? ` Fix ${f.fixRound} of ${f.fixRounds}.`
        : num(f.fixRound) ? ` Fix ${f.fixRound}.` : '';
      return {
        before: `${wf} failed: ${at}. A fix session has the log.${round}`,
        since: null,
        after: '',
        url: safeUrl(f.url),
      };
    }
    if (o.step !== 'github') return null;
    const g = live && live.github && typeof live.github === 'object' ? live.github : null;
    if (!g) return { before: 'The run on GitHub is not read yet', since: null, after: OFF_CAP_NOTE, url: '' };
    const wf = str(g.workflow) || 'GitHub check';
    const commit = sha7(g.commit);
    if (!commit) return { before: `${wf} waits for its turn on GitHub`, since: null, after: OFF_CAP_NOTE, url: '' };
    const url = safeUrl(g.url);
    const jobs = !url
      ? 'GitHub has not listed the run yet'
      : jobsText(g.jobs) || 'job count not read';
    return {
      before: `${wf} on ${commit}`,
      since: g.startedAt || null,
      after: `${jobs} · ${OFF_CAP_NOTE}`,
      url,
    };
  }

  // Normalize a release run's deployment test (run.deploy, lib/reldeploy.sh); null when absent.
  // A deploy record still marked running on an ended parent release was left by a killed release (unknown).
  function deployOf(run) {
    const d = run && run.deploy;
    if (!d || typeof d !== 'object') return null;
    const running = d.status === 'running' && run.ended === null;
    const stoppedParent = d.status === 'running' && run.ended !== null;
    const label = Object.hasOwn(DEPLOY_SAID, d.status) ? DEPLOY_SAID[d.status] : 'Not known';
    const started = num(d.startedAt) ? d.startedAt * 1000 : NaN;
    const endedMs = parseIso(d.ended);
    const secs = endedMs !== null && Number.isFinite(started) ? Math.max(0, (endedMs - started) / 1000) : NaN;
    return {
      status: d.status,
      running,
      stoppedParent,
      reused: d.reused === true,
      label,
      workflow: fileOf(d.workflow),
      sha: sha7(d.sha),
      release: str(d.conveyorRun),
      url: safeUrl(d.url),
      started,
      startedAt: Number.isFinite(started) ? toIso(started) : null,
      endedAt: endedMs !== null ? d.ended : null,
      secs,
      of: int0(d.of),
      done: int0(d.done),
      job: str(d.job),
      step: str(d.step),
    };
  }

  // Derive the Deployment test step state from deployOf() and parent release context.
  function deployState(d, { why = [], moved, skipped, workflow, released } = {}) {
    if (d && d.running) return { state: 'now', label: '', none: '', block: 'the deployment test is running' };
    if (d && d.status === 'passed') {
      return moved ? { state: 'todo', label: '', none: '', block: '' } : { state: 'done', label: 'Passed', none: '', block: '' };
    }
    if (d || list(why).length) {
      const said = d
        ? { failed: 'failed', cancelled: 'was cancelled', 'timed out': 'timed out' }[d.status] || 'has no result that counts'
        : 'did not start';
      const fix = !!d && Object.hasOwn(DEPLOY_SAID, d.status) && !released;
      const retry = fix && !!workflow;
      return {
        state: 'failed',
        label: d ? d.label : '',
        none: 'did not start',
        fix,
        retry,
        chip: `Deployment test ${said}`,
        block: workflow ? `the deployment test ${said}${d && d.sha ? ` on ${d.sha}` : ''}${retry ? '' : '. The next release runs it again'}` : '',
      };
    }
    return { state: 'todo', label: '', none: skipped ? 'not run' : 'runs after the suite', block: '' };
  }

  // Inline and band summary for post-push remote CI, reusing DASH_REMOTE_CI.
  // Never fabricates completion ages; idle green stays inline-only (inBand: false).
  function pushInline(remoteCi, cardOf, repoUrl) {
    if (!remoteCi || typeof remoteCi !== 'object') return null;
    if (remoteCi.mode === 'unconfigured' || remoteCi.mode === 'off') return null;
    const api = remoteCiApi();
    const state = remoteCi.mode === 'on' && str(remoteCi.state) ? remoteCi.state : 'unknown';
    const warning = api.ciWarning(remoteCi, repoUrl || '');
    const repair = typeof cardOf === 'function' ? api.repairRows(remoteCi, cardOf) : [];
    const rawLp = state === 'missing' && remoteCi.landingParent && typeof remoteCi.landingParent === 'object'
      ? remoteCi.landingParent : null;
    const landingParent = rawLp
      ? {
        sha: api.sha7(rawLp.sha),
        state: str(rawLp.state),
        url: api.httpsUrl(rawLp.url),
        identicalTree: rawLp.identicalTree === true,
      }
      : null;
    return {
      mode: str(remoteCi.mode),
      state,
      sha: api.sha7(remoteCi.sha),
      names: api.ciNames(remoteCi),
      redNames: api.redNames(remoteCi),
      checks: list(remoteCi.checks),
      repair,
      rawRepair: remoteCi.repair && typeof remoteCi.repair === 'object' ? remoteCi.repair : null,
      cards: num(remoteCi.cards) ? remoteCi.cards : null,
      unpushed: num(remoteCi.unpushed) ? remoteCi.unpushed : null,
      landingParent,
      url: api.commitChecksUrl(repoUrl || '', remoteCi),
      warning,
      warningText: warning ? api.ciWarningText(warning) : '',
      inBand: REMOTE_CI_BAND_STATES.has(state),
      endedAt: null,
    };
  }

  // Shared label, tone, summary, and link rules for inline Remote checks in Web Pulse and Terminal Pulse.
  // Pending/missing/unavailable/unknown summaries include the required-check note from DASH_REMOTE_CI.
  function pushDisplay(ci, { markdown = false } = {}) {
    if (!ci || ci.mode !== 'on' || ci.state === 'none') return null;
    const code = (s) => (markdown ? `\`${s}\`` : s);
    let chipTone = 'warn', chipLabel = 'Unknown';
    if (ci.state === 'red') {
      const red = ci.redNames || [];
      chipTone = 'bad';
      chipLabel = red.length === 1 ? `${red[0]} failed` : red.length > 1 ? `${red.length} checks failed` : 'Failed';
    } else if (ci.state === 'green') {
      chipTone = 'ok';
      chipLabel = 'Passed';
    } else if (ci.state === 'pending') {
      chipTone = 'info';
      chipLabel = 'Running';
    } else if (ci.state === 'missing') {
      chipTone = 'warn';
      chipLabel = 'Missing';
    } else if (ci.state === 'unavailable') {
      chipTone = 'warn';
      chipLabel = 'Unavailable';
    }
    let summary;
    let useWarningDetail = false;
    if (ci.state === 'red' && ci.sha) {
      const cardsSaid = num(ci.cards) && ci.cards > 0
        ? ` (${ci.cards} landed ${ci.cards === 1 ? 'card' : 'cards'})`
        : '';
      const red = ci.redNames || [];
      const extra = red.length > 1 ? ` Failed: ${red.map(code).join(', ')}.` : '';
      summary = `On last push ${code(ci.sha)}${cardsSaid}.${extra} Idle merge and Release wait for a green commit.`;
    } else if (ci.state === 'green') {
      const names = ci.names?.length ? ` (${ci.names.map(code).join(', ')})` : '';
      summary = `Passed on last push${ci.sha ? ` ${code(ci.sha)}` : ''}${names}.`;
    } else if (ci.warning) {
      useWarningDetail = true;
      summary = [ci.warning.text, ci.warning.note].filter(Boolean).join(' ');
    } else {
      summary = ci.warningText || 'Remote check status is unavailable.';
    }
    return {
      chipTone,
      chipLabel,
      summary,
      useWarningDetail,
      linkUrl: ci.warning?.url || ci.url || '',
      linkLabel: ci.warning?.linkLabel ? `${ci.warning.linkLabel} ↗` : 'View run ↗',
    };
  }

  function suiteStateOf(run) {
    if (run.suiteResult === 'passed' || run.suiteResult === 'failed' || run.suiteResult === 'skipped') {
      return run.suiteResult;
    }
    const m = run.machine && typeof run.machine === 'object' ? run.machine : {};
    if (run.ended === null) {
      if (run.state === 'failed' || run.state === 'passed') return run.state;
      if (m.step === 'done') return num(m.failed) && m.failed > 0 ? 'failed' : 'passed';
      return 'running';
    }
    const st = str(run.state);
    if (st === 'refused') return 'failed';
    return st || 'unknown';
  }

  function cardItemsOf(cards, repo) {
    const out = [];
    for (const c of list(cards)) {
      if (!c || typeof c !== 'object') continue;
      const r = str(c.repo) || repo;
      const live = c.live && typeof c.live === 'object' ? c.live : null;
      const f = c.githubFix && typeof c.githubFix === 'object' ? c.githubFix : null;
      if (f) {
        const url = safeUrl(f.url);
        const runId = idStr(f.runId) || actionsRunId(url) || url || `card:${idStr(c.card) || idStr(c.issue) || str(f.workflow)}:fix:${num(f.fixRound) ? f.fixRound : ''}`;
        out.push({
          kind: 'card-check',
          state: 'failed',
          repo: r,
          runId,
          card: str(c.card) || null,
          issue: num(c.issue) ? c.issue : null,
          workflow: str(f.workflow) || null,
          sha: sha7(f.sha || f.commit),
          job: str(f.job) || null,
          step: str(f.jobStep) || null,
          fixRound: num(f.fixRound) ? f.fixRound : null,
          fixRounds: num(f.fixRounds) ? f.fixRounds : null,
          jobs: null,
          url,
          startedAt: null,
          endedAt: null,
          unresolved: true,
          inline: cardInline(c, live),
        });
      } else if (c.step === 'github') {
        const g = live && live.github && typeof live.github === 'object' ? live.github : null;
        const url = safeUrl(g && g.url);
        const commit = sha7(g && g.commit);
        const state = g && commit ? 'running' : 'waiting';
        const runId = idStr(g && g.runId) || actionsRunId(url) || url || `card:${idStr(c.card) || idStr(c.issue) || str(g && g.workflow) || 'github'}`;
        const jobs = g && g.jobs && num(g.jobs.done) && num(g.jobs.of)
          ? { done: g.jobs.done, of: g.jobs.of } : null;
        const label = [str(g && g.workflow) || 'card-check', state, commit, jobsText(jobs)].filter(Boolean).join(' · ');
        out.push({
          kind: 'card-check',
          state,
          label,
          repo: r,
          runId,
          card: str(c.card) || null,
          issue: num(c.issue) ? c.issue : null,
          workflow: str(g && g.workflow) || null,
          sha: commit,
          job: null,
          step: null,
          fixRound: null,
          fixRounds: null,
          jobs,
          url,
          startedAt: str(g && g.startedAt) || null,
          endedAt: null,
          inline: cardInline(c, live),
        });
      }
    }
    return out;
  }

  function suiteLabel({ isPrep, version, state, sha, machines, files, rerun, coverage, prep }) {
    const head = isPrep ? 'prep suite' : 'suite';
    const parts = [version ? `${head} ${version}` : head, state, sha];
    if (files) {
      const fFail = Array.isArray(files.failed) ? files.failed.length : (num(files.failed) ? files.failed : 0);
      if (files.done !== null && files.of !== null) parts.push(`${files.done} of ${files.of} files${fFail > 0 ? ` (${fFail} failed)` : ''}`);
      else if (files.done !== null) parts.push(`${files.done} ${files.done === 1 ? 'file' : 'files'}${fFail > 0 ? ` (${fFail} failed)` : ''}`);
      else if (fFail > 0) parts.push(`${fFail} ${fFail === 1 ? 'file' : 'files'} failed`);
    }
    if (machines && (machines.done !== null || machines.running !== null || machines.failed !== null)) {
      const mp = [];
      if (machines.done !== null) {
        const mLabel = machines.configured !== null
          ? `${machines.done} of ${machines.configured} machines done`
          : `${machines.done} ${machines.done === 1 ? 'machine' : 'machines'} done`;
        mp.push(machines.failed ? `${mLabel} (${machines.failed} failed)` : mLabel);
      } else if (machines.failed) {
        mp.push(`${machines.failed} failed`);
      }
      if (machines.running) mp.push(`${machines.running} running`);
      if (mp.length) parts.push(mp.join(', '));
    }
    if (rerun && typeof rerun === 'object') {
      const rDone = num(rerun.judged) ? rerun.judged : (num(rerun.done) ? rerun.done : null);
      const rOf = num(rerun.total) ? rerun.total : (num(rerun.of) ? rerun.of : null);
      const rRound = num(rerun.round) ? ` ${rerun.round}` : '';
      if (rDone !== null && rOf !== null) parts.push(`rerun${rRound}: ${rDone} of ${rOf}`);
      else if (rRound || rerun.active === true || Object.keys(rerun).length > 0) parts.push(`rerun${rRound}`);
    }
    if (coverage) parts.push(`coverage ${coverage}`);
    if (!isPrep && prep && (typeof prep !== 'object' || prep.ended == null)) parts.push('prep concurrent');
    return parts.filter(Boolean).join(' · ');
  }

  function fullTestSuiteEnd(run, fullTestRuns) {
    const started = str(run.suiteStarted);
    const sha = str(run.sha);
    if (!started || !sha) return null;
    for (const e of list(fullTestRuns)) {
      if (!e || typeof e !== 'object' || e.kind !== 'release') continue;
      if (str(e.started) === started && str(e.sha) === sha) {
        const t = str(e.time);
        if (t && parseIso(t) !== null) return t;
      }
    }
    return null;
  }

  function suiteRunId(entry, machine, url, isPrep) {
    const fallback = isPrep || entry.step === 'release-prep' ? 'prep' : 'suite';
    return idStr(machine.run) || str(machine.runId) || actionsRunId(url) || url || `${fallback}:${str(entry.version)}:${sha7(entry.sha)}`;
  }

  function suiteItemsOf(suites, repo, fullTestRuns) {
    const out = [];
    for (const run of list(suites)) {
      if (!run || typeof run !== 'object') continue;
      const r = str(run.repo) || repo;
      const m = run.machine && typeof run.machine === 'object' ? run.machine : null;
      const dep = deployOf(run);
      const deployOpen = !!(dep && dep.running);
      if (m && m.kind === 'actions') {
        const state = suiteStateOf(run);
        const url = safeUrl(m.url);
        const done = num(m.done) ? m.done : null;
        const failed = num(m.failed) ? m.failed : null;
        const running = num(m.running) ? m.running : null;
        const passed = done !== null && failed !== null ? Math.max(0, done - failed) : null;
        const f = run.files && typeof run.files === 'object' ? run.files : null;
        const files = f
          ? {
            done: num(f.done) ? f.done : null,
            of: num(f.of) ? f.of : null,
            failed: Array.isArray(f.failed) ? f.failed : (num(f.failed) ? f.failed : null),
          }
          : null;
        const runId = suiteRunId(run, m, url, false);
        // Prefer recorded suiteEnded; on older SSH hosts without it, read wholerun()'s recorded suite end time from
        // fullTest.runs (keyed by kind, suiteStarted, sha). Fall back to run.ended only when there is no deploy and
        // no fullTest.runs match for release-prep or a release's own passing run (relsuite() writes timedout: [];
        // relstart() omits it when copying a release-prep pass). If an older host's own passing release is still open
        // (ended === null) and neither suiteEnded nor fullTest.runs recorded when it passed, keep it visible until the
        // release records an end rather than hiding a fresh pass.
        const ownLegacyPass = run.step === 'release' && run.suiteResult === 'passed' && Array.isArray(run.timedout);
        const endedAt = state === 'running'
          ? null
          : str(run.suiteEnded)
            || fullTestSuiteEnd(run, fullTestRuns)
            || (!dep && (run.step === 'release-prep' || ownLegacyPass) ? str(run.ended) || null : null);
        const endedUnknown = state !== 'running' && !endedAt && ownLegacyPass && !dep && run.ended === null;
        const machines = {
          done,
          failed,
          running,
          passed,
          configured: num(m.machines) ? m.machines : null,
          doneIncludesFailed: true,
        };
        const rerun = run.rerun && typeof run.rerun === 'object' ? run.rerun : null;
        const coverage = str(run.coverage) || null;
        const prep = run.prep !== undefined && run.prep !== null ? run.prep : null;
        const version = str(run.version) || null;
        const sha = sha7(run.sha);
        const isPrep = run.step === 'release-prep';
        const workflow = fileOf(m.workflow || run.workflow) || null;
        out.push({
          kind: 'suite',
          state,
          label: suiteLabel({ isPrep, version, state, sha, machines, files, rerun, coverage, prep }),
          repo: r,
          runId,
          version,
          workflow,
          sha,
          url,
          startedAt: str(run.since) || null,
          endedAt,
          ...(endedUnknown ? { endedUnknown: true } : {}),
          parentState: str(run.state) || null,
          parentOpen: run.ended === null && deployOpen,
          machines,
          files,
          rerun,
          coverage,
          prep: isPrep ? true : prep,
        });
      }
      if (run.prep && typeof run.prep === 'object' && run.prep.machine && run.prep.machine.kind === 'actions') {
        const p = run.prep;
        const pm = p.machine;
        const pState = suiteStateOf(p);
        const pUrl = safeUrl(pm.url);
        const pDone = num(pm.done) ? pm.done : null;
        const pFailed = num(pm.failed) ? pm.failed : null;
        const pRunning = num(pm.running) ? pm.running : null;
        const pPassed = pDone !== null && pFailed !== null ? Math.max(0, pDone - pFailed) : null;
        const pf = p.files && typeof p.files === 'object' ? p.files : null;
        const pFiles = pf
          ? {
            done: num(pf.done) ? pf.done : null,
            of: num(pf.of) ? pf.of : null,
            failed: Array.isArray(pf.failed) ? pf.failed : (num(pf.failed) ? pf.failed : null),
          }
          : null;
        const pRunId = suiteRunId(p, pm, pUrl, true);
        const pEndedAt = pState === 'running'
          ? null
          : str(p.suiteEnded)
            || fullTestSuiteEnd(p, fullTestRuns)
            || (!deployOf(p) && (!p.step || p.step === 'release-prep') ? str(p.ended) || null : null);
        const pMachines = {
          done: pDone,
          failed: pFailed,
          running: pRunning,
          passed: pPassed,
          configured: num(pm.machines) ? pm.machines : null,
          doneIncludesFailed: true,
        };
        const pRerun = p.rerun && typeof p.rerun === 'object' ? p.rerun : null;
        const pCoverage = str(p.coverage) || null;
        const pVersion = str(p.version) || null;
        const pSha = sha7(p.sha);
        const pWorkflow = fileOf(pm.workflow || p.workflow) || null;
        out.push({
          kind: 'suite',
          state: pState,
          label: suiteLabel({ isPrep: true, version: pVersion, state: pState, sha: pSha, machines: pMachines, files: pFiles, rerun: pRerun, coverage: pCoverage, prep: true }),
          repo: r,
          runId: pRunId,
          version: pVersion,
          workflow: pWorkflow,
          sha: pSha,
          url: pUrl,
          startedAt: str(p.since) || null,
          endedAt: pEndedAt,
          parentState: str(p.state) || null,
          parentOpen: false,
          machines: pMachines,
          files: pFiles,
          rerun: pRerun,
          coverage: pCoverage,
          prep: true,
        });
      }
      if (dep) {
        const raw = run.deploy;
        const state = dep.running
          ? 'running'
          : dep.stoppedParent
            ? 'unknown'
            : dep.status === 'passed'
              ? 'passed'
              : Object.hasOwn(DEPLOY_SAID, dep.status)
                ? dep.status
                : str(dep.status) || 'unknown';
        const stateLabel = dep.running
          ? 'running'
          : dep.stoppedParent
            ? 'Not known'
            : dep.status === 'passed'
              ? 'Passed'
              : dep.label;
        const label = [dep.workflow || 'Deployment test', stateLabel, dep.sha].filter(Boolean).join(' · ');
        const runId = idStr(raw && raw.runId) || dep.release || actionsRunId(dep.url) || dep.url || `deploy:${str(run.version)}:${dep.sha}`;
        out.push({
          kind: 'deploy',
          state,
          label,
          repo: r,
          runId,
          version: str(run.version) || null,
          workflow: dep.workflow || null,
          sha: dep.sha,
          url: dep.url,
          startedAt: dep.startedAt,
          endedAt: dep.endedAt,
          secs: dep.secs,
          done: dep.done,
          of: dep.of,
          job: dep.job || null,
          step: dep.step || null,
          reused: dep.reused,
          stoppedParent: dep.stoppedParent,
          deploy: dep,
        });
      }
    }
    return out;
  }

  function remoteCiItemsOf(remoteCi, repo, repoUrl, cardOf) {
    const inline = pushInline(remoteCi, cardOf ? (id) => cardOf(id, repo) : undefined, repoUrl);
    if (!inline || inline.state === 'none') return [];
    const runId = `remote-ci:${inline.sha || inline.url || 'none'}`;
    return [{
      kind: 'remote-ci',
      state: inline.state,
      repo,
      runId,
      sha: inline.sha,
      url: inline.url,
      checks: inline.checks,
      repair: inline.repair,
      cards: inline.cards,
      landingParent: inline.landingParent,
      inBand: inline.inBand,
      startedAt: null,
      endedAt: null,
      inline,
    }];
  }

  function isHealthJobsShape(v) {
    return !!(v && typeof v === 'object' && !Array.isArray(v)
      && (Array.isArray(v.jobs) || Array.isArray(v.cardChecks))
      && (!Object.hasOwn(v, 'probe') || v.probe === null || (typeof v.probe === 'object' && !Array.isArray(v.probe))));
  }

  function jobListEntries(jobs) {
    const items = list(jobs).filter((j) => j && typeof j === 'object');
    const seen = new Set();
    for (const j of items) {
      const explicitKey = str(j.key) || str(j.id);
      if (explicitKey) seen.add(explicitKey);
    }
    const out = [];
    for (const j of items) {
      const explicitKey = str(j.key) || str(j.id);
      const baseKey = explicitKey || str(j.purpose) || str(j.kind) || String(out.length);
      let uniqueKey = baseKey;
      if (!explicitKey) {
        if (seen.has(uniqueKey)) {
          let n = out.length;
          while (seen.has(`${baseKey}:${n}`)) n += 1;
          uniqueKey = `${baseKey}:${n}`;
        }
        seen.add(uniqueKey);
      }
      out.push([baseKey, j, uniqueKey]);
    }
    return out;
  }

  function jobEntriesOf(githubJobs) {
    if (!githubJobs) return [];
    if (Array.isArray(githubJobs)) {
      return jobListEntries(githubJobs);
    }
    if (typeof githubJobs === 'object') {
      if (isHealthJobsShape(githubJobs)) {
        const out = jobListEntries(githubJobs.jobs);
        if (githubJobs.probe && typeof githubJobs.probe === 'object') {
          out.push(['probe', { kind: 'probe', purpose: 'probe', ...githubJobs.probe }]);
        }
        for (const c of list(githubJobs.cardChecks)) {
          if (c && typeof c === 'object') {
            const res = str(c.result);
            const state = res === 'pass' ? 'passed' : res === 'fail' ? 'failed' : (str(c.state) || res || 'unknown');
            out.push([
              `card:${str(c.card) || out.length}`,
              {
                ...c,
                kind: 'card-check',
                purpose: 'card',
                state,
                endedAt: str(c.endedAt) || str(c.time) || null,
              },
            ]);
          }
        }
        return out;
      }
      return Object.entries(githubJobs)
        .filter(([k, j]) => k !== 'draft' && j && typeof j === 'object');
    }
    return [];
  }

  function jobItemsOf(githubJobs, repo) {
    const out = [];
    for (const [entryKey, j, uniqueKey = entryKey] of jobEntriesOf(githubJobs)) {
      const r = str(j.repo) || repo;
      const rawKind = str(j.kind) || str(j.purpose) || str(entryKey) || 'unknown';
      const purpose = str(j.purpose) || str(entryKey) || null;
      const isProbe = rawKind === 'probe' || entryKey === 'probe';
      const isSetup = rawKind === 'setup' || rawKind === 'write';
      const isCardOutcome = rawKind === 'card-check' || (purpose === 'card' && !isSetup);
      const kind = isProbe ? 'probe' : isSetup ? 'setup' : isCardOutcome ? 'card-check' : rawKind;
      const unknownKind = !KNOWN_JOB_KINDS.has(rawKind) && !isProbe && !isSetup && !isCardOutcome;
      const asOf = str(j.asOf) || str(j.checkedAt) || str(j.updatedAt) || (isProbe ? (str(j.endedAt) || str(j.startedAt) || str(j.at) || null) : null);
      const state = str(j.state) || (isProbe && !str(j.checkedAt) && idStr(j.runId) ? 'running' : 'unknown');
      const url = safeUrl(j.url);
      const urlRunId = actionsRunId(url);
      const ref = idStr(j.runId) || idStr(j.run) || urlRunId || url;
      const runId = isCardOutcome
        ? (ref || `job:${uniqueKey || rawKind}:${purpose || ''}:${str(j.startedAt) || asOf || ''}`)
        : `job:${(ref ? entryKey : uniqueKey) || rawKind}:${ref || `${purpose || ''}:${str(j.startedAt) || asOf || ''}`}`;
      const label = isProbe
        ? `Suite probe · ${state}${asOf ? ` (as of ${asOf})` : ''}`
        : isSetup
          ? `${purpose ? `${purpose} ` : ''}${rawKind} · ${state}`
          : `${rawKind} · ${state}`;
      const jobName = str(j.job) || null;
      const jobStepName = str(j.jobStep) || null;
      const stepVal = isCardOutcome ? (jobStepName || str(j.step) || null) : (str(j.step) || null);
      out.push({
        kind,
        rawKind,
        unknownKind,
        state,
        label,
        repo: r,
        runId,
        ...(isCardOutcome ? {
          card: str(j.card) || null,
          issue: num(j.issue) ? j.issue : null,
          fixRound: null,
          fixRounds: null,
        } : {}),
        purpose,
        workflow: str(j.workflow) || null,
        sha: sha7(j.sha || j.commit),
        job: jobName,
        step: stepVal,
        jobStep: jobStepName,
        done: num(j.done) ? j.done : null,
        of: num(j.of) ? j.of : null,
        unit: str(j.unit) || null,
        mode: str(j.mode) || null,
        arg: str(j.arg) || null,
        adds: typeof j.adds === 'boolean' ? j.adds : null,
        reason: str(j.reason),
        asOf,
        url,
        startedAt: str(j.startedAt) || (isProbe ? str(j.at) || null : null),
        endedAt: str(j.endedAt) || (isProbe ? asOf : null),
        unresolved: typeof j.unresolved === 'boolean'
          ? j.unresolved
          : (isCardOutcome && state !== 'passed' && state !== 'skipped' && state !== 'done'),
      });
    }
    return out;
  }

  function collectScope(scope, cardOf) {
    const repo = str(scope.repo);
    const repoUrl = str(scope.repoUrl);
    const cards = scope.cards || scope.belt;
    const items = [];
    items.push(...cardItemsOf(cards, repo));
    const fullTestRuns = Array.isArray(scope.fullTestRuns) ? scope.fullTestRuns : scope.fullTest?.runs;
    items.push(...suiteItemsOf(scope.suites, repo, fullTestRuns));
    const remoteCi = Object.hasOwn(scope, 'remoteCi') && scope.remoteCi !== undefined ? scope.remoteCi : scope.health?.remoteCi;
    items.push(...remoteCiItemsOf(remoteCi, repo, repoUrl, cardOf));
    const githubJobs = Object.hasOwn(scope, 'githubJobs') && scope.githubJobs !== undefined ? scope.githubJobs : scope.health?.githubJobs;
    items.push(...jobItemsOf(githubJobs, repo));
    return items;
  }

  // Normalize all GitHub Actions flows from raw snapshot/panel inputs into a deduplicated list.
  // Deduplicates by repo + runId so multi-project views with identical issue numbers never collide.
  function collect(input, nowMs) {
    if (!input || typeof input !== 'object') return [];
    const cardOf = typeof input.cardOf === 'function' ? input.cardOf : undefined;
    const raw = [];
    if (Array.isArray(input.projects)) {
      for (const proj of input.projects) {
        if (proj && typeof proj === 'object') raw.push(...collectScope(proj, cardOf));
      }
    } else {
      raw.push(...collectScope(input, cardOf));
    }
    const seen = new Map();
    const out = [];
    for (const item of raw) {
      const key = `${item.repo}\0${item.runId}`;
      if (seen.has(key)) continue;
      const entry = { ...item, dedupKey: key };
      if (num(nowMs)) {
        const endMs = parseIso(entry.endedAt);
        entry.endedAgeMs = endMs !== null ? Math.max(0, nowMs - endMs) : null;
      }
      seen.set(key, entry);
      out.push(entry);
    }
    return out;
  }

  // Epoch ms when an item drops out of the Actions band, NaN when it must hide immediately (no completion timestamp),
  // or null when it does not expire by clock alone.
  function expiresAtMs(item) {
    if (!item || typeof item !== 'object') return NaN;
    if (item.kind === 'remote-ci') return null;
    if (item.kind === 'setup' && item.state === 'failed') {
      const refMs = parseIso(item.endedAt) ?? parseIso(item.startedAt);
      return refMs !== null ? refMs + STALE_SETUP_FAIL_MS : null;
    }
    if (ACTIVE_STATES.has(item.state) || item.endedUnknown === true) return null;
    if (TERMINAL_OK_STATES.has(item.state) || (item.kind === 'card-check' && item.unresolved === false)) {
      const endMs = parseIso(item.endedAt);
      return endMs !== null ? endMs + COMPLETE_WINDOW_MS : NaN;
    }
    return null;
  }

  // Filter normalized items for the Actions band.
  // - Remote CI: idle green stays inline-only; pending/red/missing/unavailable surface in the band.
  // - Passed/skipped/done/green completions and resolved card check failures stay visible for 10 min (599s visible, 600s hidden).
  // - Stale setup failures cap at 24h.
  // - Active runs, unresolved failures, and unknown future kinds/states stay visible.
  // - Returns [] when idle.
  function bandItems(items, nowMs = Date.now()) {
    const out = [];
    for (const item of list(items)) {
      if (!item || typeof item !== 'object') continue;
      if (item.kind === 'remote-ci') {
        if (item.inBand === true) out.push(item);
        continue;
      }
      const exp = expiresAtMs(item);
      if (exp !== null && (Number.isNaN(exp) || (num(nowMs) && nowMs >= exp))) continue;
      out.push(item);
    }
    return out;
  }

  function isFixing(item) {
    return item?.kind === 'card-check' && item.fixRound !== null && item.fixRound !== undefined;
  }

  function bandSummary(items) {
    let active = 0, failed = 0, recent = 0, other = 0;
    for (const item of list(items)) {
      if (isFixing(item) || item.state === 'running' || item.state === 'pending' || item.state === 'waiting') active += 1;
      else if (['failed', 'red', 'cancelled', 'timed out', 'unverified', 'unreadable'].includes(item.state)) failed += 1;
      else if (TERMINAL_OK_STATES.has(item.state) || (item.kind === 'card-check' && item.unresolved === false)) recent += 1;
      else other += 1;
    }
    return [
      active && `${active} active`,
      failed && `${failed} failed`,
      recent && `${recent} recent`,
      other && `${other} open`,
    ].filter(Boolean).join(' · ');
  }

  function fixSummary(f) {
    if (!f || typeof f !== 'object') return '';
    const round = num(f.fixRound) && num(f.fixRounds) ? ` ${f.fixRound}/${f.fixRounds}`
      : num(f.fixRound) ? ` ${f.fixRound}` : '';
    const loc = f.job ? ` (${f.job}${f.jobStep ? ': ' + f.jobStep : ''})` : '';
    return `GitHub fix${round}${loc}`;
  }

  function cardProgressOf(card, live) {
    const jobs = card?.step === 'github' && live?.github && typeof live.github === 'object' ? live.github.jobs : null;
    if (!jobs || !num(jobs.of) || jobs.of <= 0) return null;
    const done = num(jobs.done) ? jobs.done : 0;
    const noun = jobs.of === 1 ? 'job' : 'jobs';
    return { done, of: jobs.of, count: `${done}/${jobs.of} ${noun}`, longCount: `${done} of ${jobs.of} ${noun}` };
  }

  function tagOf(item) {
    const st = String(item?.state || 'unknown');
    if (isFixing(item)) return { label: 'Fixing', tone: 'warn', accent: 'accent-warn' };
    if (st === 'running') return { label: 'Running', tone: 'info', accent: 'accent-info' };
    if (st === 'pending') return { label: 'Pending', tone: 'info', accent: 'accent-info' };
    if (st === 'waiting') return { label: 'Waiting', tone: 'warn', accent: 'accent-warn' };
    if (st === 'failed' || st === 'red') return { label: 'Failed', tone: 'bad', accent: 'accent-bad' };
    if (st === 'cancelled') return { label: 'Cancelled', tone: 'bad', accent: 'accent-bad' };
    if (st === 'timed out') return { label: 'Timed out', tone: 'bad', accent: 'accent-bad' };
    if (st === 'unverified') return { label: 'Not verified', tone: 'bad', accent: 'accent-bad' };
    if (st === 'unreadable') return { label: 'Unreadable', tone: 'bad', accent: 'accent-bad' };
    if (st === 'missing') return { label: 'Missing', tone: 'warn', accent: 'accent-warn' };
    if (st === 'unavailable') return { label: 'Unavailable', tone: 'warn', accent: 'accent-warn' };
    if (st === 'unknown') return { label: 'Unknown', tone: 'warn', accent: 'accent-warn' };
    if (st === 'passed' || st === 'green') return { label: 'Passed', tone: 'ok', accent: 'accent-ok' };
    if (st === 'done') return { label: 'Done', tone: 'ok', accent: 'accent-ok' };
    if (st === 'skipped') return { label: 'Skipped', tone: 'ok', accent: 'accent-ok' };
    return { label: st.charAt(0).toUpperCase() + st.slice(1), tone: 'subdued', accent: 'accent-info' };
  }

  function titleOf(item) {
    if (item.kind === 'deploy') {
      return `Release ${item.version ? item.version + ' ' : ''}deploy${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'suite') {
      return `${item.prep === true ? 'Release-prep' : 'Release suite'}${item.version ? ' ' + item.version : ''}${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'card-check') {
      const head = item.issue ? 'Card #' + item.issue : item.card ? 'Card ' + item.card : 'Card check';
      return `${head}${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'remote-ci') {
      const names = item.inline?.names?.length ? item.inline.names.join(', ') : '';
      return `Push checks${names ? ' · ' + names : ''}`;
    }
    if (item.kind === 'setup') {
      return `${item.purpose ? item.purpose + ' setup' : 'Setup'}${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    if (item.kind === 'probe') {
      return `Suite probe${item.workflow ? ' · ' + item.workflow : ''}`;
    }
    const base = item.label || [item.rawKind || item.kind, item.purpose].filter(Boolean).join(' · ');
    return item.workflow && !base.includes(item.workflow) ? `${base} · ${item.workflow}` : base;
  }

  function progressOf(item) {
    let bar = null;
    const chips = [];
    if (item.kind === 'deploy' && num(item.of) && item.of > 0) {
      const done = num(item.done) ? item.done : 0;
      bar = { done, of: item.of, label: `${done} of ${item.of} ${item.of === 1 ? 'job' : 'jobs'}` };
    } else if (item.kind === 'card-check' && num(item.jobs?.of) && item.jobs.of > 0) {
      const done = num(item.jobs.done) ? item.jobs.done : 0;
      bar = { done, of: item.jobs.of, label: `${done} of ${item.jobs.of} ${item.jobs.of === 1 ? 'job' : 'jobs'}` };
    } else if (item.kind === 'suite' && item.machines) {
      const m = item.machines;
      if (num(m.configured) && m.configured > 0) {
        const done = num(m.done) ? m.done : 0;
        bar = { done, of: m.configured, label: `${done} of ${m.configured} ${m.configured === 1 ? 'machine' : 'machines'}` };
      }
      if (num(m.done) || (num(m.failed) && m.failed > 0)) {
        const failText = num(m.failed) && m.failed > 0 ? ` (${m.failed} failed)` : '';
        chips.push({ tone: m.failed > 0 ? 'bad' : 'ok', label: `${m.done ?? 0} done${failText}` });
      }
      if (num(m.running) && m.running > 0) chips.push({ tone: 'info', label: `${m.running} running` });
      if (num(m.configured) && num(m.done) && num(m.running)) {
        const queued = Math.max(0, m.configured - m.done - m.running);
        if (queued > 0) chips.push({ tone: 'subdued', label: `${queued} queued` });
      }
    } else if (item.kind === 'remote-ci' && Array.isArray(item.checks) && item.checks.length > 0) {
      const total = item.checks.length;
      const passed = item.checks.filter((c) => c && c.state === 'green').length;
      const failed = item.checks.filter((c) => c && c.state === 'red').length;
      bar = { done: passed + failed, of: total, label: `${passed}/${total} passed${failed ? ` · ${failed} failed` : ''}` };
    } else if (num(item.of) && item.of > 0) {
      const done = num(item.done) ? item.done : 0;
      const unit = item.unit || (item.of === 1 ? 'job' : 'jobs');
      bar = { done, of: item.of, label: `${done} of ${item.of} ${unit}` };
    }
    return bar || chips.length ? { bar, chips } : null;
  }

  function detailOf(item, { markdown = false } = {}) {
    const code = (s) => (markdown ? `\`${s}\`` : s);
    if (item.kind === 'deploy') {
      if (!item.job && !item.step) return '';
      const lead = item.job ? `Now: ${code(item.job)}` : 'Now';
      return `${lead}${item.step ? ` · step ${code(item.step)}` : ''}`;
    }
    if (item.kind === 'suite') {
      const bits = [];
      const f = item.files;
      if (f) {
        const fFail = Array.isArray(f.failed) ? f.failed.length : (num(f.failed) ? f.failed : 0);
        const failSaid = fFail > 0 ? ` (${fFail} failed)` : '';
        if (num(f.done) && num(f.of)) bits.push(`${f.done} of ${f.of} files${failSaid}`);
        else if (num(f.done)) bits.push(`${f.done} ${f.done === 1 ? 'file' : 'files'}${failSaid}`);
        else if (fFail > 0) bits.push(`${fFail} ${fFail === 1 ? 'file' : 'files'} failed`);
      }
      const r = item.rerun;
      if (r && typeof r === 'object') {
        const rDone = num(r.judged) ? r.judged : (num(r.done) ? r.done : null);
        const rOf = num(r.total) ? r.total : (num(r.of) ? r.of : null);
        const rRound = num(r.round) ? ` ${r.round}` : '';
        if (rDone !== null && rOf !== null) bits.push(`rerun${rRound}: ${rDone} of ${rOf}`);
        else if (rRound || r.active === true || Object.keys(r).length > 0) bits.push(`rerun${rRound}`);
      }
      if (item.coverage) bits.push(`coverage ${item.coverage}`);
      if (item.prep && typeof item.prep === 'object' && item.prep.ended == null) bits.push('prep concurrent');
      return bits.join(' · ');
    }
    if (item.kind === 'card-check') {
      if (isFixing(item) || item.job || item.step) {
        const who = item.job ? code(item.job) : 'GitHub check';
        const what = item.step ? `stopped at ${code(`"${item.step}"`)}` : 'failed';
        const round = num(item.fixRound)
          ? ` · Fix ${item.fixRound}${num(item.fixRounds) ? ` of ${item.fixRounds}` : ''}`
          : '';
        return `${who} ${what}${round}`;
      }
      if (item.state === 'running') return 'uses no place on the belt · waiting on GitHub before landing';
      if (item.state === 'waiting') return `${item.workflow || 'GitHub check'} waits for its turn on GitHub · uses no place on the belt`;
      return item.inline?.before || item.reason || '';
    }
    if (item.kind === 'remote-ci') {
      const red = item.inline?.redNames || [];
      const rep = item.inline?.repair || [];
      if (rep.length) {
        const prefix = red.length ? red.map((n) => code(n)).join(', ') + ' failed · ' : '';
        return prefix + rep.map((r) => (r.card && r.text.includes(r.card) ? r.text.replace(r.card, code(r.card)) : r.text)).join(' · ');
      }
      return item.inline?.warning?.text || '';
    }
    const loc = item.job && item.jobStep ? `Now: ${code(item.job)} · step ${code(item.jobStep)}`
      : item.job ? `Now: ${code(item.job)}`
        : item.jobStep ? `step ${code(item.jobStep)}`
          : (item.step ? `step ${code(item.step)}` : '');
    return [loc, item.asOf && `as of ${item.asOf}`, item.reason].filter(Boolean).join(' · ');
  }

  globalThis.DASH_GITHUB_RUNS = {
    COMPLETE_WINDOW_MS,
    STALE_SETUP_FAIL_MS,
    DEPLOY_SAID,
    ACTIVE_STATES,
    parseIso,
    collect,
    bandItems,
    expiresAtMs,
    cardInline,
    cardProgressOf,
    deployOf,
    deployState,
    pushInline,
    pushDisplay,
    isFixing,
    bandSummary,
    fixSummary,
    tagOf,
    titleOf,
    progressOf,
    detailOf,
  };
})();
