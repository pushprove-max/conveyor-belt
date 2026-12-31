// SPDX-License-Identifier: Apache-2.0
// GitHub Actions release suite rendering for panels/release.js (step 2 running and failed states).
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

  window.DASH_APP.part('release-actions', () => ({ isActions, runParts, failedParts, sha7, startFb }));
})();
