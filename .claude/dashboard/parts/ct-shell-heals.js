// SPDX-License-Identifier: Apache-2.0
// Self-heals ribbon figures for ct-shell-rules.js, scoped to the selected project.
window.CT_SHELL_HEALS = (obj) => {
  'use strict';
  const healsLists = (x) => {
    const d = obj(x.read('declined'));
    return d && Array.isArray(d.heals) ? d.heals.filter((r) => obj(r) && (!x.one || r.repo === x.one)) : null;
  };
  // Exact dropped count of one selfheals list entry: uses droppedTotal when it is a non-negative integer, else falls
  // back to counting dropped entries with a dropped object (older snapshots).
  const droppedCount = (r) => (obj(r) && Number.isInteger(r.droppedTotal) && r.droppedTotal >= 0
    ? r.droppedTotal
    : (obj(r) && Array.isArray(r.dropped) ? r.dropped.filter((e) => obj(e) && e.dropped).length : 0));
  const auditRegistry = () => {
    const raw = Array.isArray(window.DASH_APP?.codeAudits)
      ? window.DASH_APP.codeAudits
      : Array.isArray(window.DASH_CODE_AUDITS) ? window.DASH_CODE_AUDITS : [];
    return raw.filter((e) => obj(e) && typeof e.key === 'string' && e.key);
  };
  const auditKeys = () => auditRegistry().map((e) => e.key);
  const auditOpen = (s) => (Number.isInteger(s.openTotal) && s.openTotal >= 0
    ? s.openTotal : Array.isArray(s.open) ? s.open.filter(obj).length : 0);
  const liveOf = (repo, key, run) => Boolean(obj(run) && (run.state === 'running' || run.state === 'queued')
    && !window.DASH_APP?.auditStart?.endedRun?.(repo, key, run.id));
  const patternOpen = (s) => {
    const l = obj(s.latest);
    if (!l || !Array.isArray(l.patterns)) return 0;
    const shut = new Set((Array.isArray(s.patterns) ? s.patterns : [])
      .filter((x) => obj(x) && ['closed', 'landed', 'dismissed', 'filed'].includes(x.status))
      .map((x) => x.id));
    return l.patterns.filter((p) => obj(p) && typeof p.id === 'string' && !shut.has(p.id)).length;
  };
  const auditSummary = (x, key) => {
    const isPattern = key === 'patterns';
    const rows = healsLists(x)?.filter((r) => obj(isPattern ? r.patternScan : r[key]));
    if (!rows?.length) return null;
    const sumApi = window.DASH_APP?.auditStart?.summaryOf;
    let live = false, open = 0, updating = false;
    for (const r of rows) {
      const raw = isPattern ? r.patternScan : r[key];
      const over = typeof sumApi === 'function' ? sumApi(r.repo, key, raw) : null;
      const rowLive = over ? over.live : liveOf(r.repo, key, isPattern ? raw.running : raw.run);
      if (rowLive) live = true;
      if (over && over.open !== undefined) {
        if (over.open === null) updating = true;
        else open += over.open;
      } else {
        const src = over?.source || raw;
        open += isPattern ? patternOpen(src) : auditOpen(src);
      }
    }
    return { live, open: updating ? null : open };
  };
  const auditsTotal = (x) => {
    const ls = healsLists(x);
    if (!ls?.length) return null;
    let seen = false, live = false, open = 0, updating = false;
    for (const key of auditKeys()) {
      const sum = auditSummary(x, key);
      if (!sum) continue;
      seen = true;
      if (sum.live) live = true;
      else if (sum.open === null) updating = true;
      else open += sum.open;
    }
    if (!seen) return null;
    return live ? 'LIVE' : (updating ? '…' : open);
  };
  const figures = {
    areas: (x) => {
      const ls = healsLists(x);
      if (!ls) return null;
      const seen = new Set();
      ls.forEach((r) => (Array.isArray(r.entries) ? r.entries : []).forEach((e) => { if (obj(e)) seen.add(`${r.repo}|${e.area || ''}`); }));
      return seen.size;
    },
    entries: (x) => {
      const c = x.count('selfheals');
      if (c !== null) return c;
      const ls = healsLists(x);
      return ls ? ls.reduce((n, r) => n + (Array.isArray(r.entries) ? r.entries.filter(obj).length : 0), 0) : null;
    },
    docs: (x) => {
      const ls = healsLists(x);
      return ls ? ls.reduce((n, r) => n + (obj(r.docs) && Array.isArray(r.docs.entries) ? r.docs.entries.filter(obj).length : 0), 0) : null;
    },
    audits: auditsTotal,
    tools: (x) => {
      const ls = healsLists(x);
      return ls && ls.some((r) => (obj(r.check) && r.check.state === 'running') || (obj(r.fix) && r.fix.state === 'running')) ? 'LIVE' : null;
    },
    dropped: (x) => {
      const ls = healsLists(x);
      return ls ? ls.reduce((n, r) => n + droppedCount(r), 0) : null;
    },
  };
  return { figures, droppedCount, auditRegistry, auditKeys, auditSummary };
};
