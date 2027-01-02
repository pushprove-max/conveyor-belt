// SPDX-License-Identifier: Apache-2.0
// What the Board (app.js and its parts), the standalone Terminal page (terminal-alert.js, which has no app.js) and the
// Pulse hook (hooks/units-actions.tsx) share, with no page (DASH_SHARED on globalThis and window). index.html,
// pulse.html and terminal.html load it before app.js and its parts.
(() => {
  'use strict';

  // How long a two-click confirmation waits for its second press unless a caller sets an override.
  const ARM_MS = 5000;

  // The icon of each tone: a status is never colour alone.
  const TONE_ICONS = Object.freeze({
    ok: 'M5 12.5l4.5 4.5L19 7', warn: 'M12 4l9 16H3zM12 10v4M12 17h.01', bad: 'M12 3a9 9 0 100 18 9 9 0 000-18zM9 9l6 6M15 9l-6 6',
    info: 'M12 3a9 9 0 100 18 9 9 0 000-18zM12 11v5M12 8h.01',
  });

  const isObj = (v) => Boolean(v) && typeof v === 'object' && !Array.isArray(v);
  const nonNegInt = (v) => typeof v === 'number' && Number.isInteger(v) && v >= 0;
  // Compact active Self-heals counts attached to a cut declined snapshot (dashboard_server_feed.py heals_summary):
  // {active, byRepo: {repo: count}}. Null when absent or of another shape (an older server's cut snapshot).
  function healsSummary(d) {
    const s = isObj(d) ? d.healsSummary : null;
    if (!isObj(s) || !nonNegInt(s.active) || !isObj(s.byRepo)) return null;
    for (const v of Object.values(s.byRepo)) if (!nonNegInt(v)) return null;
    return s;
  }
  // Active count from d's healsSummary for one project (repo) or the whole host (falsy repo); null with no valid summary.
  function healsSummaryCount(d, repo) {
    const s = healsSummary(d);
    if (!s) return null;
    if (!repo) return s.active;
    return Object.prototype.hasOwnProperty.call(s.byRepo, repo) ? s.byRepo[repo] : 0;
  }

  // A part with only the rows of one project, or with each project's rows together: every list in it whose items all
  // name their project (repo) is filtered, then sorted by project, the order inside a project kept. A part's byRepo
  // ({repo: fields}) holds what is one project's where the part itself holds the sum of all (the belt's cap): filtered,
  // the part carries that project's.
  function byProject(d, repo, sort) {
    if (Array.isArray(d)) {
      let a = d.map((x) => byProject(x, repo, sort));
      if (a.length && a.every((x) => x && typeof x === 'object' && typeof x.repo === 'string')) {
        if (repo) a = a.filter((x) => x.repo === repo);
        if (sort) a = a.map((x, i) => [x, i]).sort((x, y) => (x[0].repo < y[0].repo ? -1 : x[0].repo > y[0].repo ? 1 : x[1] - y[1])).map((x) => x[0]);
      }
      return a;
    }
    if (!d || typeof d !== 'object') return d;
    const o = {};
    Object.keys(d).forEach((k) => { o[k] = k === 'byRepo' ? d[k] : byProject(d[k], repo, sort); });
    const hs = repo ? healsSummary(d) : null;
    if (hs) o.healsSummary = { active: healsSummaryCount(d, repo), byRepo: hs.byRepo };
    const forRepo = repo && d.byRepo && typeof d.byRepo === 'object' && Object.prototype.hasOwnProperty.call(d.byRepo, repo) ? d.byRepo[repo] : null;
    return forRepo && typeof forRepo === 'object' ? Object.assign(o, forRepo) : o;
  }

  // The host's projects, in its order, as the machine part's data (d) names them; and the one project an address asks for
  // (its ?project=, p), or null when the host does not have it (one since removed): every project is then shown.
  const reposOf = (d) => (isObj(d) && Array.isArray(d.repos) ? d.repos.filter((r) => typeof r === 'string') : []);
  const projectIn = (d, p) => (p && reposOf(d).includes(p) ? p : null);

  const SHARED = Object.freeze({ ARM_MS, TONE_ICONS, isObj, healsSummary, healsSummaryCount, byProject, reposOf, projectIn });
  globalThis.DASH_SHARED = SHARED;
  if (typeof window !== 'undefined' && window !== globalThis) window.DASH_SHARED = SHARED;
})();
