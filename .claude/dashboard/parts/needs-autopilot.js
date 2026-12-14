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
  function standing(ctx, repo, { kind, label, on }, save) {
    const key = JSON.stringify([repo, kind]);
    if (controls.has(key)) return controls.get(key);
    const box = ctx.h('input');
    box.type = 'checkbox';
    box.checked = on;
    box.disabled = !repo || !kind;
    box.setAttribute('aria-label', label);
    if (box.disabled) return [box];
    const error = ctx.h('span', 'bad');
    error.setAttribute('role', 'alert');
    box.onchange = async () => {
      error.remove();
      box.disabled = true;
      controls.set(key, [box]);
      const args = [kind, box.checked ? 'on' : 'off'];
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'standing', args, repo });
      controls.delete(key);
      box.disabled = false;
      if (result.taken) save(args, result.at);
      else box.checked = !box.checked;
      if (!result.ok) {
        error.replaceChildren();
        box.before(ctx.text.fill(error, result.said, null, new Set(), 'why'));
      }
    };
    return [box];
  }
  window.DASH_APP.part('needs-autopilot', ({ ctx, data }) => {
    const drawer = document.getElementById('needs-autopilot');
    const { h, chip } = ctx;
    const board = window.DASH_APP.partData('board'), repo = board?.repo;
    const rules = window.DASH_APP.use('drawer-standing', { ctx, board, standing: data?.standing });
    if (Array.isArray(data?.standing)) data = { ...data, standing: rules.standing };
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
    for (const r of log.today) handled(r.answer, ...undo(ctx, repo, r));
    const rule = section('Standing-Yes Rules');
    for (const r of log.standing) rule(r.label, ...standing(ctx, repo, r, rules.save));
    const guard = section('Always Ask Me (Hard Guardrails)');
    for (const label of log.reserved) guard(label, chip('Locked', 'warn'));
    const recent = section('Recent Rulings Memory (rulings.jsonl)');
    for (const r of log.recent) recent([r.question, r.answer].filter(Boolean).join(' · '));
  });
})();
