// SPDX-License-Identifier: Apache-2.0
// Audit model-chain resolution and Models drawer rendering shared by Code Audits (parts/heals-codeaudit.js).
// Loaded right before parts/heals-codeaudit.js (panels/index.js).
window.DASH_APP.part('heals-audit-models', ({ inst, isObj, redrawNow, actionsOf }) => {
  const mp = () => window.DASH_APP.use('model-picker');
  const catalogOf = (x) => (x && isObj(x.models) ? { models: x.models } : null);
  const snapAuditsSig = (x) => JSON.stringify(x && isObj(x.audits) ? [x.audits[inst.cfg.key] || null, x.audits.default || null] : null);

  function savedChainOf(x) {
    if (!x) return null;
    const sig = snapAuditsSig(x);
    const ov = inst.ui.savedOverrides.get(x.repo);
    if (ov) {
      if (ov.sig === sig) return ov.chain;
      inst.ui.savedOverrides.delete(x.repo);
    }
    if (!isObj(x.audits)) return null;
    return isObj(x.audits[inst.cfg.key]) ? x.audits[inst.cfg.key] : (isObj(x.audits.default) ? x.audits.default : null);
  }

  const savedSkepticOf = (x) => mp().savedSkepticOf(savedChainOf(x), x?.clis);
  const activeSkeptic = (x) => (x && inst.ui.skepticDrafts.has(x.repo) ? inst.ui.skepticDrafts.get(x.repo) : savedSkepticOf(x));

  function activeModelRows(x) {
    if (!x) return [];
    const draft = inst.ui.modelDrafts.get(x.repo);
    if (Array.isArray(draft)) return draft;
    return mp().savedChainToRows(savedChainOf(x), x.clis);
  }

  function modelsDrawerEl(x) {
    if (!x || !inst.ui.modelsOpen.has(x.repo)) return null;
    const picker = mp();
    const clis = x.clis;
    const catalog = catalogOf(x);
    const testsSeat = x.testsSeat || null;
    const saved = savedChainOf(x);
    const rows = activeModelRows(x);
    const sk = activeSkeptic(x);
    const ensureSk = () => {
      if (!inst.ui.skepticDrafts.has(x.repo)) {
        const eff = rows.length ? rows : [picker.rowFromSeat(testsSeat, clis)];
        const curSk = savedSkepticOf(x) || { enabled: false, ...picker.alternateRow(eff.map(picker.formatSpec), clis, catalog) };
        inst.ui.skepticDrafts.set(x.repo, { ...curSk });
      }
      return inst.ui.skepticDrafts.get(x.repo);
    };
    const ensureDraft = () => {
      if (!inst.ui.modelDrafts.has(x.repo)) {
        const curRows = activeModelRows(x);
        inst.ui.modelDrafts.set(x.repo, curRows.length ? curRows.map((r) => ({ ...r })) : [picker.rowFromSeat(testsSeat, clis)]);
      }
      return inst.ui.modelDrafts.get(x.repo);
    };
    return picker.renderAuditDrawer({
      h: inst.deps.h,
      prefix: inst.cfg.prefix,
      rows,
      hasSaved: Boolean(saved),
      skeptic: sk,
      testsSeat,
      clis,
      catalog,
      busy: inst.ui.busy,
      note: inst.ui.modelNotes.get(x.repo) || '',
      onChangeSkeptic: (patch, silent) => {
        inst.ui.auditConfirm?.reset();
        Object.assign(ensureSk(), patch);
        inst.ui.modelNotes.delete(x.repo);
        if (!silent) redrawNow(inst);
      },
      onChangeRow: (i, patchObj, silent) => {
        inst.ui.auditConfirm?.reset();
        const d = ensureDraft();
        d[i] = { ...d[i], ...patchObj };
        inst.ui.modelNotes.delete(x.repo);
        if (!silent) redrawNow(inst);
      },
      onAddFallback: () => {
        inst.ui.auditConfirm?.reset();
        const d = ensureDraft();
        if (d.length < picker.MAX_ROWS) d.push(picker.alternateRow(d.map(picker.formatSpec), clis, catalog));
        inst.ui.modelNotes.delete(x.repo);
        redrawNow(inst);
      },
      onRemoveFallback: (i) => {
        inst.ui.auditConfirm?.reset();
        const d = ensureDraft();
        d.splice(i, 1);
        inst.ui.modelNotes.delete(x.repo);
        redrawNow(inst);
      },
      onSaveDefault: () => actionsOf(inst).saveAuditDefault(x.repo, ensureDraft()),
      onResetDefault: () => actionsOf(inst).resetAuditDefault(x.repo),
      onDone: () => {
        inst.ui.modelsOpen.delete(x.repo);
        redrawNow(inst);
      },
    });
  }

  return {
    catalogOf,
    snapAuditsSig: (_inst, x) => snapAuditsSig(x),
    savedChainOf: (_inst, x) => savedChainOf(x),
    savedSkepticOf: (_inst, x) => savedSkepticOf(x),
    activeSkeptic,
    activeModelRows,
    modelsDrawerEl,
  };
});
