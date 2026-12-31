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
  const accountTitle = (a, many, here, showEmail = true) => (!many ? 'Claude limit'
    : showEmail && a.email ? `Claude limit (${a.email})`
      : `Claude limit (${a.name}${a.machine ? ` on ${a.machine}` : here ? '' : ' on this machine'})`);
  const accountErrors = (a, used) => {
    const multi = new Set(a.logins.map((l) => l.machine)).size > 1;
    return a.errors.map(({ name, machine, error }) => {
      const where = machine || 'this machine';
      return { label: name !== a.name || used || multi ? `${multi ? `${name} on ${where}` : name}: Not read` : null, where, error };
    });
  };
  const cliCards = (rows, showEmail = true) => {
    const list = (Array.isArray(rows) ? rows : []).filter((r) => r && (r.cli === 'codex' || r.cli === 'antigravity'));
    const cxCount = list.filter((r) => r.cli === 'codex').length;
    const agCount = list.filter((r) => r.cli === 'antigravity').length;
    let cxIdx = 0;
    return list.map((r) => {
      if (r.cli === 'codex') cxIdx += 1;
      const cxLabel = cxCount > 1 ? (showEmail && r.account ? r.account : !showEmail ? `account ${cxIdx}` : null) : null;
      return {
        cli: r.cli,
        title: r.cli === 'codex' ? (cxLabel ? `Codex limit (${cxLabel})` : 'Codex limit')
          : agCount > 1 && r.group ? `Antigravity limit (${r.group})` : 'Antigravity limit',
        pct: typeof r.week?.pct === 'number' && Number.isFinite(r.week.pct) ? Math.round(r.week.pct) : null,
        fiveHourPct: typeof r.five?.pct === 'number' && Number.isFinite(r.five.pct) ? Math.round(r.five.pct) : null,
        resetsAt: r.week?.reset || null, readAt: r.readAt || null, error: r.error || null,
        detail: [r.group, ...(Array.isArray(r.names) ? r.names : [])].filter(Boolean).join(' · '),
      };
    });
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
  const formatUntil = (val) => {
    if (typeof val === 'number' && Number.isFinite(val)) {
      const dt = new Date(val * 1000);
      if (Number.isNaN(dt.getTime())) return null;
      return `${String(dt.getHours()).padStart(2, '0')}:${String(dt.getMinutes()).padStart(2, '0')}`;
    }
    if (typeof val === 'string' && val.trim()) {
      const ms = Date.parse(val);
      if (Number.isNaN(ms)) return val.trim();
      const dt = new Date(ms);
      return `${String(dt.getHours()).padStart(2, '0')}:${String(dt.getMinutes()).padStart(2, '0')}`;
    }
    return null;
  };
  const statusChipOf = (raw, blocked, isLead, hasCreds, stateObj) => {
    if (stateObj && stateObj.why === 'login') return { label: 'Sign in needed', tone: 'bad', kind: 'login' };
    if (stateObj && stateObj.why === 'limit') {
      const until = formatUntil(stateObj.until || stateObj.resetAt);
      return { label: until ? `Limit until ${until}` : 'Rate limited', tone: 'warn', kind: 'limit' };
    }
    if (raw === 'sign in needed') return { label: 'Sign in needed', tone: 'bad', kind: 'login' };
    if (typeof raw === 'string' && raw.startsWith('limit until ')) return { label: raw.charAt(0).toUpperCase() + raw.slice(1), tone: 'warn', kind: 'limit' };
    if (raw === 'at guard' || blocked) return { label: 'At guard', tone: 'warn', kind: 'guard' };
    if (raw === 'in use' || isLead) return { label: 'In use', tone: 'ok', kind: 'in-use' };
    if (raw === 'ready') return { label: 'Ready', tone: 'info', kind: 'ready' };
    if (hasCreds === false) return { label: 'Sign in needed', tone: 'bad', kind: 'login' };
    return { label: raw === 'standby' ? 'Standby' : 'Standby', tone: 'quiet', kind: 'standby' };
  };
  const pctNum = (v) => (typeof v === 'number' && Number.isFinite(v) ? Math.max(0, Math.min(100, Math.round(v))) : null);
  const normalizeAcctName = (cli, raw) => {
    if (typeof raw !== 'string') return 'default';
    if (cli === 'codex' && raw.startsWith('codex:')) {
      const rest = raw.slice('codex:'.length);
      return rest || 'default';
    }
    return raw || 'default';
  };
  const guardFromRecords = (records, cli, projects) => {
    const out = { week: null, five: null };
    for (const r of Array.isArray(records) ? records : []) {
      const g = r && r.guard && typeof r.guard === 'object' ? r.guard : null;
      if (!g) continue;
      // Claude's weekly guard must come from the project's configured guard (never g.at, which falls back to guard5h/codexGuard).
      const w = cli === 'codex' ? g.codexAt : window.CT_SHELL?.weeklyGuard?.(r.repo, projects);
      const f = cli === 'codex' ? g.codexFiveHourAt : g.fiveHourAt;
      if (secs(w) && (out.week === null || w < out.week)) out.week = w;
      if (secs(f) && (out.five === null || f < out.five)) out.five = f;
    }
    return out;
  };
  const guardAcctsMap = (records) => {
    const map = new Map();
    for (const r of Array.isArray(records) ? records : []) {
      const list = Array.isArray(r?.guard?.accounts) ? r.guard.accounts : [];
      for (const a of list) {
        if (!a || typeof a !== 'object') continue;
        const cli = a.cli === 'codex' ? 'codex' : 'claude';
        const name = normalizeAcctName(cli, a.account);
        const key = `${cli}:${name.toLowerCase()}`;
        const prev = map.get(key);
        if (!prev || (a.status === 'in use' && prev.status !== 'in use')) map.set(key, { ...a, cli, name });
      }
    }
    return map;
  };
  const hostInfoOf = (d) => {
    const h = d && d.host && typeof d.host === 'object' ? d.host : {};
    if (h.local === true) return { hostLabel: h.name || 'local', hostKind: 'Local' };
    return { hostLabel: h.name || 'build host', hostKind: 'SSH' };
  };
  function cliAccountsView(d, projects, invAccounts, opts = {}) {
    const isAdmin = opts.isAdmin === true;
    const { hostLabel, hostKind } = hostInfoOf(d);
    const records = Array.isArray(d?.records) ? d.records : [];
    const gaMap = guardAcctsMap(records);
    const inv = invAccounts && typeof invAccounts === 'object' ? invAccounts : null;
    const lim = d?.limit && typeof d.limit === 'object' ? d.limit : {};
    const claudeGroups = accounts(d || { host: {} }, projects, () => false);
    const claudeGuards = guardFromRecords(records, 'claude', projects);
    const codexGuards = guardFromRecords(records, 'codex', projects);

    const buildRows = (cli, guards) => {
      const byName = new Map();
      const upsert = (name, patch) => {
        const key = name.toLowerCase();
        const cur = byName.get(key) || {
          cli, name, label: patch.label || (name === 'default' ? 'Default' : name), isDefault: name === 'default',
          dir: null, email: null, status: null, weeklyPct: null, fiveHourPct: null,
          resetsAt: null, fiveResetsAt: null, hasCreds: null, state: null, uses: [], until: null,
          guard: guards.week, guard5h: guards.five, authError: false, sig: null, unmapped: Boolean(patch.unmapped),
        };
        if (patch.dir && !cur.dir) cur.dir = patch.dir;
        if (isAdmin && patch.email && !cur.email) cur.email = patch.email;
        if (patch.sig && !cur.sig) cur.sig = patch.sig;
        if (patch.status && (!cur.status || cur.status === 'standby')) cur.status = patch.status;
        if (Number.isFinite(patch.weeklyPct)) cur.weeklyPct = pctNum(patch.weeklyPct);
        if (Number.isFinite(patch.fiveHourPct)) cur.fiveHourPct = pctNum(patch.fiveHourPct);
        if (patch.resetsAt && !cur.resetsAt) cur.resetsAt = patch.resetsAt;
        if (patch.fiveResetsAt && !cur.fiveResetsAt) cur.fiveResetsAt = patch.fiveResetsAt;
        if (typeof patch.hasCreds === 'boolean') cur.hasCreds = patch.hasCreds;
        if (patch.state) cur.state = patch.state;
        if (patch.until != null) cur.until = patch.until;
        if (patch.authError) cur.authError = true;
        if (Array.isArray(patch.uses)) {
          for (const u of patch.uses) {
            if (!u || cur.uses.includes(u)) continue;
            if (cur.uses.some((x) => x.endsWith(`: ${u}`) || x.endsWith(` ${u}`))) continue;
            cur.uses.push(u);
          }
        }
        byName.set(key, cur);
      };
      if (cli === 'claude') {
        for (const g of claudeGroups) {
          const name = g.name || 'default';
          const authErr = g.errors.some((e) => isAuthError(e.error));
          upsert(name, {
            dir: name === 'default' ? '~/.claude' : `~/.claude-${name}`,
            email: g.email || null,
            weeklyPct: g.usedPct,
            fiveHourPct: g.fiveHourPct,
            resetsAt: g.resetsAt || null,
            uses: [...g.seats],
            authError: authErr,
          });
        }
      }
      for (const ga of gaMap.values()) {
        if (ga.cli !== cli) continue;
        upsert(ga.name, {
          dir: ga.name === 'default' ? (cli === 'claude' ? '~/.claude' : '~/.codex') : `~/.${cli}-${ga.name}`,
          email: ga.email || null,
          sig: typeof ga.sig === 'string' && ga.sig ? ga.sig : null,
          status: ga.status || null,
          weeklyPct: ga.pct,
          fiveHourPct: ga.fiveHourPct,
          resetsAt: ga.resetsAt || null,
          fiveResetsAt: ga.fiveHourResetsAt || null,
          uses: ga.uses,
          until: ga.until ?? null,
        });
      }
      for (const ent of Array.isArray(inv?.[cli]) ? inv[cli] : []) {
        if (!ent || typeof ent.name !== 'string') continue;
        upsert(ent.name, {
          dir: ent.configDir || ent.home || null,
          sig: typeof ent.sig === 'string' && ent.sig ? ent.sig : null,
          hasCreds: typeof ent.hasCredentials === 'boolean' ? ent.hasCredentials : undefined,
          state: ent.state || null,
        });
      }
      if (cli === 'codex') {
        // Real limit.codexAccounts[].account holds an email or accountId, never a host alias.
        // Match by sig first, then by exact existing host alias (or the sole row when unambiguous).
        const cxList = Array.isArray(lim.codexAccounts) && lim.codexAccounts.length
          ? lim.codexAccounts
          : (lim.codex && typeof lim.codex === 'object' ? [lim.codex] : []);
        let unmappedIdx = 0;
        for (const cx of cxList) {
          if (!cx || typeof cx !== 'object') continue;
          const cxSig = typeof cx.sig === 'string' && cx.sig ? cx.sig : null;
          const rawAcct = typeof cx.account === 'string' && cx.account.trim() ? cx.account.trim() : null;
          let target = cxSig ? Array.from(byName.values()).find((r) => r.sig && r.sig === cxSig) : null;
          if (!target && rawAcct && !rawAcct.includes('@')) {
            const norm = normalizeAcctName('codex', rawAcct).toLowerCase();
            target = byName.get(norm) || null;
            if (!target && norm === 'default') {
              upsert('default', { dir: '~/.codex' });
              target = byName.get('default');
            }
          }
          if (!target && cxList.length === 1 && byName.size === 1) {
            target = byName.values().next().value;
          }
          const email = rawAcct && rawAcct.includes('@') ? rawAcct : null;
          const patch = {
            email,
            weeklyPct: cx.usedPct,
            fiveHourPct: cx.fiveHour?.usedPct,
            resetsAt: cx.resetsAt || null,
            fiveResetsAt: cx.fiveHour?.end || null,
            authError: isAuthError(cx.error),
          };
          if (target) {
            upsert(target.name, patch);
          } else {
            unmappedIdx += 1;
            const key = `codex-reading-${unmappedIdx}`;
            upsert(key, { ...patch, label: `Codex account ${unmappedIdx}`, unmapped: true });
          }
        }
      }
      if (!byName.size) {
        upsert('default', { dir: cli === 'claude' ? '~/.claude' : '~/.codex' });
      }
      return Array.from(byName.values()).map((row) => {
        const wBlocked = row.guard !== null && row.weeklyPct !== null && row.weeklyPct >= row.guard;
        const fBlocked = row.guard5h !== null && row.fiveHourPct !== null && row.fiveHourPct >= row.guard5h;
        const stObj = row.state || (row.authError ? { why: 'login' } : null);
        const chip = statusChipOf(row.status, wBlocked || fBlocked, row.status === 'in use', row.hasCreds, stObj);
        return {
          ...row,
          email: isAdmin ? row.email : null,
          chip,
          canSignIn: isAdmin && !row.unmapped,
          canRemove: isAdmin && !row.isDefault && !row.unmapped,
        };
      });
    };

    const claudeRows = buildRows('claude', claudeGuards);
    const codexRows = buildRows('codex', codexGuards);
    const agInv = Array.isArray(inv?.antigravity) ? inv.antigravity[0] : null;
    const ocInv = Array.isArray(inv?.opencode) ? inv.opencode[0] : null;
    const agErr = isAuthError(lim.antigravity?.error);
    const agChip = statusChipOf(agErr ? 'sign in needed' : null, false, false, agInv?.hasCredentials, agInv?.state || (agErr ? { why: 'login' } : null));
    const ocChip = statusChipOf(null, false, false, ocInv?.hasCredentials, ocInv?.state || null);
    const singleChip = (chip, hasAny) => (chip.kind === 'login' || chip.kind === 'limit' ? chip
      : hasAny === false ? { label: 'Not signed in', tone: 'warn', kind: 'login' } : { label: 'Signed in', tone: 'info', kind: 'ok' });
    const agFinal = singleChip(agChip, lim.antigravity ? !agErr : agInv?.hasCredentials);
    const ocFinal = singleChip(ocChip, ocInv?.hasCredentials);

    const poolSummary = (rows) => {
      const inUse = rows.find((r) => r.chip.kind === 'in-use');
      if (inUse) return { label: `Active · ${inUse.name}`, tone: 'ok', sub: rows.filter((r) => r.weeklyPct !== null).map((r) => `${r.name} (${r.weeklyPct}% wk)`).join(' → ') || `${rows.length} account${rows.length === 1 ? '' : 's'}` };
      const ready = rows.filter((r) => r.chip.kind === 'ready' || r.chip.kind === 'standby');
      if (ready.length) return { label: `${ready.length} ready`, tone: 'ok', sub: ready.map((r) => r.name).join(' · ') };
      const needLogin = rows.some((r) => r.chip.kind === 'login');
      if (needLogin) return { label: 'Sign in needed', tone: 'bad', sub: 'No usable account in pool' };
      return { label: 'Limited', tone: 'warn', sub: 'Waiting for reset' };
    };

    const clSum = poolSummary(claudeRows);
    const cxSum = poolSummary(codexRows);
    const singleBad = agFinal.kind === 'login' || ocFinal.kind === 'login';
    const kpis = [
      { label: 'Claude pool', chip: { label: clSum.label, tone: clSum.tone }, sub: clSum.sub },
      { label: 'Codex pool', chip: { label: cxSum.label, tone: cxSum.tone }, sub: cxSum.sub },
      { label: 'Antigravity & OpenCode', chip: { label: singleBad ? 'Action needed' : 'Signed in', tone: singleBad ? 'warn' : 'info' }, sub: 'Single host login each' },
      { label: 'Credential boundary', chip: { label: 'Build host only', tone: 'quiet' }, sub: 'Zero secrets in Board logs or records' },
    ];
    return {
      hostLabel,
      hostKind,
      kpis,
      groups: [
        { cli: 'claude', label: 'Claude', sub: 'Multi-account pool (CLAUDE_CONFIG_DIR)', multi: true, rows: claudeRows, addLabel: '+ Add Claude account' },
        { cli: 'codex', label: 'Codex', sub: 'Multi-account pool (isolated CODEX_HOME + file auth)', multi: true, rows: codexRows, addLabel: '+ Add Codex account' },
        { cli: 'antigravity', label: 'Antigravity', sub: 'Single host login · agy login --no-browser', multi: false, rows: [{ cli: 'antigravity', name: 'default', label: 'Default', isDefault: true, chip: agFinal, canSignIn: isAdmin, canRemove: false, email: null }], signInLabel: 'Sign in to Antigravity' },
        { cli: 'opencode', label: 'OpenCode', sub: 'Single host login · ephemeral non-tmux PTY', multi: false, rows: [{ cli: 'opencode', name: 'default', label: 'Default', isDefault: true, chip: ocFinal, canSignIn: isAdmin, canRemove: false, email: null }], signInLabel: 'Sign in to OpenCode' },
      ],
    };
  }
  function poolAlerts(healthData, opts = {}) {
    if (!healthData || typeof healthData !== 'object') return [];
    const view = cliAccountsView(healthData, opts.projects, opts.invAccounts, { isAdmin: opts.isAdmin === true });
    const alerts = [];
    const cliNames = { claude: 'Claude', codex: 'Codex', antigravity: 'Antigravity', opencode: 'OpenCode' };
    const statusByCli = new Map();
    for (const grp of view.groups) {
      const blocked = grp.rows.filter((r) => r.chip.kind === 'login' || r.chip.kind === 'limit');
      const usable = grp.rows.filter((r) => r.chip.kind !== 'login' && r.chip.kind !== 'limit');
      statusByCli.set(grp.cli, { grp, blocked, usable });
    }
    for (const grp of view.groups) {
      const { blocked, usable } = statusByCli.get(grp.cli);
      if (!blocked.length || usable.length > 0) continue;
      const needLogin = blocked.filter((r) => r.chip.kind === 'login');
      const limited = blocked.filter((r) => r.chip.kind === 'limit');
      const recoveryCandidates = limited
        .map((r) => {
          if (typeof r.until === 'number' && Number.isFinite(r.until)) return { ms: r.until * 1000, text: formatUntil(r.until) };
          if (r.resetsAt) {
            const ms = Date.parse(r.resetsAt);
            if (!Number.isNaN(ms)) return { ms, text: formatUntil(r.resetsAt) };
          }
          return null;
        })
        .filter(Boolean)
        .sort((a, b) => a.ms - b.ms);
      const earliestRecovery = recoveryCandidates.length ? recoveryCandidates[0].text : null;
      const parts = [];
      for (const r of blocked) {
        if (r.chip.kind === 'login') parts.push(`${r.name} needs sign-in`);
        else {
          const until = formatUntil(r.until || r.resetsAt);
          parts.push(until ? `${r.name} resets at ${until}` : `${r.name} rate limited`);
        }
      }
      const runningClis = view.groups
        .filter((g) => g.cli !== grp.cli && statusByCli.get(g.cli).usable.length > 0)
        .map((g) => cliNames[g.cli] || g.label);
      const targetAcct = needLogin.find((r) => r.isDefault)?.name || needLogin.find((r) => !r.unmapped)?.name || blocked.find((r) => !r.unmapped)?.name || 'default';
      alerts.push({
        cli: grp.cli,
        cliName: cliNames[grp.cli] || grp.label,
        hostLabel: view.hostLabel,
        accounts: blocked.map((r) => ({ name: r.unmapped ? r.label : r.name, kind: r.chip.kind, status: r.chip.label })),
        signInAccount: targetAcct,
        hasLoginNeeded: needLogin.length > 0,
        earliestRecovery,
        runningClis,
        canAddBackup: grp.cli === 'claude' || grp.cli === 'codex',
        summary: parts.map((p, i) => (blocked[i].unmapped ? p.replace(blocked[i].name, blocked[i].label) : p)).join('; '),
      });
    }
    return alerts;
  }
  function removeConflictView(payload, cli, account) {
    const p = payload && typeof payload === 'object' ? payload : {};
    const affected = Array.isArray(p.affectedProjects) ? p.affectedProjects.filter((x) => typeof x === 'string' && x) : [];
    const uninspectable = Array.isArray(p.uninspectableProjects)
      ? p.uninspectableProjects.filter((x) => x && typeof x.repo === 'string' && x.repo).map((x) => x.repo)
      : [];
    const code = typeof p.error === 'string' ? p.error : 'account_in_use';
    const message = typeof p.message === 'string' && p.message.trim()
      ? p.message.trim()
      : `Could not remove ${account} from ${cli}.`;
    return {
      cli,
      account,
      code,
      message,
      affectedProjects: affected,
      uninspectableProjects: uninspectable,
    };
  }
  window.DASH_APP.part('health-snap', () => ({
    oldMs, installedCode, guardRow, counts, isAuthError, accounts, accountTitle, accountErrors, cliCards, cliCardView,
    formatUntil, normalizeAcctName, cliAccountsView, poolAlerts, removeConflictView,
  }));
})();
