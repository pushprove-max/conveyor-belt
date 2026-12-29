// SPDX-License-Identifier: Apache-2.0
// The age past which the Health panel (panels/health.js, which asks for it by name: DASH_APP.use) shows a project's
// kept snapshot as Old, as data: oldMs(every, p95) in ms. every: the record's snapshotEvery, the seconds after
// snapshotAt that the live feed reads it again; p95: its snapshotBuildP95, the p95 of a snapshot build's total seconds on
// that host (times_p95(), conveyor/pylib/snapshot/facts.py; null with fewer than 5 builds). The next read is late after
// every plus two builds and the rest between them, at least 30 s; never under a minute. An every or a p95 that is not a
// number of seconds over 0 counts as none: 0 s (the Board's poll with no live feed gives no every, but the build time
// still counts), or 30 s for the build (#2950: builds of 102 s at the median showed Old on a healthy host while the
// limit counted 30 s for each).
// installedCode(update): the Dashboard code row of a Board the plugin installed, as data ({chip, tone, text}), from
// update.json's install (its version, or "install" when the folder names none); null for any other record, which the
// panel draws as a checkout's. The row has no Next step: no push of the project updates an installed Board (#3227).
(() => {
  'use strict';
  const secs = (x) => typeof x === 'number' && Number.isFinite(x) && x > 0;
  const oldMs = (every, p95) => {
    const builds = secs(p95) ? 2 * p95 + Math.min(300, 3 * p95) : 0;
    return Math.max(60, (secs(every) ? every : 0) + Math.max(30, builds)) * 1000;
  };
  const installedCode = (u) => (u && typeof u === 'object' && typeof u.install === 'string' && u.install
    ? { chip: 'Installed', tone: 'ok', text: u.install === 'install' ? "The Board runs from the plugin's install." : `The Board runs from the plugin's install ${u.install}.` }
    : null);
  const guardRow = (g) => {
    const chip = ({
      'no-subscription': 'No subscription', 'never-read': 'Never read', fresh: 'Fresh',
      'stale-held': 'Held until reset', 'reset-pending': 'Awaiting reading after reset', backoff: 'Waiting after 429',
    })[g?.state];
    if (typeof chip !== 'string') return null;
    return { chip, text: g.fiveHourAvailable ? 'Five-hour usage available' : 'Five-hour usage unavailable' };
  };
  function counts(levels) {
    const faults = levels.filter((n) => n === 0).length;
    const warnings = levels.filter((n) => n === 1).length;
    const fine = levels.length - faults - warnings;
    return { badge: faults + warnings,
      heading: `Health Checks (${faults} fault${faults === 1 ? '' : 's'} · ${warnings} warning${warnings === 1 ? '' : 's'} · ${fine} fine)` };
  }

  // limits has one reading per project. Match the host inventory by login, keeping local logins separate.
  function accounts(d, projects, oldReading) {
    const groups = [], uses = { build: 'build and fix', review: 'reviews' };
    const host = d.host.local ? null : d.host.name;
    const same = (a, b) => a.email && b.email ? a.email === b.email : a.name === b.name;
    const add = ({ error, ...item }, project = false) => {
      let group = groups.find((g) => g.machine === item.machine && same(g, item));
      if (!group) {
        group = { ...item, errors: [], hasLimit: false, seats: new Set(), guards: new Set() };
        groups.push(group);
      }
      if (!group.email && item.email) group.email = item.email;
      if (project) group.hasLimit = true;
      // A failed refresh leaves this login usable while its own reading is fresh.
      if (error && (!Number.isFinite(item.usedPct) || oldReading(item.readAt))) group.errors.push({ name: item.name, error });
      if (item.cards) group.cards = true;
      if (Number.isFinite(item.usedPct) && (!Number.isFinite(group.usedPct)
          || (item.readAt && (!group.readAt || Date.parse(item.readAt) > Date.parse(group.readAt))))) {
        group.readAt = item.readAt;
        group.usedPct = item.usedPct;
        // Project readings supply only weekly usage. Keep the latest login's other figures.
        if (!project) {
          group.fiveHourPct = item.fiveHourPct;
          group.resetsAt = item.resetsAt;
        }
      }
      if (Array.isArray(item.usedFor)) item.usedFor.forEach((seat) => group.seats.add(seat));
      return group;
    };
    for (const a of Array.isArray(d.accounts?.list) ? d.accounts.list : []) add(a);
    for (const l of Array.isArray(d.limits) ? d.limits : []) {
      if (!l || typeof l !== 'object') continue;
      const a = add({ machine: host, name: l.account || 'default', email: l.email, usedPct: l.pct, readAt: l.readAt }, true);
      for (const seat of Array.isArray(l.uses) ? l.uses : []) a.seats.add(`cards of ${l.repo}: ${uses[seat] || seat}`);
      const guard = window.CT_SHELL.weeklyGuard(l.repo, projects);
      if (guard !== null) a.guards.add(guard);
    }
    return groups;
  }
  window.DASH_APP.part('health-snap', () => ({ oldMs, installedCode, guardRow, counts, accounts }));
})();
