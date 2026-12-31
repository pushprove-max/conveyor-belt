// SPDX-License-Identifier: Apache-2.0
// GitHub Actions release suite rendering for panels/release.js (step 2 running and failed states), and the step
// Deployment test.
// Loaded before panels/release.js (panels/index.js).
(() => {
  'use strict';
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const int0 = (v) => (Number.isInteger(v) && v >= 0 ? v : 0);
  const isActions = (run) => Boolean(run && run.machine && typeof run.machine === 'object' && run.machine.kind === 'actions');
  const safeHref = (u) => (typeof u === 'string' && window.DASH_APP && window.DASH_APP.text && window.DASH_APP.text.issueUrl && window.DASH_APP.text.issueUrl(u) ? u : null);
  const sha7 = (sha) => (typeof sha === 'string' ? sha.slice(0, 7) : '');

  function openLink(h, url) {
    const href = safeHref(url);
    if (!href) return null;
    const a = h('a', 'btn btn-quiet', 'Open on GitHub');
    a.href = href;
    a.target = '_blank';
    a.rel = 'noopener';
    return a;
  }

  function progressBar(h, pct, color) {
    const bar = h('div', 'release-progress');
    const fill = h('i');
    fill.style.width = `${Math.max(0, Math.min(100, pct))}%`;
    fill.style.background = color;
    bar.append(fill);
    return bar;
  }

  function runParts(h, ctx, run, v, send) {
    const m = run.machine;
    const sha = sha7(run.sha);
    const line = h('span', null, `GitHub Actions${sha ? ` · running on ${sha}` : ''}`);
    if (typeof run.since === 'string') line.append(' · ', ctx.since(run.since, ' so far'));
    const f = run.files && typeof run.files === 'object' ? run.files : {};
    const done = num(f.done) ? f.done : null;
    const of = num(f.of) && f.of > 0 ? f.of : null;
    const count = done !== null && of !== null ? h('strong', 'num', `${done} of ${of} files`) : null;
    const pct = done !== null && of !== null ? Math.round((done / of) * 100) : 0;
    const bar = of !== null ? progressBar(h, pct, 'var(--accent)') : null;
    const mDone = int0(m.done), mRun = int0(m.running), mFail = int0(m.failed);
    const chips = h('div', 'ct-row-wrap');
    chips.dataset.list = 'actions-machines';
    chips.append(
      ctx.chip(`${mDone} ${mDone === 1 ? 'machine' : 'machines'} done`, 'ok'),
      ctx.chip(`${mRun} running`, 'info'),
      ctx.chip(`${mFail} failed`, mFail > 0 ? 'bad' : 'quiet'),
    );
    const tools = h('div', 'release-tools');
    const gh = openLink(h, m.url);
    if (gh) tools.append(gh);
    const stop = h('button', 'btn btn-final', 'Stop');
    stop.type = 'button';
    stop.dataset.act = 'release-stop';
    stop.dataset.focus = `release:${v.repo}:stop`;
    stop.title = 'Cancel the GitHub Actions run and end this release run.';
    tools.append(ctx.twice(stop, 'final', 'Click again to stop the run', () => send(ctx, v.repo, ['stop', String(run.version)], 'The run is stopped.', { btn: stop, focus: stop.dataset.focus })));
    const other = run.version !== v.version ? h('p', 'row-meta', `The suite of release ${run.version} runs. Stop stops it.`) : null;
    if (other) other.dataset.figure = 'stop-other';
    return { line, extra: [count, bar, chips, other, tools].filter(Boolean) };
  }

  function failedParts(h, ctx, run, data, v, send) {
    const m = run.machine;
    const sha = sha7(run.sha);
    const secs = typeof run.since === 'string' && typeof run.ended === 'string'
      ? Math.max(0, (Date.parse(run.ended) - Date.parse(run.since)) / 1000) : NaN;
    const line = h('span', null, `GitHub Actions${sha ? ` · ${sha}` : ''}${Number.isFinite(secs) ? ` · ${ctx.dur(secs)}` : ''}`);
    const f = run.files && typeof run.files === 'object' ? run.files : {};
    const of = num(f.of) && f.of > 0 ? f.of : null;
    const rows = Array.isArray(data && data.failed) ? data.failed : [];
    const bad = rows.length || (num(run.failed) ? run.failed : 0);
    const count = h('strong', 'num', of !== null ? `${bad} of ${of} files failed` : `${bad} ${bad === 1 ? 'file' : 'files'} failed`);
    const bar = progressBar(h, 100, 'var(--bad)');
    const ul = rows.length ? h('ul', 'release-reasons') : null;
    if (ul) {
      ul.dataset.list = 'failed';
      rows.forEach((r) => {
        const li = h('li');
        const code = h('code', 'why-code', String(r.file));
        const tests = Array.isArray(r.tests) ? r.tests : [];
        const why = tests.some((t) => t && t.timedOut) ? ' timed out'
          : tests.some((t) => t && t.reran) ? ' failed again when it ran alone' : ' failed';
        li.append(code, why);
        ul.append(li);
      });
    }
    const tools = h('div', 'release-tools');
    const fix = h('button', 'btn btn-primary', 'File fix cards');
    fix.type = 'button';
    fix.dataset.act = 'release-fixcards';
    fix.dataset.focus = `release:${v.repo}:fixcards`;
    fix.title = 'File fix cards for the failed test files of this release run.';
    tools.append(ctx.twice(fix, 'spend', 'Click again to file fix cards', () => send(ctx, v.repo, ['fixcards', v.version], `Fix cards filed for ${v.version}.`, { btn: fix, focus: fix.dataset.focus })));
    const gh = openLink(h, m.url);
    if (gh) tools.append(gh);
    return { line, extra: [count, bar, ul, tools].filter(Boolean) };
  }

  // The deployment test of a release run (run.deploy, lib/reldeploy.sh) as data; null when the run has none. One that
  // still says running on a run that ended was left by a killed release: its result is not known.
  const DEPLOY_SAID = { failed: 'Failed', cancelled: 'Cancelled', 'timed out': 'Timed out', unverified: 'Not verified' };
  const fileOf = (path) => String(path || '').split('/').pop();
  function deployOf(run) {
    const d = run && run.deploy;
    if (!d || typeof d !== 'object') return null;
    const running = d.status === 'running' && run.ended === null;
    const label = DEPLOY_SAID[d.status] || 'Not known';
    const started = num(d.startedAt) ? d.startedAt * 1000 : NaN, of = int0(d.of), done = int0(d.done);
    return {
      status: d.status, running, label, workflow: fileOf(d.workflow), sha: sha7(d.sha), release: String(d.conveyorRun || ''), runId: String(d.runId || ''), url: d.url,
      started, secs: Math.max(0, (Date.parse(d.ended) - started) / 1000), of, done, job: String(d.job || ''), step: String(d.step || ''),
    };
  }
  // The step Deployment test as data: its state and label (release.js STATUS), what it says when no run of the test is
  // recorded, and block: why Release waits, '' when the test does not hold it. d: deployOf(); why: the reasons of the
  // ended run about the test; moved: main moved since the run; skipped: a release made without tests; workflow: the one
  // chosen now; released: the version is out. fix: File a fix card is offered; retry: Run it again is, which
  // `release-run deploy again` refuses with no workflow chosen, and Release then waits for it. With none chosen, a test
  // that did not pass blocks nothing: the next release runs no deployment test.
  function deployState(d, { why, moved, skipped, workflow, released }) {
    if (d && d.running) return { state: 'now', label: '', none: '', block: 'the deployment test is running' };
    if (d && d.status === 'passed') {
      return moved ? { state: 'todo', label: '', none: '', block: '' } : { state: 'done', label: 'Passed', none: '', block: '' };
    }
    if (d || why.length) {
      const said = d ? { failed: 'failed', cancelled: 'was cancelled', 'timed out': 'timed out' }[d.status] || 'has no result that counts' : 'did not start';
      const fix = !!d && Object.hasOwn(DEPLOY_SAID, d.status) && !released, retry = fix && !!workflow;
      return { state: 'failed', label: d ? d.label : '', none: 'did not start', fix, retry,
        block: workflow ? `the deployment test ${said}${d && d.sha ? ` on ${d.sha}` : ''}${retry ? '' : '. The next release runs it again'}` : '' };
    }
    return { state: 'todo', label: '', none: skipped ? 'not run' : 'runs after the suite', block: '' };
  }
  // Its drawn parts, as the approved mockup has them: the line, then the jobs with a bar, where it failed, the reasons,
  // and the buttons. stop: the panel's Stop while the test runs, else null; acts: deployActs().
  function deployParts(h, ctx, d, workflow, st, reasons, stop, acts) {
    const line = ctx.text.fill(h('span'), `${d ? d.workflow : fileOf(workflow) || 'The workflow'} · ${d ? `${d.running ? 'running on ' : ''}${d.sha}` : st.none}`);
    line.dataset.figure = 'deploy';
    if (!d) return { line, extra: [reasons] };
    if (d.running && num(d.started)) line.append(' · ', ctx.since(new Date(d.started).toISOString(), ' so far'));
    else if (num(d.secs)) line.append(` · ${ctx.dur(d.secs)}`);
    if (d.runId) line.append(` · run ${d.runId}`);
    const count = d.of ? h('strong', 'num', `${d.done} of ${d.of} jobs`) : null;
    const bar = d.running && d.of ? progressBar(h, (d.done / d.of) * 100, 'var(--accent)') : null;
    const at = d.job ? h(d.running ? 'p' : 'ul', d.running ? 'row-meta' : 'release-reasons') : null;
    if (at) {
      const said = d.running ? ` runs${d.step ? ` "${d.step}"` : ''}` : ` ${d.status === 'failed' ? 'failed' : 'stopped'}${d.step ? ` at "${d.step}"` : ''}`;
      const box = d.running ? at : h('li');
      box.append(h('code', 'why-code', d.job), said);
      if (box !== at) at.append(box);
    }
    const tools = h('div', 'release-tools'), gh = openLink(h, d.url);
    tools.append(...acts);
    if (gh) tools.append(gh);
    if (stop) tools.append(stop);
    // A failed job with its step says all that the reason of the refusal says.
    return { line, extra: [count, bar, at, d.status === 'failed' && at ? null : reasons, tools.childElementCount ? tools : null] };
  }

  // The buttons of a test that did not pass (st: deployState()), each on a second click. v: {repo, version, release: the
  // release run of the test shown, so a page drawn before a retry files no card for the retry's failure, closing: the
  // ended run still holds the release lock, which refuses another run}.
  function deployActs(h, ctx, st, v, send) {
    const button = (act, cls, label, title, ask, args, said) => {
      const b = h('button', cls, label);
      b.type = 'button'; b.dataset.act = act; b.dataset.focus = `release:${v.repo}:${act}`; b.title = title;
      return ctx.twice(b, 'spend', ask, () => send(ctx, v.repo, args, said, { btn: b, focus: b.dataset.focus }));
    };
    const out = [];
    if (st.fix) {
      out.push(button('deploy-fixcard', 'btn btn-primary', 'File a fix card', 'File a release fix card with the GitHub run and the failure. The test does not run again by itself.',
        'Click again to file a fix card', ['fixcards', v.version, 'deploy', v.release], `The deployment test of ${v.version} has a fix card.`));
    }
    if (st.retry) {
      const again = button('deploy-again', 'btn btn-quiet', 'Run it again', 'Run the release again with one new deployment test on GitHub. If main has moved, the full test suite runs first.',
        `Click again to run the deployment test. Release ${v.version} goes out if it passes`, ['deploy', 'again', v.version], `Release ${v.version} started again.`);
      again.disabled = v.closing;
      out.push(again);
    }
    return out;
  }

  function startFb(ctx, repo, args, opts, onRetry) {
    const af = window.ACT_FEEDBACK;
    if (!af) return null;
    const [defRun, defDone] = af.verbs('release-run', args);
    const focus = (opts && opts.focus) || `release:${repo}:${String(args[0] || 'run')}`;
    const btn = opts && opts.btn && opts.btn.isConnected ? opts.btn : null;
    if (btn && btn.dataset && !btn.dataset.focus) btn.dataset.focus = focus;
    const done = (opts && opts.done) || defDone;
    const handle = af.start({
      key: focus, focus, btn, repo, page: 'Release', dest: 'live', sub: 'release', multiRepo: true,
      running: (opts && opts.running) || defRun, done, showToast: true,
      onDraw: ctx.redraw, onRetry,
    });
    return handle ? { handle, done } : null;
  }

  window.DASH_APP.part('release-actions', () => ({ isActions, runParts, failedParts, deployOf, deployState, deployParts, deployActs, sha7, startFb }));
})();
