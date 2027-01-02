// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('heals-unjudged', ({ arr, str, fin, mp, modelsOf, draftKey, redrawNow, coverage, actionsOf }) => {
  function unjudgedBannerEl(inst, x, data, opts = {}) {
    const { ui, cfg: { prefix } } = inst, { S, h } = inst.deps;
    const items = arr(data.unjudged), run = data.run;
    const key = draftKey(x.repo, run?.id);
    if (ui.retry && (ui.retry.key !== key || !items.length)) {
      ui.auditConfirm?.reset();
      ui.retry = null;
    }
    if (!items.length) return null;
    const picker = mp(), clis = x.clis, catalog = modelsOf(inst).catalogOf(x);
    const tried = u => arr(u.tried).length ? u.tried : [str(u.refusedBy)].filter(Boolean);
    const retry = ui.retry ||= { key, ids: new Set(), row: picker.alternateRow(items.flatMap(tried), clis, catalog) };
    const ids = items.map(u => u.pairId);
    const selected = ids.filter(id => retry.ids.has(id));
    const ready = coverage().resumable(run, data.coverage);
    const busy = ui.busy || ui.started.has(x.repo);
    const disabled = busy || !ready;
    const box = h('section', 'sh-unjudged sh-unjudged-ctl');
    box.dataset.key = `unjudged:${key}`;
    const head = h('div', 'sh-unjudged-head'), titleBox = h('div', 'sh-unjudged-title');
    const n = items.length;
    const refused = items.every(u => u.cause === 'refused') ? ' (model refused)' : '';
    titleBox.append(h('strong', 'sh-unjudged-warn', `Review incomplete · ${n} unjudged${refused}`));
    const rev = opts.showProgress !== false && fin(data.decidedPairs) !== null && fin(data.expectedPairs) !== null
      ? `${data.decidedPairs} of ${data.expectedPairs} reviewed. ` : '';
    const next = ready ? 'Select candidates to retry with one model. Continue uses the original model for all remaining pairs.'
      : 'Check the audit status. Retry needs a current checkpoint.';
    titleBox.append(h('div', 'sh-unjudged-sub', rev + next));
    head.append(titleBox);
    if (data.watermarkHeld) head.append(S.ctx.chip('Watermark held', 'warn'));
    box.append(head);
    const bar = h('div', 'sh-bar sh-unjudged-item');
    bar.setAttribute('role', 'group');
    bar.setAttribute('aria-label', 'Retry unresolved candidates');
    const select = values => {
      ui.auditConfirm?.reset();
      retry.ids = new Set(values);
      redrawNow(inst);
    };
    const all = h('button', 'btn btn-quiet', 'Select all visible');
    const clear = h('button', 'btn btn-quiet', 'Clear');
    all.type = clear.type = 'button';
    all.disabled = disabled || selected.length === ids.length;
    clear.disabled = disabled || !selected.length;
    all.onclick = () => select(ids);
    clear.onclick = () => select([]);
    const count = h('span', null, `${selected.length} selected`);
    count.setAttribute('role', 'status');
    bar.append(all, clear, count, picker.renderAuditRow({
      h, row: retry.row, index: 0, label: 'Retry model', clis, catalog, prefix: `${prefix}-retry`, disabled,
      badge: 'This retry', onChange(change, typing) {
        ui.auditConfirm?.reset();
        Object.assign(retry.row, change);
        if (!typing) redrawNow(inst);
      },
    }));
    const btn = h('button', 'btn sh-unjudged-retry', 'Retry selected');
    btn.type = 'button';
    btn.dataset.act = `${prefix}-unjudged-retry`;
    btn.dataset.focus = `${prefix}-retry:${key}`;
    btn.disabled = disabled || !selected.length || selected.length > 400;
    if (selected.length > 400) bar.append(h('span', null, 'Select up to 400 candidates per retry.'));
    window.DASH_APP.update.adminOnly(btn);
    bar.append(btn);
    window.DASH_APP.auditStart.confirm(S.ctx, ui, btn, bar,
      () => `Retry ${selected.length} at ${run?.commit?.slice(0, 12)} · ${run?.area || 'All areas'} · ${picker.formatSpec(retry.row)}`,
      b => actionsOf(inst).retryUnjudged(x.repo, run, retry.row, selected, b));
    box.append(bar);
    for (const u of items) {
      const row = h('div', 'sh-unjudged-item'), info = h('div', 'sh-unjudged-info');
      row.dataset.pair = u.pairId;
      row.dataset.key = draftKey(x.repo, u.pairId);
      const check = h('input');
      check.type = 'checkbox';
      check.checked = retry.ids.has(u.pairId);
      check.disabled = disabled;
      const eps = arr(u.endpoints).filter(v => typeof v === 'string' && v);
      const locLabel = eps.length === 2 ? eps.join(' ↔ ') : (str(u.location) || u.pairId);
      check.setAttribute('aria-label', `Retry ${locLabel} (${u.pairId})`);
      check.onchange = e => select(e.currentTarget.checked ? [...selected, u.pairId] : selected.filter(id => id !== u.pairId));
      const top = h('div', 'sh-unjudged-loc');
      top.append(h('strong', 'mp-mono', locLabel));
      if (u.detector) top.append(' ', S.ctx.chip(u.detector, 'quiet'));
      const who = tried(u).join(' and ');
      const cause = str(u.cause).replace(/_/g, ' ') || 'Cause unknown';
      const note = h('div', 'sh-unjudged-sub');
      const parts = [cause, str(u.reason), who].filter(Boolean);
      S.ctx.text.fill(note, parts.join(' · '), null, new Set(), 'notes');
      info.append(top, note);
      const dismiss = h('button', 'btn btn-quiet', 'Dismiss');
      dismiss.type = 'button';
      dismiss.dataset.act = `${prefix}-unjudged-dismiss`;
      dismiss.disabled = busy;
      dismiss.onclick = () => {
        ui.auditConfirm?.reset();
        retry.ids.delete(u.pairId);
        actionsOf(inst).dismissUnjudged(x.repo, u.pairId);
      };
      row.append(check, info, dismiss);
      box.append(row);
    }
    return box;
  }
  return unjudgedBannerEl;
});
