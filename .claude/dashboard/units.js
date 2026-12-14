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
    const next = window.UNITS.read(panels, project);
    view = next;
    controls.update(view);
    header();
    select(tab);
    age();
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
