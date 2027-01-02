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
    const retry = ui.retry ||= {
      key,
      ids: new Set(),
      row: picker.alternateRow(items.flatMap(tried), clis, catalog),
      chosen: false,
      open: !opts.hasResults,
    };
    const ids = items.map(u => u.pairId);
    const idSet = new Set(ids);
    for (const id of retry.ids) if (!idSet.has(id)) retry.ids.delete(id);
    const selected = ids.filter(id => retry.ids.has(id));
    const ready = coverage().resumable(run, data.coverage);
    const busy = ui.busy || ui.started.has(x.repo);
    const disabled = busy || !ready;
    if (!ready && retry.ids.size) retry.ids.clear();
    const expanded = Boolean(retry.open);
    const bodyId = `sh-unjudged-list-${prefix}`;
    const acct = coverage().accounting(run, data.coverage, data.recordedUnjudged || items);
    const box = h('section', 'sh-unjudged sh-unjudged-ctl');
    box.dataset.key = `unjudged:${key}`;
    const head = h('div', 'sh-unjudged-head'), titleBox = h('div', 'sh-unjudged-title');
    const n = items.length;
    const refused = items.every(u => u.cause === 'refused') ? ' (model refused)' : '';
    titleBox.append(h('strong', 'sh-unjudged-warn', `Review incomplete · ${n} unjudged${refused}`));
    const breakdown = [
      acct.invalid > 0 ? `${acct.invalid} invalid` : '',
      acct.interrupted > 0 ? `${acct.interrupted} interrupted` : '',
      Number.isSafeInteger(acct.neverSubmitted) && acct.neverSubmitted > 0 ? `${acct.neverSubmitted} never submitted` : '',
      acct.otherUnjudged > 0 ? `${acct.otherUnjudged} other unjudged` : '',
    ].filter(Boolean);
    const showProg = opts.showProgress !== false;
    const rev = showProg && fin(data.decidedPairs) !== null && fin(data.expectedPairs) !== null
      ? `${data.decidedPairs} of ${data.expectedPairs} reviewed. ` : '';
    const detail = (showProg || acct.interrupted > 0 || (Number.isSafeInteger(acct.neverSubmitted) && acct.neverSubmitted > 0)) && breakdown.length
      ? `${breakdown.join(' · ')}. ` : '';
    const retryValid = () => picker.validRow(retry.row, actionsOf(inst).MODEL_RX);
    const retryBtnDisabled = () => disabled || !selected.length || selected.length > 400 || !retryValid();
    const nextText = () => {
      if (!ready) {
        return coverage().nextActionText(run, data.coverage) || 'Retry needs a compatible checkpoint. Start a new audit for the current revision.';
      }
      const retryText = retryValid()
        ? `Retry selected uses ${picker.formatSpec(retry.row)}${retry.chosen ? '' : ' (alternate)'} for selected IDs.`
        : 'Retry selected needs a valid CLI, model name, and effort before starting.';
      const savedModel = str(run?.model).trim() || 'the saved model';
      const continueText = prefix === 'security'
        ? 'Security supports retrying selected IDs only.'
        : `Continue uses ${savedModel} for remaining work.`;
      return `${retryText} ${continueText} Saved defaults stay unchanged.`;
    };
    titleBox.append(h('div', 'sh-unjudged-sub', rev + detail + nextText()));
    head.append(titleBox);
    const headActions = h('div', 'sh-unjudged-actions');
    if (ready && selected.length > 0) headActions.append(S.ctx.chip(`${selected.length} selected`, 'info'));
    if (data.watermarkHeld) headActions.append(S.ctx.chip('Watermark held', 'warn'));
    const toggle = h('button', 'btn btn-quiet sh-unjudged-toggle', `${expanded ? 'Hide' : 'Show'} ${n} outstanding`);
    toggle.type = 'button';
    toggle.dataset.act = `${prefix}-unjudged-toggle`;
    toggle.dataset.key = `unjudged-toggle:${key}`;
    toggle.dataset.focus = `${prefix}-unjudged-toggle:${key}`;
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.setAttribute('aria-controls', bodyId);
    toggle.onclick = () => {
      retry.open = !retry.open;
      redrawNow(inst);
    };
    headActions.append(toggle);
    head.append(headActions);
    box.append(head);
    const body = h('div', 'sh-unjudged-body');
    body.id = bodyId;
    body.dataset.key = `unjudged-body:${key}`;
    body.hidden = !expanded;
    if (expanded) {
      const select = values => {
        ui.auditConfirm?.reset();
        retry.ids = new Set(values);
        redrawNow(inst);
      };
      if (ready) {
        const bar = h('div', 'sh-bar sh-unjudged-item');
        bar.setAttribute('role', 'group');
        bar.setAttribute('aria-label', 'Retry unresolved candidates');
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
            retry.chosen = true;
            if (typing) {
              const pane = S.parts?.panes?.[inst.cfg.key];
              const liveSub = pane?.querySelector('.sh-unjudged .sh-unjudged-sub');
              if (liveSub) liveSub.textContent = rev + detail + nextText();
              const liveBtn = pane?.querySelector('.sh-unjudged-retry');
              if (liveBtn) {
                liveBtn.disabled = retryBtnDisabled();
                window.DASH_APP.update.adminOnly(liveBtn);
              }
            } else {
              redrawNow(inst);
            }
          },
        }));
        const btn = h('button', 'btn sh-unjudged-retry', 'Retry selected');
        btn.type = 'button';
        btn.dataset.act = `${prefix}-unjudged-retry`;
        btn.dataset.focus = `${prefix}-retry:${key}`;
        btn.disabled = retryBtnDisabled();
        if (selected.length > 400) bar.append(h('span', null, 'Select up to 400 candidates per retry.'));
        window.DASH_APP.update.adminOnly(btn);
        bar.append(btn);
        window.DASH_APP.auditStart.confirm(S.ctx, ui, btn, bar,
          () => `Retry ${selected.length} at ${run?.commit?.slice(0, 12)} · ${run?.area || 'All areas'} · ${picker.formatSpec(retry.row)}`,
          b => actionsOf(inst).retryUnjudged(x.repo, run, retry.row, selected, b));
        body.append(bar);
      }
      for (const u of items) {
        const row = h('div', 'sh-unjudged-item'), info = h('div', 'sh-unjudged-info');
        row.dataset.pair = u.pairId;
        row.dataset.key = draftKey(x.repo, u.pairId);
        const eps = arr(u.endpoints).filter(v => typeof v === 'string' && v);
        const locLabel = eps.length === 2 ? eps.join(' ↔ ') : (str(u.location) || u.pairId);
        if (ready) {
          const check = h('input');
          check.type = 'checkbox';
          check.checked = retry.ids.has(u.pairId);
          check.disabled = disabled;
          check.setAttribute('aria-label', `Retry ${locLabel} (${u.pairId})`);
          check.onchange = e => select(e.currentTarget.checked ? [...selected, u.pairId] : selected.filter(id => id !== u.pairId));
          row.append(check);
        }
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
        row.append(info, dismiss);
        body.append(row);
      }
    }
    box.append(body);
    return box;
  }
  return unjudgedBannerEl;
});
