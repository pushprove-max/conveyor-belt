// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const $ = (selector) => document.querySelector(selector);
  const project = new URLSearchParams(window.location.search).get('project');
  const base = window.location.pathname === '/units/' ? '/' : '';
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

  const foremenSection = $('#foremen'), foremenRows = $('.foremen'), status = $('#status');
  const foremenError = status.textContent;
  const { chip, text } = window.DASH_APP;
  function drawForemen(foremen) {
    foremenRows.replaceChildren();
    if (!Array.isArray(foremen)) {
      status.textContent = foremenError;
      status.hidden = false;
      return;
    }
    for (const f of foremen) {
      if (project && !f.projects.includes(project)) continue;
      const row = document.createElement('li');
      row.className = 'foreman row';
      row.append(text.fill(document.createElement('h2'), `Foreman of ${f.projects.join(', ')}`, null, new Set(), 'title'));
      row.append(chip(f.held ? 'A session holds the role' : 'No session holds the role'));
      row.append(text.fill(document.createElement('p'), `Waiter · ${f.waiter?.state || 'State not read'}`, null, new Set(), 'row-meta'));
      for (const watcher of f.watchers || []) row.append(chip(`${watcher.name} watcher · ${watcher.state}`));
      foremenRows.append(row);
    }
    status.hidden = !!foremenRows.childElementCount;
    status.textContent = status.hidden ? '' : project ? 'No Foreman for this project.' : 'No Foremen.';
  }

  const tabs = [...document.querySelectorAll('.tab')];
  const body = $('main'), scroll = {};
  let tab = 'board', view;
  // Keep all sentences together as one flex item.
  function title(value) {
    return text.fill(document.createElement('span'), value, null, new Set(), 'title');
  }
  function drawBody() {
    const content = document.createDocumentFragment();
    if (!view) content.append('No Board data for this project.');
    for (const [label, rows] of view?.views[tab] || []) {
      const band = document.createElement('div');
      band.className = 'band band-title';
      band.append(title(label + ' · ' + view.repo));
      if (label === 'Pick order') band.id = 'pick';
      content.append(band);
      if (!rows?.length) content.append(rows ? 'None' : 'No data');
      for (const item of rows || []) {
        const row = document.createElement('div');
        row.className = 'row';
        row.append(title([item.issue ? '#' + item.issue : item.card, item.title || item.name, item.step].filter(Boolean).join(' · ')));
        content.append(row);
      }
    }
    if (tab === 'board') content.append(foremenSection);
    body.replaceChildren(content);
  }
  function select(next, pick = false) {
    scroll[tab] = body.scrollTop;
    tab = next;
    for (const button of tabs) {
      const active = button.dataset.tab === tab;
      button.classList.toggle('active', active);
      button.setAttribute('aria-current', String(active));
    }
    drawBody();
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
  };
  document.addEventListener('keydown', (event) => {
    if (event.ctrlKey || event.altKey || event.metaKey || event.repeat || event.defaultPrevented) return;
    if (event.key === 'm') details.click();
    if (/^[1-5]$/.test(event.key)) tabs[Number(event.key) - 1].click();
  });

  const pause = $('#pause'), push = $('[data-act="push-now"]'), notice = $('#notice');
  let busy = false, armedUntil = 0, timer, hideNotice;
  function dock() {
    const resume = view?.action === 'resume';
    pause.textContent = resume ? '▶ Resume' : '⏸ Pause';
    pause.disabled = busy || !view?.action;
    push.disabled = busy || !view?.canPush;
    push.classList.toggle('armed', !!armedUntil);
    push.textContent = armedUntil ? 'Confirm push' : `↑ Push (${view?.pending ?? '—'})`;
  }
  function disarm() {
    window.clearTimeout(timer);
    armedUntil = 0;
    dock();
  }
  async function send(action, allowUndo) {
    if (busy || !view || !action) return;
    const { repo, mode } = view;
    busy = true;
    disarm();
    window.clearTimeout(hideNotice);
    notice.hidden = false;
    notice.textContent = `Asking Conveyor to ${action}…`;
    try {
      const response = await window.fetch('/control', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ repo, action, args: [] }),
      });
      if (!response.ok) throw new Error();
      if (view?.repo !== repo) return;
      notice.textContent = `${repo} · ${action} accepted`;
      if (allowUndo && mode !== 'stop') {
        const undo = action === 'pause' ? 'resume' : 'pause';
        const button = document.createElement('button');
        button.textContent = 'Undo';
        button.onclick = () => send(undo, false);
        notice.append(button);
      }
    } catch {
      notice.textContent = `Check ${repo} on the Board before trying ${action} again.`;
    } finally {
      busy = false;
      hideNotice = setTimeout(() => { notice.hidden = true; }, 10000);
      dock();
    }
  }
  pause.onclick = () => send(view?.action, true);
  push.onclick = () => {
    if (Date.now() < armedUntil) return send('push-now', false);
    window.clearTimeout(timer);
    armedUntil = Date.now() + 5000;
    timer = setTimeout(disarm, 5000);
    dock();
  };

  let panels, updated, live = false;
  function age() {
    const seconds = Math.max(0, Math.floor((Date.now() - updated) / 1000));
    $('#sse-age').textContent = Number.isFinite(seconds) ? seconds + 's' : '—';
    $('.pulse-dot').classList.toggle('idle', !live);
    $('.pulse-dot').title = live ? 'SSE live' : 'Reading data.js';
    $('#source').textContent = live ? 'SSE' : 'File';
  }
  function apply(data) {
    const time = Date.parse(data.updatedAt);
    if (time < updated) return;
    if (Number.isFinite(time)) updated = time;
    panels = data.panels;
    drawForemen(panels.machine?.data?.foremen);
    const next = window.UNITS.read(panels, project);
    if (next?.repo !== view?.repo) notice.hidden = true;
    if (!next?.canPush || next.repo !== view?.repo || next.pending !== view?.pending) disarm();
    view = next;
    header();
    select(tab);
    dock();
    age();
  }
  function header() {
    $('.host-txt').textContent = view?.host ?? '—';
    $('.top-metric').textContent = view?.metric ?? '—';
    $('.top-spend').textContent = view?.spend ?? '—';
    machine.textContent = view?.details ?? 'No machine data';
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
      if (!live && window.DASH?.panels) apply(window.DASH);
      else if (!panels) select(tab);
    };
    document.head.append(script);
  }
  function connect() {
    if (!window.EventSource) return fallback();
    stream = new window.EventSource('/events' + (project ? '?repo=' + encodeURIComponent(project) : ''));
    function receive(event) {
      let data;
      try { data = JSON.parse(event.data); } catch { return; }
      if (!data || typeof data !== 'object') return;
      if (event.type !== 'snapshot' && panels) {
        data.panels = data.id && data.part ? { ...panels, [data.id]: data.part } : panels;
      }
      if (!data.panels) return;
      live = true;
      apply(data);
    }
    for (const name of ['snapshot', 'panel', 'updated']) stream.addEventListener(name, receive);
    stream.onerror = () => {
      live = false;
      age();
      fallback();
    };
  }
  if (window.DASH?.panels) apply(window.DASH);
  else select(tab);
  connect();
  window.setInterval(age, 1000);
  window.setInterval(() => {
    if (stream?.readyState === 2) connect();
    if (!live) fallback();
  }, 15000);
})();
