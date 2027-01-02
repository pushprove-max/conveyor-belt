// SPDX-License-Identifier: Apache-2.0
// The dismissed rows and the filed table shared by Code Audits (parts/heals-codeaudit.js).
// Loaded right before parts/heals-codeaudit.js (panels/index.js).
window.DASH_APP.part('heals-audit-rows', ({ inst, findingTitle, condTone, filedTone, actionsOf }) => {
  function locations(f) {
    const left = inst.locText(inst, f[inst.leftKey]), right = inst.cfg.right && f[inst.rightKey];
    return right ? `${left} → ${inst.locText(inst, right)}` : left;
  }

  function dismissedRowEl(x, f) {
    const { S, h, said, NOT_READ } = inst.deps;
    const li = h('li', 'sh-ssot-fold-row'), meta = h('p', 'sh-row-meta');
    li.dataset.key = `dis:${x.repo}:${f.legacy ? 'legacy:' : ''}${f.pairId}`; li.dataset.pair = f.pairId;
    meta.append(S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)), h('code', 'sh-at', locations(f)));
    if (f.needsRereview) meta.append(S.ctx.chip('Needs re-review', 'warn'));
    if (f.dismissedAt) meta.append(S.ctx.since(f.dismissedAt, ' ago'));
    if (inst.ui.cur) {
      const legacy = f.legacy === true;
      const btn = h('button', 'btn btn-quiet', 'Restore');
      btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-restore`; btn.dataset.focus = actionsOf(inst).restoreFocus(x.repo, f.pairId, legacy); btn.disabled = inst.ui.busy;
      btn.addEventListener('click', (ev) => { if (btn.disabled || ev.currentTarget?.dataset?.afRetry) return; actionsOf(inst).restoreFinding(x.repo, f.pairId, btn, legacy); });
      meta.append(btn);
    }
    li.append(said(h('span', 'sh-row-title'), findingTitle(f), x), meta);
    if (f.dismissReason) li.append(said(h('p', 'sh-fix'), `Reason: ${f.dismissReason}`, x));
    if (f.rereviewReason) li.append(said(h('p', 'why-block'), f.rereviewReason, x));
    li.append(inst.nav.evidence(x, f));
    return li;
  }

  function filedTable(x, rows, many = false) {
    const box = document.createDocumentFragment();
    inst.verify.table(box, ['Pair ID', 'Card', 'Issue', 'Verification', 'When'],
      rows.map(f => filedRowEl(x, f, many)), 'No filed findings.');
    return box.firstElementChild;
  }

  function filedRowEl(x, f, many) {
    const { S, h, said, NOT_READ } = inst.deps;
    const li = h('tr', 'sh-ssot-fold-row'), meta = h('td'), T = S.ctx.text;
    li.dataset.key = `filed:${x.repo}:${f.legacy ? 'legacy:' : ''}${f.pairId}`; li.dataset.pair = f.pairId;
    const pair = h('td'), card = h('td'), issue = h('td'), when = f.verifiedAt || f.landedAt || f.filedAt;
    if (many) pair.append(S.ctx.tag(x.repo));
    pair.append(h('code', 'sh-key', f.pairId));
    card.append(said(h('span', 'sh-row-title'), findingTitle(f), x), h('code', 'sh-at', locations(f)));
    meta.append(S.ctx.chip(f.status || 'Filed', filedTone(f.status)), S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)));
    if (f.needsRereview) meta.append(S.ctx.chip('Needs re-review', 'warn'));
    if (f.filedIssue !== null && f.filedIssue !== undefined) {
      issue.append(typeof f.filedIssue === 'number'
        ? T.named('issue', `#${f.filedIssue}`, x.repoUrl ? `${x.repoUrl}/issues/${f.filedIssue}` : undefined)
        : T.named('card', String(f.filedIssue)));
    }
    if (typeof f.landedSha === 'string' && f.landedSha) meta.append(S.ctx.chip(`landed ${f.landedSha.slice(0, 7)}`, 'quiet'));
    if (typeof f.verifiedSha === 'string' && f.verifiedSha) {
      meta.append(S.ctx.chip(`${f.status === 'Verified' ? 'verified' : 'checked'} ${f.verifiedSha.slice(0, 7)}`, 'quiet'));
    }
    if (f.verifyReason) meta.append(said(h('p', 'sh-fix'), f.verifyReason, x));
    if (f.rereviewReason) meta.append(said(h('p', 'why-block'), f.rereviewReason, x));
    card.append(inst.nav.evidence(x, f));
    li.append(pair, card, issue, meta);
    li.appendChild(h('td')).append(when ? S.ctx.since(when, ' ago') : NOT_READ);
    return li;
  }

  return { dismissedRowEl, filedTable };
});
