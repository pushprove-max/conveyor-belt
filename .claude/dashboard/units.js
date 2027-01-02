// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const $ = (selector) => document.querySelector(selector);
  const project = new URLSearchParams(window.location.search).get('project');
  const base = window.location.pathname === '/pulse/' ? '/' : '';
  const fullBoard = $('a');
  fullBoard.href = base + 'index.html';
  window.UNITS.boardLink(fullBoard);
  const key = 'conveyor-board-layout-2';
  const root = document.documentElement;
  function stored() {
    try { return JSON.parse(window.localStorage.getItem(key)) || {}; } catch { return {}; }
  }
  function applyTheme() {
    const theme = stored().theme ?? 'system';
    root.dataset.theme = theme === 'light' || (theme === 'system' && !window.matchMedia?.('(prefers-color-scheme: dark)').matches) ? 'light' : 'dark';
  }
  applyTheme();
  $('#btn-theme').onclick = () => {
    root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
    try { window.localStorage.setItem(key, JSON.stringify({ ...stored(), theme: root.dataset.theme })); }
    catch { /* Private storage can be unavailable. */ }
  };
  window.addEventListener('storage', (event) => {
    if (event.key !== key && event.key !== null) return;
    try {
      if (event.storageArea && event.storageArea !== window.localStorage) return;
    } catch { return; }
    applyTheme();
  });

  const tabs = [...document.querySelectorAll('.tab')];
  const body = $('main'), scroll = {};
  let tab = 'board', view, renderedGhKey = '';
  function ghBandKey(v) {
    return Array.isArray(v?.githubActions)
      ? v.githubActions.map(item => item.dedupKey).join('\n')
      : '';
  }
  function drawBody() {
    renderedGhKey = ghBandKey(view);
    if (!view) {
      machine.textContent = 'No machine data';
      machine.title = '';
      body.replaceChildren(machine, 'No Board data for this project.');
    } else window.UNITS.draw(body, machine, view, tab, select);
  }
  function select(next, section) {
    const flushed = dirty !== NONE;
    const flushNow = flushed ? Date.now() : undefined;
    if (flushed) {
      cancelFrame();
      dirty = NONE;
      view = panels ? window.UNITS.read(panels, project, partFailed, flushNow) : null;
      controls.update(view);
      header();
    }
    const focused = document.activeElement.closest('[data-need-card]')?.dataset.needCard;
    scroll[tab] = body.scrollTop;
    tab = next;
    for (const button of tabs) {
      const active = button.dataset.tab === tab;
      button.classList.toggle('active', active);
      button.setAttribute('aria-current', String(active));
    }
    drawBody();
    controls.drawn();
    if (focused) window.DASH_FOCUS.focusQuiet([...body.querySelectorAll('[data-need-card]')].find(el => el.dataset.needCard === focused));
    body.scrollTop = scroll[tab] || 0;
    if (section) $('#' + section)?.scrollIntoView?.({ block: 'start' });
    if (flushed) age(true, flushNow);
  }
  for (const button of tabs) button.onclick = () => select(button.dataset.tab);
  const kpis = [...document.querySelectorAll('.kpi')];
  for (const button of kpis) button.onclick = () => {
    const key = button.dataset.kpi;
    if (key === 'push' || key === 'board') select('board', key === 'push' ? 'push' : 'pick');
    else select(key);
  };
  const machine = $('#machine'), details = $('#dock-details');
  details.onclick = () => {
    machine.hidden = !machine.hidden;
    details.setAttribute('aria-expanded', String(!machine.hidden));
    details.textContent = machine.hidden ? '▸ Machine' : '▾ Machine';
    if (!machine.hidden) machine.scrollIntoView?.({ block: 'nearest' });
  };
  document.addEventListener('keydown', (event) => {
    if (event.ctrlKey || event.altKey || event.metaKey || event.repeat || event.defaultPrevented) return;
    if (controls.key(event.key, tab)) return;
    if (event.key === 'm') details.click();
    if (/^[1-5]$/.test(event.key)) {
      const target = tabs[Number(event.key) - 1];
      target.click();
      target.scrollIntoView?.({ block: 'nearest', inline: 'nearest' });
    }
  });

  const NONE = 0, CHROME = 1, BODY = 2, INIT_FALLBACK_MS = 5000;
  let dirty = NONE, frameId = null, feedSeq = 0, initTimer = null, missedPoll = false, unreachable = false;
  const controls = window.UNITS.controls(() => schedule(BODY));
  const PULSE_PARTS = [['board', 'board'], ['tests', 'tests']];
  const own = (o, k) => Boolean(o && typeof o === 'object' && Object.prototype.hasOwnProperty.call(o, k));
  const revOk = (v) => Number.isInteger(v) && v >= 1;
  const revMap = (o) => new Map(o && typeof o === 'object' && !Array.isArray(o) ? Object.entries(o).filter(([, v]) => revOk(v)) : []);
  let panels, updated, live = false, revsRun = null, panelRevs = new Map(), scopeRevs = new Map();
  const partOut = new Map(), partStale = new Set(), partFailed = new Map();

  function hasExpiredGithubRun(nowMs = Date.now()) {
    const expFn = globalThis.DASH_GITHUB_RUNS?.expiresAtMs;
    if (typeof expFn !== 'function' || !Array.isArray(view?.githubActions)) return false;
    return view.githubActions.some(item => {
      const exp = expFn(item);
      return Number.isFinite(exp) && nowMs >= exp;
    });
  }
  function hasExpiredSuite(nowMs = Date.now()) {
    if (!Array.isArray(view?.suites)) return false;
    return view.suites.some(item => Number.isFinite(item?.expiresAtMs) && nowMs >= item.expiresAtMs);
  }
  function age(skipExpiry = false, nowMs = Date.now()) {
    if (document.hidden) return;
    if (!skipExpiry && (hasExpiredGithubRun(nowMs) || hasExpiredSuite(nowMs))) {
      redraw(nowMs);
      return;
    }
    const seconds = Math.max(0, Math.floor((nowMs - updated) / 1000));
    const ageText = Number.isFinite(seconds) ? seconds + 's' : '—';
    const ageEl = $('#sse-age');
    if (ageEl.textContent !== ageText) ageEl.textContent = ageText;
    const dot = $('.pulse-dot');
    dot.classList.toggle('idle', !live);
    const dotTitle = live ? 'WebSocket live' : 'Reading data.js';
    if (dot.title !== dotTitle) dot.title = dotTitle;
    const src = $('#source'), srcText = unreachable ? 'Cannot reach the build machine' : live ? 'Live' : 'File';
    if (src.textContent !== srcText) src.textContent = srcText;
    window.UNITS.tickTimes?.(body);
    window.UNITS.tickPush(body, unreachable);
    window.UNITS.tickGithubRuns?.(body, nowMs);
    window.UNITS.tickSuites?.(body, nowMs);
  }
  function redraw(nowMs = Date.now()) {
    view = panels ? window.UNITS.read(panels, project, partFailed, nowMs) : null;
    controls.update(view);
    header();
    select(tab);
    age(true, nowMs);
  }
  function cancelFrame() {
    if (frameId === null) return;
    window.cancelAnimationFrame?.(frameId);
    frameId = null;
  }
  function flush() {
    frameId = null;
    if (document.hidden) return;
    const mode = dirty;
    dirty = NONE;
    if (mode === NONE) return;
    const nowMs = Date.now();
    if (mode === BODY) {
      redraw(nowMs);
      return;
    }
    const hadView = Boolean(view);
    view = panels ? window.UNITS.read(panels, project, partFailed, nowMs) : null;
    if (!view || !hadView || ghBandKey(view) !== renderedGhKey) {
      controls.update(view);
      header();
      select(tab);
      age(true, nowMs);
      return;
    }
    controls.update(view);
    controls.drawn();
    header();
    window.UNITS.machine(machine, view);
    age(true, nowMs);
  }
  function schedule(level) {
    if (level > dirty) dirty = level;
    if (document.hidden) return;
    if (typeof window.requestAnimationFrame !== 'function') {
      flush();
      return;
    }
    if (frameId !== null) return;
    frameId = window.requestAnimationFrame(flush);
  }
  function sameScope(id, repo, wasRev, wasScopes, sameRun) {
    if (!sameRun) return false;
    const curScopes = scopeRevs.get(id);
    if (curScopes?.size && wasScopes?.size) return wasScopes.get(repo) === curScopes.get(repo);
    const curSub = curScopes?.get(repo), wasSub = wasScopes?.get(repo);
    if (curSub) return wasSub === curSub;
    const curRev = panelRevs.get(id);
    return Boolean(curRev && wasRev === curRev);
  }
  function mergeOther(id, repo, partData) {
    const cur = panels?.[id]?.data;
    if (!cur || typeof cur !== 'object' || cur.repo === repo || !Array.isArray(cur.repos) || !cur.repos.includes(repo)) return false;
    if (!partData || typeof partData !== 'object' || partData.repo !== repo) return false;
    const copy = { ...partData };
    delete copy.repos; delete copy.others; delete copy.modelNames; delete copy.openSplits;
    const others = Object.fromEntries(Object.entries(cur.others && typeof cur.others === 'object' ? cur.others : {}).concat([[repo, copy]]));
    panels = { ...panels, [id]: { ...panels[id], data: { ...cur, others } } };
    return true;
  }
  function dropRemovedScopes(id, cur, repos) {
    let faultsChanged = false;
    for (const k of Array.from(new Set([...partStale, ...partOut.keys(), ...partFailed.keys()]))) {
      if (!k.startsWith(`${id} `)) continue;
      const r = k.slice(id.length + 1);
      if (!repos || r === cur.repo || !repos.includes(r)) {
        partStale.delete(k);
        partOut.delete(k);
        if (partFailed.delete(k)) faultsChanged = true;
      }
    }
    return faultsChanged;
  }
  function collectOthers(old) {
    const map = new Map();
    if (!old || typeof old !== 'object') return map;
    if (typeof old.repo === 'string' && old.repo) map.set(old.repo, old);
    if (old.others && typeof old.others === 'object') {
      for (const [r, v] of Object.entries(old.others)) if (v && typeof v === 'object') map.set(r, v);
    }
    return map;
  }
  function reconcile(id, wasPart, wasRev, wasScopes, sameRun) {
    const cur = panels?.[id]?.data;
    const repos = cur && typeof cur === 'object' && Array.isArray(cur.repos) ? cur.repos : null;
    let faultsChanged = dropRemovedScopes(id, cur, repos);
    if (!repos) return faultsChanged;
    const oldMap = collectOthers(wasPart?.data);
    for (const r of repos) {
      if (typeof r !== 'string' || !r || r === cur.repo) continue;
      const k = `${id} ${r}`;
      if (own(cur.others, r)) {
        partStale.delete(k);
        partOut.delete(k);
        if (partFailed.delete(k)) faultsChanged = true;
        continue;
      }
      const same = sameScope(id, r, wasRev, wasScopes, sameRun);
      const fresh = !partStale.has(k) && same;
      if (oldMap.has(r)) mergeOther(id, r, oldMap.get(r));
      if (!fresh) {
        if (oldMap.has(r)) partStale.add(k);
        else partStale.delete(k);
      }
      if (!same) {
        partOut.delete(k);
        if (partFailed.delete(k)) faultsChanged = true;
      }
    }
    return faultsChanged;
  }
  function finishPart(k, id, repo, token, got, why) {
    if (partOut.get(k) !== token) return;
    partOut.delete(k);
    if (why) {
      partFailed.set(k, { id, repo, why });
      schedule(BODY);
      return;
    }
    if (!mergeOther(id, repo, got)) return;
    partStale.delete(k);
    const cleared = partFailed.delete(k);
    schedule(cleared || window.UNITS.panelImpact(id, tab) === 'body' ? BODY : CHROME);
  }
  function hydrateParts(retryFailed = false) {
    if (project || typeof window.fetch !== 'function' || !panels) return;
    for (const [id, partTab] of PULSE_PARTS) {
      const cur = panels[id]?.data;
      if (!cur || typeof cur !== 'object' || !Array.isArray(cur.repos)) continue;
      for (const repo of cur.repos) {
        if (typeof repo !== 'string' || !repo || repo === cur.repo) continue;
        const k = `${id} ${repo}`;
        if ((own(cur.others, repo) && !partStale.has(k)) || partOut.has(k) || (!retryFailed && partFailed.has(k))) continue;
        const token = {};
        partOut.set(k, token);
        window.fetch(`/part?repo=${encodeURIComponent(repo)}&tab=${partTab}`)
          .then((r) => {
            if (r?.ok) return r.json();
            const text = typeof r?.text === 'function' ? Promise.resolve(r.text()).catch(() => '') : Promise.resolve('');
            return text.then((t) => { throw new Error(String(t || '').trim() || `The Board answered ${r?.status || 'an error'}`); });
          })
          .then((body) => {
            const parsed = window.UNITS.partReply(body, id, repo);
            finishPart(k, id, repo, token, parsed.data, parsed.error);
          }, (err) => {
            finishPart(k, id, repo, token, null, String((err && err.message) || err || 'Could not read part'));
          });
      }
    }
  }
  function parsePartRevs(raw) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return new Map();
    return new Map(Object.entries(raw).filter(([, v]) => v && typeof v === 'object' && !Array.isArray(v)).map(([k, v]) => [k, revMap(v)]));
  }
  function applySnapshot(data, wasPanels) {
    const nextRun = typeof data.revsRun === 'string' && data.revsRun ? data.revsRun : null;
    const sameRun = Boolean(revsRun && nextRun && revsRun === nextRun);
    const wasRevs = panelRevs, wasScopes = scopeRevs;
    revsRun = nextRun;
    panelRevs = revMap(data.revs);
    scopeRevs = parsePartRevs(data.partRevs);
    if (!sameRun) partOut.clear();
    panels = { ...data.panels };
    if (!project) for (const [id] of PULSE_PARTS) reconcile(id, wasPanels?.[id], wasRevs.get(id), wasScopes.get(id), sameRun);
  }
  function applyPanel(data, wasPanels) {
    const id = data.id, wasPart = wasPanels?.[id], wasRev = panelRevs.get(id), wasScopes = scopeRevs.get(id);
    if (revOk(data.rev)) panelRevs.set(id, data.rev); else panelRevs.delete(id);
    if (data.partRevs && typeof data.partRevs === 'object' && !Array.isArray(data.partRevs)) scopeRevs.set(id, revMap(data.partRevs));
    else scopeRevs.delete(id);
    panels = { ...wasPanels, [id]: data.part };
    if (!project && PULSE_PARTS.some(([p]) => p === id)) return reconcile(id, wasPart, wasRev, wasScopes, Boolean(revsRun));
    return false;
  }
  function apply(data, kind = 'file') {
    unreachable = false;
    const time = Date.parse(data.updatedAt);
    if (time < updated) return;
    if (Number.isFinite(time)) updated = time;
    if (kind === 'updated') {
      age();
      return;
    }
    const wasPanels = panels;
    if (kind === 'file') {
      revsRun = null; panelRevs.clear(); scopeRevs.clear(); partOut.clear(); partStale.clear(); partFailed.clear();
      panels = data.panels;
      schedule(BODY);
      return;
    }
    if (kind === 'snapshot') {
      applySnapshot(data, wasPanels);
      schedule(BODY);
      hydrateParts();
      return;
    }
    if (kind === 'panel') {
      if (!data.id || !data.part) {
        age();
        return;
      }
      const impact = window.UNITS.panelImpact(data.id, tab, wasPanels?.[data.id], data.part);
      if (impact === 'ignore') {
        age();
        return;
      }
      const faultsChanged = applyPanel(data, wasPanels);
      schedule(faultsChanged || impact === 'body' ? BODY : CHROME);
      hydrateParts();
    }
  }
  function header() {
    $('.host-txt').textContent = view?.host ?? '—';
    $('.top-metric').textContent = view?.metric ?? '—';
    const spendEl = $('.top-spend');
    spendEl.textContent = view?.spend ?? '—';
    const split = window.DASH_APP.costSplitText(view?.todayParts, { money: window.DASH_APP.money });
    spendEl.title = split || 'Spent today';
    const [belt, ready, wait, needs, landed] = view?.counts ?? [];
    [belt, ready, wait, view?.pushCount, needs].forEach((n, i) => { kpis[i].querySelector('.v').textContent = n ?? '—'; });
    [belt, needs, landed].forEach((n, i) => { tabs[i + 2].querySelector('.cnt').textContent = n ?? '—'; });
    kpis[4].classList.toggle('alert', !!needs);
    tabs[3].classList.toggle('hot', !!needs);
  }

  let loading = false, stream, authCheck = null, redirecting = false;
  function clearInitTimer() {
    if (initTimer === null) return;
    window.clearTimeout(initTimer);
    initTimer = null;
  }
  function loginUrl() {
    return '/login?next=' + encodeURIComponent(window.location.pathname + window.location.search);
  }
  function isUnauthed(res) {
    if (!res) return false;
    if (res.status === 401) return true;
    if (!res.redirected || !res.url) return false;
    try {
      const target = new URL(res.url, window.location.href);
      return target.origin === window.location.origin && /^\/login(?:\.html)?$/.test(target.pathname);
    } catch { return false; }
  }
  function goLogin() {
    if (redirecting) return;
    redirecting = true;
    clearInitTimer();
    live = false;
    if (stream) { stream.close?.(); stream = null; }
    window.location.assign(loginUrl());
  }
  function fallback() {
    if (redirecting || loading || live) return;
    if (document.hidden) {
      missedPoll = true;
      return;
    }
    clearInitTimer();
    loading = true;
    const seq = feedSeq;
    const script = document.createElement('script');
    script.src = base + 'data.js';
    window.DASH = undefined;
    script.onload = script.onerror = () => {
      loading = false;
      script.remove();
      if (redirecting) return;
      if (!live && seq === feedSeq && window.DASH?.panels) apply(window.DASH, 'file');
      else if (!live && seq === feedSeq) {
        unreachable = true;
        if (!panels) schedule(BODY);
        else age();
      }
    };
    document.head.append(script);
  }
  function onFeedError() {
    if (redirecting || live) return;
    if (!/^https?:$/.test(window.location.protocol) || typeof window.fetch !== 'function') {
      fallback();
      return;
    }
    if (authCheck) return;
    let res;
    authCheck = (async () => {
      try {
        res = await window.fetch('/me', { cache: 'no-store' });
      } catch {
        // Network or transient fetch error is not proof of logout: keep falling back to data.js.
      } finally {
        authCheck = null;
      }
      if (redirecting) return;
      if (isUnauthed(res)) {
        goLogin();
        return;
      }
      if (!live) {
        if (document.hidden) missedPoll = true;
        else fallback();
      }
    })();
  }
  function connect() {
    if (redirecting) return;
    if (!window.WebSocket) return fallback();
    const s = window.DASH_APP.openFeed(project, receive, closed);
    stream = s;
    if (!panels && initTimer === null) {
      initTimer = window.setTimeout(() => {
        initTimer = null;
        if (!panels && !live) fallback();
      }, INIT_FALLBACK_MS);
    }
    function receive(type, data) {
      if (stream !== s || redirecting || !data || typeof data !== 'object') return;
      if (type === 'snapshot') {
        if (!data.panels) return;
      } else if (!panels) return;
      clearInitTimer();
      feedSeq += 1;
      live = true;
      apply(data, type);
    }
    function closed(retry) {
      if (stream !== s || redirecting) return;
      clearInitTimer();
      live = false;
      if (document.hidden) {
        missedPoll = true;
        return;
      }
      age();
      onFeedError();
      window.setTimeout(() => {
        if (stream !== s) return;
        if (document.hidden) missedPoll = true;
        else connect();
      }, retry);
    }
  }
  document.addEventListener('visibilitychange', () => {
    if (document.hidden || redirecting) {
      cancelFrame();
      return;
    }
    if (dirty !== NONE) flush();
    else if (hasExpiredGithubRun(Date.now()) || hasExpiredSuite(Date.now())) redraw();
    else age();
    if (missedPoll) {
      missedPoll = false;
      if (stream?.readyState === 3) connect();
      if (!live) onFeedError();
    }
  });
  if (document.hidden) dirty = BODY;
  else select(tab);
  connect();
  window.setInterval(age, 1000);
  window.setInterval(() => {
    if (redirecting) return;
    if (document.hidden) {
      if (!live || stream?.readyState === 3) missedPoll = true;
      return;
    }
    if (partFailed.size) hydrateParts(true);
    if (!live) fallback();
  }, 15000);
})();
