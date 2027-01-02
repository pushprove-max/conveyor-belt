// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('heals-unjudged', ({ arr, str, fin, mp, modelsOf, draftKey, redrawNow, isRunning, actionsOf }) => {
  function unjudgedBannerEl(inst, x, data) {
    const items = arr(data.unjudged);
    if (!items.length) return null;
    const { S, h } = inst.deps, picker = mp(), clis = x.clis, catalog = modelsOf(inst).catalogOf(x);
    const box = h('section', 'sh-unjudged');
    box.dataset.key = 'unjudged';
    box.setAttribute('role', 'status');
    const head = h('div', 'sh-unjudged-head'), titleBox = h('div', 'sh-unjudged-title');
    const n = items.length;
    const refused = items.every(u => u.cause === 'refused') ? ' (model refused)' : '';
    titleBox.append(h('strong', 'sh-unjudged-warn', `Review incomplete · ${n} unjudged${refused}`));
    const rev = fin(data.decidedPairs) !== null && fin(data.expectedPairs) !== null
      ? `${data.decidedPairs} of ${data.expectedPairs} reviewed. ` : '';
    titleBox.append(h('div', 'sh-unjudged-sub', `${rev}Unjudged candidates are not ledgered as safe and the scan watermark is held.`));
    head.append(titleBox);
    if (data.watermarkHeld) head.append(S.ctx.chip('Watermark held', 'warn'));
    box.append(head);
    for (const u of items) {
      const row = h('div', 'sh-unjudged-item'), info = h('div', 'sh-unjudged-info');
      row.dataset.pair = u.pairId;
      const top = h('div', 'sh-unjudged-loc');
      top.append(h('strong', 'mp-mono', str(u.location) || u.pairId));
      if (u.detector) top.append(' ', S.ctx.chip(u.detector, 'quiet'));
      const tried = arr(u.tried).filter((s) => typeof s === 'string' && s);
      const who = tried.length ? tried.join(' and ') : str(u.refusedBy);
      const causeText = str(u.cause) ? str(u.cause).replace(/_/g, ' ') : 'refused';
      info.append(top, h('div', 'sh-unjudged-sub', who ? `Refused by ${who} (${causeText}).` : `Unjudged (${causeText}).`));
      const rk = draftKey(x.repo, u.pairId);
      row.dataset.key = rk;
      if (!inst.ui.retryModels.has(rk)) inst.ui.retryModels.set(rk, picker.alternateRow(tried.length ? tried : (who ? [who] : []), clis, catalog));
      const rRow = inst.ui.retryModels.get(rk);
      const ctl = h('div', 'sh-unjudged-ctl');
      for (const event of ['input', 'change'])
        ctl.addEventListener(event, () => inst.ui.auditConfirm?.reset(), true);
      const cliList = picker.installedClis(clis);
      const cliSel = h('select', 'field board-select');
      cliSel.dataset.act = `${inst.cfg.prefix}-retry-cli`; cliSel.setAttribute('aria-label', `Retry CLI for ${u.pairId}`);
      (cliList.length ? cliList : [rRow.cli || '']).forEach((c) => { const o = h('option', null, picker.cliLabel(c) || 'CLI'); o.value = c; o.selected = c === rRow.cli; cliSel.append(o); });
      cliSel.addEventListener('change', () => {
        const ms = picker.modelsOf(catalog, cliSel.value, clis);
        const eff = cliSel.value === 'opencode' && picker.effortsOf(cliSel.value, clis).includes('default') ? 'default' : picker.effortFor(cliSel.value, '', clis);
        inst.ui.retryModels.set(rk, { cli: cliSel.value, model: ms[0] || '', effort: eff });
        redrawNow(inst);
      });
      const mCtl = picker.renderModelField({ h, act: `${inst.cfg.prefix}-retry-model`, label: `Retry model for ${u.pairId}`,
        cli: rRow.cli, model: rRow.model, catalog, clis,
        onSelect: (v) => { rRow.model = v; }, onInput: (v) => { rRow.model = v; }, cls: 'field board-select mp-mono' });
      const es = picker.effortsOf(rRow.cli, clis);
      const eSel = h('select', 'field board-select');
      eSel.dataset.act = `${inst.cfg.prefix}-retry-effort`; eSel.setAttribute('aria-label', `Retry effort for ${u.pairId}`);
      (es.length ? es : [rRow.effort || 'default']).forEach((e) => { const o = h('option', null, e); o.value = e; o.selected = e === rRow.effort; eSel.append(o); });
      eSel.addEventListener('change', () => { rRow.effort = eSel.value; });
      const retryBtn = h('button', 'btn sh-unjudged-retry', 'Retry with model');
      retryBtn.type = 'button'; retryBtn.dataset.act = `${inst.cfg.prefix}-unjudged-retry`; retryBtn.disabled = inst.ui.busy || inst.ui.started.has(x.repo) || isRunning(data.run);
      retryBtn.dataset.focus = `${inst.cfg.prefix}-retry:${rk}`;
      const disBtn = h('button', 'btn btn-quiet', 'Dismiss');
      disBtn.type = 'button'; disBtn.dataset.act = `${inst.cfg.prefix}-unjudged-dismiss`; disBtn.disabled = inst.ui.busy;
      disBtn.addEventListener('click', () => actionsOf(inst).dismissUnjudged(x.repo, u.pairId));
      ctl.append(cliSel, mCtl, eSel, retryBtn, disBtn);
      row.append(info, ctl);
      window.DASH_APP.auditStart.confirm(S.ctx, inst.ui, retryBtn, row,
        () => `${inst.ui.areas.get(x.repo) || 'All areas'} · ${picker.formatSpec(rRow)}`,
        btn => actionsOf(inst).retryUnjudged(x.repo, rRow, btn));
      box.append(row);
    }
    return box;
  }
  return unjudgedBannerEl;
});
