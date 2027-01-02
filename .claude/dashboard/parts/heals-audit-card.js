// SPDX-License-Identifier: Apache-2.0
// The open-finding card, editor, filing buttons and dismiss drawer shared by Code Audits (parts/heals-codeaudit.js).
// Loaded right before parts/heals-codeaudit.js (panels/index.js).
window.DASH_APP.part('heals-audit-card', ({
  inst, PRIOS, titleMax, bodyMax, whyMax, findingTitle, defaultPrio, rankOf, condTone,
  cardFileInfo, filePrio, draftKey, draftOf, redrawNow, actionsOf,
}) => {
  const ed = window.DASH_APP.use('heals-audit-editor', {
    inst, cardFileInfo, draftOf, titleMax, bodyMax, whyMax, filePrio,
    defaultPrio, rankOf, PRIOS, draftKey, actionsOf,
  });

  function cardEl(x, f, run) {
    const { S, h, said, NOT_READ } = inst.deps;
    const id = f.pairId, severity = defaultPrio(inst, rankOf(inst, f));
    const det = h('li', `vfy-card sev-${severity} sh-ssot-row sh-ssot-detail`);
    det.dataset.key = JSON.stringify([x.repo, id, f.scanId, f.version]);
    det.dataset.pair = id;
    const top = h('div', 'sh-detail-top'), sha = f.scanSha || (run && run.commit) || '';
    if (inst.ui.cur) {
      const box = h('input', 'sh-check');
      box.type = 'checkbox'; box.checked = inst.ui.checked.has(f.pairId); box.disabled = inst.ui.busy;
      box.dataset.act = `${inst.cfg.prefix}-check`; box.dataset.focus = `${inst.cfg.prefix}-check:${f.pairId}`;
      box.setAttribute('aria-label', `Select: ${findingTitle(f)}`);
      box.addEventListener('change', () => { if (box.checked) inst.ui.checked.add(f.pairId); else inst.ui.checked.delete(f.pairId); redrawNow(inst); });
      top.append(box);
      if (box.checked) det.classList.add('selected');
    }
    top.append(S.ctx.chip(severity, severity === 'P1' ? 'bad' : severity === 'P2' ? 'warn' : 'quiet'));
    if (inst.cfg.topChips) top.append(...inst.cfg.topChips(inst, f));
    else {
      top.append(S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)));
      if (f.cwe) top.append(S.ctx.chip(f.cwe, 'quiet'));
      if (f.direct) top.append(S.ctx.chip('Direct · 0 LLM', 'info'));
      top.append(S.ctx.chip(f.kind || NOT_READ, 'quiet'));
      if (f.fix) top.append(S.ctx.chip(f.lintGuard ? `${f.fix} + LINT-GUARD` : f.fix, 'info'));
    }
    if (f.forceHeld) top.append(S.ctx.chip('Files held', 'warn'));
    if (f.needsRereview) top.append(S.ctx.chip('Needs re-review', 'warn'));
    const cBadge = inst.corrBadge?.(inst, f), corr = inst.corrOf?.(f);
    if (cBadge) top.append(cBadge);
    if (corr?.verdict === 'confirmed' || corr?.verdict === 'disputed') det.classList.add(`sh-corr-${corr.verdict}`);
    const title = said(h('h4', 'sh-detail-title'), findingTitle(f), x);
    if (inst.cfg.headEnd) {
      const lead = h('div', 'sh-detail-top sh-detail-lead');
      lead.append(...top.childNodes, title);
      top.append(lead, inst.cfg.headEnd(inst, f, x));
      det.append(top);
    } else {
      top.append(h('code', 'sh-key', f.pairId));
      det.append(top, title);
    }
    const cStrip = inst.corrStrip?.(inst, f, x);
    if (f.rereviewReason) det.append(said(h('p', 'why-block'), f.rereviewReason, x));
    if (cStrip && !inst.cfg.stripLast) det.append(cStrip);
    const customCallouts = inst.cfg.calloutsEl?.(inst, f, x);
    if (customCallouts) det.append(customCallouts);
    else if (inst.cfg.callouts) {
      const impactLabel = inst.cfg.impactLabel || 'Impact:';
      if (f.trigger) det.append(said(h('p', 'why-block'), `Trigger: ${f.trigger}`, x));
      if (f.impact) det.append(said(h('p', 'why-block'), `${impactLabel} ${f.impact}`, x));
      if (f.hiddenEffect) det.append(said(h('p', 'why-block'), `Hidden effect: ${f.hiddenEffect}`, x));
      if (f.effect) det.append(said(h('p', 'why-block'), `Effect: ${f.effect}`, x));
      if (f.checked) det.append(said(h('p', 'why-block'), `Checked: ${f.checked}`, x));
      if (f.mismatch) det.append(said(h('p', 'why-block'), `Mismatch: ${f.mismatch}`, x));
    }
    if (cStrip && inst.cfg.stripLast) det.append(cStrip);
    det.append(inst.quotesEl(inst, f, x, sha), inst.nav.evidence(x, f));
    const slot = inst.ui.cur ? actionsOf(inst).rowFbState(det, x.repo, id, x.repoUrl) : null;
    if (slot) det.append(slot);
    if (!inst.ui.cur) return det;
    const toggle = h('button', 'btn btn-quiet', inst.cfg.editLabel || 'Preview card spec');
    toggle.type = 'button';
    toggle.dataset.act = `${inst.cfg.prefix}-open`;
    toggle.dataset.focus = `${inst.cfg.prefix}-open:${id}`;
    toggle.setAttribute('aria-expanded', String(inst.ui.expanded.has(id)));
    toggle.addEventListener('click', () => {
      if (!inst.ui.expanded.delete(id)) inst.ui.expanded.add(id);
      redrawNow(inst);
    });
    const editor = inst.ui.expanded.has(id) ? [ed.editorEl(x, f, run)] : [];
    if (inst.cfg.cardActions) {
      const row = h('div', 'sh-card-acts');
      row.dataset.key = 'acts';
      row.append(toggle, ed.dismissEl(x, f), ed.fileActsEl(x, f, cardFileInfo(f, run)));
      det.append(...editor, row);
    } else det.append(toggle, ...editor, ed.dismissEl(x, f));
    return det;
  }

  return { cardEl };
});
