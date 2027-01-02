// SPDX-License-Identifier: Apache-2.0
// Commit Patterns adapter for the unified Code Audits hub (parts/heals-audits-hub.js):
// mounts parts/tests-patterns.js inside S.parts.panes.patterns using the Self-heals snapshot row
// (patternScan, clis, models, testsSeat, entries, batched, repo, repoUrl) and reuses the shared helpers in
// DASH_APP.testsUI, DASH_APP.seatSelect, DASH_APP.cardFile, and DASH_APP.openAuditPane.
(() => {
  'use strict';
  const ROWS = 50;
  const MODEL = /^[A-Za-z0-9][A-Za-z0-9._:/@[\]-]{0,191}$/;
  const ACTS = { 'pattern-scan': 'Commit pattern scan' };
  const ENDED = { done: 'Done', stopped: 'Stopped', failed: 'Failed', 'timed out': 'Timed out' };
  const ADMIN_ACTS = new Set(['audit-continue', 'pattern-stop', 'pattern-dismiss', 'pattern-cluster-file']);
  const STILL_ACTS = new Set([
    'pattern-preview', 'pattern-expand-specs', 'pattern-expand-IDs', 'pattern-entries', 'pattern-radar',
    'pattern-search', 'pattern-sort', 'pattern-reset', 'pattern-copy', 'pattern-copy-ids', 'pattern-spec-copy',
    'pattern-card', 'pattern-clear', 'pattern-harm', 'pattern-harm-all', 'pattern-harm-clear',
    'pattern-drop', 'pattern-drop-all', 'pattern-drop-clear',
  ]);
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const list = (v) => (Array.isArray(v) ? v : []);
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const pct = (x) => (num(x) === null ? '—' : `${x > 0 ? '+' : ''}${Math.round(x * 100)}%`);
  const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;
  const mmss = (s) => { const t = Math.max(0, Math.floor(s)); return `${Math.floor(t / 60)}:${String(t % 60).padStart(2, '0')}`; };
  const live = (a) => Boolean(a && (a.state === 'running' || a.state === 'queued'));
  const seatOf = (s) => (obj(s) && typeof s.cli === 'string' && typeof s.model === 'string'
    ? { cli: s.cli, model: s.model, effort: typeof s.effort === 'string' ? s.effort : null } : null);

  function snapshotDataOf(r) {
    const ps = obj(r.patternScan);
    const run = ps && obj(ps.running) && typeof ps.running.id === 'string' ? ps.running : null;
    const entries = Array.isArray(r.entries) ? r.entries.filter((e) => obj(e) && typeof e.id === 'string').map((e) => e.id) : null;
    return {
      repo: r.repo,
      repoUrl: r.repoUrl || null,
      tests: { patternScan: ps || {} },
      testActions: { models: obj(r.models), actions: run ? [run] : [] },
      control: { tests: obj(r.testsSeat) },
      clis: obj(r.clis),
      healsOpen: entries,
      healsBatched: obj(r.batched),
    };
  }

  function liveFiledOf(repo, id, n) {
    const dec = window.DASH_APP?.partData?.('declined');
    const row = list(dec?.heals).find((r) => obj(r) && r.repo === repo);
    const rec = obj(row?.patternScan?.latest);
    const cf = window.DASH_APP?.cardFile;
    return rec && rec.id === id && cf ? cf.filedOf(rec, n) : null;
  }

  window.DASH_APP.part('heals-patterns', (deps) => {
    const { S: healsS, h, audit } = deps;
    const ui = window.DASH_APP.testsUI;
    const mp = window.DASH_APP.use('model-picker');
    const { placed } = window.DASH_APP.use('rules-place');
    const wavesOf = (xs, n) => window.DASH_APP.use('heals-cards').wavesOf(xs, n);
    const reading = new Map(), following = new Map();
    const localS = {
      el: null, ctx: null, ctxs: {}, d: null, busy: false,
      texts: new Map(), stopping: new Set(), lastBtn: null,
      psRepo: undefined,
    };

    const WAIT = window.DASH_APP.waitLine.text;
    const NO_SEAT = window.DASH_APP.noTestsModel;
    const limits = () => window.DASH_APP.filingLimits || { title: 200, body: 2500, said: 300 };
    const BODY_MAX = limits().body;
    const TITLE_MAX = limits().title;
    const cardFile = () => window.DASH_APP.cardFile;
    const actions = () => list(localS.d?.testActions?.actions).filter((a) => obj(a) && typeof a.id === 'string');
    const tmodel = () => seatOf(localS.d?.control?.tests);
    const modelsOf = (cli) => mp.modelsOf(obj(localS.d?.testActions), cli, obj(localS.d?.clis) || {});
    const effortsOf = (cli) => mp.effortsOf(cli, obj(localS.d?.clis) || {});
    const openPatterns = (repo) => window.DASH_APP.openAuditPane('patterns', repo, healsS);

    function say(text) {
      const n = localS.el && localS.el.querySelector('.tests-note');
      if (n) n.textContent = text;
    }

    const button = (text, cls, act, label, fn) => ui.button(localS.ctx, text, cls, act, label, fn, ADMIN_ACTS);
    const field = (act, label, value, set, o = {}) => ui.field(localS.ctx, act, label, value, set, o, limits().said);
    const seatSelect = (act, label, opts, value, fn) => window.DASH_APP.seatSelect(localS.ctx.h, act, label, opts, value, fn);
    const progress = (label, value, max) => ui.progress(localS.ctx.h, label, value, max);
    const copy = (text) => ui.copy(text, say);
    const outHost = () => ({ S: localS, say, draw: drawNow });
    localS.output = (id, el) => ui.outputText(outHost(), reading, id, el);
    localS.showOutput = (a) => ui.showOutputBtn(outHost(), reading, a, button, (x) => { if (live(x)) following.set(x.id, x); });

    function actNow(a) {
      const elH = localS.ctx.h, name = ACTS[a.action] || String(a.action);
      const modelCost = window.DASH_APP.use('heals-coverage').modelCostEls(localS.ctx, a, localS.d?.repo);
      if (a.state === 'queued') return [...modelCost, progress(`Waiting: ${name}`)];
      if (a.state === 'running') {
        const t0 = Date.parse(a.start || ''), u = Number.isNaN(t0) ? 0 : Math.max(0, (localS.ctx.now() - t0) / 1000);
        const lim = num(a.limit) || 0;
        const bar = a.total && num(a.reviewed) !== null && a.reviewed < a.total
          ? progress('Evidence windows reviewed', a.reviewed, a.total) : progress(name);
        if (!Number.isFinite(t0)) return [...modelCost, bar];
        const duration = elH('span', 'audit-duration', localS.ctx.text.clockTook(u));
        duration.dataset.start = t0;
        const used = elH('span', 'board-from');
        used.append(duration, lim ? ` of the ${mmss(lim)} time limit` : ' used');
        return [...modelCost, bar, used];
      }
      const t0 = Date.parse(a.start || ''), t1 = Date.parse(a.end || '');
      const took = Number.isNaN(t0) || Number.isNaN(t1) ? '' : mmss((t1 - t0) / 1000);
      return [elH('span', 'tests-result', `${ENDED[a.state] || String(a.state)}${took ? ` in ${took}` : ''} · ${localS.ctx.when(a.end || a.start)}`)];
    }

    const sendHost = () => ({
      S: localS, say, draw: drawNow, WAIT, focusPrefix: 'pattern', fbPage: 'Code Audits',
      fbDest: 'selfheals', fbSub: 'audits',
      onShow: (r) => () => openPatterns(r),
      poll: (r) => window.CT_OVERLAYS?.refreshHeals?.(r),
    });
    const send = (action, args, said, then, no, any = false, repo = localS.d.repo, fb = null) =>
      ui.sendAction(sendHost(), action, args, said, then, no, any, repo, fb);
    const editor = (c, pk, o = { cls: 'tests-patterns', act: 'pattern-card', max: BODY_MAX }) =>
      cardFile().editor(c, pk, o, { S: localS, field, TITLE_MAX });
    const fileCards = (p, pk, sel, action = 'pattern-scan-file', opts = {}) => {
      const repo = localS.d.repo;
      return cardFile().fileCards(p, pk, sel, action, {
        ...opts,
        host: { S: localS, say, send, draw: drawNow, WAIT },
        page: 'Code Audits', dest: 'selfheals', sub: 'audits',
        focus: opts.focus || `pattern-file:${repo}:${p.id}`,
        onShow: () => openPatterns(repo),
        readItem: (k) => { const ref = liveFiledOf(repo, p.id, k); return ref ? { state: 'filed', ref } : null; },
        poll: () => window.CT_OVERLAYS?.refreshHeals?.(repo),
        waves: (items) => wavesOf(items.slice().sort((a, b) => a.wave - b.wave || a.n - b.n), 15),
      });
    };

    const still = (root) => ui.still(root, localS.busy, { acts: STILL_ACTS });

    localS.openPatterns = openPatterns;
    // patternScan.latest lists successful scans only. A matching Tests action
    // can report why this particular start ended without publishing findings.
    localS.scanError = (repo, id) => {
      if (!id) return null;
      const project = localS.ctx.project(window.DASH_APP.partData('tests'));
      if (project?.repo !== repo) return null;
      const run = list(project.testActions?.actions).find(a => a?.action === 'pattern-scan' && a.id === id);
      if (!run || !['failed', 'stopped', 'timed out'].includes(run.state)) return null;
      return [ENDED[run.state], run.reason].filter(Boolean).join(' · ');
    };
    const shared = {
      S: localS, pct, ROWS, num, list, obj, tests: () => obj(localS.d?.tests), button, say, send, actNow, copy,
      actions, live, tmodel, field, plural, seatSelect, modelsOf, effortsOf, editor,
      editOf: (c, pk) => cardFile().editOf(c, pk),
      fileCards,
      filedOf: (p, n) => cardFile().filedOf(p, n),
      MODEL, NO_SEAT, BODY_MAX, draw: () => drawNow(), WAIT, CAME: ui.CAME, ACTS,
    };
    localS.confirmRun = (b, bar, details, scanArgs, launch, refuse) => {
      const repo = localS.d.repo, api = window.DASH_APP.auditPreview;
      const runStart = (_btn, pv) => {
        const args = scanArgs();
        if (typeof args === 'string' || localS.busy) { refuse(typeof args === 'string' ? args : WAIT); drawNow(); return; }
        launch(pv?.previewId ? ['--preview-id', pv.previewId, ...args] : args);
      };
      const prepare = ({ signal }) => {
        const args = scanArgs();
        if (typeof args === 'string') return Promise.reject(new Error(args));
        return api.fetchPreview(api.paramsFromArgs(repo, 'patterns', args), signal);
      };
      window.DASH_APP.auditStart.confirm(localS.ctx, localS, b, bar, details, runStart, false, { label: b.textContent, prepare });
    };
    const { patternsPart } = window.DASH_APP.use('tests-patterns', shared);

    function rootOf(el) {
      let root = el.querySelector(':scope > .tests');
      if (root) return root;
      root = h('div', 'tests');
      const cancel = e => {
        if (e.target.closest('.vfy-scan-row')) localS.auditConfirm?.reset();
      };
      root.addEventListener('input', cancel, true);
      root.addEventListener('change', cancel, true);
      root.addEventListener('click', (e) => {
        localS.lastBtn = e.target?.closest ? e.target.closest('button') : null;
      }, true);
      const note = h('p', 'tests-note');
      note.setAttribute('aria-live', 'polite');
      el.replaceChildren(root, note);
      return root;
    }

    const watch = window.DASH_APP.auditStart.watch('patterns', drawNow, 'patterns', healsS.ctx);
    localS.checkProgress = watch.check;
    localS.progressError = () => watch.error();
    localS.stopScan = (repo, id, btn) => {
      if (localS.busy) { say(WAIT); return; }
      const af = window.ACT_FEEDBACK;
      const focus = `pattern-stop:${repo}:${id}`;
      const ctrl = af?.start?.({
        key: `tests:${repo}:${focus}`, focus, btn, repo, page: 'Code Audits',
        dest: 'selfheals', sub: 'audits',
        onShow: () => openPatterns(repo),
        running: 'Stopping', done: 'Scan stopped', onDraw: () => drawNow(),
      }) || null;
      if (af && !ctrl) return;
      const note = (raw) => `Stop sent: ${ACTS['pattern-scan']}.${raw ? ` ${raw}` : ''}`;
      send('pattern-scan', ['stop', id], (t) => note(t), (t) => {
        if (localS.psSent.get(repo)?.runId === id) localS.psSent.delete(repo);
        if (localS.d?.repo === repo) localS.stopping.add(id);
        watch.stopRequested(repo, id, ctrl, note(t));
      }, (why, lost, came, status) => {
        if (came) {
          if (localS.psSent.get(repo)?.runId === id) localS.psSent.delete(repo);
          if (localS.d?.repo === repo) localS.stopping.add(id);
          watch.stopRequested(repo, id, ctrl, note(''));
          return ui.CAME;
        }
        if (lost || window.DASH_APP.auditStart.isLostReply({ status })) {
          if (localS.d?.repo === repo) localS.stopping.add(id);
          const detail = (why || 'No answer came back').replace(/[.!?]+$/, '');
          const msg = `${detail}. Checking status; the stop may still be taking effect.`;
          watch.stopRequested(repo, id, ctrl, note(''), {
            unconfirmed: true,
            lostMsg: msg,
          });
          return msg;
        }
        watch.stopFailed(repo, id);
        localS.stopping.delete(id);
        const reason = `Not stopped: ${why}`;
        ctrl?.fail({ reason });
        return reason;
      }, true, repo, { ctrl, keepOpen: true });
    };
    let published;
    function drawNow() {
      const el = localS.el;
      if (!el || !localS.d) return;
      const repo = localS.d.repo;
      const saved = published.running || published.status || published.latest;
      const run = watch.observe(repo, localS.psSent.get(repo), saved, localS.ctx.now());
      if (run) {
        if (live(run) && watch.isStopping(repo, run.id)) localS.stopping.add(run.id);
        else localS.stopping.delete(run.id);
      }
      if (run && run !== saved) {
        localS.d.tests.patternScan = live(run) ? { ...published, running: run }
          : { ...published, running: null, status: run };
        localS.d.testActions.actions = live(run) ? [run] : [];
      }
      const root = rootOf(el);
      placed(root, () => [patternsPart([])], still, localS.ctx, window.DASH_APP.testsPlace);
      window.ACT_FEEDBACK?.sync?.(root);
    }

    function draw(m, active) {
      if (!active) return;
      const el = healsS.parts?.panes?.patterns;
      if (!el) return;
      localS.el = el;
      localS.ctx = healsS.ctx;
      localS.ctxs = { tests: healsS.ctx };
      const rows = list(m?.lists).filter((r) => obj(r) && typeof r.repo === 'string');
      const all = Boolean(m?.all);
      if (rows.length !== 1 || all) { localS.auditConfirm?.reset(); watch.detach(); }
      if (!rows.length) {
        localS.d = null;
        el.replaceChildren(healsS.ctx.state('empty', 'No commit patterns to show', 'Conveyor has not read Self-heals data for a project yet.'));
        return;
      }
      if (rows.length > 1 || all) {
        localS.d = null;
        el.replaceChildren(healsS.ctx.state('empty', 'Show one project to scan commit patterns', audit.ONE));
        return;
      }
      const nextD = snapshotDataOf(rows[0]);
      const nextRun = nextD.testActions.actions[0] || null;
      const prev = localS.d?.tests.patternScan;
      if (localS.d?.repo === nextD.repo && window.DASH_APP.use('heals-coverage').stale(
        prev.running || prev.status, nextRun || nextD.tests.patternScan.status)) return;
      const nextSnap = nextRun !== localS.lastRun;
      if (localS.d && localS.d.repo !== nextD.repo) {
        localS.auditConfirm?.reset();
        localS.texts.clear();
        reading.clear();
        following.clear();
        localS.stopping.clear();
      }
      localS.d = nextD;
      published = nextD.tests.patternScan;
      if (nextSnap) {
        localS.lastRun = nextRun;
        const curActions = actions();
        curActions.forEach((a) => {
          if (typeof a.text === 'string') {
            localS.texts.set(a.id, a.textCut === true ? ui.merge(localS.texts.get(a.id) || '', a.text) : a.text);
          } else if (following.has(a.id) && following.get(a.id) !== a) {
            reading.delete(a.id);
            if (!live(a) || !a.hasText) localS.texts.delete(a.id);
            if (live(a)) following.set(a.id, a);
            else following.delete(a.id);
            if (a.hasText) localS.output(a.id);
          }
        });
        localS.stopping.forEach((id) => {
          if (!curActions.some((a) => a.id === id && live(a))) localS.stopping.delete(id);
        });
      }
      drawNow();
    }

    // An update to Tests alone does not redraw Self-heals.
    function checkFailure() {
      const repo = localS.d.repo;
      if (localS.scanError(repo, localS.psSent.get(repo)?.runId)) drawNow();
    }

    return { draw, checkFailure, progress: watch, suspend: watch.suspend };
  });
})();
