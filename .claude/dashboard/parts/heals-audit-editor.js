// SPDX-License-Identifier: Apache-2.0
// Card editor, filing buttons, and dismiss drawer shared by Code Audits (parts/heals-codeaudit.js).
// Loaded right before parts/heals-codeaudit.js (panels/index.js).
window.DASH_APP.part('heals-audit-editor', ({
  inst, cardFileInfo, draftOf, titleMax, bodyMax, whyMax, filePrio,
  defaultPrio, rankOf, PRIOS, draftKey, actionsOf,
}) => {
  const noCardHint = (info) => info?.needsRereview ? 'Re-review required before filing this finding.' : `Run a new ${inst.cfg.name} audit to attach a card number before filing.`;

  // In the card's editor, or in the card's own row of buttons (cfg.cardActions).
  function fileActsEl(x, f, info) {
    const { S, h } = inst.deps;
    const acts = h('div', 'sh-acts'), held = h('button', 'btn', 'File held'), queue = h('button', 'btn btn-primary', 'File & queue');
    [['held', held, 'Click again to file held'], ['queue', queue, 'Click again to file and queue']].forEach(([mode, b, ask]) => {
      if (mode === 'queue' && inst.cfg.forceHeld) return;
      acts.append(b);
      b.type = 'button'; b.dataset.act = `${inst.cfg.prefix}-file-${mode}`; b.dataset.key = `file:${mode}:${f.pairId}`;
      b.dataset.focus = actionsOf(inst).fileFocus(x.repo, f.pairId, mode); b.disabled = inst.ui.busy || !info.canFile;
      if (!info.canFile) b.title = noCardHint(info);
      S.ctx.twice(b, 'spend', ask, () => actionsOf(inst).fileOne(x.repo, f.pairId, mode, b));
    });
    if (f.forceHeld) queue.disabled = true;
    return acts;
  }

  function editorEl(x, f, run) {
    const { h } = inst.deps;
    const info = cardFileInfo(f, run), d = draftOf(inst, x.repo, f, info), sec = h('div', 'sh-ssot-editor');
    sec.append(h('h5', 'sh-label', 'Review & edit card'));
    const lt = h('label', 'sh-sheet-field', 'Title'), ti = h('input', 'sh-search sh-ssot-title-in');
    ti.type = 'text'; ti.maxLength = titleMax(); ti.value = d.title; ti.dataset.act = `${inst.cfg.prefix}-edit-title`; ti.dataset.focus = `${inst.cfg.prefix}-title:${f.pairId}`;
    ti.addEventListener('input', () => { d.title = ti.value; });
    lt.append(ti);
    const lp = h('label', 'sh-sheet-field', 'Priority'), ps = h('select', 'sh-sort sh-ssot-prio');
    ps.dataset.act = `${inst.cfg.prefix}-edit-prio`; ps.dataset.focus = `${inst.cfg.prefix}-prio:${f.pairId}`;
    const { prio, auto } = filePrio(inst, f, d);
    const option = (value, label, on) => { const o = h('option', null, label); o.value = value; o.selected = on; ps.append(o); };
    if (inst.cfg.expires?.(f)) option('', `Automatic (${defaultPrio(inst, rankOf(inst, f))})`, auto);
    PRIOS.forEach((p) => option(p, p, !auto && prio === p));
    ps.addEventListener('change', () => { d.prio = ps.value; d.picked = ps.value !== ''; });
    lp.append(ps);
    const lb = h('label', 'sh-sheet-field', 'Body'), ta = h('textarea', 'sh-search sh-ssot-body-in');
    ta.rows = 6; ta.maxLength = bodyMax(); ta.value = d.body; ta.dataset.act = `${inst.cfg.prefix}-edit-body`; ta.dataset.focus = `${inst.cfg.prefix}-body:${f.pairId}`;
    ta.addEventListener('input', () => { d.body = ta.value; });
    lb.append(ta);
    if (info.bodyCut) {
      ti.readOnly = ta.readOnly = true;
      sec.append(h('p', 'sh-hint', 'The Board shows only part of the body. Filing uses the full original title and body.'));
    }
    sec.append(lt, lp, lb);
    if (!inst.cfg.cardActions) sec.append(fileActsEl(x, f, info));
    if (f.forceHeld) sec.append(h('p', 'sh-hint', 'This change relaxes a guard. File it held for owner approval.'));
    if (!info.canFile) sec.append(h('p', 'sh-hint', noCardHint(info)));
    return sec;
  }

  function dismissEl(x, f) {
    const { h } = inst.deps;
    const box = h('details', 'vfy-drawer'), bar = h('div', 'vfy-dismiss-bar'), k = draftKey(x.repo, f.pairId);
    const inp = h('input', 'sh-search sh-ssot-why-in');
    inp.type = 'text'; inp.maxLength = whyMax(); inp.value = inst.ui.reasons.get(k) || '';
    inp.placeholder = `Why this ${inst.cfg.finding} is intentional (one line)`;
    inp.dataset.act = `${inst.cfg.prefix}-dismiss-why`; inp.dataset.focus = `${inst.cfg.prefix}-why:${f.pairId}`;
    inp.setAttribute('aria-label', `Reason this ${inst.cfg.finding} is intentional`);
    inp.addEventListener('input', () => { inst.ui.reasons.set(k, inp.value); });
    const btn = h('button', 'btn btn-quiet', 'Dismiss as intentional');
    btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-dismiss`; btn.dataset.focus = actionsOf(inst).dismissFocus(x.repo, f.pairId); btn.disabled = inst.ui.busy;
    btn.addEventListener('click', (ev) => { if (btn.disabled || ev.currentTarget?.dataset?.afRetry) return; actionsOf(inst).dismissFinding(x.repo, f.pairId, btn); });
    const cancel = h('button', 'btn btn-quiet', 'Cancel');
    cancel.type = 'button';
    cancel.addEventListener('click', () => { box.open = false; });
    bar.append(inp, btn, cancel);
    box.append(h('summary', null, 'Dismiss'), bar);
    return box;
  }

  return { editorEl, fileActsEl, dismissEl };
});
