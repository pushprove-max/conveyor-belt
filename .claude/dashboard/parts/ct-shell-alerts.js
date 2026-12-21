// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's alert strip helpers (loaded before parts/ct-shell.js): builds alert rows, restarts the Board's
// feed, and debounces the Polling alert row so brief SSE reconnects do not bounce #alert-strip.
(() => {
  'use strict';

  const POLL_SHOW_MS = 4000;

  // A line of the alert strip; its button runs fn, on a second click when twice (a restart costs the collector's time).
  function alertRow(ctx, word, text, label, fn, twice) {
    const app = ctx.app(), h = (...a) => app.h(...a);
    const row = h('div', 'ct-row-wrap ct-alert'), b = h('button', 'btn btn-primary', label);
    b.type = 'button';
    if (twice) app.twice(b, 'spend', 'Click again to restart the Board\'s feed', fn); else b.addEventListener('click', fn);
    row.append(app.chip(word, 'warn'), h('span', null, text), b);
    return row;
  }

  // A control of the machine head, pressed from the strip; Machine Pulse opens on what the host answered.
  const pressHead = (ctx, act) => () => {
    const el = ctx.headEl().querySelector(`[data-act="${act}"]`);
    if (el) el.click();
    if (act === 'machine-resume') ctx.toggle('pill-pulse', true);
  };

  function pollingAlert(ctx, state, drawAlerts) {
    const nowPolling = ctx.byId('status').dataset.word === 'Polling';
    if (!nowPolling) {
      if (state.pollTimer !== null) { window.clearTimeout(state.pollTimer); state.pollTimer = null; }
      state.pollShown = false;
      return false;
    }
    if (state.pollShown) return true;
    if (state.pollTimer === null) {
      state.pollTimer = window.setTimeout(() => {
        state.pollTimer = null;
        if (!ctx.byId('status') || ctx.byId('status').dataset.word !== 'Polling') return;
        state.pollShown = true;
        drawAlerts();
        if (ctx.isStarted() && ctx.TOP.place(ctx.app())) ctx.tileLinks();
      }, POLL_SHOW_MS);
    }
    return false;
  }

  function renderAlerts(ctx, state, drawAlerts, restartFeed) {
    const app = ctx.app(), byId = ctx.byId, box = byId('ct-alerts');
    const paused = app.machinePart() !== null && app.machineState() === 'paused', limit = ctx.limited();
    const why = ctx.headEl().querySelector('.machine-paused'), text = why ? why.textContent : '';
    // Polling (app-feed.js status()): fresh data with no live feed, which index.html does not count a fault.
    const polling = pollingAlert(ctx, state, drawAlerts);
    const updRow = ctx.upd().alertNode();
    if (ctx.keyed(box, [paused, limit, text, polling, updRow ? updRow.key : null])) {
      const rows = [];
      if (paused) rows.push(alertRow(ctx, 'Machine paused', text || app.pausedSaid('paused', null, null), 'Resume all projects', pressHead(ctx, 'machine-resume')));
      if (limit) rows.push(alertRow(ctx, 'Paused by the all-projects daily limit', text, 'Raise or turn off the limit', pressHead(ctx, 'machine-raise')));
      if (polling) rows.push(alertRow(ctx, 'Polling', 'The live feed is not open. The page reads the Board\'s data again at each refresh.', 'Restart the Board\'s feed', restartFeed, true));
      if (updRow) rows.push(updRow.node);
      box.replaceChildren(...rows);
    }
    const banner = byId('banner'), feed = !banner.hidden || !byId('restart').hidden, fresh = !byId('new-view').hidden;
    const noted = byId('restart-note').textContent.trim() !== '';
    const hasWarn = paused || limit || polling;
    app.setHidden(byId('alert-strip'), !(box.childElementCount || feed || fresh || noted));
    app.setData(byId('alert-strip'), 'tone', hasWarn ? 'warn' : feed ? banner.dataset.tone || 'bad' : updRow ? updRow.tone : 'info');
  }

  function create(ctx) {
    const state = { pollTimer: null, pollShown: false };
    const drawAlerts = () => renderAlerts(ctx, state, drawAlerts, restartFeed);
    // The feed restarted (the strip, Machine Pulse or Menu): what the host answers goes in the strip's note, which shows it
    // and places the top row right away (and again when the reply arrives), so a phone dock moves below the KPI row at once.
    function restartFeed() {
      const sync = () => { drawAlerts(); if (ctx.TOP.place(ctx.app())) ctx.tileLinks(); };
      ctx.app().restart().then(sync);
      sync();
    }
    return { restartFeed, drawAlerts };
  }

  window.CT_SHELL_ALERTS = { create };
})();
