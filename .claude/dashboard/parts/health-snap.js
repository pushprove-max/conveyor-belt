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
    return { faults, badge: faults + warnings,
      heading: `Health Checks (${faults} fault${faults === 1 ? '' : 's'} · ${warnings} warning${warnings === 1 ? '' : 's'} · ${fine} fine)` };
  }

  // An expired login (HTTP 401) must always surface even when its cached reading is still recent.
  const isAuthError = (error) => typeof error === 'string' && /^HTTP 401\b/.test(error);

  // limits has one reading per project. Match readings with the same email across machines; without an email, match
  // only the same login name on the same machine.
  function accounts(d, projects, oldReading) {
    const groups = [], uses = { build: 'build and fix', review: 'reviews' };
    const host = d.host.local ? null : d.host.name;
    // The implicit default folder (~/.claude, alias null) is kept distinct from a literal account named "default".
    const aliasesOf = (item) => {
      const listed = Array.isArray(item.listedAs) ? item.listedAs.filter((n) => typeof n === 'string' && n) : [];
      const name = typeof item.name === 'string' && item.name ? item.name : null;
      const base = item.default === true
        ? [null, ...listed, ...(name && name !== 'default' ? [name] : [])]
        : [name, ...listed];
      return [...new Set(base)];
    };
    const hasLogin = (g, item) => {
      const names = aliasesOf(item);
      return g.logins.some((l) => l.machine === item.machine && (l.aliases || [l.name]).some((n) => names.includes(n)));
    };
    const mergeLogin = (logins, lg) => {
      const names = lg.aliases || [lg.name];
      const existing = logins.find((x) => x.machine === lg.machine && (x.aliases || [x.name]).some((n) => names.includes(n)));
      if (!existing) logins.push(lg);
      else existing.aliases = [...new Set([...(existing.aliases || [existing.name]), ...names])];
    };
    const add = ({ error, ...item }, project = false) => {
      const byEmail = item.email ? groups.find((g) => g.email === item.email) : null;
      const byLogin = groups.find((g) => hasLogin(g, item) && (!item.email || !g.email || g.email === item.email));
      let group;
      if (byEmail && byLogin && byEmail !== byLogin) {
        // Merge a signed-out login that lost its email into the matching email row so neither stays on a second row.
        for (const lg of byLogin.logins) mergeLogin(byEmail.logins, lg);
        byEmail.errors.push(...byLogin.errors);
        byLogin.seats.forEach((s) => byEmail.seats.add(s));
        byLogin.guards.forEach((gd) => byEmail.guards.add(gd));
        if (byLogin.hasLimit) byEmail.hasLimit = true;
        if (byLogin.cards) byEmail.cards = true;
        else if (byLogin.cards == null && byEmail.cards === false) byEmail.cards = null;
        if (byLogin.others === true) byEmail.others = true;
        if (Number.isFinite(byLogin.usedPct) && (!Number.isFinite(byEmail.usedPct)
            || (byLogin.readAt && (!byEmail.readAt || Date.parse(byLogin.readAt) > Date.parse(byEmail.readAt))))) {
          byEmail.readAt = byLogin.readAt;
          byEmail.usedPct = byLogin.usedPct;
          if (Number.isFinite(byLogin.fiveHourPct) || byLogin.fiveHourPct === null) byEmail.fiveHourPct = byLogin.fiveHourPct;
          if (byLogin.resetsAt) byEmail.resetsAt = byLogin.resetsAt;
        }
        groups.splice(groups.indexOf(byLogin), 1);
        group = byEmail;
      } else {
        group = byEmail || byLogin;
      }
      if (!group) {
        group = { ...item, logins: [], errors: [], hasLimit: false, seats: new Set(), guards: new Set() };
        groups.push(group);
      }
      mergeLogin(group.logins, { machine: item.machine, name: item.name, aliases: aliasesOf(item) });
      if (!group.email && item.email) group.email = item.email;
      if (project) group.hasLimit = true;
      // A failed refresh leaves this login usable while its own reading is fresh, except an expired login (HTTP 401).
      if (error && (isAuthError(error) || !Number.isFinite(item.usedPct) || oldReading(item.readAt))) {
        group.errors.push({ name: item.name, machine: item.machine, error });
      }
      if (item.cards) group.cards = true;
      else if (!project && item.cards == null && group.cards === false) group.cards = null;
      if (item.others === true) group.others = true;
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
    const listIn = Array.isArray(d.accounts?.list) ? d.accounts.list : [];
    const hasLocalLogin = listIn.some((a) => a && a.machine == null);
    for (const a of listIn) add(a);
    const limitsIn = Array.isArray(d.limits) ? d.limits : [];
    for (const l of limitsIn) {
      if (!l || typeof l !== 'object') continue;
      const a = add({ machine: host, name: l.account || 'default', default: !l.account, email: l.email, usedPct: l.pct, readAt: l.readAt }, true);
      for (const seat of Array.isArray(l.uses) ? l.uses : []) a.seats.add(`cards of ${l.repo}: ${uses[seat] || seat}`);
      const guard = window.CT_SHELL.weeklyGuard(l.repo, projects);
      if (guard !== null) a.guards.add(guard);
    }
    const hl = d.limit;
    if (hl && typeof hl === 'object' && Number.isFinite(hl.usedPct)) {
      const hlEmail = typeof hl.account?.email === 'string' && hl.account.email ? hl.account.email : null;
      const covered = hlEmail ? groups.some((g) => g.email === hlEmail) : hasLocalLogin;
      if (!covered && (hlEmail || limitsIn.length || groups.length)) {
        add({ machine: null, name: 'default', default: true, email: hlEmail, usedPct: hl.usedPct, resetsAt: hl.resetsAt, readAt: hl.readAt, fiveHourPct: hl.fiveHour?.usedPct });
      }
    }
    return groups;
  }
  const accountTitle = (a, many, here) => (!many ? 'Claude limit'
    : a.email ? `Claude limit (${a.email})`
      : `Claude limit (${a.name}${a.machine ? ` on ${a.machine}` : here ? '' : ' on this machine'})`);
  const accountErrors = (a, used) => {
    const multi = new Set(a.logins.map((l) => l.machine)).size > 1;
    return a.errors.map(({ name, machine, error }) => {
      const where = machine || 'this machine';
      return { label: name !== a.name || used || multi ? `${multi ? `${name} on ${where}` : name}: Not read` : null, where, error };
    });
  };
  const cliCards = (rows) => {
    const list = (Array.isArray(rows) ? rows : []).filter((r) => r && (r.cli === 'codex' || r.cli === 'antigravity'));
    const cxCount = list.filter((r) => r.cli === 'codex').length;
    const agCount = list.filter((r) => r.cli === 'antigravity').length;
    return list.map((r) => ({
      cli: r.cli,
      title: r.cli === 'codex' ? (cxCount > 1 && r.account ? `Codex limit (${r.account})` : 'Codex limit')
        : agCount > 1 && r.group ? `Antigravity limit (${r.group})` : 'Antigravity limit',
      pct: typeof r.week?.pct === 'number' && Number.isFinite(r.week.pct) ? Math.round(r.week.pct) : null,
      fiveHourPct: typeof r.five?.pct === 'number' && Number.isFinite(r.five.pct) ? Math.round(r.five.pct) : null,
      resetsAt: r.week?.reset || null, readAt: r.readAt || null, error: r.error || null,
      detail: [r.group, ...(Array.isArray(r.names) ? r.names : [])].filter(Boolean).join(' · '),
    }));
  };
  const cliCardView = (c, hasAge, failed, when, oldNext) => {
    const hasFive = Number.isFinite(c.fiveHourPct), hasAny = c.pct !== null || hasFive;
    const stats = [
      c.pct !== null ? `7d: ${c.pct}%` : null,
      hasFive ? `5h: ${c.fiveHourPct}%` : null,
      c.resetsAt ? `Resets at ${when(c.resetsAt)}` : null,
    ].filter(Boolean);
    const chip = !hasAny ? ['Not read', 'warn']
      : [hasAge || failed ? 'Old reading' : c.pct !== null ? `${c.pct}% used` : `${c.fiveHourPct}% (5h)`, (c.pct ?? c.fiveHourPct) >= 90 || hasAge || failed ? 'warn' : 'quiet'];
    const shownPct = c.pct !== null ? c.pct : c.fiveHourPct;
    const barLabel = `${shownPct} percent of the ${c.title}${c.pct !== null ? '' : ' five-hour limit'} used`;
    const next = c.cli === 'codex' ? "Pick another reviewer on the Rules tab, or wait for Codex's reset."
      : hasAge || failed || !hasAny ? oldNext : "Wait for Antigravity's reset, or pick another model on the Rules tab.";
    return { hasAny, stats, chip, shownPct, barLabel, next };
  };
  window.DASH_APP.part('health-snap', () => ({ oldMs, installedCode, guardRow, counts, isAuthError, accounts, accountTitle, accountErrors, cliCards, cliCardView }));
})();
