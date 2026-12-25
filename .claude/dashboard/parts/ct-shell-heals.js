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
  const auditCount = (key) => (x) => {
    const audits = healsLists(x)?.map((r) => obj(r[key])).filter(Boolean);
    if (!audits?.length) return null;
    if (audits.some((s) => obj(s.run) && (s.run.state === 'running' || s.run.state === 'queued'))) return 'LIVE';
    return audits.reduce((n, s) => n + (Number.isInteger(s.openTotal) && s.openTotal >= 0
      ? s.openTotal : Array.isArray(s.open) ? s.open.filter(obj).length : 0), 0);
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
    ssot: auditCount('ssot'),
    fallbacks: auditCount('fallbacks'),
    guards: auditCount('guards'),
    tools: (x) => {
      const ls = healsLists(x);
      return ls && ls.some((r) => (obj(r.check) && r.check.state === 'running') || (obj(r.fix) && r.fix.state === 'running')) ? 'LIVE' : null;
    },
    dropped: (x) => {
      const ls = healsLists(x);
      return ls ? ls.reduce((n, r) => n + droppedCount(r), 0) : null;
    },
  };
  return { figures, droppedCount };
};
