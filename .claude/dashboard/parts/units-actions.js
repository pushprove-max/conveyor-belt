// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const { h, part, line, band, label, title, dim, ageSpan } = window.UNITS;
  const { text, needActions } = window.DASH_APP;
  const defs = new Map();
  const notice = document.querySelector('#notice');
  const pause = document.querySelector('#pause'), push = document.querySelector('#dock [data-act="push-now"]');
  const merge = document.querySelector('#dock [data-act="merge-pr"]');
  let view, busy, armed, timer, hide, drawer, redraw, dockDirty = false, noticeSeq = 0, noticeOwner = 0, noticeClose = null;
  function dismissNotice(keepOwner = 0) {
    if (keepOwner && noticeOwner === keepOwner) return;
    const close = noticeClose;
    noticeOwner = 0;
    noticeClose = null;
    close?.();
  }
  function clearNotice(owner, dismiss = true) {
    if (owner && noticeOwner !== owner) return;
    const close = dismiss ? noticeClose : null;
    noticeOwner = 0;
    noticeClose = null;
    window.clearTimeout(hide);
    notice.hidden = true;
    close?.();
  }
  function pulseToast(opts) {
    if (!opts) return null;
    const owner = opts.el && opts.el._pulseOwner ? opts.el._pulseOwner : ++noticeSeq;
    // Do not let an off-tab failure sync overwrite an active result, Undo, prompt, or running notice.
    if ((opts.tone === 'bad' || opts.tone === 'warn') && !notice.hidden && noticeOwner !== owner) {
      opts.onClose?.();
      return null;
    }
    const onClose = typeof opts.onClose === 'function' ? opts.onClose : null;
    if (opts.tone === 'run') {
      show(opts.title || 'Working', owner);
      noticeOwner = owner;
      noticeClose = onClose;
    } else if (opts.tone === 'ok') {
      show(opts.detail || opts.title || 'Done', owner);
      noticeOwner = owner;
      noticeClose = onClose;
      if (opts.action && typeof opts.action.run === 'function') {
        const button = h('button', '', opts.action.label || 'Undo');
        button.onclick = () => { button.disabled = true; opts.action.run(); };
        notice.append(button);
      }
      window.clearTimeout(hide);
      hide = window.setTimeout(() => clearNotice(owner, true), 10000);
    } else {
      show(opts.detail || opts.title || 'Check the Board before you try again.', owner);
      noticeOwner = owner;
      noticeClose = onClose;
      window.clearTimeout(hide);
      hide = window.setTimeout(() => clearNotice(owner, true), 10000);
    }
    return {
      _pulseOwner: owner,
      get isConnected() { return noticeOwner === owner && !notice.hidden; },
      remove() { clearNotice(owner, false); },
    };
  }
  window.ACT_FEEDBACK?.setToastHandler?.(pulseToast);
  function dockSpecs() {
    if (!view) return [];
    const list = [[pause, view.repo, view.action, view.action, [], undefined, undefined, 'dock']];
    if (view.multi) return list;
    list.push([push, view.repo, 'push-now', 'Push now', [], null, view.pending, 'dock']);
    if (view.mergePr) list.push([merge, view.repo, 'merge-pr', 'Merge PR', [String(view.mergePr)], undefined, undefined, 'dock']);
    return list;
  }
  function refresh() {
    const af = window.ACT_FEEDBACK;
    if (dockDirty && view) {
      let still = false;
      for (const [el, ...args] of dockSpecs()) {
        if (af?.isActive(el.dataset.focus)) { still = true; continue; }
        bind(el, ...args);
      }
      dockDirty = still;
    }
    if (!af?.isActive(pause.dataset.focus)) pause.textContent = view?.action === 'resume' ? '▶ Resume' : '⏸ Pause';
    pause.disabled = busy || !defs.has(view?.action);
    pause.title = view?.multi ? view.repo : '';
    push.hidden = !view || view.multi || !defs.has('push-now');
    push.disabled = push.hidden || busy || !view.canPush;
    const confirm = armed && armed.token === push.dataset.token;
    push.classList.toggle('armed', confirm);
    if (!af?.isActive(push.dataset.focus)) push.textContent = confirm ? 'Confirm push' : '↑ Push (' + (view?.pending ?? '—') + ')';
    refreshMerge();
    for (const b of document.querySelectorAll('main .cbtn')) {
      b.disabled = busy || !defs.has(b.dataset.act);
      const armedHere = armed?.token === b.dataset.token;
      b.classList.toggle('armed', armedHere);
      if (b.dataset.caption && !af?.isActive(b.dataset.focus)) {
        b.textContent = armedHere ? b.dataset.confirm : b.dataset.caption;
      }
    }
    af?.sync(document);
  }
  function ciInfoOf(v) {
    return globalThis.DASH_GITHUB_RUNS?.pushInline?.(v?.remoteCi, undefined, v?.repoUrl) || null;
  }
  function ciWarnOf(v) {
    return ciInfoOf(v)?.warning || null;
  }
  function refreshMerge() {
    const af = window.ACT_FEEDBACK;
    merge.hidden = !view?.mergePr || view.multi || !defs.has('merge-pr');
    merge.disabled = merge.hidden || busy;
    const confirm = !merge.hidden && armed?.token === merge.dataset.token;
    merge.classList.toggle('armed', confirm);
    if (!merge.hidden) {
      if (!af?.isActive(merge.dataset.focus)) merge.textContent = confirm ? 'Confirm merge' : 'Merge PR #' + view.mergePr;
      const w = ciWarnOf(view);
      merge.title = w ? window.DASH_REMOTE_CI.ciWarningText(w) : '';
    } else merge.title = '';
  }
  function disarm() {
    window.clearTimeout(timer);
    armed = null;
    refresh();
  }
  function show(message, keepOwner = 0) {
    dismissNotice(keepOwner);
    window.clearTimeout(hide);
    notice.hidden = false;
    notice.replaceChildren(part('', message));
  }
  async function send(repo, id, args, undo, opts = {}) {
    if (busy) return;
    busy = true;
    disarm();
    clearNotice();
    const af = window.ACT_FEEDBACK;
    const machine = id.startsWith('machine-');
    const action = machine ? id.slice(8) : id;
    const [running, done] = af?.verbs?.(opts.id || id, args) || ['Working', 'Done'];
    const focus = opts.focus || `unit:${repo}:${id}:${JSON.stringify(args)}`;
    const btn = opts.btn || null;
    const handle = af?.start({
      key: focus,
      focus,
      btn,
      page: 'Pulse',
      running,
      done,
      onDraw: refresh,
      onRetry: () => send(repo, id, args, undo, { ...opts, btn: null }),
    });
    const body = machine ? { action } : { repo, action, args };
    const current = view.repo;
    try {
      const result = await window.DASH_APP.post(machine ? '/machine' : '/control', body);
      if (!result.ok) throw new Error(await result.text());
      if (action === 'ask-push') {
        needActions.sentPush(repo, args[0]);
        redraw();
      }
      if (current !== view?.repo) {
        af?.clear(focus);
        return;
      }
      const msg = (machine ? 'Every project' : repo) + ' · ' + action + ' accepted';
      const doneAction = undo ? { label: 'Undo', run: () => { af?.clear(focus); send(repo, undo, args, null, { id: undo }); } } : null;
      if (handle) handle.ok({ doneText: done, detail: msg, doneAction, toastDuration: 10000, showToast: true });
      else {
        show(msg);
        if (doneAction) {
          const button = h('button', '', 'Undo');
          button.onclick = () => doneAction.run();
          notice.append(button);
        }
        hide = window.setTimeout(() => { notice.hidden = true; }, 10000);
      }
    } catch (err) {
      if (current !== view?.repo) {
        af?.clear(focus);
        return;
      }
      const reason = err.message || 'Check the Board before you try again.';
      if (handle) handle.fail({ reason });
      else {
        show(reason);
        hide = window.setTimeout(() => { notice.hidden = true; }, 10000);
      }
    } finally {
      busy = false;
      refresh();
    }
  }
  function bind(button, repo, id, caption, args = [], key, context, place = 'actions') {
    const def = defs.get(id);
    const af = window.ACT_FEEDBACK;
    const prevFocus = button.dataset.focus;
    const token = JSON.stringify([repo, id, args, caption, context]);
    const focus = `unit:${place}:${token}`;
    if (prevFocus && prevFocus !== focus) {
      const prevState = af?.stateOf(prevFocus);
      if (prevState && prevState.phase !== 'ok') { dockDirty = true; return button; }
      af?.clear(prevFocus);
    }
    button.dataset.act = id;
    button.dataset.token = token;
    button.dataset.focus = focus;
    button.disabled = busy || !def;
    if (key) {
      button.dataset.key = key;
      button.append(' ', dim(key));
    }
    button.onclick = () => {
      if (!def || busy || !button.isConnected) return;
      if (def.presses === 2 && (armed?.token !== token || Date.now() >= armed.until)) {
        const armMs = window.DASH_SHARED.ARM_MS;
        disarm();
        armed = { token, until: Date.now() + armMs };
        const w = id === 'merge-pr' ? ciWarnOf(view.groups.find(g => g.repo === repo)?.dock) : null;
        const effect = id === 'merge-pr' && w ? ` · ${w.chip} · ${w.note}`
          : id === 'retry-land' ? ' · Open findings become released follow-ups' : id === 'push-anyway' ? ' · ' + context : '';
        const target = id === 'push-anyway' || place === 'board' ? caption : [caption, ...args].join(' ');
        show(`Press again within ${armMs / 1000} seconds · ${repo} · ${target}${effect}`);
        timer = window.setTimeout(() => { clearNotice(); disarm(); }, armMs);
        refresh();
        return;
      }
      const posts = {
        'full-test-push': ['full-test', ['push']], 'retry-fresh': ['retry', [...args, '--fresh']],
        'retry-land': ['retry', [...args, '--land']],
        fix: ['retry', args], 'release-skip': ['release-run', ['skip', ...args]],
      };
      const [action, values] = posts[id] || [id, args];
      const stopped = id === 'resume' && view.groups.find(g => g.repo === repo)?.mode === 'stop';
      send(repo, action, values, stopped ? null : def.undo, { id, btn: button, focus });
    };
    return button;
  }
  async function load(update, redraw) {
    try {
      const response = await window.fetch('/actions.json');
      if (!response.ok) throw new Error();
      for (const def of await response.json()) {
        if ([1, 2].includes(def.presses)) defs.set(def.id, def);
      }
    } catch {
      defs.clear();
      show('Cannot read actions.json. Reload the page to use controls.');
      return;
    }
    update(view);
    redraw();
  }
  function controls(draw) {
    redraw = draw;
    function update(next) {
      if (next?.repo !== view?.repo) {
        clearNotice();
        disarm();
        drawer?.remove();
        drawer = null;
        if (view) {
          const af = window.ACT_FEEDBACK;
          for (const el of [pause, push, merge]) {
            if (el?.dataset?.focus) af?.clear(el.dataset.focus);
          }
          dockDirty = false;
        }
      }
      view = next;
      for (const [el, ...args] of dockSpecs()) bind(el, ...args);
      refresh();
    }
    function drawn() {
      if (armed && ![...document.querySelectorAll('[data-token]')].some(b => b.dataset.token === armed.token && !b.disabled)) {
        clearNotice();
        disarm();
      }
      refresh();
      window.ACT_FEEDBACK?.refreshToasts?.();
    }
    function key(k, tab) {
      if (drawer) {
        if (k === 'Escape') drawer.querySelector('button').click();
        return true;
      }
      if (k === 'u' && !notice.hidden) notice.querySelector('button')?.click();
      const scope = tab === 'actions' ? document.querySelector('main') : tab === 'needs'
        ? document.activeElement.closest('[data-need-card]') : null;
      if (/^[a-z]$/.test(k)) scope?.querySelector('[data-key="' + k + '"]')?.click();
      return false;
    }
    if (window.fetch) load(update, redraw);
    return { update, drawn, key };
  }
  const buttons = (...children) => line('inline controls', ...children);
  function pushButtons(out, repo, dock) {
    const row = buttons();
    function add(id, caption, confirm, args, context) {
      const b = button(repo, id, caption, args, null, context, 'board');
      b.dataset.caption = caption;
      b.dataset.confirm = confirm;
      row.append(b);
      return b;
    }
    if (dock.canPush && defs.has('push-now')) {
      add('push-now', 'Push now (' + dock.pending + ')', 'Confirm push', [], dock.pending);
    }
    if (dock.mergePr && defs.has('merge-pr')) {
      const b = add('merge-pr', 'Merge PR #' + dock.mergePr, 'Confirm merge', [String(dock.mergePr)]);
      const w = ciWarnOf(dock);
      if (w) b.title = window.DASH_REMOTE_CI.ciWarningText(w);
    }
    if (row.childElementCount) out.append(row);
  }
  function button(repo, id, caption, args, key, context, place = 'actions') {
    const tone = ['stop', 'decline', 'close'].includes(id) ? 'bad' : ['resume', 'approve'].includes(id) ? 'ok' : '';
    return bind(h('button', 'cbtn ' + tone, caption), repo, id, caption, args, key, context, place);
  }
  function cardButtons(c, keys) {
    const row = buttons(), place = keys ? 'needs' : 'actions';
    if (!c.actionable) return row;
    if (c.push) {
      for (const [id, name, key, args, ask] of needActions.pushActions(c)) {
        if (defs.has(id)) row.append(button(c.repo, id, name, args, keys && key, ask, place));
      }
      return row;
    }
    const target = needActions.target(c);
    const add = (id, name, key, more = []) => row.append(button(c.repo, id, name, [target, ...more], keys && key, [c.card, c.patch], place));
    if (c.waiting) {
      add('approve', 'Approve', 'a');
      add('decline', 'Decline', 'd');
    } else {
      add('retry', 'Retry', 'r');
      if (c.canLand === true) add('retry-land', 'Land it', 'l');
      if (needActions.hasFresh(c)) add('retry-fresh', 'Retry fresh');
      const fix = needActions.fixOf(c);
      if (fix) add('fix', 'Fix', 'f', fix[1]);
      if (c.issue > 0) add('unblock', 'Hold', 'h');
      add('close', 'Close', 'c');
    }
    return row;
  }
  function actions(out, v) {
    const { repo, machineState } = v;
    out.append(band('Controls', '1-click Undo · 2-click guard'));
    for (const g of v.groups) {
      const row = buttons();
      const add = (id, name) => row.append(button(g.repo, id, name, [], g.repo === repo && defs.get(id)?.key));
      if (g.mode === 'run') add('pause', 'Pause after current');
      if (['pause', 'stop'].includes(g.mode)) add('resume', 'Resume');
      if (['run', 'pause'].includes(g.mode)) add('stop', 'Stop now: requeue ' + g.requeue);
      const running = g.mode === 'run';
      out.append(line('stack', buttons(part('grow', g.repo), part('tag ' + (running ? 'ok' : 'warn'),
        running ? 'running' : g.mode === 'pause' ? 'paused' : g.mode === 'stop' ? 'stopped' : 'Unknown')), row));
    }
    const act = (id, name, args, context) => button(repo, id, name, args, defs.get(id)?.key, context);
    if (machineState && machineState !== 'not read') out.append(line('stack', buttons(part('grow', 'Every project'), machineState === 'paused'
      ? act('machine-resume', 'Resume all') : act('machine-pause', 'Pause all projects'))));
    pushTests(out, v, act);
    for (const g of v.groups) {
      if (g.repo === repo) continue;
      pushTests(out, { repo: g.repo, ...g.dock }, (id, name, args, context) =>
        button(g.repo, id, name, args, null, context));
    }
    const runsApi = globalThis.DASH_GITHUB_RUNS;
    if (runsApi && Array.isArray(v.githubRuns)) {
      const nowMs = Date.now();
      const activeRuns = runsApi.bandItems(runsApi.collect({ projects: v.githubRuns }, nowMs), nowMs);
      if (activeRuns.length) {
        const ghBand = band('GitHub Actions', activeRuns.length + ' active');
        ghBand.dataset.ghBand = '1';
        out.append(ghBand);
        for (const x of activeRuns) {
          const textLine = x.label || x.inline?.warningText || [x.workflow || x.kind, x.state, x.sha].filter(Boolean).join(' · ');
          const rowEl = line('inline compact', dim(v.groups.length > 1 ? x.repo : ''), part('grow', textLine));
          if (x.url) {
            const link = h('a', 'ci-link', 'Open on GitHub');
            link.href = x.url;
            link.target = '_blank';
            link.rel = 'noopener';
            rowEl.append(link);
          }
          const stack = line('stack', rowEl);
          stack.dataset.ghRow = '1';
          const exp = runsApi.expiresAtMs?.(x);
          if (Number.isFinite(exp)) stack.dataset.ghExpiresAt = String(exp);
          out.append(stack);
        }
      }
    }
    out.append(band('Needs you', v.needs.length + ' open'));
    for (const c of v.needs) out.append(line('stack accent-' + c.tone,
      line('inline compact', dim(v.groups.length > 1 ? c.repo : ''), label(c), title(c)), cardButtons(c, false)));
  }
  function boardLink(link) {
    if (window.self !== window.top) {
      link.target = '_blank';
      link.rel = 'noopener';
    }
    return link;
  }
  function pushTests(out, v, act) {
    const { repo, board, release } = v;
    const full = board?.fullTest, suite = full?.command === true && !full.running;
    const canPush = v.canPush && defs.has('push-now');
    const canMerge = v.mergePr && defs.has('merge-pr');
    const anyway = v.anyway && defs.has('push-anyway');
    const ci = ciInfoOf(v);
    const directWarn = !canMerge && ci?.inBand ? ci.warning : null;
    if (canPush || canMerge || anyway || directWarn) {
      out.append(band((board ? 'Push & tests · ' : 'Push · ') + repo));
      if (canPush || canMerge || anyway || v.pending > 0) {
        const pushes = buttons(part('muted grow', (v.pending ?? '—') + ' landed, not pushed'));
        if (canPush && suite) pushes.append(act('full-test-push', 'Push landed', [], v.pending));
        if (canPush) pushes.append(act('push-now', 'Push now', [], v.pending));
        if (anyway) pushes.append(act('push-anyway', 'Push anyway', [v.anyway.at], v.anyway.ask));
        out.append(line('stack', pushes));
      }
    } else if (suite) out.append(band('Tests · ' + repo));
    if (suite) {
      let result;
      if (v.suiteEnded) {
        result = h('span', 'muted');
        result.append(v.suiteState + ' ', ageSpan('', v.suiteEnded, { suffix: ' ago' }));
      } else result = dim(v.suiteResult);
      out.append(line('stack', line('inline controls spread', act('full-test', 'Run full test suite'), result)));
    }
    if (canMerge) {
      const mergeBtn = act('merge-pr', 'Merge the pull request', [String(v.mergePr)]);
      const w = ci?.warning || null;
      if (w) {
        const box = line('ci-merge-warn');
        box.dataset.ci = w.state;
        const detail = h('span', 'ci-merge-detail');
        window.DASH_REMOTE_CI.fillCiWarningDetail(detail, h, w, (el, s) => text.fill(el, s, v.repoUrl || null));
        const actions = line('ci-merge-actions');
        if (w.url && w.linkLabel) {
          const link = h('a', 'ci-link', w.linkLabel);
          link.href = w.url;
          link.target = '_blank';
          link.rel = 'noopener';
          actions.append(link);
        }
        actions.append(mergeBtn);
        box.append(h('span', 'chip chip-' + w.tone, w.chip), detail, actions);
        out.append(line('stack', box));
      } else out.append(line('stack', mergeBtn));
    } else if (directWarn) {
      const box = line('ci-merge-warn');
      box.dataset.ci = directWarn.state;
      const detail = h('span', 'ci-merge-detail');
      window.DASH_REMOTE_CI.fillCiWarningDetail(detail, h, directWarn, (el, s) => text.fill(el, s, v.repoUrl || null));
      const actions = line('ci-merge-actions');
      if (directWarn.url && directWarn.linkLabel) {
        const link = h('a', 'ci-link', directWarn.linkLabel);
        link.href = directWarn.url;
        link.target = '_blank';
        link.rel = 'noopener';
        actions.append(link);
      }
      box.append(h('span', 'chip chip-' + directWarn.tone, directWarn.chip), detail, ...(actions.childElementCount ? [actions] : []));
      out.append(line('stack', box));
    }
    if (!board) return;
    const { VERSION, notAbove, skipOf } = window.DASH_RELEASE_SKIP;
    const skip = skipOf(board.releaseRun, '', release?.tag);
    if (skip && !skip.why) out.append(line('stack', act('release-skip', 'Release without tests', [skip.version])));
    const notes = release?.drafts?.filter(v => VERSION.test(v) && !notAbove(v, release.tag))
      .reduce((a, v) => a && notAbove(v, 'v' + a) ? a : v, '');
    if (notes) {
      const link = boardLink(h('a', '', 'Edit on Board ↗'));
      link.href = '/index.html?' + new URLSearchParams({ notesOf: repo, notes }) + '#release-notes';
      out.append(line('row', part('grow', 'Release notes ' + notes), link));
    }
  }
  function evidence(c) {
    const tags = new Map();
    const add = (kind, at, output, review) => {
      if (typeof at !== 'string' || !at) return;
      tags.set(kind + ':' + at, { kind, at, output, review });
    };
    for (const path of c.files?.paths || []) add('changed', path);
    const places = (kind, output, review) => {
      if (typeof output === 'string') text.barePaths(output, at => add(kind, at, output, review), () => {});
    };
    places('test', c.tail);
    if (c.tail && c.card) add('log', c.card + (/test/i.test(c.tail + c.reason) ? '.test' : ''), c.tail);
    const records = c.track?.records || [];
    const isReview = r => /^review \d+\b/i.test(r.name);
    for (const record of records) {
      const test = /test/i.test(record.name);
      places(test ? 'test' : 'finding', record.output, isReview(record) ? record.at : undefined);
      if (test && record.output) add('log', c.card + '.test', record.output);
    }
    places('finding', c.reason, c.reviews?.at(-1)?.time ?? records.filter(isReview).at(-1)?.at);
    return [...tags.values()];
  }
  function openDrawer(source, name) {
    drawer?.remove();
    drawer = h('dialog', 'unit-drawer');
    const close = h('button', '', 'Close'), body = line('drawer-body');
    drawer.append(buttons(part('grow mono', name), close), body);
    drawer.setAttribute('aria-label', name);
    document.body.append(drawer);
    close.onclick = () => {
      drawer.remove();
      drawer = null;
      window.DASH_FOCUS.focusQuiet(source);
    };
    drawer.oncancel = close.onclick;
    if (drawer.showModal) drawer.showModal();
    else drawer.open = true;
    window.DASH_FOCUS.focusInto(close);
    return body;
  }
  function pathTools(c, path, at) {
    const copy = h('button', '', 'Copy Path');
    copy.onclick = async () => {
      try { await navigator.clipboard.writeText(path); copy.textContent = 'Copied'; }
      catch { copy.textContent = 'Select the path to copy it'; }
    };
    const tools = buttons(part('mono grow', at), copy);
    const { fileUrl, lineUrl } = text;
    const href = lineUrl(c.repoUrl, at, new Set([path]))?.url || fileUrl(c.repoUrl, path);
    if (href) {
      const a = h('a', '', 'GitHub ↗');
      a.href = href;
      a.target = '_blank';
      tools.append(a);
    }
    return tools;
  }
  function previewNodes(raw, lines, failures) {
    const out = [];
    if (raw) out.push(h('span', 'mono', raw));
    if (lines.length) {
      if (out.length) out.push('\n');
      out.push(part('mono', lines.join('\n')));
    }
    if (failures.length) {
      if (out.length) out.push('\n');
      out.push(part('mono', 'The Board could not read the lines. ' + failures.join(' ')));
    }
    return out.length ? out : [part('mono', 'No saved lines for this file.')];
  }
  async function preview(source, c, { kind, at, output, review }) {
    const body = openDrawer(source, source.textContent);
    const path = at.split(':')[0];
    const result = line('why-block', dim('Loading…'));
    if (kind !== 'log') body.append(pathTools(c, path, at));
    body.append(result);
    const read = async (route, params) => {
      const r = await window.fetch('/' + route + '?' + new URLSearchParams({ repo: c.repo, ...params }));
      if (!r.ok) {
        const reason = await window.DASH_APP.textOrStatus(r);
        throw new Error(reason.trim() || `the server answered ${r.status}`);
      }
      return r.json();
    };
    const card = c.card;
    const tests = evidence(c).filter(t => t.kind === 'test').map(t => t.at.split(':')[0]);
    const debug = view.groups.find(g => g.repo === c.repo)?.debug.find(a => tests.includes(a.file));
    const lines = [], failures = [];
    const route = kind === 'log' && debug ? 'debug' : 'excerpts';
    let raw = kind === 'log' ? output : '';
    try {
      const data = await read(route, route === 'debug' ? { round: debug.round } : { card });
      if (route === 'debug') {
        for (const d of data.debuggers) if (d.text) lines.push('Debug ' + debug.round, d.text);
      } else {
        for (const x of text.excerptsAt(data.excerpts, at, review)) {
          x.lines.forEach((s, i) => lines.push(((x.from ?? 1) + i) + ' ' + s));
        }
      }
    } catch (e) { failures.push('/' + route + ': ' + (e?.message || e)); }
    if (!raw && !lines.length) {
      if (output) {
        if (kind === 'test') raw = output;
        else lines.push(output);
      } else {
        try {
          const data = await read('donewhen', { card });
          lines.push(...data.items.flatMap(x => [x.text, x.builder, x.reviewer]).filter(s => s?.includes(path)));
        } catch (e) { failures.push('/donewhen: ' + (e?.message || e)); }
      }
    }
    result.replaceChildren(...previewNodes(raw, lines, failures));
  }
  function cardBody(box, c) {
    if (c.push) {
      for (const [file, failure] of needActions.pushFailures(c)) box.append(line('inline', text.named('test', file), text.fill(h('span'), failure, text.repoOf(c))));
      const n = c.unpushed.length;
      box.append(dim(n === 1 ? '1 landing waits' : n + ' landings wait'));
    }
    if (Array.isArray(c.reviews) && c.reviews.length) box.append(buttons(...c.reviews.map(r => part('tag subdued mono', 'R' + r.round + ' ' + r.verdict))));
    const tags = buttons();
    for (const tag of evidence(c)) {
      const link = h('a', 'tag info mono', c.push && tag.kind === 'log' ? 'Open the log' : tag.kind + ': ' + tag.at.split('/').pop());
      link.href = '#';
      link.onclick = event => { event.preventDefault(); preview(link, c, tag); };
      tags.append(link);
    }
    if (tags.childElementCount) box.append(tags);
    const { shotsOf, pairShots } = window.DASH_APP.use('needs-shots', {});
    const { list, base } = shotsOf(c);
    for (const group of pairShots(list)) {
      const shots = line('shots');
      for (const [name, shot] of group.pair ? [['Before', group.before], ['After', group.after]] : [['After', group.shot]]) {
        const img = h('img'), link = h('button', 'shot');
        const src = '/shot?' + new URLSearchParams({ repo: c.repo, card: c.card, file: shot.file });
        img.loading = 'lazy';
        img.decoding = 'async';
        img.src = src;
        img.alt = shot.caption;
        link.append(buttons(part('grow', name), dim(name === 'Before' ? base?.slice(0, 7) : 'change')), img);
        link.onclick = () => {
          const full = h('img');
          full.src = src;
          full.alt = shot.caption;
          openDrawer(link, name).append(full);
        };
        shots.append(link);
      }
      box.append(shots);
    }
    box.append(cardButtons(c, true));
  }
  function tickGithubRuns(root, nowMs = Date.now()) {
    if (!root || typeof root.querySelectorAll !== 'function') return;
    let removed = false;
    for (const row of root.querySelectorAll('[data-gh-row][data-gh-expires-at]')) {
      const exp = Number(row.dataset.ghExpiresAt);
      if (Number.isFinite(exp) && nowMs >= exp) {
        row.remove();
        removed = true;
      }
    }
    if (!removed) return;
    const bandEl = root.querySelector('[data-gh-band]');
    const left = root.querySelectorAll('[data-gh-row]').length;
    if (!bandEl) return;
    if (left === 0) bandEl.remove();
    else {
      const meta = bandEl.querySelector('.muted');
      if (meta) meta.textContent = left + ' active';
    }
  }
  Object.assign(window.UNITS, { actions, boardLink, controls, cardBody, cardButtons, pushButtons, tickGithubRuns });
})();
