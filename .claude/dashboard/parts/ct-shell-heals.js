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
  const auditLive = (s) => Boolean(obj(s.run) && (s.run.state === 'running' || s.run.state === 'queued'));
  const auditSummary = (x, key) => {
    const audits = healsLists(x)?.map((r) => obj(r[key])).filter(Boolean);
    if (!audits?.length) return null;
    return { live: audits.some(auditLive), open: audits.reduce((n, s) => n + auditOpen(s), 0) };
  };
  const auditsTotal = (x) => {
    const ls = healsLists(x);
    if (!ls?.length) return null;
    let seen = false, live = false, open = 0;
    for (const key of auditKeys()) {
      const sum = auditSummary(x, key);
      if (!sum) continue;
      seen = true;
      if (sum.live) live = true;
      open += sum.open;
    }
    if (!seen) return null;
    return live ? 'LIVE' : open;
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
