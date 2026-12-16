// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const $ = (selector) => document.querySelector(selector);
  const project = new URLSearchParams(window.location.search).get('project');
  const base = window.location.pathname === '/pulse/' ? '/' : '';
  $('a').href = base + 'index.html';
  const key = 'conveyor-board-layout-2';
  const root = document.documentElement;
  function stored() {
    try { return JSON.parse(window.localStorage.getItem(key)) || {}; } catch { return {}; }
  }
  const theme = stored().theme ?? 'system';
  root.dataset.theme = theme === 'light' || (theme === 'system' && !window.matchMedia?.('(prefers-color-scheme: dark)').matches) ? 'light' : 'dark';
  $('#btn-theme').onclick = () => {
    root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
    try { window.localStorage.setItem(key, JSON.stringify({ ...stored(), theme: root.dataset.theme })); }
    catch { /* Private storage can be unavailable. */ }
  };

  const tabs = [...document.querySelectorAll('.tab')];
  const body = $('main'), scroll = {};
  let tab = 'board', view;
  function drawBody() {
    if (!view) {
      machine.textContent = 'No machine data';
      machine.title = '';
      body.replaceChildren(machine, 'No Board data for this project.');
    } else window.UNITS.draw(body, machine, view, tab, select);
  }
  function select(next, pick = false) {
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
    if (pick) $('#pick')?.scrollIntoView?.({ block: 'start' });
  }
  for (const button of tabs) button.onclick = () => select(button.dataset.tab);
  const kpis = [...document.querySelectorAll('.kpi')];
  for (const button of kpis) button.onclick = () => select(button.dataset.kpi, button.dataset.kpi === 'board');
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
    if (/^[1-5]$/.test(event.key)) tabs[Number(event.key) - 1].click();
  });

  const controls = window.UNITS.controls(() => select(tab));
  const PULSE_PARTS = [['board', 'overview'], ['tests', 'tests']];
  const own = (o, k) => Boolean(o && typeof o === 'object' && Object.prototype.hasOwnProperty.call(o, k));
  const revOk = (v) => Number.isInteger(v) && v >= 1;
  const revMap = (o) => new Map(o && typeof o === 'object' && !Array.isArray(o) ? Object.entries(o).filter(([, v]) => revOk(v)) : []);
  let panels, updated, live = false, revsRun = null, panelRevs = new Map(), scopeRevs = new Map();
  const partOut = new Map(), partStale = new Set(), partFailed = new Map();

  function age() {
    const seconds = Math.max(0, Math.floor((Date.now() - updated) / 1000));
    $('#sse-age').textContent = Number.isFinite(seconds) ? seconds + 's' : '—';
    $('.pulse-dot').classList.toggle('idle', !live);
    $('.pulse-dot').title = live ? 'SSE live' : 'Reading data.js';
    $('#source').textContent = live ? 'SSE' : 'File';
  }
  function redraw() {
    view = window.UNITS.read(panels, project, partFailed);
    controls.update(view);
    header();
    select(tab);
    age();
  }
  function rawPart(part) {
    if (!part || typeof part !== 'object' || !part.data || typeof part.data !== 'object') return part;
    return { ...part, data: { ...part.data, others: undefined } };
  }
  function sameScope(id, repo, wasRev, wasScopes, sameRun, wasPart, curPart) {
    if (sameRun) {
      const curScopes = scopeRevs.get(id);
      if (curScopes?.size && wasScopes?.size) return wasScopes.get(repo) === curScopes.get(repo);
      const curSub = curScopes?.get(repo), wasSub = wasScopes?.get(repo);
      if (curSub) return wasSub === curSub;
      const curRev = panelRevs.get(id);
      if (curRev) return wasRev === curRev;
    }
    if (!panelRevs.has(id) && wasRev === undefined && wasPart && curPart && (!revsRun || sameRun)) {
      return JSON.stringify(rawPart(wasPart)) === JSON.stringify(rawPart(curPart));
    }
    return false;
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
    for (const k of Array.from(new Set([...partStale, ...partOut.keys(), ...partFailed.keys()]))) {
      if (!k.startsWith(`${id} `)) continue;
      const r = k.slice(id.length + 1);
      if (!repos || r === cur.repo || !repos.includes(r)) {
        partStale.delete(k);
        partOut.delete(k);
        partFailed.delete(k);
      }
    }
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
    dropRemovedScopes(id, cur, repos);
    if (!repos) return;
    const oldMap = collectOthers(wasPart?.data);
    for (const r of repos) {
      if (typeof r !== 'string' || !r || r === cur.repo) continue;
      const k = `${id} ${r}`;
      if (own(cur.others, r)) { partStale.delete(k); partOut.delete(k); partFailed.delete(k); continue; }
      const same = sameScope(id, r, wasRev, wasScopes, sameRun, wasPart, panels[id]);
      const fresh = !partStale.has(k) && same;
      if (oldMap.has(r)) mergeOther(id, r, oldMap.get(r));
      if (!fresh) {
        if (oldMap.has(r)) partStale.add(k);
        else partStale.delete(k);
      }
      if (!same) {
        partOut.delete(k);
        partFailed.delete(k);
      }
    }
  }
  function finishPart(k, id, repo, token, got, why) {
    if (partOut.get(k) !== token) return;
    partOut.delete(k);
    if (why) {
      partFailed.set(k, { id, repo, why });
      redraw();
      return;
    }
    if (!mergeOther(id, repo, got)) return;
    partStale.delete(k);
    partFailed.delete(k);
    redraw();
  }
  function hydrateParts() {
    if (project || typeof window.fetch !== 'function' || !panels) return;
    for (const [id, partTab] of PULSE_PARTS) {
      const cur = panels[id]?.data;
      if (!cur || typeof cur !== 'object' || !Array.isArray(cur.repos)) continue;
      for (const repo of cur.repos) {
        if (typeof repo !== 'string' || !repo || repo === cur.repo) continue;
        const k = `${id} ${repo}`;
        if ((own(cur.others, repo) && !partStale.has(k)) || partOut.has(k) || partFailed.has(k)) continue;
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
    const wasRun = revsRun;
    const nextRun = typeof data.revsRun === 'string' && data.revsRun ? data.revsRun : null;
    const sameRun = Boolean(wasRun && nextRun && wasRun === nextRun);
    const wasRevs = panelRevs, wasScopes = scopeRevs;
    revsRun = nextRun;
    panelRevs = revMap(data.revs);
    scopeRevs = parsePartRevs(data.partRevs);
    if (wasRun !== nextRun) partOut.clear();
    panels = { ...data.panels };
    if (!project) for (const [id] of PULSE_PARTS) reconcile(id, wasPanels?.[id], wasRevs.get(id), wasScopes.get(id), sameRun);
  }
  function applyPanel(data, wasPanels) {
    const id = data.id, wasPart = wasPanels?.[id], wasRev = panelRevs.get(id), wasScopes = scopeRevs.get(id);
    if (revOk(data.rev)) panelRevs.set(id, data.rev); else panelRevs.delete(id);
    if (data.partRevs && typeof data.partRevs === 'object' && !Array.isArray(data.partRevs)) scopeRevs.set(id, revMap(data.partRevs));
    else scopeRevs.delete(id);
    panels = { ...wasPanels, [id]: data.part };
    if (!project && PULSE_PARTS.some(([p]) => p === id)) reconcile(id, wasPart, wasRev, wasScopes, Boolean(revsRun));
  }
  function apply(data, kind = 'file') {
    const time = Date.parse(data.updatedAt);
    if (time < updated) return;
    if (Number.isFinite(time)) updated = time;
    const wasPanels = panels;
    if (kind === 'file') {
      revsRun = null; panelRevs.clear(); scopeRevs.clear(); partOut.clear(); partStale.clear(); partFailed.clear();
      panels = data.panels;
    } else if (kind === 'snapshot') applySnapshot(data, wasPanels);
    else if (kind === 'panel' && data.id && data.part) applyPanel(data, wasPanels);
    redraw();
    if (kind === 'snapshot' || kind === 'panel') hydrateParts();
  }
  function header() {
    $('.host-txt').textContent = view?.host ?? '—';
    $('.top-metric').textContent = view?.metric ?? '—';
    $('.top-spend').textContent = view?.spend ?? '—';
    const [belt, ready, wait, needs, landed] = view?.counts ?? [];
    [belt, ready, wait, needs].forEach((n, i) => { kpis[i].querySelector('.v').textContent = n ?? '—'; });
    [belt, needs, landed].forEach((n, i) => { tabs[i + 2].querySelector('.cnt').textContent = n ?? '—'; });
    kpis[3].classList.toggle('alert', !!needs);
    tabs[3].classList.toggle('hot', !!needs);
  }

  let loading = false, stream;
  function fallback() {
    if (loading || live) return;
    loading = true;
    const script = document.createElement('script');
    script.src = base + 'data.js?' + Date.now();
    window.DASH = undefined;
    script.onload = script.onerror = () => {
      loading = false;
      script.remove();
      if (!live && window.DASH?.panels) apply(window.DASH, 'file');
      else if (!panels) select(tab);
    };
    document.head.append(script);
  }
  function connect() {
    if (!window.EventSource) return fallback();
    const s = new window.EventSource('/events' + (project ? '?repo=' + encodeURIComponent(project) : ''));
    stream = s;
    function receive(event) {
      if (stream !== s) return;
      let data;
      try { data = JSON.parse(event.data); } catch { return; }
      if (!data || typeof data !== 'object') return;
      if (event.type === 'snapshot') {
        if (!data.panels) return;
      } else if (!panels) return;
      live = true;
      apply(data, event.type);
    }
    for (const name of ['snapshot', 'panel', 'updated']) s.addEventListener(name, receive);
    s.onerror = () => {
      if (stream !== s) return;
      live = false;
      age();
      fallback();
    };
  }
  if (window.DASH?.panels) apply(window.DASH, 'file');
  else select(tab);
  connect();
  window.setInterval(age, 1000);
  window.setInterval(() => {
    if (stream?.readyState === 2) connect();
    if (!live) fallback();
  }, 15000);
})();
