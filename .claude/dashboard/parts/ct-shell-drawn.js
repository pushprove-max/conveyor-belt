// SPDX-License-Identifier: Apache-2.0
// drawTabs calls draw again after /part has replaced the loading panels.
window.CT_MARK_DRAWN = (app, cur, ids) => {
  'use strict';
  const main = document.getElementById('main-col');
  if (!main) return;
  const { dest, sub } = cur;
  // Queue and Telemetry share panels between views, even when switching views needs no redraw.
  if ((dest === 'queue' || dest === 'telemetry') && ids.length === 1) {
    app.panels.get(ids[0]).ctx.title(window.CT_SHELL.subOf(dest, sub)[1]);
  }
  // Setup, Schedules and Add project draw outside the panel grid.
  const overlay = dest === 'rules' && (sub === 'setup'
    ? document.getElementById('grid')?.dataset.rulesView === 'setup'
    : sub === 'automations' ? Boolean(main.querySelector('#rules-automations:not([hidden]) > .auto-card'))
    : sub === 'add-project' && main.querySelector('#project-wizard:not([hidden]) > *'));
  const ready = app.loaded && (ids.length || overlay) && ids.every((id) => {
    const p = app.panels.get(id);
    return !p.dirty && !p.note && (p.state === 'ready' || p.state === 'empty') && !p.body.querySelector('[data-missing]');
  });
  app.setAttr(main, 'data-drawn', ready ? `${dest}/${sub}` : null);
};
