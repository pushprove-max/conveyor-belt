// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  // Keep the same control through panel refreshes, including while the request is in flight.
  const controls = new Map();
  function undo(ctx, repo, r) {
    if (!repo || !window.CT_SHELL.canUndoAuto(r)) return [];
    const key = JSON.stringify([repo, r.id]);
    if (controls.has(key)) return controls.get(key);
    const button = ctx.h('button', 'btn btn-sm', 'Undo');
    button.type = 'button';
    const error = ctx.h('span', 'bad');
    error.setAttribute('role', 'alert');
    button.onclick = async () => {
      error.remove();
      button.disabled = true;
      controls.set(key, [button]);
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'undo-auto', args: [r.id], repo });
      if (result.ok) button.textContent = 'Undone';
      else {
        error.replaceChildren();
        button.before(ctx.text.fill(error, result.said, null, new Set(), 'why'));
        if (result.taken) controls.set(key, [error, button]);
        else {
          controls.delete(key);
          button.disabled = false;
        }
      }
    };
    return [button];
  }
  window.DASH_APP.part('needs-autopilot', ({ ctx, data }) => {
    const drawer = document.getElementById('needs-autopilot');
    const { h, chip } = ctx;
    // Landed today carries the build machine's day, which can differ from the browser's.
    const log = window.CT_SHELL.autopilotLog(data, window.DASH_APP.partData('landed')?.day, window.DASH_APP.use('standing-names'));
    const body = drawer.querySelector('.sheet-body');
    body.replaceChildren();
    function section(title) {
      const el = h('section', 'dsec');
      el.append(h('h3', null, title));
      body.append(el);
      return (text, ...end) => {
        const row = h('div', 'drow');
        row.append(ctx.text.fill(h('span'), text, null, new Set(), 'why'), ...end);
        el.append(row);
      };
    }
    const handled = section(`Handled Today Without Asking (${log.count})`);
    const repo = window.DASH_APP.partData('board')?.repo;
    for (const r of log.today) handled(r.answer, ...undo(ctx, repo, r));
    const rule = section('Standing-Yes Rules');
    for (const { label, on } of log.standing) {
      const box = h('input');
      box.type = 'checkbox';
      box.checked = on;
      box.disabled = true;
      box.setAttribute('aria-label', label);
      rule(label, box);
    }
    const guard = section('Always Ask Me (Hard Guardrails)');
    for (const label of log.reserved) guard(label, chip('Locked', 'warn'));
    const recent = section('Recent Rulings Memory (rulings.jsonl)');
    for (const r of log.recent) recent([r.question, r.answer].filter(Boolean).join(' · '));
  });
})();
